// Lista w skorupie: bez wiersza tytułu, wiersze 34 pt (do pięciu, reszta pod „Others · N”), workflow z fazą jako
// tekstem, linia klawiszy widoku wszystkich agentów tylko przy fokusie, skorupa szerokości pasa (najmniej 360 pt).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, _ group: String = "working") -> WidgetAgent {
  WidgetAgent(id: id, name: id.capitalized, group: group, elapsedMs: group == "working" ? 300_000 : nil,
              lastActive: now - 60_000, inPlugin: true)
}

private func model(_ rows: [WidgetAgent], tidy: Bool = false) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  var m = WidgetMine(visible: rows.map(\.id), others: [])
  m.tidy = tidy
  if tidy { m.tidyable = 1 }
  s.mine = m
  return WidgetModel(snapshot: s)
}

private func body(_ m: WidgetModel, mode: WidgetLinesBody.Mode = .lines, focus: Bool = false, hints: Bool = true,
                  macs: Int = 2) -> WidgetLinesBody {
  var r3 = WidgetR3Context.twoMacs
  r3.listFocus = focus
  r3.keyHints = hints
  r3.macCount = macs
  return WidgetLines.body(model: m, interaction: WidgetInteraction(mode: mode), link: .up, follow: nil, r3: r3,
                          keepOpen: false)
}

@Suite("Lista w skorupie · wygląd")
struct ListaWSkorupieWygladTests {
  /// Pięciu agentów w widoku wszystkich: tytuł „Agents” 25 + 5 × 34 + 10 = 205 pt pod pasem.
  @Test func piecAgentowZTytulem145() {
    let five = model((0..<5).map { agent("a\($0)") })
    let all = body(five, mode: .more)
    #expect(all.moreView?.rows.count == 5 && all.height == 205 && all.title?.counter == "5 agents")
    #expect(all.title?.name == WidgetListTitle.allAgents)
    #expect(WidgetLineLayout.listHeight(rows: Array(repeating: WidgetLineLayout.listRow, count: 5), title: true) == 205)
    // Po najechaniu pięć wierszy bez tytułu i bez licznika: 5 × 34 + 10 = 180 pt.
    let hover = body(five)
    #expect(hover.lines.count == 5 && hover.height == 180 && hover.title == nil && hover.more == nil)
  }

  /// Linia klawiszy widoku wszystkich agentów tylko przy fokusie (+25 pt); `clear finished` tylko, gdy jest co sprzątać.
  @Test func liniaKlawiszyTylkoPrzyFokusie() {
    let m = model((0..<5).map { agent("a\($0)") }, tidy: true)
    let bez = body(m, mode: .more), z = body(m, mode: .more, focus: true)
    #expect(!bez.keys && z.keys && z.height == bez.height + 25)
    #expect(WidgetLines.listKeys(tidyable: 1).left == [WidgetLines.clearFinished])
    #expect(!body(m, focus: true).keys, "po najechaniu bez linii klawiszy")
    // Legendy klawiszy wyłączone (domyślnie): linii klawiszy nie ma także przy fokusie.
    let bezLegend = body(m, mode: .more, focus: true, hints: false)
    #expect(!bezLegend.keys && bezLegend.height == bez.height, "bez legend More nie rezerwuje pasa klawiszy")
    #expect(!WidgetR3Context().keyHints, "legendy klawiszy domyślnie wyłączone")
  }

  /// Bez wiersza tytułu „this Mac” i licznika „N of M” przy jednym i przy kilku Makach; resztę zwija wiersz
  /// „Others · N” liczony do wysokości.
  @Test func wierszTytuluTylkoPrzyKilkuMakach() {
    let seven = model((0..<7).map { agent("a\($0)") })
    for macs in [1, 2, 3] {
      let b = body(seven, macs: macs)
      #expect(b.title == nil && b.lines.count == 5 && b.more?.count == 2 && b.more?.others == "Others · 2")
      #expect(b.height == WidgetLineLayout.listHeight(rows: b.lines.map(\.height) + [WidgetLineLayout.othersRow], title: false))
      #expect(b.lines.allSatisfy { $0.listRow && $0.height == 34 })
    }
    #expect(WidgetR3Context().macCount == 1)
    let three = body(model((0..<3).map { agent("a\($0)") }), macs: 1)
    #expect(three.title == nil && three.more == nil && three.height == WidgetLineLayout.listHeight(rows: [34, 34, 34], title: false))
  }

  /// Liczba Maków dla wiersza tytułu: tylko Maki, z których lista ma agentów (ślad sterowania agentem z listy);
  /// sparowany Mac bez agentów i ślad agenta spoza listy się nie liczą.
  @Test func liczbaMakowTylkoZAgentamiWLiscie() {
    let o1 = WidgetLineOrigin(taskId: "t1", mac: "Studio", label: "1", kind: .studio, value: "0:10")
    let o2 = WidgetLineOrigin(taskId: "t2", mac: "Mini", label: "2", kind: .mini, value: "waiting")
    #expect(WidgetListTitle.macCount(trails: [:], agents: ["a0", "a1"]) == 1)
    #expect(WidgetListTitle.macCount(trails: ["gone": o1], agents: ["a0"]) == 1)
    #expect(WidgetListTitle.macCount(trails: ["a0": o1, "a1": o1], agents: ["a0", "a1"]) == 2)
    #expect(WidgetListTitle.macCount(trails: ["a0": o1, "a1": o2], agents: ["a0", "a1"]) == 3)
  }

