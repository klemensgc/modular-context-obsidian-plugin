// WidgetEntryGateTests (TEMPO: szybsze pokazywanie i chowanie, wariant „Bardzo szybko”): najechanie bez opóźnienia, a przypadkowe otwarcia
// przy pasku menu odsiewa kształt ruchu przed wejściem w skorupę, nie czas:
//   · wejście od dołu zwykłym tempem → od razu;
//   · bez fizycznego ruchu (zmiana ramki pod stojącym kursorem, PR #1) → czeka na ruch;
//   · z boku po pasku menu albo w pełnym pędzie → czeka na zwolnienie albo postój `dwellMs`;
//   · rozwinięty widget bierze każdy ruch od razu;
//   · strażnik źródła: panel przepuszcza wejście skorupy przez bramkę, a kontroler podaje jej stan i pas.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

// Ekran 1512×982 pt (y w górę), skorupa w spoczynku: wcięcie 656…856 z małymi skrzydłami, pas 38 pt.
private let top: CGFloat = 982
private let shell = CGRect(x: 620, y: top - 38, width: 272, height: 38)
private let strip: CGFloat = 38

/// Bramka po przejechaniu kursora przez punkty (co `dt` ms, od chwili 1000).
private func przejazd(_ pts: [CGPoint], dt: Int) -> (WidgetEntryGate, Int) {
  var g = WidgetEntryGate()
  var now = 1_000
  for (i, p) in pts.enumerated() {
    if i > 0 { now += dt }
    g.sample(p, now: now)
  }
  return (g, now)
}

