// Settings › Plugins › Multiplayer in the classic window, clicked the real way: the page model the view draws
// (`MultiplayerSettingsClassic.page`), the view's click (`MultiplayerClassicView.click`, the same call its buttons make)
// and the window's actions wired to a real `MultiplayerPanel` and `MultiplayerController`. Stand-ins: an in-memory
// keychain, a service that records every call, a pipe that collects frames. Also „Work with someone” in Get started.
// Nothing reads the real keychain, no port is touched, no window is shown.
import AppKit
import Foundation
import SwiftUI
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
    escape: { [unowned self] in MultiplayerSettingsActions.escape(panel, $0) },
    macPrompts: { [unowned self] id, on in panel.macPrompts(id, on: on) })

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
      ?? entries.flatMap({ $0.keys + $0.more }).first(where: { match($0.action) }) else { return false }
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
  #expect(r.page.groups.map(\.part) == [.status, .waiting, .connected, .invite, .agentRead, .connection])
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
  // Etap 3: Ask zszedł z Ustawień (rozmowa stoi pod wcięciem); ekran otwiera już tylko silnik panelu.
  #expect(!r.click(.connected) { $0 == .ask(nora) || $0 == .askAgent(nora) }, "no Ask in Settings")
  r.panel.perform(.ask(nora))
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

  /// Strażnik wejścia bez Tailscale w znanych miejscach: żaden proces nie rusza (atrapa przerywa test, gdyby ruszył).
  func quietEntrance() -> MultiplayerServeGuard {
    MultiplayerServeGuard(runner: NoTailscale(), isExecutable: { _ in false }, isEnabled: { [unowned self] in controller.shownOnThisMac })
  }
}

/// Off: „Copy invite link” is the gesture that turns Multiplayer on (switch-v1); the link is made once it listens and
/// goes to the clipboard at once (no separate Create step).
@MainActor @Test func createInviteLinkByClickTurnsOnThenMakesTheLink() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  var copied: [String] = []
  let invite = r.inviteModel { copied.append($0) }
  let box = MultiplayerInviteBox(invite: invite, entrance: r.quietEntrance())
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
  #expect(copied == [made], "copied as soon as it is made")
  // A second click copies the same link, nothing new is made.
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(copied == [made, made] && r.service.posts.filter { $0 == "peers/link" }.count == 1)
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
  let box = MultiplayerInviteBox(invite: r.inviteModel(), entrance: r.quietEntrance())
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
  let box = MultiplayerInviteBox(invite: r.inviteModel(), entrance: r.quietEntrance())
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
  let box = MultiplayerInviteBox(invite: r.inviteModel(), entrance: r.quietEntrance())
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
  let box = MultiplayerInviteBox(invite: r.inviteModel(), entrance: r.quietEntrance())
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

/// Strażnik wejścia na atrapie Tailscale, która odpowiada odczytom i zapisuje każde wywołanie; włączony tak jak
/// Multiplayer kontrolera tej uprzęży.
private func recordingBox(_ r: Rig, _ rec: TailscaleRecorder, store: FlagStorage? = nil) -> MultiplayerInviteBox {
  MultiplayerInviteBox(invite: r.inviteModel(),
                       entrance: MultiplayerServeGuard(runner: rec, candidates: ["/stand-in/tailscale"],
                                                       isExecutable: { $0 == "/stand-in/tailscale" }, store: store,
                                                       background: { $0() }, main: { $0() },
                                                       isEnabled: { [unowned r] in r.controller.shownOnThisMac }))
}

/// Ustawienia aplikacji w pamięci (zapis „wejście otwarte stąd”).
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

