// ListaNieSkaczeTests (lista nie może przeskakiwać pod kursorem, żeby dało się kliknąć agenta): przy rozwiniętej skorupie kolejność i skład linii są zamrożone
// (`WidgetLineFreeze`), aktualizuje się tylko treść; nowy agent i świeżo pilny idą do „More · N”; zniknięty zostaje
// wyszarzony w swoim miejscu; po zwinięciu ranking liczy się od nowa. To samo w widoku „More”, dopóki jest otwarty.
// Testy odtwarzają pętlę kontrolera: budowa treści → `freeze.hold(narysowane)` → następna migawka demona.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, _ group: String, last: Double = 60_000, question: WidgetAgentQuestion? = nil,
                   failed: Bool = false) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id.capitalized, group: group, detailKind: failed ? "error" : nil,
                      elapsedMs: group == "working" ? 300_000 : nil, lastActive: now - last, inPlugin: true)
  a.question = question
  return a
}

private func model(_ rows: [WidgetAgent], visible: [String]? = nil, others: [String] = [],
                   configure: (inout AgentsSnapshot) -> Void = { _ in }) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: visible ?? rows.map(\.id).filter { !others.contains($0) }, others: others)
  configure(&s)
  return WidgetModel(snapshot: s)
}

private func build(_ m: WidgetModel, _ i: WidgetInteraction) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: WidgetR3Context.twoMacs, keepOpen: false)
}

/// Jedno odświeżenie kontrolera przy rozwiniętej skorupie: budowa z bieżącym zamrożeniem, potem zapis narysowanego.
private func frame(_ m: WidgetModel, _ i: inout WidgetInteraction) -> WidgetLinesBody {
  let b = build(m, i)
  i.freeze.hold(b)
  return b
}

private let q = WidgetAgentQuestion(text: "Which test runner?", options: [
  WidgetQuestionOption(label: "Vitest"), WidgetQuestionOption(label: "Jest")])

/// Siedmiu agentów: pięciu pracuje (a najstarszy), dwóch bezczynnych → wiersze a…e i „Others · 2”.
private let start = [agent("a", "working", last: 1_000), agent("b", "working", last: 2_000),
                     agent("c", "working", last: 3_000), agent("d", "working", last: 4_000),
                     agent("e", "working", last: 5_000), agent("f", "idle", last: 6_000), agent("g", "idle", last: 7_000)]
private let five = ["a", "b", "c", "d", "e"]

@Suite("Lista nie skacze")
struct ListaNieSkaczeTests {
  /// Polityka: zamrożenie tylko przy rozwiniętej skorupie; przy „Keep open” tylko z kursorem nad skorupą.
  @Test func kiedyZamrozenie() {
    #expect(!WidgetLineFreeze.holds(expanded: false, keepOpen: false, cursorOver: true))
    #expect(WidgetLineFreeze.holds(expanded: true, keepOpen: false, cursorOver: true))
    #expect(WidgetLineFreeze.holds(expanded: true, keepOpen: false, cursorOver: false), "łaska / linia samoczynna")
    #expect(WidgetLineFreeze.holds(expanded: true, keepOpen: true, cursorOver: true))
    #expect(!WidgetLineFreeze.holds(expanded: true, keepOpen: true, cursorOver: false), "Keep open bez kursora żyje")
  }

