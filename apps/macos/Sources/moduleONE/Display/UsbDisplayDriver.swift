// Sterownik UsbDisplay producenta (D3 v2 §7.1–7.2, K0-34, K0-05a; WP2-10). Wykrycie stanu — tylko odczyt, bez
// `pkgutil` w ścieżce gorącej: LaunchServices (`urlForApplication(withBundleIdentifier:)`), zapasowo stałe miejsce
// `/Applications/UsbDisplay.app` (świeżo zainstalowany pakiet bywa jeszcze niezarejestrowany), wersja wprost z
// `Contents/Info.plist` (nie `Bundle(url:)`, które pamięta stary słownik po reinstalacji), proces z
// `NSRunningApplication`. Porównanie i stan: `MOCore/Install/UsbDisplayPackage.swift`
// (`UsbDisplayDriverState.detect`). Odświeżanie: `start()`, po instalacji, `didLaunch/didTerminateApplication`
// sterownika; każda zmiana stanu → obserwatorzy z `observe(_:)` (Stan WP2-16, kreator WP2-14, koordynator WP2-11).
// Bez `NotificationCenter`: strażnik `scripts/testy.sh` liczy każde wywołanie metody `post` jako wysyłkę zdarzeń.
//
// Instalacja (`install`) — jedno polecenie administratora z `AdminCommand` (`/usr/bin/osascript … with administrator
// privileges`), wyłącznie na wyraźną prośbę użytkownika (krok 4 kreatora przy podłączonym module i Compat, „Moduł:
// brak sterownika — napraw…” w menu statusu). Ten pakiet niczego nie wpina: wołają to WP2-14 (`ModuleStep`)
// i WP2-11/14 (`AppActions.repairDriver`). Oczekiwane wartości (SHA-256, Team ID, nazwa pkg) pochodzą
// z `Contents/Resources/UsbDisplay.json`; brak albo zły plik = „uszkodzona instalacja moduleONE” bez instalacji.
// Build bez sterownika (`make-app.sh --bez-sterownika`, WP-PAKIET P-5): `BUILDINFO.usbDisplayPkg = "none"` →
// `DriverBundle.notBundled` — nie „uszkodzona instalacja”, tylko brak trybu z modułem (`InstallResult.notBundled`).
// W logu tylko klasy i wersje — bez ścieżek i bez stderr (K0-32).
import Cocoa
import MOCore

final class UsbDisplayDriver {
  static let shared = UsbDisplayDriver()

  /// Identyfikator, gdy `UsbDisplay.json` jest niedostępny (build deweloperski bez zasobów) — jak dziś w `ModuleDevice`.
  static let defaultBundleID = "com.artinchip.usbdisplay"
  /// Miejsce instalacji pakietu 1.2.0 (wszystkie 39 wpisów `pkgutil --files` są pod `Applications/UsbDisplay.app`).
  static let defaultAppPath = "/Applications/UsbDisplay.app"

  /// Wynik instalacji z bundla (D3 §7.2).
  enum InstallResult: Equatable {
    /// `installer` zakończył się powodzeniem; stan wykryty ponownie, sterownik uruchomiony bez aktywacji.
    case installed
    /// Skrypt roota odmówił (podpis, Team ID, notaryzacja, suma) — „uszkodzona instalacja moduleONE”.
    case refused(AdminRefusal)
    /// Brak albo zły `UsbDisplay.json` / brak pkg w zasobach — „uszkodzona instalacja moduleONE”, nic nie uruchomiono.
    case brokenInstall(UsbDisplayPackageError)
    /// Build bez sterownika (`DriverBundle.notBundled`) — nic nie uruchomiono; tryb z modułem wymaga przebudowy.
    case notBundled
    /// Użytkownik anulował monit hasła — stan bez zmian.
    case cancelled
    /// Inny błąd — zapas „Otwórz instalator” (`openInstaller()`).
    case failed(code: Int?)
    /// Instalacja już trwa.
    case busy

