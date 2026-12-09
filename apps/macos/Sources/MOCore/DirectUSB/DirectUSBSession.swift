// DirectUSB · automat transportu (K0-35, D3 v2 §8.1/§8.4; WP2-18) nad `USBLink`.
// Stany 1:1 z `DisplayLinkState` z D3 §8.2 (typ wspólny dla obu backendów powstaje w WP2-11; tu lokalny
// `DirectUSBState`, odwzorowanie w WP2-19):
//
//   absent ──enumerate/connect──▶ detected ──(wyłączność)──▶ busy(owner)              ◀── retry() ──┐
//      ▲                            │ open → setConfiguration(1) → claim(0)                          │
//      │ odłączenie                 ▼          (kIOReturnExclusiveAccess → busy("nieznany"))         │
//      ├──────────────────────── claimed ── control IN 0xC0/0 (160 B; zły format/rozmiar → fault) ──┤
//      │                            ▼ AUTH_DEV / AUTH_HOST                                           │
//      │                      authenticated ── pierwsza udana klatka ──▶ streaming                    │
//      │                            │ błąd transferu (auth albo klatka)                              │
//      │                            ▼                                                                │
//      └──── recover(): brak ── recovering(1…3): close → nowy uchwyt → pełna sesja ── 3× źle ──▶ fault
//
// Zasady: bez wątków, bez sleep i bez pętli ponowień (odstęp między próbami odzysku — `profile.recoveryDelayMs`,
// E10-lite: ~1,5 s stabilizacji — odmierza wołający, WP2-19); po `fault` tylko `retry()` albo `close()`;
// ponowne połączenie = nowy uchwyt i nowa sesja uwierzytelnienia (bez „wznawiania”); jedna klatka w locie.
// Błędy I/O nie są rzucane — zmieniają stan i `lastError`; rzucane są tylko błędy wołającego (zły czasownik,
// klatka odrzucona przed I/O), wtedy stan i urządzenie bez zmian. Nie jest bezpieczny wątkowo (jedna kolejka).
import Foundation

/// Przyczyna `fault` — podzbiór `DisplayFault` z D3 §8.2 (te same przypadki i ładunki).
public enum DirectUSBFault: Equatable, Sendable {
  case accessDenied(code: Int32)
  case protocolError(String)
  case timeout(stage: String)
  case unknown(String)
}

/// Stany cyklu życia połączenia (= `DisplayLinkState` z D3 §8.2).
public enum DirectUSBState: Equatable, Sendable, CustomStringConvertible {
  case absent, detected
  case busy(owner: String)
  case claimed, authenticated, streaming
  case recovering(attempt: Int)
  case fault(DirectUSBFault)

  public var description: String {
    switch self {
    case .absent: return "absent"
    case .detected: return "detected"
    case .busy(let o): return "busy(\(o))"
    case .claimed: return "claimed"
    case .authenticated: return "authenticated"
    case .streaming: return "streaming"
    case .recovering(let n): return "recovering(\(n))"
    case .fault(let f): return "fault(\(f))"
    }
  }
}

/// Wynik sprawdzenia wyłączności przed `open` (D3 §8.4 pkt 1). Wykonawca w aplikacji (WP2-19): działający
/// `com.artinchip.usbdisplay` → `terminate()` i czekanie ≤ 10 s → `.free`; stary Ekranik → `.busy("Ekranik (stary)")`.
public enum DirectUSBOwnership: Equatable, Sendable {
  case free
  case busy(owner: String)
}

