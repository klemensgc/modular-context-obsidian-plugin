// Czysta logika dyktowania w trybie Pulpit (specyfikacja trybu Pulpit §2.3): klasyfikacja pola z ról Dostępności,
// decyzja o starcie, położenie i układ pigułki, reakcja na stuknięcie w trakcie nagrania, WAV 16 kHz mono s16,
// żądanie i odpowiedź /api/commander/transcribe, decyzja o wstawieniu, zapas whisper-cli. Bez AppKit i bez
// AVFoundation — testy (Tests/DyktowanieTests.swift, scripts/testy.sh) kompilują się z samym tym plikiem
// (i Schowek.swift). Wykonanie (AX, mikrofon, pigułka, schowek ogólny, ⌘V): Dyktowanie.swift.
import Foundation
import CoreGraphics

// MARK: - stałe
/// Nagranie kończy się samo po tylu sekundach: dockd przyjmuje najwyżej 30 s (commander-voice.ts).
public let DYKT_LIMIT_S = 29.0
/// Format, którego oczekuje whisper (i który dockd i tak robi z każdego nagrania przez ffmpeg).
public let DYKT_HZ = 16_000
/// Tolerancja trafienia w pole: punkt stuknięcia może leżeć tyle punktów poza ramką pola (zaokrąglenia, obramowania).
public let DYKT_TOLERANCJA: CGFloat = 8
/// Krótsze nagranie nie idzie do transkrypcji (przypadkowe stuknięcie, sama cisza): 0,3 s.
let DYKT_MIN_S = 0.3
/// Drugie stuknięcie w pole tak szybko po starcie nagrania to podwójne stuknięcie (zaznaczenie słowa), nie [Wstaw].
let DYKT_PODWOJNE_MS = 600.0
/// Tyle sekund po udanym zapisie AX czekamy, aż pole pokaże nową wartość. Dopiero potem uznajemy, że AX „udał
/// sukces” (pola webowe, Electron), i wklejamy ⌘V. Za krótko = tekst wstawiony dwa razy; za długo = wolniejszy zapas.
public let DYKT_WERYFIKACJA_S = 0.5

// MARK: - pole tekstowe z Dostępności
public enum RodzajPola: Equatable { case tekst, haslo, inne }

/// Rola i podrola elementu z fokusem → czy to pole do dyktowania. Hasło wygrywa ze wszystkim: pola haseł w WebKit
/// i Chromium mają rolę AXTextField i dopiero podrolę AXSecureTextField.
public func klasyfikujPole(rola: String?, podrola: String?, edytowalne: Bool, wartoscUstawialna: Bool) -> RodzajPola {
  if rola == "AXSecureTextField" || podrola == "AXSecureTextField" { return .haslo }
  switch rola {
  case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField": return .tekst
  default: break
  }
  if podrola == "AXSearchField" { return .tekst }
  // Pola webowe i Electron (contenteditable) bywają AXGroup/AXWebArea: liczą się, gdy są edytowalne i mają
  // ustawialną wartość.
  if edytowalne && wartoscUstawialna { return .tekst }
  return .inne
}

/// Co wiemy o elemencie z fokusem w chwili sprawdzenia (zebrane w tle przez AX).
public struct OpisPola: Equatable {
  public var rola: String?
  public var podrola: String?
  public var edytowalne = false
  public var wartoscUstawialna = false
  public var ramka: CGRect?     // CG (lewy górny róg ekranu głównego, y w dół)
  public var pid: Int32 = 0
  // Jawny odpowiednik inicjatora po polach: syntetyzowany jest wewnętrzny, a Dyktowanie.swift (inny moduł) woła OpisPola().
  public init(rola: String? = nil, podrola: String? = nil, edytowalne: Bool = false, wartoscUstawialna: Bool = false,
              ramka: CGRect? = nil, pid: Int32 = 0) {
    self.rola = rola; self.podrola = podrola; self.edytowalne = edytowalne
    self.wartoscUstawialna = wartoscUstawialna; self.ramka = ramka; self.pid = pid
  }
}