  /// Sekwencja migawek z przetasowaną pilnością przy rozwiniętej skorupie → te same linie w tych samych miejscach,
  /// świeża treść; po zwinięciu → nowa kolejność (czekający, pracujący, reszta).
  @Test func przetasowanaPilnoscNieRuszaLinii() {
    var i = WidgetInteraction()
    let b0 = frame(model(start), &i)
    #expect(b0.lines.map(\.id) == five && b0.more?.count == 2 && b0.more?.waiting == false)
    #expect(i.freeze.lines?.map(\.id) == five)

    // Migawka 2: „g” pyta, „d” ma błąd, „c” skończył, „a” bezczynny. Bez zamrożenia góra to g, d, b, e, c.
    let m2 = model([agent("a", "idle", last: 1_000), agent("b", "working", last: 2_000), agent("c", "done", last: 3_000),
                    agent("d", "needs", last: 4_000, failed: true), agent("e", "working", last: 5_000),
                    agent("f", "idle", last: 6_000), agent("g", "needs", last: 7_000, question: q)])
    #expect(build(m2, WidgetInteraction()).lines.map(\.id) == ["g", "d", "b", "e", "c"])
    let b1 = frame(m2, &i)
    #expect(b1.lines.map(\.id) == five)
    #expect(b1.lines[0].dimDot && b1.lines[0].hue == .dim, "treść linii „a” świeża (bezczynny)")
    #expect(b1.lines[2].hue == WidgetRowState.done.hue)
    #expect(b1.more?.count == 2 && b1.more?.waiting == true, "pytanie spoza linii: bursztyn przy „Others”, bez skoku")
    #expect(b1.height == b0.height)

    // Migawka 3: znowu inaczej — „b” pyta, reszta pracuje.
    let m3 = model([agent("a", "working", last: 1_000), agent("b", "needs", last: 2_000, question: q),
                    agent("c", "working", last: 3_000), agent("d", "working", last: 4_000),
                    agent("e", "working", last: 5_000), agent("f", "working", last: 6_000),
                    agent("g", "working", last: 7_000)])
    let b2 = frame(m3, &i)
    #expect(b2.lines.map(\.id) == five && b2.lines[1].strong && b2.lines[1].opens)

    // Zwinięcie (kontroler kasuje zamrożenie) → następne najechanie liczy ranking od nowa.
    i.freeze = WidgetLineFreeze()
    let b3 = frame(m2, &i)
    #expect(b3.lines.map(\.id) == ["g", "d", "b", "e", "c"])
    #expect(i.freeze.lines?.map(\.id) == ["g", "d", "b", "e", "c"])
  }

  /// Agent znika (zamknięty przez demona albo schowany „Close”) → linia zostaje wyszarzona w swoim miejscu, bez akcji
  /// i pinezki, wysokość bez zmian; po zwinięciu znika.
  @Test func znikniecieAgenta() {
    var i = WidgetInteraction()
    let b0 = frame(model(start), &i)
    let bez = model(start.filter { $0.id != "b" })
    let b1 = frame(bez, &i)
    #expect(b1.lines.map(\.id) == five && b1.height == b0.height)
    let g = b1.lines[1]
    #expect(g.gone && g.faded && g.dimDot && g.action == .none && g.row == nil && g.hoverControls.isEmpty)
    #expect(g.name == "B", "ostatnia znana treść")
    #expect(b1.more?.count == 2, "„f” i „g” nadal pod „Others”, nikt nie wskoczył na miejsce „b”")
    // Kursor nad wyszarzoną linią: bez tła i pinezki.
    var h = i
    h.hoverRow = "b"
    #expect(build(bez, h).hoverId == nil)
    // Kolejne migawki: duch stoi dalej.
    #expect(frame(bez, &i).lines.map(\.id) == five)
    // Schowany gestem („Close”) — to samo.
    var j = WidgetInteraction()
    _ = frame(model(start), &j)
    j.dismissed = ["a"]
    let d = frame(model(start), &j)
    #expect(d.lines.map(\.id) == five && d.lines[0].gone)
    // Zwinięcie: duch znika, wchodzi następny.
    i.freeze = WidgetLineFreeze()
    #expect(frame(bez, &i).lines.map(\.id) == ["a", "c", "d", "e", "f"])
  }

  /// Nowy agent (także z pytaniem) przy rozwiniętej skorupie → linie bez zmian, rośnie tylko „Others · N”.
  @Test func nowyAgent() {
    var i = WidgetInteraction()
    _ = frame(model(start), &i)
    let b1 = frame(model(start + [agent("n", "needs", last: 9_000, question: q)]), &i)
    #expect(b1.lines.map(\.id) == five && b1.more?.count == 3 && b1.more?.waiting == true)
    // Pięciu agentów bez „Others”: szósty dopisuje „Others · 1” pod wierszami, wiersze stoją.
    let fiveAgents = Array(start.prefix(5))
    var j = WidgetInteraction()
    let t0 = frame(model(fiveAgents), &j)
    #expect(t0.more == nil)
    let t1 = frame(model(fiveAgents + [agent("n", "working", last: 500)]), &j)
    #expect(t1.lines.map(\.id) == five && t1.more?.count == 1)
    #expect(t1.height == t0.height + WidgetLineLayout.othersRow && t1.title == nil, "nowy wiersz tylko pod listą")
    // Po zwinięciu nowy wchodzi wg pilności.
    i.freeze = WidgetLineFreeze()
    #expect(frame(model(start + [agent("n", "needs", last: 9_000, question: q)]), &i).lines.first?.id == "n")
  }