/// Profil transportu modułu (E03/E04/E07, K0-35/K0-35a). Pola zbieżne z `DeviceProfile.moduleONE` z D3 §8.2 (WP2-11).
public struct DirectUSBProfile: Equatable, Sendable {
  public var vid: UInt16 = 0x33C3
  public var pid: UInt16 = 0x0E05
  public var configuration: UInt8 = 1
  public var interface: UInt8 = 0
  public var epOut: UInt8 = 0x01
  public var epIn: UInt8 = 0x81
  public var maxPacket = 512
  public var panel = PixelSize(width: 720, height: 720)
  /// K0-35a: kawałki 16 KB w aplikacji (badania zostają przy 4096).
  public var chunkBytes = 16 * 1024
  public var controlTimeoutMs = 1000
  public var bulkTimeoutMs = 1000
  /// Łączny budżet jednej klatki (nagłówek + JPEG); E07: ~2 ms na 40 KB.
  public var frameDeadlineMs = 2000
  public var maxFrameBytes = 4 * 1024 * 1024
  public var maxRecoveryAttempts = 3
  /// Zalecany odstęp przed `recover()` (E10-lite: urządzenie stabilizuje się ~1,5 s po powrocie).
  public var recoveryDelayMs = 1500

  public init() {}
  public static let moduleONE = DirectUSBProfile()
}

public final class DirectUSBSession {
  public let profile: DirectUSBProfile
  public private(set) var state: DirectUSBState = .absent
  /// Ostatni błąd (klasa i etap, bez treści) — dla Stanu i dziennika.
  public private(set) var lastError: DirectUSBError?
  public private(set) var device: USBDeviceInfo?
  public private(set) var params: DeviceParams?
  public private(set) var authReport: AuthReport?
  public private(set) var framesSent = 0
  /// Wywoływane przy każdej zmianie stanu, synchronicznie (przekazanie na główną kolejkę robi WP2-19).
  public var onStateChange: ((DirectUSBState) -> Void)?

  let link: USBLink
  let auth: AuthConfig
  let ensureExclusive: () -> DirectUSBOwnership
  let clock: DirectUSBClock
  var handleOpen = false
  var nextFrameID: UInt16 = 0

  public init(
    link: USBLink, profile: DirectUSBProfile = .moduleONE, auth: AuthConfig = .vendor,
    ensureExclusive: @escaping () -> DirectUSBOwnership = { .free },
    clock: @escaping DirectUSBClock = DirectUSBClocks.monotonic
  ) {
    self.link = link
    self.profile = profile
    self.auth = auth
    self.ensureExclusive = ensureExclusive
    self.clock = clock
  }

  // MARK: czasowniki

  /// Pasywna enumeracja (bez otwierania). Zmienia tylko `absent` ↔ `detected`.
  @discardableResult
  public func enumerate() -> [USBDeviceInfo] {
    let found = link.enumerate(vid: profile.vid, pid: profile.pid)
    if state == .absent, !found.isEmpty { set(.detected) }
    if state == .detected, found.isEmpty { set(.absent) }
    return found
  }

  /// Pełna sesja: enumeracja → wyłączność → open → setConfiguration(1) → claim(0) → parametry → AUTH.
  /// Dozwolone z `absent` i `detected`.
  @discardableResult
  public func connect() throws -> DirectUSBState {
    guard state == .absent || state == .detected else { throw DirectUSBError.state(verb: "connect", state: "\(state)") }
    return session(attempt: 0)
  }

  /// Jedna próba odzysku z `recovering(n)`: nowy uchwyt i pełna sesja. Sukces → `authenticated`;
  /// porażka → `recovering(n + 1)`, a po `maxRecoveryAttempts` → `fault`; brak urządzenia → `absent`.
  @discardableResult
  public func recover() throws -> DirectUSBState {
    guard case .recovering(let n) = state else { throw DirectUSBError.state(verb: "recover", state: "\(state)") }
    return session(attempt: n)
  }

  /// Jawne ponowienie po `fault` albo `busy` (D3 §8.1: bez restartów w ciemno). Zaczyna od nowej sesji.
  @discardableResult
  public func retry() throws -> DirectUSBState {
    switch state {
    case .fault, .busy: break
    default: throw DirectUSBError.state(verb: "retry", state: "\(state)")
    }
    closeHandle()
    set(.absent)
    return session(attempt: 0)
  }

