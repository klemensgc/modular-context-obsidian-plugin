// Settings › models i `models › calls` (`ModelsPane`): klawisze przez model jak z widoku (strzałki z flagą powtórzenia,
// `↵`, `esc`), ciało zapisu dla usługi, odpowiedź usługi i błąd zapisu, znacznik poziomu nieprzyjętego, licznik wywołań
// z kategoriami i budżetem. Plakietka modelu i potwierdzenie w rozmowie (`GlaukaConversation`). Dane zmyślone.
import Foundation
import Testing
@testable import MOCore

private func body(_ conversation: [String: String] = ["model": "sonnet", "effort": "medium"], rejected: Bool = false,
                  calls: [String: Any]? = nil, claude: Bool = true) -> Data {
  var o: [String: Any] = ["ok": true, "models": ["conversation": conversation, "reading": ["model": "sonnet", "effort": "low"]],
                          "rejected": ["conversation": rejected, "reading": false], "claude": claude]
  if let calls { o["calls"] = calls }
  return try! JSONSerialization.data(withJSONObject: o)
}
private let calls: [String: Any] = ["hour": 38, "limit": 60, "day": 212, "dayLimit": 800,
                                    "categories": ["talk": 31, "draft": 12, "advisor": 4, "vault": 6, "card": 118, "light": 41, "brief": 0]]

@Suite struct ModelsPaneTests {
  @Test func strzalkiZmieniajaWartoscWGranicachListyINaglowkiNieBioraFokusu() throws {
    var p = ModelsPane()
    p.loaded(ModelsSnapshot.decode(body(calls: calls)))
    #expect(p.title == "models")
    // Wiersze z fokusem: model, effort, model, effort, calls today — nagłówki grup ich nie biorą.
    let focusable = p.lines.compactMap { if case let .value(i, l, _, _, _, _) = $0 { return "\(i):\(l)" } else { return nil } }
    #expect(focusable == ["0:model", "1:effort", "2:model", "3:effort", "4:calls today"])
    #expect(p.keys.text == "↑↓ row|←→ change")
    // ← na `sonnet` → `haiku`, drugi ← zostaje na `haiku` (bez wyjścia poza listę i bez zawijania).
    let e1 = p.key(.left)
    #expect(e1 == .set(ModelsPatch(group: "conversation", model: "haiku")))
    #expect(p.snapshot?.conversation.model == "haiku", "widok pokazuje zmianę od razu")
    #expect(p.key(.left) == .none)
    // Powtórzenie przytrzymanej strzałki nie zmienia wartości.
    #expect(p.key(.right, isRepeat: true) == .none)
    p.saved(ModelsSnapshot.decode(body(["model": "haiku", "effort": "medium"], calls: calls)), ok: true)
    _ = p.key(.down)
    let e2 = p.key(.right)
    guard case let .set(patch) = e2 else { Issue.record("brak zapisu"); return }
    #expect(NSDictionary(dictionary: patch.json) == NSDictionary(dictionary: ["op": "set", "conversation": ["effort": "high"]]))
    #expect(p.key(.right) == .none, "high to koniec listy w Ustawieniach (xhigh i max nie)")
    // Klik w słowo opcji w pomocy.
    #expect(p.help?.options.map(\.word) == ["low", "medium", "high"])
    #expect(p.pick("max") == .none)
    #expect(p.pick("low") == .set(ModelsPatch(group: "conversation", effort: "low")))
    for _ in 0..<10 { _ = p.key(.down) }
    #expect(p.focus == 4, "↓ nie wychodzi za ostatni wiersz")
    #expect(p.keys.text == "↑↓ row|↵ details")
  }

  @Test func bladZapisuWracaDoOstatniegoPotwierdzonegoStanu() {
    var p = ModelsPane()
    p.loaded(ModelsSnapshot.decode(body()))
    _ = p.key(.right)   // sonnet → opus
    #expect(p.snapshot?.conversation.model == "opus")
    p.saved(nil, ok: false)   // usługa nie odpowiedziała
    #expect(p.snapshot?.conversation.model == "sonnet")
    #expect(p.failure == "The superagent could not save this. The usual model stays.")
    // Dwa gesty naraz: odczyt w trakcie nie cofa wyboru, odpowiedzi wracają po kolei.
    _ = p.key(.right); _ = p.key(.right)
    #expect(p.snapshot?.conversation.model == "opus" && p.inFlight == 1, "drugi → na końcu listy nic nie wysyła")
    p.loaded(ModelsSnapshot.decode(body(calls: calls)))
    #expect(p.snapshot?.conversation.model == "opus" && p.snapshot?.calls?.day == 212)
    // Błąd zapisu z poprzednimi wartościami w ciele (500 z usługi).
    p.saved(ModelsSnapshot.decode(body()), ok: false)
    #expect(p.snapshot?.conversation.model == "sonnet")
  }

