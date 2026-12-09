// WorkflowSegmentsTests: kilka workflowów śledzonego terminala w pasie jako ODCINKI —
// jedna kreska na workflow w jednym rzędzie, bez liczb; kolejność startu; najwyżej 6 + „+N” (biegnące i nieobejrzane
// końce przed obejrzanymi); dwa terminale = dwa rzędy; jeden workflow bez zmian; podpis pod skrzydłem z ucinaniem
// po pełnej pozycji. Dane demo: Deck, Docs, Invoices; przebiegi build, review, deploy-check, lint.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func run(_ id: String, _ name: String = "build", running: Bool = true, phase: Int = 1, phases: Int = 3,
                 failed: Bool = false, at: Double = now - 10_000, started: Double = now - 600_000) -> WidgetWorkflow {
  let ph = phases == 0 ? [] : (1...phases).map { i -> WidgetWorkflowPhase in
    if running { return i < phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0)
                 : WidgetWorkflowPhase(total: 2, done: 0, running: i == phase ? 1 : 0) }
    return i <= phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0) : WidgetWorkflowPhase(total: 2, done: 0, running: 0)
  }
  let tot = phases == 0 ? 0 : 2 * phases
  return WidgetWorkflow(total: tot, done: phases == 0 ? 0 : 2 * (phase - 1), phases: ph, id: id,
                        state: running ? .running : (failed ? .stopped : .done),
                        outcome: running ? nil : (failed ? .failed : .completed), endedAt: running ? nil : at,
                        name: name, startedAt: started, updatedAt: at)
}

/// `n` biegnących przebiegów, uruchamianych co minutę (w0 najwcześniej).
private func many(_ n: Int, prefix: String = "w") -> [WidgetWorkflow] {
  (0..<n).map { run("\(prefix)\($0)", ["build", "review", "deploy-check", "lint"][$0 % 4], phase: 1 + $0 % 3,
                    at: now - Double(n - $0) * 1_000, started: now - 900_000 + Double($0) * 60_000) }
}

private func agent(_ id: String, _ name: String, _ runs: [WidgetWorkflow]) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name, group: "working", detailKind: "doing", detailText: "Working",
                      workflow: runs.first { $0.isRunning } ?? runs.first, elapsedMs: 300_000, lastActive: now - 60_000,
                      inPlugin: true)
  a.workflowRuns = runs
  return a
}

private func end(_ r: WidgetWorkflow, row: String, seen: Bool = false) -> WidgetWorkflowEnd {
  let closed = r.phases.filter { $0.done >= $0.total }.count
  return WidgetWorkflowEnd(id: r.id ?? "", rowId: row, name: r.name, outcome: r.outcome ?? .completed,
                           startedAt: r.startedAt ?? 0, endedAt: r.endedAt ?? now, phasesDone: closed,
                           phasesTotal: r.phases.count, agentsDone: 4, agentsTotal: 6, seenAt: seen ? now - 1 : nil)
}

private func model(_ rows: [WidgetAgent], ends: [WidgetWorkflowEnd] = []) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  var m = WidgetModel(snapshot: s)
  m.workflowEnds = ends
  return m
}

private func followState(_ m: WidgetModel, _ ids: [String]) -> WidgetFollowState {
  WidgetFollowState(items: ids.enumerated().map { i, id in
    WidgetFollowItem(key: "agent:s\(id)", kind: .agent, id: id, name: m.rows[id]?.name ?? "", at: Double(i),
                     state: .working, urgentId: id, agents: [id],
                     progress: WidgetFollowProgress(kind: .workflow, label: "1/3", fraction: 0.2))
  })
}

private func wing(_ m: WidgetModel, _ follow: [String]) -> WidgetLeftWingResult {
  WidgetFollowWing.compose(model: m, follow: followState(m, follow), sleeping: nil)
}

private func rows(_ m: WidgetModel, _ follow: [String]) -> [WidgetFollowLine] {
  for i in wing(m, follow).items { if case let .followRows(l, _) = i { return l } }
  return []
}

private func lines(_ m: WidgetModel, follow: [String], _ i: WidgetInteraction = WidgetInteraction()) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: followState(m, follow), r3: WidgetR3Context(), keepOpen: false)
}

// MARK: - wymiary