public enum DecyzjaStartu: Equatable {
  case start
  case nie(String)              // powód, tylko do logu (bez treści pola)
}

/// Wszystkie warunki §2.3 pkt 2: pole tekstowe, nie hasło, Secure Input wyłączony, ramka na module i zawiera punkt
/// stuknięcia (z tolerancją), nie własne okno Ekranika.
public func decyzjaStartu(_ o: OpisPola, punkt: CGPoint, modul: CGRect, secureInput: Bool, wlasnyPid: Int32,
                   tolerancja: CGFloat = DYKT_TOLERANCJA) -> DecyzjaStartu {
  if o.pid == wlasnyPid { return .nie("własne okno Ekranika") }
  let rodzaj = klasyfikujPole(rola: o.rola, podrola: o.podrola, edytowalne: o.edytowalne, wartoscUstawialna: o.wartoscUstawialna)
  if rodzaj == .haslo { return .nie("pole hasła") }
  if secureInput { return .nie("Secure Input włączony") }
  if rodzaj == .inne { return .nie("nie pole tekstowe (\(o.rola ?? "brak roli")\(o.podrola.map { "/" + $0 } ?? ""))") }
  guard let r = o.ramka, r.width > 0, r.height > 0 else { return .nie("pole bez ramki") }
  if !onModuleDykt(r, modul) { return .nie("pole poza modułem") }
  if !r.insetBy(dx: -tolerancja, dy: -tolerancja).contains(punkt) { return .nie("stuknięcie poza ramką pola") }
  return .start
}
/// Ramka realnie zahacza o moduł (jak onModule w main.swift; osobna kopia, żeby logika kompilowała się bez main.swift).
func onModuleDykt(_ r: CGRect, _ m: CGRect) -> Bool {
  let i = r.intersection(m)
  return !i.isNull && i.width >= 2 && i.height >= 2
}

/// Aplikacje, w których drzewo Dostępności trzeba raz „obudzić”, zanim pokażą pole z fokusem.
public enum RodzajAplikacji: Equatable { case chromium, electron, inna }
let CHROMIUM_BUNDLE: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
  "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
  "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
public func rodzajAplikacji(bundleId: String?, maElectron: Bool) -> RodzajAplikacji {
  if maElectron { return .electron }
  if let b = bundleId, CHROMIUM_BUNDLE.contains(b) { return .chromium }
  return .inna
}
/// Atrybut, który włącza pełne drzewo AX: Electron — AXManualAccessibility, Chromium — AXEnhancedUserInterface.
public func atrybutBudzacy(_ r: RodzajAplikacji) -> String? {
  switch r {
  case .electron: return "AXManualAccessibility"
  case .chromium: return "AXEnhancedUserInterface"
  case .inna: return nil
  }
}

