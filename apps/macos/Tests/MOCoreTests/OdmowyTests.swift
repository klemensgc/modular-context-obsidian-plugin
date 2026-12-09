// OdmowyTests: aplikacja otwarta `open` z powłoki agenta dostawała
// 403 `agent-caller` na akcjach widgetu i widziała ogólne „Couldn't send. Try the terminal.”:
//   · 403 `agent-caller` / `peer-unknown` → zdanie z prawdziwym powodem na każdej trasie widgetu;
//   · klik w wiersz z `reason: "agent-caller"` (demon odmówił otwarcia) → to samo zdanie;
//   · start aplikacji usuwa ze swojego środowiska zmienne agenta (same nazwy w logu), zanim cokolwiek uruchomi.
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite struct OdmowyTests {
  private func o(_ status: Int, _ err: String, _ path: String) -> WidgetCommandOutcome {
    WidgetCommands.outcome(status: status, body: (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": err])) ?? Data(),
                           path: path)
  }

  @Test func odmowaPeerGuardMowiPrawde() {
    let trasy = [WidgetCommands.pinPath, WidgetCommands.answerPath, WidgetCommands.permissionPath, WidgetCommands.focusModePath,
                 WidgetCommands.workflowSeenPath, WidgetCommands.dismissPath, WidgetCommands.tidyPath, WidgetCommands.interruptPath,
                 WidgetCommands.focusTabPath]
    for t in trasy {
      #expect(o(403, "agent-caller", t) == .refused(WidgetCommands.agentCallerText), "\(t)")
      #expect(o(403, "peer-unknown", t) == .refused(WidgetCommands.peerUnknownText), "\(t)")
    }
    #expect(WidgetCommands.agentCallerText.contains("Dock or Finder"), "mówi, co zrobić")
    #expect(WidgetCommands.agentCallerText != WidgetCommands.failedText)
    // Inne 403 (np. brak nagłówka) — dawne ogólne zdanie.
    #expect(o(403, "forbidden", WidgetCommands.pinPath) == .refused(WidgetCommands.failedText))
  }

  @Test func klikZOdmowaGuarduToZdanieOAgencie() {
    let body = (try? JSONSerialization.data(withJSONObject: ["ok": true, "result": "elsewhere", "reason": "agent-caller"])) ?? Data()
    let w = AgentFocus.outcome(status: 200, body: body)
    #expect(w == .declined(reason: "agent-caller"))
    #expect(AgentFocus.notice(w) == WidgetCommands.agentCallerText)
    #expect(AgentFocus.logClass(w) == "declined reason=agent-caller")
  }

  @Test func zmienneAgentaRozpoznaneIUsuniete() {
    let env = ["CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SESSION_ID": "s", "MC_TERMINAL_ID": "t",
               "MC_TERM_COLS": "80", "CODEX_SANDBOX": "seatbelt", "TERM_SESSION_ID": "w0", "TERM_PROGRAM": "Apple_Terminal",
               "HOME": "/Users/x", "PATH": "/usr/bin", "LANG": "pl_PL.UTF-8", "MC_DOCK_DIR": "/tmp/d", "CLAUDE_CONFIG_DIR": "/c",
               "ANTHROPIC_API_KEY": "k", "CLAUDE_CODE_": "pusty-przedrostek"]
    var usuniete: [String] = []
    let wynik = AgentEnvironment.scrub(env: env) { usuniete.append($0) }
    let oczekiwane = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CODEX_SANDBOX", "MC_TERMINAL_ID",
                      "MC_TERM_COLS", "TERM_PROGRAM", "TERM_SESSION_ID"]
    #expect(wynik == oczekiwane)
    #expect(usuniete == oczekiwane)
    #expect(AgentEnvironment.guardVisible(env))
    #expect(!AgentEnvironment.guardVisible(["HOME": "/x", "CLAUDE_CODE_SESSION_ID": "s"]))
    // Z Findera: nic do usunięcia, zero linii w logu.
    #expect(AgentEnvironment.scrub(env: ["HOME": "/x", "PATH": "/usr/bin"]) { _ in Issue.record("nic do usunięcia") } == [])
    #expect(AgentEnvironment.logLine(removed: [], guardVisible: false) == nil)
    let linia = AgentEnvironment.logLine(removed: wynik, guardVisible: true) ?? ""
    #expect(linia.contains("CLAUDECODE") && linia.contains("8 zmiennych"))
    #expect(!linia.contains("seatbelt") && !linia.contains("Apple_Terminal") && !linia.contains("=1"), "same nazwy, bez wartości")
  }

  /// Strażnik struktury: sprzątanie w main.swift przed `NSApplication.shared` (przed demonem i każdym procesem potomnym).
  @Test func sprzatanieNaStarcieAplikacji() throws {
    let main = try String(contentsOf: ekranik.appendingPathComponent("Sources/moduleONE/main.swift"), encoding: .utf8)
    let scrub = try #require(main.range(of: "AgentEnvironment.scrub("))
    let app = try #require(main.range(of: "NSApplication.shared"))
    #expect(scrub.lowerBound < app.lowerBound)
  }
}