  /// Nagłówek 20 B + JPEG kawałkami `chunkBytes`; dozwolone z `authenticated` i `streaming`.
  /// Klatka odrzucona przed I/O (`EMPTY`, `TOO_LARGE`, `NO_SOI`, `NO_EOI`) → rzuca, stan bez zmian.
  /// Błąd transferu → `recovering(1)` (zniknięcie urządzenia → `absent`); klatka nie jest ponawiana.
  @discardableResult
  public func sendFrame(_ jpeg: Data) throws -> DirectUSBState {
    guard state == .authenticated || state == .streaming else {
      throw DirectUSBError.state(verb: "sendFrame", state: "\(state)")
    }
    try validateFrame(jpeg)
    let header = try FrameHeader.image(length: jpeg.count, frameID: Int(nextFrameID))
    let deadline = DirectUSBDeadline(clock: clock, budgetMs: profile.frameDeadlineMs)
    let write: (Data, Int) throws -> Int = { [link, profile] data, t in try link.bulkWrite(endpoint: profile.epOut, data, timeoutMs: t) }
    do {
      try directUSBWriteAll(
        header.bytes, chunk: DirectUSBWire.headerLength, timeoutMs: profile.bulkTimeoutMs, deadline: deadline,
        stage: "frame_header", write: write)
      try directUSBWriteAll(
        jpeg, chunk: profile.chunkBytes, timeoutMs: profile.bulkTimeoutMs, deadline: deadline, stage: "frame_payload",
        write: write)
    } catch let e as DirectUSBError {
      fail(e, attempt: 0)
      return state
    }
    nextFrameID = nextFrameID &+ 1
    framesSent += 1
    lastError = nil
    set(.streaming)
    return state
  }

  /// Odłączenie (`kIOTerminatedNotification`): zwolnienie uchwytu → `absent`.
  public func deviceRemoved() {
    closeHandle()
    device = nil
    set(.absent)
  }

  /// Zwolnienie urządzenia (przełączenie backendu, wyjście, `fault`). Idempotentne, nigdy nie rzuca;
  /// drugie wywołanie nie dotyka `USBLink`.
  public func close() {
    closeHandle()
    set(.absent)
  }

  // MARK: sesja

  private func session(attempt: Int) -> DirectUSBState {
    let found = link.enumerate(vid: profile.vid, pid: profile.pid)
    guard let d = found.first else {
      device = nil
      set(.absent)
      return state
    }
    device = d
    if attempt == 0 { set(.detected) }
    if case .busy(let owner) = ensureExclusive() {
      set(.busy(owner: owner))
      return state
    }
    params = nil
    authReport = nil
    do {
      try stage("open") { try link.open(d) }
      handleOpen = true
      try stage("set_configuration") { try link.setConfiguration(profile.configuration) }
      try stage("claim") { try link.claim(interface: profile.interface) }
    } catch let e as DirectUSBError {
      if case .link(let le, _, _) = e, le.isExclusive {
        lastError = e
        closeHandle()
        set(.busy(owner: "nieznany"))
        return state
      }
      fail(e, attempt: attempt)
      return state
    } catch {
      fail(.config("\(type(of: error))"), attempt: attempt)
      return state
    }
    set(.claimed)

    // Parametry: bez odczytu w tej samej sesji AUTH_DEV milczy (E05).
    let raw: Data
    do {
      raw = try stage("parameters") {
        try link.controlIn(
          requestType: DirectUSBWire.paramsRequestType, request: DirectUSBWire.paramsRequest, value: 0, index: 0,
          length: DirectUSBWire.paramsWLength, timeoutMs: profile.controlTimeoutMs)
      }
    } catch let e as DirectUSBError {
      fail(e, attempt: attempt)
      return state
    } catch {
      fail(.config("\(type(of: error))"), attempt: attempt)
      return state
    }
    do {
      guard raw.count <= DirectUSBWire.paramsWLength else {
        throw DirectUSBError.backendContract(stage: "parameters", detail: "odpowiedź \(raw.count) B > wLength")
      }
      let p = try DeviceParams.parse(raw)
      try p.validate(panel: profile.panel)
      params = p
    } catch let e as DirectUSBError {
      // Zła długość, inny format albo wymiary ≠ panel: własność urządzenia, ponowienie nic nie da (D3 §8.4 pkt 3).
      lastError = e
      closeHandle()
      set(.fault(.protocolError("params")))
      return state
    } catch {
      fail(.config("\(type(of: error))"), attempt: attempt)
      return state
    }

    let io = AuthIO(
      write: { [link, profile] data, t in try link.bulkWrite(endpoint: profile.epOut, data, timeoutMs: t) },
      read: { [link, profile] n, t in try link.bulkRead(endpoint: profile.epIn, length: n, timeoutMs: t) })
    do {
      authReport = try AuthLogic.run(io, config: auth, clock: clock)
    } catch let e as DirectUSBError {
      switch e {
      case .config, .auth(_, "KEY_SIZE"):
        // Konfiguracja albo zły klucz: przed I/O, deterministycznie → od razu fault.
        lastError = e
        closeHandle()
        set(.fault(.protocolError("auth-config")))
      default:
        fail(e, attempt: attempt)
      }
      return state
    } catch {
      fail(.config("\(type(of: error))"), attempt: attempt)
      return state
    }
    lastError = nil
    set(.authenticated)
    return state
  }

