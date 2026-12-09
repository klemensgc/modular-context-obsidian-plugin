// Skutek prośby o start usługi w aplikacji: czysta funkcja reguły `ReadyAppStart.onStartRequest` i stanu nadzorcy oraz
// wykonanie skutku przez podane akcje. `AppDelegate` podaje wyłącznie akcje (zgoda gestem, okno „Get started”, start,
// ponowienie); które z nich zadziała, rozstrzyga ta funkcja. Przed gestem menu paska, Settings i menu główne otwierają
// okno „Get started” i NIGDY nie uruchamiają usługi.
import Foundation

public enum ServiceStartEffect: Equatable, Sendable {
  /// Gest „Start modularOS” w oknie „Get started” (albo „Start” w oknie Set Up): zgoda, potem start przez nadzorcę.
  case allowByGesture
  /// Prośba spoza okna przed gestem: okno „Get started” z krokiem 1, bez startu.
  case showGetStarted
  /// Usługa może ruszyć, nadzorca stoi: pierwszy start.
  case startSupervisor
  /// Usługa może ruszyć, nadzorca już pracował: ponowienie.
  case retrySupervisor
  /// Wybór wobec budowy ze źródeł nierozstrzygnięty albo „keep the source build”: nic.
  case none

  /// `supervisorStopped` = nadzorca w stanie „stopped” (jeszcze nie startował albo zatrzymany).
  public static func of(_ start: ReadyAppStart, source: ServiceStartSource, supervisorStopped: Bool) -> ServiceStartEffect {
    switch start.onStartRequest(from: source) {
    case .allowByGesture: return .allowByGesture
    case .openGetStarted: return .showGetStarted
    case .ignore: return .none
    case .start: return supervisorStopped ? .startSupervisor : .retrySupervisor
    }
  }

  /// Akcje aplikacji; każda robi dokładnie jedną rzecz.
  public struct Actions {
    public var allowByGesture: () -> Void
    public var showGetStarted: () -> Void
    public var start: () -> Void
    public var retry: () -> Void

    public init(allowByGesture: @escaping () -> Void, showGetStarted: @escaping () -> Void,
                start: @escaping () -> Void, retry: @escaping () -> Void) {
      self.allowByGesture = allowByGesture; self.showGetStarted = showGetStarted; self.start = start; self.retry = retry
    }
  }

  /// Wykonanie skutku: jedna akcja albo żadna.
  public func run(_ a: Actions) {
    switch self {
    case .allowByGesture: a.allowByGesture()
    case .showGetStarted: a.showGetStarted()
    case .startSupervisor: a.start()
    case .retrySupervisor: a.retry()
    case .none: break
    }
  }

  /// Prośba o start: skutek z reguły i jego wykonanie.
  @discardableResult
  public static func request(_ start: ReadyAppStart, source: ServiceStartSource, supervisorStopped: Bool,
                             actions: Actions) -> ServiceStartEffect {
    let e = of(start, source: source, supervisorStopped: supervisorStopped)
    e.run(actions)
    return e
  }
}