// MARK: - stuknięcie w trakcie dyktowania
/// Stan Dyktowania (Dyktowanie.stan). uruchamia = mikrofon startuje w tle (Bluetooth potrafi 1–2 s), pigułki
/// z nagrywaniem jeszcze nie ma.
public enum StanDyktowania: Equatable { case nic, czekaNaZgode, uruchamia, nagrywa, transkrybuje, wstawia }
public enum EtapDyktowania: Equatable { case nic, czekaNaZgode, nagrywa, transkrybuje }
/// Stan → etap dla reakcji na stuknięcie: start mikrofonu, transkrypcja i wstawianie przepuszczają kliki tak samo.
public func etapDyktowania(_ s: StanDyktowania) -> EtapDyktowania {
  switch s {
  case .nic: return .nic
  case .czekaNaZgode: return .czekaNaZgode
  case .nagrywa: return .nagrywa
  case .uruchamia, .transkrybuje, .wstawia: return .transkrybuje
  }
}
public enum ReakcjaNaKlik: Equatable {
  case przepusc                 // zwykły klik, dyktowanie bez zmian
  case wstaw                    // klik połknięty, stop i transkrypcja (ponowne stuknięcie w to samo pole)
  case anulujIPrzepusc          // stuknięcie poza pigułką i polem: nagranie anulowane, klik idzie normalnie
  case anulujCichoIPrzepusc     // podwójne stuknięcie zaraz po starcie (zaznaczenie słowa): bez komunikatu
}
/// Klik palcem (Mysz) w trakcie dyktowania. `wPolu` = punkt w ramce pola z tolerancją, `msOdStartu` = od startu nagrania.
public func reakcjaNaKlik(etap: EtapDyktowania, wPolu: Bool, liczba: Int, msOdStartu: Double) -> ReakcjaNaKlik {
  switch etap {
  case .nic, .transkrybuje: return .przepusc            // w trakcie transkrypcji klik nic nie psuje (fokus sprawdzamy przy wstawianiu)
  case .czekaNaZgode:
    // Okno zgody na mikrofon jest na ekranie głównym, z modułu go nie widać. Podwójne stuknięcie (zaznaczenie słowa)
    // albo stuknięcie gdzie indziej = rezygnacja z dyktowania; kolejne stuknięcie w to samo pole nic nie zmienia.
    if liczba >= 2 { return .anulujCichoIPrzepusc }
    return wPolu ? .przepusc : .anulujIPrzepusc
  case .nagrywa: break
  }
  if liczba >= 2 && msOdStartu < DYKT_PODWOJNE_MS { return .anulujCichoIPrzepusc }
  if wPolu { return msOdStartu < DYKT_PODWOJNE_MS ? .anulujCichoIPrzepusc : .wstaw }
  return .anulujIPrzepusc
}

// MARK: - pigułka
public let PIGULKA_ROZMIAR = CGSize(width: 340, height: 56)
let PIGULKA_ODSTEP: CGFloat = 8
let PIGULKA_MARGINES: CGFloat = 6

/// Położenie pigułki (CG) dla pola `pole` na module `modul`: pod polem, nad polem, w pasku u góry pola, na dole
/// albo u góry modułu — pierwsze, które mieści się w module i nie zasłania `omijaj` (przycisk „Tablica”).
public func polozeniePigulki(pole: CGRect, modul: CGRect, rozmiar: CGSize = PIGULKA_ROZMIAR, omijaj: [CGRect] = []) -> CGRect {
  let wnetrze = modul.insetBy(dx: PIGULKA_MARGINES, dy: PIGULKA_MARGINES)
  func wPoziomie(_ y: CGFloat) -> CGRect {
    let x = min(max(pole.midX - rozmiar.width / 2, wnetrze.minX), wnetrze.maxX - rozmiar.width)
    return CGRect(x: x, y: y, width: rozmiar.width, height: rozmiar.height)
  }
  let kandydaci = [
    wPoziomie(pole.maxY + PIGULKA_ODSTEP),                         // pod polem
    wPoziomie(pole.minY - PIGULKA_ODSTEP - rozmiar.height),        // nad polem
    wPoziomie(wnetrze.maxY - rozmiar.height),                      // dół modułu (pole na cały ekran)
    wPoziomie(wnetrze.minY),                                       // góra modułu
  ]
  for k in kandydaci where wnetrze.contains(k) && !omijaj.contains(where: { $0.intersects(k) }) { return k }
  for k in kandydaci where wnetrze.contains(k) { return k }
  return kandydaci[2]
}

/// Przyciski pigułki w jej układzie (początek w lewym górnym rogu, y w dół; widok pigułki jest „flipped”).
public struct UkladPigulki: Equatable {
  public var wstaw: CGRect
  public var anuluj: CGRect
  public var tekst: CGRect      // „● Nagrywam 0:07” albo komunikat
  public var poziom: CGRect     // pasek głośności
}
public func ukladPigulki(_ r: CGSize = PIGULKA_ROZMIAR) -> UkladPigulki {
  let p: CGFloat = 6, w: CGFloat = 86, h = r.height - 2 * p
  let anuluj = CGRect(x: r.width - p - w, y: p, width: w, height: h)
  let wstaw = CGRect(x: anuluj.minX - 6 - w, y: p, width: w, height: h)
  let tekst = CGRect(x: 16, y: p, width: wstaw.minX - 16 - 8, height: h - 10)
  let poziom = CGRect(x: 16, y: r.height - p - 8, width: wstaw.minX - 16 - 12, height: 4)
  return UkladPigulki(wstaw: wstaw, anuluj: anuluj, tekst: tekst, poziom: poziom)
}