    var logClass: String {
      switch self {
      case .installed: return "ok"
      case let .refused(r): return "odmowa-\(r.logClass)"
      case let .brokenInstall(e): return "uszkodzona-instalacja(\(e))"
      case .notBundled: return "build-bez-sterownika"
      case .cancelled: return "anulowane"
      case let .failed(c): return "błąd(\(c.map(String.init) ?? "?"))"
      case .busy: return "w-toku"
      }
    }
  }

  /// `Contents/Resources` aplikacji (dla binarki spoza bundla: jej katalog — tam nie ma `UsbDisplay.json`).
  let resourcesDirectory: URL
  /// Opis pkg z bundla albo powód „uszkodzonej instalacji”. Wczytany przy pierwszym użyciu (plik jest zapieczętowany
  /// podpisem aplikacji, nie zmienia się w trakcie działania).
  private(set) lazy var package: Result<UsbDisplayPackage, UsbDisplayPackageError> = {
    do { return .success(try UsbDisplayPackage.load(resourcesDirectory: resourcesDirectory)) } catch let e as UsbDisplayPackageError {
      return .failure(e)
    } catch {
      return .failure(.unreadable)
    }
  }()

  private(set) var state: UsbDisplayDriverState = .notInstalled
  /// Ostatnio znaleziona aplikacja (ścieżka i wersja z `Info.plist`); nil = brak.
  private(set) var found: UsbDisplayFound?
  private(set) var installing = false
  private var observers: [NSObjectProtocol] = []
  private var listeners: [UUID: (UsbDisplayDriverState) -> Void] = [:]

  init(resourcesDirectory: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
    self.resourcesDirectory = resourcesDirectory
  }

  var bundleID: String { (try? package.get().bundleID) ?? UsbDisplayDriver.defaultBundleID }

  /// Czy build niesie sterownik (`BUILDINFO.usbDisplayPkg` + `package`; reguła `DriverBundle` w MOCore).
  private(set) lazy var bundle: DriverBundle =
    DriverBundle.evaluate(buildInfo: BuildInfoLoad.load(resourcesDirectory: resourcesDirectory).info, package: package)

  /// Kontrola zasobów bez instalacji (Stan: „uszkodzona instalacja moduleONE”). Build bez sterownika = nil.
  var packageProblem: UsbDisplayPackageError? { bundle.problem }

  // MARK: wykrycie (tylko odczyt)

