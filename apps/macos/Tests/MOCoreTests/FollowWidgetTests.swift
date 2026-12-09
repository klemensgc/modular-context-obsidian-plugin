// FollowWidgetTests (WP-FOLLOW-CUSTOMIZE §7.2 „Testy W”): dekodery na wzorcu C-0
// (`core/packages/daemon/src/core/fixtures/api-follow.json`, cztery migawki) i na starym wzorcu R3 (stary demon = UI R3),
// strona śledzonych dla 0–5 pozycji z końcem workflowu i bez, lustrzane ramki dla obu `sides` i brak treści pod
// wcięciem, strefy przeciągania w obu układach, luka po śledzonej grupie, chipy (< 2 projektów, 7 → 5 + „More”,
// aktywny zawsze widoczny, powrót do „All”), `WidgetSettings` 2 → 3, teksty menu „Following”, reguła przerywania
// (§9 odp. 1 → B), ścieżka z filtrem, trasy i brak słów, które znikają (§2.5), w stałych tekstach `Sources/`.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

/// Wzorzec C-0 (monorepo: `core/` obok `apps/`); nil = brak (test pominięty).
let followFixtureURL: URL? = {
  guard let hooks = hooksFixturesDir else { return nil }
  let u = hooks.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("core/fixtures/api-follow.json")
  return FileManager.default.fileExists(atPath: u.path) ? u : nil
}()

let followFixtureMissing: Comment = "brak core/packages/daemon/src/core/fixtures/api-follow.json (C-0) — test pominięty"

/// Migawka wzorca po nazwie (`obsidian-tabs`, `projects`, `agents`, `obsidian-tabs-filtered`).
func followSnapshot(_ name: String) throws -> AgentsSnapshot {
  let url = try #require(followFixtureURL)
  let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  let snaps = try #require(root["snapshots"] as? [[String: Any]])
  let s = try #require(snaps.first { ($0["name"] as? String) == name })
  return try AgentsSnapshot.decode(JSONSerialization.data(withJSONObject: try #require(s["body"])))
}

/// Przykładowy ekran MacBooka 16″ z wcięciem: 2056×1329, wcięcie 918…1138, pas 38.
let followGeometry: NotchGeometry = NotchGeometry(screen: NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38)))!

private func item(_ id: String, _ state: WidgetTabState = .working, at: Double, label: String? = nil) -> WidgetFollowItem {
  WidgetFollowItem(key: "agent:\(id)", kind: .agent, id: id, name: id, at: at, state: state,
                   progress: label.map { WidgetFollowProgress(kind: .tasks, label: $0, fraction: 0.5) })
}

private func end(_ id: String, seen: Bool) -> WidgetWorkflowEnd {
  WidgetWorkflowEnd(id: id, rowId: "r-\(id)", name: "Fala", outcome: .completed, endedAt: 1, phasesDone: 4,
                    phasesTotal: 4, agentsDone: 11, agentsTotal: 11, seenAt: seen ? 2 : nil)
}

