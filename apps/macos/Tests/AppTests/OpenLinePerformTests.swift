// `OpenLineView.perform` (jedna droga klawisza, linii klawiszy i przycisków karty): dyktowanie odpowiedzi idzie tylko
// z dodatkiem dyktowania; opcja i zgoda niosą id prośby z karty. Karta budowana tą samą drogą co w widoku.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private let now: Double = 10_000_000

private func card(dictation: Bool, question: WidgetAgentQuestion? = nil, permission: WidgetPermission? = nil) -> WidgetOpenLine? {
  var a = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
  a.question = question
  a.permission = permission
  var s = AgentsSnapshot(now: now, agents: [a])
  s.mine = WidgetMine(visible: ["docs"], others: [])
  var r3 = WidgetR3Context()
  r3.dictation = dictation
  return WidgetLines.body(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(mode: .open("docs")), link: .up,
                          follow: nil, r3: r3, keepOpen: false).open
}

private let q = WidgetAgentQuestion(text: "Which docs format?", options: [
  WidgetQuestionOption(label: "Markdown"), WidgetQuestionOption(label: "OpenAPI")], requestId: "rq_1")

@MainActor
@Suite("Karta pod wcięciem · OpenLineView.perform")
struct OpenLinePerformTests {
  final class Log { var calls: [String] = [] }

  func actions(_ log: Log) -> WidgetActions {
    var a = WidgetActions()
    a.answerVoice = { id, rid in log.calls.append("voice \(id) \(rid ?? "-")") }
    a.answerOption = { id, picks, rid in log.calls.append("option \(id) \(picks) \(rid ?? "-")") }
    a.permission = { id, allow, rid in log.calls.append("permission \(id) \(allow) \(rid ?? "-")") }
    return a
  }

  /// Bez dodatku dyktowania „speak” nic nie robi; z dodatkiem dyktuje odpowiedź na pytanie z karty.
  @Test func dyktowanieTylkoZDodatkiem() throws {
    let off = try #require(card(dictation: false, question: q))
    let log = Log()
    OpenLineView.perform(.speak, open: off, picked: [], actions: actions(log))
    #expect(log.calls.isEmpty, "bez dodatku dyktowania mikrofon się nie włącza")
    let on = try #require(card(dictation: true, question: q))
    OpenLineView.perform(.speak, open: on, picked: [], actions: actions(log))
    #expect(log.calls == ["voice docs rq_1"])
  }

  /// Opcja i zgoda z id prośby z karty na ekranie.
  @Test func opcjaIZgodaZIdProsby() throws {
    let log = Log()
    OpenLineView.perform(.option(1), open: try #require(card(dictation: false, question: q)), picked: [], actions: actions(log))
    let p = WidgetPermission(tool: "Bash", command: "npm test", requestId: "rq_2")
    OpenLineView.perform(.deny, open: try #require(card(dictation: false, permission: p)), picked: [], actions: actions(log))
    #expect(log.calls == ["option docs [1] rq_1", "permission docs false rq_2"])
  }
}
