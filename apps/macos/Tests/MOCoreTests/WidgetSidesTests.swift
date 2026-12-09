// WidgetSidesTests: układ domyślny „Dots · Following”, migracja pliku ustawień do v6 (wybór stron tylko jawny), lustro obu
// układów (te same elementy i szerokości po przeciwnych stronach kamery) w ścieżce FOLLOW (ze stosem workflowów
// i znakiem końca) i w ścieżce przewodnika (linie skupienia), geometria skorupy symetryczna względem osi kamery, etykiety pod
// pasem po właściwej stronie. Dane demo: Deck, Docs; przebiegi build, review.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func run(_ id: String, _ name: String, running: Bool = true, phase: Int = 1, phases: Int = 3,
                 at: Double = now - 10_000) -> WidgetWorkflow {
  let ph = (1...phases).map { i -> WidgetWorkflowPhase in
    if running { return i < phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0)
                 : WidgetWorkflowPhase(total: 2, done: 0, running: i == phase ? 1 : 0) }
    return i <= phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0) : WidgetWorkflowPhase(total: 2, done: 0, running: 0)
  }
  return WidgetWorkflow(total: 2 * phases, done: 2 * (phase - 1), phases: ph, id: id,
                        state: running ? .running : .done, outcome: running ? nil : .completed,
                        endedAt: running ? nil : at, name: name, startedAt: now - 600_000, updatedAt: at)
}

private func agent(_ id: String, _ name: String, _ runs: [WidgetWorkflow]) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name, group: "working", detailKind: "doing", detailText: "Working",
                      workflow: runs.first { $0.isRunning } ?? runs.first, elapsedMs: 300_000, lastActive: now - 60_000,
                      inPlugin: true)
  a.workflowRuns = runs
  return a
}

private func end(_ r: WidgetWorkflow, row: String) -> WidgetWorkflowEnd {
  WidgetWorkflowEnd(id: r.id ?? "", rowId: row, name: r.name, outcome: .completed, startedAt: now - 600_000,
                    endedAt: r.endedAt ?? now, phasesDone: r.phases.count, phasesTotal: r.phases.count,
                    agentsDone: 6, agentsTotal: 6, seenAt: nil)
}

private func model(_ rows: [WidgetAgent], ends: [WidgetWorkflowEnd] = []) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  var m = WidgetModel(snapshot: s)
  m.workflowEnds = ends
  return m
}

private func follow(_ m: WidgetModel, _ ids: [String]) -> WidgetFollowState {
  WidgetFollowState(items: ids.enumerated().map { i, id in
    WidgetFollowItem(key: "agent:s\(id)", kind: .agent, id: id, name: m.rows[id]?.name ?? "", at: Double(i),
                     state: .working, urgentId: id, agents: [id],
                     progress: WidgetFollowProgress(kind: .workflow, label: "1/3", fraction: 0.2))
  })
}

private func band(_ m: WidgetModel, _ ids: [String], _ sides: WidgetSides, reason: WidgetExpandReason? = nil,
                  interaction: WidgetInteraction = WidgetInteraction()) -> WidgetViewState {
  var r3 = WidgetR3Context()
  r3.follow = follow(m, ids)
  r3.sides = sides
  return WidgetViewState.make(model: m, reason: reason, flow: AlarmFlow(), link: .up, interaction: interaction, r3: r3)
}

/// Ekran 16″: 2056×1329, wcięcie x 918…1138 (środek 1028), pas 38 pt.
private let g = NotchGeometry(screen: NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38)))!

