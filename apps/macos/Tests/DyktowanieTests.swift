// Testy czystej logiki dyktowania (Sources/Ekranik/DyktowanieLogika.swift) i schowka (Sources/Ekranik/Schowek.swift).
// Bez XCTest. Schowek wyłącznie na prywatnym NSPasteboard(name:) — ogólnego schowka testy nie dotykają.
// HTTP tylko do atrapy dockd (Tests/atrapa_dockd.py) na losowym porcie, nigdy do 47823. Whisper tylko jako
// atrapa (skrypt powłoki w katalogu tymczasowym). Uruchomienie: scripts/testy.sh.
import Foundation
import AppKit

@main
struct DyktowanieTests {
  static var testy = 0, bledy = 0
  static func sprawdz(_ ok: Bool, _ opis: @autoclosure () -> String, line: UInt = #line) {
    testy += 1
    if !ok { bledy += 1; print("  BŁĄD (linia \(line)): \(opis())") }
  }
  static func rowne<T: Equatable>(_ a: T, _ b: T, _ opis: String, line: UInt = #line) {
    sprawdz(a == b, "\(opis): jest \(a), oczekiwane \(b)", line: line)
  }

  static func main() {
    var grupy: [(String, () -> Void)] = [
      ("klasyfikacja ról AX", role),
      ("decyzja o starcie (hasło, Secure Input, ramka, moduł)", start),
      ("aplikacje Chromium/Electron", aplikacje),
      ("stuknięcie w trakcie nagrania", klikWTrakcie),
      ("położenie i układ pigułki", pigulka),
      ("WAV 16 kHz mono s16", wavTest),
      ("próbki i poziom głośności", audio),
      ("bramka ciszy", cisza),
      ("żądanie /api/commander/transcribe", zadanie),
      ("odpowiedzi dockd (200/409/503/422/sieć)", odpowiedzi),
      ("decyzja o wstawieniu", wstawianie),
      ("whisper-cli: ścieżka i argumenty", whisperArgumenty),
      ("whisper-cli: atrapa (tekst, błąd, anulowanie, limit, sprzątanie)", whisperAtrapa),
      ("schowek: kopia i przywrócenie (prywatny NSPasteboard)", schowek),
    ]
    if let p = ProcessInfo.processInfo.environment["EKRANIK_ATRAPA_PORT"], let port = Int(p) {
      grupy.append(("HTTP do atrapy dockd (port \(port))", { http(port) }))
    } else {
      print("POMINIĘTE HTTP do atrapy dockd (brak EKRANIK_ATRAPA_PORT — uruchom przez scripts/testy.sh)")
    }
    for (nazwa, f) in grupy {
      let przed = bledy
      f()
      print("\(bledy == przed ? "OK  " : "BŁĄD") \(nazwa)")
    }
    print("\(testy) sprawdzeń, \(bledy) błędów")
    exit(bledy == 0 ? 0 : 1)
  }

  // MARK: - AX
  static func role() {
    func k(_ r: String?, _ s: String? = nil, e: Bool = false, u: Bool = false) -> RodzajPola {
      klasyfikujPole(rola: r, podrola: s, edytowalne: e, wartoscUstawialna: u)
    }
    rowne(k("AXTextField"), .tekst, "AXTextField")
    rowne(k("AXTextArea"), .tekst, "AXTextArea (TextEdit, Notatki, Terminal)")
    rowne(k("AXComboBox"), .tekst, "AXComboBox (pasek adresu)")
    rowne(k("AXTextField", "AXSearchField"), .tekst, "pole wyszukiwania")
    rowne(k("AXSearchField"), .tekst, "rola AXSearchField")
    rowne(k("AXSecureTextField"), .haslo, "rola hasła (AppKit)")
    rowne(k("AXTextField", "AXSecureTextField", e: true, u: true), .haslo, "hasło w WebKit/Chromium: podrola")
    rowne(k("AXGroup", e: true, u: true), .tekst, "contenteditable: edytowalne + ustawialna wartość")
    rowne(k("AXGroup", e: true, u: false), .inne, "edytowalne bez ustawialnej wartości")
    rowne(k("AXGroup", e: false, u: true), .inne, "ustawialna wartość bez edytowalności (suwak itp.)")
    rowne(k("AXButton"), .inne, "przycisk")
    rowne(k("AXStaticText"), .inne, "etykieta")
    rowne(k(nil), .inne, "brak roli")
  }

