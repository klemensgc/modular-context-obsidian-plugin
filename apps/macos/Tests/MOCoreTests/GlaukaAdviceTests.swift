// Agent Gallery, pakiet 2A (projekt §5, kontrakt §2): temat „auto”, doradca nie ma adresata, szkic z `advice`.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaAdviceTests {
  @Test func emptyQuestionUsesDefaultAndAutoSubject() {
    let b = GlaukaAdvice.askBody(advisorId: "leverage", message: "  ", spoken: false)
    #expect(b["message"] as? String == GlaukaAdvice.defaultQuestion)
    #expect((b["subject"] as? [String: Any])?["kind"] as? String == "auto")
  }

  @Test func advisorHasNoAddressee() {
    let b = GlaukaAdvice.askBody(advisorId: "leverage", message: "is this the bottleneck?", spoken: true, lang: "en")
    for k in ["to", "agentId", "agents", "rows"] { #expect(b[k] == nil, "\(k)") }
    #expect(b["spoken"] as? Bool == true)
  }

  @Test func lookQuestionSendsLookSubject() {
    let look = GlaukaLookPayload(shot: nil, text: "window text", frontApp: "Notes", noImage: true)
    let b = GlaukaAdvice.askBody(advisorId: "x", message: "", spoken: false, look: look)
    #expect((b["subject"] as? [String: Any])?["kind"] as? String == "look")
  }

  @Test func oneQuestionAtATime() {
    var a = GlaukaAdvice()
    let first = a.ask(advisorId: "x", name: "X", now: 0)
    let second = a.ask(advisorId: "x", name: "X", now: 1)
    #expect(first && !second)
    a.failed(.busy)
    if case let .failed(_, _, s) = a.phase { #expect(s == GalleryFailure.busy.sentence) } else { Issue.record("phase") }
    let third = a.ask(advisorId: "x", name: "X", now: 2)
    #expect(third)
  }

  @Test func opinionDecodesAndClips() throws {
    let o: [String: Any] = ["ok": true, "opinion": [
      "id": "o_0123456789ab", "advisorId": "leverage", "name": "Leverage", "color": "plum",
      "opinion": String(repeating: "a", count: 900), "questions": ["1", "2", "3", "4"], "cut": "drop X",
      "used": ["subject": "draft", "files": 7, "chars": 100, "vault": ["a", "b"], "recent": 50], "notices": []]]
    let op = try #require(AdvisorOpinion.decode(o))
    #expect(op.opinion.count == 700)
    #expect(op.questions.count == 3)
    #expect(op.sources == "7 files · vault · 50 recent prompts")
    #expect(op.plain.contains("Cut or change: drop X"))
  }

  @Test func draftFromAdviceUsesDraftRouteWithAdvice() {
    let b = GlaukaDraftClient.adviceDraftBody(opinionId: "o_0123456789ab", message: "m")
    #expect((b["advice"] as? [String: Any])?["opinionId"] as? String == "o_0123456789ab")
    #expect(b["surface"] as? String == "widget")
    #expect(b["to"] == nil)
  }

  @Test func draftDecodesViaAndAdviceOrigin() throws {
    let d = try #require(GlaukaDraft.decode(["id": "d1", "prompt": "Do it", "origin": "advice", "via": "Leverage"]))
    #expect(d.origin == "advice")
    #expect(d.via == "Leverage")
  }
}

@Suite struct GlaukaHandToAdvisorTests {
  @Test func typedQuestionLeavesConversationWithoutExchange() {
    var c = GlaukaConversation()
    _ = c.tapOwl(now: 0)
    _ = c.pencil()
    c.draft = "  is this the bottleneck? "
    let t = c.handToAdvisor()
    #expect(t == "is this the bottleneck?")
    #expect(c.draft.isEmpty)
    #expect(c.exchanges.isEmpty)
    #expect(c.phase == .choose)
  }

  @Test func voiceOnlyWhileListening() {
    var c = GlaukaConversation()
    _ = c.tapOwl(now: 0)
    _ = c.pencil()
    #expect(c.handToAdvisor(voice: "x") == nil)
  }
}
