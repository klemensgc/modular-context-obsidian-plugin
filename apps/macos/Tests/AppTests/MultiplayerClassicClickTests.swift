// Settings › Plugins › Multiplayer in the classic window, clicked the real way: the page model the view draws
// (`MultiplayerSettingsClassic.page`), the view's click (`MultiplayerClassicView.click`, the same call its buttons make)
// and the window's actions wired to a real `MultiplayerPanel` and `MultiplayerController`. Stand-ins: an in-memory
// keychain, a service that records every call, a pipe that collects frames. Also „Work with someone” in Get started.
// Nothing reads the real keychain, no port is touched, no window is shown.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemSecrets: SecretStore {
  var items: [String: Data] = [:]
  /// The keychain refuses every write (turning on cannot be saved).
  var refuseWrites = false
  func read(account: String) -> SecretRead { items[account].map { .found($0) } ?? .missing }
  func replace(account: String, label: String, data: Data) -> Bool { if refuseWrites { return false }; items[account] = data; return true }
  func update(account: String, data: Data) -> Bool { if refuseWrites { return false }; items[account] = data; return true }
  func delete(account: String) -> Bool { items[account] = nil; return true }
}

private final class Frames: RemoteFrameSink {
  var lines: [[String: Any]] = []
  func send(_ line: Data) { send(line) { _ in } }
  func send(_ line: Data, completion: @escaping (Bool) -> Void) {
    if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { lines.append(o) }
    completion(true)
  }
}

private final class Service: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    done(replies["\(method) \(path)"] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var posts: [String] { calls.filter { $0.method == "POST" }.map(\.path) }
}

private let keyA = String(repeating: "A", count: 43)
private let keyB = String(repeating: "B", count: 43)
private let nora = "peer_0000000000000001"

private func peer(_ state: String) -> [String: Any] {
  ["peerId": nora, "login": "nora@example.test", "displayName": "Nora", "address": "https://nora.example.ts.net:8443",
   "state": state, "keyId": keyB, "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(),
   "alwaysOpenQuestions": false, "createdAt": 1_800_000_000_000, "updatedAt": 1_800_000_000_000,
   "version": "1.1.0-beta.2+1", "role": "person", "sameLogin": false]
}

private final class Rig {
  let secrets = MemSecrets()
  let frames = Frames()
  let service = Service()
  var confirms: [String] = []
  lazy var vault = MultiplayerVault(store: secrets, now: { 1_800_000_000_000 }, generate: { MultiplayerPrivateJWK.generate() })
  lazy var controller = MultiplayerController(vault: vault, sink: frames, flag: { true }, displayName: { "Studio Mac" },
                                              checkBundle: { $0(.allow) }, panelShipped: true)
  lazy var panel = MultiplayerPanel(controller: controller, client: MultiplayerClient(transport: service),
                                    command: MultiplayerPane.command("tailscale"), thisMac: "Studio Mac",
                                    confirm: { [unowned self] title, _, _, done in confirms.append(title); done(true) })
  /// The window's wiring of the page (`SettingsController.multiplayerActions`).
  lazy var actions = MultiplayerSettingsActions(
    press: { [unowned self] in panel.press($0) }, perform: { [unowned self] in panel.perform($0) },
    focus: { [unowned self] in panel.focus($0) }, key: { [unowned self] in panel.key($0) },
    escape: { [unowned self] in MultiplayerSettingsActions.escape(panel, $0) })

  var page: MPClassicPage { MultiplayerSettingsClassic.page(panel.model) }

  func listening(_ peers: [[String: Any]]) {
    service.replies["GET status"] = service.json([
      "ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://studio.example.ts.net:8443",
      "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false, "ownControl": false,
      "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]])
    service.replies["GET peers"] = service.json(["ok": true, "peers": peers])
    service.replies["GET inbox"] = service.json(["ok": true, "inbox": []])
  }

  /// Click on the button with this action in the part that shows it (the part's buttons, or a card or row in it).
  @discardableResult
  func click(_ part: MPClassicPart, _ match: (MPAction) -> Bool) -> Bool {
    let entries: [MPClassicEntry] = part == .waiting ? page.lists?.waiting ?? []
      : part == .connected ? (page.lists.map { $0.pending + $0.macs + $0.people } ?? []) : []
    guard let k = page.group(part)?.keys.first(where: { match($0.action) })
      ?? entries.flatMap(\.keys).first(where: { match($0.action) }) else { return false }
    MultiplayerClassicView.click(k, actions)
    return true
  }
}

@MainActor @Test func multiplayerPageTurnOnThenPairByClicks() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  // Opening the page only reads: no switch in the keychain, the service hears enabled:false.
  #expect(r.secrets.items.isEmpty)
  #expect(r.frames.lines.allSatisfy { ($0["enabled"] as? Bool) != true })
  #expect(r.page.groups.map(\.part) == [.status])

  // „Turn on” is the human gesture that writes switch-v1.
  #expect(r.click(.status) { $0 == .turnOn })
  guard case let .ready(_, sw) = r.vault.load() else { Issue.record("no switch after Turn on"); return }
  #expect(sw.enabled)
  #expect(r.frames.lines.last?["enabled"] as? Bool == true)

  // Nora asks to pair: her card waits at the top with both codes and the two buttons, without any focus.
  r.listening([peer("invited-in")])
  r.panel.poll()
  #expect(r.page.groups.map(\.part) == [.status, .waiting, .connected, .invite, .week, .connection])
  #expect(r.panel.input.focus == .title)
  r.service.replies["POST peers/accept"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "active"]])
  #expect(r.click(.waiting) { $0 == .accept(nora) })
  let accept = try #require(r.service.calls.last { $0.path == "peers/accept" })
  #expect(accept.body["keyId"] as? String == keyB)

  // Paired: „Remove” asks the system dialog first, then the service.
  r.listening([peer("active")])
  r.panel.poll()
  r.actions.focus(.person(nora))
  r.service.replies["POST peers/remove"] = r.service.json(["ok": true])
  #expect(r.click(.connected) { $0 == .remove(nora) })
  #expect(r.confirms.count == 1)
  #expect(r.service.posts.contains("peers/remove"))
}