  static func start() {
    let mod = CGRect(x: -800, y: 0, width: 800, height: 800)
    var o = OpisPola(rola: "AXTextField", podrola: nil, edytowalne: false, wartoscUstawialna: true,
                     ramka: CGRect(x: -700, y: 100, width: 300, height: 30), pid: 42)
    let p = CGPoint(x: -600, y: 115)
    func d(_ o: OpisPola, _ p: CGPoint = CGPoint(x: -600, y: 115), secure: Bool = false) -> DecyzjaStartu {
      decyzjaStartu(o, punkt: p, modul: mod, secureInput: secure, wlasnyPid: 7)
    }
    rowne(d(o), .start, "pole na module, stuknięcie w środku")
    rowne(d(o, secure: true), .nie("Secure Input włączony"), "Secure Input")
    var h = o; h.podrola = "AXSecureTextField"
    rowne(d(h), .nie("pole hasła"), "hasło")
    rowne(d(h, secure: true), .nie("pole hasła"), "hasło wygrywa z Secure Input w opisie")
    var w = o; w.pid = 7
    rowne(d(w), .nie("własne okno Ekranika"), "własny proces")
    var b = o; b.rola = "AXButton"
    rowne(d(b), .nie("nie pole tekstowe (AXButton)"), "przycisk")
    var bez = o; bez.ramka = nil
    rowne(d(bez), .nie("pole bez ramki"), "bez ramki")
    var glowny = o; glowny.ramka = CGRect(x: 100, y: 100, width: 300, height: 30)
    rowne(d(glowny, CGPoint(x: 200, y: 115)), .nie("pole poza modułem"), "pole na ekranie głównym")
    rowne(d(o, CGPoint(x: -600, y: 100 + 30 + 7)), .start, "7 pt pod ramką: w tolerancji 8")
    rowne(d(o, CGPoint(x: -600, y: 100 + 30 + 9)), .nie("stuknięcie poza ramką pola"), "9 pt pod ramką: poza")
    rowne(d(o, CGPoint(x: -700 - 8, y: 115)), .start, "dokładnie 8 pt z lewej")
    _ = p
    o.ramka = CGRect(x: -2, y: 100, width: 10, height: 30)                  // zahacza o moduł na 2 pt
    rowne(d(o, CGPoint(x: -1, y: 115)), .start, "pole zahacza o moduł (2 pt)")
  }

  static func aplikacje() {
    rowne(rodzajAplikacji(bundleId: "com.google.Chrome", maElectron: false), .chromium, "Chrome")
    rowne(rodzajAplikacji(bundleId: "com.brave.Browser", maElectron: false), .chromium, "Brave")
    rowne(rodzajAplikacji(bundleId: "com.tinyspeck.slackmacgap", maElectron: true), .electron, "Slack (Electron)")
    rowne(rodzajAplikacji(bundleId: "com.apple.Safari", maElectron: false), .inna, "Safari")
    rowne(rodzajAplikacji(bundleId: nil, maElectron: false), .inna, "bez bundle id")
    rowne(atrybutBudzacy(.chromium), "AXEnhancedUserInterface", "Chromium")
    rowne(atrybutBudzacy(.electron), "AXManualAccessibility", "Electron")
    rowne(atrybutBudzacy(.inna), nil, "inne aplikacje nie są budzone")
  }

  static func klikWTrakcie() {
    rowne(reakcjaNaKlik(etap: .nic, wPolu: true, liczba: 1, msOdStartu: 5000), .przepusc, "bez dyktowania")
    rowne(reakcjaNaKlik(etap: .transkrybuje, wPolu: false, liczba: 1, msOdStartu: 5000), .przepusc, "transkrypcja: klik nie anuluje")
    rowne(reakcjaNaKlik(etap: .nagrywa, wPolu: true, liczba: 1, msOdStartu: 3000), .wstaw, "ponowne stuknięcie w pole = Wstaw")
    rowne(reakcjaNaKlik(etap: .nagrywa, wPolu: false, liczba: 1, msOdStartu: 3000), .anulujIPrzepusc, "stuknięcie poza polem anuluje")
    rowne(reakcjaNaKlik(etap: .nagrywa, wPolu: true, liczba: 2, msOdStartu: 200), .anulujCichoIPrzepusc, "podwójne stuknięcie zaraz po starcie (zaznaczenie słowa)")
    rowne(reakcjaNaKlik(etap: .nagrywa, wPolu: true, liczba: 1, msOdStartu: 200), .anulujCichoIPrzepusc, "drugie stuknięcie w pole tuż po starcie")
    rowne(reakcjaNaKlik(etap: .nagrywa, wPolu: false, liczba: 2, msOdStartu: 3000), .anulujIPrzepusc, "podwójne poza polem później")
    // Okno zgody na mikrofon (niewidoczne z modułu): da się z niego wyjść stuknięciem.
    rowne(reakcjaNaKlik(etap: .czekaNaZgode, wPolu: true, liczba: 1, msOdStartu: 0), .przepusc, "zgoda: stuknięcie w to samo pole")
    rowne(reakcjaNaKlik(etap: .czekaNaZgode, wPolu: false, liczba: 1, msOdStartu: 0), .anulujIPrzepusc, "zgoda: stuknięcie gdzie indziej anuluje")
    rowne(reakcjaNaKlik(etap: .czekaNaZgode, wPolu: true, liczba: 2, msOdStartu: 0), .anulujCichoIPrzepusc, "zgoda: podwójne stuknięcie anuluje po cichu")
    // Stan → etap: start mikrofonu i wstawianie przepuszczają kliki jak transkrypcja.
    rowne(etapDyktowania(.nic), .nic, "nic")
    rowne(etapDyktowania(.czekaNaZgode), .czekaNaZgode, "zgoda")
    rowne(etapDyktowania(.nagrywa), .nagrywa, "nagrywa")
    for s in [StanDyktowania.uruchamia, .transkrybuje, .wstawia] {
      rowne(reakcjaNaKlik(etap: etapDyktowania(s), wPolu: false, liczba: 1, msOdStartu: 5000), .przepusc, "\(s): klik przechodzi bez anulowania")
    }
  }

