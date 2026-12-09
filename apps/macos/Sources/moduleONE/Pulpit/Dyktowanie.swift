// Dyktowanie po stuknięciu w pole tekstowe w trybie Pulpit (specyfikacja trybu Pulpit §2.3, kroki 7–10).
// Przebieg: stuknięcie palcem (Mysz.wykonaj) → po 150 ms w tle odczyt pola z fokusem przez Dostępność (AX) →
// pigułka na module i nagrywanie (AVAudioEngine → 16 kHz mono s16 w pamięci) → [Wstaw] / limit 29 s /
// ponowne stuknięcie w pole → POST /api/commander/transcribe do dockd (zapas: whisper-cli) → wstawienie
// (AX z weryfikacją, zapas schowek + ⌘V) albo tylko schowek, gdy fokus się zmienił.
// AX i HTTP nigdy na wątku głównym, zawsze z limitami czasu. W logu tylko długości i czasy — nigdy treść
// dyktowania ani schowka. Czysta logika: DyktowanieLogika.swift, schowek: Schowek.swift.
import Cocoa
import AVFoundation
import Carbon.HIToolbox      // IsSecureEventInputEnabled

/// Wyłącznik całego dyktowania.
let DYKTOWANIE = true
/// Gdy dockd nie odpowiada albo nie ma whispera (503): whisper-cli uruchamiany bezpośrednio (wariant B).
let DYKT_ZAPAS_WHISPER = true
/// Po tylu ms od kliknięcia czytamy fokus: aplikacja musi zdążyć przenieść go na pole.
let DYKT_OPOZNIENIE_MS = 150.0
/// Po tylu sekundach od ⌘V przywracamy schowek (aplikacja musi zdążyć wkleić).
let DYKT_PRZYWROC_S = 0.5
/// Kopia schowka przed ⌘V (w tle) najwyżej tyle sekund i tyle bajtów; dłużej albo więcej — bez ⌘V, tekst tylko
/// do schowka. Po sekundzie użytkownik mógł już przejść gdzie indziej, a schowka bez kopii nie przywrócimy.
let DYKT_SCHOWEK_LIMIT_S = 1.0
let DYKT_SCHOWEK_LIMIT_B = 64 << 20

enum Dyktowanie {
  typealias Stan = StanDyktowania          // DyktowanieLogika.swift
  static var stan = Stan.nic
  /// Każdy start i każde anulowanie podbija numer: wynik z tła ze starym numerem jest ignorowany.
  static var pokolenie = 0
  static let kolejkaAX = DispatchQueue(label: "ekranik.dyktowanie.ax", qos: .userInitiated)
  static let kolejkaWhisper = DispatchQueue(label: "ekranik.dyktowanie.whisper", qos: .userInitiated)
  /// Tylko kopia schowka ogólnego przed ⌘V (odczyt potrafi czekać na inną aplikację).
  static let kolejkaSchowka = DispatchQueue(label: "ekranik.dyktowanie.schowek", qos: .userInitiated)
  static var pole: AXUIElement?
  static var opis = OpisPola()
  static var aplikacja = "?"               // bundle id, do logu
  static var startAt = 0.0                 // ms (Touch.now): start nagrania
  static var zegar: Timer?
  static var polknietyAt = -1e12           // ostatni klik połknięty jako [Wstaw]
  static var nagrywarka: Nagrywarka?
  static var zadanie: URLSessionDataTask?
  static var whisper: WhisperLokalny?
  static var transkrypcjaAt = 0.0
  static let sesja = sesjaDockd()
  /// Tylko kolejkaAX: aplikacje, którym już raz włączyliśmy pełne drzewo AX.
  static var obudzone = Set<pid_t>()