/// Sprawdza lustro dwóch stanów: kropki identyczne po przeciwnych stronach, strona śledzonych odwrócona, szerokości
/// zamienione, skorupa (spoczynek, zwykłe i szerokie rozwinięcie) symetryczna względem osi kamery.
private func expectMirror(_ a: WidgetViewState, _ b: WidgetViewState, _ ctx: String,
                          sourceLocation: SourceLocation = #_sourceLocation) {
  // a = „Dots · Following”, b = „Following · Dots”.
  #expect(a.left == b.right, "\(ctx): kropki", sourceLocation: sourceLocation)
  #expect(a.right == WidgetFollowWing.mirrored(b.left), "\(ctx): strona śledzonych", sourceLocation: sourceLocation)
  #expect(a.leftWing == b.rightWing && a.rightWing == b.leftWing, "\(ctx): szerokości", sourceLocation: sourceLocation)
  let (al, ar) = (g.wingWidth(a.leftWing), g.wingWidth(a.rightWing))
  let (bl, br) = (g.wingWidth(b.leftWing), g.wingWidth(b.rightWing))
  let ra = g.restingShell(left: al, right: ar), rb = g.restingShell(left: bl, right: br)
  #expect(abs((g.notch.midX - ra.minX) - (rb.maxX - g.notch.midX)) < 0.01, "\(ctx): spoczynek", sourceLocation: sourceLocation)
  #expect(abs((ra.maxX - g.notch.midX) - (g.notch.midX - rb.minX)) < 0.01, "\(ctx): spoczynek", sourceLocation: sourceLocation)
  let ha = g.expandedHalves(left: al, right: ar), hb = g.expandedHalves(left: bl, right: br)
  #expect(ha.left == hb.right && ha.right == hb.left, "\(ctx): rozwinięcie", sourceLocation: sourceLocation)
  // Nic pod kamerą.
  let an = g.wingAnchors(left: al, right: ar)
  #expect(an.left.maxX <= g.notch.minX && an.right.minX >= g.notch.maxX, sourceLocation: sourceLocation)
}

@Suite("Strony pasa · układ domyślny i ustawienie")
struct StronyUstawieniaTests {
  @Test func domyslnieKropkiZLewejSledzoneZPrawej() {
    #expect(WidgetSides.default == .dotsFollowing)
    #expect(!WidgetSides.default.followOnLeft && WidgetSides.default.followSide == .right
            && WidgetSides.default.dotsSide == .left && WidgetSides.default.followZone == .right
            && WidgetSides.default.dotsZone == .left)
    #expect(WidgetR3Context().sides == .dotsFollowing && WidgetViewState.empty.sides == .dotsFollowing)
    #expect(WidgetSettings.defaults.sides == .dotsFollowing && CustomizePaneState().sides == .dotsFollowing)
    #expect(WidgetSettings.defaults.sidesChoice == nil)
    // Settings › Customize › Layout: domyślny segment pierwszy.
    #expect(CustomizePane.layoutOptions.first?.id == "dots-following")
    #expect(WidgetSides.followingDots.followSide == .left && WidgetSides.followingDots.dotsSide == .right)
  }

  /// v3–v5 zapisywały `sides` zawsze — z takiego pliku nie da się odróżnić wyboru od dawnej domyślnej, więc układ
  /// domyślny; od v6 pole jest tylko jawnym wyborem i zostaje w obie strony. Pozostałe pola bez zmian.
  @Test func migracjaDoV6() throws {
    func file(_ v: Int, _ sides: String) -> Data {
      Data(#"{"version":\#(v),"widgetEnabled":false,"soundsOn":true,"sides":"\#(sides)","filterProject":"g_1"}"#.utf8)
    }
    let v3 = WidgetSettings.load(file(3, "following-dots"))
    #expect(v3.sides == .default && !v3.widgetEnabled && v3.soundsOn && v3.filterProject == "g_1")
    #expect(WidgetSettings.load(file(3, "dots-following")).sides == .default)
    // Plik v4 (zapisany przez poprzednią betę) niesie dawną domyślną: aktualizacja daje nowy układ.
    let v4 = WidgetSettings.load(file(4, "dots-following"))
    #expect(v4.sides == .default && !v4.widgetEnabled && v4.soundsOn && v4.filterProject == "g_1")
    #expect(WidgetSettings.load(file(4, "following-dots")).sides == .default)
    // Plik v5 (bety 1.1.0) zapisywał dawną domyślną „following-dots” przy każdej zmianie: aktualizacja daje nowy układ.
    let v5 = WidgetSettings.load(file(5, "following-dots"))
    #expect(v5.sides == .dotsFollowing && v5.sidesChoice == nil && !v5.widgetEnabled && v5.filterProject == "g_1")
    #expect(WidgetSettings.load(file(5, "dots-following")).sides == .default)
    // Od v6 jawny wybór zostaje w obie strony.
    #expect(WidgetSettings.load(file(6, "following-dots")).sides == .followingDots)
    #expect(WidgetSettings.load(file(6, "dots-following")).sides == .dotsFollowing)
    #expect(WidgetSettings.load(file(6, "dots-following")).sidesChoice == .dotsFollowing)
    // Świeża instalacja: brak pliku albo brak pola `sides` = kropki po lewej, śledzone po prawej.
    #expect(WidgetSettings.load(nil).sides == .dotsFollowing)
    #expect(WidgetSettings.load(Data(#"{"version":6,"soundsOn":true}"#.utf8)).sides == .dotsFollowing)
    #expect(WidgetSettings.load(Data(#"{"version":5,"soundsOn":true}"#.utf8)).sides == .dotsFollowing)
    #expect(WidgetSettings.load(nil) == .defaults)
    #expect(WidgetSettings.load(Data("nie json".utf8)) == .defaults)

    // Plik: v4 → odczyt nowego układu; zmiana innego pola nie zapisuje stron; wybór w ustawieniach zapisuje jawną
    // wartość (także równą domyślnej) i przeżywa restart, w obie strony.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-strony-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let p = dir.appendingPathComponent(WidgetSettings.fileName).path
    try file(4, "dots-following").write(to: URL(fileURLWithPath: p))
    let a = WidgetSettingsStore(path: p)
    #expect(a.value.sides == .default)
    func saved() throws -> [String: Any] {
      try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: p))) as? [String: Any])
    }
    #expect(a.update { $0.soundsOn = false })
    #expect(try saved()["version"] as? Int == 6 && saved()["sides"] == nil)
    #expect(a.update { $0.sides = .dotsFollowing })
    #expect(WidgetSettingsStore(path: p).value.sidesChoice == .dotsFollowing)
    #expect(try saved()["version"] as? Int == 6 && saved()["sides"] as? String == "dots-following")
    #expect(a.update { $0.sides = .followingDots })
    #expect(WidgetSettingsStore(path: p).value.sides == .followingDots)
    #expect(try saved()["sides"] as? String == "following-dots")
  }
}