  static func pigulka() {
    let mod = CGRect(x: -800, y: 0, width: 800, height: 800), s = PIGULKA_ROZMIAR
    let pod = polozeniePigulki(pole: CGRect(x: -700, y: 100, width: 300, height: 30), modul: mod)
    rowne(pod, CGRect(x: -550 - s.width / 2, y: 138, width: s.width, height: s.height), "pod polem, wyśrodkowana")
    let nad = polozeniePigulki(pole: CGRect(x: -700, y: 740, width: 300, height: 30), modul: mod)
    rowne(nad.maxY, 740 - PIGULKA_ODSTEP, "pole przy dole modułu: nad polem")
    let caly = polozeniePigulki(pole: mod.insetBy(dx: 20, dy: 20), modul: mod)
    rowne(caly.maxY, mod.maxY - PIGULKA_MARGINES, "pole na cały moduł: dół modułu")
    let brzeg = polozeniePigulki(pole: CGRect(x: -795, y: 100, width: 40, height: 30), modul: mod)
    rowne(brzeg.minX, mod.minX + PIGULKA_MARGINES, "pole przy lewej krawędzi: przycięta do modułu")
    let prawy = polozeniePigulki(pole: CGRect(x: -60, y: 100, width: 50, height: 30), modul: mod)
    rowne(prawy.maxX, mod.maxX - PIGULKA_MARGINES, "pole przy prawej krawędzi: przycięta")
    // Przycisk „Tablica” w prawym dolnym rogu: pigułka pod polem by go zasłoniła → nad polem.
    let tablica = CGRect(x: -128, y: 744, width: 116, height: 44)
    let omija = polozeniePigulki(pole: CGRect(x: -300, y: 670, width: 290, height: 30), modul: mod, omijaj: [tablica])
    sprawdz(!omija.intersects(tablica), "pigułka nie zasłania przycisku Tablica: \(omija)")
    rowne(omija.maxY, 670 - PIGULKA_ODSTEP, "omija przycisk: nad polem")
    let styka = polozeniePigulki(pole: CGRect(x: -300, y: 650, width: 290, height: 30), modul: mod, omijaj: [tablica])
    rowne(styka.minY, 650 + 30 + PIGULKA_ODSTEP, "pigułka tylko stykająca się z przyciskiem zostaje pod polem")
    for r in [pod, nad, caly, brzeg, prawy, omija] { sprawdz(mod.contains(r), "pigułka w module: \(r)") }

    let u = ukladPigulki()
    let cala = CGRect(origin: .zero, size: s)
    for (n, r) in [("Wstaw", u.wstaw), ("Anuluj", u.anuluj), ("tekst", u.tekst), ("poziom", u.poziom)] { sprawdz(cala.contains(r), "\(n) w pigułce: \(r)") }
    sprawdz(!u.wstaw.intersects(u.anuluj), "Wstaw i Anuluj się nie nakładają")
    sprawdz(u.wstaw.height >= 40 && u.anuluj.height >= 40, "przyciski pod palec (≥ 40 pt)")
    sprawdz(u.tekst.maxX <= u.wstaw.minX, "tekst nie wchodzi pod przyciski")
    rowne(czasNagrania(0), "0:00", "czas 0")
    rowne(czasNagrania(7.9), "0:07", "czas 7,9 s")
    rowne(czasNagrania(29), "0:29", "czas 29 s")
    rowne(czasNagrania(75), "1:15", "czas 75 s")
  }

