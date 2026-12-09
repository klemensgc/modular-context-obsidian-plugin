// Metadane budowy z `Contents/Resources/BUILDINFO.json` (K0-08, K0-08a; D3 v2 §2.5, §6.1; D4 v2 §5.6; WP2-16).
// Klucze K0-08: `moduleONECommit`, `daemonCommit`, `dockdSHA256`, `nodeVersion`, `sparkleVersion` (napisy),
// `buildNumber` (liczba); K0-08a dokłada `daemonVersion` (wersja `dockd.cjs` w bundlu), żeby Stan porównał demona
// z bundlem (pkt 14 „Do poprawy” WP2); WP-PAKIET P-5 dokłada `usbDisplayPkg` (wersja pkg sterownika w bundlu albo
// `"none"` w buildzie `make-app.sh --bez-sterownika`, reguła `DriverBundle`). Nieznane klucze są ignorowane, brak klucza = pole nil (lista `missingKeys`),
// zły typ = błąd z nazwą klucza (bez treści pliku). Brak pliku (build deweloperski z `.build/`, stary bundel z
// `scripts/build.sh`) → „nieznany build” bez awarii. Pisze plik `make-app.sh` (D4, `zapisz_buildinfo`).
//
// `DaemonBundleMatch` — wiersz Stanu „wersja demona = wersja w bundlu” (K0-08a): `BUILDINFO.daemonVersion` /
// `dockdSHA256` kontra `/api/health` → `daemon.version` / `dockdSHA256`, plus zgodność `daemon.pid` z dzieckiem
// nadzorcy (D3 §6.1: FAIL, gdy odpowiada inny proces). Czysta logika, test: `Tests/MOCoreTests/BuildInfoTests.swift`.
import Foundation

/// Nazwa pliku w `Contents/Resources/`.
public let BUILDINFO_FILE = "BUILDINFO.json"

public enum BuildInfoError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Plik nie jest obiektem JSON.
  case notJSON
  /// Zły typ albo postać wartości pod kluczem.
  case badValue(String)

  public var description: String {
    switch self {
    case .notJSON: return "not-json"
    case let .badValue(k): return "bad-value(\(k))"
    }
  }
}

/// Zawartość `BUILDINFO.json`.
public struct BuildInfo: Equatable, Sendable {
  /// Sześć kluczy K0-08 (kolejność z D4 v2 §5.6).
  public static let keys = ["moduleONECommit", "daemonCommit", "dockdSHA256", "nodeVersion", "sparkleVersion", "buildNumber"]
  /// Klucz K0-08a.
  public static let daemonVersionKey = "daemonVersion"
  /// Klucz WP-PAKIET P-5 (zmiana K0-08c): wersja pkg sterownika UsbDisplay w bundlu albo `noDriver`.
  public static let usbDisplayPkgKey = "usbDisplayPkg"
  /// Wartość `usbDisplayPkg` w buildzie bez sterownika (`make-app.sh --bez-sterownika`).
  public static let noDriver = "none"

  public var moduleONECommit: String?
  public var daemonCommit: String?
  /// SHA-256 `Contents/Resources/daemon/dockd.cjs` (64 znaki hex, małe litery po odczycie).
  public var dockdSHA256: String?
  public var nodeVersion: String?
  public var sparkleVersion: String?
  public var buildNumber: Int?
  /// Wersja demona w bundlu (K0-08a; `package.json` `core/packages/daemon`).
  public var daemonVersion: String?
  /// Wersja pkg sterownika UsbDisplay w bundlu (`"1.2.0"`) albo `BuildInfo.noDriver`. Brak klucza (buildy sprzed
  /// WP-PAKIET) = nil i NIE trafia do `missingKeys` — starszy bundel nie staje się przez to „niekompletny”.
  public var usbDisplayPkg: String?
  /// Odcisk drzewa eksportu (40 znaków hex): tylko gotowa aplikacja z `zbuduj-dmg.sh` (`make-app.sh --przenosny`).
  /// Budowa ze źródeł nie ma tego klucza.
  public var exportTree: String?
  /// Znacznik gotowości pierwszego uruchomienia (wartość logiczna JSON): aplikacja z tym kluczem prowadzi pierwsze
  /// uruchomienie bez narzędzi budowy. Od niego zależy publikacja obrazu (`wpis-appcastu.sh`).
  public var firstRunReady: Bool?

  public static let exportTreeKey = "exportTree"
  public static let firstRunReadyKey = "firstRunReady"

  public init(moduleONECommit: String? = nil, daemonCommit: String? = nil, dockdSHA256: String? = nil,
              nodeVersion: String? = nil, sparkleVersion: String? = nil, buildNumber: Int? = nil,
              daemonVersion: String? = nil, usbDisplayPkg: String? = nil) {
    self.moduleONECommit = moduleONECommit
    self.daemonCommit = daemonCommit
    self.dockdSHA256 = dockdSHA256
    self.nodeVersion = nodeVersion
    self.sparkleVersion = sparkleVersion
    self.buildNumber = buildNumber
    self.daemonVersion = daemonVersion
    self.usbDisplayPkg = usbDisplayPkg
  }

