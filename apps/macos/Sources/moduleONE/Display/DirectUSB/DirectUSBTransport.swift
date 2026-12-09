// Backend `DirectUSB` (K0-35, K0-35b; D3 v2 §8.4; WP2-19): cienka powłoka `DisplayTransport` nad wykonawcą
// `MOCore/DirectUSB/DirectUSBDriver` (kolejka sesji, odzysk, jedna klatka w locie, powrót do Compat), który prowadzi
// automat `DirectUSBSession` z WP2-18 nad `IOUSBHostLink` (IOUSBHost, bez libusb). Tu zostaje tylko to, co wymaga
// AppKit/IOKit: wyłączność wobec UsbDisplay i starego Ekranika oraz przywrócenie UsbDisplay po zwolnieniu urządzenia.
//
// Czasowniki K0-35:
//   · `enumerate` — rejestr (`IOUSBHostLink.devices`), bez otwierania;
//   · `open` — ASYNCHRONICZNIE (jak Compat): kolejka sesji robi D3 §8.4 kroki 1–4 jednym ciągiem — wyłączność →
//     `setConfiguration(1)` → claim iface 0 → control IN 0xC0/0 (160 B) → AUTH_DEV/AUTH_HOST — bo E05 wymaga
//     parametrów i uwierzytelnienia w tej samej sesji; stan przez `onStateChange` na wątku głównym;
//   · `authenticate` — nic (część sesji z `open`; odstępstwo formy, nie treści K0-35);
//   · `sendFrame` — asercja klatki (baseline 4:2:0 dokładnie 720 × 720, K0-35b) i kolejka „jedna w locie + jedna
//     najnowsza oczekująca”; zapis nagłówek 20 B + JPEG kawałkami 16 KB (K0-35a);
//   · `close` — po powrocie urządzenie zwolnione; potem przywrócenie UsbDisplay, jeśli to my go zatrzymaliśmy
//     (D3 §8.4 pkt 7: przełączenie na Compat, wyjście z aplikacji przy `direct`).
// Wyłączność (D3 §8.4 pkt 1; wykonywana na kolejce sesji przed każdą próbą sesji, NIGDY w testach — testy MOCore
// wstrzykują atrapę): działający stary Ekranik (`com.modular-context.ekranik`, inny proces niż my) →
// `busy("Ekranik (stary)")` bez zabijania; działający UsbDisplay → `terminate()` i czekanie ≤ 10 s (przerywane przez
// `close`) → dalej albo `busy("UsbDisplay")`; potem K0-35 „brak właściciela”: wpis `UsbExclusiveOwner` urządzenia
// w rejestrze (inny proces niż my) przez > 2 s → `busy(<nazwa procesu>)` — bez `deviceSeize` wobec obcego procesu;
// dopóki DirectUSB jest otwarty, ponowne uruchomienie UsbDisplay (np. przez jego pomocnika logowania) → ponowne
// `terminate()` + linia w logu.
// Powrót do Compat po `fault`/`busy` (`DirectUSBFallback`): `onFallback` na wątku głównym — wpina go WP2-20 razem
// z rejestracją w `DisplayCoordinator` (`select(.compat)`; kolejka pliku koordynatora: WP2-11 → WP2-20).
// Wątki: wątek główny poza domknięciami kolejki sesji i poza `close()`, które koordynator woła z kolejki tła (blokuje
// do ≤ 1 s, K0-35c/35d). Stan współdzielony z tym `close()` — ostatni status, „otwarty”, obserwator uruchomień
// UsbDisplay — leży pod jednym zamkiem `shared` (K0-35e, WP2-wpiecie): `status()`, `publish` i obserwator czytają go
// z wątku głównego, `close()` zeruje go z kolejki tła. `status()` nie czyta `driver.isOpen` (pole wątku właściciela
// sterownika, które `driver.close()` pisze z tej samej kolejki tła), tylko własną flagę spod zamka; liczba klatek
// (`driver.framesSent`) ma zamek sterownika. Przywrócenie UsbDisplay (AppKit) z `close()` idzie na wątek główny.
// Automat sterownika (WP2-18/19) i API `DisplayTransport` bez zmian. Logi: klasy i liczby, bez bajtów.
import Cocoa
import MOCore

final class DirectUSBTransport: DisplayTransport {
  let kind: DisplayTransportKind = .directUSB
  var onStateChange: ((DisplayTransportStatus) -> Void)?
  /// Prośba o powrót do Compat (najwyżej raz na `open`); wpięcie: WP2-20 → `DisplayCoordinator.select(.compat)`.
  var onFallback: ((DisplayFault) -> Void)?

  /// Identyfikator sterownika producenta (= `UsbDisplayDriver.defaultBundleID`; tu bez zależności od niego).
  static let usbDisplayBundleID = "com.artinchip.usbdisplay"
  /// Stary Ekranik (LaunchAgent `com.modular-context.ekranik`); przy tej samej tożsamości budowy deweloperskiej
  /// (K0-05c) pomijamy własny proces.
  static let legacyEkranikBundleID = "com.modular-context.ekranik"
  /// D3 §8.4 pkt 1: czekanie na zamknięcie UsbDisplay.
  static let terminateWaitMs = 10_000

