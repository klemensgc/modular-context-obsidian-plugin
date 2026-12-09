// Maszyna stanów widgetu (WP-DESKTOP DT-3; K0-78, K0-81): spoczynek → najechanie rozwija (TEMPO: od razu) →
// zjechanie zwija (TEMPO: od razu) → klik przypina (panel nie zwija się sam) → ponowny klik odpina i zwija; alarm
// obserwowanego rozwija na kilka sekund i wraca do spoczynku. Przypięcie wygrywa z każdym auto-zwinięciem.
//
// Czysta logika z jawnym czasem (ms, zegar monotoniczny wołającego): aplikacja podaje zdarzenia myszy i alarmu,
// czyta `presentation`, a na `nextDeadline` woła `tick(now:)` (jeden zegar w `WidgetController`). Zero AppKit,
// zero timerów tutaj — testy przechodzą przez wszystkie przejścia na liczbach.
//
// Czasy: alarm 4 s (makieta `Notch-alarm-gotowe`: „rozwija się sam na 4 s”; plan zakładał 5 s, makieta zaakceptowana
// 14.11 wygrywa). TEMPO (wariant „Bardzo szybko”): najechanie rozwija od razu (było 250 ms z demonem
// `mine`, 80 ms ze starym), zjechanie zwija od razu (było ok. 1 s z makiety `Notch-najechanie`). Przejazd kursora do
// paska menu (H-D3) nie jest już odsiewany czasem, tylko kształtem ruchu przed wejściem: `WidgetEntryGate` w panelu.
// Opóźnienia > 0 nadal działają jak dawniej (testy i ewentualny powrót).

/// Co panel pokazuje.
public enum WidgetPresentation: String, Equatable, Sendable {
  /// Pas przy wcięciu: kropki + mini pierścień (K0-77).
  case resting
  /// Pełna skorupa: focus, „kto czeka”, mikrofon, Glauka (K0-79).
  case expanded
}

/// Dlaczego widget jest rozwinięty (najsilniejszy powód). Kierunek A (WP-MINIMAL-A §3.1): `pinned` („Keep open” z menu)
/// > `hover` > `open` (łaska 400 ms po zjechaniu z rozłożonej linii) > `line` (linia samoczynna, 4 s, kursor
/// wstrzymuje). `alarm` zostaje wyłącznie dla demona sprzed R2 (treść `ExpandedView` na `alarmMs`).
/// WIDGET-R4: `listening` (przycisk Glauki nagrywa) stoi zaraz po `pinned` — skorupa nie zwija się w trakcie słuchania,
/// także gdy otwarta rozmowa wyłączyła najechanie (`blockHover`) albo kursor zjechał.
public enum WidgetExpandReason: String, Equatable, Sendable { case pinned, listening, hover, open, line, alarm }

/// Czasy maszyny (ms).
public struct WidgetTiming: Equatable, Sendable {
  /// Kursor musi zostać nad pasem tyle, zanim widget się rozwinie (0 = od razu). Historia: WIDGET2 80 ms, R2 (D1)
  /// 250 ms z demonem `mine`. TEMPO 16.11: 0 w obu trybach — przypadkowe otwarcia przy pasku menu odsiewa
  /// `WidgetEntryGate` (wejście z boku po pasku menu albo w pełnym pędzie czeka na zatrzymanie kursora).
  public var hoverDelayMs: Int = 0
  /// Opóźnienie z demonem `mine` (R2). TEMPO 16.11: 0 (było 250 ms).
  public static let mineHoverDelayMs = 0
  /// Opóźnienie ze starym demonem (WIDGET2). TEMPO 16.11: 0 (było 80 ms).
  public static let legacyHoverDelayMs = 0
  /// Opóźnienie najechania dla trybu widgetu (`mine` = demon rundy 2).
  public static func hoverDelayMs(mine: Bool) -> Int { mine ? mineHoverDelayMs : legacyHoverDelayMs }
  /// Górna granica reakcji na najechanie (od wejścia kursora na skorupę do rozwinięcia), pilnowana testem.
  public static let maxHoverReactionMs = 120
  /// Po zjechaniu kursora widget zwija się po tym czasie (powrót kursora anuluje zwinięcie; 0 = od razu).
  /// TEMPO 16.11: 0 (było 1 000 ms).
  public var collapseDelayMs: Int = 0
  /// Alarm obserwowanego rozwija widget na tyle (potem kropka do kliknięcia, DT-7).
  public var alarmMs: Int = 4_000

  public init(hoverDelayMs: Int = 0, collapseDelayMs: Int = 0, alarmMs: Int = 4_000) {
    self.hoverDelayMs = hoverDelayMs
    self.collapseDelayMs = collapseDelayMs
    self.alarmMs = alarmMs
  }
}

