// Autopilot Glauki, etap 1, pakiet F2-APP (projekt autopilota §3): pływająca sowa — położenie i zapis pozycji per układ ekranów (krawędzie, brak ekranu, strefa
// widgetu, rozdzielczość, odłączenie monitora, dwa ekrany), strona pigułki i dymku, upuszczenie na wcięcie; automat
// pola „mów albo pisz” (klik-start, pisanie kasuje, Enter, Esc oddaje klawiaturę, linia podpowiedzi); widoczność
// (schowana, oczekujące) i pigułka / menu. Ekrany zmyślone.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let mainScreen = GlaukaFloatScreen(id: "AAA", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                           visible: CGRect(x: 0, y: 70, width: 1512, height: 875), isMain: true)
/// Drugi ekran po prawej, inna skala (punkty 2560 × 1440 przy 1×) i wyżej.
private let side = GlaukaFloatScreen(id: "BBB", frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                                     visible: CGRect(x: 1512, y: 0, width: 2560, height: 1415))
/// Skorupa widgetu w spoczynku przy wcięciu ekranu głównego.
private let shell = CGRect(x: 600, y: 945, width: 312, height: 37)

struct GlaukaFloatPlacementTests {
  typealias P = GlaukaFloatPlacement

  @Test func brakZapisuToPrawyDolnyRogEkranuGlownego() {
    let o = P.restore(saved: nil, screens: [side, mainScreen])
    #expect(o == CGPoint(x: 1512 - 24 - 52, y: 70 + 24), "prawy dolny róg obszaru (nad Dockiem)")
    #expect(P.defaultOrigin([]) == .zero)
  }

  @Test func krawedzieDociskaDoObszaruEkranu() {
    let s = [mainScreen]
    #expect(P.clamp(CGPoint(x: -100, y: -100), screens: s) == CGPoint(x: 8, y: 78), "lewy dolny róg, nad Dockiem")
    #expect(P.clamp(CGPoint(x: 5000, y: 5000), screens: s) == CGPoint(x: 1512 - 8 - 52, y: 945 - 8 - 56), "prawy górny")
    let mid = CGPoint(x: 700, y: 400)
    #expect(P.clamp(mid, screens: s) == mid, "w środku bez zmian")
  }

  @Test func nigdyPodSkorupaWidgetu() {
    let o = P.clamp(CGPoint(x: 700, y: 930), screens: [mainScreen], avoid: [shell])
    #expect(!P.rect(o).intersects(shell), "wypchnięta spod skorupy")
    #expect(o.y == shell.minY - 8 - 56 && o.x == 700)
    // Obok skorupy (z boku) — bez zmian, jeśli nie nachodzi.
    let beside = CGPoint(x: 100, y: 860)
    #expect(P.clamp(beside, screens: [mainScreen], avoid: [shell]) == beside)
  }

  @Test func zapisPerUkladEkranowIZmianaRozdzielczosci() throws {
    var mem = GlaukaFloatMemory()
    let two = P.layoutKey([mainScreen, side]), one = P.layoutKey([mainScreen])
    #expect(two == P.layoutKey([side, mainScreen]), "kolejność ekranów nie zmienia klucza")
    #expect(two != one)
    mem.save(CGPoint(x: 3000, y: 600), layout: two)
    mem.save(CGPoint(x: 300, y: 300), layout: one)
    #expect(mem.position(layout: two) == CGPoint(x: 3000, y: 600))
    #expect(mem.position(layout: one) == CGPoint(x: 300, y: 300))
    // Restart: pamięć z JSON.
    let back = GlaukaFloatMemory.decode(mem.encoded())
    #expect(back == mem)
    #expect(GlaukaFloatMemory.decode(Data("śmieci".utf8)) == GlaukaFloatMemory(), "śmieci = pusta pamięć")
    // Zmiana rozdzielczości (ten sam ekran, mniejszy): klucz bez zmian, miejsce dociśnięte.
    let small = GlaukaFloatScreen(id: "AAA", frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                                  visible: CGRect(x: 0, y: 0, width: 1280, height: 775), isMain: true)
    #expect(P.layoutKey([small]) == one)
    let o = P.restore(saved: CGPoint(x: 1250, y: 300), screens: [small])
    #expect(o == CGPoint(x: 1280 - 8 - 52, y: 300))
  }