  // MARK: zaczepy z Mysz.wykonaj (tylko stuknięcia palcem w trybie pulpitu)
  /// Przed wysłaniem kliku: true = klik połknięty (ponowne stuknięcie w nagrywane pole działa jak [Wstaw]).
  static func przedKlikiem(_ p: CGPoint, liczba: Int) -> Bool {
    guard DYKTOWANIE, Tryb.teraz == .pulpit else { return false }
    let t = Touch.now()
    if liczba >= 2 && t - polknietyAt < 500 { return true }     // druga połowa podwójnego stuknięcia w pole
    // Podwójne stuknięcie (zaznaczenie słowa) przed końcem sprawdzania pola po pierwszym: sprawdzenie unieważnione,
    // dyktowanie nie startuje.
    if liczba >= 2 && stan == .nic { pokolenie += 1 }
    let etap = etapDyktowania(stan)
    let wPolu = opis.ramka.map { $0.insetBy(dx: -DYKT_TOLERANCJA, dy: -DYKT_TOLERANCJA).contains(p) } ?? false
    switch reakcjaNaKlik(etap: etap, wPolu: wPolu, liczba: liczba, msOdStartu: t - startAt) {
    case .przepusc: return false
    case .wstaw: polknietyAt = t; zakonczNagranie("stuknięcie w pole"); return true
    case .anulujIPrzepusc: anuluj("stuknięcie poza polem", komunikat: "Anulowano"); return false
    case .anulujCichoIPrzepusc: anuluj("podwójne stuknięcie", komunikat: nil); return false
    }
  }
  /// Po wysłaniu pojedynczego kliku: czy palec stuknął w pole tekstowe (sprawdzenie w tle).
  static func poKliku(_ p: CGPoint, liczba: Int) {
    guard DYKTOWANIE, Tryb.teraz == .pulpit, liczba == 1, stan == .nic, let mod = Mysz.modulCG() else { return }
    pokolenie += 1
    let gen = pokolenie
    kolejkaAX.asyncAfter(deadline: .now() + DYKT_OPOZNIENIE_MS / 1000) {
      var f = czytajFokus()
      if f.map({ klasyfikujPole(rola: $0.1.rola, podrola: $0.1.podrola, edytowalne: $0.1.edytowalne, wartoscUstawialna: $0.1.wartoscUstawialna) == .inne }) ?? true,
         obudzAplikacje(f?.1.pid) {
        Thread.sleep(forTimeInterval: 0.25)     // drzewo AX Chromium/Electron buduje się asynchronicznie
        f = czytajFokus()
      }
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .nic, Tryb.teraz == .pulpit else { return }
        guard let f else { return }
        let (el, o) = f
        let d = decyzjaStartu(o, punkt: p, modul: mod, secureInput: IsSecureEventInputEnabled(), wlasnyPid: getpid())
        let app = NSRunningApplication(processIdentifier: o.pid)?.bundleIdentifier ?? "?"
        guard d == .start else {
          // Brak pigułki to też informacja: log tylko wtedy, gdy to było prawie pole (hasło, Secure Input, ramka).
          if case let .nie(powod) = d, !powod.hasPrefix("nie pole") { log("dyktowanie: bez startu — \(powod) (\(app))") }
          return
        }
        zacznij(el, o, app)
      }
    }
  }

  // MARK: AX (tylko kolejkaAX)
  /// Element z fokusem w całym systemie i jego opis. Limit 0,5 s na wywołanie: zawieszona aplikacja nie blokuje.
  static func czytajFokus() -> (AXUIElement, OpisPola)? {
    let sys = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(sys, 0.5)
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &v) == .success,
          let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    let el = v as! AXUIElement
    AXUIElementSetMessagingTimeout(el, 0.5)
    var o = OpisPola()
    o.rola = axTekst(el, kAXRoleAttribute)
    o.podrola = axTekst(el, kAXSubroleAttribute)
    var b: DarwinBoolean = false
    o.wartoscUstawialna = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &b) == .success && b.boolValue
    var e: CFTypeRef?
    o.edytowalne = AXUIElementCopyAttributeValue(el, "AXEditable" as CFString, &e) == .success && (e as? Bool) == true
    o.ramka = Evict.axFrame(el)
    var pid: pid_t = 0
    AXUIElementGetPid(el, &pid)
    o.pid = pid
    return (el, o)
  }
  static func axTekst(_ el: AXUIElement, _ atr: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, atr as CFString, &v) == .success else { return nil }
    return v as? String
  }
  /// Chromium i Electron pokazują pole z fokusem dopiero po włączeniu pełnego drzewa AX. Raz na proces
  /// (AXEnhancedUserInterface potrafi spowolnić animacje okien Chrome). true = właśnie obudzone, warto ponowić odczyt.
  static func obudzAplikacje(_ znanyPid: pid_t?) -> Bool {
    var pid = znanyPid ?? 0
    if pid == 0 {
      let sys = AXUIElementCreateSystemWide()
      var v: CFTypeRef?
      guard AXUIElementCopyAttributeValue(sys, kAXFocusedApplicationAttribute as CFString, &v) == .success,
            let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return false }
      AXUIElementGetPid(v as! AXUIElement, &pid)
    }
    guard pid > 0, pid != getpid(), !obudzone.contains(pid), let ra = NSRunningApplication(processIdentifier: pid) else { return false }
    let electron = ra.bundleURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) } ?? false
    guard let atr = atrybutBudzacy(rodzajAplikacji(bundleId: ra.bundleIdentifier, maElectron: electron)) else { return false }
    obudzone.insert(pid)
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    return AXUIElementSetAttributeValue(app, atr as CFString, kCFBooleanTrue) == .success
  }

  // MARK: start i nagrywanie
  static func zacznij(_ el: AXUIElement, _ o: OpisPola, _ app: String) {
    pole = el; opis = o; aplikacja = app
    log("dyktowanie: pole \(o.rola ?? "?")\(o.podrola.map { "/" + $0 } ?? "") \(app)")
    switch Mikrofon.stan() {
    case .brak:
      log("dyktowanie: brak mikrofonu (brak urządzenia wejścia audio)")
      pokazKomunikat("Brak mikrofonu")
    case .odmowa:
      log("dyktowanie: brak zgody Mikrofon — Ustawienia systemowe → Prywatność i ochrona → Mikrofon → Ekranik")
      pokazKomunikat("Brak zgody na mikrofon")
    case .nieznany:
      stan = .czekaNaZgode
      let gen = pokolenie
      Pigulka.pokaz(.zgoda, pole: o.ramka)
      AVCaptureDevice.requestAccess(for: .audio) { ok in
        DispatchQueue.main.async {
          guard gen == pokolenie, stan == .czekaNaZgode, Tryb.teraz == .pulpit else { return }
          stan = .nic
          if ok { nagrywaj() } else { log("dyktowanie: zgoda Mikrofon odrzucona"); pokazKomunikat("Brak zgody na mikrofon") }
        }
      }
    case .ok:
      nagrywaj()
    }
  }

  /// Start mikrofonu w tle (Nagrywarka ma własną kolejkę), potem pigułka i zegar. Anulowanie w trakcie startu
  /// (pokolenie) zatrzymuje nagrywarkę — jej kolejka jest szeregowa, więc stop idzie po starcie.
  static func nagrywaj() {
    let n = Nagrywarka()
    let gen = pokolenie
    n.poziom = { v in DispatchQueue.main.async { if gen == pokolenie, stan == .nagrywa { Pigulka.poziom(v) } } }
    n.restart = { k in DispatchQueue.main.async { if gen == pokolenie { log("dyktowanie: wejście audio się zmieniło — mikrofon uruchomiony ponownie (\(k))") } } }
    n.zerwane = { powod in
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .nagrywa || stan == .uruchamia else { return }
        log("dyktowanie: mikrofon przerwał (\(powod))")
        anuluj("zmiana wejścia audio", komunikat: "Mikrofon się zmienił")
      }
    }
    nagrywarka = n
    stan = .uruchamia
    n.start { w in
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .uruchamia else { return }      // anulowane w trakcie startu
        switch w {
        case .ok: break
        case .brakWejscia:
          n.stop(); nagrywarka = nil; stan = .nic
          log("dyktowanie: brak mikrofonu (wejście audio bez kanałów)")
          pokazKomunikat("Brak mikrofonu"); return
        case let .blad(opis):
          n.stop(); nagrywarka = nil; stan = .nic
          log("dyktowanie: mikrofon nie ruszył (\(opis))")
          pokazKomunikat("Mikrofon nie działa"); return
        }
        stan = .nagrywa
        startAt = Touch.now()
        // Bez pigułki (moduł właśnie zniknął) nie nagrywamy: nagranie bez przycisków szłoby do limitu 29 s.
        guard Pigulka.pokaz(.nagrywa(0, 0), pole: opis.ramka) else { anuluj("pigułki nie da się pokazać", komunikat: nil); return }
        zegar?.invalidate()
        zegar = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
          guard stan == .nagrywa else { return }
          let s = (Touch.now() - startAt) / 1000
          if s >= DYKT_LIMIT_S { zakonczNagranie("limit \(Int(DYKT_LIMIT_S)) s"); return }
          Pigulka.czas(s)
        }
      }
    }
  }

  /// [Wstaw], limit 29 s albo ponowne stuknięcie w pole: koniec nagrania i transkrypcja.
  /// Zatrzymanie silnika, WAV i JSON z base64 (ok. 1,2 MB dla 29 s) — w tle, na kolejce nagrywarki.
  static func zakonczNagranie(_ powod: String) {
    guard stan == .nagrywa, let n = nagrywarka else { return }
    zegar?.invalidate(); zegar = nil
    nagrywarka = nil
    stan = .transkrybuje
    Pigulka.pokaz(.transkrybuje, pole: opis.ramka)
    let gen = pokolenie
    let adres = adresTranskrypcji(strona: pageURL)
    n.stop { probki in
      let s = Double(probki.count) / Double(DYKT_HZ)
      let db = szczytGlosnosciDb(probki)
      let ocena = ocenaNagrania(sekundy: s, szczytDb: db)
      let dane = ocena == .mowa ? wav(probki) : nil
      let zad = dane.flatMap { d in adres.map { zadanieTranskrypcji(adres: $0, wavDane: d) } }
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .transkrybuje else { return }
        log("dyktowanie: nagranie \(fmt1(s)) s, szczyt \(Int(db.rounded())) dBFS (\(powod))")
        switch ocena {
        case .zaKrotkie: stan = .nic; pokazKomunikat("Za krótkie nagranie")
        case .cisza: stan = .nic; pokazKomunikat("Nie usłyszałem mowy")
        case .mowa: if let dane { transkrybuj(dane, zad) }
        }
      }
    }
  }

  // MARK: transkrypcja
  /// `zad` = gotowe żądanie do dockd (nil: adres strony tablicy nie jest lokalny — wtedy jak brak dockd).
  static func transkrybuj(_ dane: Data, _ zad: URLRequest?) {
    let gen = pokolenie
    transkrypcjaAt = Touch.now()
    guard let zad else {
      log("dyktowanie: strona tablicy poza 127.0.0.1 — nagranie nie idzie do dockd")
      if DYKT_ZAPAS_WHISPER { zapasWhisper(dane, gen: gen, powod: .brakDockd) } else { zakonczTranskrypcje(.brakDockd, gen: gen, zrodlo: "dockd") }
      return
    }
    zadanie = wyslijDoTranskrypcji(zad, sesja: sesja) { w in
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .transkrybuje else { return }
        zadanie = nil
        if DYKT_ZAPAS_WHISPER && w.zapasWhisper { zapasWhisper(dane, gen: gen, powod: w); return }
        zakonczTranskrypcje(w, gen: gen, zrodlo: "dockd")
      }
    }
  }
  /// Wariant B: whisper-cli bezpośrednio (dockd nie działa albo nie ma whispera). Ścieżki tylko bezwzględne:
  /// spod launchd PATH jest ubogi.
  static func zapasWhisper(_ dane: Data, gen: Int, powod: WynikTranskrypcji) {
    let ust = FileManager.default.contents(atPath: (NSHomeDirectory() as NSString).appendingPathComponent(".modular-context/dock/settings.json"))
    guard let bin = sciezkaWhispera(ustawienia: ust) else { zakonczTranskrypcje(powod, gen: gen, zrodlo: "dockd"); return }
    let w = WhisperLokalny(bin: bin, model: modelWhispera())
    guard w.dostepny else {
      log("dyktowanie: zapas whisper-cli niedostępny (\(bin) albo model)")
      zakonczTranskrypcje(powod, gen: gen, zrodlo: "dockd"); return
    }
    log("dyktowanie: dockd — \(powod.komunikat); próbuję whisper-cli bezpośrednio")
    whisper = w
    kolejkaWhisper.async {
      let wynik = w.transkrybuj(dane)
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .transkrybuje else { return }
        whisper = nil
        zakonczTranskrypcje(wynik, gen: gen, zrodlo: "whisper-cli")
      }
    }
  }
  static func zakonczTranskrypcje(_ w: WynikTranskrypcji, gen: Int, zrodlo: String) {
    let s = (Touch.now() - transkrypcjaAt) / 1000
    guard case let .tekst(t) = w else {
      log("dyktowanie: transkrypcja \(fmt1(s)) s (\(zrodlo)) — \(w.komunikat)")
      stan = .nic
      if w == .anulowane { Pigulka.schowaj() } else { pokazKomunikat(w.komunikat) }
      return
    }
    wstaw(t, czas: s, zrodlo: zrodlo)
  }

  // MARK: wstawianie
  static func wstaw(_ tekst: String, czas: Double, zrodlo: String) {
    stan = .wstawia
    let gen = pokolenie
    guard let el = pole else { tylkoSchowek(tekst, czas: czas, zrodlo: zrodlo, powod: "brak pola"); return }
    kolejkaAX.async {
      let teraz = czytajFokus()?.0
      let tenSam = teraz.map { CFEqual($0, el) } ?? false
      let przed = tenSam ? axTekst(el, kAXValueAttribute) : nil
      var sposob = sposobWstawienia(tenSamFokus: tenSam, wartoscCzytelna: przed != nil)
      if sposob == .ax {
        let zazn = axTekst(el, kAXSelectedTextAttribute)
        let rc = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, tekst as CFString)
        var ok = false
        let t0 = Date()
        if rc == .success {
          // Pola webowe (Chromium: drzewo AX idzie z procesu strony) aktualizują wartość asynchronicznie. Za krótkie
          // czekanie = ⌘V po udanym AX = tekst dwa razy, więc odczyt co 50 ms aż do DYKT_WERYFIKACJA_S.
          while true {
            if wstawienieAXUdane(przed: przed, po: axTekst(el, kAXValueAttribute), zaznaczonePrzed: zazn, tekst: tekst) { ok = true; break }
            if Date().timeIntervalSince(t0) >= DYKT_WERYFIKACJA_S { break }
            Thread.sleep(forTimeInterval: 0.05)
          }
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let opisAX = rc == .success ? "przyjął" : "odrzucił", wynikAX = ok ? "wartość zmieniona po \(ms) ms" : "wartość bez zmian (\(ms) ms) → ⌘V"
        DispatchQueue.main.async { log("dyktowanie: AX \(opisAX) tekst, \(wynikAX)") }
        if !ok { sposob = .schowekCmdV }
      }
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .wstawia else { return }
        switch sposob {
        case .ax:
          log("dyktowanie: transkrypcja \(fmt1(czas)) s (\(zrodlo)), \(tekst.count) znaków, wstawione AX")
          stan = .nic; Pigulka.schowaj()
        case .schowekCmdV: wklej(tekst, czas: czas, zrodlo: zrodlo)
        case .tylkoSchowek: tylkoSchowek(tekst, czas: czas, zrodlo: zrodlo, powod: "fokus się zmienił")
        }
      }
    }
  }
  /// Zapas: schowek + ⌘V, potem przywrócenie poprzedniego schowka (tylko gdy nadal jest nasz).
  /// Kopia schowka idzie w tle (kolejkaSchowka): dane obiecane przez inną aplikację czekają na nią, a zawieszona
  /// aplikacja nie może zatrzymać dotyku. Zapis własnego tekstu, ⌘V i przywrócenie (dane już w pamięci) — na głównym.
  static func wklej(_ tekst: String, czas: Double, zrodlo: String) {
    // ⌘V idzie do aplikacji z przodu: musi to być aplikacja pola (i nadal tryb pulpitu — tylko wtedy wysyłamy zdarzenia).
    func poleZPrzodu() -> Bool { Tryb.teraz == .pulpit && NSWorkspace.shared.frontmostApplication?.processIdentifier == opis.pid }
    guard poleZPrzodu() else { tylkoSchowek(tekst, czas: czas, zrodlo: zrodlo, powod: "fokus się zmienił"); return }
    let gen = pokolenie
    let pb = NSPasteboard.general
    let start = Date()
    kolejkaSchowka.async {
      let kopia = Schowek.kopia(pb, termin: start.addingTimeInterval(DYKT_SCHOWEK_LIMIT_S), limitBajtow: DYKT_SCHOWEK_LIMIT_B)
      DispatchQueue.main.async {
        guard gen == pokolenie, stan == .wstawia else { return }       // anulowane w trakcie kopii
        let s = Date().timeIntervalSince(start)
        guard let kopia, s <= DYKT_SCHOWEK_LIMIT_S else {
          tylkoSchowek(tekst, czas: czas, zrodlo: zrodlo, powod: "kopia schowka \(fmt1(s)) s albo ponad limit"); return
        }
        guard poleZPrzodu() else { tylkoSchowek(tekst, czas: czas, zrodlo: zrodlo, powod: "fokus się zmienił"); return }
        let nasz = Schowek.wpisz(tekst, do: pb, ulotny: true)
        Mysz.wklej()
        log("dyktowanie: transkrypcja \(fmt1(czas)) s (\(zrodlo)), \(tekst.count) znaków, wstawione schowek (kopia \(fmt1(s)) s, \(kopia.bajty) B)")
        stan = .nic; Pigulka.schowaj()
        DispatchQueue.main.asyncAfter(deadline: .now() + DYKT_PRZYWROC_S) {
          if !Schowek.przywroc(kopia, do: pb, nasz: nasz) { log("dyktowanie: schowek zmieniony w międzyczasie — nie przywracam") }
        }
      }
    }
  }
  /// Bez wstawienia (fokus się zmienił, kopia schowka za długa): tekst tylko do schowka (zostaje tam, bez
  /// znaczników), komunikat na 3 s. `powod` tylko do logu.
  static func tylkoSchowek(_ tekst: String, czas: Double, zrodlo: String, powod: String) {
    Schowek.wpisz(tekst, do: NSPasteboard.general, ulotny: false)
    log("dyktowanie: transkrypcja \(fmt1(czas)) s (\(zrodlo)), \(tekst.count) znaków, wstawione tylko schowek (\(powod))")
    stan = .nic
    pokazKomunikat("Skopiowano do schowka")
  }

  // MARK: anulowanie i pigułka
  /// [Anuluj], stuknięcie poza polem, wyjście z pulpitu, odłączenie modułu. komunikat nil = pigułka znika od razu.
  static func anuluj(_ powod: String, komunikat: String?) {
    // Zawsze: unieważnia też trwające w tle sprawdzanie pola po stuknięciu (stan jeszcze .nic) — inaczej wyjście
    // z pulpitu i szybki powrót pozwoliłyby staremu stuknięciu włączyć mikrofon.
    pokolenie += 1
    guard stan != .nic || Pigulka.widoczna else { return }
    zegar?.invalidate(); zegar = nil
    if let n = nagrywarka { n.stop(); nagrywarka = nil }
    zadanie?.cancel(); zadanie = nil         // dockd przerywa transkrypcję po zamknięciu połączenia
    whisper?.anuluj(); whisper = nil
    if stan != .nic { log("dyktowanie: anulowane (\(powod))") }
    stan = .nic
    if let k = komunikat { pokazKomunikat(k) } else { Pigulka.schowaj() }
  }
  /// Przycisk pigułki (dotyk przez Pulpit.przechwyc albo prawdziwa mysz).
  static func przycisk(_ b: PrzyciskPigulki) {
    switch b {
    case .wstaw: zakonczNagranie("Wstaw")
    case .anuluj: anuluj("Anuluj", komunikat: nil)
    case .tlo: break
    }
  }
  static func pokazKomunikat(_ k: String) { Pigulka.pokaz(.komunikat(k), pole: opis.ramka, znikaPo: 3) }
  static func fmt1(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }
}

