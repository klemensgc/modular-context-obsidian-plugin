// Kontrakt tras Multiplayera po stronie aplikacji: modele panelu dekodują wzorce usługi czytane wprost z `core/`
// (`core/packages/daemon/src/multiplayer/testing/contract/*.json`; jedyne źródło, kopii w aplikacji nie ma).
// Test pada, gdy wzorzec zmieni albo usunie pole, które aplikacja czyta, i gdy pole oznaczone we wzorcu jako
// `nullable` nie da się zdekodować jako null. Usługi ten test nie sprawdza: robi to `contract.test.ts` w `core/`.
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
private let contractDir = repo.appendingPathComponent("core/packages/daemon/src/multiplayer/testing/contract")

private struct Pattern {
  var sample: [String: Any]
  var nullable: [String]
  var optional: [String]
}

private func pattern(_ name: String) throws -> Pattern {
  let d = try Data(contentsOf: contractDir.appendingPathComponent("\(name).json"))
  let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
  return Pattern(sample: try #require(o["sample"] as? [String: Any]),
                 nullable: o["nullable"] as? [String] ?? [], optional: o["optional"] as? [String] ?? [])
}

/// Wstawia null (albo usuwa klucz) pod ścieżką `a.b`, `a[].b` we wszystkich elementach tablic.
private func edit(_ v: Any, _ path: [String], remove: Bool) -> Any {
  guard let head = path.first else { return v }
  if head.hasSuffix("[]") {
    let k = String(head.dropLast(2))
    guard var o = v as? [String: Any], let arr = o[k] as? [Any] else { return v }
    o[k] = arr.map { path.count == 1 ? (remove ? $0 : NSNull()) : edit($0, Array(path.dropFirst()), remove: remove) }
    return o
  }
  guard var o = v as? [String: Any] else { return v }
  if path.count == 1 {
    if remove { o[head] = nil } else { o[head] = NSNull() }
  } else if let inner = o[head] {
    o[head] = edit(inner, Array(path.dropFirst()), remove: remove)
  }
  return o
}

private func data(_ o: Any) throws -> Data { try JSONSerialization.data(withJSONObject: o) }

@Suite struct MultiplayerContractTests {
  @Test func wzorceLezaWCoreIMajaTrasyCzytanePrzezPanel() throws {
    for n in ["status", "peers", "own"] {
      #expect(FileManager.default.fileExists(atPath: contractDir.appendingPathComponent("\(n).json").path), "brak \(n).json")
    }
  }

  @Test func statusZWzorcaDekodujeSieTakzeZNullami() throws {
    let p = try pattern("status")
    let s = try MultiplayerDecode.status(try data(p.sample))
    #expect(s.gate == p.sample["gate"] as? String)
    #expect(s.words == p.sample["words"] as? String)
    #expect(s.ownControl == p.sample["ownControl"] as? Bool)
    #expect(s.acceptRequests == p.sample["acceptRequests"] as? Bool)
    for n in p.nullable {
      let d = try data(edit(p.sample, n.components(separatedBy: "."), remove: false))
      #expect((try? MultiplayerDecode.status(d)) != nil, "status: \(n) = null")
    }
    // Każde pole, które panel czyta, jest we wzorcu (zmiana nazwy po stronie usługi kładzie ten test).
    for k in ["enabled", "listening", "gate", "selfAddress", "keyId", "words", "ownControl", "selfLogin", "acceptRequests"] {
      #expect(p.sample[k] != nil, "status bez \(k)")
      let d = try data(edit(p.sample, [k], remove: true))
      if !["selfAddress", "keyId", "words", "selfLogin"].contains(k) {
        #expect((try? MultiplayerDecode.status(d)) == nil, "status bez \(k) nie powinien się zdekodować")
      }
    }
  }

  @Test func peersZWzorcaDekodujeSieTakzeZNullamiIBezPolOpcjonalnych() throws {
    let p = try pattern("peers")
    let peers = try MultiplayerDecode.peers(try data(p.sample))
    let first = try #require((p.sample["peers"] as? [[String: Any]])?.first)
    #expect(peers.count == 1)
    #expect(peers[0].peerId == first["peerId"] as? String)
    #expect(peers[0].role == first["role"] as? String)
    #expect(peers[0].candidateWords == first["candidateWords"] as? String)
    #expect(peers[0].version == first["version"] as? String)
    #expect(p.nullable.contains("peers[].version"))
    for n in p.nullable + p.optional {
      let d = try data(edit(p.sample, n.components(separatedBy: "."), remove: p.optional.contains(n)))
      #expect((try? MultiplayerDecode.peers(d)) != nil, "peers: \(n)")
    }
    for k in ["peerId", "displayName", "address", "state", "role", "sameLogin"] {
      #expect(first[k] != nil, "peers[] bez \(k)")
      let d = try data(edit(p.sample, ["peers[]", k], remove: true))
      #expect((try? MultiplayerDecode.peers(d)) == nil, "peers[] bez \(k) nie powinien się zdekodować")
    }
  }

