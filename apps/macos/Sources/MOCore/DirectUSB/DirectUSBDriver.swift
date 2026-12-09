// DirectUSB · wykonawca sesji dla aplikacji (WP2-19; D3 v2 §8.1/§8.4, K0-35, K0-35a, K0-35b; profil E04-SUMMARY).
// Testowalna część `DirectUSBTransport` (cel aplikacji) bez IOKit i AppKit — ODSTĘPSTWO od listy plików wiersza
// WP2-19 (jak `USBLink.swift`/`DirectUSBSession.swift` w WP2-18): `MOCoreTests` zależy tylko od `MOCore`, a akceptacja
// wymaga testów odzysku, powrotu do Compat i „jednej klatki w locie” na `FakeUSBLink`. W aplikacji zostaje
// `IOUSBHostLink` (IOUSBHost) i powłoka `DirectUSBTransport` (wyłączność UsbDisplay, `DisplayTransport`).
//
// Nad automatem `DirectUSBSession` (WP2-18) dokłada to, czego automat celowo nie robi (bez wątków, bez sleep):
//   · kolejkę: wszystkie operacje USB na jednej kolejce szeregowej (`DirectUSBExecutor`), wątek właściciela
//     (w aplikacji główny) dostaje tylko statusy i prośbę o powrót do Compat;
//   · sesję per `open` (nowy uchwyt, nowe uwierzytelnienie — bez „wznawiania”) z epoką: po `close`/ponownym `open`
//     spóźnione statusy i zegary starej sesji są odrzucane;
//   · odzysk: `recovering(n)` → odstęp `profile.recoveryDelayMs` (E10-lite: ~1,5 s stabilizacji) → `recover()`;
//     po 3 próbach automat daje `fault`; utrata urządzenia z błędu transferu przy urządzeniu wciąż widocznym
//     w rejestrze (wybudzenie, chwilowe zerwanie) = odzysk przez nową sesję (`recovering`, ≤ 3), a nie `absent`;
//     odłączenie (`deviceRemoved`) → `absent`, a następne `open` czeka ten sam odstęp przed sesją (replug = nowa
//     sesja po stabilizacji; E10-lite: sesja ~150 ms);
//   · jedną klatkę w locie + jedną najnowszą oczekującą (nigdy kolejka, D3 §8.5): `submit` w trakcie wysyłki
//     zastępuje oczekującą, a oczekująca idzie dopiero po zakończeniu bieżącej; po odzysku ostatnia klatka idzie
//     ponownie (panel po utracie hosta nie ma obrazu, E10);
//   · asercję klatki przed kolejką (`JPEGFrameCheck`, K0-35b): baseline 4:2:0 dokładnie 720 × 720;
//   · powrót do Compat (D3 §8.4 pkt 7): `fault` (np. błąd uwierzytelnienia po próbach odzysku, odmowa dostępu,
//     zły profil urządzenia) i `busy` z UsbDisplay/nieznanym właścicielem → raz na `open` prośba `onFallback`
//     (wątek właściciela); wykonuje ją koordynator (`select(.compat)`, wpięcie WP2-20), a `close` transportu
//     przywraca UsbDisplay. `busy("Ekranik (stary)")` bez powrotu — tu decyduje użytkownik („Przejmij”, D3 §11.2).
// Wyłączność (`ensureExclusive`: zatrzymanie UsbDisplay ≤ 10 s / stary Ekranik → `busy`) wstrzykuje aplikacja;
// w testach zawsze atrapa. Logi: tylko klasy, etapy i liczby (`usb.frame {bytes, ms}` co 100. klatkę), nigdy bajty.
import Foundation

// MARK: - wykonawca

/// Kolejka sesji i wątek właściciela. Aplikacja: `DispatchDirectUSBExecutor` (kolejka szeregowa + główna);
/// testy: wykonawca ręczny (deterministyczny, bez wątków i bez sleep).
public protocol DirectUSBExecutor: AnyObject {
  /// Zadanie na kolejce sesji (szeregowo, po bieżących).
  func async(_ work: @escaping () -> Void)
  /// Zadanie na kolejce sesji po `ms` milisekundach.
  func asyncAfter(ms: Int, _ work: @escaping () -> Void)
  /// Synchronicznie na kolejce sesji (z wątku właściciela; wywołane na samej kolejce — od razu, bez zakleszczenia).
  func sync(_ work: () -> Void)
  /// Na wątek właściciela (kolejność zachowana).
  func deliver(_ work: @escaping () -> Void)
}

