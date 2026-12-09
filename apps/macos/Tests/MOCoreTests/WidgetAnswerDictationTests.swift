// Dyktowana odpowiedź do pytania agenta: identyfikator pytania jest brany w chwili kliknięcia mikrofonu w wierszu
// pytania i jedzie razem z tekstem. Usługa porównuje go z bieżącym pytaniem (`POST /api/answer`: inny = 409 „changed”,
// test `widget-r2-http.test.ts`), więc gdy w trakcie nagrania przyszło drugie pytanie, odpowiedź na pierwsze nie
// trafia do drugiego, a gdy pytanie zniknęło, tekst nie idzie do terminala jako nowy prompt. Klasy widgetu żyją
// w celu aplikacji (AppKit), więc droga identyfikatora jest sprawdzana w źródłach, a treść żądania na MOCore.
import Foundation
import MOCore
import Testing

@Suite struct WidgetAnswerDictationTests {
  private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

  private func source(_ file: String) throws -> String {
    try String(contentsOf: Self.sources.appendingPathComponent(file), encoding: .utf8)
  }

  /// Ciało funkcji od nagłówka do następnej deklaracji na tym samym wcięciu.
  private func body(_ src: String, from header: String) -> Substring? {
    guard let start = src.range(of: header) else { return nil }
    let rest = src[start.upperBound...]
    let end = rest.range(of: "\n  func ")?.lowerBound ?? rest.range(of: "\n  private func ")?.lowerBound ?? rest.endIndex
    return rest[..<end]
  }

  @Test func requestIdFromTheQuestionShownAtStartReachesTheAnswer() throws {
    let controller = try source("Widget/WidgetController.swift")
    let voice = try source("Widget/WidgetVoice.swift")
    let wiring = try source("App/DesktopWiring.swift")
    let line = try source("Widget/OpenLineView.swift")

    #expect(line.contains("actions.answerVoice(row.id, q.requestId)"), "przycisk głosu w wierszu pytania podaje jego id")
    #expect(!controller.contains("a.answerVoice = { [weak self] id, _ in"), "id pytania z przycisku nie może przepadać")
    #expect(controller.contains("self.onAnswerMic?(id, rid)"))
    #expect(wiring.contains("WidgetVoice.shared.micClicked(answerTo: id, requestId: rid)"))
    #expect(voice.contains("func micClicked(answerTo agentId: String?, requestId: String? = nil)"))
    #expect(voice.contains("onAnswerText?(t, answerRequestId, text)"), "cel z początku nagrania, z id pytania")
    #expect(wiring.contains("WidgetController.shared.answerText(id, requestId: rid, text)"))

    let answer = try #require(body(controller, from: "func answerText("))
    #expect(!answer.contains(".question?.requestId"), "bieżące pytanie w chwili wysyłki może być już innym pytaniem")
    #expect(answer.contains("c.answer(agentId: id, text: text, requestId: rid)"))
  }

  /// Cel ustawiany tylko w spoczynku: klik w trakcie nagrania kończy je, a cel (agent i pytanie) zostaje ten z początku.
  @Test func targetIsSetOnlyWhenTheMicIsIdle() throws {
    let voice = try source("Widget/WidgetVoice.swift")
    let click = try #require(body(voice, from: "func micClicked(answerTo agentId: String?"))
    #expect(click.contains("if mic.state == .idle { answerTarget = agentId; answerRequestId = requestId }"))
  }

  @Test func requestIdTravelsInTheBody() throws {
    let o = try #require(try JSONSerialization.jsonObject(
      with: WidgetCommands.answerBody(agentId: "a", text: "tak", requestId: "q1")) as? [String: Any])
    #expect(o["requestId"] as? String == "q1")
    #expect(o["text"] as? String == "tak")
  }
}