@Suite("Odcinki workflowów · wymiary")
struct OdcinkiWymiaryTests {
  /// Wzór: 3 pt wysokości; 2–4 po 16 pt z odstępem 4, 5–6 po 11 pt z odstępem 3.
  @Test func wzor() {
    #expect(WidgetSegmentLayout.height == 3 && WidgetSegmentLayout.max == 6)
    #expect([2, 3, 4].allSatisfy { WidgetSegmentLayout.width(count: $0) == 16 && WidgetSegmentLayout.gap(count: $0) == 4 })
    #expect([5, 6].allSatisfy { WidgetSegmentLayout.width(count: $0) == 11 && WidgetSegmentLayout.gap(count: $0) == 3 })
    #expect(WidgetSegmentLayout.strip(count: 2) == 36 && WidgetSegmentLayout.strip(count: 4) == 76)
    #expect(WidgetSegmentLayout.strip(count: 6) == 81)
  }

  /// Szerokość strony śledzonych: kropka 7 + 5 + odcinki (+ 5 + „+N”): 2 → 48, 4 → 88, 6 → 93, 7 i 12 → 113 pt.
  @Test func szerokosciSkrzydla() {
    for (n, w) in [(2, 48.0), (4, 88.0), (6, 93.0), (7, 113.0), (12, 113.0)] {
      let l = rows(model([agent("p:1", "Deck", many(n))]), ["p:1"])
      #expect(l.count == 1, "\(n)")
      #expect(WidgetFollowLayout.width(l) == CGFloat(w), "\(n): \(WidgetFollowLayout.width(l))")
      #expect(l[0].segments?.count == min(n, 6) && l[0].more == (n > 6 ? n - 6 : nil), "\(n)")
      #expect(l[0].label == nil && !l[0].line, "bez liczby")
    }
  }

  /// Jeden workflow z trzema fazami: trzy odcinki faz (56 pt) zamiast kreski 36 pt i „1/3” (95 pt, przyrost mniejszy
  /// niż odcinki kilku workflowów); przejście 1 → 2 → 1 zmienia tylko zapis.
  @Test func przejscia() {
    let one = rows(model([agent("p:1", "Deck", many(1))]), ["p:1"])
    #expect(one.count == 1 && one[0].segments == nil && one[0].line && one[0].label == "1/3")
    #expect(one[0].phases?.count == 3)
    #expect(WidgetFollowLayout.width(one) == 95)
    let two = rows(model([agent("p:1", "Deck", many(2))]), ["p:1"])
    #expect(two[0].segments?.count == 2 && WidgetFollowLayout.width(two) == 48)
    let back = rows(model([agent("p:1", "Deck", Array(many(2).prefix(1)))]), ["p:1"])
    #expect(back == one)
  }
}

// MARK: - kolejność i wybór

@Suite("Odcinki workflowów · kolejność i wybór")
struct OdcinkiWyborTests {
  /// Kolejność startu: ruch i koniec nie przestawiają odcinków; skończony zostaje na swoim miejscu.
  @Test func stalaKolejnosc() {
    var runs = many(4)
    let a = rows(model([agent("p:1", "Deck", runs)]), ["p:1"])[0].segments?.map(\.id)
    runs[3].updatedAt = now                                       // najświeższy ruch na końcu
    runs[1] = run("w1", "review", running: false, phase: 3, at: now - 500, started: runs[1].startedAt ?? 0)
    let m = model([agent("p:1", "Deck", runs.reversed())], ends: [end(runs[1], row: "p:1")])
    let b = rows(m, ["p:1"])[0].segments
    #expect(a == ["w0", "w1", "w2", "w3"] && b?.map(\.id) == a)
    #expect(b?.map(\.state) == [.running, .done, .running, .running])
  }

  /// Reguła sześciu: biegnące i nieobejrzane końce przed obejrzanymi; wśród równych — najwcześniejszy start.
  @Test func regulaSzesciu() {
    func mini(_ i: Int, _ st: WidgetWorkflowMini.Status, seen: Bool = false) -> WidgetWorkflowMini {
      WidgetWorkflowMini(id: "m\(i)", status: st, seen: seen, startedAt: Double(i))
    }
    // 8: m0, m1 obejrzane końce; m2 nieobejrzany; reszta biegnie → m0, m1 ustępują.
    let m = [mini(0, .completed, seen: true), mini(1, .failed, seen: true), mini(2, .completed)] + (3..<8).map { mini($0, .running) }
    let v = WidgetWorkflowStack.visible(m, max: 6)
    #expect(v.shown.map(\.id) == ["m2", "m3", "m4", "m5", "m6", "m7"] && v.more == 2)
    // 7 biegnących: najpóźniej uruchomiony do „+1”.
    let r = WidgetWorkflowStack.visible((0..<7).map { mini($0, .running) }, max: 6)
    #expect(r.shown.map(\.id) == (0..<6).map { "m\($0)" } && r.more == 1)
    // Mieści się: wszystko, także obejrzane.
    #expect(WidgetWorkflowStack.visible(Array(m.prefix(6)), max: 6).more == 0)
    // 12 workflowów w pasie: 6 + „+6”.
    let l = rows(model([agent("p:1", "Deck", many(12))]), ["p:1"])
    #expect(l[0].segments?.map(\.id) == (0..<6).map { "w\($0)" } && l[0].more == 6)
  }