// MARK: - mikrofon
enum Mikrofon {
  enum Stan { case ok, brak, odmowa, nieznany }
  /// Mac mini nie ma wbudowanego mikrofonu: bez zewnętrznego (USB, AirPods, kamera) nie ma czego nagrywać.
  static func stan() -> Stan {
    guard AVCaptureDevice.default(for: .audio) != nil else { return .brak }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return .ok
    case .notDetermined: return .nieznany
    default: return .odmowa
    }
  }
}

/// AVAudioEngine z domyślnego wejścia → AVAudioConverter do 16 kHz mono → s16 w pamięci (najwyżej 29 s + zapas).
/// Start, stop i restart na własnej szeregowej kolejce: uruchomienie urządzenia (zwłaszcza Bluetooth) trwa do 1–2 s,
/// a wątek główny obsługuje dotyk. Blok podsłuchu chodzi na wątku audio; próbki pod zamkiem.
/// Zmiana konfiguracji (AirPods: włączenie mikrofonu przełącza A2DP → HFP i zmienia częstotliwość; inne wejście)
/// zatrzymuje silnik: uruchamiamy go ponownie w nowym formacie, nagrane próbki zostają. Bez wejścia albo po
/// NAGRYWARKA_RESTARTY restartach — `zerwane`.
let NAGRYWARKA_RESTARTY = 4
final class Nagrywarka {
  enum Start: Equatable { case ok, brakWejscia, blad(String) }
  /// Z wątku audio.
  var poziom: ((Double) -> Void)?
  /// Z kolejki nagrywarki: numer restartu po zmianie konfiguracji.
  var restart: ((Int) -> Void)?
  /// Z kolejki nagrywarki: nagrywanie nie może trwać dalej (powód tylko do logu).
  var zerwane: ((String) -> Void)?
  private let kolejka = DispatchQueue(label: "ekranik.dyktowanie.audio", qos: .userInitiated)
  private let silnik = AVAudioEngine()
  private let zamek = NSLock()
  private var probki: [Int16] = []
  private let maks = Int((DYKT_LIMIT_S + 1) * Double(DYKT_HZ))
  // Tylko kolejka:
  private var obserwator: NSObjectProtocol?
  private var zatrzymana = false
  private var restarty = 0