@Suite struct FollowDekoderTests {
  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func wzorzecC0Taby() throws {
    let s = try followSnapshot("obsidian-tabs")
    let f = try #require(s.follow)
    #expect(f.max == 5)
    #expect(f.items.map(\.name) == ["Deck", "Backlog", "Writing", "Invoices"])        // kolejność `at`
    #expect(f.items[0].kind == .agent && f.items[0].id == "p:0:1" && f.items[0].progress?.label == "2/4")
    #expect(f.items[1].kind == .group && f.items[1].id == "tab:t_aaaaaaa1" && f.items[1].state == .needs)
    #expect(f.items[3].progress == WidgetFollowProgress(kind: .tasks, label: "3/5", fraction: 0.6))
    #expect(f.contains("p:0:1") && f.contains("agent:5f0c1a2b-0000-4000-8000-000000000001") && !f.contains("p:0:4"))
    let g = try #require(s.groups)
    #expect(g.source == .obsidianTabs && g.setting == .auto && g.max == 6)
    #expect(g.items.map(\.id) == ["tab:main", "tab:t_aaaaaaa1", "tab:t_aaaaaaa2", "rest"])
    #expect(g.items.last?.kind == .rest && g.items.last?.name == "Outside Obsidian" && g.items.last?.followable == false)
    #expect(g.group("tab:t_aaaaaaa1")?.followed == true)
    // Pola wiersza.
    let deck = try #require(s.agents.first { $0.id == "p:0:1" })
    #expect(deck.followed == true && deck.client == "obsidian" && deck.groupId == "tab:main"
            && deck.project == WidgetProjectRef(id: "p_1a2b3c4d", label: "repo"))
    let docs = try #require(s.agents.first { $0.id == "p:0:2" })
    #expect(docs.followed == nil && docs.followedVia == "tab:t_aaaaaaa1")
    #expect(s.mine?.followed != nil)
    // Projekty: grupa własna z dwoma folderami.
    let vb = try #require(s.projects?.first { $0.id == "g_9e8d7c6b" })
    #expect(vb.isCustomGroup && vb.label == "Telemetry" && vb.folders.count == 2)
    #expect(s.filter == nil)
  }

  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func wzorzecC0ProjektyAgenciFiltr() throws {
    let p = try followSnapshot("projects")
    #expect(p.groups?.source == .projects && p.groups?.items.contains { $0.id == "proj:other" } == true)
    #expect(p.groups?.group("proj:other")?.followable == false)
    #expect(p.groups?.group("proj:p_5e6f7a8b")?.followed == true)
    let a = try followSnapshot("agents")
    #expect(a.groups?.source == .agents && (a.groups?.items.count ?? 0) <= 6)
    #expect(a.groups?.items.last?.kind == .rest)
    let f = try followSnapshot("obsidian-tabs-filtered")
    let flt = try #require(f.filter)
    #expect(flt.projectId == "p_1a2b3c4d" && flt.visible == ["p:0:4", "p:0:1"] && flt.tidyable == 1 && flt.outsideWaiting == 2)
    #expect(f.groups?.filtered == true && f.groups?.items.last?.name == "Other projects")
  }

  /// Stary demon (wzorzec R3 bez `follow`): UI R3 bez zmian — brak follow, kropki z tabów, skupienie jak dawniej.
  @Test func staryDemonBezFollow() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/api-r3-c1.json")
    let s = try AgentsSnapshot.decode(Data(contentsOf: url))
    #expect(s.follow == nil && s.groups == nil && s.filter == nil)
    let m = WidgetModel(snapshot: s)
    var r0 = WidgetR3Context(focus: m.focusMode)
    r0.sides = .dotsFollowing                                    // układ sprzed zmiany domyślnej strony
    let v = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, r3: r0)
    #expect(v.follow == nil)
    #expect(!v.left.contains { if case .followRows = $0 { return true }; return false })
    // Ten sam wynik co przed FOLLOW: kontekst bez `follow` = ścieżka R3.
    var r3 = WidgetR3Context(focus: m.focusMode)
    r3.sides = .dotsFollowing                                    // strony nie działają bez `follow`
    #expect(WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, r3: r3) == v)
  }

  @Test func zlyKsztaltNieGasiWidgetu() throws {
    let d = Data(#"{"agents":[],"follow":{"items":[{"key":""},{"key":"tab:x","state":"weird"},7]},"groups":{"source":"nope"},"filter":{"projectId":""}}"#.utf8)
    let s = try AgentsSnapshot.decode(d)
    #expect(s.follow?.items.map(\.key) == ["tab:x"] && s.follow?.items.first?.state == .idle)
    #expect(s.groups == nil && s.filter == nil)
  }
}

@Suite struct FollowStronaTests {
  /// 0–5 śledzonych, z końcem workflowu i bez: najwyżej 3 wiersze, reszta jako małe kropki (≤ 3).
  @Test func kompozycjaZeroDoPieciu() {
    for n in 0...5 {
      for withEnd in [false, true] {
        var m = WidgetModel.empty
        m.workflowEnds = withEnd ? [end("e1", seen: false)] : []
        let f = WidgetFollowState(items: (0..<n).map { item("a\($0)", at: Double($0)) })
        let r = WidgetFollowWing.compose(model: m, follow: f, sleeping: .motif(.sleeping))
        let rows = r.items.compactMap { i -> [WidgetFollowLine]? in if case let .followRows(l, _) = i { return l }; return nil }
        if withEnd {
          #expect(r.kind == .workflowEnd)
          #expect(rows.isEmpty)
          #expect(r.losers.count == min(3, n))
          if case .endMark = r.items.last {} else { Issue.record("koniec przy wcięciu") }
        } else if n == 0 {
          #expect(r.kind == .empty && r.items == [.motif(.sleeping)])
        } else {
          #expect(r.kind == .focus)
          #expect(rows.first?.count == min(3, n))
          #expect(rows.first?.map(\.id) == (0..<min(3, n)).map { "a\($0)" })       // najstarszy na górze
          #expect(r.losers.count == max(0, n - 3))
        }
      }
    }
  }