/// „0:07” — czas nagrania na pigułce.
public func czasNagrania(_ s: Double) -> String {
  let c = max(0, Int(s))
  return "\(c / 60):" + String(format: "%02d", c % 60)
}

// MARK: - audio
/// Próbki float (−1…1) → s16 z przycięciem.
public func doInt16(_ f: UnsafeBufferPointer<Float>) -> [Int16] {
  f.map { v in
    let x = max(-1, min(1, v.isFinite ? v : 0))
    return Int16((x * 32767).rounded())
  }
}
/// Poziom głośności 0…1 do paska na pigułce: RMS w dBFS, −50 dB = 0, 0 dB = 1.
public func poziomGlosnosci(_ f: UnsafeBufferPointer<Float>) -> Double {
  guard !f.isEmpty else { return 0 }
  var s = 0.0
  for v in f where v.isFinite { s += Double(v) * Double(v) }
  let rms = (s / Double(f.count)).squareRoot()
  guard rms > 0 else { return 0 }
  let db = 20 * log10(rms)
  return max(0, min(1, (db + 50) / 50))
}

/// Bramka ciszy: nagranie, którego najgłośniejsze okno 100 ms ma RMS poniżej tego progu, nie idzie do whispera.
/// Whisper na ciszy halucynuje („Dziękuję.”, „Napisy stworzone przez społeczność Amara.org”), a taki tekst trafiłby
/// do pola. Typowo: stuknięcie w pole tylko po to, żeby postawić kursor, i drugie stuknięcie (= Wstaw) po chwili.
/// Próg niezmierzony na prawdziwym mikrofonie — w logu jest szczyt każdego nagrania, do strojenia.
let DYKT_CISZA_DBFS = -45.0
/// Szczyt głośności nagrania: najwyższy RMS z okien `okno` próbek, w dBFS (pełna skala s16 = 0 dB), najniżej −120.
public func szczytGlosnosciDb(_ probki: [Int16], okno: Int = DYKT_HZ / 10) -> Double {
  guard !probki.isEmpty, okno > 0 else { return -120 }
  var maks = 0.0
  var i = 0
  while i < probki.count {
    let j = min(i + okno, probki.count)
    var s = 0.0
    for k in i..<j { let v = Double(probki[k]) / 32768; s += v * v }
    maks = max(maks, s / Double(j - i))
    i = j
  }
  return maks > 0 ? max(-120, 10 * log10(maks)) : -120
}
/// Co zrobić z nagraniem po stopie: za krótkie, sama cisza albo do transkrypcji.
public enum OcenaNagrania: Equatable { case zaKrotkie, cisza, mowa }
public func ocenaNagrania(sekundy: Double, szczytDb: Double) -> OcenaNagrania {
  if sekundy < DYKT_MIN_S { return .zaKrotkie }
  return szczytDb < DYKT_CISZA_DBFS ? .cisza : .mowa
}