  let profile: DeviceProfile
  private let link: IOUSBHostLink
  private let driver: DirectUSBDriver
  private let guardState: UsbDisplayGuard
  /// Stan współdzielony z `close()` na kolejce tła (K0-35e) — wyłącznie przez `shared.with { … }`.
  private let shared = TransportShared()

  init(profile: DeviceProfile = .moduleONE, executor: DirectUSBExecutor = DispatchDirectUSBExecutor()) {
    self.profile = profile
    let link = IOUSBHostLink()
    let guardState = UsbDisplayGuard()
    let (vid, pid) = (profile.vid, profile.pid)
    self.link = link
    self.guardState = guardState
    driver = DirectUSBDriver(
      link: link, executor: executor, profile: profile.directUSB,
      ensureExclusive: { token in DirectUSBTransport.ensureExclusive(token, usbDisplay: guardState, vid: vid, pid: pid) },
      devices: { IOUSBHostLink.devices(vid: vid, pid: pid) })
    driver.onStatus = { [weak self] r in self?.publish(r) }
    driver.onFallback = { [weak self] f in
      log("display.direct powrót do Compat: \(f)")
      self?.onFallback?(f)
    }
    driver.onLog = { log("display.direct " + $0) }
    link.onLog = { s in DispatchQueue.main.async { log("display.direct " + s) } }
    let d = driver
    link.onTerminated = { [weak d] id in d?.deviceRemoved(registryID: id) }
  }

  // MARK: DisplayTransport

  func enumerate() -> [DisplayDeviceInfo] { driver.enumerate().map(DisplayDeviceInfo.init) }

  func open(_ device: DisplayDeviceInfo) throws {
    guard device.registryID != 0 else {
      // Urządzenie zastępcze z HID/„obecność nieznana” (ModuleDevice) — DirectUSB potrzebuje wpisu rejestru.
      throw DisplayTransportError.failed(.unknown("no-registry-entry"))
    }
    watchUsbDisplayLaunches()
    driver.open(device.usbDeviceInfo(profile: profile))
    shared.with { $0.opened = true }
  }

  func authenticate() throws {}

  func sendFrame(_ frame: EncodedFrame) throws {
    do {
      try driver.submit(frame.jpeg, pixels: frame.pixels)
    } catch let e as DirectUSBError {
      switch e {
      case .state: throw DisplayTransportError.notOpen("sendFrame")
      case let .frame(reason): throw DisplayTransportError.failed(.protocolError("frame:\(reason)"))
      default: throw DisplayTransportError.failed(.protocolError("frame:\(e.stage)"))
      }
    }
  }

  /// Dowolny wątek (koordynator: kolejka tła, K0-35c). Blokuje najwyżej na czas jednej operacji USB w toku.
  func close() {
    stopWatchingLaunches()  // przed przywróceniem — inaczej zatrzymalibyśmy własne uruchomienie
    shared.with { $0.opened = false }
    driver.close()
    shared.with { $0.current = .idle }
    if guardState.takeStopped() {
      if Thread.isMainThread { Self.relaunchUsbDisplay() } else { DispatchQueue.main.async { Self.relaunchUsbDisplay() } }
    }
  }

  /// Ostatni status + bieżąca liczba klatek (raport niesie ją z chwili zmiany stanu).
  func status() -> DisplayTransportStatus {
    let snap = shared.with { ($0.current, $0.opened) }
    var s = snap.0
    if snap.1 { s.diagnostics["frames"] = "\(driver.framesSent)" }
    return s
  }

  // MARK: status

  private func publish(_ r: DirectUSBReport) {
    var s = r.transportStatus(panel: profile.panelPixels)
    if case .busy = r.state, let id = r.device?.registryID ?? driver.enumerate().first?.registryID,
      let owner = IOUSBHostLink.exclusiveOwner(registryID: id)
    {
      s.diagnostics["usbOwner"] = owner.name  // nazwa procesu z rejestru, nie dane użytkownika
    }
    if link.openedWithSeize { s.diagnostics["seize"] = "true" }
    if let ms = link.interfaceWaitMs { s.diagnostics["ifaceWaitMs"] = "\(ms)" }
    shared.with { $0.current = s }
    onStateChange?(s)
  }

  // MARK: wyłączność (kolejka sesji)

  /// K0-35: zanim inny proces trzyma urządzenie (`UsbExclusiveOwner`) — po wyjściu UsbDisplay zwalnia je z opóźnieniem.
  static let ownerReleaseWaitMs = 2000