@MainActor @Test func multiplayerScreenHasABackButton() {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([peer("active")])
  r.service.replies["GET outbox"] = r.service.json(["ok": true, "outbox": []])
  r.panel.poll()
  r.actions.focus(.person(nora))
  #expect(r.click(.connected) { $0 == .ask(nora) })
  #expect(r.page.screen)
  MultiplayerClassicView.back(r.actions)
  #expect(!r.page.screen)
  #expect(r.service.posts.isEmpty, "opening and leaving the screen sends nothing")
}

@MainActor @Test func inviteFromGetStartedOpensTheInvitePart() {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  MultiplayerClassicView.pendingInvite = true
  defer { MultiplayerClassicView.pendingInvite = false }
  // Off: the page has no invite field yet, so the request waits (and turning on stays a separate click).
  #expect(!MultiplayerClassicView.applyInvite(r.panel.model, r.actions))
  #expect(r.secrets.items.isEmpty)
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  #expect(MultiplayerClassicView.applyInvite(r.panel.model, r.actions))
  // The page scrolls to „Invite someone”; nothing is made until „Create invite link”.
  #expect(r.panel.input.focus == .title)
  #expect(!MultiplayerClassicView.pendingInvite)
  #expect(!r.service.posts.contains("peers/link"))
}

// MARK: Invite someone › link