/// WAV: nagłówek RIFF 44 B (PCM, 1 kanał, 16 bit) + próbki little-endian — ten sam układ co commanderPcmToWav.
public func wav(_ probki: [Int16], hz: Int = DYKT_HZ) -> Data {
  var d = Data(capacity: 44 + probki.count * 2)
  func u32(_ v: UInt32) { var l = v.littleEndian; withUnsafeBytes(of: &l) { d.append(contentsOf: $0) } }
  func u16(_ v: UInt16) { var l = v.littleEndian; withUnsafeBytes(of: &l) { d.append(contentsOf: $0) } }
  let dane = UInt32(probki.count * 2)
  d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dane); d.append(contentsOf: Array("WAVEfmt ".utf8))
  u32(16); u16(1); u16(1); u32(UInt32(hz)); u32(UInt32(hz * 2)); u16(2); u16(16)
  d.append(contentsOf: Array("data".utf8)); u32(dane)
  probki.withUnsafeBufferPointer { b in
    for v in b { u16(UInt16(bitPattern: v)) }
  }
  return d
}

// MARK: - transkrypcja przez dockd (wariant A)
/// Adres transkrypcji: ten sam port co strona tablicy (domyślnie http://127.0.0.1:47823), ścieżka stała. Tylko
/// host lokalny: nagranie idzie zwykłym HTTP, więc strona tablicy z innego hosta = nil (bez wysyłki poza Maca).
/// Bez IPv6: dockd słucha na 127.0.0.1.
let HOSTY_LOKALNE: Set<String> = ["127.0.0.1", "localhost"]
public func adresTranskrypcji(strona: URL) -> URL? {
  guard let h = strona.host?.lowercased(), HOSTY_LOKALNE.contains(h) else { return nil }
  var c = URLComponents()
  c.scheme = strona.scheme ?? "http"
  c.host = strona.host ?? "127.0.0.1"
  c.port = strona.port
  c.path = "/api/commander/transcribe"
  return c.url
}
/// Żądanie jak strona tablicy (dock-server.ts): X-MC-Dock: 1, JSON, {"audio":"<base64>","mimeType":"audio/wav"}.
/// Bez nagłówka Origin (dockd przyjmuje tylko Origin równy hostowi albo żaden).
/// `jezyk` = język tego nagrania (`pl` albo `en`); nil = bez pola, usługa bierze ustawienie globalne.
public func zadanieTranskrypcji(adres: URL, wavDane: Data, limitS: Double = 110, jezyk: String? = nil) -> URLRequest {
  var r = URLRequest(url: adres, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: limitS)
  r.httpMethod = "POST"
  r.setValue("1", forHTTPHeaderField: "X-MC-Dock")
  r.setValue("application/json", forHTTPHeaderField: "Content-Type")
  var cialo = ["audio": wavDane.base64EncodedString(), "mimeType": "audio/wav"]
  if let j = jezyk, j == "pl" || j == "en" { cialo["language"] = j }
  r.httpBody = try? JSONSerialization.data(withJSONObject: cialo)
  return r
}

public enum WynikTranskrypcji: Equatable {
  case tekst(String)
  case zajete                   // 409: trwa inna transkrypcja (np. z tablicy)
  case brakWhispera             // 503: dockd bez commandera albo bez whispera/ffmpeg/modelu
  case brakDockd                // brak połączenia (dockd nie działa)
  case nieRozpoznano            // 422: pusto, za krótko, za długo
  case anulowane
  case blad(String)             // do logu i pigułki: tylko kod/rodzaj, nigdy treść nagrania

  /// Komunikat na pigułce.
  public var komunikat: String {
    switch self {
    case .tekst: return ""
    case .zajete: return "Trwa inna transkrypcja"
    case .brakWhispera: return "Dyktowanie wymaga whispera w dockd"
    case .brakDockd: return "Brak dockd — dyktowanie niedostępne"
    case .nieRozpoznano: return "Nie rozpoznano mowy"
    case .anulowane: return "Anulowano"
    case let .blad(s): return "Błąd transkrypcji (\(s))"
    }
  }
  /// Czy przy tym wyniku próbujemy whisper-cli bezpośrednio (wariant B).
  public var zapasWhisper: Bool { self == .brakWhispera || self == .brakDockd }
}