  /// Build bez sterownika (`usbDisplayPkg == "none"`); brak klucza = false (starszy build, zawsze ze sterownikiem).
  public var driverNotBundled: Bool { usbDisplayPkg == BuildInfo.noDriver }

  /// Klucze K0-08 (i K0-08a), których w pliku nie było.
  public var missingKeys: [String] {
    var out: [String] = []
    if moduleONECommit == nil { out.append("moduleONECommit") }
    if daemonCommit == nil { out.append("daemonCommit") }
    if dockdSHA256 == nil { out.append("dockdSHA256") }
    if nodeVersion == nil { out.append("nodeVersion") }
    if sparkleVersion == nil { out.append("sparkleVersion") }
    if buildNumber == nil { out.append("buildNumber") }
    if daemonVersion == nil { out.append(BuildInfo.daemonVersionKey) }
    return out
  }

  /// Treść pliku → pola. Napisy puste (po przycięciu) = brak; `dockdSHA256` musi mieć postać 64 znaków hex;
  /// `buildNumber` = liczba całkowita ≥ 0 (nie `true`, nie napis).
  public static func decode(_ data: Data) throws -> BuildInfo {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw BuildInfoError.notJSON }
    func string(_ k: String) throws -> String? {
      guard let v = o[k], !(v is NSNull) else { return nil }
      guard let s = v as? String else { throw BuildInfoError.badValue(k) }
      let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
      return t.isEmpty ? nil : t
    }
    var b = BuildInfo()
    b.moduleONECommit = try string("moduleONECommit")
    b.daemonCommit = try string("daemonCommit")
    if let sha = try string("dockdSHA256") {
      let low = sha.lowercased()
      guard DaemonJSON.isSha256Hex(low) else { throw BuildInfoError.badValue("dockdSHA256") }
      b.dockdSHA256 = low
    }
    b.nodeVersion = try string("nodeVersion")
    b.sparkleVersion = try string("sparkleVersion")
    if let v = o["buildNumber"], !(v is NSNull) {
      guard let n = jsonInt(v), n >= 0 else { throw BuildInfoError.badValue("buildNumber") }
      b.buildNumber = n
    }
    b.daemonVersion = try string(BuildInfo.daemonVersionKey)
    b.usbDisplayPkg = try string(BuildInfo.usbDisplayPkgKey)
    if let t = try string(BuildInfo.exportTreeKey) {
      guard t.count == 40, t.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
        throw BuildInfoError.badValue(BuildInfo.exportTreeKey)
      }
      b.exportTree = t
    }
    if let v = o[BuildInfo.firstRunReadyKey], !(v is NSNull) {
      // Tylko prawdziwa wartość logiczna JSON (`true`/`false`), nie 1 ani napis „true”.
      guard CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID(), let f = v as? Bool else {
        throw BuildInfoError.badValue(BuildInfo.firstRunReadyKey)
      }
      b.firstRunReady = f
    }
    return b
  }

  /// Krótki commit do jednej linii (pierwsze 12 znaków; `-dirty` zostaje widoczne).
  static func short(_ c: String?) -> String {
    guard let c else { return "?" }
    let dirty = c.hasSuffix("-dirty")
    let base = dirty ? String(c.dropLast(6)) : c
    return String(base.prefix(12)) + (dirty ? "-dirty" : "")
  }

  /// Jedna linia do Stanu i raportu: „build 42 · moduleONE 1a2b3c4d5e6f · demon 0.1.0 (9f8e7d6c5b4a) · dockd 3fa2b1c0 ·
  /// node 24.22.1 · Sparkle 2.10.1”, z kluczem `usbDisplayPkg` dodatkowo „· UsbDisplay 1.2.0” albo „· UsbDisplay none”.
  /// Tylko liczby, wersje i skróty — bez ścieżek.
  public var summary: String {
    var parts = ["build \(buildNumber.map(String.init) ?? "?")", "moduleONE \(BuildInfo.short(moduleONECommit))"]
    parts.append("demon \(daemonVersion ?? "?") (\(BuildInfo.short(daemonCommit)))")
    parts.append("dockd \(dockdSHA256.map { String($0.prefix(8)) } ?? "?")")
    parts.append("node \(nodeVersion ?? "?")")
    parts.append("Sparkle \(sparkleVersion ?? "?")")
    if let usbDisplayPkg { parts.append("UsbDisplay \(usbDisplayPkg)") }
    return parts.joined(separator: " · ")
  }
}

/// Wynik odczytu `BUILDINFO.json`.
public enum BuildInfoLoad: Equatable, Sendable {
  case loaded(BuildInfo)
  /// Brak pliku (albo brak katalogu zasobów) — „nieznany build”.
  case missing
  /// Plik jest, ale nieczytelny albo niezgodny (klasa błędu, bez treści).
  case unreadable(String)