  @Test func odlaczonyMonitorIDwaEkrany() {
    // Sowa na drugim ekranie; monitor odłączony → środek poza ekranami → róg ekranu głównego.
    let away = CGPoint(x: 3000, y: 600)
    #expect(P.restore(saved: away, screens: [mainScreen, side]) == away, "dwa ekrany: zostaje na drugim")
    #expect(P.restore(saved: away, screens: [mainScreen]) == P.defaultOrigin([mainScreen]))
    // Dociśnięcie na drugim ekranie liczy się do JEGO obszaru (inna skala, inny rozmiar).
    #expect(P.clamp(CGPoint(x: 5000, y: 1430), screens: [mainScreen, side]) == CGPoint(x: 1512 + 2560 - 8 - 52, y: 1415 - 8 - 56))
    // Sowa „między” ekranami (poza obydwoma) idzie na najbliższy.
    #expect(P.screen(for: CGPoint(x: 1500, y: 1200), [mainScreen, side])?.id == "BBB")
  }

  @Test func pigulkaIDymekWStroneZMiejscem() {
    let s = [mainScreen]
    let middle = P.opening(CGPoint(x: 700, y: 500), screens: s)
    #expect(!middle.pillLeft && !middle.bubbleAbove, "środek: w prawo i w dół")
    let right = P.opening(CGPoint(x: 1400, y: 500), screens: s)
    #expect(right.pillLeft, "przy prawej krawędzi pigułka w lewo (lustro)")
    let bottom = P.opening(P.defaultOrigin(s), screens: s)
    #expect(bottom.pillLeft && bottom.bubbleAbove, "miejsce domyślne: w lewo i w górę")
    // Dymek nad sową nie nachodzi na skorupę: tuż pod skorupą jest mało miejsca w górę → dymek w dół.
    let underShell = P.opening(CGPoint(x: 700, y: 880), screens: s, avoid: [shell])
    #expect(!underShell.bubbleAbove)
  }

  @Test func upuszczenieNaWciecie() {
    #expect(P.isDrop(CGPoint(x: 740, y: 940), band: shell), "środek sowy w pasie")
    #expect(P.isDrop(CGPoint(x: 740, y: 905), band: shell), "do 24 pt pod pasem też")
    #expect(!P.isDrop(CGPoint(x: 740, y: 500), band: shell))
    #expect(!P.isDrop(CGPoint(x: 740, y: 940), band: .zero), "bez widgetu nie ma celu")
  }

  @Test func pamiecSchowaniaIPrzepelnienie() {
    var m = GlaukaFloatMemory()
    m.hidden = true
    for i in 0..<30 { m.save(CGPoint(x: i, y: i), layout: "L\(i)") }
    #expect(m.positions.count == GlaukaFloatMemory.maxLayouts && m.position(layout: "L29") != nil)
    #expect(GlaukaFloatMemory.decode(m.encoded()).hidden)
    let d = UserDefaults(suiteName: "glauka-float-test-\(UUID().uuidString)")!
    m.store(d)
    #expect(GlaukaFloatMemory.load(d) == m, "przeżywa restart")
  }

  @Test func pigulkaIMenu() {
    // Z4a/e: Look tylko przy usłudze ze szkicem (`draft = 1`); stara usługa bez Look.
    #expect(GlaukaFloatFlags.pill(look: false).map(\.title) == ["Write", "Speak"], "runda 3: tylko pisz i mów")
    #expect(GlaukaFloatFlags.pill(look: true).map(\.title) == ["Write", "Speak"])
    // Z4b: skrót z ustawień, przy Off samo „Look”; skrót osobno (przygaszony mono).
    #expect(GlaukaFloatPillItem.look.title(lookKey: "⌃⌥G") == "Look ⌃⌥G")
    #expect(GlaukaFloatPillItem.look.title(lookKey: nil) == "Look")
    #expect(GlaukaFloatPillItem.look.key(lookKey: "⌥V") == "⌥V" && GlaukaFloatPillItem.talk.key(lookKey: "⌥V") == nil)
    let menu = GlaukaFloatFlags.menu(muted: false)
    #expect(menu.map(\.title) == ["Talk", "Agent Gallery…", "Mute voice", "Hide Glauka"])
    // Z4d: Look po Talk na tych samych warunkach co w pigułce.
    #expect(GlaukaFloatFlags.menu(muted: false, look: true, lookKey: "⌥V").map(\.title)
      == ["Talk", "Look ⌥V", "Agent Gallery…", "Mute voice", "Hide Glauka"])
    #expect(GlaukaFloatFlags.menu(muted: true, look: true, lookKey: nil).map(\.title)[1] == "Look")
    let allOn = menu.allSatisfy { $0.enabled }
    #expect(allOn, "F4-APP: Agent Gallery… otwiera okno Agent Gallery")
  }
}