  @Test func obejrzanyKoniecNajnizszyIPetBezGlauki() {
    var m = WidgetModel.empty
    m.workflowEnds = [end("e1", seen: true)]
    let r = WidgetFollowWing.compose(model: m, follow: WidgetFollowState(), sleeping: nil)
    #expect(r.kind == .empty && r.items.count == 1)
    if case let .endMark(id, hue, _, seen)? = r.items.first { #expect(hue == .green && id == "e1" && seen) } else { Issue.record("znak") }
  }

  @Test func wierszeLiniaKropka() {
    let working = WidgetFollowLines.line(item("a", .working, at: 0, label: "2/4"))
    #expect(working.line && working.label == "2/4" && working.fraction == 0.5 && working.hue == .cu)
    let spark = WidgetFollowLines.line(item("b", .working, at: 0))
    #expect(spark.line && spark.label == nil && spark.fraction == nil)
    let waits = WidgetFollowLines.line(item("c", .needs, at: 0))
    #expect(!waits.line && waits.breathes && waits.hue == .amber)
    var gone = item("d", .working, at: 0)
    gone.present = false
    let g = WidgetFollowLines.line(gone)
    #expect(!g.line && g.dimmed && g.hue == .dim)
    // 12 pt: trzy wiersze mieszczą się w pasie 38 pt.
    #expect(WidgetFollowLayout.label >= 12)
    #expect(WidgetFollowLayout.blockHeight(rows: 3) <= 38)
    #expect(WidgetFollowLayout.blockHeight(rows: 3) <= 34)   // zapas ≥ 2 pt od krawędzi skorupy 38 pt
  }

  /// Lustrzane ramki dla obu układów; nic pod wcięciem (pas w spoczynku i po rozwinięciu w tych samych punktach).
  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func lustroIBrakTresciPodWcieciem() throws {
    let s = try followSnapshot("obsidian-tabs")
    let m = WidgetModel(snapshot: s)
    let g = followGeometry
    for sides in WidgetSides.allCases {
      var r3 = WidgetR3Context()
      r3.follow = s.follow
      r3.sides = sides
      let rest = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, r3: r3)
      let open = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, r3: r3)
      #expect(rest.left == open.left && rest.right == open.right)                      // D1: pas nieruchomy
      let a = g.wingAnchors(left: g.wingWidth(rest.leftWing), right: g.wingWidth(rest.rightWing))
      #expect(a.left.maxX <= g.notch.minX && a.right.minX >= g.notch.maxX)
      for f in WidgetBandLayout.frames(rest.left, in: a.left, leading: false) + WidgetBandLayout.frames(rest.right, in: a.right, leading: true) {
        #expect(f.maxX <= g.notch.minX || f.minX >= g.notch.maxX)
      }
      let followSide = sides.followOnLeft ? rest.left : rest.right
      let dotsSide = sides.followOnLeft ? rest.right : rest.left
      let rows = followSide.compactMap { i -> (Bool, [WidgetFollowLine])? in
        if case let .followRows(l, mir) = i { return (mir, l) }
        return nil
      }
      #expect(rows.count == 1 && rows.first?.0 == !sides.followOnLeft && rows.first?.1.count == 3)
      // Po prawej wiersze stoją przy wcięciu (pierwszy element), po lewej — ostatni.
      if sides.followOnLeft {
        if case .followRows = followSide.last {} else { Issue.record("wiersze przy wcięciu (lewa)") }
      } else {
        if case .followRows = followSide.first {} else { Issue.record("wiersze przy wcięciu (prawa)") }
      }
      // Kolejność czytania kropek taka sama w obu układach; śledzony tab = luka.
      #expect(dotsSide.count == 4 && dotsSide[1] == .gap(tabId: "tab:t_aaaaaaa1"))
      if case let .tab(id, _, _, _) = dotsSide[0] { #expect(id == "tab:main") } else { Issue.record("pierwsza kropka") }
      #expect(rest.sides == sides && rest.follow != nil)
    }
  }

