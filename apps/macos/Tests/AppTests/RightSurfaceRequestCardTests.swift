// The incoming request card under the notch, clicked the real way: the card model the view draws
// (`MultiplayerPanel.requestCard`), the view's buttons (`RightSurfaceRequestCard.items` and `click`, the same call its
// buttons make) and the window's wiring (`RightSurfaceRequestActions.over`) on a real `MultiplayerPanel` and
// `MultiplayerController`. Stand-ins: an in-memory keychain, a service that records every call, a pipe that collects
// frames and a test clock. No agent runs (approval is only a call to the stand-in), no port, no window on screen.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemSecrets: SecretStore {
  var items: [String: Data] = [:]
  func read(account: String) -> SecretRead { items[account].map { .found($0) } ?? .missing }
  func replace(account: String, label: String, data: Data) -> Bool { items[account] = data; return true }
  func update(account: String, data: Data) -> Bool { items[account] = data; return true }
  func delete(account: String) -> Bool { items[account] = nil; return true }
}

private final class Frames: RemoteFrameSink {
  func send(_ line: Data) {}
  func send(_ line: Data, completion: @escaping (Bool) -> Void) { completion(true) }
}

private final class Service: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    done(replies["\(method) \(path)"] ?? .refused(status: 404, code: "not found"))
  }
  func ok(_ key: String, _ o: Any) { replies[key] = .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var posts: [String] { calls.filter { $0.method == "POST" }.map(\.path) }
}

private let nora = "peer_0000000000000001"
private let rq = "mpt_000000000000000000000021"
private let sidA = "00000000-0000-4000-8000-0000000000a1"
private let sidB = "00000000-0000-4000-8000-0000000000b2"
private let t0: Double = 1_800_000_000_000
private func hash(_ c: Character) -> String { String(repeating: c, count: 43) }

private func scope(_ name: String) -> [String] {
  ["One prompt goes to \(name) in site.", "Its reply in that turn goes back to Nora automatically. You don't read it first."]
}

private func session(_ sid: String, _ name: String, idle: Bool, h: Character) -> [String: Any] {
  ["sid": sid, "name": name, "project": "site", "agent": "claude", "idle": idle, "supported": true, "why": NSNull(),
   "permissions": "asks", "scope": scope(name), "contentHash": hash(h)]
}

private func cardBody(state: String = "received", executor: [String: Any]? = nil) -> [String: Any] {
  ["ok": true, "card": [
    "id": rq, "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test", "verified": true, "keyWords": "maple · river · 47"],
    "kind": "ask-agent", "scope": ["A Claude Code session you choose answers this."], "quote": "Is the annual toggle live on staging yet?",
    "remainingMs": 600_000, "state": state, "reason": NSNull(), "contentHash": hash("H"), "answer": NSNull(), "seenAt": NSNull(),
    "deliveredAt": t0 - 120_000, "answerReadAt": NSNull(), "declineText": NSNull(), "decidedAt": NSNull(),
    "executor": executor ?? NSNull(), "stop": NSNull()] as [String: Any]]
}

private final class Rig {
  let secrets = MemSecrets()
  let service = Service()
  var clock = t0
  var choosing = false
  var closed = 0
  var settings: [String] = []
  lazy var vault = MultiplayerVault(store: secrets, now: { 1_800_000_000_000 }, generate: { MultiplayerPrivateJWK.generate() })
  lazy var controller = MultiplayerController(vault: vault, sink: Frames(), flag: { true }, displayName: { "Studio Mac" },
                                              checkBundle: { $0(.allow) }, panelShipped: true)
  lazy var panel: MultiplayerPanel = MultiplayerPanel(controller: controller, client: MultiplayerClient(transport: service),
                                    command: MultiplayerPane.command("tailscale"), thisMac: "Studio Mac",
                                    later: { _, _ in }, now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) },
                                    zone: TimeZone(identifier: "UTC")!)
  /// The window's wiring (`RightSurfaceController.requestActions` with the store's list toggle and choice).
  lazy var actions = RightSurfaceRequestActions.over(
    { [unowned self] in panel },
    choose: { [unowned self] sid in panel.focus(.answerer(sid)); choosing = false },
    toggleChoices: { [unowned self] in choosing.toggle() },
    close: { [unowned self] in closed += 1; panel.closed() },
    settings: { [unowned self] in settings.append($0) })

  init() {
    service.ok("GET status", ["ok": true, "enabled": true, "listening": true, "gate": "listening",
                              "selfAddress": "https://studio.example.ts.net:8443", "keyId": hash("A"), "words": "cedar · violin · 27",
                              "acceptRequests": true, "reviewAnswers": false, "ownControl": false, "selfLogin": "owner@example.test",
                              "counts": ["peers": 1, "inbox": 1, "outbox": 0]])
    service.ok("GET peers", ["ok": true, "peers": []])
    service.ok("GET inbox", ["ok": true, "inbox": [[
      "id": rq, "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test"], "kind": "ask-agent",
      "state": "received", "remainingMs": 600_000, "quoteHead": "Is the annual toggle", "deliveredAt": t0 - 120_000, "seenAt": NSNull()]]])
    service.ok("GET inbox/\(rq)", cardBody())
    service.ok("GET inbox/\(rq)/agents", ["ok": true, "agents": [session(sidA, "Main", idle: true, h: "S"),
                                                                 session(sidB, "Release", idle: false, h: "T")],
                                          "suggested": sidA, "codex": ["installed": false, "projects": []]])
    service.ok("POST inbox/\(rq)/seen", ["ok": true, "seenAt": t0])
    service.ok("POST inbox/\(rq)/allow", ["ok": true, "state": "allowed", "codex": false])
    service.ok("POST inbox/\(rq)/decline", ["ok": true])
  }

  /// The card opened the way a click on the owl or on the notification opens it.
  func open() {
    controller.helloSent()
    panel.opened(); panel.perform(.turnOn); panel.closed()
    panel.opened(refresh: false)
    panel.openQuestion(rq)
  }

  var card: RightRequestCard? { panel.requestCard(doing: { $0 == "Main" ? "Editing pricing-page.ts" : nil }) }
  var items: [RightSurfaceRequestCard.Item] { card.map { RightSurfaceRequestCard.items($0, choosing: choosing) } ?? [] }
  var titles: [String] { items.map(\.title) }

  @discardableResult
  func click(_ title: String) -> Bool {
    guard let c = card, let i = items.first(where: { $0.title == title }) else { return false }
    RightSurfaceRequestCard.click(i, card: c, actions: actions)
    return true
  }

  func advance(_ ms: Double) { clock += ms; panel.tick() }
  var allows: [[String: Any]] { service.calls.filter { $0.method == "POST" && $0.path == "inbox/\(rq)/allow" }.map(\.body) }
}

