// Tryb „Pulpit”: tablica schowana, na ekranie modułu zwykły pulpit macOS. Specyfikacja: tryb Pulpit.
// W main.swift są tylko zaczepy: Touch.handle (dotyk idzie tutaj), Evict.sweep i odbijacz kursora (pauza w trybie
// pulpitu, Evict.move przerywa się przez Tryb.pulpitWTle), syncScreen (odłączenie modułu = tablica, położenie uchwytu),
// start (sygnał USR2).
// Czysta logika (strefy, buforowanie uchwytu, gesty): PulpitLogika.swift.
import Cocoa
import MOCore

// MARK: - ustawienia domyślne trybu Pulpit
/// Róg uchwytu na tablicy. Lewy górny, bo na dole tablicy są przyciski.
let UCHWYT_ROG: Rog = .lewyGorny
/// Róg przycisku „Tablica” na pulpicie. Prawy dolny: nie zasłania menu Apple ani zegara paska menu.
let PRZYCISK_ROG: Rog = .prawyDolny
/// Powrót do tablicy po tylu minutach bez dotyku modułu. 0 = wyłączony.
let AUTO_POWROT_MIN = 0.0
/// Po geście kursor wraca tam, gdzie był przed dotykiem: prawdziwa mysz nie zostaje „porwana” na moduł.
let KURSOR_WRACA = true
/// Po ilu sekundach od końca gestu kursor wraca (krócej niż okno podwójnego stuknięcia + zapas).
let KURSOR_WRACA_PO = 0.4

// Wymiary (punkty ekranu modułu).
let UCHWYT_STREFA: CGFloat = 44          // strefa dotyku uchwytu (kwadrat w samym rogu)
let UCHWYT_IKONA: CGFloat = 28           // widoczna ikona na środku strefy
let PRZYCISK_ROZMIAR = CGSize(width: 116, height: 44)
let PRZYCISK_MARGINES: CGFloat = 12
let PRZYCISK_ZAPAS: CGFloat = 8          // strefa dotyku przycisku jest o tyle większa z każdej strony

enum Tryb {
  case tablica, pulpit
  /// Start zawsze w trybie tablicy; trybu nie zapisujemy między uruchomieniami. Zmienia tylko wątek główny.
  static var teraz: Tryb = .tablica {
    didSet { zamek.lock(); pulpitDlaTla = teraz == .pulpit; zamek.unlock() }
  }
  private static let zamek = NSLock()
  private static var pulpitDlaTla = false
  /// Odczyt trybu z dowolnego wątku: przestawianie okien w tle (Evict.move) przerywa się, gdy w międzyczasie
  /// włączył się pulpit.
  static var pulpitWTle: Bool { zamek.lock(); defer { zamek.unlock() }; return pulpitDlaTla }
}

enum Pulpit {
  static var usr2: DispatchSourceSignal?
  /// Ramka ekranu modułu z chwili wejścia w pulpit: inna ramka później = moduł podłączony od nowa → tablica.
  static var ramka: NSRect?
  /// Numer ekranu modułu (CGDirectDisplayID) z chwili wejścia: jego usunięcie = tablica, nawet gdy macOS skleił
  /// szybkie odłączenie i podłączenie w jedno powiadomienie o ekranach z tą samą ramką.
  static var ekranId: CGDirectDisplayID?
  static var wejscieAt = 0.0               // ms (Touch.now), do automatycznego powrotu
  static var autoPowrot: Timer?