  /// Widok „More”: kolejność listy i Recent zamrożona, dopóki widok jest otwarty; nowy agent na końcu swojej sekcji,
  /// zniknięty wyszarzony; powrót do linii zwalnia zamrożenie „More”.
  @Test func widokMoreZamrozony() {
    let rows = start + [agent("r1", "idle", last: 8_000), agent("r2", "idle", last: 9_000)]
    let m0 = model(rows, others: ["r1", "r2"])
    var i = WidgetInteraction(mode: .more)
    let b0 = frame(m0, &i)
    #expect(b0.moreView?.rows.map(\.id) == ["a", "b", "c", "d", "e", "f", "g"] && b0.moreView?.recent.map(\.id) == ["r1", "r2"])
    #expect(i.freeze.moreRows?.count == 7 && i.freeze.lines == nil)
    // Przetasowanie + zniknięcie „c” + nowy „n” z pytaniem + „r2” wraca do pracy (nadal w Recent u demona).
    let m1 = model([agent("a", "idle", last: 1_000), agent("b", "working", last: 2_000),
                    agent("d", "needs", last: 4_000, question: q), agent("e", "working", last: 5_000),
                    agent("f", "idle", last: 6_000), agent("g", "idle", last: 7_000),
                    agent("r1", "idle", last: 8_000), agent("r2", "working", last: 9_000),
                    agent("n", "needs", last: 10_000, question: q)], others: ["r1", "r2"])
    #expect(build(m1, WidgetInteraction(mode: .more)).moreView?.rows.map(\.id).first == "n")
    let b1 = frame(m1, &i)
    #expect(b1.moreView?.rows.map(\.id) == ["a", "b", "c", "d", "e", "f", "g", "n"])
    #expect(b1.moreView?.rows[2].gone == true && b1.moreView?.recent.map(\.id) == ["r1", "r2"])
    #expect(b1.moreView?.rows[3].strong == true, "treść „d” świeża (pyta)")
    // Powrót do linii („‹”): linie liczą się z bieżącej pilności, zamrożenie „More” znika.
    i.mode = .lines
    let l = frame(m1, &i)
    #expect(l.lines.map(\.id) == ["n", "d", "b", "e", "a"] && i.freeze.moreRows == nil)
    // Ponowne otwarcie „More” liczy kolejność od nowa (zamrożone są już tylko linie).
    i.mode = .more
    #expect(frame(m1, &i).moreView?.rows.map(\.id) == ["n", "d", "b", "e", "a", "f", "g"])
  }

  /// Alarm agenta z widocznych linii: mignięcie w miejscu, bez skoku na górę.
  @Test func mignieciWMiejscu() {
    var i = WidgetInteraction()
    _ = frame(model(start), &i)
    i.blink = ["c"]
    let b = frame(model([agent("a", "working", last: 1_000), agent("b", "working", last: 2_000),
                         agent("c", "needs", last: 3_000, question: q), agent("d", "working", last: 4_000),
                         agent("e", "working", last: 5_000), agent("f", "idle", last: 6_000),
                         agent("g", "idle", last: 7_000)]), &i)
    #expect(b.lines.map(\.id) == five && b.lines[2].blink && b.lines[2].strong)
    #expect(i.freeze.lines?.allSatisfy { !$0.blink } == true, "mignięcie nie zapisuje się w zamrożeniu")
  }

  /// Notki nie zamrażają niczego: „No agents yet.” i łącze; pierwszy agent po pustej liście wchodzi normalnie.
  @Test func notkiNieZamrazaja() {
    var i = WidgetInteraction()
    let e = frame(model([]), &i)
    #expect(e.lines.first?.kind == .note && i.freeze.lines == nil)
    let down = WidgetLines.body(model: model(start), interaction: i, link: .down(failures: 3), follow: nil, r3: WidgetR3Context.twoMacs,
                                keepOpen: false)
    i.freeze.hold(down)
    #expect(i.freeze.lines == nil)
    #expect(frame(model([agent("x", "working")]), &i).lines.map(\.id) == ["x"])
  }

  /// Kontroler: zamrożenie liczone w `refresh` z polityki, kasowane przy zwinięciu, zmianie filtra i „Clear finished”.
  @Test func kontrolerKasujeZamrozenie() throws {
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget/WidgetController.swift")
    let t = try String(contentsOf: src, encoding: .utf8)
    #expect(t.contains("WidgetLineFreeze.holds(expanded: machine.presentation == .expanded, keepOpen: keepOpen"))
    #expect(t.contains("interaction.freeze.hold(s.body?.lines)"))
    #expect(t.components(separatedBy: "freeze = WidgetLineFreeze()").count - 1 >= 4, "refresh, zwinięcie, filtr, tidy")
  }
}