/// While Multiplayer is off nothing on the page's path runs Tailscale: opening the page, pasting a link, the network
/// events and the inbox watch record no run. Turning Multiplayer on is the only gesture: the guardian reads the entrance
/// and, when it is missing, repairs it with the one command, without any further click (one switch, MULTIPLAYER-OD-NOWA
/// §2.2).
@MainActor @Test func entranceIsRepairedByTheGuardianOnlyWhileMultiplayerIsOn() throws {
  let r = Rig()
  let rec = TailscaleRecorder()
  let store = MemFlags()
  let box = recordingBox(r, rec, store: store)
  r.controller.helloSent()
  r.panel.opened()
  MultiplayerClassicView.pageChanged(box, r.panel.model, r.actions)
  box.entrance.update()
  box.entrance.kick()
  box.entrance.networkChanged()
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
  watch.tick()
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  MultiplayerClassicView.pageChanged(box, r.panel.model, r.actions)
  #expect(notifier.delivered.count == 2, "kontrola: oba zdarzenia z sieci doszły (\(notifier.delivered))")
  #expect(rec.calls.isEmpty, "Multiplayer off: nothing ran Tailscale: \(rec.calls)")
  #expect(box.entrance.health == .off)

  // Jeden gest: przełącznik Multiplayera. Strażnik czyta wejście i sam je naprawia.
  let on = try #require(r.page.group(.status)?.keys.first { $0.action == .turnOn })
  MultiplayerClassicView.switchClicked(on, box, r.actions)
  #expect(rec.calls.filter { $0 == MultiplayerServe.onArguments }.count == 1)
  #expect(rec.calls.allSatisfy { $0 == TailscaleProbe.args || $0 == TailscaleProbe.serveStatusArgs || $0 == MultiplayerServe.onArguments })
  #expect(box.entrance.health == .reachable)
  #expect(store.object(forKey: MultiplayerServeModel.serveOnKey) as? Bool == true)

  // Wyłączenie tym samym przełącznikiem zdejmuje tylko port 8443, bo wejście otwarto stąd.
  r.panel.poll()
  let off = try #require(r.page.group(.status)?.keys.first { $0.action == .turnOff })
  MultiplayerClassicView.switchClicked(off, box, r.actions)
  #expect(rec.calls.last == MultiplayerServe.offArguments)
  #expect(store.object(forKey: MultiplayerServeModel.serveOnKey) == nil)
  #expect(box.entrance.health == .off)
}

/// „Create invite link” and „Connect” kick the guardian: with Multiplayer on and the entrance missing, the same click
/// repairs it; with it in place nothing changes. Neither says anything about a second switch any more.
@MainActor @Test func linkButtonsKickTheGuardian() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let rec = TailscaleRecorder()
  rec.entrance = false
  let box = recordingBox(r, rec)
  r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": inviteLink("Studio Mac"), "expiresAt": 1])
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(rec.calls.filter { $0 == MultiplayerServe.onArguments }.count == 1)
  #expect(box.entrance.health == .reachable)
  #expect(r.service.posts.contains("peers/link"))
  box.invite.forget()
  MultiplayerClassicView.createLink(box, r.panel.model, r.actions)
  #expect(rec.calls.filter { $0 == MultiplayerServe.onArguments }.count == 1, "already there: nothing runs again")

  rec.entrance = false
  MultiplayerClassicView.paste(box.invite) { inviteLink() }
  r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": nora, "state": "invited-out", "viaLink": true],
                                                         "delivered": true])
  MultiplayerClassicView.connect(box, r.panel.model, r.actions)
  #expect(rec.calls.filter { $0 == MultiplayerServe.onArguments }.count == 2)
  #expect(r.service.posts.contains("peers/join"))
}

/// The page has one switch: no „Let people reach this Mac”, no „Questions from people”. Under the switch stands one
/// health line from the guardian; a failed repair says „Can’t open the entrance · Show details”.
@MainActor @Test func pageHasOneSwitchAndOneHealthLine() throws {
  let src = try classicViewSource()
  #expect(src.components(separatedBy: " toggle(").count - 1 == 3, "toggle helper + Multiplayer + Let this Mac send prompts here")
  #expect(!src.contains("Prompts from your Macs") && !src.contains("Copy.ownPrompts"))
  #expect(!src.contains("Let people reach this Mac") && !src.contains(".reachSwitch") && !src.contains(".questionsSwitch"))
  #expect(!src.contains("Copy.questions"))
  #expect(src.contains("if p.switchOn == true { healthLine }"))

  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  let rec = TailscaleRecorder()
  rec.onStatus = 1
  let box = recordingBox(r, rec)
  let on = try #require(r.page.group(.status)?.keys.first { $0.action == .turnOn })
  MultiplayerClassicView.switchClicked(on, box, r.actions)
  #expect(r.page.switchOn == true)
  #expect(box.entrance.health == .failed(MultiplayerServeModel.refused))
  #expect(box.entrance.health.text == "Can’t open the entrance" && box.entrance.health.button == "Show details")
}