@MainActor @Test func requestCardAllowIsTheOnlyWayAnAnswerStarts() throws {
  let r = Rig()
  r.open()
  let c = try #require(r.card)
  #expect(c.name == "Nora" && c.time == "2m" && c.question == "Is the annual toggle live on staging yet?")
  #expect(c.answerFrom == "Main" && c.doing == "Editing pricing-page.ts")
  #expect(r.titles == ["Allow", "Choose another", "Decline", "Later"])
  // Right after the card appears Allow is not live yet: a click does nothing.
  #expect(r.items.first?.enabled == false)
  #expect(r.click("Allow"))
  #expect(r.allows.isEmpty)
  #expect(r.service.posts == ["inbox/\(rq)/seen"])
  r.advance(1_000)
  #expect(r.items.first?.enabled == true)
  r.service.ok("GET inbox/\(rq)", cardBody(state: "allowed", executor: ["kind": "claude-session", "session": "Main"]))
  #expect(r.click("Allow"))
  #expect(r.allows.count == 1)
  #expect(r.allows.first?["contentHash"] as? String == hash("S"))
  #expect((r.allows.first?["executor"] as? [String: Any])?["sid"] as? String == sidA)
  // After Allow the card says who answers and offers Stop and Done.
  #expect(r.card?.phase == .answering && r.card?.status == "Main will answer when it is free")
  #expect(r.titles == ["Stop", "Done"])
  #expect(r.click("Done"))
  #expect(r.closed == 1 && r.card == nil)
}

@MainActor @Test func requestCardChooseAnotherPicksAnotherSessionWithTheMouse() throws {
  let r = Rig()
  r.open()
  r.advance(2_000)
  #expect(r.click("Choose another"))
  #expect(r.choosing && r.titles.contains("Keep this one"))
  #expect(r.card?.choices.map(\.name) == ["Main", "Release"])
  // A click on a row is the choice; the list folds and the card comes back with the new proposal.
  r.actions.choose(sidB)
  #expect(!r.choosing && r.card?.answerFrom == "Release" && r.card?.scope == scope("Release"))
  // The new choice arms again: an immediate Allow does nothing.
  #expect(r.click("Allow"))
  #expect(r.allows.isEmpty)
  r.advance(1_000)
  #expect(r.click("Allow"))
  #expect((r.allows.first?["executor"] as? [String: Any])?["sid"] as? String == sidB)
  #expect(r.allows.first?["contentHash"] as? String == hash("T"))
}

@MainActor @Test func requestCardDeclineAndEveryStateHasAWayOut() throws {
  let r = Rig()
  r.open()
  #expect(r.click("Decline"))
  #expect(r.card?.phase == .reason && r.titles == ["Decline", "Back"])
  #expect(r.service.posts == ["inbox/\(rq)/seen"])
  #expect(r.click("Back"))
  #expect(r.card?.phase == .pending)
  #expect(r.click("Decline"))
  r.service.ok("GET inbox/\(rq)", cardBody(state: "declined"))
  #expect(r.click("Decline"))
  #expect(r.service.posts.contains("inbox/\(rq)/decline"))
  #expect(r.allows.isEmpty)
  #expect(r.card?.status == "Declined" && r.titles == ["Done"])
  #expect(r.click("Done"))
  #expect(r.closed == 1)
  // „Later” closes the card without a decision; the request keeps waiting in the service.
  let l = Rig()
  l.open()
  #expect(l.click("Later"))
  #expect(l.closed == 1 && l.service.posts == ["inbox/\(rq)/seen"])
  // „More choices in Settings” opens the same request there.
  let s = Rig()
  s.open()
  s.choosing = true
  let c = try #require(s.card)
  #expect(s.items.contains { $0.title == "Keep this one" })
  s.actions.settings(c.id)
  #expect(s.settings == [rq])
}

