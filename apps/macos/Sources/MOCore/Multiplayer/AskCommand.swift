// Etap 4, `/ask` z terminala: „Install /ask” w People pod wcięciem. Jeden klik zakłada polecenie `modularos` (gdy go
// nie ma, `dockd agent-link install`), skill `/ask` i hook dla Claude Code (`dockd ask-link install`) i włącza pytania
// agentów tego Maca (`POST agent/settings {agentAsks:true}`); „Undo” cofa skill, hook i przełącznik (polecenie
// `modularos` zostaje: zakłada je też Connect). Czysta logika bez AppKit: wywołania CLI i usługi są wstrzykiwane
// (testy: atrapy, bez procesów, bez prawdziwego HOME).
import Foundation

/// Wynik `dockd ask-link … --json`.
public struct AskLinkState: Equatable, Sendable {
  /// `installed`, `unchanged`, `uninstalled`, `nothing-to-remove`, `ok`, `not-installed`, `partial`, `refused`, `error`.
  public var result: String
  /// Skill: `installed`, `outdated`, `missing`, `edited`, `foreign`.
  public var skill: String?
  /// Hook: `installed`, `missing`, `not-supported`.
  public var hook: String?
  public init(result: String, skill: String?, hook: String?) { self.result = result; self.skill = skill; self.hook = hook }

  public static func decode(_ data: Data) throws -> AskLinkState {
    guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], o["schema"] as? Int == 1,
          let r = o["result"] as? String else { throw DaemonJSONError.notJSON }
    return AskLinkState(result: r, skill: o["skill"] as? String, hook: o["hook"] as? String)
  }

  /// `/ask` działa (skill nasz i aktualny; hook jest albo ten Claude Code go nie zna).
  public var installed: Bool { result == "ok" || ((result == "installed" || result == "unchanged") && skill == "installed") }

  /// Wartość `ask.command` polecenia `modularos` z odczytu `status`: `installed`, `not installed` albo `partial`
  /// (część brakuje albo zmieniona ręcznie); inny wynik (odmowa, błąd) = nil, bez zgadywania.
  public var commandWord: String? {
    switch result {
    case "ok": return "installed"
    case "not-installed": return "not installed"
    case "partial": return "partial"
    default: return nil
    }
  }
}

public enum AskLinkCommand: String, Sendable { case install, uninstall, status }

extension DaemonCLI {
  /// `dockd ask-link <install|uninstall|status> --json`. Blokuje — tylko poza wątkiem głównym.
  public func askLink(_ c: AskLinkCommand) -> Result<AskLinkState, DaemonCLIFailure> {
    let r = runner.run(executable: location.node, arguments: [location.dockd, "ask-link", c.rawValue, "--json"],
                       environment: environment, cwd: cwd, timeoutMs: timeoutMs, maxBytes: maxBytes)
    if let e = r.error { return .failure(.launchFailed(e)) }
    if r.timedOut { return .failure(.timeout) }
    if r.truncated { return .failure(.tooBig) }
    guard let exit = r.exit else { return .failure(.noExit) }
    let code: Int32
    switch exit {
    case let .code(x): code = x
    case let .signal(s): return .failure(.signal(s))
    }
    do { return .success(try AskLinkState.decode(r.stdout)) } catch { return .failure(.decode(.notJSON, exit: code)) }
  }
}

/// Wiersz „/ask” w People: co pokazać i co robi klik.
public final class AskCommandModel {
  public enum Phase: Equatable, Sendable {
    /// Stan jeszcze nieznany (nic nie stoi).
    case unknown
    /// Nie zainstalowane: „Install /ask” i jedno zdanie.
    case offer
    case working
    /// Po instalacji w tej sesji powierzchni: zdanie i „Undo”.
    case done
    /// Zainstalowane wcześniej: nic nie stoi.
    case installed
    case failed(String)
  }

  public static let button = "Install /ask"
  public static let offerLine = "Lets Claude ask people here: /ask NAME question."
  public static let doneLine = "/ask is on. In Claude, type /ask NAME question."
  public static let working = "Installing /ask…"
  public static let undo = "Undo"
  public static let failedLine = "/ask didn’t install. Try again in a moment."
  public static let refusedLine = "A file named ask in your Claude settings isn’t from modularOS, so /ask stayed off."