/// Odpowiedź dockd → wynik. Tekst przycinamy z białych znaków; pusty = nie rozpoznano.
func wynikTranskrypcji(status: Int, dane: Data?) -> WynikTranskrypcji {
  switch status {
  case 200:
    guard let d = dane, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          (o["ok"] as? Bool) == true, let t = o["text"] as? String else { return .blad("200 bez tekstu") }
    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    return s.isEmpty ? .nieRozpoznano : .tekst(s)
  case 409: return .zajete
  case 503: return .brakWhispera
  case 422: return .nieRozpoznano
  case 499: return .anulowane
  default: return .blad("HTTP \(status)")
  }
}
/// Błąd sieci (URLError) → wynik: brak połączenia = brak dockd, przerwane przez nas = anulowane.
func wynikBleduSieci(kod: Int) -> WynikTranskrypcji {
  switch kod {
  case NSURLErrorCancelled: return .anulowane
  case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet:
    return .brakDockd
  case NSURLErrorTimedOut: return .blad("limit czasu")
  default: return .blad("sieć \(kod)")
  }
}

/// Wysyłka do dockd. `koniec` wołane raz, na kolejce URLSession (nie na głównej). Zwraca zadanie do anulowania.
@discardableResult
public func wyslijDoTranskrypcji(_ r: URLRequest, sesja: URLSession, koniec: @escaping (WynikTranskrypcji) -> Void) -> URLSessionDataTask {
  let t = sesja.dataTask(with: r) { dane, odp, err in
    if let e = err as NSError? { koniec(wynikBleduSieci(kod: e.domain == NSURLErrorDomain ? e.code : -1)); return }
    koniec(wynikTranskrypcji(status: (odp as? HTTPURLResponse)?.statusCode ?? 0, dane: dane))
  }
  t.resume()
  return t
}
/// Sesja HTTP do dockd: bez pamięci podręcznej, ciasteczek i proxy (127.0.0.1 nie może pójść przez proxy).
public func sesjaDockd() -> URLSession {
  let c = URLSessionConfiguration.ephemeral
  c.timeoutIntervalForRequest = 110       // dockd: ffmpeg 15 s + whisper 90 s
  c.timeoutIntervalForResource = 120
  c.waitsForConnectivity = false
  c.urlCache = nil
  c.httpCookieStorage = nil
  c.connectionProxyDictionary = [:]
  return URLSession(configuration: c)
}

// MARK: - wstawianie
public enum SposobWstawienia: Equatable { case ax, schowekCmdV, tylkoSchowek }

/// Przed wstawieniem: fokus inny niż na starcie → tylko schowek (nigdy nie wstawiamy do innego elementu).
/// Wartość pola nieczytelna → od razu ⌘V (bez odczytu nie sprawdzimy, czy AX zadziałał, a ślepe AX + ⌘V
/// wstawiłoby tekst dwa razy).
public func sposobWstawienia(tenSamFokus: Bool, wartoscCzytelna: Bool) -> SposobWstawienia {
  guard tenSamFokus else { return .tylkoSchowek }
  return wartoscCzytelna ? .ax : .schowekCmdV
}
/// Weryfikacja wstawienia przez AX (kAXSelectedTextAttribute „udaje sukces” w polach webowych i Electronie):
/// udane, gdy wartość pola się zmieniła; zamiana zaznaczenia na identyczny tekst też jest w porządku.
public func wstawienieAXUdane(przed: String?, po: String?, zaznaczonePrzed: String?, tekst: String) -> Bool {
  guard let po, let przed else { return false }
  return po != przed || zaznaczonePrzed == tekst
}

// MARK: - zapas: whisper-cli bez dockd (wariant B)
let WHISPER_DOMYSLNY = "/opt/homebrew/bin/whisper-cli"
public func modelWhispera(dom: String = NSHomeDirectory()) -> String { (dom as NSString).appendingPathComponent(".cache/whisper/ggml-large-v3-turbo.bin") }

