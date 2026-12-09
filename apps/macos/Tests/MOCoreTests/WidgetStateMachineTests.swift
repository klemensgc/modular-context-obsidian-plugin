// WidgetStateMachineTests (WP-DESKTOP DT-3; K0-78, K0-81): spoczynek → najechanie rozwija po opóźnieniu →
// zjechanie zwija po ok. 1 s → klik przypina → ponowny klik odpina i zwija; alarm rozwija na 4 s; przypięcie
// wygrywa z auto-zwinięciem; przejazd kursora krótszy niż opóźnienie nie rozwija. Czas jawny (ms), bez zegarów.
import MOCore
import Testing

// Przejścia liczone na jawnych czasach 250 ms / 1000 ms (czytelne liczby, mechanizm opóźnień zostaje w maszynie);
// domyślne czasy TEMPO (16.11: od razu / od razu) sprawdzają `tempoNajechanieIZjechanieOdRazu` i `tempoTrybMineTezOdRazu`.
private let t = WidgetTiming(hoverDelayMs: 250, collapseDelayMs: 1_000)          // 250 ms / 1000 ms / 4000 ms

private func machine() -> WidgetStateMachine { WidgetStateMachine(timing: t) }
// `#expect` nie przyjmuje wywołań `mutating` wprost: wynik przejścia najpierw do `c`.