private let secretPart = "s3cr" + String(repeating: "x", count: 39)
private func inviteLink(_ name: String = "Sam") -> String {
  let o: [String: Any] = ["v": 1, "a": "https://sam-mbp.example.ts.net:8443", "n": name, "k": keyB, "t": secretPart,
                          "e": Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000]
  let d = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
  return MultiplayerInviteLink.prefix + d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

extension Rig {
  func inviteModel(copy: @escaping (String) -> Void = { _ in }) -> MultiplayerInviteModel {
    MultiplayerInviteModel(client: MultiplayerClient(transport: service), copy: copy)
  }
}

/// Off: „Create invite link” is the gesture that turns Multiplayer on (switch-v1); the link is made once it listens.
@MainActor @Test func createInviteLinkByClickTurnsOnThenMakesTheLink() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  var copied: [String] = []
  let invite = r.inviteModel { copied.append($0) }
  let box = MultiplayerInviteBox(invite: invite, serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  let made = inviteLink("Studio Mac")
  r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": 1])
  #expect(MultiplayerClassicView.offersLink(r.panel.model.state))
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  guard case let .ready(_, sw) = r.vault.load() else { Issue.record("no switch after Create invite link"); return }
  #expect(sw.enabled)
  #expect(!r.service.posts.contains("peers/link"), "no link before the service listens")
  r.listening([])
  r.panel.poll()
  invite.listening(MultiplayerClassicView.readiness(r.panel.model).listening)
  #expect(r.service.posts.filter { $0 == "peers/link" }.count == 1)
  invite.copyLink()
  #expect(copied == [made])
  // Leaving the page forgets the link.
  invite.forget()
  #expect(invite.stage == .none)
}

/// The invited side: pasting shows the card, nothing joins; only Connect posts `peers/join`, then the page reads peers.
@MainActor @Test func pastedLinkJoinsOnlyWithConnect() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let box = MultiplayerInviteBox(invite: r.inviteModel(), serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  let invite = box.invite
  let text = inviteLink()
  MultiplayerClassicView.paste(invite) { text }
  #expect(invite.cardName == "Sam" && invite.cardHost == "sam-mbp.example.ts.net")
  #expect(!r.service.posts.contains("peers/join"), "pasting never joins")
  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  let reads = r.service.calls.filter { $0.path == "peers" }.count
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  let join = try #require(r.service.calls.last { $0.path == "peers/join" })
  #expect(join.body["link"] as? String == text)
  #expect(r.service.calls.filter { $0.path == "peers" }.count > reads, "the list of people is read again")
}

/// A fresh install (Multiplayer never turned on), clicked the real way: the page offers the paste field, pasting only
/// reads the link (no switch-v1, nothing sent), Connect is the gesture that turns Multiplayer on, and `peers/join` goes
/// out only once the service listens.
@MainActor @Test func freshInstallPasteThenConnectTurnsOnAndJoinsAfterListening() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  #expect(r.page.groups.map(\.part) == [.status])
  #expect(MultiplayerClassicView.offersLink(r.panel.model.state), "the paste field stands on the fresh page")
  let box = MultiplayerInviteBox(invite: r.inviteModel(), serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  let invite = box.invite
  let text = inviteLink()
  MultiplayerClassicView.paste(invite) { text }
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(invite.cardName == "Sam" && invite.cardHost == "sam-mbp.example.ts.net")
  #expect(r.secrets.items.isEmpty, "pasting never writes switch-v1")
  #expect(r.frames.lines.allSatisfy { ($0["enabled"] as? Bool) != true }, "pasting never turns Multiplayer on")
  #expect(!r.service.posts.contains("peers/join"), "pasting never joins")

  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  guard case let .ready(_, sw) = r.vault.load() else { Issue.record("no switch after Connect"); return }
  #expect(sw.enabled)
  #expect(!r.service.posts.contains("peers/join"), "no join before the service listens")
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(!r.service.posts.contains("peers/join"))
  r.listening([])
  r.panel.poll()
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  let joins = r.service.calls.filter { $0.path == "peers/join" }
  #expect(joins.count == 1)
  #expect(joins.first?.body["link"] as? String == text)
  #expect(invite.asked == "Sam", "the page then says how Sam can answer")
}

/// Turning on cannot be saved: Connect says so in one sentence and nothing is sent, now or later.
@MainActor @Test func connectWhenTurningOnFailsSendsNothing() throws {
  let r = Rig()
  r.secrets.refuseWrites = true
  r.controller.helloSent()
  r.panel.opened()
  let box = MultiplayerInviteBox(invite: r.inviteModel(), serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(MultiplayerClassicView.stuck(r.panel.model.state) != nil, "state: \(r.panel.model.state)")
  #expect(box.invite.sentence?.text == MultiplayerInviteModel.Copy.notOn)
  #expect(!box.invite.joining)
  #expect(!r.service.posts.contains("peers/join"))
}

/// Consent, the real page path: Connect clicked on Sam's card while Multiplayer turns on, then Nora's link pasted.
/// Once the service listens nothing is sent, because nobody clicked Connect on Nora's card.
@MainActor @Test func anotherLinkPastedWhileConnectingSendsNothing() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  let box = MultiplayerInviteBox(invite: r.inviteModel(), serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  #expect(box.invite.waitingToJoin)
  MultiplayerClassicView.paste(box.invite) { inviteLink("Nora") }
  #expect(!box.invite.waitingToJoin && !box.invite.joining)
  r.listening([])
  r.panel.poll()
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(!r.service.posts.contains("peers/join"))
}

/// The card says Connect turns Multiplayer on whenever the click will do that: on the fresh page and after a turn-on
/// that could not be saved; once Multiplayer is on it says nothing is shared yet.
@MainActor @Test func cardAnnouncesTurningOnWheneverConnectWill() throws {
  let off = Rig()
  off.controller.helloSent()
  off.panel.opened()
  #expect(!MultiplayerClassicView.readiness(off.panel.model).on)
  #expect(MultiplayerClassicView.cardSentence("Sam", off.panel.model) == MultiplayerInviteModel.Copy.turnsOn("Sam"))

  let failed = Rig()
  failed.secrets.refuseWrites = true
  failed.controller.helloSent()
  failed.panel.opened()
  failed.panel.perform(.turnOn)
  #expect(failed.panel.model.state != "experimental · off", "state: \(failed.panel.model.state)")
  #expect(!MultiplayerClassicView.readiness(failed.panel.model).on)
  #expect(MultiplayerClassicView.cardSentence("Sam", failed.panel.model) == MultiplayerInviteModel.Copy.turnsOn("Sam"))

  let on = Rig()
  on.controller.helloSent()
  on.panel.opened()
  on.panel.perform(.turnOn)
  on.listening([])
  on.panel.poll()
  #expect(MultiplayerClassicView.cardSentence("Sam", on.panel.model) == MultiplayerInviteModel.Copy.cardSafe)
}

private func recordingBox(_ r: Rig, _ rec: TailscaleRecorder, store: FlagStorage? = nil) -> MultiplayerInviteBox {
  MultiplayerInviteBox(invite: r.inviteModel(),
                       serve: MultiplayerServeModel(runner: rec, candidates: ["/stand-in/tailscale"],
                                                    isExecutable: { $0 == "/stand-in/tailscale" },
                                                    background: { $0() }, main: { $0() }, store: store))
}

/// Nothing on the page's path runs Tailscale without a click of the person: opening the page, pasting a link and the
/// service starting to listen record no run; the switch in the row records exactly one.
@MainActor @Test func tailscaleRunsOnlyFromTheTurnOnClick() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  let rec = TailscaleRecorder()
  let box = recordingBox(r, rec)
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  r.panel.perform(.turnOn)
  r.listening([peer("invited-in")])
  r.panel.poll()
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(rec.calls.isEmpty, "nothing ran Tailscale before a click")
  MultiplayerClassicView.turnOnServe(box)
  #expect(rec.calls.count == 1)
  #expect(rec.calls.first == MultiplayerServe.onArguments)
}

/// Ustawienia aplikacji w pamięci (zapis „wejście włączone stąd”).
private final class MemFlags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Atrapa centrum powiadomień (powiadomienia z sieci przychodzą, nic nie wychodzi do systemu).
private final class QuietNotifier: MultiplayerNotifying {
  var delivered: [String] = []
  func deliver(_ n: MultiplayerNotice, done: @escaping (Bool) -> Void) { delivered.append(n.id); done(true) }
  func allowedNow(_ done: @escaping (Bool) -> Void) { done(true) }
  func withdraw(ids: [String]) {}
}

/// R2 W4, test negatywny: wejście („Let people reach this Mac”, `serve.turnOn`) NIE włącza się samo — ani przy starcie
/// aplikacji (pudełko z ustawień bez zapisu „włączone stąd”, hello, otwarcie strony), ani od zdarzeń z sieci
/// (przychodząca prośba o parę z własnego linku, pytanie od osoby, takty strażnika skrzynki z powiadomieniami), ani
/// od samego wklejenia linku bez Connect. Włącza je wyłącznie klik: „Create invite link”, „Connect” na wklejonym linku
/// albo przełącznik w wierszu (karta z terminala idzie drogą „Allow” w `AppOpsParowanieBackendTests`).
@MainActor @Test func reachNeverTurnsOnFromStartNetworkOrPasteOnlyFromAClick() throws {
  let r = Rig()
  let rec = TailscaleRecorder()
  let store = MemFlags()
  // Start aplikacji: pudełko z ustawień, hello do usługi, otwarcie strony.
  let box = recordingBox(r, rec, store: store)
  #expect(box.serve.state == .idle)
  r.controller.helloSent()
  r.panel.opened()
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  r.panel.perform(.turnOn)                                        // sam Multiplayer, nie wejście
  // Zdarzenia z sieci: prośba o parę z własnego linku i pytanie od osoby; strony i strażnik skrzynki je czytają.
  var asking = peer("invited-in")
  asking["viaLink"] = true
  r.listening([asking])
  r.service.replies["GET inbox"] = r.service.json(["ok": true, "inbox": [[
    "id": "mpt_000000000000000000000001", "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test"],
    "kind": "ask-person", "state": "received", "remainingMs": 600_000, "quoteHead": "Which endpoint?",
    "deliveredAt": 1_800_000_000_000, "seenAt": NSNull()]]])
  let notifier = QuietNotifier()
  let watch = MultiplayerInboxWatch(client: MultiplayerClient(transport: r.service), notifier: notifier, isOn: { true })
  for _ in 0..<3 {
    r.panel.poll()
    MultiplayerClassicView.pageChanged(box, r.panel.model)
    watch.tick()
  }
  #expect(notifier.delivered.count == 2, "kontrola: oba zdarzenia z sieci doszły (\(notifier.delivered))")
  // Samo wklejenie linku, bez Connect.
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  #expect(box.invite.card != nil, "kontrola: link wklejony")
  MultiplayerClassicView.pageChanged(box, r.panel.model)
  #expect(rec.calls.isEmpty, "wejście nie włączyło się bez kliknięcia: \(rec.calls)")
  #expect(box.serve.state == .idle)
  #expect(store.object(forKey: MultiplayerServeModel.serveOnKey) == nil)

  // Klik „Connect” na wklejonym linku: jedno włączenie.
  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  #expect(rec.calls == [MultiplayerServe.onArguments])
  // Klik „Create invite link” i przełącznik w wierszu: każde po jednym włączeniu (każde na wyłączonym wejściu).
  let rec2 = TailscaleRecorder()
  let box2 = recordingBox(r, rec2)
  r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": inviteLink("Studio Mac"), "expiresAt": 1])
  MultiplayerClassicView.createLink(box2, r.panel.model, r.actions)
  #expect(rec2.calls == [MultiplayerServe.onArguments])
  let rec3 = TailscaleRecorder()
  let box3 = recordingBox(r, rec3)
  MultiplayerClassicView.turnOnServe(box3)
  #expect(rec3.calls == [MultiplayerServe.onArguments])
}

