// Koordynator transportu obrazu — logika wyboru i kolejności (D3 v2 §8.1–8.2, §3.7, K0-35; WP2-11).
// `CoordinatorPolicy` = czysty automat (zdarzenie → stan + efekty), `CoordinatorRunner` = wykonawca efektów nad
// `Port` (domknięcia nad prawdziwymi transportami w `moduleONE/Display/DisplayCoordinator.swift`, nad atrapami
// w `CoordinatorPolicyTests`), ze skrzynką zdarzeń bez ponownego wejścia — jak `SupervisorPolicy`/`DaemonSupervisor`.
//
// Zasady (D3 §8.1, K0-35):
//   · dokładnie jeden backend jest właścicielem urządzenia (`phase` trzyma jeden rodzaj), backendy się wykluczają;
//   · przełączenie = `close(stary)` → POTWIERDZENIE zwolnienia (`closed`) → dopiero wtedy `enumerate`/`open(nowy)`;
//     kolejne prośby o przełączenie, `start`, `retry` i zdarzenia urządzenia w trakcie zamykania niczego nie otwierają
//     (zmieniają najwyżej cel po potwierdzeniu) — „drugi open przed potwierdzeniem odrzucony”;
//   · status od transportu, który nie jest właścicielem (spóźniony po przełączeniu), jest ignorowany;
//   · bez restartów w ciemno: po `fault` (także po nieudanym `open`) urządzenia nie otwiera się ponownie samo,
//     tylko przez `retry()`, a `retry()` jest przyjmowane wyłącznie z `fault` i `busy` (= `close` → potwierdzenie →
//     nowy `open`: nowy uchwyt i nowe uwierzytelnienie); odłączenie (`absent`) zapomina urządzenie, więc ponowne
//     podłączenie otwiera je od nowa (nowa sesja, nie „wznowienie”);
//   · uśpienie/wybudzenie (D3 §3.7): po wybudzeniu `retry`, jeśli backend był w `streaming` przed uśpieniem
//     i jest teraz w `fault`/`busy`; inaczej ponowna enumeracja;
//   · wybór spoza zarejestrowanych backendów (DirectUSB przed WP2-19) → `usbDisplayCompat` z linią w dzienniku.
// Wszystko na jednej kolejce (główna w aplikacji); `CoordinatorRunner` nie jest bezpieczny wątkowo.
import Foundation

public struct CoordinatorPolicy: Equatable, Sendable {
  /// Kto trzyma urządzenie.
  public enum Phase: Equatable, Sendable {
    /// Żaden backend (przed `start`, po `stop`).
    case idle
    /// Właściciel `kind` (otwarty albo czekający na urządzenie).
    case active(DisplayTransportKind)
    /// `close(kind)` wysłane, czekamy na potwierdzenie; potem `open(next)` albo koniec (`next == nil`, `stop`).
    case closing(DisplayTransportKind, next: DisplayTransportKind?)
  }

  public enum Event: Equatable, Sendable {
    /// Start z wybranym backendem (`display.backend`).
    case start(DisplayTransportKind)
    /// Zmiana backendu w locie (Ustawienia → Moduł).
    case select(DisplayTransportKind)
    case stop
    /// Jawne ponowienie (Stan, menu, kreator).
    case retry
    /// `ModuleDevice`: zmiana obecności USB modułu.
    case presenceChanged
    /// Wynik `enumerate()` właściciela.
    case enumerated(DisplayTransportKind, [DisplayDeviceInfo])
    /// `onStateChange` transportu.
    case status(DisplayTransportKind, DisplayTransportStatus)
    /// `open`/`authenticate` rzuciło.
    case openFailed(DisplayTransportKind, DisplayFault)
    /// Potwierdzenie zwolnienia urządzenia po `close`.
    case closed(DisplayTransportKind)
    case willSleep
    case didWake
  }

  public enum Effect: Equatable, Sendable {
    case enumerate(DisplayTransportKind)
    /// `open(device)` + `authenticate()` właściciela.
    case open(DisplayTransportKind, DisplayDeviceInfo)
    case close(DisplayTransportKind)
    /// Status właściciela dla panelu modułu (`nil` = brak właściciela: panel schowany).
    case surface(DisplayTransportKind?, DisplayTransportStatus)
    /// `stop` zakończony (budzi oczekujących).
    case stopped
    case log(String)
  }