  /// Błąd USB w kroku sesji dostaje etap protokołu.
  private func stage<T>(_ name: String, _ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch let e as USBLinkError {
      throw DirectUSBError.link(e, stage: name, written: 0)
    }
  }

  /// Błąd w trakcie sesji albo klatki: zamknięcie uchwytu, potem `absent` (urządzenie zniknęło),
  /// `fault(.accessDenied)` (brak uprawnień), `recovering(attempt + 1)` albo `fault` po wyczerpaniu prób.
  private func fail(_ e: DirectUSBError, attempt: Int) {
    lastError = e
    closeHandle()
    if case .link(let le, _, _) = e {
      if le.isGone {
        device = nil
        set(.absent)
        return
      }
      if le.isAccessDenied {
        set(.fault(.accessDenied(code: le.code)))
        return
      }
    }
    if attempt >= profile.maxRecoveryAttempts {
      set(.fault(DirectUSBSession.fault(for: e)))
    } else {
      set(.recovering(attempt: attempt + 1))
    }
  }

  /// Przyczyna `fault` bez treści: przekroczony czas → `.timeout(stage)`, reszta → `.protocolError(klasa:etap)`.
  static func fault(for e: DirectUSBError) -> DirectUSBFault {
    if e.isTimeout { return .timeout(stage: e.stage) }
    switch e {
    case .link(let le, let s, _): return .protocolError("usb.\(le.op.rawValue):\(s)")
    case .zeroWrite(let s, _): return .protocolError("zero-write:\(s)")
    case .shortResponse(let s, _, _): return .protocolError("short:\(s)")
    case .backendContract(let s, _): return .protocolError("backend:\(s)")
    case .auth(let phase, let r): return .protocolError("auth\(phase):\(r)")
    case .rsaBlock(let r): return .protocolError("rsa:\(r.rawValue)")
    case .params: return .protocolError("params")
    default: return .unknown(e.stage)
    }
  }

  private func validateFrame(_ jpeg: Data) throws {
    guard !jpeg.isEmpty else { throw DirectUSBError.frame("EMPTY") }
    guard jpeg.count <= profile.maxFrameBytes else { throw DirectUSBError.frame("TOO_LARGE") }
    guard jpeg.count >= 4, jpeg.prefix(2) == Data([0xFF, 0xD8]) else { throw DirectUSBError.frame("NO_SOI") }
    guard jpeg.suffix(2) == Data([0xFF, 0xD9]) else { throw DirectUSBError.frame("NO_EOI") }
  }

  private func closeHandle() {
    guard handleOpen else { return }
    handleOpen = false
    link.close()
  }

  private func set(_ s: DirectUSBState) {
    guard s != state else { return }
    state = s
    onStateChange?(s)
  }
}