  /// Tablica → pulpit. Bez zgody na wysyłanie zdarzeń (Dostępność) zostajemy przy tablicy.
  static func enterDesktop(_ powod: String) {
    guard !CALIBRATE, Tryb.teraz == .tablica else { return }
    guard let b = board, b.panel.isVisible, let s = moduleScreen() else { log("tryb: pulpit niemożliwy (\(powod)) — nie ma ekranu modułu"); return }
    if !CGPreflightPostEventAccess() {
      _ = CGRequestPostEventAccess()
      log("tryb: pulpit niemożliwy (\(powod)) — brak zgody Dostępność na sterowanie myszą. Włącz: Ustawienia systemowe → Prywatność i ochrona → Dostępność → Ekranik")
      Komunikat.pokaz("Brak zgody Dostępność", na: s.frame)
      return
    }
    // Klawiatura wraca do Maca od razu (nie z opóźnieniem): za chwilę panelu tablicy nie będzie na ekranie.
    b.releaseWork?.cancel(); b.releaseWork = nil
    if b.panel.isKeyWindow { b.giveKeyboardBack() }
    Panel.allowKey = false
    Touch.przerwij()
    Tryb.teraz = .pulpit
    trasa.zmianaTrybu()                      // palec, który przytrzymał uchwyt (albo leżał przy USR2), nie klika na pulpicie
    ramka = s.frame
    ekranId = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    Mysz.gesty = GestyMyszy(ekran: s.frame.size)
    wejscieAt = Touch.now()
    Uchwyt.schowaj()
    b.panel.orderOut(nil)
    PrzyciskTablica.pokaz(na: s.frame)
    log("tryb: pulpit (\(powod))")
  }

  /// Pulpit → tablica. Okna zostawione na module wróci na ekran główny pierwszy przegląd Evict (jak zawsze).
  static func exitDesktop(_ powod: String) {
    guard Tryb.teraz == .pulpit else { return }
    Mysz.przerwij()                          // jeszcze w trybie pulpitu: tylko wtedy wolno wysłać zdarzenie
    Dyktowanie.anuluj("wyjście z pulpitu", komunikat: nil)     // nagranie i transkrypcja przepadają, pigułka znika
    Tryb.teraz = .tablica
    trasa.zmianaTrybu()                      // palec leżący na pulpicie (USR2) nie stuka w tablicę
    wybor.zeruj()
    ramka = nil; ekranId = nil
    PrzyciskTablica.schowaj()
    if let b = board, let s = moduleScreen() { b.place(on: s.frame); Uchwyt.pokaz(na: s.frame) }
    log("tryb: tablica (\(powod))")
    Evict.sweep()
  }

  static func przelacz(_ powod: String) {
    if Tryb.teraz == .pulpit { exitDesktop(powod) } else { enterDesktop(powod) }
  }

  // MARK: dotyk
  /// Trasa każdego surowego raportu dotyku (TrasaDotyku w PulpitLogika.swift): uchwyt/tablica, przyciski natywne
  /// (bez żadnego zdarzenia myszy), mysz albo połknięcie reszty dotyku sprzed zmiany trybu.
  static var trasa = TrasaDotyku()

  /// Natywne przyciski na pulpicie: „Tablica” i przyciski pigułki dyktowania (Dyktowanie.swift).
  enum CelPrzycisku: Equatable { case tablica, pigulka(PrzyciskPigulki) }
  /// Przycisk, w który palec trafił przy dotknięciu; puszczenie działa tylko nad tym samym (PulpitLogika.swift).
  static var wybor = WyborPrzycisku<CelPrzycisku>()
  static func celPod(x: Double, y: Double) -> CelPrzycisku? {
    if PrzyciskTablica.trafia(x: x, y: y) { return .tablica }
    return Pigulka.trafia(x: x, y: y).map { .pigulka($0) }
  }
  static func podswietl(_ c: CelPrzycisku?, _ on: Bool) {
    switch c {
    case .tablica: PrzyciskTablica.podswietl(on)
    case let .pigulka(b): Pigulka.podswietl(on ? b : nil)
    case nil: break
    }
  }

  /// Zaczep z Touch.handle: true = dotyk obsłużony tutaj (tablica go nie dostaje).
  static func przechwyc(isDown: Bool, x: Double, y: Double) -> Bool {
    let pulpit = Tryb.teraz == .pulpit
    let cel = pulpit ? celPod(x: x, y: y) : nil
    // Przy dotknięciu: czy palec trafił w jakikolwiek przycisk; przy puszczeniu: czy w ten sam co przy dotknięciu.
    let trafia = wybor.trafia(cel)
    switch trasa.raport(isDown: isDown, pulpit: pulpit, trafiaPrzycisk: trafia) {
    case .polknij: return true
    case .uchwyt: return Uchwyt.dotyk(isDown: isDown, x: x, y: y)
    case .przycisk(.wcisniety): wybor.wcisnij(cel); podswietl(cel, true)
    case .przycisk(.trzymany): break
    case let .przycisk(.puszczony(trafia)):
      podswietl(wybor.wcisniety, false)
      switch wybor.pusc(trafia: trafia) {
      case .tablica: exitDesktop("przycisk Tablica")
      case let .pigulka(b): Dyktowanie.przycisk(b)
      case nil: break
      }
    case let .mysz(nowy): Mysz.dotyk(isDown: isDown, x: x, y: y, nowy: nowy)
    }
    return true
  }