  /// Werdykt dla wołającego (`retry()` zwraca, czy przyjęto).
  public enum Verdict: Equatable, Sendable {
    case accepted
    /// Bez skutku (stan bez zmian albo zdarzenie od nie-właściciela).
    case ignored
    /// Zapamiętane na po potwierdzeniu `close` (nic nie otwiera teraz).
    case deferred
    case rejected(String)
  }

  public let available: Set<DisplayTransportKind>
  public private(set) var phase: Phase = .idle
  /// Status właściciela (po `close` i bez właściciela: `idle`).
  public private(set) var link: DisplayTransportStatus = .idle
  /// Urządzenie otwarte przez właściciela (nil = czeka na urządzenie albo odłączone).
  public private(set) var device: DisplayDeviceInfo?
  /// Ostatni wybór wołającego (przed rozwiązaniem dostępności).
  public private(set) var selected: DisplayTransportKind?
  private var streamingAtSleep = false

  public init(available: Set<DisplayTransportKind>) {
    self.available = available
  }

  /// Właściciel urządzenia (także w trakcie zamykania).
  public var owner: DisplayTransportKind? {
    switch phase {
    case .idle: return nil
    case let .active(k), let .closing(k, _): return k
    }
  }

  /// Właściciel aktywny (nie zamykany).
  public var active: DisplayTransportKind? {
    if case let .active(k) = phase { return k }
    return nil
  }

  /// Backend, który naprawdę ruszy: wybrany, jeśli zarejestrowany, inaczej Compat.
  public func resolve(_ k: DisplayTransportKind) -> DisplayTransportKind {
    available.contains(k) || !available.contains(.usbDisplayCompat) ? k : .usbDisplayCompat
  }

  public mutating func handle(_ e: Event) -> (Verdict, [Effect]) {
    switch e {
    case let .start(k): return start(k)
    case let .select(k): return select(k)
    case .stop: return stop()
    case .retry: return retry(reason: "retry")
    case .presenceChanged:
      guard let k = active else { return (.ignored, []) }
      return (.accepted, [.enumerate(k)])
    case let .enumerated(k, list): return enumerated(k, list)
    case let .status(k, s): return status(k, s)
    case let .openFailed(k, f):
      guard active == k else { return (.ignored, []) }
      link = DisplayTransportStatus(state: .fault(f), surface: .none, diagnostics: link.diagnostics)
      return (.accepted, [.log("display.link \(k.logName) open nieudany: \(f)"), .surface(k, link)])
    case let .closed(k): return closed(k)
    case .willSleep:
      streamingAtSleep = link.state == .streaming
      return (.ignored, [])
    case .didWake:
      defer { streamingAtSleep = false }
      guard let k = active else { return (.ignored, []) }
      if streamingAtSleep && link.state.isRetryable { return retry(reason: "wybudzenie") }
      return (.accepted, [.enumerate(k)])
    }
  }

  // MARK: przejścia

  private mutating func start(_ k: DisplayTransportKind) -> (Verdict, [Effect]) {
    switch phase {
    case .idle:
      selected = k
      let r = resolve(k)
      return (.accepted, activate(r, note: r == k ? "start" : "start (\(k.logName) niedostępny)"))
    case .active, .closing:
      return select(k)
    }
  }

  private mutating func select(_ k: DisplayTransportKind) -> (Verdict, [Effect]) {
    selected = k
    let r = resolve(k)
    switch phase {
    case .idle:
      return (.ignored, [])
    case let .active(a):
      guard a != r else { return (.ignored, []) }
      phase = .closing(a, next: r)
      return (.accepted, [.log("display.backend \(a.logName) → \(r.logName): zamykam \(a.logName)"), .close(a)])
    case let .closing(a, next):
      guard next != r else { return (.ignored, []) }
      phase = .closing(a, next: r)
      return (.deferred, [.log("display.backend po zwolnieniu \(a.logName) → \(r.logName)")])
    }
  }