public final class DispatchDirectUSBExecutor: DirectUSBExecutor {
  public let queue: DispatchQueue
  private let owner: DispatchQueue
  private let key = DispatchSpecificKey<UInt8>()

  public init(label: String = "com.receptionos.moduleone.directusb", owner: DispatchQueue = .main) {
    queue = DispatchQueue(label: label, qos: .userInitiated)
    self.owner = owner
    queue.setSpecific(key: key, value: 1)
  }

  public var isOnQueue: Bool { DispatchQueue.getSpecific(key: key) != nil }

  public func async(_ work: @escaping () -> Void) { queue.async(execute: work) }

  public func asyncAfter(ms: Int, _ work: @escaping () -> Void) {
    queue.asyncAfter(deadline: .now() + .milliseconds(max(0, ms)), execute: work)
  }

  public func sync(_ work: () -> Void) {
    if isOnQueue { work() } else { queue.sync(execute: work) }
  }

  public func deliver(_ work: @escaping () -> Void) { owner.async(execute: work) }
}

/// Przerwanie oczekiwania (`ensureExclusive` czeka do 10 s na zamknięcie UsbDisplay): `close` i ponowne `open`
/// unieważniają token poprzedniej sesji. Bezpieczny wątkowo.
public final class DirectUSBCancelToken {
  private let lock = NSLock()
  private var flag = false

  public init() {}

  public var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return flag
  }

  public func cancel() {
    lock.lock()
    flag = true
    lock.unlock()
  }
}

// MARK: - kody IOReturn z NSError (IOUSBHostLink)

/// `NSError` z IOUSBHost → kod IOReturn dla `USBLinkError`. `IOUSBHostErrorDomain` niesie kody IOReturn
/// (IOUSBHostDefinitions.h) — przekazywane BEZ ZMIAN (bity 32-bitowe, także ujemne `Int` z `NSError.code`);
/// domeny Mach i OSStatus też niosą `kern_return_t`/`IOReturn`; każda inna (np. błąd bez `NSError` z inicjatora,
/// który zwrócił nil) = `kIOReturnError`.
public enum IOReturnBridge {
  public static let machDomain = "NSMachErrorDomain"
  public static let osStatusDomain = "NSOSStatusErrorDomain"

  public static func code(domain: String, code: Int, hostDomain: String) -> Int32 {
    guard domain == hostDomain || domain == machDomain || domain == osStatusDomain else { return IOReturnCode.error }
    return Int32(truncatingIfNeeded: code)
  }
}

// MARK: - status i powrót do Compat

extension DirectUSBState {
  /// Urządzenie trzymane albo w drodze do sesji (nie `absent`/`busy`/`fault`).
  public var isLive: Bool {
    switch self {
    case .absent, .busy, .fault: return false
    default: return true
    }
  }

  /// Można wysyłać klatki.
  public var acceptsFrames: Bool { self == .authenticated || self == .streaming }
}

/// Status sesji dla wątku właściciela: stan + diagnostyka bez treści (klasy, etapy, liczby).
public struct DirectUSBReport: Equatable, Sendable {
  public var state: DirectUSBState
  public var device: USBDeviceInfo?
  public var framesSent: Int
  /// `DirectUSBError.description`: etap, kod IOReturn, długości — nigdy bajty transferu.
  public var lastError: String?
  /// „v5 chip128 fmt0x10 720×720@60” z odpowiedzi 160 B.
  public var params: String?

  public init(
    state: DirectUSBState, device: USBDeviceInfo? = nil, framesSent: Int = 0, lastError: String? = nil,
    params: String? = nil
  ) {
    self.state = state
    self.device = device
    self.framesSent = framesSent
    self.lastError = lastError
    self.params = params
  }

  public static let idle = DirectUSBReport(state: .absent)