  // MARK: moduł i sygnał
  /// Zaczep z syncScreen: ekran modułu zniknął. Następne podłączenie pokaże tablicę.
  static func modulZniknal() {
    Uchwyt.schowaj()
    guard Tryb.teraz == .pulpit else { return }
    Mysz.przerwij()
    Dyktowanie.anuluj("moduł odłączony", komunikat: nil)
    Tryb.teraz = .tablica
    trasa.zmianaTrybu()
    wybor.zeruj()
    ramka = nil; ekranId = nil
    PrzyciskTablica.schowaj()
    log("tryb: tablica (moduł odłączony)")
  }
  /// Zaczep z syncScreen: ekran modułu jest. true = jesteśmy w pulpicie i tablicy nie pokazujemy.
  static func modulJest(_ s: NSScreen) -> Bool {
    guard Tryb.teraz == .pulpit else { return false }
    if let r = ramka, r != s.frame { exitDesktop("ekran modułu się zmienił"); return true }
    PrzyciskTablica.pokaz(na: s.frame)
    return true
  }
  /// Zaczep z CGDisplayRegisterReconfigurationCallback: ekran modułu usunięty w trybie pulpitu → tablica. Gdy moduł
  /// już wrócił (powiadomienie o ekranach sklejone), syncScreen od razu stawia na nim tablicę.
  static func ekranUsuniety(_ id: CGDirectDisplayID) {
    guard Tryb.teraz == .pulpit, let e = ekranId, e == id else { return }
    modulZniknal()
    syncScreen()
  }

