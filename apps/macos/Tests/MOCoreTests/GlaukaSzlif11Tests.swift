// Agent Gallery, szlif 11: Look z wybranym doradcą idzie do opinii (nie do szkicu), linia czekania z nazwą doradcy,
// kolumna „via” w wierszu Sent. Dane zmyślone.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaSzlif11Tests {
  @Test func lookBezDoradcyToSzkic() {
    #expect(GlaukaLookRoute.pick(perspectiveId: nil) == .draft)
    #expect(GlaukaLookRoute.pick(perspectiveId: "") == .draft)
    #expect(GlaukaLookRoute.pick(perspectiveId: Advisor.hostId) == .draft)
  }

  @Test func lookZDoradcaToOpinia() {
    #expect(GlaukaLookRoute.pick(perspectiveId: "first-principles") == .opinion(advisorId: "first-principles"))
  }

  @Test func opiniaZLookNiesieTematLook() {
    let look = GlaukaLookPayload(shot: "look-1", text: "× totals.test.ts", frontApp: "com.apple.Terminal", noImage: false)
    let body = GlaukaAdvice.askBody(advisorId: "first-principles", message: "what is wrong here", spoken: true, look: look)
    let subject = body["subject"] as? [String: Any]
    #expect(subject?["kind"] as? String == "look")
    #expect(body["advisorId"] as? String == "first-principles")
  }

  @Test func liniaCzekania() {
    #expect(GlaukaLookHint.waiting(advisor: "First principles") == "Looking… · First principles")
    #expect(GlaukaLookHint.waiting(advisor: nil) == "Looking…")
    #expect(GlaukaLookHint.waiting(advisor: "  ") == "Looking…")
  }

  @Test func wierszSentPokazujeVia() {
    let list = GlaukaSentItem.decodeList(["entries": [
      ["at": 1_000, "to": "Landing", "origin": "advice", "outcome": "sent", "edits": 0, "text": "Cut the pricing page to one tier.", "via": "First principles"],
      ["at": 2_000, "to": "Docs", "origin": "talk", "outcome": "sent", "edits": 1, "text": "Fix the FAQ."],
    ]])
    #expect(list?.count == 2)
    #expect(list?[0].viaLabel == "via First principles")
    #expect(list?[0].originLabel == "Advice")
    #expect(list?[1].viaLabel == "")
    #expect(list?[1].originLabel == "Talk")
  }
}

@Suite struct GlaukaSzlif11DymekTests {
  @Test func dymekZLookMowiLookingZNazwa() {
    var a = GlaukaAdvice()
    let okA = a.ask(advisorId: "first-principles", name: "First principles", now: 0, fromLook: true)
    #expect(okA)
    #expect(a.waitingLine(now: 20) == "Looking… · First principles")
    var b = GlaukaAdvice()
    let okB = b.ask(advisorId: "first-principles", name: "First principles", now: 0)
    #expect(okB)
    #expect(b.waitingLine(now: 1) == "Thinking…")
  }
}