  public static func summary(_ p: DeviceParams) -> String {
    "v\(p.version) chip\(p.chipID) fmt" + String(format: "0x%02x", p.mediaFormat) + " \(p.width)×\(p.height)@\(p.fps)"
  }

  /// K0-35b (WP2-11 → WP2-19): stan 1:1 (`DisplayLinkState(_:)`), powierzchnia `.offscreen(panel)` przy
  /// `authenticated`/`streaming` i w trakcie odzysku (okno 720 × 720 poza ekranami ma żyć dalej, żeby pierwsza klatka
  /// po odzysku była świeża; WP2-20), inaczej `.none`; diagnostyka dla Stanu (WP2-16).
  public func transportStatus(panel: PixelSize) -> DisplayTransportStatus {
    let surface: DisplaySurface
    switch state {
    case .authenticated, .streaming, .recovering: surface = .offscreen(pixels: panel)
    default: surface = .none
    }
    var d: [String: String] = ["backend": "direct", "frames": "\(framesSent)"]
    if let device { d["device"] = DisplayDeviceInfo(device).description }
    if let lastError { d["error"] = lastError }
    if let params { d["params"] = params }
    return DisplayTransportStatus(state: DisplayLinkState(state), surface: surface, diagnostics: d)
  }
}

/// Powrót do Compat (D3 §8.4 pkt 7) — kiedy DirectUSB nie da obrazu, a Compat tak.
public enum DirectUSBFallback {
  /// Właściciel z `ensureExclusive`, przy którym nie wracamy do Compat (decyzja użytkownika: „Przejmij”).
  public static let legacyOwner = "Ekranik (stary)"
  /// Właściciel z przerwanego oczekiwania (`close` w trakcie `ensureExclusive`) — sesja i tak jest zamykana.
  public static let cancelledOwner = "przerwane"
  /// Właściciel, gdy UsbDisplay nie zamknął się w 10 s.
  public static let usbDisplayOwner = "UsbDisplay"

  /// Przyczyna powrotu albo nil (bez powrotu).
  public static func reason(for s: DirectUSBState) -> DisplayFault? {
    switch s {
    case let .fault(f):
      return DisplayFault(f)
    case let .busy(owner) where owner != legacyOwner && owner != cancelledOwner:
      return .unknown("busy:\(owner)")
    default:
      return nil
    }
  }
}

// MARK: - wykonawca sesji

public final class DirectUSBDriver {
  /// Wyłączność przed `open` (D3 §8.4 pkt 1); token unieważnia `close`. Wołane na kolejce sesji.
  public typealias Exclusive = (DirectUSBCancelToken) -> DirectUSBOwnership

  public let profile: DirectUSBProfile

  // Wątek właściciela.
  /// Ostatni dostarczony status (po `close`: `idle`).
  public private(set) var report = DirectUSBReport.idle
  public private(set) var isOpen = false
  /// Każda zmiana stanu sesji (wątek właściciela).
  public var onStatus: ((DirectUSBReport) -> Void)?
  /// Prośba o powrót do Compat — najwyżej raz na `open` (wątek właściciela).
  public var onFallback: ((DisplayFault) -> Void)?
  /// Linie dziennika (wątek właściciela): klasy i liczby.
  public var onLog: ((String) -> Void)?
  private var ownerEpoch = 0
  private var openedDevice: USBDeviceInfo?
  private var token = DirectUSBCancelToken()

  private let link: USBLink
  private let executor: DirectUSBExecutor
  private let auth: AuthConfig
  private let exclusive: Exclusive
  private let devices: () -> [USBDeviceInfo]
  private let clock: DirectUSBClock

  // Kolejka sesji.
  private var session: DirectUSBSession?
  private var queueEpoch = 0
  /// Ostatni stan wysłany do właściciela (także syntetyczny: `detected` w odstępie, `recovering` po utracie).
  private var exported: DirectUSBState = .absent
  /// Urządzenie zniknęło od ostatniej udanej sesji → następna sesja po odstępie stabilizacji.
  private var lossSeen = false
  /// Nieudane cykle odzysku od ostatniej udanej klatki (D3 §8.4 pkt 6: próba = kroki 2–5, czyli do `streaming`;
  /// samo `authenticated` serii nie zeruje — inaczej urządzenie, które przechodzi AUTH i pada na każdej klatce,
  /// dawałoby nieskończony cykl odzysku).
  private var streak = 0
  private var needsResend = false
  private var removing = false
  private var fallbackSent = false
  private var lastFrame: Data?
  private var streamed = 0

