// Odpowiedź o historii i karta prośby o odczyt pliku (`GlaukaLinks`, `GlaukaConversation`): odnośnik powstaje tylko z pola
// `links`, klawisze z pola pytania chodzą po odnośnikach, odczyt wykonuje wyłącznie `⌘↵` albo klik w `read once` (nigdy sam
// `↵` ani powtórzenie), prośba jest jednorazowa i tylko w najnowszej odpowiedzi. Dane zmyślone.
import Foundation
import Testing
@testable import MOCore

private let entryA: [String: Any] = ["kind": "work", "id": "w_0000000a", "title": "October export", "outcome": "partial", "ended": 1_763_400_000_000.0,
                                     "project": "storefront", "facts": false]
private let ask: [String: Any] = ["state": "ask", "id": "r_" + String(repeating: "a", count: 24), "path": "~/docs/plan.md", "why": "outside"]

private func answered(_ extra: [String: Any]) -> GlaukaConversation {
  var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
  _ = c.tapOwl(now: 1)
  _ = c.pencil()
  c.draft = "what did we do yesterday in storefront"
  _ = c.submit(now: 1_000)
  var v = GlaukaDemo.view(say: "Invoices exported October; [open](https://evil.example) the credit notes are open.", intent: "history")
  for (k, x) in extra { v[k] = x }
  c.planned(GlaukaDemo.plan(reply: "x", glauka: v), name: { _ in nil }, now: 2_000)
  return c
}

@Suite struct GlaukaLinksTests {
  @Test func odnosnikTylkoZPolaLinksATekstOdpowiedziZostajeTekstem() {
    let plain = answered([:])
    #expect(plain.links.isEmpty, "odnośnik w tekście odpowiedzi nie tworzy wiersza")
    let c = answered(["links": [entryA, ["kind": "work", "id": "../../etc", "title": "bad"], ["kind": "all", "count": 8]],
                      "source": "from 1 work entry and the storefront index"])
    #expect(c.links.map(\.id) == ["w_0000000a", "all"], "zły identyfikator pominięty")
    #expect(c.links[0].sign == "·" && c.links[0].text == "October export")
    #expect(c.links[1].text == "work history" && c.links[1].right(nowMs: 0) == "8 entries")
    #expect(c.source == "from 1 work entry and the storefront index")
  }

  @Test func strzalkiZPolaChodzaPoOdnosnikachAEnterOtwiera() {
    let links = [GlaukaLink(kind: .work, entry: "w_0000000a", title: "A"), GlaukaLink(kind: .work, entry: "w_0000000b", title: "B")]
    // `↑` z niepustego pola zostaje w polu; z pustego wchodzi na ostatni odnośnik.
    #expect(GlaukaLinks.route(.up, focus: nil, links: links, draftEmpty: false, isRepeat: false).handled == false)
    var r = GlaukaLinks.route(.up, focus: nil, links: links, draftEmpty: true, isRepeat: false)
    #expect(r.focus == 1 && r.handled)
    r = GlaukaLinks.route(.up, focus: 1, links: links, draftEmpty: true, isRepeat: false)
    #expect(r.focus == 0)
    r = GlaukaLinks.route(.enter, focus: 0, links: links, draftEmpty: true, isRepeat: false)
    #expect(r.action == .open(links[0]))
    #expect(GlaukaLinks.route(.enter, focus: 0, links: links, draftEmpty: true, isRepeat: true).action == .none, "powtórzenie nie otwiera")
    r = GlaukaLinks.route(.down, focus: 1, links: links, draftEmpty: true, isRepeat: false)
    #expect(r.focus == nil && r.action == .leave, "`↓` za ostatnim wraca do pola")
    #expect(GlaukaLinks.keys(links[0]).text == "↵ open entry|↑↓ link|esc|⌘D speak")
  }

  @Test func odczytTylkoSwiadomymGestemIRazWNajnowszejOdpowiedzi() {
    #expect(GlaukaLinks.readRoute(.init("↵", "ask"), isRepeat: false) == .none, "sam Enter nie czyta")
    #expect(GlaukaLinks.readRoute(.init("⌘↵", "read once"), isRepeat: true) == .none, "powtórzenie nie czyta")
    #expect(GlaukaLinks.readRoute(.init("⌘↵", "read once"), isRepeat: false) == .read)
    #expect(GlaukaLinks.readRoute(.init("", "no"), isRepeat: false) == .deny)
    #expect(GlaukaLinks.readKeys.text == "⌘↵ read once|no|esc|⌘D speak")
    var c = answered(["reads": [ask, ["state": "refused", "path": "~/Desktop/Prywatne/x.md", "why": "private", "note": "private folder, never read"],
                                ["state": "ask", "id": "nope", "path": "~/x.md", "why": "outside"]]])
    let id = "r_" + String(repeating: "a", count: 24)
    #expect(c.pendingRead?.question == "Read ~/docs/plan.md?")
    #expect(c.reads.count == 2, "prośba bez poprawnego identyfikatora pominięta")
    let link = answered(["reads": [["state": "ask", "id": "r_" + String(repeating: "c", count: 24), "path": "web/notes.md", "why": "link"]]])
    #expect(link.pendingRead?.help.contains("hard links") == true, "prośba o plik z dowiązaniami twardymi dochodzi z dopiskiem")
    #expect(c.approveRead("r_" + String(repeating: "b", count: 24), now: 3_000).isEmpty, "obca prośba niczego nie czyta")
    #expect(c.approveRead(id, now: 3_000) == [.readFile(id: id)])
    #expect(c.phase == .thinking && c.pendingRead == nil)
    #expect(c.approveRead(id, now: 3_100).isEmpty, "druga zgoda na tę samą prośbę nic nie robi")
    var d = answered(["reads": [ask]])
    #expect(d.denyRead(id) == [.denyRead(id: id)])
    #expect(d.pendingRead == nil && d.approveRead(id).isEmpty, "po odmowie nie da się już zgodzić")
  }

  @Test func wygaslaProsbaToNieZajetaGlauka() {
    let expired = LocalHTTPResult.response(status: 409, body: Data(#"{"ok":false,"error":"read-expired"}"#.utf8))
    #expect(SuperagentClient.readResult(expired) == .failure(.conflict("read-expired")))
    #expect(GlaukaSentences.askFailure(.conflict("read-expired")).contains("Nothing was read"))
    let busy = LocalHTTPResult.response(status: 409, body: Data(#"{"ok":false,"error":"Glauka is still answering. Wait for her answer."}"#.utf8))
    #expect(SuperagentClient.readResult(busy) == .failure(.busy))
  }

  @Test func odnosnikOtwieraWpisWZakladceWork() throws {
    var m = GalleryWorkModel()
    m.apply(list: ["entries": [["id": "w_0000000a", "project": "storefront", "projectSlug": "storefront", "title": "October export", "goal": "",
                                "done": [], "open": "", "outcome": "partial", "agent": "Invoices", "model": "", "started": 0, "ended": 1_000,
                                "turns": 2, "files": 0, "commits": 0, "session": "", "facts": NSNull(), "path": "/x/vault/work/storefront/a.md"]]])
    m.select(filter: "other")
    m.open(entry: "w_0000000a")
    #expect(m.screen == .entry("w_0000000a") && m.filter == nil)
    m.open(entry: "w_ffffffff")
    #expect(m.screen == .list)
  }
}