struct GlaukaFloatLookTests {
  /// Z12a: przy otwartym dymku odpowiedzi bez pigułki ołówek | fala.
  @Test func wyborZnikaPrzyOdpowiedzi() {
    #expect(GlaukaFloatFlags.showsChoice(hasReply: false))
    #expect(!GlaukaFloatFlags.showsChoice(hasReply: true))
  }

  /// Z11b/c: słowa na żywo jako zwykły tekst, „Listening…” przygaszone, ostrzeżenie pomarańczowe; segmenty PL EN.
  @Test func polePodpowiedzIJezyk() {
    #expect(GlaukaInputHint.make(hearWarning: nil, heard: nil) == (GlaukaInputHint.idle, .idle))
    #expect(GlaukaInputHint.make(hearWarning: nil, heard: "  ") == (GlaukaInputHint.idle, .idle))
    #expect(GlaukaInputHint.make(hearWarning: nil, heard: "what is Docs") == ("what is Docs", .live))
    #expect(GlaukaInputHint.make(hearWarning: "I can't hear you · Mic", heard: "x").tone == .warning)
    #expect(GlaukaInputHint.langSegments("en").map(\.label) == ["PL", "EN"])
    #expect(GlaukaInputHint.langSegments("en").map(\.on) == [false, true])
    #expect(GlaukaInputHint.langSegments("pl").map(\.on) == [true, false])
  }
}

struct GlaukaFloatFieldTests {
  /// Klik w sowę: mikrofon od razu, kursor w polu; słowa na żywo; drugi klik wysyła.
  @Test func klikStartIDrugiKlikWysyla() {
    var c = GlaukaConversation()
    let fx = c.tapOwl(listen: true)
    #expect(c.phase == .recording && fx.contains(.startRecording) && fx.contains(.focusText))
    #expect(GlaukaFloatHint.line(c) == "↵ send · esc cancel · type to write instead")
    #expect(c.tapOwl(listen: true) == [.stopRecording] && c.phase == .transcribing)
  }

  @Test func pisanieKasujeNagranie() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.typedWhileRecording("t") == [.cancelRecording, .focusText])
    #expect(c.phase == .typing && c.micOffByTyping && c.draft == "t")
    #expect(GlaukaFloatHint.line(c) == "Mic is off while you type")
    c.draft = "tell Deck to run the tests"
    let sent = c.submit()
    #expect(sent.first == .releaseText && !c.micOffByTyping, "Enter wysyła i oddaje klawiaturę")
  }

  @Test func enterKonczyNagranie() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.submit() == [.stopRecording] && c.phase == .transcribing)
  }

  @Test func escZamykaIOddajeKlawiature() {
    var r = GlaukaConversation()
    _ = r.tapOwl(listen: true)
    #expect(r.close() == [.cancelRecording, .releaseText] && !r.isOpen)
    var t = GlaukaConversation()
    _ = t.tapOwl(listen: true)
    _ = t.typedWhileRecording("x")
    #expect(t.close() == [.releaseText] && !t.micOffByTyping)
  }

  @Test func bezKlikStartTylkoKapsula() {
    var c = GlaukaConversation()
    #expect(c.tapOwl(listen: false).isEmpty && c.phase == .choose, "„Click starts listening” wyłączone")
    #expect(c.pencil() == [.focusText] && c.phase == .typing, "Type w pigułce")
    #expect(GlaukaFloatHint.line(c) == nil)
  }
}