@Suite("Strony pasa · lustro pasa")
struct StronyLustroTests {
  /// Śledzony agent z workflowem w toku: domyślnie po prawej, wiersz przy kamerze, lustrzany; kropki po lewej.
  @Test func sledzonyZPrawej() {
    let m = model([agent("p:1", "Deck", [run("wf_b", "build")]), agent("p:2", "Docs", [])])
    let a = band(m, ["p:1"], .dotsFollowing)
    #expect(a.sides == .dotsFollowing && a.leftKind == .focus)
    guard case let .followRows(l, mirrored) = a.right.first else { Issue.record("wiersz przy kamerze"); return }
    #expect(mirrored && l.first?.label == "1/3")
    #expect(!a.left.isEmpty && !a.left.contains { if case .followRows = $0 { return true }; return false })
    expectMirror(a, band(m, ["p:1"], .followingDots), "workflow w toku")
    // pas identyczny w spoczynku i po rozwinięciu w obu układach.
    let open = band(m, ["p:1"], .dotsFollowing, reason: .hover)
    #expect(open.left == a.left && open.right == a.right)
  }

  /// Świeża instalacja (brak pliku ustawień): strony z `WidgetSettings.load(nil)` do stanu widoku — kropki agentów po
  /// lewej kamery, przypięty agent z postępem po prawej, w spoczynku i po najechaniu.
  @Test func swiezaInstalacjaKropkiZLewejPrzypietyZPrawej() {
    let m = model([agent("p:1", "Deck", [run("wf_b", "build")]), agent("p:2", "Docs", [])])
    for reason in [nil, WidgetExpandReason.hover] {
      var r3 = WidgetR3Context()
      r3.follow = follow(m, ["p:1"])
      r3.sides = WidgetSettings.load(nil).sides
      let st = WidgetViewState.make(model: m, reason: reason, flow: AlarmFlow(), link: .up, r3: r3)
      #expect(st.sides == .dotsFollowing)
      #expect(st.right.contains { if case .followRows = $0 { return true }; return false })
      #expect(!st.left.contains { if case .followRows = $0 { return true }; return false })
      #expect(st.left.contains { if case .dot = $0 { return true }; return false })
    }
  }

