// The draft to an agent on another of your Macs on the right surface, when the Glauka character is off: the window of
// the right surface (`RightSurfacePanel`) wired the way the app wires it (`wire`, `draftKey`, `draftFocus`), real
// `NSEvent` key presses sent through the window, and the view's buttons (`RightSurfaceDraftActions.over`, the call its
// buttons make). Stand-in service that records every call, test clock. No window on screen, no port, no agent runs.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private final class Service: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [String] = []
  var held: Set<String> = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append(key)
    if held.contains(key) { return }
    done(replies[key] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var posts: [String] { calls.filter { $0.hasPrefix("POST") } }
}

private let mini = "peer_0000000000000001"
private let sid = "00000000-0000-4000-8000-000000000001"
private let deploy = OwnAddressee(peerId: mini, mac: "mini", sid: sid, agent: "Deploy")

@MainActor
private final class Rig {
  let s = Service()
  var now: Double = 1_800_000_000_000
  var agentsOpened = 0
  lazy var own = OwnDraftDriver(client: MultiplayerClient(transport: s), isOn: { true }, clock: { [unowned self] in self.now })
  lazy var right = RightSurfaceDriver(client: MultiplayerClient(transport: s), isOn: { true }, clock: { [unowned self] in self.now })
  lazy var live = OwnLiveDriver(client: MultiplayerClient(transport: s), own: own, isOn: { true }, clock: { [unowned self] in self.now })
  let panel = RightSurfacePanel(root: EmptyView())
  /// Glauka off: the draft stands on the right whenever it exists and its send is not under way.
  var content: RightContent {
    RightContent.pick(list: right.surface, live: live.live, draft: own.desk.draft.map { !$0.sending } ?? false)
  }
  lazy var buttons = RightSurfaceDraftActions.over(own, agents: { [unowned self] in self.agentsOpened += 1 })

  init(masked: Bool = false) {
    s.replies["GET own/\(mini)/agents"] = s.json(["ok": true, "agents": [[
      "sid": sid, "name": "Deploy", "project": "infra", "agent": "claude", "state": "idle", "pending": false, "canTake": true]]])
    s.replies["POST own/preview"] = s.json(["ok": true, "preview": [
      "exact": ["to": mini, "sid": sid, "text": masked ? "Check commit [redacted:hex]." : "Pull main."],
      "masked": ["hits": masked ? 1 : 0, "strong": 0], "previewToken": "mpw_" + String(repeating: "0", count: 36),
      "confirm": masked ? String(repeating: "K", count: 43) as Any : NSNull()] as [String: Any]])
    s.replies["POST own/send"] = s.json(["ok": true, "task": [
      "id": "mpo_000000000000000000000001", "to": ["peerId": mini, "displayName": "mini", "login": NSNull()],
      "kind": "own-prompt", "state": "delivered", "label": "Sent", "ladder": [] as [Any], "side": NSNull(), "stop": NSNull(),
      "createdAt": now, "endedAt": NSNull(), "live": NSNull(), "quoteHead": "Pull main.", "answerHead": NSNull()] as [String: Any]])
    own.changed = { [unowned self] in self.live.desk(self.own.desk) }
    panel.wire(content: { [unowned self] in self.content }, list: right, live: live, own: own)
    panel.draftKey = { [unowned self] e in RightSurfaceDraftKeys.handle(e, own: self.own, composing: false) }
    panel.draftFocus = { [unowned self] on in
      if on { self.own.screen(true) }
      self.own.focus(on)
    }
  }

  func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = [], repeat r: Bool = false) {
    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: r, keyCode: code)!
    panel.sendEvent(e)
  }

  var previews: Int { s.calls.filter { $0 == "POST own/preview" }.count }
  var sends: Int { s.calls.filter { $0 == "POST own/send" }.count }
}

@MainActor
@Suite struct RightSurfaceDraftAppTests {
  /// Picking an agent of the other Mac gives the draft on the right with the keyboard; Send makes exactly one
  /// `own/preview` and one `own/send`.
  @Test func pickGivesTheDraftAndSendIsOnePreviewOneSend() {
    let r = Rig()
    RightSurfaceLink.wire(r.right, to: r.own, left: {})
    r.right.picked(deploy)
    #expect(r.content == .draft && r.own.desk.draft?.addressee == deploy)
    // The window takes the keyboard: the draft has the focus (the second consent counts only with it).
    r.panel.onKeyStatus?(true)
    #expect(r.own.desk.draft?.inView == true)
    r.own.type("Pull main.")
    r.buttons.press(.send)
    r.buttons.press(.send)
    #expect(r.previews == 1 && r.sends == 1)
    #expect(r.content == .live, "after the send the work view stands on the right")
  }

