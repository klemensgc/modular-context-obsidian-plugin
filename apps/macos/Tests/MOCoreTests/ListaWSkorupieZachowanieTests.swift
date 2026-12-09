// Lista agentów w skorupie: zachowanie wiersza niezależne od wyglądu. Klik w wiersz pracującego agenta otwiera
// terminal, w wiersz pytania i zgody rozkłada kartę z tą samą treścią, śledzenie przełącza się z wiersza, a widok
// wszystkich agentów daje te same akcje co trzy wiersze po najechaniu.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, _ group: String, question: WidgetAgentQuestion? = nil,
                   permission: WidgetPermission? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id.capitalized, group: group, elapsedMs: group == "working" ? 300_000 : nil,
                      lastActive: now - 60_000, inPlugin: true)
  a.question = question
  a.permission = permission
  return a
}

private func model(_ rows: [WidgetAgent]) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  return WidgetModel(snapshot: s)
}

private func body(_ m: WidgetModel, mode: WidgetLinesBody.Mode = .lines, follow: WidgetFollowState? = nil)
  -> WidgetLinesBody
{
  WidgetLines.body(model: m, interaction: WidgetInteraction(mode: mode), link: .up, follow: follow,
                   r3: WidgetR3Context(), keepOpen: false)
}

private let question = WidgetAgentQuestion(text: "Which month?", options: [
  WidgetQuestionOption(label: "October"), WidgetQuestionOption(label: "November")])
private let permission = WidgetPermission(tool: "Bash", command: "npm run test")

private let rows = [agent("deck", "working"), agent("invoices", "needs", question: question),
                    agent("deploy", "needs", permission: permission)]

@Suite("Lista w skorupie · zachowanie wiersza")
struct ListaWSkorupieZachowanieTests {
  /// Klik w wiersz pracującego agenta otwiera jego terminal, po najechaniu i w widoku wszystkich agentów.
  @Test func klikOtwieraTerminal() {
    for mode in [WidgetLinesBody.Mode.lines, .more] {
      let b = body(model(rows), mode: mode)
      #expect(b.line("deck")?.action == .terminal("deck"))
    }
  }

  /// Klik w wiersz pytania rozkłada kartę pytania z tymi samymi opcjami.
  @Test func klikRozkladaPytanie() {
    for mode in [WidgetLinesBody.Mode.lines, .more] {
      #expect(body(model(rows), mode: mode).line("invoices")?.action == .open("invoices"))
    }
    let open = body(model(rows), mode: .open("invoices"))
    guard case let .question(q)? = open.open?.content else { Issue.record("brak karty pytania"); return }
    #expect(q.options.map(\.label) == ["October", "November"])
  }

  /// Klik w wiersz zgody rozkłada kartę zgody z tym samym poleceniem.
  @Test func klikRozkladaZgode() {
    for mode in [WidgetLinesBody.Mode.lines, .more] {
      #expect(body(model(rows), mode: mode).line("deploy")?.action == .open("deploy"))
    }
    let open = body(model(rows), mode: .open("deploy"))
    guard case let .permission(p)? = open.open?.content else { Issue.record("brak karty zgody"); return }
    #expect(p.command == "npm run test")
  }

  /// Śledzenie z wiersza: jedyna kontrolka pod kursorem, stan odpowiada temu, czy agent jest śledzony.
  @Test func sledzenieZWiersza() {
    let off = body(model(rows))
    #expect(off.line("deck")?.hoverControls == [.follow] && off.line("deck")?.pin == .off)
    let on = body(model(rows), follow: WidgetFollowState(items: [WidgetFollowItem(key: "agent:deck", kind: .agent, id: "deck", name: "Deck")]))
    #expect(on.line("deck")?.pin == .on)
  }
}