  /// Strefy przeciągania liczone ze stron (`followSide`), nie z „lewo/prawo”.
  @Test func strefyPrzeciaganiaWObuUkladach() {
    let notch = CGRect(x: 918, y: 1291, width: 220, height: 38)
    for sides in WidgetSides.allCases {
      let followX: CGFloat = sides.followOnLeft ? 800 : 1300
      let dotsX: CGFloat = sides.followOnLeft ? 1300 : 800
      var d = WidgetTabDrag(tabId: "tab:a", source: .dots, start: CGPoint(x: dotsX, y: 1310))
      #expect(d.release(at: CGPoint(x: followX, y: 1310), notch: notch, followSide: sides.followZone) == .focus("tab:a"))
      d = WidgetTabDrag(tabId: "tab:a", source: .dots, start: CGPoint(x: dotsX, y: 1310))
      #expect(d.release(at: CGPoint(x: 1000, y: 1310), notch: notch, followSide: sides.followZone) == .cancel)
      d = WidgetTabDrag(tabId: "tab:a", source: .dots, start: CGPoint(x: dotsX, y: 1310))
      #expect(d.release(at: CGPoint(x: dotsX + 20, y: 1310), notch: notch, followSide: sides.followZone) == .cancel)
      var u = WidgetTabDrag(tabId: "p:1", source: .follow, start: CGPoint(x: followX, y: 1310))
      #expect(u.release(at: CGPoint(x: dotsX, y: 1310), notch: notch, followSide: sides.followZone) == .unfocus("p:1"))
      u = WidgetTabDrag(tabId: "p:1", source: .follow, start: CGPoint(x: followX, y: 1310))
      #expect(u.release(at: CGPoint(x: followX + 3, y: 1310), notch: notch, followSide: sides.followZone) == .click("p:1"))
    }
    // R3 bez zmian (domyślne `followSide = .left`).
    var r = WidgetTabDrag(tabId: "t", source: .right, start: CGPoint(x: 1300, y: 0))
    #expect(r.release(at: CGPoint(x: 800, y: 0), notch: notch) == .focus("t"))
  }