  /// Kilka workflowów — odcinki po prawej, lustrzanie; dawny układ ma lustro tych samych odcinków.
  @Test func stosWorkflowowZPrawej() {
    let rv = run("wf_r", "review", running: false, phase: 3, at: now - 5_000)
    let m = model([agent("p:1", "Deck", [run("wf_b", "build"), run("wf_d", "deploy-check", phase: 2), rv])],
                  ends: [end(rv, row: "p:1")])
    let a = band(m, ["p:1"], .dotsFollowing)
    guard case let .followRows(l, true) = a.right.first else { Issue.record("stos przy kamerze"); return }
    #expect(l.count == 1 && l[0].segments?.map(\.state).contains(.done) == true)   // koniec w odcinkach
    guard case let .followRows(ll, false) = band(m, ["p:1"], .followingDots).left.last else {
      Issue.record("odcinki przy kamerze w dawnym układzie"); return
    }
    #expect(ll == l)
    expectMirror(a, band(m, ["p:1"], .followingDots), "stos")
  }

  /// Znak końca „✓ 3/3” (jeden przebieg) stoi przy kamerze po prawej; śledzony jako mała kropka na zewnątrz.
  @Test func koniecWorkflowuZPrawej() {
    let done = run("wf_r", "review", running: false, phase: 3, at: now - 5_000)
    let m = model([agent("p:1", "Deck", [done])], ends: [end(done, row: "p:1")])
    let a = band(m, ["p:1"], .dotsFollowing)
    #expect(a.leftKind == .workflowEnd)
    guard case let .endMark(id, hue, label, seen) = a.right.first else { Issue.record("znak przy kamerze"); return }
    #expect(id == "wf_r" && hue == .green && label == "3/3" && !seen)
    if case .loser = a.right.last {} else { Issue.record("przegrany na zewnątrz (prawy koniec)") }
    expectMirror(a, band(m, ["p:1"], .followingDots), "koniec")
  }

  /// Etykieta pod stroną śledzonych po najechaniu: po prawej; po rozwinięciu brak etykiet.
  @Test func etykietaPodSkrzydlem() {
    let m = model([agent("p:1", "Deck", [run("wf_b", "build")])])
    var i = WidgetInteraction()
    i.wingHover = WidgetWingHover(target: .follow("p:1"), x: 640)
    let a = band(m, ["p:1"], .dotsFollowing, interaction: i)
    #expect(a.tabHover?.side == .right && a.tabHover?.x == 640 && a.tabHover?.tabId == "wing")
    #expect(band(m, ["p:1"], .followingDots, interaction: i).tabHover?.side == .left)
    #expect(band(m, ["p:1"], .dotsFollowing, reason: .hover, interaction: i).tabHover == nil)
  }

  /// Ścieżka przewodnika (demon bez `follow`): linie skupienia po prawej, kropki tabów po lewej, nazwa pod kropką
  /// po lewej; lustro dawnego układu.
  @Test func r3PrzewodnikLustro() {
    let f = GuideDemo.frame(scene: .focus, elapsedMs: 2_200)
    let m = WidgetModel(snapshot: f.snapshot).applying(pins: f.interaction.pinOverrides, snapshot: f.snapshot)
    func st(_ sides: WidgetSides, hover: String? = nil) -> WidgetViewState {
      var r3 = WidgetR3Context(focus: f.focus ?? m.focusMode, petActive: f.petActive)
      r3.sides = sides
      var i = f.interaction
      i.tabHover = hover
      return WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    }
    let a = st(.dotsFollowing), b = st(.followingDots)
    #expect(a.right.contains { if case .focusLines = $0 { return true }; return false })
    #expect(a.left.contains { if case .tab = $0 { return true }; if case .gap = $0 { return true }; return false })
    expectMirror(a, b, "przewodnik")
    let h = st(.dotsFollowing, hover: "t2")
    #expect(h.tabHover?.side == .left && h.tabHover?.tabId == "t2")
    #expect(st(.followingDots, hover: "t2").tabHover?.side == .right)
  }

  /// Starszy demon bez `mine` nie zna stron: dawny pas bez zmian, `sides` mówi kontrolerowi o kropkach po prawej.
  @Test func staryDemonBezZmian() {
    var s = AgentsSnapshot(now: now, agents: [agent("p:1", "Deck", [run("wf_b", "build")])])
    s.mine = nil
    let st = WidgetViewState.make(model: WidgetModel(snapshot: s), reason: nil, flow: AlarmFlow(), link: .up)
    #expect(st.sides == .followingDots && !st.mine)
  }
}