/// Wejście maszyny.
public enum WidgetEvent: Equatable, Sendable {
  case mouseEntered
  case mouseExited
  /// „Keep open” (przełącznik): przypina albo odpina. Odpięcie zwija od razu.
  case click
  /// Nowy alarm obserwowanego, demon sprzed R2 (K0-81): rozwinięcie na `alarmMs`.
  case alarm
  /// Zwinięcie z kodu (np. skok do terminala, wyłączenie widgetu, zmiana ekranu): odpina i zwija od razu.
  case collapse
  /// Linia samoczynna do chwili `untilMs` (zegar wołającego; kursor w skorupie wstrzymuje); nil = zdjęcie.
  case line(untilMs: Int?)
  /// Linia samoczynna zgasła z kodu (klik, zastąpienie).
  case endLine
  /// Rozłożona linia (pytanie, zgoda) jest albo jej nie ma; po zjechaniu kursora łaska `openGraceMs`.
  case open(Bool)
  /// WIDGET-R4: Glauka słucha (przycisk Glauki) albo przestała; dopóki słucha, skorupa stoi rozwinięta.
  case listen(Bool)
}

/// Stan widgetu; `handle`/`tick` z czasem `now` w ms.
public struct WidgetStateMachine: Equatable, Sendable {
  /// Stan kursora względem panelu.
  public enum Hover: Equatable, Sendable {
    /// Kursor poza panelem.
    case outside
    /// Kursor nad pasem, rozwinięcie o `at` (jeśli nadal będzie nad nim).
    case pending(at: Int)
    /// Kursor nad panelem, panel rozwinięty przez najechanie.
    case inside
    /// Kursor zjechał, zwinięcie o `at` (chyba że wróci).
    case leaving(at: Int)
    /// Kursor nad panelem, ale najechanie nie rozwija (zaraz po odpięciu „Keep open”, aż kursor wyjdzie).
    case suppressed
  }

  public private(set) var timing: WidgetTiming
  public private(set) var pinned = false
  public private(set) var hover: Hover = .outside
  /// Koniec rozwinięcia przez alarm (demon sprzed R2; nil = brak).
  public private(set) var alarmUntil: Int?
  /// Linia samoczynna: termin (pod kursorem nie gaśnie).
  public private(set) var lineUntil: Int?
  /// Rozłożona linia jest na ekranie; `openUntil` = koniec łaski po zjechaniu kursora.
  public private(set) var openActive = false
  public private(set) var openUntil: Int?
  /// Najechanie wyłączone (rozmowa z Glauką otwarta, §8.4): wejście kursora niczego nie rozwija.
  public private(set) var hoverBlocked = false
  /// WIDGET-R4: Glauka słucha (lease „listening”).
  public private(set) var listening = false
  /// STYK karta Glauki × linia samoczynna: od tej chwili linia stoi bez terminu (karta Glauki na ekranie); nil = brak.
  public private(set) var lineHeldSince: Int?

  public init(timing: WidgetTiming = WidgetTiming()) { self.timing = timing }

  /// Zmiana opóźnienia najechania (tryb `mine` ↔ stary demon, D1). Działa od następnego wejścia kursora.
  public mutating func setHoverDelay(_ ms: Int) { timing.hoverDelayMs = max(0, ms) }

  // MARK: odczyt

  public var presentation: WidgetPresentation { reason == nil ? .resting : .expanded }

  /// Najsilniejszy powód rozwinięcia: przypięcie > najechanie > otwarta linia (łaska) > linia samoczynna > alarm.
  public var reason: WidgetExpandReason? {
    if pinned { return .pinned }
    if listening { return .listening }
    switch hover {
    case .inside, .leaving: return .hover
    case .outside, .pending, .suppressed: break
    }
    if openActive, openUntil != nil { return .open }
    if lineUntil != nil { return .line }
    return alarmUntil != nil ? .alarm : nil
  }

  /// Linia samoczynna stoi (także pod kursorem).
  public var lineActive: Bool { lineUntil != nil }

  public var isPinned: Bool { pinned }

  /// Kursor jest nad panelem (w którejkolwiek odmianie).
  public var cursorOver: Bool {
    switch hover {
    case .pending, .inside, .suppressed: return true
    case .outside, .leaving: return false
    }
  }

  /// Najbliższa chwila, w której `tick` może coś zmienić (nil = nic nie czeka).
  public var nextDeadline: Int? {
    var d: [Int] = []
    switch hover {
    case .pending(let at), .leaving(let at): d.append(at)
    case .outside, .inside, .suppressed: break
    }
    if let a = alarmUntil { d.append(a) }
    if let l = lineUntil, !cursorOver, lineHeldSince == nil { d.append(l) }
    if let o = openUntil { d.append(o) }
    return d.min()
  }

  // MARK: przejścia