@MainActor @Test func requestCardButtonDrawnInactiveDoesNothing() throws {
  let r = Rig()
  r.open()
  r.advance(1_000)
  let c = try #require(r.card)
  // Both actions would run right now, so only the inactive look stops them.
  #expect(c.phase == .pending && c.canAllow && c.canDecline)
  RightSurfaceRequestCard.click(.init(title: "Allow", look: .primary, enabled: false, act: .run(.allowAgent)), card: c,
                                actions: r.actions)
  RightSurfaceRequestCard.click(.init(title: "Decline", look: .quiet, enabled: false, act: .run(.armDecline)), card: c,
                                actions: r.actions)
  RightSurfaceRequestCard.click(.init(title: "Choose another", look: .secondary, enabled: false, act: .toggleChoices), card: c,
                                actions: r.actions)
  #expect(r.allows.isEmpty && r.card?.phase == .pending && !r.choosing)
  #expect(r.service.posts == ["inbox/\(rq)/seen"])
}

@MainActor @Test func requestCardSessionSentenceIsWhatTheWingRowSays() {
  // A finished agent and one waiting with a question: the card says what each wing row says.
  var done = WidgetAgent(id: "s1", name: "Main", group: "done", lastActive: t0, inPlugin: true)
  done.report = WidgetReport(now: "Editing pricing-page.ts")
  var waiting = WidgetAgent(id: "s2", name: "Release", group: "needs", lastActive: t0, inPlugin: true)
  waiting.report = WidgetReport(now: "Reading the changelog", question: "Tag the release now?")
  let store = RightSurfaceStore.shared
  store.agentsChanged([done, waiting])
  var main = WidgetAgent(id: "s3", name: "Docs", group: "working", lastActive: t0, inPlugin: true)
  main.report = WidgetReport(now: "Editing pricing-page.ts")
  main.tasks = WidgetTasks(done: 2, total: 4, current: "Editing pricing-page.ts")
  store.agentsChanged([done, waiting, main])
  let row = { (a: WidgetAgent) in RightRequest.doing(a.name, agents: [a]) }
  #expect(store.doing("Main") == row(done))
  // Working with tasks: the wing row says the progress, so does the card.
  #expect(store.doing("Docs") == "2 of 4 tasks")
  #expect(store.doing("Release") == row(waiting) && store.doing("Release")?.contains("Tag the release") == true)
  store.agentsChanged([])
}

/// Allow, Decline (both steps) and Try again never take the keyboard focus, so neither Enter nor space presses them;
/// the view applies exactly this decision and no keyboard shortcut.
@MainActor @Test func requestCardConsentButtonsTakeNoKeyboardFocus() throws {
  let r = Rig()
  r.open()
  r.advance(1_000)
  let pending = r.items
  #expect(pending.first { $0.title == "Allow" }?.takesKeyboardFocus == false)
  #expect(pending.first { $0.title == "Decline" }?.takesKeyboardFocus == false)
  #expect(pending.first { $0.title == "Later" }?.takesKeyboardFocus == true)
  #expect(r.click("Decline"))
  let reason = r.items
  #expect(reason.map(\.title) == ["Decline", "Back"])
  #expect(reason.first { $0.title == "Decline" }?.takesKeyboardFocus == false)
  let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget/RightSurfaceQuestionCard.swift"), encoding: .utf8)
  #expect(src.contains(".focusable(i.takesKeyboardFocus)") && src.contains(".focusable(b.takesKeyboardFocus)"))
  #expect(!src.contains(".keyboardShortcut("))
}

/// With the Glauka character off the left surface draws no draft to another Mac (it stands on the right, which has
/// the keyboard); with it on, as before.
@MainActor @Test func leftSurfaceDrawsTheOwnDraftOnlyWithGlauka() {
  let own = OwnDraftDriver(client: MultiplayerClient(transport: Service()), isOn: { true }, clock: { t0 })
  #expect(OwnDraftStore.left(own.desk, multiplayer: true, glauka: true) == nil)
  own.open(OwnAddressee(peerId: nora, mac: "mini", sid: sidA, agent: "Deploy"), text: "")
  let desk = own.desk
  #expect(OwnDraftStore.left(desk, multiplayer: true, glauka: true)?.draft != nil)
  #expect(OwnDraftStore.left(desk, multiplayer: true, glauka: false) == nil)
  #expect(OwnDraftStore.left(desk, multiplayer: false, glauka: true) == nil)
}