/// Questions that were turned off before this build stay off until a person says so: one quiet line „Questions from
/// people are paused · Resume”, never a silent flip. A turn-on gesture is that word: it resumes once, then the line is
/// gone.
@MainActor @Test func pausedQuestionsResumeOnlyByAGesture() throws {
  // Dawny stan: Multiplayer włączony i słucha, pytania wyłączone, bez gestu w tym wydaniu.
  let legacy = Rig()
  legacy.controller.helloSent()
  legacy.panel.opened()
  legacy.panel.perform(.turnOn)
  legacy.listening([])
  legacy.service.replies["GET status"] = paused(legacy)
  legacy.panel.poll()
  let box = MultiplayerInviteBox(invite: legacy.inviteModel(), entrance: legacy.quietEntrance())
  MultiplayerClassicView.pageChanged(box, legacy.panel.model, legacy.actions)
  #expect(MultiplayerClassicView.showsPaused(legacy.page, box))
  #expect(MultiplayerSettingsClassic.Copy.paused == "Questions from people are paused" && MultiplayerSettingsClassic.Copy.resume == "Resume")
  #expect(!legacy.service.posts.contains("settings"), "never flipped silently")
  // „Resume”: ta sama akcja co dotąd przełącznik pytań.
  legacy.service.replies["POST settings"] = legacy.service.json(["ok": true])
  legacy.actions.perform(.acceptRequests(true))
  #expect(legacy.service.calls.filter { $0.path == "settings" }.map { $0.body["acceptRequests"] as? Bool } == [true])

  // Gest włączenia przy zapisanym `acceptRequests:false`: jedno wznowienie po nasłuchu, bez linii „paused”.
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  let fresh = MultiplayerInviteBox(invite: r.inviteModel(), entrance: r.quietEntrance())
  let on = try #require(r.page.group(.status)?.keys.first { $0.action == .turnOn })
  MultiplayerClassicView.switchClicked(on, fresh, r.actions)
  #expect(fresh.resuming)
  r.listening([])
  r.service.replies["GET status"] = paused(r)
  r.service.replies["POST settings"] = r.service.json(["ok": true])
  r.panel.poll()
  #expect(!MultiplayerClassicView.showsPaused(r.page, fresh), "no paused line while the gesture resumes")
  MultiplayerClassicView.pageChanged(fresh, r.panel.model, r.actions)
  MultiplayerClassicView.pageChanged(fresh, r.panel.model, r.actions)
  #expect(r.service.calls.filter { $0.path == "settings" }.map { $0.body["acceptRequests"] as? Bool } == [true],
          "turning on calls acceptRequests(true) once")
  #expect(!fresh.resuming)

  // Gest włączenia, gdy pytania są włączone: nic nie idzie.
  let calm = Rig()
  calm.controller.helloSent()
  calm.panel.opened()
  let b = MultiplayerInviteBox(invite: calm.inviteModel(), entrance: calm.quietEntrance())
  let k = try #require(calm.page.group(.status)?.keys.first { $0.action == .turnOn })
  MultiplayerClassicView.switchClicked(k, b, calm.actions)
  calm.listening([])
  calm.panel.poll()
  MultiplayerClassicView.pageChanged(b, calm.panel.model, calm.actions)
  #expect(!calm.service.posts.contains("settings"))
  #expect(!MultiplayerClassicView.showsPaused(calm.page, b))
}