  /// Pierwsze wykrycie i obserwacja uruchomień/zakończeń sterownika. Wołać z wątku głównego.
  func start() {
    guard observers.isEmpty else { refresh(); return }
    let nc = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
        guard let self,
              let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == self.bundleID else { return }
        self.refresh()
      })
    }
    if bundle == .notBundled { log("usbdisplay: build bez sterownika (BUILDINFO usbDisplayPkg=none)") }
    if let problem = packageProblem { log("usbdisplay: opis sterownika w zasobach — \(problem)") }
    refresh()
  }

  func stop() {
    observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    observers = []
  }

  /// Obserwator zmian `state` (wołany na wątku głównym po każdej zmianie). Zwraca klucz do `removeObserver`.
  @discardableResult
  func observe(_ onChange: @escaping (UsbDisplayDriverState) -> Void) -> UUID {
    let id = UUID()
    listeners[id] = onChange
    return id
  }

  func removeObserver(_ id: UUID) { listeners[id] = nil }

  /// Ponowne wykrycie: aplikacja na dysku, wersja, proces. Zmiana stanu → obserwatorzy.
  @discardableResult
  func refresh() -> UsbDisplayDriverState {
    let id = bundleID
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    let f = UsbDisplayDriver.locate(bundleID: id, runningBundle: running.first?.bundleURL)
    let expected = (try? package.get())?.driverVersion
    let next = UsbDisplayDriverState.detect(found: f, running: !running.isEmpty, expected: expected)
    found = f
    if next != state {
      log("usbdisplay: stan \(state.logClass) → \(next.logClass)")
      state = next
      listeners.values.forEach { $0(next) }
    }
    return next
  }

  /// Aplikacja sterownika: LaunchServices → bundel działającego procesu → `/Applications/UsbDisplay.app`.
  /// Kandydat bez `Info.plist` albo z innym `CFBundleIdentifier` odpada.
  static func locate(bundleID: String, runningBundle: URL? = nil) -> UsbDisplayFound? {
    let candidates = [NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), runningBundle,
                      URL(fileURLWithPath: defaultAppPath, isDirectory: true)].compactMap { $0 }
    for url in candidates {
      guard let info = infoPlist(of: url), info["CFBundleIdentifier"] as? String == bundleID else { continue }
      return UsbDisplayFound(path: url.path, version: info["CFBundleShortVersionString"] as? String)
    }
    return nil
  }

  /// `Contents/Info.plist` czytany wprost z dysku (bez pamięci podręcznej `Bundle`).
  static func infoPlist(of app: URL) -> [String: Any]? {
    let url = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: url),
          let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
    return obj as? [String: Any]
  }

  // MARK: instalacja z bundla (K0-34)

  /// Jedno polecenie administratora: kopia pkg do katalogu roota → podpis + Team ID + notaryzacja → SHA-256 →
  /// `installer`. Monit hasła systemu z tekstem `AdminCommand.installPrompt(language:)`. Wynik na wątku głównym.
  /// Nie woła się tego bez prośby użytkownika i bez podłączonego modułu (krok 4 pomijalny, K0-34).
  func install(language: String, completion: @escaping (InstallResult) -> Void) {
    guard !installing else { completion(.busy); return }
    if bundle == .notBundled {
      log("usbdisplay: instalacja — \(InstallResult.notBundled.logClass)")
      completion(.notBundled)
      return
    }
    let inv: AdminInvocation
    switch package {
    case let .failure(e):
      log("usbdisplay: instalacja — \(InstallResult.brokenInstall(e).logClass)")
      completion(.brokenInstall(e))
      return
    case let .success(pkg):
      do {
        inv = try AdminCommand.installDriver(package: pkg, resourcesDirectory: resourcesDirectory, language: language)
      } catch {
        let r = InstallResult.brokenInstall(error as? UsbDisplayPackageError ?? .unreadable)
        log("usbdisplay: instalacja — \(r.logClass)")
        completion(r)
        return
      }
    }
    installing = true
    log("usbdisplay: instalacja z bundla — monit administratora")
    DispatchQueue.global(qos: .userInitiated).async {
      let outcome = UsbDisplayDriver.run(inv)
      DispatchQueue.main.async {
        self.installing = false
        let result: InstallResult
        switch outcome {
        case .success: result = .installed
        case let .refused(r): result = .refused(r)
        case .cancelled: result = .cancelled
        case let .failed(c): result = .failed(code: c)
        }
        log("usbdisplay: instalacja — \(result.logClass)")
        self.refresh()
        if result == .installed {
          // Po sukcesie: ponowne wykrycie (także po chwili — rejestracja w LaunchServices bywa opóźniona)
          // i uruchomienie sterownika bez aktywacji (D3 §7.2).
          ModuleDevice.ensureUsbDisplay()
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.refresh() }
        }
        completion(result)
      }
    }
  }

  /// Zapas przy `failed`: instalator systemu z oryginalnym pkg z bundla (D3 §7.2 „Otwórz instalator”).
  @discardableResult
  func openInstaller() -> Bool {
    guard case let .success(pkg) = package else { return false }
    return NSWorkspace.shared.open(pkg.packageURL(in: resourcesDirectory))
  }

  /// Uruchomienie gotowego argv i rozpoznanie wyniku. Poza wątkiem głównym (monit hasła czeka na użytkownika).
  private static func run(_ inv: AdminInvocation) -> AdminOutcome {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: inv.executable)
    p.arguments = inv.arguments
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    let err = Pipe()
    p.standardError = err
    do { try p.run() } catch { return .failed(code: nil) }
    let data = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return AdminCommand.outcome(exitStatus: p.terminationStatus, stderr: String(decoding: data, as: UTF8.self))
  }
}