  /// `gotowe` wołane raz, na kolejce nagrywarki.
  func start(_ gotowe: @escaping (Start) -> Void) {
    kolejka.async {
      guard !self.zatrzymana else { gotowe(.blad("zatrzymana")); return }
      self.zamek.lock(); self.probki.reserveCapacity(self.maks); self.zamek.unlock()
      // Obserwator przed startem: zmiana konfiguracji wywołana samym startem (AirPods) też dociera.
      self.obserwator = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: self.silnik, queue: nil) { [weak self] _ in
        guard let self else { return }
        self.kolejka.async { self.poZmianie() }
      }
      let w = self.uruchom()
      if w != .ok { self.zatrzymaj() }
      gotowe(w)
    }
  }
  /// Zatrzymanie (wielokrotne bez szkody); `gotowe` dostaje nagrane próbki, na kolejce nagrywarki.
  func stop(_ gotowe: (([Int16]) -> Void)? = nil) {
    kolejka.async {
      self.zatrzymaj()
      self.zamek.lock(); let p = self.probki; self.probki = []; self.zamek.unlock()
      gotowe?(p)
    }
  }

  // MARK: tylko kolejka
  private func uruchom() -> Start {
    let wejscie = silnik.inputNode
    let format = wejscie.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else { return .brakWejscia }
    guard let cel = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(DYKT_HZ), channels: 1, interleaved: false),
          let konwerter = AVAudioConverter(from: format, to: cel) else { return .blad("konwerter \(Int(format.sampleRate)) Hz") }
    konwerter.downmix = true
    // format: nil = bieżący format wejścia. Podany jawnie, a już nieaktualny (urządzenie zmieniło częstotliwość
    // między odczytem a installTap), kończy się wyjątkiem ObjC i końcem procesu. Bufor w innym formacie niż
    // konwerter (zmiana w locie, restart w drodze) pomijamy.
    wejscie.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buf, _ in
      guard let self, buf.format.sampleRate == format.sampleRate, buf.format.channelCount == format.channelCount else { return }
      let pojemnosc = AVAudioFrameCount(Double(buf.frameLength) * cel.sampleRate / format.sampleRate) + 64
      guard let out = AVAudioPCMBuffer(pcmFormat: cel, frameCapacity: pojemnosc) else { return }
      var podany = false
      var err: NSError?
      let st = konwerter.convert(to: out, error: &err) { _, status in
        if podany { status.pointee = .noDataNow; return nil }
        podany = true
        status.pointee = .haveData
        return buf
      }
      guard st != .error, let ch = out.floatChannelData, out.frameLength > 0 else { return }
      let b = UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))
      let s16 = doInt16(b)
      self.zamek.lock()
      let miejsce = self.maks - self.probki.count
      if miejsce > 0 { self.probki.append(contentsOf: s16.prefix(miejsce)) }
      self.zamek.unlock()
      self.poziom?(poziomGlosnosci(b))
    }
    silnik.prepare()
    do { try silnik.start() } catch {
      wejscie.removeTap(onBus: 0)
      return .blad((error as NSError).domain + " \((error as NSError).code)")
    }
    return .ok
  }
  /// AVAudioEngineConfigurationChange: silnik już stoi. Nowy podsłuch w nowym formacie i start.
  private func poZmianie() {
    guard !zatrzymana else { return }
    restarty += 1
    if silnik.isRunning { silnik.stop() }
    silnik.inputNode.removeTap(onBus: 0)
    guard restarty <= NAGRYWARKA_RESTARTY else { zatrzymaj(); zerwane?("\(restarty) zmian wejścia"); return }
    switch uruchom() {
    case .ok: restart?(restarty)
    case .brakWejscia: zatrzymaj(); zerwane?("wejście audio zniknęło")
    case let .blad(o): zatrzymaj(); zerwane?("restart: \(o)")
    }
  }
  private func zatrzymaj() {
    zatrzymana = true
    if let o = obserwator { NotificationCenter.default.removeObserver(o); obserwator = nil }
    if silnik.isRunning { silnik.stop() }
    silnik.inputNode.removeTap(onBus: 0)
  }
}