  /// Zdarzenie; zwraca true, gdy zmieniła się prezentacja albo powód (widok ma się przerysować).
  @discardableResult
  public mutating func handle(_ event: WidgetEvent, now: Int) -> Bool {
    let before = (presentation, reason)
    advance(now: now)
    switch event {
    case .mouseEntered:
      if openActive { openUntil = nil }          // powrót w czasie łaski niczego nie zmienia
      switch hover {
      case .outside:
        if hoverBlocked { hover = .suppressed; break }
        // Rozwinięty (linia, przypięcie) albo bez opóźnienia (TEMPO): kursor od razu „w środku”; inaczej czekamy.
        hover = presentation == .expanded || timing.hoverDelayMs <= 0 ? .inside : .pending(at: now + timing.hoverDelayMs)
      case .leaving:
        hover = .inside                     // powrót przed zwinięciem anuluje zwinięcie
      case .pending, .inside, .suppressed:
        break
      }
    case .mouseExited:
      switch hover {
      case .inside:
        // TEMPO: bez opóźnienia zwinięcie od razu (to samo zdarzenie zmienia prezentację).
        hover = timing.collapseDelayMs <= 0 ? .outside : .leaving(at: now + timing.collapseDelayMs)
      case .pending, .suppressed:
        hover = .outside                    // przejazd krótszy niż opóźnienie: bez rozwinięcia
      case .outside, .leaving:
        break
      }
      if openActive, !pinned { openUntil = now + WidgetLineTiming.openGraceMs }
    case .click:
      if pinned {
        // Odpięcie zwija od razu, także pod kursorem; najechanie znów działa dopiero po wyjściu kursora.
        pinned = false
        alarmUntil = nil
        lineUntil = nil
        openActive = false
        openUntil = nil
        hover = cursorOver ? .suppressed : .outside
      } else {
        pinned = true
        if case .pending = hover { hover = .inside }
        if case .leaving = hover { hover = .inside }
      }
    case .alarm:
      alarmUntil = now + timing.alarmMs
    case .collapse:
      pinned = false
      listening = false
      alarmUntil = nil
      lineUntil = nil
      openActive = false
      openUntil = nil
      hover = cursorOver ? .suppressed : .outside
    case let .line(until):
      lineUntil = until
    case .endLine:
      lineUntil = nil
    case let .listen(on):
      listening = on
    case let .open(on):
      openActive = on
      openUntil = on && !cursorOver && !pinned ? now + WidgetLineTiming.openGraceMs : nil
    }
    // Zjechanie po terminie linii gasi ją w tym samym zdarzeniu.
    advance(now: now)
    return before != (presentation, reason)
  }

  /// Rozmowa z Glauką otwarta: najechanie nie rozwija; jeśli skorupa stoi z najechania, zwija się (§8.4).
  public mutating func blockHover(_ on: Bool, now: Int) -> Bool {
    let before = (presentation, reason)
    hoverBlocked = on
    if on {
      switch hover {
      case .inside, .leaving, .pending: hover = .suppressed
      default: break
      }
    }
    advance(now: now)
    return before != (presentation, reason)
  }

  /// STYK: karta Glauki (albo pętla „patrzy i słucha”) weszła na ekran (`on`) albo z niego zeszła. Stojąca linia
  /// samoczynna nie gaśnie pod kartą; po zamknięciu karty wraca do swojego terminu przesuniętego o czas pod kartą
  /// (`WidgetGlaukaYield.releasedLineUntil`). Bez linii — nic.
  @discardableResult
  public mutating func holdLine(_ on: Bool, now: Int) -> Bool {
    let before = (presentation, reason)
    if on {
      if lineUntil != nil, lineHeldSince == nil { lineHeldSince = now }
    } else if let since = lineHeldSince {
      lineHeldSince = nil
      if let l = lineUntil { lineUntil = WidgetGlaukaYield.releasedLineUntil(lineUntil: l, heldSince: since, now: now) }
    }
    advance(now: now)
    return before != (presentation, reason)
  }

  /// Upływ czasu; zwraca true, gdy zmieniła się prezentacja albo powód.
  @discardableResult
  public mutating func tick(now: Int) -> Bool {
    let before = (presentation, reason)
    advance(now: now)
    return before != (presentation, reason)
  }

  /// Wygasza terminy, które minęły do `now` (włącznie).
  private mutating func advance(now: Int) {
    if case .pending(let at) = hover, now >= at { hover = .inside }
    if case .leaving(let at) = hover, now >= at { hover = .outside }
    if let a = alarmUntil, now >= a { alarmUntil = nil }
    // Linia samoczynna nie gaśnie pod kursorem; po zjechaniu gaśnie w max(termin, teraz).
    if let l = lineUntil, now >= l, !cursorOver, lineHeldSince == nil { lineUntil = nil }
    if lineUntil == nil { lineHeldSince = nil }
    if let o = openUntil, now >= o {
      openUntil = nil
      if !cursorOver { openActive = false }
    }
  }
}