@Suite struct WidgetStateMachineTests {
  @Test func czasyZMakiet() {
    #expect(t.collapseDelayMs == 1_000)            // jawne czasy tego pliku (makieta: „zwija się po ok. 1 s”)
    #expect(t.alarmMs == 4_000)                    // „rozwija się sam na 4 s”
    #expect(t.hoverDelayMs > 0 && t.hoverDelayMs < t.collapseDelayMs)
    var m = machine()
    #expect(m.presentation == .resting && m.reason == nil && m.nextDeadline == nil && !m.isPinned)
    do { let c = m.tick(now: 10_000); #expect(!c) }
  }

  // MARK: najechanie

  /// TEMPO (wariant „Bardzo szybko”): domyślnie najechanie rozwija w tym samym zdarzeniu (bez
  /// terminu), a zjechanie zwija w tym samym zdarzeniu. Przejazd do paska menu odsiewa bramka wejścia w panelu
  /// (`WidgetEntryGateTests`), nie czas.
  @Test func tempoNajechanieIZjechanieOdRazu() {
    let d = WidgetTiming()
    #expect(d.hoverDelayMs == 0 && d.collapseDelayMs == 0 && d.alarmMs == 4_000)
    #expect(d.hoverDelayMs <= WidgetTiming.maxHoverReactionMs)
    for start in [0, 5_000, 123_456] {
      var m = WidgetStateMachine()
      do { let c = m.handle(.mouseEntered, now: start); #expect(c) }
      #expect(m.presentation == .expanded && m.reason == .hover && m.hover == .inside && m.nextDeadline == nil)
      do { let c = m.handle(.mouseExited, now: start + 40); #expect(c) }
      #expect(m.presentation == .resting && m.hover == .outside && m.nextDeadline == nil)
    }
    // Powrót kursora od razu znów rozwija; alarm nadal trzyma swoje 4 s po zjechaniu.
    var a = WidgetStateMachine()
    a.handle(.alarm, now: 0)
    a.handle(.mouseEntered, now: 100)
    do { let c = a.handle(.mouseExited, now: 200); #expect(c) }      // powód: hover → alarm
    #expect(a.presentation == .expanded && a.reason == .alarm && a.nextDeadline == 4_000)
    // MINIMAL-A: linia samoczynna po zjechaniu przed terminem dotrzymuje terminu (bez dawnej dopłaty 2 s karty).
    var k = WidgetStateMachine()
    k.handle(.line(untilMs: 4_000), now: 0)
    k.handle(.mouseEntered, now: 1_000)
    k.handle(.mouseExited, now: 2_000)
    #expect(k.presentation == .expanded && k.reason == .line && k.nextDeadline == 4_000)
  }

  /// TEMPO: tryb `mine` (R2, dawniej 250 ms) i stary demon (WIDGET2, dawniej 80 ms) — oba bez opóźnienia.
  @Test func tempoTrybMineTezOdRazu() {
    #expect(WidgetTiming.hoverDelayMs(mine: true) == 0 && WidgetTiming.hoverDelayMs(mine: false) == 0)
    #expect(WidgetTiming.mineHoverDelayMs == 0 && WidgetTiming.legacyHoverDelayMs == 0)
    var m = WidgetStateMachine()
    m.setHoverDelay(WidgetTiming.hoverDelayMs(mine: true))
    do { let c = m.handle(.mouseEntered, now: 1_000); #expect(c) }
    #expect(m.presentation == .expanded && m.reason == .hover)
    // Jawne opóźnienie nadal działa (mechanizm z WIDGET2/R2 zostaje, gdyby właściciel chciał wrócić).
    var back = WidgetStateMachine()
    back.setHoverDelay(250)
    back.handle(.mouseEntered, now: 0)
    #expect(back.presentation == .resting && back.nextDeadline == 250)
    back.handle(.mouseExited, now: 200)             // przejazd 200 ms: przy 250 ms nie rozwija
    do { let c = back.tick(now: 1_000); #expect(!c) }
    #expect(back.presentation == .resting)
  }

  @Test func najechanieRozwijaPoOpoznieniu() {
    var m = machine()
    do { let c = m.handle(.mouseEntered, now: 0); #expect(!c) }
    #expect(m.presentation == .resting && m.nextDeadline == 250)
    do { let c = m.tick(now: 249); #expect(!c) }
    do { let c = m.tick(now: 250); #expect(c) }
    #expect(m.presentation == .expanded && m.reason == .hover && m.nextDeadline == nil)
  }

  @Test func przejazdKrotszyNizOpoznienieNieRozwija() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    do { let c = m.handle(.mouseExited, now: 120); #expect(!c) }     // kursor w drodze do paska menu
    #expect(m.presentation == .resting && m.nextDeadline == nil)
    do { let c = m.tick(now: 1_000); #expect(!c) }
    #expect(m.presentation == .resting)
  }

  @Test func zjechanieZwijaPoSekundzieAPowrotAnuluje() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.tick(now: 300)
    do { let c = m.handle(.mouseExited, now: 1_000); #expect(!c) }   // jeszcze rozwinięty
    #expect(m.presentation == .expanded && m.nextDeadline == 2_000)
    do { let c = m.handle(.mouseEntered, now: 1_500); #expect(!c) }  // wrócił przed zwinięciem
    #expect(m.nextDeadline == nil)
    do { let c = m.tick(now: 5_000); #expect(!c) }
    #expect(m.presentation == .expanded)
    m.handle(.mouseExited, now: 6_000)
    do { let c = m.tick(now: 6_999); #expect(!c) }
    do { let c = m.tick(now: 7_000); #expect(c) }
    #expect(m.presentation == .resting && m.reason == nil)
  }

  @Test func spoznionyTickWygaszaWszystkoNaRaz() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.mouseExited, now: 100)               // przed opóźnieniem: bez rozwinięcia
    m.handle(.mouseEntered, now: 200)
    // Zdarzenie spóźnione względem terminu: najpierw termin (rozwinięcie), potem wyjście (zwijanie za 1 s).
    m.handle(.mouseExited, now: 900)
    #expect(m.presentation == .expanded && m.nextDeadline == 1_900)
  }

  // MARK: przypięcie

  @Test func klikPrzypinaIZjechanieNieZwija() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.tick(now: 250)
    do { let c = m.handle(.click, now: 500); #expect(c) }            // powód: hover → pinned
    #expect(m.isPinned && m.reason == .pinned)
    m.handle(.mouseExited, now: 600)
    do { let c = m.tick(now: 60_000); #expect(!c) }
    #expect(m.presentation == .expanded && m.reason == .pinned)
  }

  @Test func klikWSpoczynkuPrzypinaOdRazu() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    do { let c = m.handle(.click, now: 50); #expect(c) }             // klik przed upływem opóźnienia
    #expect(m.presentation == .expanded && m.isPinned)
    #expect(m.nextDeadline == nil)
  }

  @Test func ponownyKlikOdpinaIZwijaPodKursorem() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.click, now: 10)
    do { let c = m.handle(.click, now: 2_000); #expect(c) }
    #expect(m.presentation == .resting && !m.isPinned)
    #expect(m.hover == .suppressed)                // kursor nadal nad pasem, ale bez ponownego rozwinięcia
    do { let c = m.tick(now: 10_000); #expect(!c) }
    #expect(m.presentation == .resting)
    m.handle(.mouseExited, now: 11_000)
    #expect(m.hover == .outside)
    m.handle(.mouseEntered, now: 12_000)           // nowe najechanie znów działa
    m.tick(now: 12_250)
    #expect(m.presentation == .expanded && m.reason == .hover)
  }

  @Test func odpiecieGdyKursorPozaPanelem() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.click, now: 10)
    m.handle(.mouseExited, now: 100)
    // Klik przychodzi tylko znad panelu, ale `collapse` z kodu może przyjść, gdy kursor jest poza nim.
    do { let c = m.handle(.collapse, now: 200); #expect(c) }
    #expect(m.presentation == .resting && m.hover == .outside && !m.isPinned)
  }

  // MARK: alarm

  @Test func alarmRozwijaNaCzteryISekundyIWraca() {
    var m = machine()
    do { let c = m.handle(.alarm, now: 1_000); #expect(c) }
    #expect(m.presentation == .expanded && m.reason == .alarm && m.nextDeadline == 5_000)
    do { let c = m.tick(now: 4_999); #expect(!c) }
    do { let c = m.tick(now: 5_000); #expect(c) }
    #expect(m.presentation == .resting && m.nextDeadline == nil)
  }

  @Test func przypietyPlusAlarmNieZwijaSie() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.click, now: 10)
    m.handle(.mouseExited, now: 20)
    do { let c = m.handle(.alarm, now: 1_000); #expect(!c) }         // już rozwinięty i przypięty: bez zmiany wyglądu
    #expect(m.reason == .pinned)
    do { let c = m.tick(now: 5_000); #expect(!c) }
    #expect(m.presentation == .expanded && m.isPinned)
    do { let c = m.tick(now: 600_000); #expect(!c) }
    #expect(m.presentation == .expanded)
  }

  @Test func najechanieWTrakcieAlarmuTrzymaRozwiniecie() {
    var m = machine()
    m.handle(.alarm, now: 0)
    m.handle(.mouseEntered, now: 1_000)            // panel już rozwinięty: kursor od razu „w środku”, bez opóźnienia
    #expect(m.hover == .inside && m.reason == .hover)
    do { let c = m.tick(now: 4_000); #expect(!c) }                   // koniec alarmu: nadal pod kursorem
    #expect(m.presentation == .expanded)
    m.handle(.mouseExited, now: 6_000)
    do { let c = m.tick(now: 7_000); #expect(c) }
    #expect(m.presentation == .resting)
  }

  @Test func zjechaniePodczasAlarmuZwijaPoKoncuAlarmu() {
    var m = machine()
    m.handle(.alarm, now: 0)
    m.handle(.mouseEntered, now: 100)
    m.handle(.mouseExited, now: 200)               // zwinięcie hovera o 1200, alarm do 4000
    #expect(m.nextDeadline == 1_200)
    do { let c = m.tick(now: 1_200); #expect(c) }                    // hover wygasł, alarm trzyma (zmienia się tylko powód)
    #expect(m.presentation == .expanded)
    #expect(m.reason == .alarm && m.nextDeadline == 4_000)
    do { let c = m.tick(now: 4_000); #expect(c) }
    #expect(m.presentation == .resting)
  }

  @Test func kolejnyAlarmPrzedluza() {
    var m = machine()
    m.handle(.alarm, now: 0)
    m.handle(.alarm, now: 3_000)
    do { let c = m.tick(now: 4_000); #expect(!c) }
    #expect(m.presentation == .expanded && m.nextDeadline == 7_000)
  }

  @Test func klikWAlarmiePrzypina() {
    var m = machine()
    m.handle(.alarm, now: 0)
    m.handle(.mouseEntered, now: 500)
    do { let c = m.handle(.click, now: 600); #expect(c) }
    #expect(m.isPinned)
    m.handle(.mouseExited, now: 700)
    do { let c = m.tick(now: 30_000); #expect(!c) }
    #expect(m.presentation == .expanded)
    m.handle(.mouseEntered, now: 31_000)
    do { let c = m.handle(.click, now: 31_100); #expect(c) }         // odpięcie gasi też resztę alarmu
    #expect(m.presentation == .resting && m.alarmUntil == nil)
  }

  @Test func collapseZKoduGasiWszystko() {
    var m = machine()
    m.handle(.alarm, now: 0)
    m.handle(.mouseEntered, now: 10)
    m.handle(.click, now: 20)
    do { let c = m.handle(.collapse, now: 30); #expect(c) }
    #expect(m.presentation == .resting && m.alarmUntil == nil && !m.isPinned && m.nextDeadline == nil)
  }

  @Test func zdublowaneZdarzeniaMyszyBezSkutku() {
    var m = machine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.mouseEntered, now: 100)              // drugi „entered” nie przesuwa terminu
    #expect(m.nextDeadline == 250)
    m.tick(now: 250)
    do { let c = m.handle(.mouseEntered, now: 300); #expect(!c) }
    m.handle(.mouseExited, now: 400)
    m.handle(.mouseExited, now: 900)               // drugi „exited” nie przesuwa zwinięcia
    #expect(m.nextDeadline == 1_400)
  }
}