  /// `kill -USR2 <pid>` (scripts/tryb.sh) przełącza tryb bez dotyku — bezpiecznik, gdyby dotyk nie działał.
  static func installSignal() {
    signal(SIGUSR2, SIG_IGN)            // inaczej domyślna obsługa zakończyłaby proces
    let s = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
    s.setEventHandler {
      if CALIBRATE { log("tryb: w kalibracji nie ma trybu pulpit"); return }
      przelacz("sygnał USR2")
    }
    s.resume()
    usr2 = s
    // Usunięcie ekranu przychodzi tu osobno dla każdego ekranu, także gdy NSApplication skleja zmiany w jedno
    // powiadomienie (szybkie przepięcie modułu). Wywołanie może przyjść spoza wątku głównego.
    CGDisplayRegisterReconfigurationCallback({ id, flagi, _ in
      guard flagi.contains(.removeFlag) else { return }
      DispatchQueue.main.async { Pulpit.ekranUsuniety(id) }
    }, nil)
    if AUTO_POWROT_MIN > 0 {
      autoPowrot = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
        guard Tryb.teraz == .pulpit, Touch.now() - max(Touch.lastAt, wejscieAt) > AUTO_POWROT_MIN * 60_000 else { return }
        exitDesktop("\(fmtMin(AUTO_POWROT_MIN)) min bez dotyku")
      }
    }
  }
  static func fmtMin(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

extension Touch {
  /// Wejście w pulpit w trakcie gestu tablicy: wyhamowanie stop, gest zamknięty, następny dotyk zaczyna od zera.
  /// Przewijanie bez rozpędu też dostaje __dok.end() (endGesture pilnuje gestureOpen), a dotknięcie, które nie
  /// zostało jeszcze stuknięciem, __dok.cancel() — strona nie zostaje z otwartym gestem ani wciśniętym elementem.
  static func przerwij() {
    flushTimer?.invalidate(); flushTimer = nil
    if down && !scrolling { board?.js("__dok.cancel(\(last.x),\(last.y))") }
    fling?.invalidate(); fling = nil
    endGesture()
    down = false; scrolling = false
  }
}

// MARK: - mysz z dotyku
/// Wykonawca gestów (GestyMyszy w PulpitLogika.swift): zdarzenia myszy przez CGEvent na ekranie modułu.
/// Wysyła też ⌘V dla dyktowania (Mysz.wklej).
/// W trybie tablicy NIC stąd nie wychodzi: jedyne miejsce wysyłki to prywatne `wyslij`, które sprawdza tryb,
/// a dotyk trafia tu tylko z Pulpit.przechwyc w trybie pulpitu. scripts/testy.sh pilnuje, żeby `.post(` nie
/// pojawiło się nigdzie indziej.
enum Mysz {
  static let zrodlo = CGEventSource(stateID: .hidSystemState)
  static var gesty = GestyMyszy(ekran: CGSize(width: 800, height: 800))
  static var kursorPrzed: CGPoint?         // CG, zapamiętany na początku gestu
  static var powrot: DispatchWorkItem?
  static var zegarUzbrojenia: DispatchWorkItem?
  static var klatki: Timer?                // wyhamowanie co 16 ms
  static var suma = (dx: 0, dy: 0)         // przewinięcie bieżącego gestu, do logu
  static var startPrzeciagu = CGPoint.zero
  static var ostatniModul: CGRect?         // gdy moduł właśnie zniknął, domknięcie gestu (puszczenie przycisku) i tak wychodzi

  /// Jedyne miejsce w Ekraniku, które wysyła zdarzenia do systemu.
  private static func wyslij(_ e: CGEvent?) {
    guard Tryb.teraz == .pulpit, let e else { return }
    e.post(tap: .cghidEventTap)
  }
  private static func mysz(_ typ: CGEventType, _ p: CGPoint, _ przycisk: CGMouseButton = .left, klik: Int = 0) {
    let e = CGEvent(mouseEventSource: zrodlo, mouseType: typ, mouseCursorPosition: p, mouseButton: przycisk)
    if klik > 0 { e?.setIntegerValueField(.mouseEventClickState, value: Int64(klik)) }
    wyslij(e)
  }

  /// ⌘V do aplikacji z przodu: zapas przy wstawianiu dyktowanego tekstu (Dyktowanie.wklej). Przez `wyslij`,
  /// więc w trybie tablicy nic nie wychodzi.
  static func wklej() {
    for wcisniety in [true, false] {
      let e = CGEvent(keyboardEventSource: zrodlo, virtualKey: 0x09, keyDown: wcisniety)    // kVK_ANSI_V
      e?.flags = .maskCommand
      wyslij(e)
    }
  }

  /// Ramka modułu w CG (jak Evict: cgRect z main.swift).
  static func modulCG() -> CGRect? {
    guard let mod = moduleScreen(), let primary = NSScreen.screens.first else { return nil }
    return cgRect(mod.frame, primaryHeight: primary.frame.height)
  }
  static func kursorTeraz() -> CGPoint {
    let l = NSEvent.mouseLocation, h = NSScreen.screens.first?.frame.height ?? 0
    return CGPoint(x: l.x, y: h - l.y)
  }

  /// nowy = pierwszy raport dotyku (palec właśnie dotknął).
  static func dotyk(isDown: Bool, x: Double, y: Double, nowy: Bool) {
    guard Tryb.teraz == .pulpit else { return }
    if isDown {
      powrot?.cancel(); powrot = nil
      if kursorPrzed == nil { kursorPrzed = kursorTeraz() }
    }
    wykonaj(gesty.dotyk(isDown: isDown, x: x, y: y, t: Touch.now()))
    if nowy {
      // Zegar uzbrojenia: po UZBROJENIE_MS bez ruchu pierścień pod palcem. Spóźniony albo zbędny nic nie zrobi
      // (GestyMyszy.zegar sprawdza stan i czas).
      zegarUzbrojenia?.cancel()
      let w = DispatchWorkItem { wykonaj(gesty.zegar(t: Touch.now())) }
      zegarUzbrojenia = w
      DispatchQueue.main.asyncAfter(deadline: .now() + UZBROJENIE_MS / 1000, execute: w)
    } else if !isDown { zegarUzbrojenia?.cancel(); zegarUzbrojenia = nil }
  }

  static func wykonaj(_ akcje: [MyszAkcja]) {
    // Także przy pustej liście: dotyk w 16 ms po puszczeniu z rozpędem kończy wyhamowanie bez żadnej akcji,
    // a zegar klatek ma wtedy stanąć od razu, nie przy następnej niepustej liście.
    defer { pilnujKlatek() }
    guard Tryb.teraz == .pulpit, !akcje.isEmpty, let mod = modulCG() ?? ostatniModul else { return }
    ostatniModul = mod
    func cg(_ u: CGPoint) -> CGPoint { punktCG(u, modul: mod) }
    for a in akcje {
      switch a {
      case let .klik(u, n):
        let p = cg(u)
        // Ponowne stuknięcie w nagrywane pole = [Wstaw]: klik połknięty, kursor w polu się nie przesuwa.
        if Dyktowanie.przedKlikiem(p, liczba: n) { log("pulpit: stuknięcie \(Int(p.x)),\(Int(p.y)) → dyktowanie (bez kliku)"); continue }
        mysz(.mouseMoved, p)
        mysz(.leftMouseDown, p, klik: n)
        mysz(.leftMouseUp, p, klik: n)
        log("pulpit: \(n == 2 ? "podwójne stuknięcie" : "stuknięcie") \(Int(p.x)),\(Int(p.y))")
        Dyktowanie.poKliku(p, liczba: n)        // stuknięcie w pole tekstowe włącza dyktowanie (sprawdzenie w tle)
      case let .uzbrojenie(u):
        Pierscien.pokaz(cg(u))
      case let .prawyKlik(u):
        Pierscien.schowaj()
        let p = cg(u)
        mysz(.mouseMoved, p)
        mysz(.rightMouseDown, p, .right, klik: 1)
        mysz(.rightMouseUp, p, .right, klik: 1)
        log("pulpit: prawy klik \(Int(p.x)),\(Int(p.y))")
      case let .przeciagStart(u):
        let p = cg(u)
        startPrzeciagu = p
        mysz(.mouseMoved, p)
        mysz(.leftMouseDown, p, klik: 1)
      case let .przeciag(u):
        let p = cg(u)
        Pierscien.pokaz(p)
        mysz(.leftMouseDragged, p, klik: 1)
      case let .przeciagKoniec(u):
        let p = cg(u)
        Pierscien.schowaj()
        mysz(.leftMouseUp, p, klik: 1)
        log("pulpit: przeciągnięcie \(Int(startPrzeciagu.x)),\(Int(startPrzeciagu.y)) → \(Int(p.x)),\(Int(p.y))")
      case let .kolko(u, dx, dy, faza):
        let p = cg(u)
        if faza == .poczatek { suma = (0, 0); mysz(.mouseMoved, p) }    // kółko trafia do okna pod kursorem
        suma.dx += dx; suma.dy += dy
        kolko(p, dx: dx, dy: dy, faza: faza)
        if faza == .wyhamowanieKoniec || (faza == .koniec && !gesty.wyhamowuje) {
          log("pulpit: przewinięcie \(Int(p.x)),\(Int(p.y)) Σdx=\(suma.dx) Σdy=\(suma.dy)" + (faza == .wyhamowanieKoniec ? " (z wyhamowaniem)" : ""))
        }
      case .koniecGestu:
        Pierscien.schowaj()
        oddajKursor(po: KURSOR_WRACA_PO)
      }
    }
  }
  /// Zegar klatek wyhamowania chodzi dokładnie wtedy, gdy GestyMyszy wyhamowuje (i tylko w trybie pulpitu).
  private static func pilnujKlatek() {
    if gesty.wyhamowuje && Tryb.teraz == .pulpit {
      if klatki == nil { klatki = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { _ in wykonaj(gesty.klatka()) } }
    } else if let k = klatki { k.invalidate(); klatki = nil }
  }

  /// Zdarzenie kółka w pikselach, ciągłe (jak gładzik), z fazą palca albo wyhamowania.
  private static func kolko(_ p: CGPoint, dx: Int, dy: Int, faza: FazaKolka) {
    let e = CGEvent(scrollWheelEvent2Source: zrodlo, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
    e?.location = p
    e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    let palec: CGScrollPhase? = faza == .poczatek ? .began : faza == .zmiana ? .changed : faza == .koniec ? .ended : nil
    let rozped: CGMomentumScrollPhase = faza == .wyhamowaniePoczatek ? .begin : faza == .wyhamowanie ? .continuous : faza == .wyhamowanieKoniec ? .end : .none
    e?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(palec?.rawValue ?? 0))
    e?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(rozped.rawValue))
    wyslij(e)
  }

  /// Kursor wraca na miejsce sprzed dotyku (bez zdarzenia: CGWarpMouseCursorPosition), chyba że w międzyczasie
  /// zaczął się nowy dotyk.
  static func oddajKursor(po s: Double) {
    powrot?.cancel(); powrot = nil
    guard KURSOR_WRACA, let k = kursorPrzed else { kursorPrzed = nil; return }
    let w = DispatchWorkItem { kursorPrzed = nil; powrot = nil; CGWarpMouseCursorPosition(k) }
    powrot = w
    DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
  }

  /// Wyjście z pulpitu (przycisk, sygnał, odłączenie) w środku gestu: gest zamknięty, kursor oddany od razu.
  static func przerwij() {
    zegarUzbrojenia?.cancel(); zegarUzbrojenia = nil
    wykonaj(gesty.przerwij())                // puszczony przycisk, domknięte przewijanie i wyhamowanie
    klatki?.invalidate(); klatki = nil
    Pierscien.schowaj()
    gesty = GestyMyszy(ekran: gesty.ekran)
    powrot?.cancel(); powrot = nil
    if KURSOR_WRACA, let k = kursorPrzed { CGWarpMouseCursorPosition(k) }
    kursorPrzed = nil
  }
}