  private mutating func stop() -> (Verdict, [Effect]) {
    switch phase {
    case .idle:
      return (.accepted, [.stopped])
    case let .active(a):
      phase = .closing(a, next: nil)
      return (.accepted, [.log("display.coordinator stop: zamykam \(a.logName)"), .close(a)])
    case let .closing(a, next):
      guard next != nil else { return (.ignored, []) }
      phase = .closing(a, next: nil)
      return (.deferred, [.log("display.coordinator stop po zwolnieniu \(a.logName)")])
    }
  }

  private mutating func retry(reason: String) -> (Verdict, [Effect]) {
    guard case let .active(a) = phase else {
      return (.rejected("\(reason): brak aktywnego backendu"), [])
    }
    guard link.state.isRetryable else {
      return (.rejected("\(reason): tylko z fault/busy, jest \(link.state)"), [])
    }
    phase = .closing(a, next: a)
    return (.accepted, [.log("display.link \(a.logName) \(reason) z \(link.state): nowy uchwyt"), .close(a)])
  }

  private mutating func enumerated(_ k: DisplayTransportKind, _ list: [DisplayDeviceInfo]) -> (Verdict, [Effect]) {
    guard active == k else { return (.ignored, []) }
    if let d = device, !list.contains(d) { device = nil }
    guard device == nil, let first = list.first else { return (.ignored, []) }
    // Po `fault`/`busy` bez jawnego `retry` nic się samo nie otwiera (D3 §8.1).
    guard !link.state.isRetryable else { return (.ignored, []) }
    device = first
    return (.accepted, [.log("display.link \(k.logName) open \(first)"), .open(k, first)])
  }

  private mutating func status(_ k: DisplayTransportKind, _ s: DisplayTransportStatus) -> (Verdict, [Effect]) {
    guard active == k else { return (.ignored, []) }
    var fx: [Effect] = []
    if s.state != link.state { fx.append(.log("display.link \(k.logName) \(link.state) → \(s.state)")) }
    link = s
    if s.state == .absent { device = nil }
    // Każdy status właściciela trafia do panelu (Compat: także przy tym samym stanie — ramka ekranu mogła się zmienić).
    fx.append(.surface(k, s))
    return (.accepted, fx)
  }

  private mutating func closed(_ k: DisplayTransportKind) -> (Verdict, [Effect]) {
    guard case let .closing(a, next) = phase, a == k else { return (.ignored, []) }
    device = nil
    link = .idle
    var fx: [Effect] = [.surface(nil, .idle)]
    if let n = next {
      fx += activate(n, note: n == a ? "ponowne otwarcie" : "po zwolnieniu \(a.logName)")
    } else {
      phase = .idle
      fx += [.log("display.coordinator zatrzymany"), .stopped]
    }
    return (.accepted, fx)
  }

  private mutating func activate(_ k: DisplayTransportKind, note: String) -> [Effect] {
    phase = .active(k)
    device = nil
    link = .idle
    return [.log("display.backend \(k.logName) — \(note)"), .enumerate(k)]
  }
}

/// Migawka koordynatora dla obserwatorów (menu statusu, Stan, `ViewerLease`).
public struct CoordinatorSnapshot: Equatable, Sendable {
  public let phase: CoordinatorPolicy.Phase
  public let owner: DisplayTransportKind?
  public let status: DisplayTransportStatus
  public let device: DisplayDeviceInfo?

  public init(_ p: CoordinatorPolicy) {
    phase = p.phase
    owner = p.owner
    status = p.link
    device = p.device
  }

  public func indicator(imageProof: Bool) -> DisplayIndicator {
    guard case let .active(k) = phase else { return .absent }
    return DisplayIndicator.of(kind: k, state: status.state, imageProof: imageProof)
  }
}

/// Wykonawca efektów `CoordinatorPolicy` nad `Port`. Zdarzenia z efektów (np. synchroniczne potwierdzenie `close`)
/// trafiają do skrzynki i są obsługiwane po bieżącym — automat nigdy nie wchodzi w siebie ponownie. Obrona w głąb:
/// `open` dla innego rodzaju niż ten, który trzyma urządzenie bez potwierdzonego `close`, jest odrzucany przed
/// wywołaniem portu (nie powinien wystąpić — automat go nie wysyła).
public final class CoordinatorRunner {
  public struct Port {
    public var enumerate: (DisplayTransportKind) -> [DisplayDeviceInfo]
    /// `open(device)` + `authenticate()`; błąd → `openFailed` z `DisplayTransportError.fault` (inne → `.unknown`).
    public var open: (DisplayTransportKind, DisplayDeviceInfo) throws -> Void
    /// `close()` + potwierdzenie zwolnienia przez wywołanie `done` (synchronicznie albo później).
    public var close: (DisplayTransportKind, _ done: @escaping () -> Void) -> Void
    public var surface: (DisplayTransportKind?, DisplayTransportStatus) -> Void
    public var log: (String) -> Void

