// Strażnik wejścia Multiplayera: przy włączonym Multiplayerze aplikacja
// sprawdza wejście z Tailscale (port 8443) zamiast je pamiętać, sama je odtwarza i pokazuje jedną prawdziwą linię
// zdrowia. Bez AppKit: proces, zegar, kolejki i pamięć ustawień są wstrzykiwane (testy w `MultiplayerServeGuardTests`).
//
// Zasady, które ten plik pilnuje:
//   · odczyt to wyłącznie `status --json` i `serve status --json` (tylko odczyt), binarka z listy
//     `MultiplayerServe.candidates`, środowisko `MultiplayerServe.environment()`, limit `TailscaleProbe.timeout`;
//   · naprawa to jedno, stałe polecenie `MultiplayerServe.onArguments` (przez `MultiplayerServeModel.turnOn()`),
//     wyłącznie przy odczycie `.missing`; przerwy między próbami 0 s, 1 min, 5 min, 15 min, potem co 15 min; udana
//     naprawa (potwierdzona odczytem), `kick()` i wybudzenie zerują przerwę;
//   · `.foreign` (8443 prowadzi gdzie indziej) i `.unknown` (nieczytelny wynik) niczego nie zmieniają;
//   · przy wyłączonym Multiplayerze i przy znaczniku `serveGuardOffKey` nic nie biegnie (ani odczyt, ani naprawa);
//   · stan zdrowia pochodzi wyłącznie z odczytu: zapamiętane `multiplayer.serveTurnedOnHere` nigdy nie daje
//     „Reachable” (zdarzenie z 9.12: znacznik był, wejścia nie było);
//   · wyłączenie Multiplayera gestem (`switched(false)`) zdejmuje tylko port 8443 i tylko wtedy, gdy znacznik mówi,
//     że wejście otwarto stąd;
//   · do dziennika trafiają tylko klasy.
import Foundation

/// Jedna linia zdrowia pod przełącznikiem Multiplayera.
public enum MPEntranceHealth: Equatable, Sendable {
  /// Multiplayer wyłączony: linii nie ma.
  case off
  /// Wejście trzymane zamknięte poleceniem `modularos` (`serveGuardOffKey`).
  case closed
  /// Pierwszy odczyt w toku.
  case checking
  case reachable
  /// Naprawa w toku albo czeka na następną próbę.
  case fixing
  case tailscaleMissing
  case needsLogin
  case foreign
  /// Naprawa się nie udała: zdanie z przyczyną (szczegóły pod „Show details” z poleceniem do skopiowania).
  case failed(String)
  case unknown

  public enum Copy {
    public static let reachable = "Reachable"
    public static let fixing = "Fixing the connection…"
    public static let checking = "Checking the connection…"
    public static let tailscaleMissing = "Tailscale isn’t running"
    public static let needsLogin = "Sign in to Tailscale"
    public static let foreign = "Port 8443 is used by something else on this Mac"
    public static let failed = "Can’t open the entrance"
    public static let details = "Show details"
    public static let unknown = "Can’t check the connection right now"
    public static let closed = "Entrance closed"
    public static let open = "Open"
    /// Naprawa zgłosiła sukces, ale odczyt nadal nie widzi wejścia.
    public static let notOpened = "Tailscale said yes, but the entrance still isn’t there. Run this once in Terminal instead:"
  }

  /// Tekst linii (nil = bez linii).
  public var text: String? {
    switch self {
    case .off: return nil
    case .closed: return Copy.closed
    case .checking: return Copy.checking
    case .reachable: return Copy.reachable
    case .fixing: return Copy.fixing
    case .tailscaleMissing: return Copy.tailscaleMissing
    case .needsLogin: return Copy.needsLogin
    case .foreign: return Copy.foreign
    case .failed: return Copy.failed
    case .unknown: return Copy.unknown
    }
  }

  /// Słowo przycisku przy linii (nil = bez przycisku).
  public var button: String? {
    switch self {
    case .failed: return Copy.details
    case .closed: return Copy.open
    default: return nil
    }
  }

  /// Ton linii: zwykły przy „Reachable” i w toku, bursztyn przy wszystkim, co wymaga uwagi.
  public var tone: MPTone {
    switch self {
    case .reachable, .checking, .fixing, .off, .closed: return .tx2
    case .tailscaleMissing, .needsLogin, .foreign, .failed, .unknown: return .amber
    }
  }

  /// Słowo do dziennika (klasa, bez treści).
  public var logClass: String {
    switch self {
    case .off: return "off"
    case .closed: return "closed"
    case .checking: return "checking"
    case .reachable: return "reachable"
    case .fixing: return "fixing"
    case .tailscaleMissing: return "tailscale-missing"
    case .needsLogin: return "needs-login"
    case .foreign: return "foreign"
    case .failed: return "failed"
    case .unknown: return "unknown"
    }
  }
}