  /// Wszystkie skończone i nieobejrzane: całe zielone (błąd czerwony), żaden koniec nie zabiera pasa.
  @Test func wszystkieSkonczone() {
    var runs: [WidgetWorkflow] = []
    for i in 0..<4 {
      let bad = i == 2
      let st: Double = now - 900_000 + Double(i) * 1_000
      runs.append(run("e\(i)", running: false, phase: bad ? 1 : 3, failed: bad, at: now - 2_000, started: st))
    }
    let m = model([agent("p:1", "Deck", runs)], ends: runs.map { end($0, row: "p:1") })
    let w = wing(m, ["p:1"])
    #expect(w.kind == .focus && w.losers.isEmpty)
    let s: [WidgetWorkflowSegment] = rows(m, ["p:1"])[0].segments ?? []
    let states: [WidgetWorkflowSegment.State] = s.map(\.state)
    #expect(states == [.done, .done, .failed, .done] && s.allSatisfy { $0.fraction == 1 })
  }

  /// Jeden biegnie, reszta obejrzana: obejrzane zostają na miejscu, przygaszone (cały odcinek).
  @Test func jedenBiegnieRestaObejrzana() {
    let done = (0..<3).map { run("e\($0)", running: false, phase: 3, at: now - 90_000, started: now - 900_000 + Double($0)) }
    let b = run("b", phase: 2, started: now - 1_000)
    let m = model([agent("p:1", "Deck", done + [b])], ends: done.map { end($0, row: "p:1", seen: true) })
    let s = rows(m, ["p:1"])[0].segments
    #expect(s?.map(\.state) == [.seen, .seen, .seen, .running] && s?.last?.fraction == 2.0 / 3.0)
  }

  /// Workflow znika z danych demona: odcinek znika, reszta nie zmienia kolejności; zostaje jeden = wygląd sprzed zmian.
  @Test func znikaZDanych() {
    let runs = many(3)
    let full = rows(model([agent("p:1", "Deck", runs)]), ["p:1"])[0].segments?.map(\.id)
    let gone = rows(model([agent("p:1", "Deck", [runs[0], runs[2]])]), ["p:1"])[0].segments?.map(\.id)
    #expect(full == ["w0", "w1", "w2"] && gone == ["w0", "w2"])
    #expect(rows(model([agent("p:1", "Deck", [runs[2]])]), ["p:1"])[0].segments == nil)
  }

  /// Postęp 0 faz (pusty odcinek z torem); bez faz = pod-agenci; bez żadnej miary = 0; ostatnia faza = pełny.
  @Test func postep() {
    let zero = run("z", phase: 1, phases: 3)
    var between = run("q", phase: 1, phases: 3)
    between.phases = between.phases.map { WidgetWorkflowPhase(total: $0.total, done: 0, running: 0) }
    let noPh = WidgetWorkflow(total: 4, done: 1, phases: [], id: "n", state: .running, name: "lint", startedAt: now - 1)
    let bare = run("b", phases: 0, started: now - 2)
    let last = run("l", phase: 3, phases: 3, started: now - 3)
    let s = rows(model([agent("p:1", "Deck", [zero, between, noPh, bare, last])]), ["p:1"])[0].segments ?? []
    let f = Dictionary(uniqueKeysWithValues: s.map { ($0.id, $0.fraction) })
    #expect(abs((f["z"] ?? -1) - 1.0 / 3.0) < 1e-9)
    #expect(f["q"] == 0 && f["n"] == 0.25 && f["b"] == 0 && f["l"] == 1)
  }
}

// MARK: - dwa terminale, lista, podpis, stary demon