// MARK: - pigułka
enum PrzyciskPigulki: Equatable { case wstaw, anuluj, tlo }

/// Nieaktywujący panel na module, nad polem albo pod nim. Dotyk obsługuje Pulpit.przechwyc (bez zdarzeń myszy);
/// prawdziwą myszą też da się kliknąć (panel nie zabiera fokusu polu).
enum Pigulka {
  enum Tresc: Equatable {
    case nagrywa(Double, Double)           // sekundy, poziom 0…1
    case zgoda                             // czeka na okno zgody na mikrofon (ekran główny)
    case transkrybuje
    case komunikat(String)
  }
  static var panel: NSPanel?
  static var widok: WidokPigulki?
  static var strefa = CGRect.zero          // ułamki ekranu modułu
  static var ukryj: DispatchWorkItem?
  static var widoczna: Bool { panel?.isVisible == true }

  /// `pole` w CG. Bez ramki pola (nie powinno się zdarzyć) — dół modułu. false = nie ma modułu, pigułki nie widać.
  @discardableResult
  static func pokaz(_ t: Tresc, pole: CGRect?, znikaPo: Double? = nil) -> Bool {
    guard let mod = Mysz.modulCG(), let primary = NSScreen.screens.first else { return false }
    let h = primary.frame.height
    let omijaj = PrzyciskTablica.panel.flatMap { $0.isVisible ? [cgRect($0.frame, primaryHeight: h)] : nil } ?? []
    let r = polozeniePigulki(pole: pole ?? CGRect(x: mod.midX, y: mod.maxY, width: 0, height: 0), modul: mod, omijaj: omijaj)
    strefa = CGRect(x: (r.minX - mod.minX) / mod.width, y: (r.minY - mod.minY) / mod.height,
                    width: r.width / mod.width, height: r.height / mod.height)
    let p = panel ?? {
      let p = panelNaModule(poziom: .screenSaver, mysz: true)
      let v = WidokPigulki(frame: NSRect(origin: .zero, size: PIGULKA_ROZMIAR))
      p.contentView = v
      widok = v; panel = p
      return p
    }()
    widok?.tresc = t
    widok?.wcisniety = nil
    // Panel w Cocoa: y w górę od dołu ekranu głównego.
    if !p.isVisible || p.frame.origin != NSPoint(x: r.minX, y: h - r.maxY) {
      p.setFrame(NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height), display: true)
    }
    p.stageFrontRegardless()
    ukryj?.cancel(); ukryj = nil
    if let s = znikaPo {
      let w = DispatchWorkItem { if Dyktowanie.stan == .nic { schowaj() } }
      ukryj = w
      DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
    return true
  }
  static func schowaj() {
    ukryj?.cancel(); ukryj = nil
    widok?.wcisniety = nil
    panel?.orderOut(nil)
  }
  static func czas(_ s: Double) { if case let .nagrywa(_, v) = widok?.tresc { widok?.tresc = .nagrywa(s, v) } }
  static func poziom(_ v: Double) { if case let .nagrywa(s, _) = widok?.tresc { widok?.tresc = .nagrywa(s, v) } }