/// Wynik jednego odczytu: Tailscale nie jest połączony albo stan wejścia.
public enum MPEntranceObservation: Equatable, Sendable {
  case tailscale(TailscaleState)
  case entrance(MPEntranceProbe)
}

public final class MultiplayerServeGuard {
  /// Ustawienie aplikacji: wejście trzymane zamknięte poleceniem `modularos` (`reach off`). Brak = strażnik działa.
  public static let serveGuardOffKey = "multiplayer.serveGuardOff"
  /// Odczyt co 5 minut przy włączonym Multiplayerze.
  public static let period: TimeInterval = 300
  /// Przerwa przed kolejną naprawą po n-tej próbie (n = 0…; dalej ostatnia wartość).
  public static let backoff: [TimeInterval] = [0, 60, 300, 900]

  public private(set) var health: MPEntranceHealth = .off
  public var onChange: (() -> Void)?
  /// Wiersz polecenia wejścia (`turnOn` przy naprawie, `turnOff` przy wyłączeniu Multiplayera i `reach off`).
  public let serve: MultiplayerServeModel

  private let runner: TailscaleRunner
  private let candidates: [String]
  private let isExecutable: (String) -> Bool
  private let isEnabled: () -> Bool
  private let store: FlagStorage?
  private let now: () -> Date
  private let background: (@escaping () -> Void) -> Void
  private let main: (@escaping () -> Void) -> Void
  private let log: (String) -> Void

  private var enabled = false
  private var busy = false
  private var again = false
  private var repairing = false
  /// Następny odczyt ma potwierdzić naprawę (polecenie skończyło się kodem 0).
  private var verifying = false
  /// Próby naprawy od ostatniego zerowania.
  public private(set) var attempts = 0
  private var nextRepair: Date?
  private var nextCheck: Date?
  private var lastFailure: String?