/// Odpowiedź `GET status` z zapisanym `acceptRequests:false`.
private func paused(_ r: Rig) -> MultiplayerCallResult {
  r.service.json([
    "ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://studio.example.ts.net:8443",
    "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": false, "reviewAnswers": false, "ownControl": false,
    "selfLogin": "owner@example.test", "counts": ["peers": 0, "inbox": 0, "outbox": 0]])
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
    ".back": .back, ".disclosure": .disclosure, ".copy": .copy, ".paste": .paste, ".cancel": .cancel,
    ".multiplayerSwitch": .multiplayerSwitch, ".macPromptsSwitch": .macPromptsSwitch, ".more": .more,
    ".openEntrance": .openEntrance, ".createLink": .createLink, ".newLink": .newLink,
    ".connectLink": .connectLink, ".tailscaleSharing": .tailscaleSharing, ".key(.invite)": .key(.invite),
    ".key(.copyAddress)": .key(.copyAddress), ".reveal": .reveal, ".inviteNearby": .inviteNearby]
  // Every control and what it must pass. Consent: the two switches (Multiplayer, Let this Mac send prompts here), the
  // „…” menu of a card (Remove inside), Open (entrance closed), Resume, Copy invite link, New link, Connect on a pasted
  // link, Invite, Stop and every model position (Code matches · pair, Accept, Decline, Connect on „opened your invite”,
  // Trust new key, Remove, …), and on the screens under the page every position of the screen's model (Preview, Send,
  // Send as shown, Send answer, Decline, Allow, Let it edit files, Cancel question, …). Only Back, the disclosures (also
  // Show details, Compare code and the „?” next to the link), Copy, Paste, Cancel and Show may take focus.
  let expected: [(String, String)] = [
    ("MultiplayerSettingsClassic.backWord", ".back"),
    ("\"Stop\"", ".key(b.action)"),
    ("label", "control"),
    ("\"Multiplayer\"", ".multiplayerSwitch"),
    ("MPEntranceHealth.Copy.details", ".disclosure"),
    ("MPEntranceHealth.Copy.open", ".openEntrance"),
    ("MultiplayerSettingsClassic.Copy.resume", ".key(.acceptRequests(true))"),
    // Etap 5: karta nowego klucza — „Compare code” tylko rozwija, „…” to menu z Remove; przełącznik przy własnym Macu.
    ("MultiplayerSettingsClassic.Copy.compareCode", ".disclosure"),
    ("\"…\"", ".more"),
    ("MultiplayerSettingsClassic.Copy.macPrompts", ".macPromptsSwitch"),
    // Etap 5: „+ Invite” rozwija listę Maków sieci; Invite w wierszu i Send link to zgody.
    ("MultiplayerSettingsClassic.Copy.inviteButton", ".disclosure"),
    ("MultiplayerSettingsClassic.Copy.nearbyInvite", ".inviteNearby"),
    ("MultiplayerSettingsClassic.Copy.nearbyLink", ".createLink"),
    ("g.title", ".disclosure"),
    ("\"Invite\"", ".key(.invite)"),
    ("b", ".reveal"),
    ("MultiplayerSettingsClassic.word(q", ".key(q.action)"),
    ("MultiplayerSettingsClassic.Copy.copyInvite", ".createLink"),
    ("\"?\"", ".disclosure"),
    ("IC.newLink", ".newLink"),
    ("SM.sharingLink", ".tailscaleSharing"),
    ("IC.paste", ".paste"),
    ("invite.joining ? \"Connecting…\" : IC.connect", ".connectLink"),
    ("IC.cancel", ".cancel"),
    ("\"Copy\"", ".copy"),
    ("MultiplayerSettingsClassic.word(k", ".key(k.action)"),
    ("\"Copy\"", ".key(.copyAddress)"),
    ("t.prefix(1", ".key(action)"),
  ]
  let navLabels: Set<String> = ["MultiplayerSettingsClassic.backWord", "MultiplayerSettingsClassic.Copy.inviteButton", "g.title", "b",
                                "IC.paste", "IC.cancel", "MPEntranceHealth.Copy.details", "\"Copy\"",
                                "MultiplayerSettingsClassic.Copy.compareCode", "\"?\""]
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
  let consent: [MPControl] = [.multiplayerSwitch, .macPromptsSwitch, .more, .openEntrance, .createLink,
                              .newLink, .connectLink, .tailscaleSharing, .key(.accept("x")), .key(.decline("x")),
                              .key(.confirmPair("x")), .key(.confirmKey("x")), .key(.invite), .key(.turnOn), .key(.turnOff),
                              .key(.remove("x")), .key(.acceptRequests(true)), .key(.ownControl(true)), .key(.armOwnControl),
                              // Screens under the page: what sends, answers, declines or allows.
                              .key(.previewQuestion), .key(.sendQuestion), .key(.sendQuestionAsShown), .key(.sendAnswer),
                              .key(.sendAsShown), .key(.armDecline), .key(.sendDecline), .key(.allowAgent),
                              .key(.allowChanges), .key(.keepReadOnly), .key(.cancelQuestion("x")), .key(.askAgain("x")),
                              .key(.retry), .key(.stopWork)]
  for c in consent { #expect(!MultiplayerSettingsClassic.takesKeyboardFocus(c), "\(c)") }
  for c: MPControl in [.copy, .paste, .cancel, .disclosure, .back, .reveal, .key(.copyAddress)] {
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
    ("fullOutline()\n          .mpControl(.createLink)", "fullOutline()\n          .mpControl(.copy)"), // Copy invite link
    (".mpControl(.inviteNearby)", ".mpControl(.copy)"),                  // Invite on a Mac of the network
    ("fixedSize()\n          .mpControl(.createLink)", "fixedSize()\n          .mpControl(.disclosure)"), // Send link
    (".mpControl(.newLink)", ".mpControl(.copy)"),
    ("toggle(\"Multiplayer\", .multiplayerSwitch,", "toggle(\"Multiplayer\", .copy,"),
    ("toggle(MultiplayerSettingsClassic.Copy.macPrompts, .macPromptsSwitch,",
     "toggle(MultiplayerSettingsClassic.Copy.macPrompts, .paste,"),      // Let this Mac send prompts here
    (".mpControl(.more)", ".mpControl(.disclosure)"),                     // „…” with Remove inside
    (".mpControl(.openEntrance)", ".mpControl(.copy)"),                  // Open (entrance closed)
    (".mpControl(.key(.acceptRequests(true)))", ".mpControl(.copy)"),    // Resume (questions paused)
    ("      .mpControl(control)", "      .mpControl(.copy)"),             // the toggle helper, both switches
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
  // Etap 3: Ask zszedł z Ustawień (rozmowa stoi pod wcięciem); ekran otwiera już tylko silnik panelu.
  #expect(!r.click(.connected) { $0 == .ask(nora) || $0 == .askAgent(nora) }, "no Ask in Settings")
  r.panel.perform(.ask(nora))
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

/// Atrapa Tailscale: połączony, wejście Multiplayera brak albo jest (`entrance`); udane `serve --bg` je otwiera.
private final class TailscaleRecorder: TailscaleRunner, @unchecked Sendable {
  var calls: [[String]] = []
  var entrance = false
  /// Kod wyjścia `serve --bg …`.
  var onStatus: Int32 = 0
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    calls.append(args)
    switch args {
    case TailscaleProbe.args:
      return (0, try! JSONSerialization.data(withJSONObject: ["BackendState": "Running", "Self": ["DNSName": "studio.example.ts.net."]]))
    case TailscaleProbe.serveStatusArgs:
      let o: [String: Any] = entrance
        ? ["TCP": ["8443": ["HTTPS": true]],
           "Web": ["studio.example.ts.net:8443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47825"]]]]]
        : [:]
      return (0, try! JSONSerialization.data(withJSONObject: o))
    case MultiplayerServe.onArguments:
      if onStatus == 0 { entrance = true }
      return (onStatus, Data())
    case MultiplayerServe.offArguments:
      entrance = false
      return (0, Data())
    default:
      Issue.record("unexpected tailscale call: \(args)")
      return nil
    }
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