    public init(
      enumerate: @escaping (DisplayTransportKind) -> [DisplayDeviceInfo],
      open: @escaping (DisplayTransportKind, DisplayDeviceInfo) throws -> Void,
      close: @escaping (DisplayTransportKind, _ done: @escaping () -> Void) -> Void,
      surface: @escaping (DisplayTransportKind?, DisplayTransportStatus) -> Void,
      log: @escaping (String) -> Void
    ) {
      self.enumerate = enumerate
      self.open = open
      self.close = close
      self.surface = surface
      self.log = log
    }
  }

  public private(set) var policy: CoordinatorPolicy
  public var snapshot: CoordinatorSnapshot { CoordinatorSnapshot(policy) }
  /// Po każdej zmianie migawki (przed obudzeniem oczekujących na `stop`).
  public var onChange: ((CoordinatorSnapshot) -> Void)?

  let port: Port
  private var mailbox: [CoordinatorPolicy.Event] = []
  private var draining = false
  private var stopWaiters: [() -> Void] = []
  /// Rodzaj, którego `open` wykonano, a `close` jeszcze nie potwierdzono (obrona w głąb).
  public private(set) var holder: DisplayTransportKind?

  public init(available: Set<DisplayTransportKind>, port: Port) {
    self.policy = CoordinatorPolicy(available: available)
    self.port = port
  }

  /// Zdarzenie do automatu. Wywołane w trakcie obsługi innego (z efektu) czeka w skrzynce i zwraca `.deferred`.
  @discardableResult
  public func send(_ e: CoordinatorPolicy.Event) -> CoordinatorPolicy.Verdict {
    mailbox.append(e)
    guard !draining else { return .deferred }
    draining = true
    defer { draining = false }
    var first: CoordinatorPolicy.Verdict?
    while !mailbox.isEmpty {
      let ev = mailbox.removeFirst()
      let before = snapshot
      let (verdict, effects) = policy.handle(ev)
      if first == nil { first = verdict }
      var stopped = false
      for f in effects {
        if case .stopped = f { stopped = true } else { execute(f) }
      }
      let after = snapshot
      if after != before { onChange?(after) }
      if stopped { wakeStopWaiters() }
    }
    return first ?? .ignored
  }

  /// `stop` z potwierdzeniem: `completion` po zwolnieniu urządzenia i publikacji migawki (`phase == .idle`).
  public func stop(completion: (() -> Void)? = nil) {
    if let completion { stopWaiters.append(completion) }
    send(.stop)
  }

  private func wakeStopWaiters() {
    let w = stopWaiters
    stopWaiters = []
    w.forEach { $0() }
  }

  private func execute(_ f: CoordinatorPolicy.Effect) {
    switch f {
    case let .log(s):
      port.log(s)
    case let .enumerate(k):
      let list = port.enumerate(k)
      send(.enumerated(k, list))
    case let .open(k, d):
      if let h = holder, h != k {
        port.log("display.coordinator odmowa: open \(k.logName) przy niezwolnionym \(h.logName)")
        return
      }
      holder = k
      do {
        try port.open(k, d)
      } catch let e as DisplayTransportError {
        send(.openFailed(k, e.fault))
      } catch {
        send(.openFailed(k, .unknown(String(describing: type(of: error)))))
      }
    case let .close(k):
      var confirmed = false
      port.close(k) { [weak self] in
        guard let self, !confirmed else { return }
        confirmed = true
        if self.holder == k { self.holder = nil }
        self.send(.closed(k))
      }
    case let .surface(k, s):
      port.surface(k, s)
    case .stopped:
      break    // obsługiwane w `send` po publikacji migawki
    }
  }
}