  public init(runner: TailscaleRunner = ProcessTailscaleRunner(), candidates: [String] = MultiplayerServe.candidates,
              isExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
              store: FlagStorage? = nil, now: @escaping () -> Date = Date.init,
              background: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .utility).async(execute: $0) },
              main: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
              log: @escaping (String) -> Void = { _ in }, isEnabled: @escaping () -> Bool) {
    self.runner = runner
    self.candidates = candidates
    self.isExecutable = isExecutable
    self.isEnabled = isEnabled
    self.store = store
    self.now = now
    self.background = background
    self.main = main
    self.log = log
    serve = MultiplayerServeModel(runner: runner, candidates: candidates, isExecutable: isExecutable,
                                  background: background, main: main, log: log, store: store)
    serve.onChange = { [weak self] in self?.serveChanged() }
  }

  /// Wejście trzymane zamknięte poleceniem `modularos`.
  public var heldClosed: Bool { store?.object(forKey: Self.serveGuardOffKey) as? Bool == true }

  // MARK: wejścia

  /// Zmiana stanu Multiplayera (`MultiplayerController.onChange`, dodatek, start): włączenie = odczyt od razu
  /// z wyzerowaną przerwą, wyłączenie = koniec odczytów i linii (bez zdejmowania wejścia: to robi tylko gest).
  public func update() {
    let on = isEnabled()
    guard on != enabled else { return }
    enabled = on
    if on {
      resetBackoff()
      check()
    } else {
      nextCheck = nil
      set(.off)
    }
  }

  /// Wyraźne szturchnięcie (gest Multiplayera, „Create invite link”, „Connect”, `reach on`): odczyt od razu
  /// z wyzerowaną przerwą.
  public func kick() {
    resetBackoff()
    enabled = isEnabled()
    if enabled { check() } else { set(.off) }
  }

  /// Wybudzenie Maca: jak `kick()`.
  public func woke() { kick() }

  /// Zmiana sieci: odczyt od razu; naprawa tylko, gdy przyszła jej kolej.
  public func networkChanged() {
    enabled = isEnabled()
    if enabled { check() }
  }

  /// Takt zegara aplikacji (co kilkadziesiąt sekund): odczyt, gdy przyszła jego kolej (5 min albo termin naprawy).
  public func tick() {
    let on = isEnabled()
    if on != enabled { return update() }
    guard enabled, let due = nextCheck, now() >= due else { return }
    check()
  }

  /// Gest przełącznika Multiplayera. Włączenie zdejmuje zamknięcie poleceniem i szturcha strażnika. Wyłączenie zdejmuje
  /// port 8443 wyłącznie wtedy, gdy znacznik mówi, że wejście otwarto stąd.
  public func switched(_ on: Bool) {
    if on {
      store?.removeObject(forKey: Self.serveGuardOffKey)
      kick()
      return
    }
    enabled = false
    nextCheck = nil
    set(.off)
    if store?.object(forKey: MultiplayerServeModel.serveOnKey) as? Bool == true {
      log("mp.entrance close")
      serve.turnOff()
    }
  }

  /// `modularos` `reach off` / `reach on`: zamknięcie zapisuje znacznik i zdejmuje port 8443 (jedyna droga, żeby
  /// wejście stało zamknięte przy włączonym Multiplayerze); otwarcie zdejmuje znacznik i szturcha strażnika.
  public func hold(closed: Bool) {
    if closed {
      store?.set(true, forKey: Self.serveGuardOffKey)
      nextCheck = nil
      set(.closed)
      serve.turnOff()
    } else {
      store?.removeObject(forKey: Self.serveGuardOffKey)
      kick()
    }
  }

  // MARK: odczyt i naprawa

  private func resetBackoff() {
    attempts = 0
    nextRepair = nil
    lastFailure = nil
  }

  private func check() {
    guard enabled else { return }
    if heldClosed { nextCheck = nil; return set(.closed) }
    if busy || repairing { again = true; return }
    busy = true
    if health == .off || health == .closed { set(.checking) }
    nextCheck = now().addingTimeInterval(Self.period)
    let runner = self.runner, candidates = self.candidates, isExecutable = self.isExecutable
    background { [weak self] in
      let o = Self.observe(runner: runner, candidates: candidates, isExecutable: isExecutable)
      self?.main {
        guard let self else { return }
        self.busy = false
        self.handle(o)
        if self.again {
          self.again = false
          self.check()
        }
      }
    }
  }

  private func handle(_ o: MPEntranceObservation) {
    let verify = verifying
    verifying = false
    guard enabled, !heldClosed else { return }
    switch o {
    case let .tailscale(s):
      log("mp.entrance tailscale=\(s.rawValue)")
      set(s == .needsLogin ? .needsLogin : .tailscaleMissing)
    case .entrance(.ok):
      log("mp.entrance ok")
      resetBackoff()
      set(.reachable)
    case .entrance(.foreign):
      log("mp.entrance foreign")
      set(.foreign)
    case .entrance(.unknown):
      log("mp.entrance unknown")
      set(.unknown)
    case .entrance(.missing):
      log("mp.entrance missing")
      if verify { lastFailure = MPEntranceHealth.Copy.notOpened }
      if let due = nextRepair, now() < due {
        set(lastFailure.map { .failed($0) } ?? .fixing)
        if let c = nextCheck, c > due { nextCheck = due }
        return
      }
      repair()
    }
  }

  private func repair() {
    guard serve.state != .working else { again = true; return }
    let step = Self.backoff[min(attempts + 1, Self.backoff.count - 1)]
    attempts += 1
    nextRepair = now().addingTimeInterval(step)
    nextCheck = nextRepair
    repairing = true
    log("mp.entrance repair n=\(attempts)")
    set(.fixing)
    serve.turnOn()
  }

  private func serveChanged() {
    guard repairing else { return }
    switch serve.state {
    case .working, .idle, .off: return
    case .on:
      repairing = false
      verifying = true
      check()
    case let .failed(t):
      repairing = false
      lastFailure = t
      if enabled, !heldClosed { set(.failed(t)) }
    }
    if again, !busy, !repairing {
      again = false
      check()
    }
  }

  private func set(_ h: MPEntranceHealth) {
    guard h != health else { return }
    health = h
    onChange?()
  }

  /// Jeden odczyt (blokuje do 2 × limit; wołać poza wątkiem głównym): `status --json`, a przy połączonym Tailscale
  /// także `serve status --json`. Nic nie zmienia.
  public static func observe(runner: TailscaleRunner, candidates: [String] = MultiplayerServe.candidates,
                             isExecutable: (String) -> Bool) -> MPEntranceObservation {
    guard let bin = MultiplayerServe.binary(in: candidates, isExecutable: isExecutable) else { return .tailscale(.none) }
    let env = MultiplayerServe.environment()
    guard let st = runner.run(path: bin, args: TailscaleProbe.args, env: env, timeout: TailscaleProbe.timeout) else {
      return .tailscale(.installed)
    }
    let ts = TailscaleProbe.state(fromStatusJSON: st.out) ?? .installed
    guard ts == .connected else { return .tailscale(ts) }
    let name = TailscaleProbe.selfDNSName(fromStatusJSON: st.out)
    guard let s = runner.run(path: bin, args: TailscaleProbe.serveStatusArgs, env: env, timeout: TailscaleProbe.timeout),
          s.status == 0 else { return .entrance(.unknown) }
    return .entrance(TailscaleProbe.entrance(fromServeStatusJSON: s.out, selfName: name))
  }
}