/// Ścieżka whisper-cli z ~/.modular-context/dock/settings.json → bins.whisper (tylko bezwzględna), inaczej domyślna.
/// `null` w ustawieniach = whisper celowo wyłączony.
public func sciezkaWhispera(ustawienia: Data?) -> String? {
  guard let d = ustawienia, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
        let bins = o["bins"] as? [String: Any], bins.keys.contains("whisper") else { return WHISPER_DOMYSLNY }
  if bins["whisper"] is NSNull { return nil }
  if let s = bins["whisper"] as? String, s.hasPrefix("/") { return s }
  return WHISPER_DOMYSLNY
}
/// Argumenty jak w commander-voice.ts (CV:106): polski, wynik do pliku .txt, bez postępu i znaczników czasu, 4 wątki.
func argumentyWhispera(model: String, wav: String, wyjscie: String) -> [String] {
  ["-m", model, "-f", wav, "-l", "pl", "-otxt", "-of", wyjscie, "-np", "-nt", "-t", "4"]
}

/// Uruchomienie whisper-cli w katalogu tymczasowym 0700 (sprzątany zawsze). Blokuje wywołującego — tylko w tle.
/// `anuluj` sprawdzane co 100 ms; limit czasu jak w dockd (90 s). stdout/stderr idą w próżnię (mogą zawierać treść).
public final class WhisperLokalny {
  let bin: String, model: String, limitS: Double
  private let zamek = NSLock()
  private var proces: Process?
  private var anulowany = false
  public init(bin: String, model: String, limitS: Double = 90) { self.bin = bin; self.model = model; self.limitS = limitS }

  /// Czy jest czym transkrybować (binarka wykonywalna, model czytelny).
  public var dostepny: Bool {
    let fm = FileManager.default
    return bin.hasPrefix("/") && fm.isExecutableFile(atPath: bin) && fm.isReadableFile(atPath: model)
  }
  public func anuluj() {
    zamek.lock(); anulowany = true; let p = proces; zamek.unlock()
    if let p, p.isRunning { p.terminate() }
  }

  public func transkrybuj(_ wavDane: Data) -> WynikTranskrypcji {
    guard dostepny else { return .brakWhispera }
    let fm = FileManager.default
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("ekranik-dykt-" + UUID().uuidString)
    do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
    catch { return .blad("katalog tymczasowy") }
    defer { try? fm.removeItem(atPath: dir) }
    let wavSciezka = (dir as NSString).appendingPathComponent("audio.wav"), wyj = (dir as NSString).appendingPathComponent("transcript")
    guard fm.createFile(atPath: wavSciezka, contents: wavDane, attributes: [.posixPermissions: 0o600]) else { return .blad("zapis nagrania") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bin)
    p.arguments = argumentyWhispera(model: model, wav: wavSciezka, wyjscie: wyj)
    p.currentDirectoryURL = URL(fileURLWithPath: dir)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    zamek.lock()
    if anulowany { zamek.unlock(); return .anulowane }
    proces = p
    zamek.unlock()
    do { try p.run() } catch { return .blad("whisper-cli się nie uruchomił") }
    // anuluj() między `proces = p` a run() widzi proces jeszcze nieuruchomiony i go nie kończy: sprawdzamy jeszcze raz.
    zamek.lock(); let poRun = anulowany; zamek.unlock()
    if poRun { p.terminate() }
    let start = Date()
    while p.isRunning {
      if Date().timeIntervalSince(start) > limitS { p.terminate(); p.waitUntilExit(); return .blad("whisper-cli: limit czasu") }
      Thread.sleep(forTimeInterval: 0.1)
    }
    zamek.lock(); let anul = anulowany; proces = nil; zamek.unlock()
    if anul { return .anulowane }
    guard p.terminationStatus == 0 else { return .blad("whisper-cli kod \(p.terminationStatus)") }
    let txt = wyj + ".txt"
    guard let a = try? fm.attributesOfItem(atPath: txt), let rozm = a[.size] as? NSNumber, rozm.intValue <= 20_000,
          let s = try? String(contentsOfFile: txt, encoding: .utf8) else { return .nieRozpoznano }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t.count > 4000 ? .nieRozpoznano : .tekst(t)
  }
}