/// „Create invite link” with Let people reach this Mac off: the same click turns it on (one Tailscale run), and the
/// sentence by the button says so; once it is on, the next click runs nothing and the sentence is gone.
@MainActor @Test func createInviteLinkTurnsOnReachInTheSameClick() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let rec = TailscaleRecorder()
  let box = recordingBox(r, rec)
  #expect(MultiplayerClassicView.reachLine(box, name: nil) == MultiplayerInviteModel.Copy.alsoReachInvite)
  r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": inviteLink("Studio Mac"), "expiresAt": 1])
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(rec.calls == [MultiplayerServe.onArguments])
  #expect(box.serve.state == .on)
  #expect(r.service.posts.contains("peers/link"))
  #expect(MultiplayerClassicView.reachLine(box, name: nil) == nil)
  box.invite.forget()
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(rec.calls.count == 1, "already on: nothing runs again")
}

/// „Connect” on a pasted link with Let people reach this Mac off: the same click turns it on, then joins.
@MainActor @Test func connectTurnsOnReachInTheSameClick() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let rec = TailscaleRecorder()
  let box = recordingBox(r, rec)
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  #expect(rec.calls.isEmpty, "pasting runs nothing")
  #expect(MultiplayerClassicView.reachLine(box, name: "Sam") == MultiplayerInviteModel.Copy.alsoReach("Sam"))
  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  #expect(rec.calls == [MultiplayerServe.onArguments])
  #expect(r.service.posts.contains("peers/join"))
  // Connect without a card (nothing pasted) runs nothing.
  let rec2 = TailscaleRecorder()
  let box2 = recordingBox(r, rec2)
  MultiplayerClassicView.connect(box2, r.panel.model, r.actions)
  #expect(rec2.calls.isEmpty)
}