  /// Nazwa skrócona regułą niesie pełną nazwę do podpowiedzi; nazwa pokazana w całości nie niesie nic.
  @Test func pelnaNazwaTylkoPrzySkroceniu() {
    var long = agent("a0")
    long.name = "please check whether the launch slides render on every screen size"
    let b = body(model([long, agent("a1")]))
    let l0 = b.lines.first { $0.agentId == "a0" }, l1 = b.lines.first { $0.agentId == "a1" }
    #expect(l0?.name != long.name && l0?.fullName == long.name)
    #expect(l1?.fullName == nil)
  }

  /// Workflow: faza tekstem w zdaniu, bez mini-paska.
  @Test func fazaJakoTekst() {
    #expect(WidgetLineProgress(label: "2/4", fraction: 0.5, name: "ci-matrix", phases: true).text == "ci-matrix · phase 2 of 4")
    #expect(WidgetLineProgress(label: "3/5", fraction: 0.6).text == "3 of 5 tasks")
    #expect(WidgetLineProgress(label: "1/3", fraction: 0.3, times: 2, name: "build").text == "2 workflows")
    var a = agent("t")
    a.tasks = WidgetTasks(done: 3, total: 5)
    let l = body(model([a])).lines[0]
    #expect(l.sentence == "3 of 5 tasks" && l.row?.card != nil)
  }

  /// Skorupa: najmniej 360 pt, w każdym trybie szerokość pasa.
  @Test func szerokoscPasaNajmniej360() throws {
    let g = try #require(NotchGeometry(screen: NotchScreenInfo(
      displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
      auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663, height: 32),
      auxiliaryTopRight: CGRect(x: 849, y: 950, width: 663, height: 32))))
    #expect(g.expandedWidth(left: 0, right: 0) == 360)
    let rest = g.restingShell(left: 63, right: 97)
    #expect(g.expandedShell(bodyHeight: 145, left: 63, right: 97).width == rest.width)
  }

  /// Budżet wiersza przy skorupie 360 pt: 38 znaków przy rogu z czasem. „Landing ✓ finished · 14 tests green” mieści
  /// się w jednym wierszu, bez wielokropka (szacunkiem i pomiarem znakami mono 7,2 pt).
  @Test func landingFinishedJedenWiersz() {
    #expect(WidgetLineFit.charsPerLine == 38 && WidgetLineLayout.cornerSlot == 22)
    #expect(360 - 2 * WidgetLineLayout.rowEdge - SurfaceTokens.dot - 3 * SurfaceTokens.dotToName
            - WidgetLineLayout.cornerSlot >= WidgetLineFit.textWidth)
    let s = "finished · 14 tests green"
    let est = WidgetLineFit.fit(name: "Landing", sentence: s, glyph: true, allowTall: true, measure: nil)
    #expect(est.sentence == s && !est.tall)
    let mono: WidgetLineFit.Measure = { t, _ in CGFloat(t.count) * SurfaceTokens.charWidth }
    #expect(WidgetLineFit.rows(name: "Landing", sentence: s, glyph: true, measure: mono) == 1)
    let fit = WidgetLineFit.fit(name: "Landing", sentence: s, glyph: true, allowTall: false, measure: mono)
    #expect(fit.sentence == s && !fit.tall)
  }

  /// Każdy wiersz ma czas w rogu, także agent, który skończył (czas od ostatniej zmiany stanu).
  @Test func wierszDoneMaRog() {
    let b = body(model([agent("land", "done"), agent("deck", "working"), agent("inv", "needs")]))
    let done = b.lines.first { $0.id == "land" }
    #expect(done?.corner == "1m")
    #expect(b.lines.allSatisfy { $0.corner != nil })
  }

  /// Słowa filtrów w wierszu tytułu przy 360 i 436 pt: kolejność od najpilniejszego projektu (web-app czeka), przy
  /// równym stanie alfabetycznie (docs, infra pracują); wszystkie trzy mieszczą się obok „this Mac” i `8 agents`.
  @Test func slowaFiltrowPomiar() {
    func a(_ id: String, _ g: String, _ p: String) -> WidgetAgent {
      var x = agent(id, g); x.project = WidgetProjectRef(id: p, label: p); return x
    }
    let m = model([a("inv", "needs", "web-app"), a("deck", "working", "docs"), a("land", "done", "web-app"),
                   a("rel", "working", "infra"), a("docs", "idle", "docs"), a("api", "working", "web-app"),
                   a("ops", "working", "infra"), a("chg", "idle", "docs")])
    let reserved = WidgetListTitle.reserved(total: 8)
    #expect(abs(reserved - ((8 + 8) * 7.2 + 2 * 8 + 4)) < 0.001)
    for shell in [CGFloat(360), 436] {
      let row = WidgetChips.make(model: m, active: nil, width: shell - 2 * WidgetLineLayout.rowEdge - reserved, words: true)
      #expect(row?.chips.map(\.name) == ["web-app", "docs", "infra"] && row?.more.isEmpty == true, "\(shell) pt")
    }
  }
}