@Suite("Odcinki workflowów · rzędy, lista, podpis")
struct OdcinkiRzedyTests {
  /// Dwa śledzone z workflowami: jeden rząd na terminal; kilka = odcinki, jeden = kreska i liczba w mniejszym zapisie.
  /// Trzeci śledzony odchodzi do kropek. Dwa rzędy po 11 pt mieszczą się w 38 pt z zapasem ≥ 2 pt.
  @Test func dwaTerminale() {
    let m = model([agent("p:1", "Deck", many(4)), agent("p:2", "Docs", many(1, prefix: "d")),
                   agent("p:3", "Invoices", many(2, prefix: "i"))])
    let w = wing(m, ["p:1", "p:2", "p:3"])
    let l = rows(m, ["p:1", "p:2", "p:3"])
    #expect(l.map(\.id) == ["p:1", "p:2"])
    #expect(l[0].segments?.count == 4 && l[1].segments == nil && l[1].line && l[1].label == "1/3")
    #expect(abs(WidgetFollowLayout.width(l[1], rows: 2) - 95) < 0.01)   // odcinki faz 56 + 5 + 7 + „1/3” 22 + 5
    // trzeci śledzony jako przygaszone „+1” na zewnętrznym końcu (poza rzędami), nie kropka.
    #expect(w.losers.isEmpty && w.items.first == .followMore(1))
    let h = WidgetFollowLayout.blockHeight(rows: l.count)
    #expect(h == 22 && (38 - h) / 2 >= 2)
    // Oba z kilkoma: dwa rzędy odcinków.
    let both = rows(model([agent("p:1", "Deck", many(3)), agent("p:2", "Docs", many(7, prefix: "d"))]), ["p:1", "p:2"])
    #expect(both.map { $0.segments?.count } == [3, 6] && both[1].more == 1)
    // Bez workflowów: trzy rzędy jak dotąd.
    let plain = rows(model([agent("p:1", "Deck", many(1)), agent("p:2", "Docs", []), agent("p:3", "Invoices", [])]),
                     ["p:1", "p:2", "p:3"])
    #expect(plain.count == 3)
  }

  /// Trzy i więcej śledzonych przy odcinkach — „+N” z liczbą pominiętych terminali, szerokość jak tekst
  /// mono 12 i obejrzany koniec dalej jako znak (nie zjada „+N”).
  @Test func plusNTerminali() {
    let m = model([agent("p:1", "Deck", many(4)), agent("p:2", "Docs", []), agent("p:3", "Invoices", []),
                   agent("p:4", "Notes", [])])
    let w = wing(m, ["p:1", "p:2", "p:3", "p:4"])
    #expect(w.items.first == .followMore(2) && w.losers.isEmpty)
    #expect(WidgetBandItem.followMore(2).width == WidgetFollowLayout.textWidth("+2"))
    #expect(WidgetWingHover.target(.followMore(2)) == nil)
    // Bez odcinków: jak przy jednym przebiegu — trzy rzędy, czwarty jako kropka.
    let plain = model([agent("p:1", "Deck", many(1)), agent("p:2", "Docs", []), agent("p:3", "Invoices", []),
                       agent("p:4", "Notes", [])])
    let pw = wing(plain, ["p:1", "p:2", "p:3", "p:4"])
    #expect(pw.losers.count == 1 && !pw.items.contains(.followMore(1)))
  }

  /// Kilka workflowów ma tylko trzeci śledzony — trzy zwykłe rzędy, trzeci w zapisie
  /// kreski z liczbą, bez kropki i bez „+N”.
  @Test func trzeciZWorkflowami() {
    let m = model([agent("p:1", "Deck", many(1)), agent("p:2", "Docs", many(1, prefix: "d")),
                   agent("p:3", "Invoices", many(3, prefix: "i"))])
    let w = wing(m, ["p:1", "p:2", "p:3"])
    let l = rows(m, ["p:1", "p:2", "p:3"])
    #expect(l.map(\.id) == ["p:1", "p:2", "p:3"] && l.allSatisfy { $0.segments == nil })
    #expect(w.losers.isEmpty && !w.items.contains { if case .followMore = $0 { return true }; return false })
  }

  /// Mini-pasek listy i odcinek w pasie mają tę samą miarę (fazy; ostatnia faza biegnąca = pełny).
  @Test func listaIPasTaSamaMiara() {
    let m = model([agent("p:1", "Deck", [run("a", phase: 3, started: now - 900_000), run("b", phase: 1)])])
    let seg = rows(m, ["p:1"])[0].segments ?? []
    let shown = lines(m, follow: ["p:1"]).lines[0].stackFit.shown
    #expect(seg.map(\.fraction) == shown.map(\.segment))
    #expect(shown[0].segment == 1 && shown[0].fraction < 1)
  }