/// Turning reach on from the link button fails (no Tailscale where the app looks): the link is still made, the
/// switch stays off, the failure and the command to copy stand by that button (not in the row).
@MainActor @Test func reachThatCannotTurnOnLeavesTheCommandByTheButton() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let box = MultiplayerInviteBox(invite: r.inviteModel(), serve: MultiplayerServeModel(runner: NoTailscale(), isExecutable: { _ in false }))
  r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": inviteLink("Studio Mac"), "expiresAt": 1])
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(box.serve.state == .failed(MultiplayerServeModel.noBinary))
  #expect(box.reachFrom == .create)
  #expect(r.service.posts.contains("peers/link"))
  #expect(MultiplayerClassicView.reachLine(box, name: nil) != nil, "the page still says reach is off")
  // The switch in the row is the person's own click again: the result then stands in the row.
  MultiplayerClassicView.turnOnServe(box)
  #expect(box.reachFrom == nil)
}

// MARK: Keyboard: no consent control answers Enter or Space

/// Every control the view draws, in source order: its label (the first `Text(verbatim:` of a Button, the first argument
/// of a `toggle(` call) and the argument of its `.mpControl(…)` (the second argument of a `toggle(` call). A control
/// without `.mpControl(` gets "none".
private func multiplayerPageControls(_ source: String) -> [(label: String, control: String)] {
  let code = source.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    .joined(separator: "\n")
  let ns = code as NSString
  let re = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])(Button\s*\{|Toggle\(isOn:|toggle\()"#)
  let starts = re.matches(in: code, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
    .filter { !ns.substring(to: $0).hasSuffix("func ") }
  return starts.enumerated().map { i, at in
    let end = i + 1 < starts.count ? starts[i + 1] : ns.length
    let seg = ns.substring(with: NSRange(location: at, length: end - at))
    if seg.hasPrefix("toggle(") {
      let args = String(seg.dropFirst(7)).components(separatedBy: ", on:")[0]
      let parts = args.components(separatedBy: ", ")
      return (parts[0], parts.dropFirst().joined(separator: ", "))
    }
    let label: String
    if seg.hasPrefix("Toggle(") { label = "label" }
    else if let r = seg.range(of: #"Text\(verbatim: (.+?)\)"#, options: .regularExpression) {
      label = String(seg[r].dropFirst("Text(verbatim: ".count).dropLast())
    } else { label = "?" }
    guard let m = seg.range(of: ".mpControl(") else { return (label, "none") }
    var depth = 1
    var i = m.upperBound
    while i < seg.endIndex {
      if seg[i] == "(" { depth += 1 } else if seg[i] == ")" { depth -= 1; if depth == 0 { break } }
      i = seg.index(after: i)
    }
    return (label, String(seg[m.upperBound..<i]))
  }
}

/// The page's keyboard rule, as a list of what breaks it (empty = holds). The table names every control of the view
/// and the control it passes to `.mpControl`; the decision is `MultiplayerSettingsClassic.takesKeyboardFocus`.
private func multiplayerKeyIssues(_ source: String) -> [String] {
  // Fixed controls: what the view passes, by name. `.key(…)` stands for a position of the panel's model.
  let fixed: [String: MPControl] = [
    ".back": .back, ".disclosure": .disclosure, ".copy": .copy, ".paste": .paste, ".cancel": .cancel, ".jump": .jump,
    ".multiplayerSwitch": .multiplayerSwitch, ".reachSwitch": .reachSwitch, ".ownPromptsSwitch": .ownPromptsSwitch,
    ".questionsSwitch": .questionsSwitch, ".createLink": .createLink, ".newLink": .newLink,
    ".connectLink": .connectLink, ".tailscaleSharing": .tailscaleSharing, ".key(.invite)": .key(.invite),
    ".key(.copyAddress)": .key(.copyAddress), ".reveal": .reveal]
  // Every control and what it must pass. Consent: the four switches, Create invite link, New link, Connect on a pasted
  // link, Invite, Stop and every model position (Code matches · pair, Accept, Decline, Connect on „opened your
  // invite”, Remove, …), and on the screens under the page every position of the screen's model (Preview, Send, Send
  // as shown, Send answer, Decline, Allow, Let it edit files, Cancel question, …). Only Back, the two disclosures,
  // Copy, Paste, Cancel, the jump to the Tailscale row and Show (hidden rows of a screen) may take focus.
  let expected: [(String, String)] = [
    ("MultiplayerSettingsClassic.backWord", ".back"),
    ("\"Stop\"", ".key(b.action)"),
    ("label", "control"),
    ("\"Multiplayer\"", ".multiplayerSwitch"),
    ("MultiplayerSettingsClassic.Copy.ownPrompts", ".ownPromptsSwitch"),
    ("MultiplayerSettingsClassic.Copy.questions", ".questionsSwitch"),
    ("\"Invite\"", ".key(.invite)"),
    ("IC.codeToggle", ".disclosure"),
    ("g.title", ".disclosure"),
    ("b", ".reveal"),
    ("MultiplayerSettingsClassic.word(q", ".key(q.action)"),
    ("IC.create", ".createLink"),
    ("invite.copied ? IC.copied : IC.copyLink", ".copy"),
    ("IC.newLink", ".newLink"),
    ("IC.paste", ".paste"),
    ("invite.joining ? \"Connecting…\" : IC.connect", ".connectLink"),
    ("IC.cancel", ".cancel"),
    ("IC.reachButton", ".jump"),
    ("SM.title", ".reachSwitch"),
    ("SM.sharingLink", ".tailscaleSharing"),
    ("\"Copy\"", ".copy"),
    ("MultiplayerSettingsClassic.word(k", ".key(k.action)"),
    ("\"Copy\"", ".key(.copyAddress)"),
    ("t.prefix(1", ".key(action)"),
  ]
  let navLabels: Set<String> = ["MultiplayerSettingsClassic.backWord", "IC.codeToggle", "g.title", "b",
                                "invite.copied ? IC.copied : IC.copyLink", "IC.paste", "IC.cancel", "IC.reachButton",
                                "\"Copy\""]
  var issues: [String] = []
  let found = multiplayerPageControls(source)
  if found.count != expected.count { issues.append("controls: \(found.count), expected \(expected.count)") }
  for (i, f) in found.enumerated() where i < expected.count {
    let e = expected[i]
    if f.label != e.0 || f.control != e.1 { issues.append("control \(i): \(f.label) → \(f.control), expected \(e.0) → \(e.1)") }
    // A control the view names directly: focus only for navigation, never for consent.
    if let c = fixed[f.control], MultiplayerSettingsClassic.takesKeyboardFocus(c), !navLabels.contains(f.label) {
      issues.append("\(f.label) takes keyboard focus")
    }
  }
  // The toggle helper is the only Toggle and passes the control it is called with.
  let code = source.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    .joined(separator: "\n")
  if code.components(separatedBy: "Toggle(").count != 2 { issues.append("a Toggle outside the toggle helper") }
  if code.contains("keyboardShortcut") || code.contains("defaultAction") { issues.append("keyboard shortcut or default button") }
  if code.components(separatedBy: ".focusable(").count != 2 { issues.append(".focusable outside MPKeysModifier") }
  if let r = code.range(of: "struct MPKeysModifier"), !code[r.lowerBound...].prefix(400).contains("content.focusable(false)") {
    issues.append("MPKeysModifier no longer refuses focus")
  }
  if !code.contains("modifier(MPKeysModifier(takes: MultiplayerSettingsClassic.takesKeyboardFocus(c)))") {
    issues.append("mpControl does not ask the decision")
  }
  return issues
}

private func classicViewSource() throws -> String {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  return try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/Settings/MultiplayerClassicView.swift"), encoding: .utf8)
}

/// Hard line: no consent button and no switch on the page takes keyboard focus, so neither Enter nor Space works it.
/// The view puts one modifier on each control, `.mpControl(…)`, and the one decision is tested by behaviour below.
@MainActor @Test func pageButtonsNeverAnswerEnterOrSpace() throws {
  #expect(multiplayerKeyIssues(try classicViewSource()) == [])
  // The decision: every consent control refuses focus, only navigation and copying take it.
  let consent: [MPControl] = [.multiplayerSwitch, .reachSwitch, .ownPromptsSwitch, .questionsSwitch, .createLink,
                              .newLink, .connectLink, .tailscaleSharing, .key(.accept("x")), .key(.decline("x")),
                              .key(.confirmPair("x")), .key(.confirmKey("x")), .key(.invite), .key(.turnOn), .key(.turnOff),
                              .key(.remove("x")), .key(.acceptRequests(true)), .key(.ownControl(true)), .key(.armOwnControl),
                              // Screens under the page: what sends, answers, declines or allows.
                              .key(.previewQuestion), .key(.sendQuestion), .key(.sendQuestionAsShown), .key(.sendAnswer),
                              .key(.sendAsShown), .key(.armDecline), .key(.sendDecline), .key(.allowAgent),
                              .key(.allowChanges), .key(.keepReadOnly), .key(.cancelQuestion("x")), .key(.askAgain("x")),
                              .key(.retry), .key(.stopWork)]
  for c in consent { #expect(!MultiplayerSettingsClassic.takesKeyboardFocus(c), "\(c)") }
  for c: MPControl in [.copy, .paste, .cancel, .disclosure, .back, .jump, .reveal, .key(.copyAddress)] {
    #expect(MultiplayerSettingsClassic.takesKeyboardFocus(c), "\(c)")
  }
  // The real cards: Code matches · pair, Decline and Connect on „opened your invite” are model positions drawn through
  // `.mpControl(.key(k.action))`; none of them takes focus.
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  var link = peer("invited-in")
  link["viaLink"] = true
  link["peerId"] = "peer_0000000000000002"
  r.listening([peer("invited-in"), link])
  r.panel.poll()
  let cards = r.page.lists?.waiting ?? []
  let words = cards.flatMap(\.keys).map(MultiplayerSettingsClassic.word)
  #expect(words.contains("Codes match · pair") && words.contains("Decline") && words.contains("Connect"), "\(words)")
  for k in cards.flatMap(\.keys) { #expect(!MultiplayerSettingsClassic.takesKeyboardFocus(.key(k.action)), "\(k.action)") }
}

/// The rule above fails when any consent control is made keyboard-reachable: each mutation, on a copy of the source,
/// swaps that control's `.mpControl(…)` for navigation (or drops it).
@MainActor @Test func keyboardRuleFailsWhenAConsentControlTakesFocus() throws {
  let src = try classicViewSource()
  let swaps: [(String, String)] = [
    (".mpControl(.key(k.action))", ".mpControl(.copy)"),                 // Code matches · pair, Accept, Decline, Connect
    (".mpControl(.key(k.action))", ".mpControl(.disclosure)"),
    (".mpControl(.key(k.action))", ""),
    (".mpControl(.key(q.action))", ".mpControl(.copy)"),                 // Send, Send answer, Decline, Allow on a screen
    (".mpControl(.key(q.action))", ".mpControl(.reveal)"),
    (".mpControl(.key(q.action))", ""),
    (".mpControl(.connectLink)", ".mpControl(.cancel)"),                 // Connect on a pasted link
    (".mpControl(.createLink)", ".mpControl(.copy)"),                    // Create invite link
    (".mpControl(.newLink)", ".mpControl(.copy)"),
    ("toggle(\"Multiplayer\", .multiplayerSwitch,", "toggle(\"Multiplayer\", .copy,"),
    ("toggle(SM.title, .reachSwitch,", "toggle(SM.title, .copy,"),     // Let people reach this Mac
    ("toggle(MultiplayerSettingsClassic.Copy.ownPrompts, .ownPromptsSwitch,",
     "toggle(MultiplayerSettingsClassic.Copy.ownPrompts, .paste,"),      // Prompts from your Macs
    ("toggle(MultiplayerSettingsClassic.Copy.questions, .questionsSwitch,",
     "toggle(MultiplayerSettingsClassic.Copy.questions, .cancel,"),      // Questions from people
    ("      .mpControl(control)", "      .mpControl(.copy)"),             // the toggle helper, all four switches
    (".mpControl(.key(b.action))", ".mpControl(.back)"),                  // Stop
    (".mpControl(.key(.invite))", ".mpControl(.copy)"),
    (".mpControl(.key(action))", ".mpControl(.copy)"),
    ("content.focusable(false)", "content"),
  ]
  for (from, to) in swaps {
    #expect(src.components(separatedBy: from).count == 2, "not found once: \(from)")
    #expect(!multiplayerKeyIssues(src.replacingOccurrences(of: from, with: to)).isEmpty, "\(from) → \(to) passes")
  }
}

// MARK: Screens under the page

private func previewReply(_ quote: String, hits: Int = 0) -> [String: Any] {
  ["ok": true, "preview": ["previewToken": "tok_1", "exact": ["to": nora, "kind": "ask-person", "quote": quote],
                           "masked": ["hits": hits, "strong": 0], "confirm": hits > 0 ? "cf_1" : NSNull()]]
}

/// The person screen, clicked the real way: typing only fills the field, Preview asks the service for the preview,
/// a masked text does not leave on a click right after it shows, and Send sends exactly the previewed token. The
/// screen says it all in words: no key names, the state of a sent question as a word.
@MainActor @Test func personScreenPreviewThenSendByClicks() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([peer("active")])
  r.service.replies["GET outbox"] = r.service.json(["ok": true, "outbox": []])
  r.panel.poll()
  r.actions.focus(.person(nora))
  #expect(r.click(.connected) { $0 == .ask(nora) })
  let words = { (r.page.group(.screen)?.keys ?? []).map(MultiplayerSettingsClassic.word) }
  #expect(words() == ["Preview", "Back"], "\(words())")

  // A masked preview: the changed text does not leave on an immediate click (same pause as before).
  for ch in "Use ADMIN_PASS=abc" { r.panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) }
  #expect(r.service.posts.isEmpty, "typing sends nothing")
  r.service.replies["POST outbox/preview"] = r.service.json(previewReply("Use ADMIN_PASS=[redacted:password]", hits: 1))
  #expect(r.click(.screen) { $0 == .previewQuestion })
  #expect(r.service.posts == ["outbox/preview"])
  #expect(words() == ["Send as shown", "Edit"], "\(words())")
  #expect(r.click(.screen) { $0 == .sendQuestionAsShown })
  #expect(!r.service.posts.contains("outbox/send"), "no send right after the masked preview shows")
  #expect(!r.click(.screen) { $0 == .sendQuestion }, "no plain Send for a masked text")

  // Edit, a plain text, Preview, Send: exactly the previewed token leaves.
  #expect(r.click(.screen) { $0 == .editQuestion })
  for _ in 0..<30 { r.panel.key(MPKeyEvent.from(key: "\u{7F}", characters: "\u{7F}")) }
  for ch in "Hi Nora" { r.panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) }
  r.service.replies["POST outbox/preview"] = r.service.json(previewReply("Hi Nora"))
  #expect(r.click(.screen) { $0 == .previewQuestion })
  let items = r.page.group(.screen)?.items ?? []
  let texts = items.compactMap { i -> String? in
    switch i {
    case let .sentence(t, _): return t
    case let .line(.signed(_, t, _, _)): return t
    default: return nil
    }
  }
  #expect(texts.contains("Leaves exactly as typed"), "\(texts)")
  #expect(!texts.joined().contains { "⌘↵↑↓⇥".contains($0) }, "\(texts)")
  r.service.replies["POST outbox/send"] = r.service.json([
    "ok": true, "task": ["id": "mpo_1", "to": ["peerId": nora, "displayName": "Nora"], "kind": "ask-person", "state": "queued",
                         "ladder": [], "createdAt": 1_800_000_000_000, "quoteHead": "Hi Nora"]])
  #expect(r.click(.screen) { $0 == .sendQuestion })
  let send = try #require(r.service.calls.last { $0.path == "outbox/send" })
  #expect(send.body["previewToken"] as? String == "tok_1")
  #expect(send.body["confirm"] == nil)
  #expect(r.service.posts.filter { $0 == "outbox/send" }.count == 1)
}

@MainActor @Test func switchButtonsSayMultiplayer() {
  #expect(MultiplayerSettingsClassic.word(MPKey(.space, "space", "turn off", .turnOff)) == "Turn off Multiplayer")
  #expect(MultiplayerSettingsClassic.word(MPKey(.space, "space", "turn on", .turnOn)) == "Turn on Multiplayer")
}

private struct NoTailscale: TailscaleRunner {
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    Issue.record("Tailscale ran")
    return nil
  }
}

private final class TailscaleRecorder: TailscaleRunner, @unchecked Sendable {
  var calls: [[String]] = []
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    calls.append(args)
    return (0, Data())
  }
}