// MARK: etap 5 — jedna strona: Remove bez okna, prompty i rola jednym kliknięciem, „Trust new key” z tożsamością

@MainActor @Test func multiplayerPageOneClickRemoveAndOwnPrompts() throws {
  let r = Rig()
  r.panel.oneClick = true
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  var mine = peer("active")
  mine["login"] = "owner@example.test"; mine["sameLogin"] = true; mine["displayName"] = "Laptop"
  r.listening([mine])
  r.panel.poll()
  // Twój Mac pod podpisem „Your Macs”: nazwa Maca, bez wierszy Code/Version/Questions/Prompts here.
  let e = try #require(r.page.lists?.macs.first)
  #expect(e.name == "Laptop" && e.detail.isEmpty && e.prompts == false)
  #expect(!e.notes.contains { ["Code", "Version", "Questions", "Its code", "Prompts here"].contains($0.label ?? "") })
  // „Let this Mac send prompts here”: jedno kliknięcie przełącznika przy Macu, bez kroku uzbrojenia; włącza też
  // prompty z własnych Maków w tym samym geście.
  r.service.replies["POST settings"] = r.service.json(["ok": true])
  r.service.replies["POST peers/own"] = r.service.json(["ok": true])
  r.actions.macPrompts(nora, true)
  let set = try #require(r.service.calls.last { $0.path == "settings" })
  #expect(set.body["ownControl"] as? Bool == true)
  let own = try #require(r.service.calls.last { $0.path == "peers/own" })
  #expect(own.body["peerId"] as? String == nora && own.body["on"] as? Bool == true)
  #expect(r.confirms.isEmpty)
  // Remove: bez okna potwierdzenia (obniżenie zaufania), od razu do usługi.
  r.actions.focus(.mac(nora))
  r.service.replies["POST peers/remove"] = r.service.json(["ok": true])
  #expect(r.click(.connected) { $0 == .remove(nora) })
  #expect(r.confirms.isEmpty)
  #expect(r.service.posts.contains("peers/remove"))
}

