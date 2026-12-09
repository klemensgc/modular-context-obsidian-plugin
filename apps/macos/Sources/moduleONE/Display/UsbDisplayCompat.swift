// Backend `UsbDisplayCompat` (D3 v2 §8.3, K0-35; WP2-11): dzisiejszy tor — sterownik producenta UsbDisplay wystawia
// moduł jako dodatkowy ekran macOS (800 × 800 pt), a tablica stoi na nim jako panel (`ModuleBoardController`).
// Stan jest czystą funkcją obserwacji (`MOCore` `CompatLinkRule`): obecność USB (`ModuleDevice`), stan sterownika
// (`UsbDisplayDriver`), ekran modułu (`ModuleScreen`, pamięć podręczna) i licznik 20 s „USB jest, ekranu brak”.
// Czasowniki K0-35: `enumerate` = urządzenia z `ModuleDevice` (rejestr, bez otwierania); `open` = przejęcie roli
// właściciela, `ensureUsbDisplay()` raz na otwarcie (dawniej przy starcie i przy każdym dopasowaniu HID) i początek
// obserwacji; `authenticate` = nic; `sendFrame` = nie dotyczy (powierzchnią jest `NSScreen`); `close` = koniec
// obserwacji, bez zatrzymywania UsbDisplay (to robi DirectUSB przed własnym `open`, WP2-19).
// Re-ewaluacja: zmiana ekranów (najpierw unieważnienie pamięci `ModuleScreen`), obecność USB, stan sterownika,
// licznik 20 s, wybudzenie. Status idzie do koordynatora przy każdej zmianie ekranów, także gdy stan ten sam
// (ramka ekranu mogła się zmienić — panel przestawia `syncScreen`, jak dawniej). Tylko wątek główny.
import Cocoa
import MOCore

final class UsbDisplayCompat: DisplayTransport {
  let kind: DisplayTransportKind = .usbDisplayCompat
  var onStateChange: ((DisplayTransportStatus) -> Void)?

  private let driver: UsbDisplayDriver
  /// Urządzenie, którego właścicielem jest backend (nil = przed `open`, po `close`).
  private var opened: DisplayDeviceInfo?
  /// Początek położenia „USB jest, sterownik jest, ekranu brak” (licznik `fault(.screenMissing)`).
  private var waitingSince: Date?
  private var screenTimer: Timer?
  private var current = DisplayTransportStatus.idle
  private var observers: [NSObjectProtocol] = []
  private var workspaceObservers: [NSObjectProtocol] = []
  private var presenceToken: UUID?
  private var driverToken: UUID?

  init(driver: UsbDisplayDriver = .shared) {
    self.driver = driver
  }

  func enumerate() -> [DisplayDeviceInfo] { ModuleDevice.devices }

  func open(_ device: DisplayDeviceInfo) throws {
    let first = opened == nil
    opened = device
    waitingSince = nil
    if first { observe() }
    // Raz na otwarcie (podłączenie, ponowienie): bez działającego UsbDisplay ekran modułu się nie pojawi.
    ModuleDevice.ensureUsbDisplay()
    evaluate(force: true)
  }

  func authenticate() throws {}

  func sendFrame(_ frame: EncodedFrame) throws { throw DisplayTransportError.unsupported("sendFrame") }

  func close() {
    guard opened != nil || !observers.isEmpty || !workspaceObservers.isEmpty else { return }
    opened = nil
    waitingSince = nil
    screenTimer?.invalidate()
    screenTimer = nil
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    observers = []
    workspaceObservers = []
    if let t = presenceToken { ModuleDevice.removePresenceObserver(t) }
    if let t = driverToken { driver.removeObserver(t) }
    presenceToken = nil
    driverToken = nil
    current = .idle
  }

  func status() -> DisplayTransportStatus { current }

  // MARK: obserwacja

  private func observe() {
    observers.append(NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      ModuleScreen.invalidate()
      self?.evaluate(force: true)
    })
    workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
      ModuleScreen.invalidate()
      self?.evaluate(force: true)
    })
    presenceToken = ModuleDevice.observePresence { [weak self] in self?.evaluate(force: false) }
    driverToken = driver.observe { [weak self] _ in self?.evaluate(force: false) }
  }

  /// Wejścia `CompatLinkRule` z obserwacji teraz.
  private func inputs(now: Date) -> CompatLinkRule.Inputs {
    CompatLinkRule.Inputs(
      opened: opened != nil,
      usbPresent: ModuleScreen.usbPresent,
      driver: driver.state,
      expectedDriverVersion: (try? driver.package.get())?.version,
      screen: ModuleScreen.current().map { ModuleScreen.displayID($0.screen) },
      noScreenFor: waitingSince.map { now.timeIntervalSince($0) })
  }

  /// Nowy status; `force` = wyślij także bez zmiany (zmiana ekranów, otwarcie).
  private func evaluate(force: Bool) {
    let now = Date()
    var i = inputs(now: now)
    // Licznik 20 s biegnie tylko w położeniu „USB jest, sterownik jest, ekranu brak”; każde inne go zeruje.
    if CompatLinkRule.waitsForScreen(i) {
      if waitingSince == nil {
        waitingSince = now
        i.noScreenFor = 0
        armScreenTimer()
      }
    } else {
      waitingSince = nil
      i.noScreenFor = nil
      screenTimer?.invalidate()
      screenTimer = nil
    }
    let next = CompatLinkRule.status(i, diagnostics: diagnostics(i))
    guard force || next != current else { return }
    current = next
    onStateChange?(next)
  }

  private func armScreenTimer() {
    screenTimer?.invalidate()
    screenTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(CompatLinkRule.screenMissingSeconds) + 0.05, repeats: false) {
      [weak self] _ in
      self?.screenTimer = nil
      self?.evaluate(force: false)
    }
  }

  /// Dla Stanu (WP2-16): reguła wyboru ekranu, stan sterownika, rozmiar ekranu modułu — bez ścieżek i tytułów.
  private func diagnostics(_ i: CompatLinkRule.Inputs) -> [String: String] {
    var d: [String: String] = ["driver": driver.state.logClass, "usb": "\(ModuleDevice.usbPresence)"]
    if let pick = ModuleScreen.current() {
      d["rule"] = pick.rule.rawValue
      d["screen"] = "\(Int(pick.screen.frame.width))×\(Int(pick.screen.frame.height))"
    }
    if ModuleScreen.isMainScreen { d["mainIsModule"] = "true" }
    if let p = driver.packageProblem { d["package"] = "\(p)" }
    if driver.bundle == .notBundled { d["driverBundle"] = driver.bundle.logClass }
    return d
  }
}
