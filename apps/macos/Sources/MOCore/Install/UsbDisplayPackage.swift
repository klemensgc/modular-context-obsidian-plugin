// Opis sterownika UsbDisplay z bundla (D3 v2 §2.5, §7.1; D4 v2 §2; K0-05a, K0-34; WP2-10):
// `Contents/Resources/UsbDisplay.json` obok `UsbDisplayV1.2.0.pkg`, zapieczętowany podpisem aplikacji, składa
// `make-app.sh` (WP3-04). Pola dosłownie z D4 v2 §2:
//   {"bundleID":"com.artinchip.usbdisplay","pkgId":"com.artinchip.usbdisplay","version":"1.2.0","teamID":"HMU42KYSV9",
//    "sha256":"ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78","file":"UsbDisplayV1.2.0.pkg"}
// Aplikacja bierze stąd oczekiwane wartości dla polecenia administratora (`AdminCommand`) i wersję do wykrycia
// „przestarzałego” sterownika. Brak pliku, brak pola, zła wartość albo brak pkg obok = „uszkodzona instalacja
// moduleONE” — bez instalacji (D3 §2.5). Team ID jest dodatkowo przypięty w kodzie (K0-34): plik z innym zespołem
// też jest uszkodzoną instalacją, więc podmieniony JSON (np. w buildzie ad hoc bez pieczęci) nie przenosi zaufania.
//
// Tu także czysta logika wykrycia stanu sterownika (D3 §7.1): `notInstalled | outdated(found) | installed(version) |
// running(version)` z porównaniem wersji semantycznym (1.10.0 > 1.9.9 > 1.2.0; „1.2” = „1.2.0”). Odczyt dysku
// i LaunchServices robi `moduleONE/Display/UsbDisplayDriver.swift`; tutaj nic nie uruchamia procesów.
import Foundation

// MARK: - wersja

/// Wersja w postaci liczb oddzielonych kropkami. Porównanie po składnikach jako liczbach, brakujące składniki = 0.
public struct DriverVersion: Comparable, CustomStringConvertible, Sendable {
  public let parts: [Int]