  // Wspólne (blokada): jedna oczekująca klatka i licznik klatek zapisanych bez błędu.
  private let lock = NSLock()
  private var pending: Data?
  private var drainScheduled = false
  private var sentTotal = 0

  /// - Parameters:
  ///   - link: warstwa USB (aplikacja: `IOUSBHostLink`, testy: `FakeUSBLink`); wołana wyłącznie z kolejki sesji.
  ///   - devices: pasywna enumeracja dla wątku właściciela (IORegistry, bez otwierania); musi być bezpieczna wątkowo.
  public init(
    link: USBLink, executor: DirectUSBExecutor, profile: DirectUSBProfile = .moduleONE, auth: AuthConfig = .vendor,
    ensureExclusive: @escaping Exclusive, devices: @escaping () -> [USBDeviceInfo],
    clock: @escaping DirectUSBClock = DirectUSBClocks.monotonic
  ) {
    self.link = link
    self.executor = executor
    self.profile = profile
    self.auth = auth
    self.exclusive = ensureExclusive
    self.devices = devices
    self.clock = clock
  }

  // MARK: wątek właściciela

  /// Pasywnie, bez otwierania (`DisplayTransport.enumerate`).
  public func enumerate() -> [USBDeviceInfo] { devices() }

  /// Klatki zapisane bez błędu od ostatniego `open` (dowolny wątek; raport niesie liczbę z chwili zmiany stanu).
  public var framesSent: Int {
    lock.lock()
    defer { lock.unlock() }
    return sentTotal
  }

  /// Początek sesji (asynchronicznie; stan przez `onStatus`). Ponowne `open` tego samego urządzenia w trakcie żywej
  /// sesji nic nie robi; po `absent`/`fault`/`busy` zaczyna nową sesję (nowy uchwyt, nowe uwierzytelnienie).
  public func open(_ device: USBDeviceInfo) {
    if isOpen, openedDevice?.registryID == device.registryID, report.state.isLive {
      emitLog("usb.session open bez skutku: sesja żywa (\(report.state))")
      return
    }
    ownerEpoch += 1
    let e = ownerEpoch
    isOpen = true
    openedDevice = device
    token.cancel()
    let t = DirectUSBCancelToken()
    token = t
    lock.lock()
    pending = nil
    sentTotal = 0
    lock.unlock()
    executor.async { [weak self] in self?.qOpen(epoch: e, token: t) }
  }

  /// Klatka do wysłania: asercja przed kolejką (rzuca `DirectUSBError.frame`), potem jedna w locie + jedna najnowsza
  /// oczekująca. Klatka przyjęta w stanie bez wysyłki (łączenie, odzysk) czeka na `authenticated`.
  public func submit(_ jpeg: Data, pixels: PixelSize) throws {
    guard isOpen else { throw DirectUSBError.state(verb: "sendFrame", state: "closed") }
    try JPEGFrameCheck.validate(jpeg, pixels: pixels, panel: profile.panel, maxBytes: profile.maxFrameBytes)
    lock.lock()
    pending = jpeg
    let schedule = !drainScheduled
    drainScheduled = true
    lock.unlock()
    if schedule { executor.async { [weak self] in self?.qDrain() } }
  }

  /// Zwolnienie urządzenia: po powrocie uchwyt i interfejs są zwolnione (K0-35). Przerywa oczekiwanie na zamknięcie
  /// UsbDisplay; blokuje najwyżej na czas jednej operacji USB w toku. Idempotentne.
  public func close() {
    guard isOpen else { return }
    isOpen = false
    ownerEpoch += 1
    let e = ownerEpoch
    openedDevice = nil
    token.cancel()
    lock.lock()
    pending = nil
    lock.unlock()
    executor.sync {
      queueEpoch = e
      session?.close()
      session = nil
      exported = .absent
      lastFrame = nil
      lossSeen = false
      streak = 0
      needsResend = false
    }
    report = .idle
  }

