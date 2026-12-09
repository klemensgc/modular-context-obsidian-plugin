// ListaKartyWyborTests: tryb kart wtyczki, gdy kart jest więcej niż miejsc na liście. Kolejność RYSOWANIA zostaje
// kolejnością kart; zmienia się tylko WYBÓR, kto się mieści: czekający na człowieka i wiersz pochodzenia (na górze),
// potem pracujący, śledzeni wprost, reszta — w każdej grupie kolejność kart. Pod „Others” zostają najpierw
// bezczynni i skończeni nieprzypięci. Przy kartach mieszczących się na liście i poza trybem kart nic się nie zmienia.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 30_000_000

private let q = WidgetAgentQuestion(text: "Which test runner?", options: [
  WidgetQuestionOption(label: "Vitest"), WidgetQuestionOption(label: "Jest")])

/// Karta wtyczki z agentem: `card` = pozycja karty (nil = wiersz spoza kart).
private func agent(_ id: String, _ group: String, card: Int?, question: WidgetAgentQuestion? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id.capitalized, group: group, elapsedMs: group == "working" ? 300_000 : nil,
                      lastActive: now - 10_000, inPlugin: true)
  a.cardOrder = card
  a.question = question
  return a
}

/// Karty w kolejności tablicy `spec` (pozycja karty = indeks); `pinned` = śledzeni wprost (pinezka).
private func model(_ spec: [(String, String)], pinned: [String] = [], cards: Bool = true,
                   question: String? = nil) -> WidgetModel {
  let rows = spec.enumerated().map { n, s in
    agent(s.0, s.1, card: cards ? n : nil, question: s.0 == question ? q : nil)
  }
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id),
                      pins: Dictionary(uniqueKeysWithValues: pinned.map { ($0, WidgetPin(pinned: true, bell: false)) }))
  s.mine?.unseenKnown = true
  return WidgetModel(snapshot: s)
}

private func build(_ m: WidgetModel, _ i: WidgetInteraction = WidgetInteraction(),
                   r3: WidgetR3Context = .twoMacs) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
}

private func withSuper() -> WidgetR3Context {
  var r3 = WidgetR3Context.twoMacs
  r3.superagent = SuperagentView(agents: [SuperagentAgent(id: "w0", name: "W0", state: .watching)])
  return r3
}

/// Siedem kart, pięć miejsc: ostatnia karta pracuje i jest przypięta, nad nią bezczynni i skończeni.
private let seven: [(String, String)] = [("a", "idle"), ("b", "done"), ("c", "idle"), ("d", "done"), ("e", "idle"),
                                         ("f", "idle"), ("g", "working")]

@Suite("Lista w trybie kart: kto się mieści")
struct ListaKartyWyborTests {
  @Test func pracujacaPrzypietaOstatniaKartaJestNaLiscie() {
    #expect(WidgetLineLayout.maxLines == 5)
    let b = build(model(seven, pinned: ["g"]))
    // Wiersze w kolejności kart; „g” wchodzi zamiast ostatniego bezczynnego.
    #expect(b.lines.map(\.id) == ["a", "b", "c", "d", "g"], "\(b.lines.map(\.id))")
    #expect(b.more?.count == 2 && b.more?.waiting == false)
    // Szuflada „Others”: tylko bezczynni nieprzypięci, w kolejności kart.
    var i = WidgetInteraction()
    i.othersOpen = true
    let open = build(model(seven, pinned: ["g"]), i)
    #expect(open.drawer.map(\.id) == ["e", "f"], "\(open.drawer.map(\.id))")
    #expect(open.lines.map(\.id) == ["a", "b", "c", "d", "g"])
  }

  @Test func pierwszenstwoPracujacyPotemSledzeniPotemReszta() {
    // Pracujących (c, f, h) i przypiętych (a, e, g) razem więcej niż miejsc.
    let spec: [(String, String)] = [("a", "idle"), ("b", "idle"), ("c", "working"), ("d", "done"), ("e", "idle"),
                                    ("f", "working"), ("g", "idle"), ("h", "working")]
    let b = build(model(spec, pinned: ["a", "e", "g"]))
    // Wybór: c, f, h (pracujący), a, e (pierwsi przypięci w kolejności kart); rysowanie w kolejności kart.
    #expect(b.lines.map(\.id) == ["a", "c", "e", "f", "h"], "\(b.lines.map(\.id))")
    #expect(b.more?.count == 3)
    // Pracujący bez przypiętych: pracujący, potem reszta od pierwszej karty.
    let w = build(model(spec))
    #expect(w.lines.map(\.id) == ["a", "b", "c", "f", "h"], "\(w.lines.map(\.id))")
  }