  @Test func poziomNieprzyjetyDajeZnakIZdanieAzDoZmiany() {
    var p = ModelsPane()
    p.loaded(ModelsSnapshot.decode(body(["model": "opus", "effort": "high"], rejected: true)))
    let effort = p.lines.first { if case let .value(i, _, _, _, _, _) = $0 { return i == 1 } else { return false } }
    guard case let .value(_, _, _, sign, _, _)? = effort else { Issue.record("brak wiersza"); return }
    #expect(sign)
    _ = p.key(.down)
    #expect(p.help?.text == "Opus did not take this effort level. The superagent answered without it. Pick another level.")
    #expect(p.key(.left) == .set(ModelsPatch(group: "conversation", effort: "medium")))
    p.saved(ModelsSnapshot.decode(body(["model": "opus", "effort": "medium"])), ok: true)
    #expect(p.help?.text.hasPrefix("How long the superagent thinks") == true)
  }

  @Test func bezClaudeIStaraUslugaWierszePrzygaszoneBezZmiany() {
    var p = ModelsPane()
    p.loaded(ModelsSnapshot.decode(body(claude: false)))
    #expect(p.titleValue == NeedsClaude.label)
    #expect(p.keys.text == "↑↓ row")
    #expect(p.key(.right) == .none)
    var old = ModelsPane()
    old.loaded(nil, tooOld: true)
    #expect(old.help?.text == "Needs a newer modularOS background service.")
    #expect(old.key(.right) == .none)
  }

  @Test func licznikWywolanKategoriePasekILimitZGodzinaWznowienia() {
    var p = ModelsPane()
    p.timeZone = TimeZone(identifier: "UTC")!
    var c = calls
    c["readingBlocked"] = "hour"
    c["readingResumesAt"] = 1_900_000_800_000.0 - 1_900_000_800_000.0.truncatingRemainder(dividingBy: 3_600_000) + 3_600_000
    p.loaded(ModelsSnapshot.decode(body(calls: c)))
    for _ in 0..<4 { _ = p.key(.down) }
    _ = p.key(.enter)
    #expect(p.screen == .calls && p.title == "models › calls" && p.titleValue == "212 of 800")
    let rows = p.lines.compactMap { if case let .value(_, l, v, _, _, _) = $0 { return "\(l) \(v)" } else { return nil } }
    #expect(rows == ["talk 31", "drafts 12", "advisors 4", "notes 6", "agent cards 118", "quick checks 41", "this hour 38 of 60", "daily budget 800"])
    #expect(p.lines.contains(.bar(used: 11, total: 44)), "212 z 800 = 11 z 44 znaków")
    #expect(p.limitNotice?.hasPrefix("This hour’s calls are used. The superagent reads agents again at ") == true)
    var d = calls
    d["day"] = 640; d["readingBlocked"] = "day"
    var q = ModelsPane()
    q.loaded(ModelsSnapshot.decode(body(calls: d)))
    #expect(q.limitNotice?.contains("budget is used") == false, "640 z 800: czytanie wstrzymane, budżet nie jest zużyty")
    #expect(p.keys.text == "↑↓ row|esc back")
    #expect(p.key(.right) == .none, "wiersze licznika są tylko do odczytu")
    _ = p.key(.escape)
    #expect(p.screen == .section && p.focus == 4)
  }
}

@Suite struct GlaukaModelBadgeTests {
  private func view(say: String, label: String?, note: String?) -> [String: Any] {
    var v = GlaukaDemo.view(say: say, intent: "chat")
    if let label { v["model"] = ["model": "opus", "effort": "high", "label": label] }
    if let note { v["modelNote"] = note }
    return v
  }

  @Test func plakietkaZostajeWWatkuIZnikaZNowaRozmowa() {
    var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
    _ = c.tapOwl(now: 1)
    _ = c.pencil()
    c.draft = "use Opus and think hard"
    _ = c.submit(now: 1_000)
    c.planned(GlaukaDemo.plan(reply: "opus · high for this chat", glauka: view(say: "opus · high for this chat", label: "opus · high", note: "opus · high for this chat")),
              name: { _ in nil }, now: 2_000)
    #expect(c.modelBadge == "opus · high")
    #expect(c.modelNote == "opus · high for this chat")
    #expect(c.reply == nil, "zdanie stoi w wierszu ✓, bez powtórzenia")
    _ = c.pencil()
    c.draft = "what is happening"
    _ = c.submit(now: 3_000)
    #expect(c.modelBadge == "opus · high", "plakietka stoi także w czasie myślenia")
    c.planned(GlaukaDemo.plan(reply: "Two agents.", glauka: view(say: "Two agents are working.", label: "opus · high", note: nil)), name: { _ in nil }, now: 4_000)
    #expect(c.reply == "Two agents are working." && c.modelNote == nil)
    _ = c.newChat()
    #expect(c.modelBadge == nil)
  }
}