/// Pierścień pod palcem: palec „uzbrojony” (przytrzymanie 500 ms) — puszczenie da prawy klik, ruch przeciągnie.
/// Obowiązkowy, bo moduł nie wibruje. Panel nie przyjmuje myszy, więc nie zasłania celu kliknięcia.
enum Pierscien {
  static let ROZMIAR: CGFloat = 64
  static var panel: NSPanel?
  static func pokaz(_ cg: CGPoint) {
    guard let primary = NSScreen.screens.first else { return }
    let p = panel ?? {
      let p = panelNaModule(poziom: .screenSaver, mysz: false)
      p.contentView = KoloPierscienia(frame: NSRect(x: 0, y: 0, width: ROZMIAR, height: ROZMIAR))
      panel = p
      return p
    }()
    // CG (y w dół od góry ekranu głównego) → Cocoa (y w górę).
    let c = NSPoint(x: cg.x, y: primary.frame.height - cg.y)
    p.setFrame(NSRect(x: c.x - ROZMIAR / 2, y: c.y - ROZMIAR / 2, width: ROZMIAR, height: ROZMIAR), display: true)
    p.stageFrontRegardless()
  }
  static func schowaj() { panel?.orderOut(nil) }
}
final class KoloPierscienia: NSView {
  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.insetBy(dx: 6, dy: 6)
    NSColor(white: 0, alpha: 0.45).setStroke()
    let cien = NSBezierPath(ovalIn: r)
    cien.lineWidth = 7
    cien.stroke()
    NSColor.white.setStroke()
    let kolo = NSBezierPath(ovalIn: r)
    kolo.lineWidth = 3.5
    kolo.stroke()
  }
}