  /// D3 §8.4 pkt 1 + K0-35 („przed `open` zatrzymuje UsbDisplay i sprawdza brak właściciela”). Wołane przez automat
  /// przed każdą próbą sesji; NIGDY w testach (MOCoreTests mają atrapę). Obcy właściciel → `busy(nazwa)` bez
  /// `deviceSeize` (seize zostaje w `IOUSBHostLink.open` tylko dla właściciela bez wpisu w rejestrze).
  static func ensureExclusive(_ token: DirectUSBCancelToken, usbDisplay g: UsbDisplayGuard, vid: UInt16, pid: UInt16)
    -> DirectUSBOwnership
  {
    let me = ProcessInfo.processInfo.processIdentifier
    let legacy = NSRunningApplication.runningApplications(withBundleIdentifier: legacyEkranikBundleID)
      .filter { $0.processIdentifier != me && $0.processIdentifier > 0 }
    if !legacy.isEmpty { return .busy(owner: DirectUSBFallback.legacyOwner) }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: usbDisplayBundleID)
      .filter { $0.processIdentifier > 0 }
    if !apps.isEmpty {
      g.markStopped()
      apps.forEach { _ = $0.terminate() }
      let pids = apps.map(\.processIdentifier)
      let start = DispatchTime.now().uptimeNanoseconds
      while pids.contains(where: alive) {
        if token.isCancelled { return .busy(owner: DirectUSBFallback.cancelledOwner) }
        if elapsedMs(since: start) >= terminateWaitMs { return .busy(owner: DirectUSBFallback.usbDisplayOwner) }
        usleep(100_000)
      }
    }
    let ids = IOUSBHostLink.devices(vid: vid, pid: pid).map(\.registryID)
    let start = DispatchTime.now().uptimeNanoseconds
    while let owner = ids.lazy.compactMap({ IOUSBHostLink.exclusiveOwner(registryID: $0) }).first(where: { $0.pid != me }) {
      if token.isCancelled { return .busy(owner: DirectUSBFallback.cancelledOwner) }
      if elapsedMs(since: start) >= ownerReleaseWaitMs { return .busy(owner: owner.name) }
      usleep(100_000)
    }
    return .free
  }

  private static func elapsedMs(since start: UInt64) -> Int {
    Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
  }

  /// Proces żyje (sygnał 0 = sam test istnienia, bez wysyłki sygnału; EPERM = żyje, ale nie nasz).
  private static func alive(_ pid: pid_t) -> Bool { Darwin.kill(pid, 0) == 0 || errno == EPERM }

  /// Dopóki DirectUSB jest otwarty: uruchomiony ponownie UsbDisplay → `terminate()` (D3 §8.4 pkt 1). Wątek główny.
  private func watchUsbDisplayLaunches() {
    guard shared.with({ $0.launchObserver == nil }) else { return }
    let o = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
    ) { [weak self] n in
      // Powiadomienie w drodze po `stopWatchingLaunches` (także z kolejki tła) — bez skutku.
      guard let self, self.shared.with({ $0.launchObserver != nil }),
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        app.bundleIdentifier == DirectUSBTransport.usbDisplayBundleID
      else { return }
      self.guardState.markStopped()
      _ = app.terminate()
      log("display.direct UsbDisplay uruchomiony w trakcie DirectUSB — zatrzymuję")
    }
    shared.with { $0.launchObserver = o }
  }

  /// Dowolny wątek (`close()`); `removeObserver` centrum powiadomień jest bezpieczne wątkowo.
  private func stopWatchingLaunches() {
    let o = shared.with { s -> NSObjectProtocol? in
      defer { s.launchObserver = nil }
      return s.launchObserver
    }
    if let o { NSWorkspace.shared.notificationCenter.removeObserver(o) }
  }

  /// D3 §8.4 pkt 7: UsbDisplay z powrotem (bez aktywacji), tylko gdy zatrzymał go DirectUSB. Wątek główny.
  private static func relaunchUsbDisplay() {
    guard NSRunningApplication.runningApplications(withBundleIdentifier: usbDisplayBundleID).isEmpty else { return }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: usbDisplayBundleID) else {
      log("display.direct brak UsbDisplay.app — nie ma czego przywrócić")
      return
    }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
      log(err == nil ? "display.direct przywróciłem UsbDisplay" : "display.direct UsbDisplay się nie uruchomił (\((err! as NSError).code))")
    }
  }
}

/// Stan `DirectUSBTransport` współdzielony z `close()` na kolejce tła (K0-35e): jeden zamek, krótkie sekcje bez
/// wywołań zewnętrznych (powiadomienia, sterownik i AppKit poza zamkiem).
private final class TransportShared {
  struct State {
    /// Ostatni status z sesji (po `close`: `idle`).
    var current = DisplayTransportStatus.idle
    /// Między `open` a `close` — zamiast `driver.isOpen` w `status()`.
    var opened = false
    /// Obserwator ponownych uruchomień UsbDisplay; nil = nie obserwujemy (także dla powiadomień w drodze).
    var launchObserver: NSObjectProtocol?
  }

  private let lock = NSLock()
  private var state = State()

  func with<T>(_ body: (inout State) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body(&state)
  }
}

/// Czy to DirectUSB zatrzymał UsbDisplay (zapis z kolejki sesji, odczyt przy `close` na kolejce tła).
final class UsbDisplayGuard {
  private let lock = NSLock()
  private var stopped = false

  func markStopped() {
    lock.lock()
    stopped = true
    lock.unlock()
  }

  /// Odczyt z wyzerowaniem.
  func takeStopped() -> Bool {
    lock.lock()
    defer {
      stopped = false
      lock.unlock()
    }
    return stopped
  }
}