  public struct Deps {
    /// `ask-link` (nil = brak CLI usługi). Blokuje.
    public var askLink: (AskLinkCommand) -> Result<AskLinkState, DaemonCLIFailure>?
    /// Polecenie `modularos` jest (`agent-link status`); nil = nieznane. Blokuje.
    public var commandInstalled: () -> Bool?
    /// `agent-link install`; true = jest. Blokuje.
    public var installCommand: () -> Bool
    /// `POST agent/settings {agentAsks}`; done(true) = zapisane.
    public var agentAsks: (Bool, @escaping (Bool) -> Void) -> Void
    public var background: (@escaping () -> Void) -> Void
    public var main: (@escaping () -> Void) -> Void
    public init(askLink: @escaping (AskLinkCommand) -> Result<AskLinkState, DaemonCLIFailure>?, commandInstalled: @escaping () -> Bool?,
                installCommand: @escaping () -> Bool, agentAsks: @escaping (Bool, @escaping (Bool) -> Void) -> Void,
                background: @escaping (@escaping () -> Void) -> Void, main: @escaping (@escaping () -> Void) -> Void) {
      self.askLink = askLink; self.commandInstalled = commandInstalled; self.installCommand = installCommand
      self.agentAsks = agentAsks; self.background = background; self.main = main
    }
  }

  public private(set) var phase: Phase = .unknown
  public var changed: () -> Void = {}
  private let deps: Deps

  public init(deps: Deps) { self.deps = deps }

  /// Odczyt stanu (People otwarte): `ask-link status`; nic nie zapisuje.
  public func refresh() {
    guard phase == .unknown || phase == .offer || phase == .installed else { return }
    deps.background { [deps] in
      let r = deps.askLink(.status)
      deps.main { [weak self] in
        guard let self, self.phase != .working, self.phase != .done else { return }
        switch r {
        case let .success(s)?: self.phase = s.result == "ok" ? .installed : .offer
        default: self.phase = .unknown
        }
        self.changed()
      }
    }
  }

  /// Klik „Install /ask” (People, Settings › Multiplayer) albo „Install /ask” na karcie `do ask.install`: polecenie (gdy
  /// go nie ma), skill i hook, potem przełącznik pytań agentów. `done(true)` = zainstalowane i włączone; w toku inna
  /// instalacja = `done(false)` od razu, bez drugiego przebiegu.
  public func install(done: ((Bool) -> Void)? = nil) {
    guard phase != .working else { done?(false); return }
    phase = .working
    changed()
    deps.background { [deps] in
      if deps.commandInstalled() != true, !deps.installCommand() {
        deps.main { [weak self] in self?.finish(.failed(Self.failedLine), done, false) }
        return
      }
      let r = deps.askLink(.install)
      deps.main { [weak self] in
        guard let self else { return }
        switch r {
        case let .success(s)? where s.result == "installed" || s.result == "unchanged":
          self.deps.agentAsks(true) { [weak self] ok in self?.finish(ok ? .done : .failed(Self.failedLine), done, ok) }
        case let .success(s)? where s.result == "refused": self.finish(.failed(Self.refusedLine), done, false)
        default: self.finish(.failed(Self.failedLine), done, false)
        }
      }
    }
  }

  /// „Undo” w People, „Remove /ask” w Settings › Multiplayer albo `do ask.uninstall`: przełącznik wyłączony od razu,
  /// potem skill i hook zdjęte. Z polecenia (`force`) także wtedy, gdy ten widok nie zna jeszcze stanu (np. People nigdy
  /// nie otwarte) albo instalacja jest częściowa; `ask-link uninstall` bez naszych plików to `nothing-to-remove`.
  public func uninstall(force: Bool = false, done: ((Bool) -> Void)? = nil) {
    guard phase != .working, force || phase == .done || phase == .installed else { done?(false); return }
    phase = .working
    changed()
    deps.agentAsks(false) { [weak self] _ in
      guard let self else { return }
      self.deps.background { [deps = self.deps] in
        let r = deps.askLink(.uninstall)
        deps.main { [weak self] in
          if case .success? = r { self?.finish(.offer, done, true) } else { self?.finish(.failed(Self.failedLine), done, false) }
        }
      }
    }
  }

  /// Odczyt `ask.command` dla polecenia `modularos` (`ask-link status`, w tle); nil = nie wiadomo. Stanu wiersza nie
  /// zmienia.
  public func commandWord(_ done: @escaping (String?) -> Void) {
    deps.background { [deps] in
      let w: String?
      if case let .success(s)? = deps.askLink(.status) { w = s.commandWord } else { w = nil }
      deps.main { done(w) }
    }
  }

  private func finish(_ p: Phase, _ done: ((Bool) -> Void)? = nil, _ ok: Bool = false) {
    phase = p
    changed()
    done?(ok)
  }
}