/// Wspólne ustawienia małych paneli Ekranika na module: bez aktywacji, na każdym biurku, bez cienia.
func panelNaModule(poziom: NSWindow.Level, mysz: Bool) -> NSPanel {
  let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
  p.level = poziom
  p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
  p.ignoresMouseEvents = !mysz
  p.hidesOnDeactivate = false
  p.isOpaque = false
  p.backgroundColor = .clear
  p.hasShadow = false
  p.isMovable = false
  return p
}
let NAD_TABLICA = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

// MARK: - uchwyt na tablicy
/// Mała półprzezroczysta ikona w rogu tablicy. Przytrzymanie 800 ms → pulpit. Krótkie stuknięcie w róg trafia
/// do tablicy, jakby uchwytu nie było (UchwytLogika). Panel nie przyjmuje myszy — w trybie tablicy kursor i tak
/// nie wjeżdża na moduł.
enum Uchwyt {
  static var panel: NSPanel?
  static var widok: IkonaUchwytu?
  static var logika = UchwytLogika(strefa: wUlamkach(prostokatWRogu(UCHWYT_ROG, rozmiar: CGSize(width: UCHWYT_STREFA, height: UCHWYT_STREFA), margines: 0, ekran: CGSize(width: 800, height: 800)), ekran: CGSize(width: 800, height: 800)))
  static var zegar: DispatchWorkItem?