/// The inviting side: the card „opened your invite” shows the Tailscale login; its Connect is the existing accept.
@MainActor @Test func openedYourInviteCardConnectsTheExistingWay() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  var p = peer("invited-in")
  p["viaLink"] = true
  r.listening([p])
  r.panel.poll()
  let card = try #require(r.page.lists?.waiting.first)
  #expect(card.title == "Nora opened your invite")
  #expect(card.notes.contains { $0.text.contains("nora@example.test") })
  #expect(!card.notes.contains { $0.text.contains("maple") }, "no code words on the link card")
  r.service.replies["POST peers/accept"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "active"]])
  let connect = try #require(card.keys.first { $0.action == .accept(nora) })
  #expect(MultiplayerSettingsClassic.word(connect) == "Connect")
  MultiplayerClassicView.click(connect, r.actions)
  let accept = try #require(r.service.calls.last { $0.path == "peers/accept" })
  #expect(accept.body["keyId"] as? String == keyB)
}

// MARK: Get started › Work with someone

private func checklist(tailscale: TailscaleState?) -> HubChecklist {
  HubChecklist.make(HubFacts(hooks: .current, tailscale: tailscale, obsidianFound: false))
}

@MainActor @Test func workWithSomeoneOpensInviteOnlyWithTailscale() {
  var opened = 0
  let saved = HubWorkWith.open
  HubWorkWith.open = { opened += 1 }
  defer { HubWorkWith.open = saved }

  let ready = checklist(tailscale: .connected)
  let row = HubWorkWith.make(ready)
  #expect(row.enabled && row.text == HubWorkWith.ready)
  HubWorkWith.click(row)
  #expect(opened == 1)
  // The five items and their count stay as they were.
  #expect(ready.rows.count == 5 && !ready.rows.contains { $0.title == HubWorkWith.title })

  let none = HubWorkWith.make(checklist(tailscale: TailscaleState.none))
  #expect(!none.enabled && none.text == HubWorkWith.needsTailscale)
  HubWorkWith.click(none)
  #expect(opened == 1)
}
