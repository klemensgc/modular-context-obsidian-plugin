// KropkiKartyTests: tryb kart wtyczki na migawkach PRAWDZIWEJ usługi (`api-kropki-karty.json`, generator `migawka.ts`
// w uprzęży kadrów N15-KROPKI-KARTY), przez tę samą drogę co kontroler (dekoder → `WidgetModel` →
// `WidgetLines.body`):
//   · `cards`: kropki i lista = karty z agentem w kolejności kart, z nazwą karty; czekający spoza wtyczki stoi na liście;
//   · `noPlugin`: ten sam stan bez wtyczki — bez pozycji kart, kolejność pilności jak dotąd;
//   · `collision`: dwie sesje z Terminala w jednym folderze — etykieta najwyżej 1/3, tytuł czytelny.
import Foundation
import Testing
@testable import MOCore

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

private func snap(_ key: String) throws -> [String: Any] {
  let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent("api-kropki-karty.json")))
    as? [String: Any])
  return try #require(all[key] as? [String: Any])
}

private func model(_ body: [String: Any]) throws -> WidgetModel {
  WidgetModel(snapshot: try AgentsSnapshot.decode(try JSONSerialization.data(withJSONObject: body)))
}

private func lines(_ m: WidgetModel) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: WidgetInteraction(), link: .up, follow: nil, r3: WidgetR3Context(focus: m.focusMode),
                   keepOpen: false)
}

@Suite("Kropki przy wcięciu = karty wtyczki z agentem")
struct KropkiKartyTests {
  @Test func kartyWKolejnosciZNazwamiKartICzekajacySpozaWtyczki() throws {
    let m = try model(try snap("cards"))
    let mine = try #require(m.mine)
    // Dekoder: pozycja karty i nazwa karty na wierszach kart; wiersze spoza wtyczki bez pozycji.
    #expect(mine.visible.map { m.rows[$0]?.cardOrder } == [0, 1, 2, 3])
    #expect(m.rows["p:0:3"]?.name == "Deck review" && m.rows["p:0:7"]?.name == "Release notes")
    #expect(mine.others.allSatisfy { m.rows[$0]?.cardOrder == nil })
    // Kropki = karty w kolejności kart, z nazwą karty; czekający spoza wtyczki w kropce reszty.
    #expect(m.groups?.items.map(\.name) == ["Deck review", "Site copy", "Release notes", "Plan the docs", "Outside Obsidian"])
    // Lista: czekający na człowieka pierwsi (także spoza wtyczki), reszta w kolejności kart, nie pilności.
    let b = lines(m)
    let ids = b.lines.compactMap(\.agentId)
    let waitingOutside = try #require(mine.othersWaiting.first)
    #expect(ids.prefix(2).contains(waitingOutside), "pytanie agenta spoza wtyczki stoi na liście")
    #expect(Array(ids.filter { mine.visible.contains($0) && m.rows[$0]?.group != "needs" }) == ["p:0:3", "p:0:9", "p:0:7"])
    // Nazwa karty bez etykiety projektu.
    #expect(b.lines.first { $0.agentId == "p:0:7" }?.name == "Release notes")
  }

  @Test func bezWtyczkiBezPozycjiKartIKolejnoscPilnosci() throws {
    let m = try model(try snap("noPlugin"))
    #expect(m.rows.values.allSatisfy { $0.cardOrder == nil })
    // Kolejność pilności jak dotąd: najpierw czekający na człowieka.
    let groups = lines(m).lines.compactMap(\.agentId).compactMap { m.rows[$0]?.group }
    #expect(Array(groups.prefix(2)) == ["needs", "needs"] && !groups.dropFirst(2).contains("needs"), "\(groups)")
  }

  @Test func kolizjaEtykietSpozaWtyczkiCzytelnyTytul() throws {
    let m = try model(try snap("collision"))
    let names = lines(m).lines.map(\.name)
    let deck = try #require(names.first { $0.hasPrefix("modular") })
    #expect(deck == "modular… · Prepare the…", "\(names)")
    #expect(names.allSatisfy { $0.count <= WidgetList.labeledNameMax })
    // Etykieta najwyżej jedna trzecia limitu, tytuł dostaje resztę.
    let label = try #require(deck.components(separatedBy: " · ").first)
    #expect(label.count <= WidgetList.labeledNameMax / 3)
  }

  /// Pytanie wiersza z kolizją etykiet nie oddaje miejsca nazwie: nazwa w dawnym limicie (jak przed dłuższą nazwą),
  /// pełne pytanie mieści się w jednym wierszu tam, gdzie mieściło się wcześniej; wiersz bez pytania zostaje przy
  /// dłuższej nazwie. Pomiar: pogrubiona nazwa 8 pt na znak, zdanie 7 pt (wąskie pole tekstu `WidgetLineFit.textWidth`).
  @Test func pytanieZKolizjaEtykietNieOddajeMiejscaNazwie() throws {
    let m = try model(try snap("noPlugin"))
    let b = lines(m)
    let ask = try #require(b.lines.first { $0.name.hasPrefix("vault") && m.rows[$0.agentId ?? ""]?.group == "needs" })
    #expect(ask.name == "vault · Plan…", "\(ask.name)")
    #expect(ask.name.count <= WidgetLineText.nameMax)
    let measure: WidgetLineFit.Measure = { t, bold in CGFloat(t.count) * (bold ? 8 : 7) }
    let fit = WidgetLineFit.fit(name: ask.name, sentence: ask.full ?? ask.sentence, allowTall: false, forced: false,
                                measure: measure)
    #expect(fit.sentence == "Which section first?", "\(fit.sentence)")
    // Wiersz bez pytania w tej samej kolizji: dłuższa nazwa z tytułem.
    #expect(b.lines.contains { $0.name == "vault · Review the deck" }, "\(b.lines.map(\.name))")
  }

  @Test func wierszWtyczkiNieDostajeEtykiety() {
    var a = WidgetAgent(id: "p:0:1", name: "Deck review", group: "working", inPlugin: true)
    a.folder = "vault"
    var b = WidgetAgent(id: "p:0:2", name: "Site copy", group: "done", inPlugin: true)
    b.folder = "vault"
    #expect(WidgetList.distinctNames([a, b]).isEmpty)
  }
}