  @Test func czekajacyZOstatniejKartyNadalNaGorze() {
    let spec: [(String, String)] = [("a", "idle"), ("b", "idle"), ("c", "idle"), ("d", "idle"), ("e", "idle"),
                                    ("f", "working"), ("g", "needs")]
    let b = build(model(spec, question: "g"))
    #expect(b.lines.map(\.id) == ["g", "a", "b", "c", "f"], "\(b.lines.map(\.id))")
    #expect(b.more?.count == 2)
  }

  @Test func liniaSuperagentaIJedenUkryty() {
    let r3 = withSuper()
    // k = maxLines - 1: cztery miejsca, pracująca ostatnia karta się mieści.
    let six: [(String, String)] = [("a", "idle"), ("b", "idle"), ("c", "done"), ("d", "idle"), ("e", "idle"),
                                   ("f", "working")]
    let b = build(model(six), r3: r3)
    #expect(b.superLine != nil)
    #expect(b.lines.map(\.id) == ["a", "b", "c", "f"], "\(b.lines.map(\.id))")
    #expect(b.more?.count == 2)
    // Pod „Others” zostałby jeden agent: jego linia staje w swoim miejscu kolejności kart.
    let five: [(String, String)] = [("a", "idle"), ("b", "idle"), ("c", "idle"), ("d", "idle"), ("e", "working")]
    let one = build(model(five), r3: r3)
    #expect(one.lines.map(\.id) == ["a", "b", "c", "d", "e"] && one.more == nil, "\(one.lines.map(\.id))")
    // Ukryty gestem „Hide” nie wchodzi na listę żadną drogą (także jako jedyny pod „Others”).
    var hid = r3
    hid.hiddenAgents = ["b"]
    let h = build(model(five), r3: hid)
    #expect(h.lines.map(\.id) == ["a", "c", "d", "e"] && h.more?.count == 1, "\(h.lines.map(\.id))")
    // Sześć kart z ukrytym przypiętym pracującym: zostaje pod „Others”, miejsce bierze następny.
    var hid2 = WidgetR3Context.twoMacs
    hid2.hiddenAgents = ["g"]
    let h2 = build(model(seven, pinned: ["g"]), r3: hid2)
    #expect(h2.lines.map(\.id) == ["a", "b", "c", "d", "e"] && h2.more?.count == 2, "\(h2.lines.map(\.id))")
  }

  @Test func kartMniejNizMiejscBezZmian() {
    let spec: [(String, String)] = [("a", "idle"), ("b", "done"), ("c", "needs"), ("d", "working"), ("e", "idle")]
    let b = build(model(spec, pinned: ["e"], question: "c"))
    #expect(b.lines.map(\.id) == ["c", "a", "b", "d", "e"] && b.more == nil, "\(b.lines.map(\.id))")
  }

  @Test func bezTrybuKartBezZmian() {
    // Ta sama siódemka bez pozycji kart: kolejność pilności (pracujący, śledzeni wprost, reszta) jak dotąd.
    let b = build(model(seven, pinned: ["e"], cards: false))
    #expect(b.lines.map(\.id) == ["g", "e", "b", "d", "a"], "\(b.lines.map(\.id))")
    #expect(b.more?.count == 2)
  }

  @Test func zamrozonaListaBezZmian() {
    var i = WidgetInteraction()
    let b0 = build(model(seven, pinned: ["g"]), i)
    i.freeze.hold(b0)
    #expect(i.freeze.lines?.map(\.id) == ["a", "b", "c", "d", "g"])
    // Następna migawka: „f” zaczyna pracować, „g” kończy — te same wiersze w tych samych miejscach.
    var next = seven
    next[5] = ("f", "working")
    next[6] = ("g", "done")
    let b1 = build(model(next, pinned: ["g"]), i)
    #expect(b1.lines.map(\.id) == ["a", "b", "c", "d", "g"], "\(b1.lines.map(\.id))")
    #expect(b1.more?.count == 2)
    // Po zwinięciu wybór liczy się od nowa: pracujący „f” i przypięty „g” mieszczą się.
    let b2 = build(model(next, pinned: ["g"]))
    #expect(b2.lines.map(\.id) == ["a", "b", "c", "f", "g"], "\(b2.lines.map(\.id))")
  }
}
