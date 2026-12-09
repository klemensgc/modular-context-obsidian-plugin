// „Invite someone” as data: the inviting side makes, copies and renews a link; the invited side pastes it, sees who it
// is for and joins only with Connect. The link never reaches a log line or a description of the model, and is gone
// after `forget()`. People: the card „opened your invite” accepts the existing way, a key that differs from the link
// only offers the code comparison. Stand-in transport, no service, no port.
import Foundation
import Testing
@testable import MOCore

private let nowMs: Int64 = 1_800_000_000_000
private let secret = "s3cr" + String(repeating: "x", count: 39)
private func b64url(_ d: Data) -> String {
  d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
private func link(e: Int64 = nowMs + 3_600_000, name: String = "Nora") -> String {
  let o: [String: Any] = ["v": 1, "a": "https://nora-mac.example.ts.net:8443", "n": name, "k": String(repeating: "K", count: 43),
                          "t": secret, "e": e]
  return MultiplayerInviteLink.prefix + b64url(try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]))
}

private final class Service: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [(path: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    calls.append((path, body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]))
    done(replies[path] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var paths: [String] { calls.map(\.path) }
}

private final class Rig {
  let service = Service()
  var copied: [String] = []
  var logs: [String] = []
  lazy var model = MultiplayerInviteModel(client: MultiplayerClient(transport: service), copy: { [unowned self] in copied.append($0) },
                                          now: { Date(timeIntervalSince1970: Double(nowMs) / 1000) },
                                          log: { [unowned self] in logs.append($0) })
}

@Suite struct MultiplayerInviteModelTests {
  @Test func tworzyKopiujeIOdnawiaLink() {
    let r = Rig()
    let made = link()
    r.service.replies["peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": nowMs + 86_400_000])
    #expect(r.service.calls.isEmpty, "nothing is made before the click")
    r.model.create(on: true, listening: true) { Issue.record("already on: no turn on") }
    #expect(r.model.stage == .made(MPMadeLink(text: made, expiresAtMs: nowMs + 86_400_000)))
    r.model.copyLink()
    #expect(r.copied == [made])
    #expect(r.model.copied)

    // New link: open links stop first, then a new one is made.
    r.service.replies["peers/links/revoke"] = r.service.json(["ok": true, "revoked": 1])
    r.model.newLink()
    #expect(r.service.paths == ["peers/link", "peers/links/revoke", "peers/link"])
    #expect(!r.model.copied)

    // Revoke not done: no new link, one sentence.
    r.service.replies["peers/links/revoke"] = .refused(status: 503, code: "not-saved")
    r.model.newLink()
    #expect(r.model.stage == .failed(MultiplayerInviteModel.Copy.notStopped))
    #expect(r.service.paths.last == "peers/links/revoke")
  }

  @Test func przyWylaczonymKlikWlaczaALinkCzekaNaNasluch() {
    let r = Rig()
    r.service.replies["peers/link"] = r.service.json(["ok": true, "link": link(), "expiresAt": nowMs + 1])
    var turnedOn = 0
    r.model.create(on: false, listening: false) { turnedOn += 1 }
    #expect(turnedOn == 1)
    #expect(r.model.stage == .making)
    #expect(r.service.calls.isEmpty)
    r.model.listening(false)
    #expect(r.service.calls.isEmpty)
    r.model.listening(true)
    #expect(r.service.paths == ["peers/link"])
    // Listening again later makes nothing new.
    r.model.listening(true)
    #expect(r.service.paths == ["peers/link"])
  }

  @Test func odmowaTworzeniaJednymZdaniem() {
    let r = Rig()
    r.service.replies["peers/link"] = .refused(status: 409, code: "no-address")
    r.model.create(on: true, listening: true) {}
    #expect(r.model.stage == .failed(MultiplayerInviteModel.Copy.noTailscale))
    r.service.replies["peers/link"] = .failed
    r.model.create(on: true, listening: true) {}
    #expect(r.model.stage == .failed(MultiplayerInviteModel.Copy.noService))
  }

  /// Privacy: the link (and its secret) is in no log line, no description and no reflection of the model, and
  /// `forget()` drops it.
  @Test func linkNieWychodziDoDziennikaIOpisu() {
    let r = Rig()
    let made = link()
    r.service.replies["peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": nowMs + 1])
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out"], "delivered": true])
    r.model.create(on: true, listening: true) {}
    r.model.setField(link(name: "Sam"))
    r.model.connect()
    guard case let .made(l) = r.model.stage else { Issue.record("no link"); return }
    let dumps = [String(describing: l), String(reflecting: l), String(describing: r.model.stage), String(reflecting: r.model.stage),
                 "\(Mirror(reflecting: l).children.map { "\($0.value)" })"] + r.logs
    #expect(!r.logs.isEmpty)
    for d in dumps {
      #expect(!d.contains(secret), "the secret leaked: \(d.prefix(40))")
      #expect(!d.contains(MultiplayerInviteLink.prefix))
    }
    r.model.forget()
    #expect(r.model.stage == .none && r.model.field.isEmpty && r.model.card == nil)
  }

  @Test func wklejenieNieDolaczaDolaczaTylkoConnect() {
    let r = Rig()
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out", "viaLink": true],
                                                      "delivered": true])
    r.model.paste { link() }
    #expect(r.model.cardName == "Nora" && r.model.cardHost == "nora-mac.example.ts.net")
    r.model.open(link())
    #expect(r.service.calls.isEmpty, "pasting or opening a link never joins")
    var joined = 0
    r.model.onJoined = { joined += 1 }
    r.model.connect()
    #expect(r.service.paths == ["peers/join"])
    #expect(r.service.calls[0].body["link"] as? String == link())
    #expect(joined == 1)
    #expect(r.model.card == nil && r.model.field.isEmpty)
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.sent)
    // Without a card, Connect sends nothing.
    r.model.connect()
    #expect(r.service.paths == ["peers/join"])
  }

  /// Off: pasting turns nothing on; Connect is the gesture that turns Multiplayer on, and `peers/join` waits until the
  /// service listens. A turn-on that gets stuck ends in one sentence with nothing sent.
  @Test func connectPrzyWylaczonymWlaczaIDolaczaPoNasluchu() {
    let r = Rig()
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out", "viaLink": true],
                                                      "delivered": true])
    r.model.paste { link() }
    #expect(r.service.calls.isEmpty)
    var turnOns = 0
    r.model.connect(on: false, listening: false) { turnOns += 1 }
    #expect(turnOns == 1)
    #expect(r.model.waitingToJoin && r.model.joining)
    #expect(r.service.calls.isEmpty, "no join before the service listens")
    r.model.listening(false)
    #expect(r.service.calls.isEmpty)
    r.model.listening(true)
    #expect(r.service.paths == ["peers/join"])
    #expect(r.model.asked == "Nora")
    #expect(!r.model.waitingToJoin)

    let stuck = Rig()
    stuck.model.paste { link() }
    stuck.model.connect(on: false, listening: false) {}
    stuck.model.listening(false, stuck: MultiplayerInviteModel.Copy.notOn)
    #expect(stuck.model.sentence?.text == MultiplayerInviteModel.Copy.notOn)
    #expect(!stuck.model.joining && stuck.model.card != nil, "the card stays for another try")
    stuck.model.listening(true)
    #expect(stuck.service.calls.isEmpty, "a stuck turn-on never sends later")

    // Cancel while waiting: nothing is sent when the service starts listening.
    let cancel = Rig()
    cancel.model.paste { link() }
    cancel.model.connect(on: true, listening: false) { Issue.record("already on: no turn on") }
    cancel.model.cancelCard()
    #expect(!cancel.model.waitingToJoin && !cancel.model.joining, "Cancel ends the wait")
    cancel.model.listening(true)
    #expect(cancel.service.calls.isEmpty)
  }

  /// Consent: a waiting Connect belongs to the card it was clicked on. Another link in the field, Paste or Cancel
  /// while waiting ends the wait, and nothing is sent when the service starts listening.
  @Test func czekajaceConnectTylkoDlaKliknietejKarty() {
    let ok = MultiplayerCallResult.ok(try! JSONSerialization.data(withJSONObject:
      ["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out", "viaLink": true], "delivered": true]))

    // Field changed to another link after Connect.
    let typed = Rig()
    typed.service.replies["peers/join"] = ok
    typed.model.paste { link() }
    typed.model.connect(on: false, listening: false) {}
    #expect(typed.model.waitingToJoin)
    typed.model.setField(link(name: "Sam"))
    #expect(!typed.model.waitingToJoin && !typed.model.joining)
    #expect(typed.model.cardName == "Sam")
    typed.model.listening(true)
    #expect(typed.service.calls.isEmpty, "no join for a card nobody clicked Connect on")

    // Paste of another link after Connect.
    let pasted = Rig()
    pasted.service.replies["peers/join"] = ok
    pasted.model.paste { link() }
    pasted.model.connect(on: true, listening: false) {}
    pasted.model.paste { link(name: "Sam") }
    #expect(!pasted.model.waitingToJoin && !pasted.model.joining)
    pasted.model.listening(true)
    #expect(pasted.service.calls.isEmpty)

    // Cancel while waiting, then another link: still nothing.
    let cancel = Rig()
    cancel.service.replies["peers/join"] = ok
    cancel.model.paste { link() }
    cancel.model.connect(on: false, listening: false) {}
    cancel.model.cancelCard()
    #expect(!cancel.model.waitingToJoin && !cancel.model.joining)
    cancel.model.paste { link(name: "Sam") }
    cancel.model.listening(true)
    #expect(cancel.service.calls.isEmpty)

    // Connect on the new card is a new click: it joins that link once the service listens.
    cancel.model.connect(on: true, listening: false) {}
    cancel.model.listening(true)
    #expect(cancel.service.paths == ["peers/join"])
    #expect(cancel.service.calls[0].body["link"] as? String == link(name: "Sam"))
  }

  @Test func linkInnejWersjiMowiOAktualizacji() {
    let r = Rig()
    let body = String(link().dropFirst(MultiplayerInviteLink.prefix.count))
    r.model.setField("modularos://join#v2." + body)
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.newer)
    r.model.setField("modularos://join#v0." + body)
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.update)
    r.model.setField("modularos://join#vx." + body)
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.invalid)
    #expect(MultiplayerInviteLink.version(link()) == 1)
    #expect(r.service.calls.isEmpty)
  }

  @Test func cancelZdejmujeKarteBezWysylki() {
    let r = Rig()
    r.model.setField(link())
    r.model.cancelCard()
    r.model.connect()
    #expect(r.service.calls.isEmpty)
  }

  @Test func zlyIWygaslyLinkJednymZdaniemBezKarty() {
    let r = Rig()
    r.model.setField("modularos://join#v1.nope")
    #expect(r.model.card == nil && r.model.sentence?.text == MultiplayerInviteModel.Copy.invalid)
    r.model.setField(link(e: nowMs - 1))
    #expect(r.model.card == nil && r.model.sentence?.text == MultiplayerInviteModel.Copy.expired)
    #expect(r.service.calls.isEmpty)
  }

  @Test func odmowyDolaczeniaProstymZdaniem() {
    let cases: [(String, String)] = [
      ("link-used", MultiplayerInviteModel.Copy.used), ("link-expired", MultiplayerInviteModel.Copy.expired),
      ("link-invalid", MultiplayerInviteModel.Copy.invalid), ("bad-link", MultiplayerInviteModel.Copy.invalid),
      ("update-needed", "The other Mac needs an update."), ("own-link", MultiplayerInviteModel.Copy.own),
      ("no-address", MultiplayerInviteModel.Copy.noTailscale),
    ]
    for (code, text) in cases {
      let r = Rig()
      r.service.replies["peers/join"] = .refused(status: 409, code: code)
      r.model.setField(link())
      r.model.connect()
      #expect(r.model.sentence?.text == text, "\(code)")
      #expect(r.model.card == nil)
    }
    let r = Rig()
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1"], "delivered": false, "hint": "unreachable"])
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.unreachable)
  }

  /// Connect when the other Mac is silent: the service answers with `unreachable` (the invite waits), and only a silent
  /// own service reads as "modularOS didn't answer". Pasting the link again for a pair that waits says so, one pair.
  @Test func drugiMacMilczyAWlasnaUslugaNie() {
    let r = Rig()
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out"], "delivered": false, "hint": "unreachable"])
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.unreachable)
    #expect(r.model.sentence?.text != MultiplayerInviteModel.Copy.noService)
    #expect(r.model.asked == "Nora", "the pair waits under Connected")

    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1"], "delivered": false, "already": true])
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.alreadyTrying)
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1"], "delivered": true, "already": true])
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.alreadySent)
    r.service.replies["peers/join"] = .refused(status: 409, code: "duplicate")
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.listed)

    r.service.replies["peers/join"] = .failed
    r.model.setField(link())
    r.model.connect()
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.noService, "only the own service's silence")
    #expect(!r.logs.joined().contains(secret), "the link never reaches the log")
  }

  /// Routes that wait on the other Mac get more time in the app than the service waits on it (15 s); every other route
  /// keeps the short limit. The service side of the same relation: `peer-wait.test.ts`.
  @Test func limitTrasyCzekajacejNaDrugiMac() {
    let long = LocalMultiplayerTransport.peerWaitTimeoutMs
    for path in ["peers/join", "peers/invite", "peers/accept"] {
      #expect(LocalMultiplayerTransport.limitMs(method: "POST", path: path) == long, "\(path)")
    }
    #expect(long > 15_000 + 2_000)
    for (m, path) in [("GET", "status"), ("GET", "peers"), ("POST", "peers/link"), ("POST", "outbox/send"), ("GET", "outbox/x/live?after=0&wait=0")] {
      #expect(LocalMultiplayerTransport.limitMs(method: m, path: path) == LocalMultiplayerTransport.timeoutMs, "\(m) \(path)")
    }
  }

  /// A late answer after the page closed does not bring the link back.
  @Test func spoznionaOdpowiedzPoZamknieciuNieWraca() {
    final class Later: MultiplayerTransport {
      var pending: [(MultiplayerCallResult) -> Void] = []
      func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) { pending.append(done) }
    }
    let t = Later()
    let m = MultiplayerInviteModel(client: MultiplayerClient(transport: t), copy: { _ in })
    m.create(on: true, listening: true) {}
    m.forget()
    t.pending.first?(.ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "link": link(), "expiresAt": nowMs])))
    #expect(m.stage == .none)
  }
}