  // MARK: dowolny wątek

  /// `kIOMessageServiceIsTerminated` otwartego urządzenia (IOUSBHost, własna kolejka powiadomień). Dotyczy tylko
  /// urządzenia bieżącej sesji (spóźnione powiadomienie po starym uchwycie nie zamyka nowej sesji).
  public func deviceRemoved(registryID: UInt64) {
    executor.async { [weak self] in
      guard let self, let s = self.session, s.device?.registryID == registryID else { return }
      self.removing = true
      s.deviceRemoved()
      self.removing = false
      self.qAfterStep(self.queueEpoch)
    }
  }

  // MARK: kolejka sesji

  private func qOpen(epoch e: Int, token t: DirectUSBCancelToken) {
    queueEpoch = e
    session?.close()  // ponowne `open` po `absent` bez `close`: stary uchwyt na pewno zwolniony
    let exclusive = self.exclusive
    let s = DirectUSBSession(link: link, profile: profile, auth: auth, ensureExclusive: { exclusive(t) }, clock: clock)
    s.onStateChange = { [weak self] st in self?.qChanged(epoch: e, st) }
    session = s
    exported = .absent
    fallbackSent = false
    streak = 0
    if lossSeen {
      needsResend = true
      qPublish(e, .detected)
      qLog("usb.session po utracie urządzenia: odstęp \(profile.recoveryDelayMs) ms przed sesją")
      executor.asyncAfter(ms: profile.recoveryDelayMs) { [weak self] in self?.qConnect(epoch: e) }
    } else {
      qConnect(epoch: e)
    }
  }

  private func qConnect(epoch e: Int) {
    guard e == queueEpoch, let s = session, s.state == .absent || s.state == .detected else { return }
    _ = try? s.connect()  // rzuca tylko przy złym stanie (sprawdzonym wyżej); błędy I/O zmieniają stan
    qAfterStep(e)
  }

  /// `onStateChange` sesji (synchronicznie, w trakcie jej operacji).
  private func qChanged(epoch e: Int, _ st: DirectUSBState) {
    guard e == queueEpoch else { return }
    if st == .absent, !removing, case .link(let le, _, _)? = session?.lastError, le.isGone {
      return  // utrata z błędu transferu: `absent` albo odzysk rozstrzyga `qAfterStep`
    }
    qPublish(e, st)
  }

  /// Po każdym kroku sesji (połączenie, odzysk, klatka, odłączenie).
  private func qAfterStep(_ e: Int) {
    guard e == queueEpoch, let s = session else { return }
    switch s.state {
    case .authenticated:
      lossSeen = false
      lock.lock()
      if needsResend, pending == nil, let last = lastFrame { pending = last }
      lock.unlock()
      needsResend = false
      qScheduleDrain()
    case .streaming:
      streak = 0
    case let .recovering(n):
      streak += 1
      guard streak <= profile.maxRecoveryAttempts else { return qGiveUp(e, s) }
      needsResend = true
      qLog("usb.session odzysk \(n)/\(profile.maxRecoveryAttempts) za \(profile.recoveryDelayMs) ms: \(s.lastError.map { "\($0)" } ?? "?")")
      executor.asyncAfter(ms: profile.recoveryDelayMs) { [weak self] in
        guard let self, e == self.queueEpoch, let s = self.session, s.state == .recovering(attempt: n) else { return }
        _ = try? s.recover()
        self.qAfterStep(e)
      }
    case .absent:
      qResolveAbsent(e, s)
    case .fault, .busy:
      qFallback(e, s.state)
    case .detected, .claimed:
      break
    }
  }