  @Test func lukaPoSledzonejGrupieIPrzeciaganej() {
    let g = WidgetGroupsState(source: .projects, items: [
      WidgetGroup(id: "proj:a", kind: .project, name: "A", state: .working),
      WidgetGroup(id: "proj:b", kind: .project, name: "B", state: .idle, followed: true),
      WidgetGroup(id: "rest", kind: .rest, name: "More", state: .needs),
    ])
    let f = WidgetFollowState(items: [WidgetFollowItem(key: "proj:b", kind: .group, id: "proj:b")])
    #expect(WidgetGroupDots.items(g, follow: f, dragging: nil)
            == [.tab(id: "proj:a", name: "A", hue: .cu, dimmed: false), .gap(tabId: "proj:b"),
                .tab(id: "rest", name: "More", hue: .amber, dimmed: false)])
    #expect(WidgetGroupDots.items(g, follow: WidgetFollowState(), dragging: "proj:a").first == .gap(tabId: "proj:a"))
    // „Reszta” nigdy nie zostawia luki i nie da się jej śledzić.
    #expect(WidgetDotTarget.followId(dotId: "rest", groups: g) == nil)
    #expect(WidgetDotTarget.followId(dotId: "proj:a", groups: g) == "proj:a")
    #expect(WidgetDotTarget.followId(dotId: "main", groups: nil) == "tab:main")
    #expect(WidgetDotTarget.resolve(dotId: "proj:a", groups: g) == .group("proj:a"))
    #expect(WidgetDotTarget.resolve(dotId: "rest", groups: g) == .none)
    let t = WidgetGroupsState(source: .obsidianTabs, items: [WidgetGroup(id: "tab:main", kind: .tab)])
    #expect(WidgetDotTarget.resolve(dotId: "tab:main", groups: t) == .tab("main"))
  }

  @Test func nadpisaniaOptymistyczne() {
    var o = WidgetFollowOverrides()
    o.set("p:1", WidgetFollowOverride(on: true, atMs: 0, kind: .agent, name: "Deck"))
    o.set("tab:a", WidgetFollowOverride(on: false, atMs: 100, kind: .group))
    let base = WidgetFollowState(items: [WidgetFollowItem(key: "tab:a", kind: .group, id: "tab:a", at: 1)])
    let v = o.apply(to: base, daemonNow: 9)
    #expect(v?.items.map(\.id) == ["p:1"] && v?.items.first?.key == "agent:p:1")
    #expect(o.expired(nowMs: 3_999).isEmpty && o.expired(nowMs: 4_000) == ["p:1"])
    let settled = o.settle(with: WidgetFollowState(items: [WidgetFollowItem(key: "agent:s1", kind: .agent, id: "p:1")]))
    #expect(settled == ["p:1", "tab:a"])
    #expect(o.isEmpty)
    #expect(WidgetFollowOverrides().apply(to: nil, daemonNow: 0) == nil)               // stary demon
  }

  /// §9 odp. 1 → B: przerywa tylko śledzone (wprost albo przez grupę) i superagent; workflow nieśledzonego — nie.
  @Test func przerywaTylkoSledzone() {
    var s = AgentsSnapshot(now: 1, agents: [
      WidgetAgent(id: "a", name: "A", group: "done"), WidgetAgent(id: "b", name: "B", group: "done"),
      WidgetAgent(id: "c", name: "C", group: "done"), WidgetAgent(id: "d", name: "D", group: "done"),
    ])
    s.agents[2].followedVia = "tab:x"
    s.mine = WidgetMine(visible: ["a", "b", "c", "d"])
    s.follow = WidgetFollowState(items: [WidgetFollowItem(key: "agent:sa", kind: .agent, id: "a"),
                                         WidgetFollowItem(key: "tab:x", kind: .group, id: "tab:x")])
    let m = WidgetModel(snapshot: s)
    var wf = WidgetWorkflowMemory()
    var withWf = m
    withWf.rows["b"]?.workflow = WidgetWorkflow(total: 2, done: 1)
    wf.observe(withWf, nowMs: 0)
    let alarm: (String) -> WidgetAlarmItem = { WidgetAlarmItem(agentId: $0, kind: "done", at: 1, tone: .ok, name: $0, remark: nil) }
    var sup = alarm("d")
    sup.source = "superagent"
    let out = WidgetInterrupt.filter([alarm("a"), alarm("b"), alarm("c"), sup], model: m, workflows: wf)
    #expect(out.map(\.agentId) == ["a", "c", "d"])
  }
}

@Suite struct FollowChipyTests {
  private func model(projects n: Int, waiting: Int? = nil) -> WidgetModel {
    var s = AgentsSnapshot(now: 1)
    for i in 0..<n {
      var a = WidgetAgent(id: "r\(i)", name: "R\(i)", group: i == waiting ? "needs" : (i % 2 == 0 ? "working" : "idle"))
      a.project = WidgetProjectRef(id: "p\(i)", label: "proj\(i)")
      s.agents.append(a)
    }
    s.mine = WidgetMine(visible: s.agents.map(\.id))
    return WidgetModel(snapshot: s)
  }

  @Test func ponizejDwochBezWiersza() {
    #expect(WidgetChips.make(model: model(projects: 0), active: nil) == nil)
    #expect(WidgetChips.make(model: model(projects: 1), active: nil) == nil)
    #expect(WidgetChips.make(model: model(projects: 2), active: nil)?.chips.count == 2)
    #expect(WidgetChips.make(model: WidgetModel.empty, active: nil) == nil)              // stary demon
  }

  @Test func siedemProjektowPiecIMore() {
    let r = try! #require(WidgetChips.make(model: model(projects: 7), active: nil, width: 2000))
    #expect(r.chips.count == 5 && r.more.count == 2 && r.active == nil && r.all.hue == nil)
    // Niebezczynne najpierw, potem alfabetycznie.
    #expect(r.chips.prefix(4).map(\.name) == ["proj0", "proj2", "proj4", "proj6"])
    // Wąska lista: mniej chipów, reszta pod „+N”, ale nigdy ponad 5.
    let narrow = try! #require(WidgetChips.make(model: model(projects: 7), active: nil, width: 396))
    #expect(narrow.chips.count <= 5 && narrow.chips.count + narrow.more.count == 7)
    let all: [WidgetChip] = [narrow.all] + narrow.chips + [WidgetChip(id: "more", name: WidgetChips.overflowTitle(narrow.more.count), hue: nil)]
    let w = all.map { WidgetChips.width($0) }.reduce(0, +) + WidgetChips.gap * CGFloat(narrow.chips.count + 1)
    #expect(w <= 396)
  }