  /// Dotyk (ułamki ekranu modułu) → przycisk pod palcem; nil = poza pigułką.
  static func trafia(x: Double, y: Double) -> PrzyciskPigulki? {
    guard widoczna, strefa.contains(CGPoint(x: x, y: y)), let v = widok else { return nil }
    let lx = (x - strefa.minX) / strefa.width * PIGULKA_ROZMIAR.width, ly = (y - strefa.minY) / strefa.height * PIGULKA_ROZMIAR.height
    return v.przycisk(CGPoint(x: lx, y: ly))
  }
  static func podswietl(_ b: PrzyciskPigulki?) { widok?.wcisniety = b }
}

final class WidokPigulki: NSView {
  var tresc = Pigulka.Tresc.komunikat("") { didSet { if tresc != oldValue { needsDisplay = true } } }
  var wcisniety: PrzyciskPigulki? { didSet { if wcisniety != oldValue { needsDisplay = true } } }
  let uklad = ukladPigulki()
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Przyciski widoczne w bieżącej treści.
  var przyciski: [PrzyciskPigulki] {
    switch tresc {
    case .nagrywa: return [.wstaw, .anuluj]
    case .transkrybuje, .zgoda: return [.anuluj]
    case .komunikat: return []
    }
  }
  func przycisk(_ p: CGPoint) -> PrzyciskPigulki {
    if przyciski.contains(.wstaw) && uklad.wstaw.insetBy(dx: -3, dy: -6).contains(p) { return .wstaw }
    if przyciski.contains(.anuluj) && uklad.anuluj.insetBy(dx: -3, dy: -6).contains(p) { return .anuluj }
    return .tlo
  }
  override func mouseDown(with event: NSEvent) { wcisniety = przycisk(convert(event.locationInWindow, from: nil)) }
  override func mouseUp(with event: NSEvent) {
    let b = przycisk(convert(event.locationInWindow, from: nil))
    let byl = wcisniety
    wcisniety = nil
    if b == byl, b != .tlo { Dyktowanie.przycisk(b) }
  }

  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.insetBy(dx: 1, dy: 1)
    let ksztalt = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
    NSColor(white: 0.08, alpha: 0.92).setFill()
    ksztalt.fill()
    NSColor(white: 1, alpha: 0.22).setStroke()
    ksztalt.lineWidth = 1
    ksztalt.stroke()
    let atr: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.white]
    switch tresc {
    case let .nagrywa(s, v):
      let kropka = NSRect(x: uklad.tekst.minX, y: uklad.tekst.midY - 5, width: 10, height: 10)
      NSColor.systemRed.setFill()
      NSBezierPath(ovalIn: kropka).fill()
      napis("Nagrywam \(czasNagrania(s))", atr, w: NSRect(x: kropka.maxX + 8, y: uklad.tekst.minY, width: uklad.tekst.maxX - kropka.maxX - 8, height: uklad.tekst.height))
      NSColor(white: 1, alpha: 0.18).setFill()
      NSBezierPath(roundedRect: uklad.poziom, xRadius: 2, yRadius: 2).fill()
      var pelny = uklad.poziom
      pelny.size.width *= CGFloat(max(0, min(1, v)))
      NSColor.systemGreen.setFill()
      NSBezierPath(roundedRect: pelny, xRadius: 2, yRadius: 2).fill()
      guzik("Wstaw", uklad.wstaw, glowny: true, wcisniety: wcisniety == .wstaw)
      guzik("Anuluj", uklad.anuluj, glowny: false, wcisniety: wcisniety == .anuluj)
    case .transkrybuje, .zgoda:
      napis(tresc == .zgoda ? "Zezwól na mikrofon…" : "Transkrybuję…", atr, w: NSRect(x: uklad.tekst.minX, y: 0, width: uklad.anuluj.minX - uklad.tekst.minX - 8, height: bounds.height))
      guzik("Anuluj", uklad.anuluj, glowny: false, wcisniety: wcisniety == .anuluj)
    case let .komunikat(k):
      let a = NSAttributedString(string: k, attributes: atr)
      let s = a.size()
      a.draw(at: NSPoint(x: max(16, (bounds.width - s.width) / 2), y: (bounds.height - s.height) / 2))
    }
  }
  /// Napis w polu tekstu pigułki: nigdy nie wchodzi na przyciski. Za szeroki — mniejszy krój (najmniej 13 pt),
  /// a gdy i to za mało, ucięty wielokropkiem w granicach pola.
  private func napis(_ t: String, _ atr: [NSAttributedString.Key: Any], w r: NSRect) {
    var a = NSAttributedString(string: t, attributes: atr)
    if let f = atr[.font] as? NSFont {
      var size = f.pointSize
      while a.size().width > r.width, size > 13 {
        size -= 1
        var m = atr
        m[.font] = NSFontManager.shared.convert(f, toSize: size)
        a = NSAttributedString(string: t, attributes: m)
      }
    }
    let h = a.size().height
    let styl = NSMutableParagraphStyle()
    styl.lineBreakMode = .byTruncatingTail
    let b = NSMutableAttributedString(attributedString: a)
    b.addAttribute(.paragraphStyle, value: styl, range: NSRange(location: 0, length: b.length))
    b.draw(with: NSRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
  }
  private func guzik(_ t: String, _ r: CGRect, glowny: Bool, wcisniety: Bool) {
    let k = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
    (glowny ? NSColor(white: 1, alpha: wcisniety ? 0.7 : 0.92) : NSColor(white: 1, alpha: wcisniety ? 0.32 : 0.16)).setFill()
    k.fill()
    let a = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                                                       .foregroundColor: glowny ? NSColor.black : NSColor.white])
    let s = a.size()
    a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
  }
}