  @Test func ownZWzorcaDekodujeSie() throws {
    let p = try pattern("own")
    let macs = try MultiplayerDecode.own(try data(p.sample))
    #expect(macs.first?.roleHere == ((p.sample["macs"] as? [[String: Any]])?.first?["roleHere"] as? String))
    for n in p.nullable {
      let d = try data(edit(p.sample, n.components(separatedBy: "."), remove: false))
      #expect((try? MultiplayerDecode.own(d)) != nil, "own: \(n) = null")
    }
  }

  /// Trasy listy „people”, które woła panel, i kształt odpowiedzi `peers/invite`/`peers/accept`, z którego panel
  /// czyta `peer.peerId`, `peer.state`, `delivered` i `hint` (z kodu usługi; wzorca tej odpowiedzi nie ma).
  @Test func trasyOsobIstniejaWUsludzeIOdpowiedzZaproszeniaSieDekoduje() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("core/packages/daemon/src/multiplayer/local-routes.ts"), encoding: .utf8)
    for r in ["\"peers/invite\"", "\"peers/accept\"", "\"peers/decline\"", "\"peers/remove\"", "\"peers/confirm\"",
              "\"peers/confirm-key\"", "[\"peers/pause\", \"paused\"]", "[\"peers/resume\", \"active\"]"] {
      #expect(src.contains(r), "brak trasy \(r)")
    }
    #expect(src.contains("peer: core.peerView(out.peer), delivered: out.delivered, ...(out.hint ? { hint: out.hint } : {})"))
    #expect(src.contains("patch.acceptRequests === true"))
    let peers = try pattern("peers")
    let one = try #require((peers.sample["peers"] as? [[String: Any]])?.first)
    let body = try data(["ok": true, "peer": one, "delivered": false, "hint": "clock-skew"])
    let o = try #require(MultiplayerPairOutcome.decode(body))
    #expect(o.peer?.peerId == one["peerId"] as? String)
    #expect(o.peer?.state == one["state"] as? String)
    #expect(o.delivered == false && o.hint == "clock-skew")
    #expect(MultiplayerPairOutcome.decode(try data(["ok": true]))?.peer == nil)
  }

  /// Lista wysłanych, całe zadanie i podgląd pytania: pola, które czyta ekran osoby, są we wzorcach, a pola `nullable`
  /// dają się zdekodować jako null.
  @Test func wyslanePytaniaIPodgladZWzorcowDekodujaSieTakzeZNullami() throws {
    let list = try pattern("outbox")
    let rows = try MultiplayerDecode.outbox(try data(list.sample))
    let first = try #require((list.sample["outbox"] as? [[String: Any]])?.first)
    #expect(rows.first?.id == first["id"] as? String)
    #expect(rows.first?.quoteHead == first["quoteHead"] as? String)
    #expect(rows.first?.endedAt == first["endedAt"] as? Double)
    #expect(rows.first?.to.peerId == (first["to"] as? [String: Any])?["peerId"] as? String)
    #expect(list.nullable.contains("outbox[].endedAt"))
    // Niezapisane wycofanie: pole bywa tylko wtedy; bez niego wiersz dekoduje się jako zapisany.
    #expect(list.optional.contains("outbox[].cancelSaved"))
    #expect(rows.first?.cancelSaved == first["cancelSaved"] as? Bool)
    #expect(try MultiplayerDecode.outbox(try data(edit(list.sample, ["outbox[]", "cancelSaved"], remove: true))).first?.cancelSaved == nil)
    for n in list.nullable {
      let d = try data(edit(list.sample, n.components(separatedBy: "."), remove: false))
      #expect((try? MultiplayerDecode.outbox(d)) != nil, "outbox: \(n) = null")
    }
    for k in ["id", "to", "kind", "state", "ladder", "createdAt"] {
      #expect(first[k] != nil, "outbox[] bez \(k)")
      let d = try data(edit(list.sample, ["outbox[]", k], remove: true))
      #expect((try? MultiplayerDecode.outbox(d)) == nil, "outbox[] bez \(k) nie powinien się zdekodować")
    }

    let task = try pattern("outbox-task")
    let item = try MultiplayerDecode.outboxItem(try data(task.sample))
    let st = try #require(task.sample["task"] as? [String: Any])
    #expect(item.quote == st["quote"] as? String)
    #expect(item.answer?.text == (st["answer"] as? [String: Any])?["text"] as? String)
    #expect(try MultiplayerDecode.outboxItem(try data(edit(task.sample, ["task", "answer"], remove: false))).answer == nil)

    let pv = try pattern("outbox-preview")
    let ps = try #require(pv.sample["preview"] as? [String: Any])
    #expect((ps["exact"] as? [String: Any])?["quote"] is String)
    #expect((ps["masked"] as? [String: Any])?["hits"] is Int)
    // Wzorzec niesie `blocked`: taki podgląd nie ma tokenu ani drogi wysyłki.
    let blocked = try #require(MultiplayerQuestionPreview.decode(try data(pv.sample)))
    #expect(blocked.blocked && blocked.token == nil)
    let open = try #require(MultiplayerQuestionPreview.decode(try data(edit(pv.sample, ["preview", "blocked"], remove: true))))
    #expect(!open.blocked && open.token == ps["previewToken"] as? String)
  }

  @Test func listaKtoOdpowieZWzorcaDekodujeSieTakzeZNullami() throws {
    let p = try pattern("inbox-agents")
    let a = try MultiplayerDecode.answerers(try data(p.sample))
    let first = try #require((p.sample["agents"] as? [[String: Any]])?.first)
    #expect(a.agents.first?.sid == first["sid"] as? String)
    #expect(a.agents.first?.scope == first["scope"] as? [String])
    #expect(a.agents.first?.contentHash == first["contentHash"] as? String)
    #expect(a.suggested == p.sample["suggested"] as? String)
    let codex = try #require(p.sample["codex"] as? [String: Any])
    #expect(a.codex?.installed == codex["installed"] as? Bool)
    let prj = try #require((codex["projects"] as? [[String: Any]])?.first)
    #expect(a.codex?.projects.first?.id == prj["id"] as? String)
    let mode = try #require((prj["modes"] as? [[String: Any]])?.first)
    #expect(a.codex?.projects.first?.modes.first?.contentHash == mode["contentHash"] as? String)
    #expect(a.codex?.projects.first?.modes.first?.mode == "read-only")
    for n in p.nullable {
      let d = try MultiplayerDecode.answerers(try data(edit(p.sample, n.components(separatedBy: "."), remove: false)))
      // Wiersz bez zakresu albo skrótu nie daje zgody.
      if n == "agents[].scope" || n == "agents[].contentHash" {
        var st = MPAgentRequestState(id: "x")
        st.answerers = d
        st.focus = .session(d.agents[0].sid)
        #expect(MultiplayerAgentRequestPane.pick(st) == nil)
      }
    }
  }

  @Test func odmowaNiesieKodZCiala() {
    #expect(MultiplayerDecode.errorCode(Data(#"{"ok":false,"error":"own-needs-stage-2"}"#.utf8)) == "own-needs-stage-2")
    #expect(MultiplayerDecode.errorCode(Data("forbidden".utf8)) == nil)
  }

  @Test func pytanieOdOsobyKartaIDrugaZgodaZWzorcowDekodujaSieTakzeZNullami() throws {
    let list = try pattern("inbox")
    let rows = try MultiplayerDecode.inbox(try data(list.sample))
    let first = try #require((list.sample["inbox"] as? [[String: Any]])?.first)
    #expect(rows.first?.id == first["id"] as? String)
    #expect(rows.first?.peerId == first["peerId"] as? String)
    #expect(rows.first?.kind == "ask-person")
    for n in list.nullable { _ = try MultiplayerDecode.inbox(try data(edit(list.sample, n.components(separatedBy: "."), remove: false))) }

    let c = try pattern("inbox-card")
    let card = try MultiplayerDecode.card(try data(c.sample))
    let sc = try #require(c.sample["card"] as? [String: Any])
    #expect(card.contentHash == sc["contentHash"] as? String)
    #expect(card.peerId == sc["peerId"] as? String)
    #expect(card.scope == sc["scope"] as? [String])
    #expect(card.from.keyWords == (sc["from"] as? [String: Any])?["keyWords"] as? String)
    #expect(card.declineText == sc["declineText"] as? String)
    #expect(card.decidedAt == sc["decidedAt"] as? Double)
    #expect(card.answer?.text == (sc["answer"] as? [String: Any])?["text"] as? String)
    for n in c.nullable {
      let d = try MultiplayerDecode.card(try data(edit(c.sample, n.components(separatedBy: "."), remove: false)))
      if n == "card.answer" { #expect(d.answer == nil) }
      if n == "card.declineText" { #expect(d.declineText == nil) }
    }

    // Karta prośby do agenta: wykonawca i wynik zatrzymania.
    #expect(card.executor?.kind == (sc["executor"] as? [String: Any])?["kind"] as? String)
    #expect(card.executor?.project == (sc["executor"] as? [String: Any])?["project"] as? String)
    #expect(card.stop == sc["stop"] as? String)

    let r = try pattern("reconfirm")
    let rc = try #require(MultiplayerReconfirm.decode(try data(r.sample)))
    #expect(rc.masked.text == (r.sample["masked"] as? [String: Any])?["text"] as? String)
    #expect(rc.confirm == r.sample["confirm"] as? String)
  }

  /// Etap 1: nowe pola (para: `protocol`, `needsUpdate`, `gone`, `repair`, `canReconnect`; wiadomość: `wait`, `decideBy`,
  /// `note`, `side.why`; karta i wiersz skrzynki: `wait`, `note`) dekodują się ze wzorca, a bez nich (starsza usługa,
  /// 1.1.0-beta.7 albo 2.6.1) modele dekodują się dalej z wartościami nil.
  @Test func polaEtapu1ZWzorcaIBezNich() throws {
    func strip(_ v: Any, _ keys: Set<String>) -> Any {
      if let o = v as? [String: Any] {
        var r: [String: Any] = [:]
        for (k, x) in o where !keys.contains(k) { r[k] = strip(x, keys) }
        return r
      }
      if let a = v as? [Any] { return a.map { strip($0, keys) } }
      return v
    }
    let fresh: Set<String> = ["protocol", "needsUpdate", "gone", "repair", "canReconnect", "wait", "decideBy", "note", "why"]

    let pp = try pattern("peers")
    let peer = try MultiplayerDecode.peers(try data(pp.sample))[0]
    #expect(peer.protocol == 2 && peer.needsUpdate == "they" && peer.gone == false && peer.repair == "auto" && peer.canReconnect == true)
    let oldPeer = try MultiplayerDecode.peers(try data(strip(pp.sample, fresh)))[0]
    #expect(oldPeer.protocol == nil && oldPeer.needsUpdate == nil && oldPeer.gone == nil && oldPeer.repair == nil && oldPeer.canReconnect == nil)
    #expect(MPWaitCause.ofPeer(oldPeer) == nil && !oldPeer.reconnectable)
    // „Za stary” zgadnięty z wersji (protokół nieznany), a próba nie dotarła: najpierw uśpiony / zamknięty.
    let guessed = MultiplayerPeer(peerId: "p", displayName: "Sam", address: "a", state: "active", needsUpdate: "they")
    #expect(MPWaitCause.of(why: "offline", reason: "update-needed", peer: guessed) == .offline)
    #expect(MPWaitCause.of(why: "closed", reason: "update-needed", peer: guessed) == .closed)
    #expect(MPWaitCause.of(why: "update", reason: "update-needed", peer: guessed) == .updateThem)
    let known = MultiplayerPeer(peerId: "p", displayName: "Sam", address: "a", state: "active", protocol: 1, needsUpdate: "they")
    #expect(MPWaitCause.of(why: "offline", reason: "update-needed", peer: known) == .updateThem, "protokół znany: aktualizacja wygrywa")

    let po = try pattern("outbox")
    let row = try MultiplayerDecode.outbox(try data(po.sample))[0]
    #expect(row.side?.why == "offline" && row.wait?.why == "repair" && row.wait?.reason == "not-paired" && row.decideBy == 1_800_086_400_000)
    let oldRow = try MultiplayerDecode.outbox(try data(strip(po.sample, fresh)))[0]
    #expect(oldRow.side?.why == nil && oldRow.wait == nil && oldRow.decideBy == nil)

    let pt = try pattern("thread")
    let item = try MultiplayerDecode.thread(try data(pt.sample)).items[0]
    #expect(item.wait?.why == "offline" && item.decideBy == 1_800_086_400_000 && item.note == "update")
    let oldItem = try MultiplayerDecode.thread(try data(strip(pt.sample, fresh))).items[0]
    #expect(oldItem.wait == nil && oldItem.decideBy == nil && oldItem.note == nil)

    let pi = try pattern("inbox")
    let inRow = try MultiplayerDecode.inbox(try data(pi.sample))[0]
    #expect(inRow.wait == MPExecWait(reason: "busy", since: 1_800_000_000_000) && inRow.note == "update")
    let oldIn = try MultiplayerDecode.inbox(try data(strip(pi.sample, fresh)))[0]
    #expect(oldIn.wait == nil && oldIn.note == nil)

    let pc = try pattern("inbox-card")
    let card = try MultiplayerDecode.card(try data(pc.sample))
    #expect(card.wait?.reason == "draft" && card.note == "update")
    let oldCard = try MultiplayerDecode.card(try data(strip(pc.sample, fresh)))
    #expect(oldCard.wait == nil && oldCard.note == nil)
  }
}