  /// Podpis liczy limit znaków z szerokości okna panelu; wąskie okno ucina wcześniej (po pełnej pozycji).
  @Test func podpisWgSzerokosciOkna() {
    #expect(WidgetWingLabel.maxChars(width: 2000) == WidgetWingLabel.max)
    #expect(WidgetWingLabel.maxChars(width: 180) == 25)
    #expect(WidgetWingLabel.maxChars(width: 10) == 12)
    let m = model([agent("p:1", "Deck", many(4))])
    let it = followState(m, ["p:1"]).items[0]
    let wide = WidgetWingLabel.text(WidgetWingHover(target: .follow("p:1"), x: 0, maxChars: 56), follow: followState(m, ["p:1"]), model: m) ?? ""
    let narrow = WidgetWingLabel.text(WidgetWingHover(target: .follow("p:1"), x: 0, maxChars: 25), follow: followState(m, ["p:1"]), model: m) ?? ""
    #expect(wide == WidgetWingLabel.follow(it, model: m))
    #expect(narrow.count <= 25 && narrow.hasSuffix("+3") && narrow.hasPrefix("Deck · "))
  }

  /// Lista po najechaniu: wygląd bez zmian (3 + „+N”), kolejność i wybór jak odcinki w pasie.
  @Test func listaJakPas() {
    let m = model([agent("p:1", "Deck", many(5))])
    let b = lines(m, follow: ["p:1"])
    let f = b.lines[0].stackFit
    #expect(b.lines[0].stackRows == 4 && f.shown.map(\.id) == ["w0", "w1", "w2"] && f.more == 2)
    let segIds: [String] = (rows(m, ["p:1"])[0].segments ?? []).prefix(3).map(\.id)
    #expect(segIds == f.shown.map(\.id))
    // Mini-pasek linii z „×N”: przebieg z najświeższym ruchem.
    #expect(b.lines[0].progress?.times == 5 && b.lines[0].progress?.label == "2/3")
  }

  /// Zamrożenie podczas rozwinięcia: liczba wierszy stała, treść w kolejności startu.
  @Test func zamrozenie() {
    var i = WidgetInteraction()
    let first = lines(model([agent("p:1", "Deck", many(2))]), follow: ["p:1"], i)
    i.freeze.hold(first)
    let grown = lines(model([agent("p:1", "Deck", many(6))]), follow: ["p:1"], i)
    #expect(grown.lines[0].stackRows == 2 && grown.height == first.height)
    #expect(grown.lines[0].stackFit.shown.map(\.id) == ["w0"] && grown.lines[0].stackFit.more == 5)
  }

  /// Podpis: biegnące, potem nieobejrzane końce („review ✓”, „lint ✕”), obejrzane pominięte; ucięty po pełnej
  /// pozycji z „+N”.
  @Test func podpis() {
    let rv = run("r", "review", running: false, phase: 3, started: now - 800_000)
    let ln = run("x", "lint", running: false, phase: 1, failed: true, started: now - 700_000)
    let old = run("o", "build", running: false, phase: 3, started: now - 950_000)
    let runs = [run("b", "build", phase: 3, started: now - 900_000), rv, ln, old,
                run("d", "deploy-check", phase: 1, started: now - 600_000)]
    let m = model([agent("p:1", "Deck", runs)], ends: [end(rv, row: "p:1"), end(ln, row: "p:1"), end(old, row: "p:1", seen: true)])
    let it = followState(m, ["p:1"]).items[0]
    #expect(WidgetWingLabel.follow(it, model: m) == "Deck · build 3/3 · deploy-check 1/3 · review ✓ · lint ✕")
    let st = WidgetWorkflowStack.stack(m.rows["p:1"], ends: m.workflowEnds) ?? []
    #expect(WidgetWorkflowStack.caption(agent: "Deck", minis: st, max: 40) == "Deck · build 3/3 · deploy-check 1/3 · +2")
    #expect(WidgetWorkflowStack.caption(agent: "Deck", minis: st, max: 21) == "Deck · build 3/3 · +3")
    let long = WidgetWorkflowStack.caption(agent: "Deck", minis: many(12).map {
      WidgetWorkflowMini(id: $0.id ?? "", name: $0.name, label: "1/3", startedAt: $0.startedAt)
    })
    #expect(long.count <= WidgetWingLabel.max && long.hasSuffix(" · +\(12 - (long.components(separatedBy: " · ").count - 2))"))
  }

  /// Stary demon bez listy workflowów (jeden `workflow`): wygląd sprzed zmian.
  @Test func staryDemon() throws {
    let json = """
    {"now": 10000000, "agents": [{"id": "p:1", "name": "Deck", "group": "working",
      "workflow": {"state": "running", "total": 4, "done": 1, "phases": []}}]}
    """
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    let a = try #require(s.agents.first)
    let l = rows(model([a]), ["p:1"])
    #expect(l.count == 1 && l[0].segments == nil && l[0].line)
  }
}