@Suite struct WidgetEntryGateTests {
  @Test func odDoluZwyklymTempemOtwieraOdRazu() {
    // 3 pt w górę co 8 ms ≈ 375 pt/s, wejście w pas od dołu.
    let pts = (0..<6).map { CGPoint(x: 750, y: top - 50 + CGFloat($0) * 3) }
    let (g0, now) = przejazd(pts, dt: 8)
    var g = g0
    #expect(shell.contains(pts.last!) && !shell.contains(pts[0]))
    #expect((g.speed ?? 0) < WidgetEntryGate.fastSpeed)
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: now); #expect(r == .open) }
    #expect(g.hold == .none && g.dwellDeadline == nil)
  }

  @Test func bezRuchuCzekaNaRuch() {
    // Kursor stoi w miejscu, które skorupa właśnie objęła (szersze skrzydło, koniec zwijania): uzgodnienie po zmianie
    // ramki zgłasza wejście bez ruchu.
    var g = WidgetEntryGate()
    let p = CGPoint(x: 630, y: top - 10)
    g.sample(p, now: 1_000)
    do { let r = g.sample(p, now: 5_000); #expect(r == false) }                    // ten sam punkt: brak ruchu
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: 5_000); #expect(r == .hold) }
    #expect(g.hold == .still && g.dwellDeadline == nil)          // stojący kursor nie otwiera po czasie
    do { let r = g.dwell(now: 60_000); #expect(!r) }
    // Pierwszy prawdziwy ruch w skorupie, wolny: otwiera.
    g.sample(CGPoint(x: 632, y: top - 11), now: 60_100)
    do { let r = g.reconsider(inside: true, shell: shell, strip: strip, expanded: false, now: 60_100); #expect(r) }
    #expect(g.hold == .none)
  }

  @Test func bezRuchuNawetGdyRozwiniety() {
    // Alarm rozwija skorupę pod stojącym kursorem: to nie jest najechanie (po alarmie widget wraca do spoczynku).
    var g = WidgetEntryGate()
    g.sample(CGPoint(x: 700, y: top - 100), now: 1_000)
    do { let r = g.enter(shell: shell, strip: strip, expanded: true, now: 4_000); #expect(r == .hold) }
    g.sample(CGPoint(x: 703, y: top - 100), now: 4_050)
    do { let r = g.reconsider(inside: true, shell: shell, strip: strip, expanded: true, now: 4_050); #expect(r) }
  }

  @Test func zBokuPoPaskuMenuCzekaNaPostoj() {
    // Kursor jedzie po pasku menu (górne 38 pt) z lewej w stronę wcięcia: wejście „w przelocie”.
    let pts = (0..<8).map { CGPoint(x: 555 + CGFloat($0) * 10, y: top - 12) }   // 10 pt / 16 ms ≈ 625 pt/s
    var (g, now) = przejazd(pts, dt: 16)
    #expect(shell.contains(pts.last!))
    #expect((g.speed ?? 0) < WidgetEntryGate.fastSpeed)          // nie pęd, tylko kierunek: z boku po pasku
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: now); #expect(r == .hold) }
    #expect(g.hold == .transit && g.dwellDeadline == now + WidgetEntryGate.dwellMs)
    // Jedzie dalej tym samym tempem: nadal czeka, termin postoju idzie za ruchem.
    now += 16
    g.sample(CGPoint(x: 640, y: top - 12), now: now)
    do { let r = g.reconsider(inside: true, shell: shell, strip: strip, expanded: false, now: now); #expect(!r) }
    #expect(g.dwellDeadline == now + WidgetEntryGate.dwellMs)
    do { let r = g.dwell(now: now + WidgetEntryGate.dwellMs - 1); #expect(!r) }
    // Stanął nad skorupą: po `dwellMs` otwiera.
    do { let r = g.dwell(now: now + WidgetEntryGate.dwellMs); #expect(r) }
    #expect(g.hold == .none)
  }

  @Test func zBokuPrzejazdNaWylotNieOtwiera() {
    let pts = (0..<8).map { CGPoint(x: 555 + CGFloat($0) * 10, y: top - 12) }
    var (g, now) = przejazd(pts, dt: 16)
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: now); #expect(r == .hold) }
    // Wyjeżdża na prawo, za skorupę (pozycja menu po drugiej stronie wcięcia).
    now += 16
    g.sample(CGPoint(x: 900, y: top - 12), now: now)
    do { let r = g.reconsider(inside: false, shell: shell, strip: strip, expanded: false, now: now); #expect(!r) }
    #expect(g.hold == .none && g.dwellDeadline == nil)
    do { let d = g.dwell(now: now + 1_000); #expect(!d) }
  }

  @Test func zBokuHamowanieOtwieraPrzedPostojem() {
    let pts = (0..<8).map { CGPoint(x: 555 + CGFloat($0) * 10, y: top - 12) }
    var (g, now) = przejazd(pts, dt: 16)
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: now); #expect(r == .hold) }
    now += 16
    g.sample(CGPoint(x: 628, y: top - 13), now: now)                     // 3 pt / 16 ms ≈ 200 pt/s
    #expect((g.speed ?? .infinity) <= WidgetEntryGate.slowSpeed)
    do { let r = g.reconsider(inside: true, shell: shell, strip: strip, expanded: false, now: now); #expect(r) }
  }

  @Test func wPelnymPedzieCzekaNaZatrzymanie() {
    // Po skosie w górę, 40 pt / 16 ms = 2500 pt/s — ruch do pozycji menu obok wcięcia, przecina skrzydło od dołu.
    let pts = (0..<5).map { CGPoint(x: 700 - CGFloat($0) * 20, y: top - 150 + CGFloat($0) * 35) }
    let (g0, now) = przejazd(pts, dt: 16)
    var g = g0
    #expect(shell.contains(pts.last!) && !shell.contains(pts[3]))
    #expect((g.speed ?? 0) > WidgetEntryGate.fastSpeed)
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: now); #expect(r == .hold) }
    #expect(g.hold == .transit)
    // Kursor dobija do górnej krawędzi ekranu i staje (zamierzony rzut w wcięcie): otwiera po postoju.
    do { let r = g.dwell(now: now + WidgetEntryGate.dwellMs); #expect(r) }
  }

  @Test func rozwinietyBierzeKazdyRuch() {
    // Rozwinięty (alarm, karta, kłódka): wejście z boku albo w pędzie i tak otwiera (kursor „w środku”).
    let pts = (0..<8).map { CGPoint(x: 555 + CGFloat($0) * 10, y: top - 12) }
    let (g0, now) = przejazd(pts, dt: 16)
    var g = g0
    do { let r = g.enter(shell: shell, strip: strip, expanded: true, now: now); #expect(r == .open) }
    let fast = (0..<5).map { CGPoint(x: 700 - CGFloat($0) * 20, y: top - 150 + CGFloat($0) * 35) }
    let (h0, n2) = przejazd(fast, dt: 16)
    var h = h0
    do { let r = h.enter(shell: shell, strip: strip, expanded: true, now: n2); #expect(r == .open) }
  }

  @Test func wyjscieKasujeCzekanie() {
    var g = WidgetEntryGate()
    g.sample(CGPoint(x: 600, y: top - 10), now: 1_000)
    g.sample(CGPoint(x: 625, y: top - 10), now: 1_016)
    do { let r = g.enter(shell: shell, strip: strip, expanded: false, now: 1_016); #expect(r == .hold) }
    g.exit()
    #expect(g.hold == .none && g.dwellDeadline == nil)
    do { let d = g.dwell(now: 9_999); #expect(!d) }
  }

  @Test func progiBramki() {
    // Liczby z dziennika TEMPO: niesprawdzone na żywym kursorze, strojone w jednym miejscu.
    #expect(WidgetEntryGate.fastSpeed == 1_000 && WidgetEntryGate.slowSpeed == 300)
    #expect(WidgetEntryGate.dwellMs == 120 && WidgetEntryGate.moveFreshMs == 60)
    #expect(WidgetEntryGate.slowSpeed < WidgetEntryGate.fastSpeed)
    #expect(WidgetEntryGate.dwellMs <= WidgetTiming.maxHoverReactionMs)
  }

  // Strażnicy źródła: wejście skorupy idzie przez bramkę, kontroler podaje jej rozwinięcie i pas.
  @Test func panelPrzepuszczaWejscieprzezBramke() throws {
    let panel = try zrodlo("Sources/moduleONE/Widget/NotchPanel.swift")
    #expect(panel.contains("shell.onEvent = { [weak self] e in self?.shellEvent(e) }"))
    #expect(!panel.contains("shell.onEvent = { [weak self] e in self?.onEvent?(e) }"))
    #expect(panel.contains("if gate.enter(shell: shellOnScreen, strip: bandHeight, expanded: shellExpanded, now: now) == .open {"))
    #expect(panel.contains("let moved = gate.sample(p, now: NotchPanel.nowMs())"))
    #expect(panel.contains("if waiting, moved { reconsiderEntry(at: p) }"))
    let kontroler = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(kontroler.contains("p.shellExpanded = expanded"))
    #expect(kontroler.contains("p.bandHeight = g.bandHeight"))
  }
}