@MainActor @Test func multiplayerTrustNewKeyCarriesTailscaleLoginOnlyWhenKnown() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  var p = peer("key-changed")
  p["candidateKeyId"] = String(repeating: "C", count: 43); p["candidateWords"] = "oak · lamp · 12"
  r.listening([p])
  r.panel.poll()
  _ = r.page
  r.service.replies["POST peers/confirm-key"] = r.service.json(["ok": true])
  // Bez flagi (brak loginu): jak dotąd, bez pola tożsamości.
  r.actions.perform(.confirmKey(nora))
  let plain = try #require(r.service.calls.last { $0.path == "peers/confirm-key" })
  #expect(plain.body["identity"] == nil && plain.body["tsLogin"] == nil)
  // Z loginem z `whois`: usługa dostaje konto i sama sprawdza je oraz klucz pod adresem.
  r.panel.tailscaleLogin = { _ in "nora@example.test" }
  r.actions.perform(.confirmKey(nora))
  let id = try #require(r.service.calls.last { $0.path == "peers/confirm-key" })
  #expect(id.body["identity"] as? String == "tailscale" && id.body["tsLogin"] as? String == "nora@example.test")
  // Słowo przycisku na stronie.
  #expect(MultiplayerSettingsClassic.word(MPKey(.cmdEnter, "⌘↵", "confirm", .confirmKey(nora))) == "Trust new key")
}

@MainActor @Test func multiplayerInviteNearbyFallsBackToPlainInviteWhenIdentityUnconfirmed() throws {
  let r = Rig()
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  r.listening([])
  r.panel.poll()
  let m = MPNearbyMac(address: "https://nora.example.ts.net:8443", macName: "NoraBook", ownerName: "Nora", login: "nora@example.test",
                      ip: "100.100.1.2", own: false)
  r.service.replies["POST peers/invite"] = .refused(status: 409, code: "identity-unconfirmed")
  r.panel.inviteNearby(m, tsLogin: "nora@example.test")
  let invites = r.service.calls.filter { $0.path == "peers/invite" }
  // Pierwsze z kontem, drugie (to samo kliknięcie) zwykłe; nazwa osoby, nie Maca.
  #expect(invites.count == 2)
  #expect(invites[0].body["tsLogin"] as? String == "nora@example.test")
  #expect(invites[1].body["identity"] == nil && invites[1].body["displayName"] as? String == "Nora")
}