// MARK: People — the link card and a key that differs from the link

private func peer(_ state: String, viaLink: Bool? = nil, mismatch: Bool? = nil) -> MultiplayerPeer {
  MultiplayerPeer(peerId: "peer_0000000000000001", login: "nora@example.test", displayName: "Nora",
                  address: "https://nora-mac.example.ts.net:8443", state: state, keyId: String(repeating: "B", count: 43),
                  words: "maple · river · 47", sameLogin: false, viaLink: viaLink, linkKeyMismatch: mismatch)
}

private func status() -> MultiplayerStatus {
  try! MultiplayerDecode.status(try! JSONSerialization.data(withJSONObject: [
    "ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://studio.example.ts.net:8443",
    "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
    "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]))
}

@Suite struct MultiplayerLinkPeopleTests {
  @Test func kartaOpenedYourInviteZgodaIstniejacaDroga() throws {
    let p = peer("invited-in", viaLink: true)
    var i = MultiplayerPaneInput(vault: .empty, command: "tailscale serve", thisMac: "Studio")
    i.peers = [p]
    let (row, sub, keys) = MultiplayerPane.personRow(p, focused: false, input: i, status: status())
    let card = try #require(row.invite)
    #expect(card.title == "Nora opened your invite")
    #expect(card.detail == "nora-mac.example.ts.net · nora@example.test · asks to connect with this Mac.")
    #expect(card.keys.map(\.action) == [.accept(p.peerId), .decline(p.peerId)])
    // Connect is a raise of trust: only ⌘↵ or a click, never Enter or space.
    #expect(card.keys[0].stroke == .cmdEnter && card.keys[1].keeps)
    #expect(keys == card.keys)
    #expect(sub.isEmpty)
    #expect(!card.detail.contains("maple") && !card.title.contains("code"))
    // Without viaLink the row stays the code card.
    let plain = MultiplayerPane.personRow(peer("invited-in"), focused: true, input: i, status: status())
    #expect(plain.0.invite == nil)
    #expect(plain.2.first?.word == "codes match · pair")
  }

  @Test func kluczInnyNizWLinkuTylkoPorownanieKodu() {
    let p = peer("unconfirmed", viaLink: true, mismatch: true)
    var i = MultiplayerPaneInput(vault: .empty, command: "tailscale serve", thisMac: "Studio")
    i.peers = [p]
    let (row, sub, keys) = MultiplayerPane.personRow(p, focused: true, input: i, status: status())
    #expect(row.invite == nil)
    #expect(row.state == "key doesn’t match the link")
    #expect(sub.contains(.warning("their Mac answered with a different key")))
    #expect(sub.contains(.labeled("their code", "maple · river · 47", right: nil, tone: .tx, strong: true)))
    #expect(keys.map(\.action) == [.confirmPair(p.peerId), .remove(p.peerId)])
    #expect(!keys.contains { if case .accept = $0.action { return true } else { return false } })
  }

  // MARK: polecenie `modularos` (karta pytania aplikacji)

  /// „Allow” na karcie `do multiplayer.invite`: link powstaje i od razu idzie do schowka (gest człowieka); przy
  /// wyłączonym Multiplayerze kopiuje dopiero po nasłuchu, a link już zrobiony kopiuje bez nowego.
  @Test func allowRobiLinkIKopiujeGoDoSchowka() {
    let r = Rig()
    let made = link()
    r.service.replies["peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": nowMs + 86_400_000])
    var turnedOn = 0
    r.model.createAndCopy(on: false, listening: false) { turnedOn += 1 }
    #expect(turnedOn == 1 && r.copied.isEmpty && r.service.calls.isEmpty)
    r.model.listening(true)
    #expect(r.copied == [made] && r.model.copied)
    r.model.createAndCopy(on: true, listening: true) {}
    #expect(r.copied == [made, made] && r.service.paths == ["peers/link"])
    #expect(!r.logs.joined().contains(secret) && !String(describing: r.model.stage).contains(secret))
    // Kontrola: zwykłe „Create invite link” nie dotyka schowka.
    let plain = Rig()
    plain.service.replies["peers/link"] = plain.service.json(["ok": true, "link": made, "expiresAt": nowMs + 1])
    plain.model.create(on: true, listening: true) {}
    #expect(plain.copied.isEmpty)
    // Utknięte włączenie: nic nie trafia do schowka później.
    let stuck = Rig()
    stuck.service.replies["peers/link"] = stuck.service.json(["ok": true, "link": made, "expiresAt": nowMs + 1])
    stuck.model.createAndCopy(on: false, listening: false) {}
    stuck.model.listening(false, stuck: MultiplayerInviteModel.Copy.noTailscale)
    stuck.model.create(on: true, listening: true) {}
    #expect(stuck.copied.isEmpty)
  }

  /// Schowek po „Paste link”: link → karta; pusty, inny tekst, wygasły i inna wersja → jedno zdanie z listy kart.
  @Test func schowekPoPasteLinkDajeKarteAlboZdanie() {
    let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
    if case let .link(l, text) = MultiplayerInviteModel.pasted("  " + link() + "\n", now: now) {
      #expect(l.displayName == "Nora" && l.host == "nora-mac.example.ts.net" && text == link())
    } else { Issue.record("link nie dał karty") }
    #expect(MultiplayerInviteModel.pasted(nil, now: now) == .noLink(MultiplayerInviteModel.Copy.terminalNoLink))
    #expect(MultiplayerInviteModel.pasted("hello", now: now) == .noLink(MultiplayerInviteModel.Copy.terminalNoLink))
    #expect(MultiplayerInviteModel.pasted(link(e: nowMs - 1), now: now) == .noLink(MultiplayerInviteModel.Copy.expired))
    for case let .noLink(why) in [MultiplayerInviteModel.pasted("", now: now), MultiplayerInviteModel.pasted(link(e: nowMs - 1), now: now),
                                 MultiplayerInviteModel.pasted("modularos://join#v1.@@", now: now)] {
      #expect(MultiplayerInviteModel.Copy.terminalRetryReasons.contains(why), "\(why)")
    }
  }

  /// Wynik „Connect” dla polecenia: klasa, bez nazwy i linku.
  @Test func wynikDolaczeniaToKlasa() {
    let r = Rig()
    r.service.replies["peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_1", "state": "invited-out"], "delivered": false, "hint": "unreachable"])
    r.model.setField(link())
    #expect(r.model.joinOutcome == nil)
    r.model.connect()
    #expect(r.model.joinOutcome == .sent)
    #expect(r.model.sentence?.text == MultiplayerInviteModel.Copy.unreachable)
    for (code, want) in [("link-used", MultiplayerInviteModel.JoinOutcome.badLink), ("not-accepting", .badLink), ("no-address", .notReady),
                         ("duplicate", .listed), ("clock-skew", .notReady)] {
      let x = Rig()
      x.service.replies["peers/join"] = .refused(status: 409, code: code)
      x.model.setField(link())
      x.model.connect()
      #expect(x.model.joinOutcome == want, "\(code)")
    }
    let silent = Rig()
    silent.service.replies["peers/join"] = .failed
    silent.model.setField(link())
    silent.model.connect()
    #expect(silent.model.joinOutcome == .notReady)
  }
}