  // MARK: - audio
  static func wavTest() {
    let d = wav([0, 1, -1, 32767, -32768])
    rowne(d.count, 44 + 10, "rozmiar")
    func u32(_ o: Int) -> UInt32 { d.subdata(in: o..<o + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian }
    func u16(_ o: Int) -> UInt16 { d.subdata(in: o..<o + 2).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian }
    rowne(String(data: d.subdata(in: 0..<4), encoding: .ascii), "RIFF", "RIFF")
    rowne(u32(4), 36 + 10, "rozmiar RIFF")
    rowne(String(data: d.subdata(in: 8..<16), encoding: .ascii), "WAVEfmt ", "WAVEfmt")
    rowne(u32(16), 16, "fmt 16")
    rowne(u16(20), 1, "PCM")
    rowne(u16(22), 1, "mono")
    rowne(u32(24), 16_000, "16 kHz")
    rowne(u32(28), 32_000, "bajty na sekundę")
    rowne(u16(32), 2, "blok")
    rowne(u16(34), 16, "16 bit")
    rowne(String(data: d.subdata(in: 36..<40), encoding: .ascii), "data", "data")
    rowne(u32(40), 10, "rozmiar danych")
    rowne(Array(d.suffix(10)), [0, 0, 1, 0, 0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x80], "próbki little-endian")
    // Ten sam nagłówek co commanderPcmToWav w dockd (commander-voice.ts) dla 2 bajtów PCM.
    let ref: [UInt8] = [0x52, 0x49, 0x46, 0x46, 0x26, 0, 0, 0, 0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20,
                        0x10, 0, 0, 0, 0x01, 0, 0x01, 0, 0x80, 0x3E, 0, 0, 0x00, 0x7D, 0, 0,
                        0x02, 0, 0x10, 0, 0x64, 0x61, 0x74, 0x61, 0x02, 0, 0, 0]
    rowne(Array(wav([0]).prefix(44)), ref, "nagłówek bajt w bajt jak commanderPcmToWav")
    // 29 s: poniżej limitów dockd (3 MB audio, 4 MB base64 w ciele).
    let pelne = wav([Int16](repeating: 0, count: Int(DYKT_LIMIT_S) * DYKT_HZ))
    sprawdz(pelne.count <= 3 * 1024 * 1024, "29 s ≤ 3 MB: \(pelne.count)")
    sprawdz(pelne.base64EncodedString().count <= 4 * 1024 * 1024, "29 s w base64 ≤ 4 MB")
    sprawdz(pelne.count - 44 <= 30 * 32_000, "29 s ≤ 30 s PCM (limit commanderPcmToWav)")
  }

  static func audio() {
    let f: [Float] = [0, 0.5, -0.5, 1, -1, 2, -2, .nan, .infinity]
    let s = f.withUnsafeBufferPointer { doInt16($0) }
    rowne(s, [0, 16384, -16384, 32767, -32767, 32767, -32767, 0, 0], "float → s16 z przycięciem i bez NaN")
    let cisza = [Float](repeating: 0, count: 512)
    rowne(cisza.withUnsafeBufferPointer { poziomGlosnosci($0) }, 0, "cisza = 0")
    let pelna = [Float](repeating: 1, count: 512)
    rowne(pelna.withUnsafeBufferPointer { poziomGlosnosci($0) }, 1, "pełna skala = 1")
    let srednia = [Float](repeating: Float(pow(10, -25.0 / 20)), count: 512)
    let v = srednia.withUnsafeBufferPointer { poziomGlosnosci($0) }
    sprawdz(abs(v - 0.5) < 0.001, "−25 dBFS = 0,5 (jest \(v))")
    rowne([Float]().withUnsafeBufferPointer { poziomGlosnosci($0) }, 0, "pusty bufor")
  }

  // MARK: - dockd
  static func cisza() {
    rowne(szczytGlosnosciDb([]), -120, "puste nagranie")
    rowne(szczytGlosnosciDb([Int16](repeating: 0, count: 16_000)), -120, "cyfrowa cisza")
    let pelna = szczytGlosnosciDb([Int16](repeating: 32767, count: 1600))
    sprawdz(abs(pelna) < 0.01, "pełna skala ≈ 0 dBFS (\(pelna))")
    // Szum −60 dBFS (amplituda ~33) przez 3 s: cisza.
    let szum = (0..<48_000).map { i in Int16(i % 2 == 0 ? 33 : -33) }
    let dbSzum = szczytGlosnosciDb(szum)
    sprawdz(dbSzum < -55 && dbSzum > -65, "szum ≈ −60 dBFS (\(dbSzum))")
    rowne(ocenaNagrania(sekundy: 3, szczytDb: dbSzum), .cisza, "sam szum → bez transkrypcji")
    // Krótkie słowo (0,2 s, ok. −20 dBFS) w 3 s szumu: szczyt z okna 100 ms łapie je mimo niskiego RMS całości.
    var zMowa = szum
    for i in 20_000..<23_200 { zMowa[i] = Int16(i % 2 == 0 ? 3277 : -3277) }
    let dbMowa = szczytGlosnosciDb(zMowa)
    sprawdz(dbMowa > -25, "krótkie słowo w szumie: szczyt ≈ −20 dBFS (\(dbMowa))")
    rowne(ocenaNagrania(sekundy: 3, szczytDb: dbMowa), .mowa, "krótkie słowo → transkrypcja")
    rowne(ocenaNagrania(sekundy: 0.2, szczytDb: -10), .zaKrotkie, "za krótkie wygrywa z głośnym")
    rowne(ocenaNagrania(sekundy: 1, szczytDb: DYKT_CISZA_DBFS), .mowa, "dokładnie na progu → transkrypcja")
    rowne(ocenaNagrania(sekundy: 1, szczytDb: DYKT_CISZA_DBFS - 0.1), .cisza, "tuż pod progiem → cisza")
  }

  static func zadanie() {
    rowne(adresTranskrypcji(strona: URL(string: "http://127.0.0.1:47823/")!)?.absoluteString,
          "http://127.0.0.1:47823/api/commander/transcribe", "adres z domyślnej strony tablicy")
    rowne(adresTranskrypcji(strona: URL(string: "http://localhost:5000/dok?x=1#a")!)?.absoluteString,
          "http://localhost:5000/api/commander/transcribe", "adres z innej strony: tylko host i port")
    rowne(adresTranskrypcji(strona: URL(string: "http://192.168.1.20:47823/")!), nil, "strona z sieci: bez wysyłki nagrania")
    rowne(adresTranskrypcji(strona: URL(string: "http://example.com/")!), nil, "obcy host: bez wysyłki nagrania")
    rowne(adresTranskrypcji(strona: URL(string: "http://127.0.0.1.example.com/")!), nil, "host udający loopback")
    let w = wav([1, 2, 3])
    let r = zadanieTranskrypcji(adres: URL(string: "http://127.0.0.1:9/api/commander/transcribe")!, wavDane: w)
    rowne(r.httpMethod, "POST", "metoda")
    rowne(r.value(forHTTPHeaderField: "X-MC-Dock"), "1", "X-MC-Dock")
    rowne(r.value(forHTTPHeaderField: "Content-Type"), "application/json", "Content-Type")
    rowne(r.value(forHTTPHeaderField: "Origin"), nil, "bez Origin")
    sprawdz(r.timeoutInterval >= 105, "limit czasu ≥ ffmpeg 15 s + whisper 90 s")
    let o = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    rowne(o.map { Set($0.keys) }, Set(["audio", "mimeType"]), "klucze ciała")
    rowne(o?["mimeType"] as? String, "audio/wav", "mimeType")
    rowne((o?["audio"] as? String).flatMap { Data(base64Encoded: $0) }, w, "audio = base64 WAV")
  }

  static func odpowiedzi() {
    func j(_ s: String) -> Data { s.data(using: .utf8)! }
    rowne(wynikTranskrypcji(status: 200, dane: j(#"{"ok":true,"text":"  Dzień dobry.\n"}"#)), .tekst("Dzień dobry."), "200 z tekstem (przycięty)")
    rowne(wynikTranskrypcji(status: 200, dane: j(#"{"ok":true,"text":"   "}"#)), .nieRozpoznano, "200 z pustym tekstem")
    rowne(wynikTranskrypcji(status: 200, dane: j("nie json")), .blad("200 bez tekstu"), "200 bez JSON")
    rowne(wynikTranskrypcji(status: 200, dane: j(#"{"ok":false}"#)), .blad("200 bez tekstu"), "200 z ok:false")
    rowne(wynikTranskrypcji(status: 409, dane: j(#"{"ok":false,"error":"Trwa już transkrypcja."}"#)), .zajete, "409")
    rowne(wynikTranskrypcji(status: 503, dane: nil), .brakWhispera, "503")
    rowne(wynikTranskrypcji(status: 422, dane: nil), .nieRozpoznano, "422")
    rowne(wynikTranskrypcji(status: 499, dane: nil), .anulowane, "499")
    rowne(wynikTranskrypcji(status: 403, dane: nil), .blad("HTTP 403"), "403 (np. brak X-MC-Dock)")
    rowne(WynikTranskrypcji.zajete.komunikat, "Trwa inna transkrypcja", "komunikat 409")
    rowne(WynikTranskrypcji.brakWhispera.komunikat, "Dyktowanie wymaga whispera w dockd", "komunikat 503")
    sprawdz(WynikTranskrypcji.brakWhispera.zapasWhisper && WynikTranskrypcji.brakDockd.zapasWhisper, "zapas whisper-cli przy 503 i braku dockd")
    sprawdz(!WynikTranskrypcji.zajete.zapasWhisper, "przy 409 bez zapasu (dockd właśnie liczy whisperem)")
    sprawdz(!WynikTranskrypcji.nieRozpoznano.zapasWhisper && !WynikTranskrypcji.anulowane.zapasWhisper, "422 i anulowanie bez zapasu")
    rowne(wynikBleduSieci(kod: NSURLErrorCannotConnectToHost), .brakDockd, "odmowa połączenia")
    rowne(wynikBleduSieci(kod: NSURLErrorCancelled), .anulowane, "anulowane")
    rowne(wynikBleduSieci(kod: NSURLErrorTimedOut), .blad("limit czasu"), "limit czasu")
  }

  // MARK: - wstawianie
  static func wstawianie() {
    rowne(sposobWstawienia(tenSamFokus: false, wartoscCzytelna: true), .tylkoSchowek, "fokus zmieniony → tylko schowek")
    rowne(sposobWstawienia(tenSamFokus: false, wartoscCzytelna: false), .tylkoSchowek, "fokus zmieniony, wartość nieczytelna")
    rowne(sposobWstawienia(tenSamFokus: true, wartoscCzytelna: true), .ax, "ten sam fokus → AX")
    rowne(sposobWstawienia(tenSamFokus: true, wartoscCzytelna: false), .schowekCmdV, "bez odczytu wartości → od razu ⌘V")
    sprawdz(wstawienieAXUdane(przed: "Ala", po: "Ala ma kota", zaznaczonePrzed: "", tekst: " ma kota"), "wartość się zmieniła")
    sprawdz(!wstawienieAXUdane(przed: "Ala", po: "Ala", zaznaczonePrzed: "", tekst: " ma kota"), "AX „udał sukces” (wartość bez zmian)")
    sprawdz(!wstawienieAXUdane(przed: "Ala", po: nil, zaznaczonePrzed: nil, tekst: "x"), "wartość po nieczytelna")
    sprawdz(!wstawienieAXUdane(przed: nil, po: "x", zaznaczonePrzed: nil, tekst: "x"), "wartość przed nieczytelna")
    sprawdz(wstawienieAXUdane(przed: "kot", po: "kot", zaznaczonePrzed: "kot", tekst: "kot"), "zaznaczenie zamienione na ten sam tekst")
  }

  // MARK: - whisper-cli
  static func whisperArgumenty() {
    rowne(sciezkaWhispera(ustawienia: nil), WHISPER_DOMYSLNY, "bez settings.json")
    func u(_ s: String) -> Data { s.data(using: .utf8)! }
    rowne(sciezkaWhispera(ustawienia: u(#"{"version":1,"seeded":true}"#)), WHISPER_DOMYSLNY, "bez bins")
    rowne(sciezkaWhispera(ustawienia: u(#"{"bins":{"whisper":"/usr/local/bin/whisper-cli"}}"#)), "/usr/local/bin/whisper-cli", "bins.whisper bezwzględna")
    rowne(sciezkaWhispera(ustawienia: u(#"{"bins":{"whisper":"whisper-cli"}}"#)), WHISPER_DOMYSLNY, "względna odrzucona")
    rowne(sciezkaWhispera(ustawienia: u(#"{"bins":{"whisper":null}}"#)), nil, "null = wyłączony")
    rowne(sciezkaWhispera(ustawienia: u("{zepsuty")), WHISPER_DOMYSLNY, "uszkodzony plik")
    rowne(modelWhispera(dom: "/Users/x"), "/Users/x/.cache/whisper/ggml-large-v3-turbo.bin", "model")
    // Dokładnie jak commander-voice.ts: ["-m", model, "-f", wav, "-l", "pl", "-otxt", "-of", output, "-np", "-nt", "-t", "4"].
    rowne(argumentyWhispera(model: "M", wav: "W", wyjscie: "O"), ["-m", "M", "-f", "W", "-l", "pl", "-otxt", "-of", "O", "-np", "-nt", "-t", "4"], "argumenty")
  }

  /// Atrapa whisper-cli: skrypt sprawdza argumenty i nagranie, zapisuje wynik do <-of>.txt. Prawdziwego whispera
  /// (model 1,5 GB) testy nie uruchamiają.
  static func whisperAtrapa() {
    let fm = FileManager.default
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("ekranik-test-whisper-" + UUID().uuidString)
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: dir) }
    let model = (dir as NSString).appendingPathComponent("model.bin")
    fm.createFile(atPath: model, contents: Data([1]))
    let slad = (dir as NSString).appendingPathComponent("slad")
    func skrypt(_ nazwa: String, _ cialo: String) -> String {
      let p = (dir as NSString).appendingPathComponent(nazwa)
      let tresc = """
      #!/bin/bash
      # $1=-m $2=model $3=-f $4=wav $5=-l $6=pl $7=-otxt $8=-of $9=wyjście
      [ "$1" = -m ] && [ "$3" = -f ] && [ "$5 $6 $7 $8" = "-l pl -otxt -of" ] || exit 3
      [ "$(head -c 4 "$4")" = RIFF ] || exit 4
      printf '%s\\n' "$(dirname "$4")" > "\(slad)"
      \(cialo)
      """
      fm.createFile(atPath: p, contents: tresc.data(using: .utf8), attributes: [.posixPermissions: 0o755])
      return p
    }
    let nagranie = wav([Int16](repeating: 100, count: 16_000))

    let ok = WhisperLokalny(bin: skrypt("ok", #"printf '  Dzień dobry, tu Ekranik.\n\n' > "$9.txt""#), model: model)
    sprawdz(ok.dostepny, "atrapa dostępna")
    rowne(ok.transkrybuj(nagranie), .tekst("Dzień dobry, tu Ekranik."), "tekst z pliku .txt, przycięty")
    let tmp = (try? String(contentsOfFile: slad, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    sprawdz(!tmp.isEmpty && !fm.fileExists(atPath: tmp), "katalog tymczasowy posprzątany (\(tmp))")
    sprawdz(tmp.contains("ekranik-dykt-"), "katalog tymczasowy własny")

    rowne(WhisperLokalny(bin: skrypt("pusto", #"printf '  \n' > "$9.txt""#), model: model).transkrybuj(nagranie), .nieRozpoznano, "pusty wynik")
    rowne(WhisperLokalny(bin: skrypt("kod", "exit 2"), model: model).transkrybuj(nagranie), .blad("whisper-cli kod 2"), "kod błędu")
    rowne(WhisperLokalny(bin: skrypt("brak", "exit 0"), model: model).transkrybuj(nagranie), .nieRozpoznano, "brak pliku wyniku")
    rowne(WhisperLokalny(bin: skrypt("x", "exit 0"), model: model).transkrybuj(Data("nie wav".utf8)), .blad("whisper-cli kod 4"), "atrapa sprawdza nagłówek WAV")
    rowne(WhisperLokalny(bin: (dir as NSString).appendingPathComponent("nie-ma"), model: model).transkrybuj(nagranie), .brakWhispera, "brak binarki")
    rowne(WhisperLokalny(bin: skrypt("ok2", "exit 0"), model: model + ".nie").transkrybuj(nagranie), .brakWhispera, "brak modelu")
    sprawdz(!WhisperLokalny(bin: "whisper-cli", model: model).dostepny, "ścieżka względna niedostępna")

    let wolny = WhisperLokalny(bin: skrypt("wolny", "sleep 5"), model: model)
    let t0 = Date()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { wolny.anuluj() }
    rowne(wolny.transkrybuj(nagranie), .anulowane, "anulowanie w trakcie")
    sprawdz(Date().timeIntervalSince(t0) < 2, "anulowanie szybkie (\(Date().timeIntervalSince(t0)) s)")

    let limit = WhisperLokalny(bin: skrypt("limit", "sleep 5"), model: model, limitS: 0.5)
    let t1 = Date()
    rowne(limit.transkrybuj(nagranie), .blad("whisper-cli: limit czasu"), "limit czasu")
    sprawdz(Date().timeIntervalSince(t1) < 2, "limit czasu dotrzymany")
  }

  // MARK: - schowek
  static func schowek() {
    let pb = NSPasteboard(name: NSPasteboard.Name("ekranik-test-" + UUID().uuidString))
    defer { pb.releaseGlobally() }
    let wlasny = NSPasteboard.PasteboardType("com.example.ekranik.test")
    let png = Data((0..<2048).map { UInt8($0 % 251) })
    let rtf = "{\\rtf1\\ansi Zażółć {\\b gęślą}}".data(using: .utf8)!
    pb.clearContents()
    let a = NSPasteboardItem(); a.setString("Zażółć gęślą jaźń", forType: .string); a.setData(rtf, forType: .rtf); a.setData(png, forType: wlasny)
    let b = NSPasteboardItem(); b.setData(Data(png.reversed()), forType: .png)
    pb.writeObjects([a, b])
    guard let kopia = Schowek.kopia(pb) else { sprawdz(false, "kopia bez limitów nie może być nil"); return }
    rowne(kopia.elementy.count, 2, "dwa elementy")
    // macOS dokłada do tekstu typy pochodne, więc bajtów jest co najmniej tyle, ile wpisaliśmy.
    sprawdz(kopia.bajty >= rtf.count + "Zażółć gęślą jaźń".utf8.count + png.count * 2, "bajty kopii: \(kopia.bajty)")

    let nasz = Schowek.wpisz("tekst z dyktowania", do: pb, ulotny: true)
    rowne(nasz, pb.changeCount, "changeCount po wpisaniu")
    rowne(pb.string(forType: .string), "tekst z dyktowania", "tekst w schowku")
    let typy = pb.pasteboardItems?.first?.types ?? []
    sprawdz(typy.contains(Schowek.ULOTNY) && typy.contains(Schowek.UKRYTY), "znaczniki Transient i Concealed: \(typy.map(\.rawValue))")
    rowne(Schowek.przywroc(kopia, do: pb, nasz: nasz), true, "przywrócenie przy niezmienionym changeCount")
    rowne(Schowek.kopia(pb), kopia, "schowek przywrócony bajt w bajt (wszystkie elementy i typy)")
    rowne(pb.pasteboardItems?.count, 2, "liczba elementów po przywróceniu")
    rowne(pb.data(forType: .rtf), rtf, "RTF bez zmian")

    // Właściciel skopiował coś w ciągu 0,5 s: jego wpis zostaje.
    let nasz2 = Schowek.wpisz("drugi", do: pb, ulotny: true)
    pb.clearContents(); pb.setString("skopiowane przez właściciela", forType: .string)
    rowne(Schowek.przywroc(kopia, do: pb, nasz: nasz2), false, "schowek zmieniony w międzyczasie: bez przywracania")
    rowne(pb.string(forType: .string), "skopiowane przez właściciela", "wpis właściciela zostaje")

    // Pusty schowek przed dyktowaniem → po przywróceniu znów pusty.
    pb.clearContents()
    guard let pusta = Schowek.kopia(pb) else { sprawdz(false, "pusta kopia nie może być nil"); return }
    rowne(pusta.elementy.count, 0, "pusta kopia")
    let nasz3 = Schowek.wpisz("x", do: pb, ulotny: true)
    rowne(Schowek.przywroc(pusta, do: pb, nasz: nasz3), true, "przywrócenie pustego")
    rowne(pb.pasteboardItems?.count ?? 0, 0, "schowek znów pusty")

    // Fokus zmieniony: tekst zostaje w schowku, bez znaczników (menedżer schowka może go zapamiętać — tak ma być).
    Schowek.wpisz("zostaje", do: pb, ulotny: false)
    let t2 = pb.pasteboardItems?.first?.types ?? []
    sprawdz(!t2.contains(Schowek.ULOTNY) && !t2.contains(Schowek.UKRYTY), "tylko schowek: bez znaczników")
    rowne(pb.string(forType: .string), "zostaje", "tekst w schowku")

    // Limity kopii (Dyktowanie.wklej): za dużo bajtów albo po terminie → nil (bez ⌘V).
    // Nowe elementy: NSPasteboardItem raz zapisany należy do schowka (ponowny zapis = wyjątek ObjC).
    pb.clearContents()
    let a2 = NSPasteboardItem(); a2.setString("Zażółć", forType: .string); a2.setData(png, forType: wlasny)
    let b2 = NSPasteboardItem(); b2.setData(png, forType: .png)
    pb.writeObjects([a2, b2])
    rowne(Schowek.kopia(pb, limitBajtow: png.count) == nil, true, "ponad limit bajtów → bez kopii")
    sprawdz(Schowek.kopia(pb, limitBajtow: 1 << 20) != nil, "w limicie bajtów → kopia")
    rowne(Schowek.kopia(pb, termin: Date().addingTimeInterval(-1)) == nil, true, "termin minął → bez kopii")
    // Dane obiecane (dostawca leniwy, jak obraz z Podglądu): wolne generowanie przerywa kopię po terminie.
    final class Wolny: NSObject, NSPasteboardItemDataProvider {
      var wywolania = 0
      func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        wywolania += 1
        Thread.sleep(forTimeInterval: 0.3)
        item.setData(Data(repeating: 7, count: 16), forType: type)
      }
      func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
    }
    let wolny = Wolny()
    let typyObiecane = (1...4).map { NSPasteboard.PasteboardType("com.example.ekranik.obiecany\($0)") }
    pb.clearContents()
    let obiecany = NSPasteboardItem()
    obiecany.setDataProvider(wolny, forTypes: typyObiecane)
    pb.writeObjects([obiecany])
    let t0 = Date()
    let k = Schowek.kopia(pb, termin: Date().addingTimeInterval(0.4))
    let dt = Date().timeIntervalSince(t0)
    rowne(k == nil, true, "obiecane dane generowane dłużej niż termin → bez kopii")
    sprawdz(dt < 1.0, "kopia przerwana między typami (\(String(format: "%.2f", dt)) s, wywołań dostawcy \(wolny.wywolania)/4)")
    pb.clearContents()
  }

  // MARK: - HTTP (atrapa dockd)
  static func http(_ port: Int) {
    let sesja = sesjaDockd()
    let adres = adresTranskrypcji(strona: URL(string: "http://127.0.0.1:\(port)/")!)!
    let nagranie = wav([Int16](repeating: 0, count: 8_000))
    func wyslij(_ a: URL, anulujPo: Double? = nil) -> WynikTranskrypcji {
      let s = DispatchSemaphore(value: 0)
      var w = WynikTranskrypcji.blad("brak odpowiedzi")
      let t = wyslijDoTranskrypcji(zadanieTranskrypcji(adres: a, wavDane: nagranie), sesja: sesja) { w = $0; s.signal() }
      if let d = anulujPo { DispatchQueue.global().asyncAfter(deadline: .now() + d) { t.cancel() } }
      if s.wait(timeout: .now() + 10) == .timedOut { t.cancel(); return .blad("test: brak odpowiedzi w 10 s") }
      return w
    }
    // Atrapa odpowiada po kolei: 200, 409, 503, 422, potem wolno (3 s). Każde żądanie sprawdza nagłówki i ciało;
    // zły format = 400 → tu .blad("HTTP 400").
    rowne(wyslij(adres), .tekst("Ala ma kota"), "200 → tekst")
    rowne(wyslij(adres), .zajete, "409 → Trwa inna transkrypcja")
    rowne(wyslij(adres), .brakWhispera, "503 → Dyktowanie wymaga whispera w dockd")
    rowne(wyslij(adres), .nieRozpoznano, "422 → nie rozpoznano")
    let t0 = Date()
    rowne(wyslij(adres, anulujPo: 0.3), .anulowane, "anulowanie wolnej transkrypcji")
    sprawdz(Date().timeIntervalSince(t0) < 2, "anulowanie nie czeka na odpowiedź")
    // Port 1 na 127.0.0.1: nikt nie słucha → odmowa połączenia (dockd nie działa).
    rowne(wyslij(URL(string: "http://127.0.0.1:1/api/commander/transcribe")!), .brakDockd, "brak dockd")
  }
}