  @Test func aktywnyZawszeWidoczny() {
    let r = try! #require(WidgetChips.make(model: model(projects: 7), active: "p5", width: 2000))
    #expect(r.chips.contains { $0.id == "p5" } && r.chips.count == 5 && r.active == "p5")
    #expect(!r.more.contains { $0.id == "p5" })
  }

  @Test func bursztynNaAllPrzyFiltrze() {
    var m = model(projects: 3)
    m.filter = WidgetFilterState(projectId: "p0", outsideWaiting: 1)
    #expect(WidgetChips.make(model: m, active: "p0")?.all.hue == .amber)
    #expect(WidgetChips.make(model: m, active: nil)?.all.hue == nil)
  }

  @Test func powrotDoAllPo60s() {
    var mem = WidgetFilterMemory()
    let m = model(projects: 3)
    var r = mem.observe(active: "p1", model: m, nowMs: 0)                                 // jest w danych
    #expect(!r)
    r = mem.observe(active: "gone", model: m, nowMs: 1_000)
    #expect(!r)
    r = mem.observe(active: "gone", model: m, nowMs: 60_999)
    #expect(!r)
    r = mem.observe(active: "gone", model: m, nowMs: 61_000)
    #expect(r)
    r = mem.observe(active: nil, model: m, nowMs: 70_000)
    #expect(!r && mem.absentSince == nil)
  }

  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func listaZFiltremZawezona() throws {
    let s = try followSnapshot("obsidian-tabs-filtered")
    let m = WidgetModel(snapshot: s)
    // MINIMAL-A §4.4: filtr działa w widoku „More” (lista i Recent zawężone, „Clear finished” z filtra).
    var r3 = WidgetR3Context()
    r3.filterProject = "p_1a2b3c4d"
    let l = try #require(WidgetLines.body(model: m, interaction: WidgetInteraction(mode: .more), link: .up, follow: s.follow,
                                          r3: r3, keepOpen: false).moreView)
    #expect(Set(l.rows.map(\.id)) == ["p:0:4", "p:0:1"] && l.recent.map(\.id) == ["c:5f0c1a2b-0000-4000-8000-000000000009"])
    #expect(l.tidyable == 1)
    // Bez dopasowanego filtra: lista z `mine` (filtr nie wycisza, `mine` nigdy nie jest filtrowane).
    let all = try #require(WidgetLines.body(model: m, interaction: WidgetInteraction(mode: .more), link: .up,
                                            follow: s.follow, r3: WidgetR3Context(), keepOpen: false).moreView)
    #expect(all.rows.count == s.mine?.visible.count)
    // Pinezka = śledzony wprost; linia śledzona przez grupę ma „via”; dzwonka nie ma.
    let deck = try #require(all.rows.first { $0.id == "p:0:1" })
    #expect(deck.pin == .on && deck.row?.follow == true && deck.row?.bell == false)
    let docs = try #require(all.rows.first { $0.id == "p:0:2" })
    #expect(docs.pin == .via("Backlog"))
    #expect(AgentsSnapshot.path(filter: "p_1a2b3c4d") == "/api/agents?monitor=1&filter=p_1a2b3c4d")
    #expect(AgentsSnapshot.path(filter: nil) == AgentsSnapshot.path)
  }
}

