// Klik w agenta w widgecie → jego terminal (UX1 P1): terminal w Obsidianie, nie osobne okno tablicy. „Answer” i „Show log” nie otwierają już okna
// tablicy: `POST /api/focus {"id", "open": false}` do demona (`X-MC-Dock: 1`, JSON), który:
//   · terminal w pluginie Obsidiana → host `focus` (revealLeaf + switchTo + okno Obsidiana na pierwszy plan),
//     odpowiedź `{ok:true, result:"focused", app:"obsidian"}` — aplikacja dodatkowo aktywuje Obsidiana (`app`),
//   · sesja w Terminal.app (tty) → istniejący `focusTab` (`app:"terminal"`), inna aplikacja-gospodarz → `app:"other"`,
//   · brak terminala (sesja w tle, zamknięta, nieznana) → `elsewhere` / 404 `gone`; z `open:false` demon NIE otwiera
//     nowego terminala `claude attach` ani okna Terminala — widget pokazuje krótką informację w wierszu Glauki.
// KLIK: klik w agenta otwiera jego terminal; ciało niesie `resume: true` —
// zamknięta sesja wznawia się w nowym terminalu Obsidiana (bez okna Terminal.app); host Obsidiana w karencji demon
// ponawia do 3 s; rozmowa aplikacji Codex otwiera się linkiem `codex://threads/<id>` (`app:"codex"`). Pole `reason`
// odpowiedzi daje jedno zdanie przy odmowie (sesja w tle, zamknięty terminal, zgoda Automatyzacji, sam Codex bez
// rozmowy). Demon bez `reason` (starszy) = dawne zachowanie.
// Czysta logika (ciało, wynik, tekst) + klient z wstrzykiwanym `Post` (testy bez sieci).
import Foundation

/// Wynik kliknięcia.
public enum AgentFocusOutcome: Equatable, Sendable {
  /// Terminal agenta jest na wierzchu; `app` = aplikacja hosta z odpowiedzi (`obsidian`, `terminal`, `other`, nil).
  case focused(app: String?)
  /// Agent nie ma terminala (albo już go nie ma).
  case noTerminal
  /// Odmowa z klasą demona (`reason`): jedno konkretne zdanie zamiast „No terminal” (KLIK).
  case declined(reason: String)
  /// Demon nie odpowiedział (brak połączenia, limit czasu, inny błąd).
  case unreachable
}

public enum AgentFocus {
  public static let path = "/api/focus"
  /// Demon może czekać do 3 s na hosta w karencji, a wznowienie to do 5 s RPC hosta.
  public static let timeoutMs = 9_000

  public static let noTerminalText = "No terminal for this agent."
  public static let unreachableText = "Can't reach your agents right now."
  // KLIK: zdania przy odmowie z klasą demona (`reason`).
  public static let backgroundText = "This agent runs in the background, without a terminal."
  public static let terminalClosedText = "Its terminal was closed. The session still runs."
  public static let automationText = "Allow modularOS to control Terminal: System Settings › Privacy & Security › Automation."
  public static let codexAppText = "Opened Codex, but not this conversation."
  /// FOLLOW C-7: sesja z aplikacji Claude — demon wyciąga Claude na wierzch, ale nie zna linku do rozmowy.
  public static let claudeAppText = "Opened Claude, but not this conversation."
  public static let reconnectingText = "Obsidian is reconnecting. Try again in a moment."
  public static let transcriptGoneText = "Can't resume: the session transcript is gone."
  /// ODMOWY (16.11): peer guard odmówił otwarcia (`reason: "agent-caller"`) — to samo zdanie co przy 403 akcji widgetu.
  public static let agentCallerText = WidgetCommands.agentCallerText

  /// Klasy `reason`, które mają własne zdanie (reszta = `noTerminalText`).
  static let declineTexts: [String: String] = [
    "background": backgroundText, "terminal-closed": terminalClosedText, "automation": automationText,
    "codex-app": codexAppText, "claude-app": claudeAppText, "reconnecting": reconnectingText, "transcript-gone": transcriptGoneText,
    "agent-caller": agentCallerText,
  ]

  /// `{"id": …, "open": false, "resume": true}` — istniejący terminal albo wznowienie zamkniętej sesji w Obsidianie.
  public static func body(agentId: String) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["id": agentId, "open": false, "resume": true], options: [.sortedKeys])) ?? Data()
  }

  /// Odpowiedź demona → wynik. 200 + `result` focused/opened = terminal (albo rozmowa Codexa); 404 albo
  /// `elsewhere`/`gone` = odmowa — z `reason` o własnym zdaniu `.declined`, inaczej `.noTerminal`.
  public static func outcome(status: Int?, body: Data) -> AgentFocusOutcome {
    guard let status else { return .unreachable }
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let result = o?["result"] as? String
    if status == 200, result == "focused" || result == "opened" { return .focused(app: o?["app"] as? String) }
    if status == 404 || result == "gone" || result == "elsewhere" {
      if let r = o?["reason"] as? String, declineTexts[r] != nil { return .declined(reason: r) }
      return .noTerminal
    }
    return .unreachable
  }

  /// Zdanie dla wiersza Glauki; nil = nic do powiedzenia (terminal jest na wierzchu).
  public static func notice(_ o: AgentFocusOutcome) -> String? {
    switch o {
    case .focused: return nil
    case .noTerminal: return noTerminalText
    case let .declined(reason): return declineTexts[reason] ?? noTerminalText
    case .unreachable: return unreachableText
    }
  }

  /// Klasa wyniku do dziennika aplikacji (bez identyfikatorów).
  public static func logClass(_ o: AgentFocusOutcome) -> String {
    switch o {
    case .focused: return "ok"
    case .noTerminal: return "no-terminal"
    case let .declined(reason): return declineTexts[reason] != nil ? "declined reason=\(reason)" : "no-terminal"
    case .unreachable: return "unreachable"
    }
  }

  /// Aplikacja do aktywacji po stronie Maca (identyfikator pakietu); nil = demon / host zrobił to sam.
  public static func bundleToActivate(_ o: AgentFocusOutcome) -> String? {
    if case let .focused(app) = o, app == "obsidian" { return "md.obsidian" }
    return nil
  }
}

/// Klient `POST /api/focus`; `done` na wątku, na którym `Post` je woła (żywy: główny).
public final class AgentFocusClient {
  public typealias Post = (_ path: String, _ body: Data, _ done: @escaping (_ status: Int?, _ body: Data) -> Void) -> Void

  private let post: Post

  public init(post: @escaping Post) { self.post = post }

  /// Żywe żądanie przez `LocalHTTP` na port demona czytany przy każdym kliknięciu; wynik na wątku głównym.
  public static func live(port: @escaping () -> Int) -> AgentFocusClient {
    AgentFocusClient { path, body, done in
      LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                               headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body,
                               timeoutMs: AgentFocus.timeoutMs) { r in
        DispatchQueue.main.async {
          switch r {
          case let .response(status, data): done(status, data)
          case .failed: done(nil, Data())
          }
        }
      }
    }
  }

  public func focus(agentId: String, done: @escaping (AgentFocusOutcome) -> Void) {
    post(AgentFocus.path, AgentFocus.body(agentId: agentId)) { status, body in
      done(AgentFocus.outcome(status: status, body: body))
    }
  }
}
