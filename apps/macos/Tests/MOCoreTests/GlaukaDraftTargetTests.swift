// Send from the Mac is bound to the agent shown on the card: the effect carries the fingerprint of the shown version
// and agent (the same one the phone sends), and while a switch of agent is not yet confirmed by the service, Send waits.
// A refused switch puts the card back on the agent the service holds.
import Foundation
import Testing
@testable import MOCore

/// The send effect for the version and agent the card shows now.
func sendFx(_ draftId: String, rev: Int, _ card: GlaukaDraftCard) -> GlaukaCardEffect {
  .send(draftId: draftId, rev: rev,
        sig: GlaukaDraft.sig(id: draftId, rev: rev, agentId: card.target?.agentId, prompt: card.draft?.prompt ?? ""))
}

private let prompt = "Fix the VAT rounding in src/totals.ts, then run npm test."

private func draftToInvoices() -> GlaukaDraft {
  GlaukaDraft(id: "d_0123456789ab", rev: 1, say: "Asks Invoices to fix the VAT rounding.", prompt: prompt, changed: [],
              to: GlaukaDraft.Target(agentId: "p:0:3", name: "Invoices", reason: "named", reasonText: "You named it."),
              rows: [GlaukaDraft.Row(agentId: "p:0:2", name: "Docs"), GlaukaDraft.Row(agentId: "p:0:3", name: "Invoices")],
              expiresAt: 1_894_707_000_000)
}

private let snap = GlaukaReachSnapshot(rows: ["p:0:2": .init(group: "done", canPrompt: true),
                                              "p:0:3": .init(group: "done", canPrompt: true)])

private func readyCard() -> GlaukaDraftCard {
  var c = GlaukaDraftCard()
  c.begin(now: 0)
  c.snapshot(snap)
  _ = c.received(draftToInvoices(), now: 100)
  return c
}

/// The agent a send effect is bound to, read back from its fingerprint.
private func boundAgent(_ eff: [GlaukaCardEffect]) -> String? {
  guard case let .send(id, rev, sig)? = eff.first, eff.count == 1 else { return nil }
  return ["p:0:2", "p:0:3"].first { GlaukaDraft.sig(id: id, rev: rev, agentId: $0, prompt: prompt) == sig }
}

private final class BodyPoster: DaemonPoster, @unchecked Sendable {
  var body = Data()
  private(set) var lastBody: Data?
  func postJSON(path: String, body b: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lastBody = b
    completion(.response(status: 200, body: body))
  }
}

@Suite struct GlaukaDraftTargetTests {
  @Test func fingerprintMatchesTheService() {
    // Same vectors as `draftSig` in core/packages/daemon/src/core/glauka-draft.ts (sha256, first 32 hex characters).
    #expect(GlaukaDraft.sig(id: "d_0123456789ab", rev: 1, agentId: "p:0:3", prompt: prompt) == "59924e47b7cbc695390567ad67ea483d")
    #expect(GlaukaDraft.sig(id: "d_0123456789ab", rev: 1, agentId: nil, prompt: "Zażółć gęślą jaźń ✓") == "60ec01133b0d43af0dc8e2e95ca8138e")
  }

  @Test func sendCarriesTheShownAgent() {
    var c = readyCard()
    let eff = c.send(now: 1_000)
    #expect(boundAgent(eff) == "p:0:3", "send not bound to the agent on the card: \(eff)")
  }

  @Test func refusedSwitchGoesBackToTheServiceAgent() {
    var c = readyCard()
    #expect(c.pick("p:0:2", now: 200) == [.target(draftId: "d_0123456789ab", agentId: "p:0:2")])
    _ = c.failed(.noAgent, now: 250)
    #expect(c.target?.agentId == "p:0:3", "card still shows the agent the service refused")
    let eff = c.send(now: 1_000)
    #expect(boundAgent(eff) == c.target?.agentId, "card shows \(c.target?.agentId ?? "-"), send goes to \(boundAgent(eff) ?? "-")")
  }

  @Test func enterRightAfterASwitchWaitsForTheService() {
    var c = readyCard()
    _ = c.move(-1, now: 800)                                  // up to Docs, switch in flight
    #expect(c.enterKey(isRepeat: false, now: 820).isEmpty, "Enter sent before the service confirmed Docs")
    #expect(c.phase == .ready && c.note?.hasPrefix("Switching to Docs") == true)
    var confirmed = draftToInvoices()
    confirmed.to = GlaukaDraft.Target(agentId: "p:0:2", name: "Docs")
    _ = c.received(confirmed, now: 900)
    let eff = c.enterKey(isRepeat: false, now: 1_600)
    #expect(boundAgent(eff) == "p:0:2", "after the service confirmed Docs, send goes to \(boundAgent(eff) ?? "-")")
  }

  @Test func clientSendsTheFingerprint() throws {
    let p = BodyPoster()
    p.body = Data(#"{"ok":true,"outcome":"sent","text":"Sent to Invoices."}"#.utf8)
    let client = GlaukaDraftClient(poster: p)
    client.send(draftId: "d_0123456789ab", rev: 1, sig: "59924e47b7cbc695390567ad67ea483d") { _ in }
    let sent = try #require(p.lastBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    #expect(sent["sig"] as? String == "59924e47b7cbc695390567ad67ea483d")
  }
}