  /// Enter alone never sends from the draft on the right; ⌘Enter (a deliberate gesture) sends once, a repeat nothing.
  @Test func enterAloneSendsNothingAndCommandEnterSendsOnce() {
    let r = Rig()
    r.own.open(deploy, text: "Pull main.")
    r.panel.onKeyStatus?(true)
    r.key(36, "\r")
    r.key(76, "\u{3}")
    r.key(36, "\r", repeat: true)
    #expect(r.previews == 0 && r.sends == 0, "Enter alone sends nothing")
    #expect(r.own.desk.draft?.text == "Pull main.")
    r.key(36, "\r", flags: .command, repeat: true)
    #expect(r.previews == 0)
    r.key(36, "\r", flags: .command)
    #expect(r.previews == 1 && r.sends == 1)
  }

  /// „Ask for context” opens the draft with a ready sentence and the keyboard: an Enter right after the click calls
  /// neither `own/preview` nor `own/send`; only the Send click does.
  @Test func enterRightAfterAskForContextSendsNothing() {
    let r = Rig()
    r.s.replies["GET own"] = r.s.json(["ok": true, "macs": [[
      "peerId": mini, "displayName": "mini", "address": "https://mini.example.ts.net:8443", "state": "active",
      "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]]])
    RightSurfaceLink.wire(r.right, to: r.own, left: {})
    r.right.show(peerId: mini, focus: true)
    r.right.askContext(sid)
    #expect(r.content == .draft && r.own.desk.draft?.text == OwnContextPrompt.text)
    r.panel.onKeyStatus?(true)
    r.key(36, "\r")
    r.key(36, "\r")
    #expect(r.previews == 0 && r.sends == 0 && r.s.posts.isEmpty, "nothing leaves this Mac without a click on Send")
    r.buttons.press(.send)
    #expect(r.previews == 1 && r.sends == 1)
  }

  /// Cancel and Esc close the draft without sending anything.
  @Test func cancelAndEscCloseWithoutSending() {
    let r = Rig()
    r.own.open(deploy, text: "Pull main.")
    r.buttons.press(.cancel)
    #expect(r.own.desk.draft == nil && r.content == .none && r.s.posts.isEmpty)
    r.own.open(deploy, text: "Pull main.")
    r.key(53, "\u{1b}")
    #expect(r.own.desk.draft == nil && r.s.posts.isEmpty)
  }

  /// A text the mask changed: Enter in the window sends nothing; Send as shown goes only by a click after the pause.
  @Test func maskedTextNeedsAClick() {
    let r = Rig(masked: true)
    r.own.open(deploy, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.panel.onKeyStatus?(true)
    r.buttons.press(.send)
    #expect(r.own.desk.draft?.phase == .masked && r.previews == 1 && r.sends == 0)
    r.now += MultiplayerQuestionPane.reconfirmPauseMs
    r.key(36, "\r")
    #expect(r.sends == 0 && r.previews == 1, "Enter alone does not send the masked text")
    r.buttons.press(.sendAsShown)
    #expect(r.sends == 1)
  }

  /// Without the window's keyboard the second consent sends nothing (the draft is not in view).
  @Test func maskedTextWithoutTheKeyboardSendsNothing() {
    let r = Rig(masked: true)
    r.own.open(deploy, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.panel.onKeyStatus?(true)
    r.buttons.press(.send)
    r.now += MultiplayerQuestionPane.reconfirmPauseMs
    r.panel.onKeyStatus?(false)
    r.buttons.press(.sendAsShown)
    #expect(r.sends == 0)
  }

  /// „Other agents” and the addressee open the list; the view never calls a route itself.
  @Test func otherAgentsOpensTheListAndViewHasNoRoutes() throws {
    let r = Rig()
    r.own.open(deploy, text: "")
    r.buttons.press(.agents)
    #expect(r.agentsOpened == 1 && r.s.posts.isEmpty)
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget/RightSurfaceDraftView.swift"), encoding: .utf8)
    for banned in ["MultiplayerClient", "client.", ".keyboardShortcut(", ".onSubmit"] { #expect(!src.contains(banned), "\(banned)") }
  }
}