  static func pokaz(na ekran: NSRect) {
    // Pulpit jest ukryty: uchwyt tylko przy fladze eksperymentalnej (SIGUSR2 zostaje drogą deweloperską).
    guard !CALIBRATE, Tryb.teraz == .tablica, Flags.standard.pulpit else { return }
    let strefa = prostokatWRogu(UCHWYT_ROG, rozmiar: CGSize(width: UCHWYT_STREFA, height: UCHWYT_STREFA), margines: 0, ekran: ekran.size)
    logika.strefa = wUlamkach(strefa, ekran: ekran.size)
    let p = panel ?? {
      let p = panelNaModule(poziom: NAD_TABLICA, mysz: false)
      let v = IkonaUchwytu(frame: NSRect(x: 0, y: 0, width: UCHWYT_STREFA, height: UCHWYT_STREFA))
      p.contentView = v
      widok = v; panel = p
      return p
    }()
    p.setFrame(doCocoa(strefa, modul: ekran), display: true)
    p.stageFrontRegardless()
  }
  static func schowaj() {
    zegar?.cancel(); zegar = nil
    logika.zeruj()
    widok?.wcisniety = false
    panel?.orderOut(nil)
  }

  /// true = dotyk zatrzymany przez uchwyt (tablica dostanie go później albo wcale).
  static func dotyk(isDown: Bool, x: Double, y: Double) -> Bool {
    guard !CALIBRATE, panel?.isVisible == true else { return false }
    let byloCzeka = logika.czeka
    let d = logika.dotyk(isDown: isDown, x: x, y: y, t: Touch.now())
    if logika.czeka != byloCzeka { widok?.wcisniety = logika.czeka }
    if logika.czeka && !byloCzeka {
      let w = DispatchWorkItem { if logika.zegar(t: Touch.now()) { widok?.wcisniety = false; Pulpit.enterDesktop("uchwyt") } }
      zegar?.cancel(); zegar = w
      DispatchQueue.main.asyncAfter(deadline: .now() + UCHWYT_TRZYMANIE_MS / 1000, execute: w)
    } else if !logika.czeka { zegar?.cancel(); zegar = nil }
    switch d {
    case .przepusc: return false
    case .zatrzymaj: return true
    case let .powtorz(lista):
      for e in lista { Touch.handle(isDown: e.isDown, x: e.x, y: e.y, zPowtorki: true) }
      return true
    case .wlacz:
      widok?.wcisniety = false
      Pulpit.enterDesktop("uchwyt")
      return true
    }
  }
}

/// Ikona uchwytu: zaokrąglony kwadrat z symbolem okna, wyraźniejszy, gdy palec go trzyma.
final class IkonaUchwytu: NSView {
  var wcisniety = false { didSet { if wcisniety != oldValue { needsDisplay = true } } }
  override func draw(_ dirtyRect: NSRect) {
    let r = NSRect(x: (bounds.width - UCHWYT_IKONA) / 2, y: (bounds.height - UCHWYT_IKONA) / 2, width: UCHWYT_IKONA, height: UCHWYT_IKONA)
    NSColor(white: 0.12, alpha: wcisniety ? 0.95 : 0.55).setFill()
    NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
    NSColor(white: 1, alpha: wcisniety ? 0.95 : 0.6).setStroke()
    let okno = NSBezierPath(roundedRect: r.insetBy(dx: 7, dy: 8), xRadius: 2, yRadius: 2)
    okno.lineWidth = 1.5
    okno.stroke()
    let pasek = NSBezierPath()
    pasek.move(to: NSPoint(x: r.minX + 7, y: r.maxY - 11)); pasek.line(to: NSPoint(x: r.maxX - 7, y: r.maxY - 11))
    pasek.lineWidth = 1.5
    pasek.stroke()
  }
}