/// Kadry strony poza ekranem (okno nigdy nie wychodzi na ekran). Tylko ciemny wygląd: okno ustawień jest celowo ciemne
/// (`SettingsPanelWindow` stawia `darkAqua`, paleta `WindowTokens.Classic` nie ma wariantu jasnego), więc kadr jasny byłby
/// tym samym obrazem. Tylko z MP_ETAP5_ZRZUTY=<katalog>.
@MainActor @Test func multiplayerEtap5Renders() throws {
  guard let dir = ProcessInfo.processInfo.environment["MP_ETAP5_ZRZUTY"], !dir.isEmpty else { return }
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  let noraAddress = "https://nora.example.ts.net:8443"
  func render(_ name: String, _ r: Rig, nearby: [MultiplayerNearby.Row] = [], whois: [String: String] = [:],
              comparing: Set<String> = []) throws {
    let box = MultiplayerNearbyBox()
    box.open = !nearby.isEmpty
    box.rows = nearby
    box.whoisLogins = whois
    MultiplayerNearbyBox.shared = box
    let v = MultiplayerClassicView(model: r.panel.model, actions: r.actions, nearby: box, comparing: comparing)
      .padding(24).frame(width: 640).background(SettingsClassicUI.fill)
    let host = NSHostingView(rootView: v)
    let w = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 900), styleMask: [.borderless],
                     backing: .buffered, defer: true)
    w.appearance = NSAppearance(named: .darkAqua)
    host.appearance = w.appearance
    w.contentView = host
    let size = host.fittingSize
    host.frame = NSRect(x: 0, y: 0, width: 640, height: max(size.height, 200))
    for _ in 0..<6 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    let png = try #require(rep.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
  }
  let r = Rig()
  r.panel.oneClick = true
  r.controller.helloSent()
  r.panel.opened()
  r.panel.perform(.turnOn)
  func pair(_ id: String, _ name: String, _ state: String, login: String, host: String, own: Bool = false) -> [String: Any] {
    var p = peer(state)
    p["peerId"] = id; p["displayName"] = name; p["login"] = login; p["address"] = "https://\(host).example.ts.net:8443"
    if own { p["sameLogin"] = true }
    return p
  }
  var laptop = pair("peer_0000000000000002", "Laptop", "active", login: "owner@example.test", host: "laptop", own: true)
  laptop["role"] = "own"
  let studio = pair("peer_0000000000000005", "Studio", "active", login: "owner@example.test", host: "studio", own: true)
  let sam = pair("peer_0000000000000003", "Sam", "paused", login: "sam@example.test", host: "sam-mini")
  let ola = pair("peer_0000000000000004", "Ola", "active", login: "ola@example.test", host: "ola-air")
  var piotr = pair("peer_0000000000000006", "Piotr", "active", login: "p@example.test", host: "piotr-mini")
  piotr["needsUpdate"] = "they"
  var nkey = peer("key-changed")
  nkey["candidateKeyId"] = String(repeating: "C", count: 43); nkey["candidateWords"] = "oak · lamp · 12"
  r.listening([laptop, studio, sam, ola, piotr, nkey])
  // Prompty z własnych Maków włączone (Laptop ma rolę, Studio nie): przełączniki przy Makach pokazują oba stany.
  r.service.replies["GET status"] = r.service.json([
    "ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://desk.example.ts.net:8443",
    "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false, "ownControl": true,
    "selfLogin": "owner@example.test", "counts": ["peers": 6, "inbox": 0, "outbox": 0]])
  r.panel.poll()
  let rows = [
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://ewa.example.ts.net:8443", macName: "Ewa’s MacBook Air", ownerName: "Ewa",
                                           login: "ewa@example.test", ip: nil, own: false), state: .ready),
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://old.example.ts.net:8443", macName: "Mini", ownerName: "Marek",
                                           login: "m@example.test", ip: nil, own: false), state: .older),
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://home.example.ts.net:8443", macName: "Home iMac", ownerName: "Klem",
                                           login: "owner@example.test", ip: nil, own: true), state: .ready),
    // Sam ma tu parę: lista „+ Invite” go nie pokazuje.
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://sam-mini.example.ts.net:8443", macName: "sam-mini", ownerName: "Sam",
                                           login: "sam@example.test", ip: nil, own: false), state: .ready),
  ]
  defer {
    MultiplayerSettingsClassic.tailscaleIdentity = false
    MultiplayerNearbyBox.shared = MultiplayerNearbyBox()
  }
  MultiplayerSettingsClassic.tailscaleIdentity = false
  // Etap 2 w miejscu `agentRead`: dwa projekty (jeden zaznaczony), Ola z „Always allow”, Piotr pyta najpierw.
  let agent = MultiplayerAgentAnswerBox.shared
  defer { agent.projects = []; agent.people = [] }
  agent.projects = try JSONDecoder().decode([MPAgentProject].self, from: JSONSerialization.data(withJSONObject: [
    ["path": "/Users/you/Projects/clinic-site", "name": "clinic-site", "label": "clinic-site", "shown": "~/Projects/clinic-site",
     "on": true, "known": true],
    ["path": "/Users/you/Projects/notes", "name": "notes", "label": "notes", "shown": "~/Projects/notes", "on": false,
     "known": true]]))
  var olaAgent = ola; olaAgent["alwaysAllow"] = true; olaAgent["agentAnswers24h"] = 3
  var piotrAgent = pair("peer_0000000000000006", "Piotr", "active", login: "p@example.test", host: "piotr-mini")
  piotrAgent["holdAnswers"] = true
  agent.people = try JSONDecoder().decode([MultiplayerPeer].self,
                                          from: JSONSerialization.data(withJSONObject: [olaAgent, piotrAgent]))
  try render("strona", r)
  try render("plus-invite", r, nearby: rows)
  try render("trust-new-key-niepotwierdzony", r)
  try render("trust-new-key-niepotwierdzony-compare", r, comparing: [nora])
  MultiplayerSettingsClassic.tailscaleIdentity = true
  try render("trust-new-key-potwierdzony", r, whois: [noraAddress: "nora@example.test"])
  // Etap 3: ustawienia agenta jednej osoby w jej rozwinięciu (Ola z „Always allow”).
  MultiplayerSettingsClassic.tailscaleIdentity = false
  r.listening([laptop, studio, sam, olaAgent, piotr, nkey])
  r.panel.poll()
  r.actions.focus(.person("peer_0000000000000004"))
  try render("osoba-agent", r)
}

