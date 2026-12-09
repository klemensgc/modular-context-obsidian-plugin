// Karta najpilniejszego stojąca w liście (po najechaniu) ma Allow, Deny i kafle opcji: uzbrojenie (`WidgetOpenCardArm`
// przez `WidgetOpenCard.armedCard`) i lease widza (`WidgetLease.wants`) obejmują ją tak samo jak rozłożoną kartę.
// Lista budowana tą samą drogą co w widoku (`WidgetLines.body`).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func listState(question: WidgetAgentQuestion? = nil, permission: WidgetPermission? = nil) -> WidgetViewState {
  var ask = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
  ask.question = question
  ask.permission = permission
  let work = WidgetAgent(id: "main", name: "Main", group: "working", lastActive: now - 1_000, inPlugin: true)
  var s = AgentsSnapshot(now: now, agents: [work, ask])
  s.mine = WidgetMine(visible: ["main", "docs"], others: [])
  return WidgetViewState.make(model: WidgetModel(snapshot: s), reason: .hover, flow: AlarmFlow(), link: .up,
                              interaction: WidgetInteraction())
}

private let q3 = WidgetAgentQuestion(text: "Which docs format?", options: [
  WidgetQuestionOption(label: "Markdown"), WidgetQuestionOption(label: "OpenAPI")], requestId: "rq_1")
private let perm = WidgetPermission(tool: "Bash", command: "npm test", requestId: "rq_2")

@Suite("Karta w liście · uzbrojenie i lease")
struct KartaWLiscieUzbrojenieTests {
  /// Allow, Deny i kafel opcji karty w liście działają dopiero po `autoOpenArmMs` od jej pojawienia się.
  @Test func kartaWLiscieCzekaNaUzbrojenie() throws {
    for st in [listState(question: q3), listState(permission: perm)] {
      let lines = try #require(st.body?.lines)
      #expect(lines.mode == .lines && lines.inlineCardId == "docs")
      let card = WidgetOpenCard.armedCard(lines, expanded: true)
      #expect(card?.row.id == "docs", "karta w liście jest kartą do uzbrojenia")
      var arm = WidgetOpenCardArm()
      let changed = arm.observe(WidgetOpenCard.identity(card), nowMs: 1_000)
      #expect(changed)
      #expect(!arm.armed(rowId: "docs", nowMs: 1_000 + WidgetLineTiming.autoOpenArmMs - 1))
      #expect(arm.armed(rowId: "docs", nowMs: 1_000 + WidgetLineTiming.autoOpenArmMs))
      #expect(WidgetOpenCard.armedCard(lines, expanded: false) == nil, "zwinięta skorupa: brak karty")
    }
  }

  /// Karta pytania albo zgody w liście trzyma lease (także gdy linia samoczynna stoi niezauważona); lista bez karty nie.
  @Test func kartaWLiscieTrzymaLease() {
    #expect(WidgetLease.wants(listState(question: q3)))
    #expect(WidgetLease.wants(listState(permission: perm)))
    #expect(WidgetLease.wants(listState(question: q3), autoOpenUnseen: true))
    #expect(!WidgetLease.wants(listState()), "lista bez pytania i zgody: bez lease")
  }
}