  /// Ścisły zapis z `UsbDisplay.json`: 2–4 składniki, same cyfry (`1.2.0`).
  public init?(strict text: String) {
    guard DriverVersion.whole(text, #"\A[0-9]{1,9}(\.[0-9]{1,9}){1,3}\z"#) else { return nil }
    parts = text.split(separator: ".").map { Int($0)! }
  }

  /// Wersja znalezionej aplikacji (`CFBundleShortVersionString`): początek z cyfr i kropek, reszta pomijana
  /// („1.2.0 (beta)” → 1.2.0, „1.3” → 1.3). Bez cyfry na początku albo składnik dłuższy niż 9 cyfr → nil.
  public init?(lenient text: String) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let r = t.range(of: #"\A[0-9]{1,9}(\.[0-9]{1,9})*(?![0-9])"#, options: .regularExpression) else { return nil }
    parts = t[r].split(separator: ".").map { Int($0)! }
  }

  public var description: String { parts.map(String.init).joined(separator: ".") }

  private static func padded(_ a: [Int], _ n: Int) -> [Int] { a + Array(repeating: 0, count: max(0, n - a.count)) }

  public static func < (l: DriverVersion, r: DriverVersion) -> Bool {
    let n = max(l.parts.count, r.parts.count)
    return padded(l.parts, n).lexicographicallyPrecedes(padded(r.parts, n))
  }

  public static func == (l: DriverVersion, r: DriverVersion) -> Bool {
    let n = max(l.parts.count, r.parts.count)
    return padded(l.parts, n) == padded(r.parts, n)
  }

  static func whole(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
}

// MARK: - błędy

/// Każdy przypadek oznacza „uszkodzona instalacja moduleONE” (D3 §2.5) — instalacja sterownika się nie zaczyna.
/// Opisy bez ścieżek (K0-32): nadają się do logu i raportu.
public enum UsbDisplayPackageError: Error, Equatable, CustomStringConvertible, Sendable {
  /// Brak `UsbDisplay.json` w zasobach.
  case missingFile
  /// Plik jest, ale nie da się go przeczytać.
  case unreadable
  /// Nie JSON albo nie obiekt.
  case corrupt
  /// Brak pola (nazwa pola z D4 v2 §2).
  case missingField(String)
  /// Pole o złym typie (`null`, liczba) albo wartości spoza reguły.
  case invalidField(String)
  /// Brak pliku pkg (`file`) obok `UsbDisplay.json`.
  case missingPackage
  /// `BUILDINFO.usbDisplayPkg == "none"`, a w zasobach leży `UsbDisplay.json` (`make-app.sh` tego zakazuje).
  case presentInNoDriverBuild

  public var description: String {
    switch self {
    case .missingFile: return "usbdisplay-json: brak pliku"
    case .unreadable: return "usbdisplay-json: nieczytelny"
    case .corrupt: return "usbdisplay-json: uszkodzony JSON"
    case let .missingField(f): return "usbdisplay-json: brak pola \(f)"
    case let .invalidField(f): return "usbdisplay-json: złe pole \(f)"
    case .missingPackage: return "usbdisplay-json: brak pliku pkg"
    case .presentInNoDriverBuild: return "usbdisplay-json: obecny w buildzie bez sterownika"
    }
  }
}

// MARK: - opis pakietu

public struct UsbDisplayPackage: Codable, Equatable, Sendable {
  /// Nazwa pliku w `Contents/Resources/` (K0-05a, D4 v2 §2).
  public static let resourceName = "UsbDisplay.json"
  /// Team ID producenta z certyfikatu „Developer ID Installer” (K0-34) — przypięty także w kodzie.
  public static let pinnedTeamID = "HMU42KYSV9"
  /// Nazwy pól w kolejności D4 v2 §2.
  public static let fieldNames = ["bundleID", "pkgId", "version", "teamID", "sha256", "file"]

  /// Identyfikator aplikacji sterownika (LaunchServices, `NSRunningApplication`).
  public let bundleID: String
  /// Identyfikator pakietu dla `pkgutil --files` / `--forget` (K0-33 pkt 5, WP2-17).
  public let pkgId: String
  /// Wersja pkg w bundlu (`1.2.0`); mniejsza znaleziona = `outdated`.
  public let version: String
  /// Team ID oczekiwany w łańcuchu podpisu (`pkgutil --check-signature`).
  public let teamID: String
  /// SHA-256 pliku pkg, 64 małe znaki szesnastkowe (tak wypisuje `shasum -a 256`).
  public let sha256: String
  /// Nazwa pliku pkg obok `UsbDisplay.json` (sama nazwa, bez katalogów).
  public let file: String

  public init(bundleID: String, pkgId: String, version: String, teamID: String, sha256: String, file: String) {
    self.bundleID = bundleID
    self.pkgId = pkgId
    self.version = version
    self.teamID = teamID
    self.sha256 = sha256
    self.file = file
  }

  /// Wersja pkg jako liczby (po `validate()` zawsze nie-nil).
  public var driverVersion: DriverVersion? { DriverVersion(strict: version) }

  /// Reguły wartości. Pierwsze złe pole w kolejności `fieldNames`.
  public func validate() throws {
    let reverseDNS = #"\A[A-Za-z0-9-]{1,63}(\.[A-Za-z0-9-]{1,63}){1,7}\z"#
    guard DriverVersion.whole(bundleID, reverseDNS) else { throw UsbDisplayPackageError.invalidField("bundleID") }
    guard DriverVersion.whole(pkgId, reverseDNS) else { throw UsbDisplayPackageError.invalidField("pkgId") }
    guard DriverVersion(strict: version) != nil else { throw UsbDisplayPackageError.invalidField("version") }
    guard DriverVersion.whole(teamID, #"\A[A-Z0-9]{10}\z"#), teamID == UsbDisplayPackage.pinnedTeamID else {
      throw UsbDisplayPackageError.invalidField("teamID")
    }
    guard DriverVersion.whole(sha256, #"\A[0-9a-f]{64}\z"#) else { throw UsbDisplayPackageError.invalidField("sha256") }
    // Sama nazwa pliku: bez katalogów, bez „..”, bez znaków sterujących, z rozszerzeniem .pkg.
    guard DriverVersion.whole(file, #"\A[A-Za-z0-9][A-Za-z0-9._ -]{0,200}\.pkg\z"#), !file.contains("..") else {
      throw UsbDisplayPackageError.invalidField("file")
    }
  }

  /// Dekodowanie z mapowaniem błędów `Decodable` na pola D4 v2 §2, potem `validate()`. Nieznane pola są pomijane.
  public static func decode(_ data: Data) throws -> UsbDisplayPackage {
    let pkg: UsbDisplayPackage
    do {
      pkg = try JSONDecoder().decode(UsbDisplayPackage.self, from: data)
    } catch let DecodingError.keyNotFound(key, _) {
      throw UsbDisplayPackageError.missingField(key.stringValue)
    } catch let DecodingError.valueNotFound(_, ctx) {
      throw UsbDisplayPackageError.invalidField(ctx.codingPath.last?.stringValue ?? "?")
    } catch let DecodingError.typeMismatch(_, ctx) {
      guard let key = ctx.codingPath.last?.stringValue else { throw UsbDisplayPackageError.corrupt }  // korzeń nie jest obiektem
      throw UsbDisplayPackageError.invalidField(key)
    } catch {
      throw UsbDisplayPackageError.corrupt
    }
    try pkg.validate()
    return pkg
  }

  /// `<zasoby>/UsbDisplay.json` → opis; dodatkowo wymaga pliku pkg obok (inaczej instalacja i tak by się nie udała).
  /// `fileExists` podmieniają tylko testy.
  public static func load(resourcesDirectory: URL,
                          fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> UsbDisplayPackage {
    let json = resourcesDirectory.appendingPathComponent(resourceName)
    guard fileExists(json.path) else { throw UsbDisplayPackageError.missingFile }
    let data: Data
    do { data = try Data(contentsOf: json) } catch { throw UsbDisplayPackageError.unreadable }
    let pkg = try decode(data)
    guard fileExists(pkg.packageURL(in: resourcesDirectory).path) else { throw UsbDisplayPackageError.missingPackage }
    return pkg
  }

  /// Ścieżka pliku pkg w zasobach (`Contents/Resources/<file>`, bez podkatalogu `drivers/`, K0-05).
  public func packageURL(in resourcesDirectory: URL) -> URL { resourcesDirectory.appendingPathComponent(file) }
}

// MARK: - stan sterownika (D3 §7.1)

/// Znaleziona aplikacja sterownika (odczyt z dysku, bez `pkgutil`).
public struct UsbDisplayFound: Equatable, Sendable {
  public let path: String
  /// `CFBundleShortVersionString` z `Info.plist` znalezionej aplikacji (nil = brak klucza).
  public let version: String?

  public init(path: String, version: String?) {
    self.path = path
    self.version = version
  }
}

public enum UsbDisplayDriverState: Equatable, Sendable {
  case notInstalled
  /// Znaleziona wersja mniejsza od pkg w bundlu albo nieczytelna (`found` = tekst z `Info.plist`, nil = brak).
  case outdated(found: String?)
  case installed(version: String)
  case running(version: String)

  /// Krok 4 kreatora i Stan: „Zainstaluj” (D3 §5.2, §6.1).
  public var needsInstall: Bool {
    switch self {
    case .notInstalled, .outdated: return true
    case .installed, .running: return false
    }
  }

  /// Klasa do logu i raportu (bez ścieżek).
  public var logClass: String {
    switch self {
    case .notInstalled: return "notInstalled"
    case let .outdated(v): return "outdated(\(v ?? "?"))"
    case let .installed(v): return "installed(\(v))"
    case let .running(v): return "running(\(v))"
    }
  }

  /// D3 §7.1: brak aplikacji = `notInstalled`; wersja mniejsza od `expected` (albo nieczytelna) = `outdated` —
  /// także gdy sterownik działa, bo Stan i kreator mają wtedy pokazać „Zainstaluj”; równa lub większa = `installed`,
  /// a przy działającym procesie `running`. `expected == nil` (brak `UsbDisplay.json`, build deweloperski):
  /// bez rozpoznawania „przestarzałego”, nieczytelna wersja dalej = `outdated`.
  public static func detect(found: UsbDisplayFound?, running: Bool, expected: DriverVersion?) -> UsbDisplayDriverState {
    guard let found else { return .notInstalled }
    guard let raw = found.version, let v = DriverVersion(lenient: raw) else { return .outdated(found: found.version) }
    if let expected, v < expected { return .outdated(found: raw) }
    return running ? .running(version: raw) : .installed(version: raw)
  }
}

// MARK: - sterownik w bundlu (WP-PAKIET P-5)

/// Czy ten build niesie sterownik UsbDisplay. `make-app.sh --bez-sterownika` (tryb „Notch only”, K0-86) nie kopiuje
/// pkg ani `UsbDisplay.json` i zapisuje `BUILDINFO.usbDisplayPkg = "none"`; taki build nie jest „uszkodzoną
/// instalacją”, tylko nie ma trybu z modułem. Czysta reguła; test `Tests/MOCoreTests/DriverBundleTests.swift`.
public enum DriverBundle: Equatable, Sendable {
  /// Jest `UsbDisplay.json` i pkg obok (zwykły build i każdy devid).
  case bundled(UsbDisplayPackage)
  /// Build bez sterownika: `BUILDINFO.usbDisplayPkg == "none"` i brak `UsbDisplay.json`.
  case notBundled
  /// Wszystko inne: „uszkodzona instalacja moduleONE” (D3 §2.5) z powodem.
  case broken(UsbDisplayPackageError)

  /// Tekst dla trybu „Notch + moduleONE device” w buildzie bez sterownika (pisze go tor UI: Stan, Ustawienia › moduleONE).
  public static let notBundledMessage = "This build has no moduleONE driver. Rebuild with `scripts/zbuduj.sh --sterownik <pkg>`."

  /// `package` = wynik `UsbDisplayPackage.load` (zasoby aplikacji), `buildInfo` = `BUILDINFO.json` (nil = brak pliku,
  /// build deweloperski albo starszy). Bez `usbDisplayPkg == "none"` reguła zachowuje się jak przed WP-PAKIET.
  public static func evaluate(buildInfo: BuildInfo?,
                              package: Result<UsbDisplayPackage, UsbDisplayPackageError>) -> DriverBundle {
    if buildInfo?.driverNotBundled == true {
      switch package {
      case .failure(.missingFile): return .notBundled
      case .success, .failure: return .broken(.presentInNoDriverBuild)
      }
    }
    switch package {
    case let .success(p): return .bundled(p)
    case let .failure(e): return .broken(e)
    }
  }

  /// Tryb z modułem (instalacja sterownika, „Notch + moduleONE device”) ma sens tylko przy `bundled`.
  public var allowsModuleMode: Bool {
    if case .bundled = self { return true }
    return false
  }

  /// Problem do Stanu i logu („uszkodzona instalacja”); `notBundled` nie jest problemem.
  public var problem: UsbDisplayPackageError? {
    if case let .broken(e) = self { return e }
    return nil
  }

  /// Klasa do logu i raportu (bez ścieżek).
  public var logClass: String {
    switch self {
    case .bundled: return "bundled"
    case .notBundled: return "notBundled"
    case let .broken(e): return "broken(\(e))"
    }
  }
}