@Suite struct FollowUstawieniaIMenuTests {
  @Test func ustawieniaWersja2Do3BezUtratyPol() throws {
    let v2 = Data(#"{"version":2,"widgetEnabled":false,"readAloud":false,"readRemarks":true,"cloudVoice":false,"appMode":"device","soundsOn":true}"#.utf8)
    let s = WidgetSettings.decode(v2)
    #expect(!s.widgetEnabled && !s.readAloud && s.readRemarks && !s.cloudVoice && s.appMode == .device && s.soundsOn)
    #expect(s.sides == .default && s.filterProject == nil)                // układ domyślny
    var t = s
    t.sides = .dotsFollowing
    t.filterProject = "g_9e8d7c6b"
    let back = WidgetSettings.decode(t.encoded())
    #expect(back == t)
    let o = (try? JSONSerialization.jsonObject(with: t.encoded())) as? [String: Any]
    #expect(o?["version"] as? Int == 6 && o?["sides"] as? String == "dots-following" && o?["filterProject"] as? String == "g_9e8d7c6b")
    // Wybór zapisany w v6 przeżywa restart (także „Following · Dots”); ten sam plik oznaczony v5 albo v4 (poprzednie
    // bety zapisywały pole zawsze) dostaje układ domyślny.
    #expect(WidgetSettings.load(t.encoded()).sides == .dotsFollowing)
    t.sides = .followingDots
    #expect(WidgetSettings.load(t.encoded()).sides == .followingDots)
    var old = try #require((try? JSONSerialization.jsonObject(with: t.encoded())) as? [String: Any])
    for v in [4, 5] {
      old["version"] = v
      #expect(WidgetSettings.load(try JSONSerialization.data(withJSONObject: old)).sides == .default)
    }
    #expect(WidgetSettings.decode(Data(#"{"sides":"sideways","filterProject":7}"#.utf8)).sides == .default)
  }

  @Test func menuFollowing() {
    #expect(WidgetFollowCopy.menuTitle([]) == "Pinned agents: None")
    #expect(WidgetFollowCopy.menuTitle(["Deck", "Docs"]) == "Pinned agents: Deck, Docs")
    #expect(WidgetFollowCopy.menuTitle(["a", "b", "c"]) == "Pinned agents: 3")
    #expect(WidgetFollowCopy.menuLead == "Pinned agents can interrupt you")
    #expect(WidgetFollowCopy.unfollowAll == "Unpin All")
    #expect(WidgetFollowCopy.limitText == "5 agents pinned already. Unpin one first.")
    #expect(WidgetFollowCopy.failedText == "Couldn't change pins.")
    #expect(WidgetFollowCopy.goneText == "It's gone.")
    #expect(WidgetFollowCopy.via("Docs") == "Pinned via Docs")
    #expect(StatusMenuLayout.pinHint == "Pin agents in the notch to keep them on your list")
    var a = MenuAgents(mine: 2)
    a.followAvailable = true
    a.followNames = ["Deck", "Backlog"]
    a.followMenu = [MenuTab(id: "tab:t1", name: "Backlog", focused: true), MenuTab(id: "tab:t2", name: "Main", focused: false)]
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: a))
    #expect(e.contains(.following(title: "Pinned agents: Deck, Backlog", items: a.followMenu)))
    #expect(!e.contains { if case .focus = $0 { return true }; return false })
    #expect(WidgetFollowLines.menuTitle(id: "tab:t1", follow: WidgetFollowState(items: [WidgetFollowItem(key: "tab:t1", kind: .group, id: "tab:t1")])) == "Unpin")
    #expect(WidgetFollowLines.menuTitle(id: "tab:t2", follow: nil) == "Pin")
  }

  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func menuAgentsZFollow() throws {
    let a = MenuAgents.from(try followSnapshot("obsidian-tabs"))
    #expect(a.followAvailable && a.followNames == ["Deck", "Backlog", "Writing", "Invoices"] && a.bells == 4)
    // Grupy bieżącego źródła (bez „reszty”) z ✓ + śledzeni spoza nich.
    #expect(a.followMenu.map(\.name) == ["Main", "Backlog", "Widget", "Deck", "Writing", "Invoices"])
    #expect(a.followMenu.filter(\.focused).map(\.name) == ["Backlog", "Deck", "Writing", "Invoices"])
  }

  @Test func customizeTekstyICiala() throws {
    #expect(CustomizePane.dotsOptions(pluginConnected: false).map(\.enabled) == [true, false, true, true])
    #expect(CustomizePane.dotsOptions(pluginConnected: true).map(\.label) == ["Auto", "Obsidian tabs", "Projects", "Agents"])
    #expect(CustomizePane.now(.obsidianTabs) == "Now: Obsidian tabs")
    #expect(CustomizePane.layoutOptions.map(\.label) == ["Dots · Following", "Following · Dots"])   // domyślny pierwszy
    #expect(WidgetFollowCopy.count(3) == "3 pinned.")
    #expect(CustomizePane.folders(1) == "1 folder" && CustomizePane.folders(2) == "2 folders")
    let d = CustomizeProjectDraft(name: " Telemetry ", folders: ["/HOME/a", "/HOME/b"])
    #expect(d.canSave && !CustomizeProjectDraft(name: "x").canSave)
    let body = try #require(JSONSerialization.jsonObject(with: CustomizePane.createBody(d)) as? [String: Any])
    #expect(body["name"] as? String == "Telemetry" && (body["paths"] as? [String])?.count == 2 && body["cwd"] as? String == "/HOME/a")
    #expect(CustomizePane.updateBody(d) == nil)
    #expect(String(decoding: CustomizePane.dotsPatch(.projects), as: UTF8.self) == #"{"dotsSource":"projects"}"#)
    #expect(CustomizePane.errorText(status: 400, body: Data(#"{"ok":false,"error":"bad-path","reason":"missing"}"#.utf8))
            .hasPrefix("One of the folders"))
    let more = CustomizePane.adding(["/HOME/a", "/HOME/c"], to: d)
    #expect(more.folders == ["/HOME/a", "/HOME/b", "/HOME/c"])
    #expect(SettingsSection.allCases.first { $0.title == "Customize" } == .customize)
  }

  @Test func trasyIOdpowiedzi() {
    let o = { (s: Int?, b: String) in WidgetCommands.outcome(status: s, body: Data(b.utf8), path: WidgetCommands.followPath) }
    #expect(o(200, #"{"ok":true,"key":"tab:a","on":true,"items":[]}"#) == .ok)
    #expect(o(409, #"{"ok":false,"error":"limit"}"#) == .refused("5 agents pinned already. Unpin one first."))
    #expect(o(409, #"{"ok":false,"error":"not-followable"}"#) == .refused("Couldn't change pins."))
    #expect(o(404, #"{"ok":false,"error":"unknown"}"#) == .refused("It's gone."))
    #expect(o(404, "") == .unsupported && o(501, "") == .unsupported && o(nil, "") == .unreachable)
    #expect(WidgetCommands.outcome(status: 404, body: Data(#"{"ok":false,"error":"unknown-group"}"#.utf8),
                                   path: WidgetCommands.focusGroupPath) == .refused("It's gone."))
    #expect(String(decoding: WidgetCommands.followBody(id: "p:0:4", on: true), as: UTF8.self) == #"{"id":"p:0:4","on":true}"#)
    #expect(String(decoding: WidgetCommands.tidyBody(projectId: "p_1"), as: UTF8.self) == #"{"projectId":"p_1","scope":"finished"}"#)
    #expect(String(decoding: WidgetCommands.tidyBody(), as: UTF8.self) == #"{"scope":"finished"}"#)
  }

  /// §2.5 „Znikają z UI”: stałe teksty w `Sources/` nie zawierają starych słów o agentach (identyfikatory kodu zostają;
  /// pliki `*.generated.swift` to listy identyfikatorów z kodu, nie teksty interfejsu).
  @Test func slowaKtoreZnikaja() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
    // Przypinanie mówi „Pinned agents” / „Unpin All” (menu paska i Ustawienia); dawne „Unfollow All” nie wraca.
    let banned = ["Unfollow All", "What you follow can interrupt you", "Bell on", "Bell off", "Bells", "Focus", "Unfocus",
                  "Clear Focus", "Focus: Off", "Focused tabs can interrupt you"]
    let literal = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
    var hits: [String] = []
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasSuffix(".generated.swift") } ?? []
    #expect(files.count > 100)
    for f in files {
      let text = try String(contentsOf: f, encoding: .utf8)
      for line in text.components(separatedBy: "\n") {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") || code.hasPrefix("///") { continue }
        let ns = line as NSString
        for m in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
          let s = ns.substring(with: m.range(at: 1))
          for w in banned where s.range(of: "\\b\(NSRegularExpression.escapedPattern(for: w))\\b", options: .regularExpression) != nil {
            hits.append("\(f.lastPathComponent): \(s)")
          }
        }
      }
    }
    #expect(hits.isEmpty, "\(hits)")
  }
}