  /// Tekst Stanu i raportu dla braku pliku (BuildInfoTests).
  public static let unknownBuild = "nieznany build"
  /// Górna granica rozmiaru pliku (plik ma kilkaset bajtów).
  public static let maxBytes = 64 * 1024

  public var info: BuildInfo? {
    if case let .loaded(b) = self { return b }
    return nil
  }

  /// „nieznany build” / „nieznany build (BUILDINFO.json: bad-value(buildNumber))” / `BuildInfo.summary`.
  public var summary: String {
    switch self {
    case let .loaded(b): return b.summary
    case .missing: return BuildInfoLoad.unknownBuild
    case let .unreadable(why): return "\(BuildInfoLoad.unknownBuild) (\(BUILDINFO_FILE): \(why))"
    }
  }

  /// Klasa do JSON raportu.
  public var stateName: String {
    switch self {
    case .loaded: return "loaded"
    case .missing: return "missing"
    case let .unreadable(why): return "unreadable(\(why))"
    }
  }

  /// `<resources>/BUILDINFO.json`; nil = brak katalogu zasobów (binarka spoza bundla).
  public static func load(resourcesDirectory: URL?, fileManager: FileManager = .default) -> BuildInfoLoad {
    guard let dir = resourcesDirectory else { return .missing }
    let url = dir.appendingPathComponent(BUILDINFO_FILE)
    var isDir: ObjCBool = false
    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing }
    if isDir.boolValue { return .unreadable("not-a-file") }
    // Tylko zwykły plik: dowiązanie i potok nazwany nie są czytane (potok zawiesiłby odczyt).
    guard (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular else {
      return .unreadable("not-a-file")
    }
    if let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue > maxBytes {
      return .unreadable("too-big")
    }
    guard let data = try? Data(contentsOf: url) else { return .unreadable("io") }
    do { return .loaded(try BuildInfo.decode(data)) } catch let e as BuildInfoError {
      return .unreadable(e.description)
    } catch {
      return .unreadable("io")
    }
  }
}

// MARK: - K0-08a: demon kontra bundel

/// Wiersz Stanu „wersja demona = wersja w bundlu” (D3 v2 §6.1, K0-08a; pkt 14 „Do poprawy” WP2).
public enum DaemonBundleMatch: Equatable, Sendable {
  /// Każda para dostępna po obu stronach zgodna (co najmniej jedna para porównana).
  case match
  /// Różnią się wymienione pola (`version`, `dockdSHA256`) — demon nie z tego bundla.
  case mismatch([String])
  /// `/api/health` odpowiada inny proces niż dziecko nadzorcy.
  case otherProcess
  /// Bundel bez `BUILDINFO.json` albo bez `daemonVersion`/`dockdSHA256` (build deweloperski) — porównanie
  /// tylko po pid (założenie robocze pkt 14).
  case noBuildInfo
  /// Demon nie podaje `daemon.version` ani `dockdSHA256` (starszy niż WP1, K0-08a).
  case daemonSilent
  /// Demon nie odpowiada.
  case unreachable

  /// Poziom wiersza: zgodność OK; inny proces i rozjazd FAIL; demon bez pól WARN; brak danych INFO.
  public var level: StatusLevel {
    switch self {
    case .match: return .ok
    case .mismatch, .otherProcess: return .fail
    case .daemonSilent: return .warn
    case .noBuildInfo, .unreachable: return .info
    }
  }

  /// Klasa do logu i raportu.
  public var logName: String {
    switch self {
    case .match: return "match"
    case let .mismatch(f): return "mismatch(\(f.joined(separator: ",")))"
    case .otherProcess: return "other-process"
    case .noBuildInfo: return "no-buildinfo"
    case .daemonSilent: return "daemon-silent"
    case .unreachable: return "unreachable"
    }
  }

  /// `daemon` = `health.daemon` (nil przy braku odpowiedzi albo sekcji), `reachable` = `/api/health` odpowiedziało,
  /// `childPID` = dziecko nadzorcy (nil w trybie deweloperskim bez nadzorcy — wtedy bez kontroli pid).
  public static func evaluate(buildInfo: BuildInfo?, daemon: DaemonHealth?, reachable: Bool,
                              childPID: Int32?) -> DaemonBundleMatch {
    guard reachable else { return .unreachable }
    if let child = childPID, daemon?.pid != child { return .otherProcess }
    guard let b = buildInfo, b.daemonVersion != nil || b.dockdSHA256 != nil else { return .noBuildInfo }
    var compared = 0
    var differ: [String] = []
    if let want = b.daemonVersion, let have = daemon?.version {
      compared += 1
      if want != have { differ.append("version") }
    }
    if let want = b.dockdSHA256, let have = daemon?.dockdSHA256 {
      compared += 1
      if want.lowercased() != have.lowercased() { differ.append("dockdSHA256") }
    }
    if !differ.isEmpty { return .mismatch(differ) }
    return compared > 0 ? .match : .daemonSilent
  }
}