  /// `absent` z błędu transferu przy urządzeniu wciąż widocznym w rejestrze → nowa sesja po odstępie (≤ 3 razy);
  /// inaczej `absent` dla właściciela (koordynator zapomina urządzenie, nowe pojawienie się = nowe `open`).
  private func qResolveAbsent(_ e: Int, _ s: DirectUSBSession) {
    guard exported != .absent else { return }
    let gone: Bool
    if case .link(let le, _, _)? = s.lastError { gone = le.isGone } else { gone = false }
    if gone, streak < profile.maxRecoveryAttempts, !devices().isEmpty {
      streak += 1
      needsResend = true
      let n = streak
      qPublish(e, .recovering(attempt: n))
      qLog("usb.session utrata uchwytu przy obecnym urządzeniu: nowa sesja \(n)/\(profile.maxRecoveryAttempts) za \(profile.recoveryDelayMs) ms")
      executor.asyncAfter(ms: profile.recoveryDelayMs) { [weak self] in self?.qConnect(epoch: e) }
    } else if gone, !devices().isEmpty {
      // Kolejne sesje kończą się utratą uchwytu, choć urządzenie jest: bez restartów w ciemno → fault.
      let st = DirectUSBState.fault(.protocolError("gone-while-present"))
      qPublish(e, st)
      qFallback(e, st)
    } else {
      qPublish(e, .absent)
    }
  }

  /// Seria odzysków bez udanej klatki przekroczyła limit: `fault` z przyczyną ostatniego błędu (bez restartów
  /// w ciemno; uchwyt jest już zwolniony przez automat), potem prośba o powrót do Compat.
  private func qGiveUp(_ e: Int, _ s: DirectUSBSession) {
    let st = DirectUSBState.fault(s.lastError.map(DirectUSBSession.fault(for:)) ?? .unknown("recover"))
    qLog("usb.session \(profile.maxRecoveryAttempts) odzysków bez udanej klatki — \(st)")
    qPublish(e, st)
    qFallback(e, st)
  }

  private func qFallback(_ e: Int, _ st: DirectUSBState) {
    guard !fallbackSent, let f = DirectUSBFallback.reason(for: st) else { return }
    fallbackSent = true
    qLog("usb.fallback → compat: \(f)")
    executor.deliver { [weak self] in
      guard let self, self.ownerEpoch == e, self.isOpen else { return }
      self.onFallback?(f)
    }
  }

  private func qScheduleDrain() {
    lock.lock()
    let schedule = pending != nil && !drainScheduled
    if schedule { drainScheduled = true }
    lock.unlock()
    if schedule { executor.async { [weak self] in self?.qDrain() } }
  }

  /// Jedna klatka w locie: pętla na kolejce bierze zawsze najnowszą oczekującą; `submit` w trakcie wysyłki tylko
  /// podmienia oczekującą. Bez stanu wysyłki klatka zostaje (pójdzie po `authenticated`).
  private func qDrain() {
    while true {
      lock.lock()
      guard let s = session, s.state.acceptsFrames, let f = pending else {
        drainScheduled = false
        lock.unlock()
        return
      }
      pending = nil
      lock.unlock()
      let e = queueEpoch
      let t0 = clock()
      _ = try? s.sendFrame(f)  // rzuca tylko zły stan / klatkę przed I/O (sprawdzone wyżej i w `submit`)
      lastFrame = f
      if s.state == .streaming {
        lock.lock()
        if e == queueEpoch { sentTotal += 1 }
        lock.unlock()
        streamed += 1
        if streamed % 100 == 1 {
          qLog("usb.frame {bytes: \(f.count), ms: \(String(format: "%.1f", (clock() - t0) * 1000)), sent: \(s.framesSent)}")
        }
      }
      qAfterStep(e)
    }
  }

  /// Stan dla właściciela; ten sam stan drugi raz (np. `detected` z odstępu, potem z sesji) bez ponownego wysłania.
  private func qPublish(_ e: Int, _ st: DirectUSBState) {
    guard st != exported else { return }
    exported = st
    if st == .absent { lossSeen = true }
    let s = session
    let r = DirectUSBReport(
      state: st, device: s?.device, framesSent: s?.framesSent ?? 0, lastError: s?.lastError.map { "\($0)" },
      params: s?.params.map(DirectUSBReport.summary))
    executor.deliver { [weak self] in
      guard let self, self.ownerEpoch == e else { return }
      self.report = r
      self.onStatus?(r)
    }
  }

  private func qLog(_ s: String) {
    executor.deliver { [weak self] in self?.onLog?(s) }
  }

  private func emitLog(_ s: String) { onLog?(s) }
}