/// Etap 2: część „Your agent” (projekty agenta, „Always allow”, „Hold answers for review”, od etapu 4 wiersz
/// „/ask in Claude”) trzyma tę samą twardą linię: każdy przełącznik i przycisk odmawia fokusu klawiatury, żaden skrót
/// ani przycisk domyślny.
@MainActor @Test func agentAnswerControlsNeverTakeKeyboardFocus() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let src = try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/Settings/MultiplayerAgentAnswerView.swift"), encoding: .utf8)
  let code = src.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
  let re = try NSRegularExpression(pattern: #"\b(Toggle|Button)\("#)
  let controls = re.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
  // Etap 3: przełącznik projektu, menu „…”, „Turn off” i przełącznik „Hold answers for review” osoby; etap 4: przycisk
  // wiersza „/ask in Claude”.
  #expect(controls == 5)
  #expect(code.components(separatedBy: ".focusable(false)").count - 1 == controls)
  #expect(!code.contains("keyboardShortcut") && !code.contains("defaultAction"))
}

/// Etap 4: wiersz „/ask in Claude” w Settings › Multiplayer — jedno zdanie i jeden przycisk na stan; stan nieznany
/// (brak CLI usługi) = bez wiersza; po instalacji „Remove /ask” (ta sama etykieta co `ask.uninstall` w liście).
@Test func askRowWSettingsJedenPrzyciskNaStan() {
  #expect(MultiplayerAgentAnswerSection.askLine(.unknown) == nil)
  #expect(MultiplayerAgentAnswerSection.askLine(.offer)?.button == AskCommandModel.button)
  #expect(MultiplayerAgentAnswerSection.askLine(.offer)?.line == AskCommandModel.offerLine)
  #expect(MultiplayerAgentAnswerSection.askLine(.working)?.button == nil)
  for p in [AskCommandModel.Phase.done, .installed] {
    #expect(MultiplayerAgentAnswerSection.askLine(p)?.button == AgentOperations.spec(.askUninstall).label)
  }
  #expect(MultiplayerAgentAnswerSection.askLine(.failed("x"))?.button == AgentOperations.spec(.askInstall).label)
}