// MARK: - przycisk „Tablica” na pulpicie
/// Pigułka zawsze na wierzchu w rogu modułu. Dotyk obsługuje Pulpit.przechwyc (bez zdarzeń myszy); prawdziwą
/// myszą też da się ją kliknąć (panel bez aktywacji, więc nie zabiera fokusu aplikacji).
enum PrzyciskTablica {
  static var panel: NSPanel?
  static var widok: PigulkaTablica?
  static var strefa = CGRect.zero          // ułamki ekranu, z zapasem

  static func pokaz(na ekran: NSRect) {
    let r = prostokatWRogu(PRZYCISK_ROG, rozmiar: PRZYCISK_ROZMIAR, margines: PRZYCISK_MARGINES, ekran: ekran.size)
    strefa = wUlamkach(r.insetBy(dx: -PRZYCISK_ZAPAS, dy: -PRZYCISK_ZAPAS), ekran: ekran.size)
    let p = panel ?? {
      let p = panelNaModule(poziom: .screenSaver, mysz: true)
      let v = PigulkaTablica(frame: NSRect(origin: .zero, size: PRZYCISK_ROZMIAR))
      p.contentView = v
      widok = v; panel = p
      return p
    }()
    p.setFrame(doCocoa(r, modul: ekran), display: true)
    p.stageFrontRegardless()
  }
  static func schowaj() { widok?.wcisniety = false; panel?.orderOut(nil) }
  static func trafia(x: Double, y: Double) -> Bool { panel?.isVisible == true && strefa.contains(CGPoint(x: x, y: y)) }
  static func podswietl(_ on: Bool) { widok?.wcisniety = on }
}

final class PigulkaTablica: NSView {
  var wcisniety = false { didSet { if wcisniety != oldValue { needsDisplay = true } } }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { wcisniety = true }
  override func mouseUp(with event: NSEvent) {
    wcisniety = false
    if bounds.contains(convert(event.locationInWindow, from: nil)) { Pulpit.exitDesktop("przycisk Tablica (mysz)") }
  }
  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.insetBy(dx: 1, dy: 1)
    NSColor(white: 0.1, alpha: wcisniety ? 1 : 0.85).setFill()
    NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
    NSColor(white: 1, alpha: 0.25).setStroke()
    let obrys = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
    obrys.lineWidth = 1
    obrys.stroke()
    let napis = NSAttributedString(string: "Tablica", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.white])
    let s = napis.size()
    napis.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
  }
}

/// Krótki napis na środku ekranu modułu (ponad tablicą), np. o brakującej zgodzie. Znika sam po 3 s.
enum Komunikat {
  static var panel: NSPanel?
  static var ukryj: DispatchWorkItem?
  static func pokaz(_ tekst: String, na ekran: NSRect, sekundy: Double = 3) {
    let p = panel ?? { let p = panelNaModule(poziom: NAD_TABLICA, mysz: false); panel = p; return p }()
    let l = NSTextField(labelWithString: tekst)
    l.font = .systemFont(ofSize: 22, weight: .semibold)
    l.textColor = .white
    l.alignment = .center
    let pad: CGFloat = 20, size = l.intrinsicContentSize
    let w = min(ekran.width - 40, size.width + 2 * pad), h = size.height + 2 * pad
    let tlo = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
    tlo.wantsLayer = true
    tlo.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
    tlo.layer?.cornerRadius = 14
    l.frame = NSRect(x: pad, y: pad, width: w - 2 * pad, height: size.height)
    tlo.addSubview(l)
    p.contentView = tlo
    p.setFrame(NSRect(x: ekran.midX - w / 2, y: ekran.midY - h / 2, width: w, height: h), display: true)
    p.stageFrontRegardless()
    ukryj?.cancel()
    let w2 = DispatchWorkItem { panel?.orderOut(nil) }
    ukryj = w2
    DispatchQueue.main.asyncAfter(deadline: .now() + sekundy, execute: w2)
  }
}
