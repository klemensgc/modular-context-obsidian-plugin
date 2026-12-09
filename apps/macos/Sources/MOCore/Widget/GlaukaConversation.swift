// Rozmowa z Glauką w widgecie (R3 W2, G1; WP-GLAUKA-ROZMOWA §4, §6, §7, §9): klik w sowę albo w garb widgetu → obok
// sowy kapsuła z ołówkiem (pole tekstowe, Enter wysyła, Esc zamyka) i falą (klik zaczyna nagrywanie, drugi klik kończy
// i wysyła; cisza ≥ 1,2 s po mowie też kończy). Wiadomość idzie do planu z personą Glauki (`POST /api/commander/plan
// {persona:"glauka", conversationId, surface:"widget", aboutId?}`); odpowiedź w dymku pod sową: krótkie `say` (czytane
// głosem), pod nim `points`, akcje z `suggestions` jako pigułki. Wątek (≤ 8 wymian, `conversationId`, 20 min bez
// wymiany = nowy) trwa po zamknięciu dymku — ponowne otwarcie kontynuuje rozmowę, „‹ 2/3” przegląda poprzednie wymiany.
// Po odpowiedzi: mowa → koniec mowy + 400 ms → nasłuch 6 s (FOLLOW) → mowa = kolejne pytanie w tym samym wątku;
// bezpieczniki pętli w `GlaukaLoopGuard`, halucynacje rozpoznawania w `WhisperNoise`.
// Glauka NIGDY nie wysyła sama: `send`/`answer`/`stop` czekają na klik albo pełną frazę zgody (`GlaukaConfirm`)
// z odliczaniem 3 s i „Cancel”; `open`/`follow` z `run:"now"` (wprost wydane polecenie) wykonują się od razu.
// Stary demon (bez pola `glauka`): `reply` w dymku, mowa skrótem `SpeechPolicy.shorten`, akcje tylko z `deliveries`
// (jedna pigułka „Send to X and Y” na plan) i celu auto. Tryb „cel” (przełącznik auto odpowiedział `needs-goal`):
// kapsuła pyta „Goal for Docs?”, a tekst albo głos idzie wprost do `/api/superagent/goal`.
// Autopilot etap 1 (projekt §2, §4; plan F1-APP): klik w sowę od razu otwiera mikrofon i pole tekstowe
// (`tapOwl(listen:)`, ustawienie „Click starts listening”); koniec mówienia drugim klikiem albo Enterem (cisza nie
// kończy, `AutoEndpoint`); pierwszy znak z klawiatury w trakcie nagrania kasuje nagranie i przechodzi w pisanie,
// znak zostaje w polu (`typedWhileRecording`); klik w inne okno w trakcie nagrania, rozpoznawania i myślenia nie
// zamyka rozmowy (zamyka Esc i ×); 3 s bez mowy = „I can't hear you” z nazwą mikrofonu; przełącznik PL/EN
// (`inputLang`, domyślnie język z ustawień) idzie do nagrania; głosem odpowiada tylko, gdy pytanie padło głosem.
// Maszyna bez AppKit: wejścia (z zegarem ms) → stan + efekty do wykonania przez aplikację.
import Foundation

public enum GlaukaCapsulePhase: String, Equatable, Sendable {
  /// Kapsuły nie ma.
  case closed
  /// Kapsuła z ołówkiem i falą.
  case choose
  /// Pole tekstowe.
  case typing
  /// Nagrywa (fala aktywna; drugi klik albo cisza po mowie kończy).
  case recording
  /// Nagranie skończone, czeka na tekst z rozpoznawania.
  case transcribing
  /// Czeka na plan albo na ustawienie celu.
  case thinking
  /// Odpowiedź w dymku (kapsuła zostaje do dalszej rozmowy).
  case reply
  /// Nasłuch po odpowiedzi (FOLLOW, 6 s): mikrofon otwarty, mowa przechodzi w nagranie.
  case follow
}

/// Jedna wiadomość z planu: komu i co dokładnie pójdzie (pokazywane w dymku przed kliknięciem).
public struct GlaukaOutgoing: Equatable, Sendable, Identifiable {
  public var agentId: String
  public var name: String
  public var text: String

  public var id: String { agentId }

  public init(agentId: String, name: String, text: String) {
    self.agentId = agentId
    self.name = name
    self.text = text
  }
}

/// Propozycja starego demona (bez pola `glauka`). Plan komendanta jest jednorazowy i `/api/commander/send {planId}`
/// wysyła WSZYSTKIE jego wiadomości naraz — dlatego jedna pigułka na plan z listą odbiorców.
public enum GlaukaProposal: Equatable, Sendable, Identifiable {
  case send(planId: String, deliveries: [GlaukaOutgoing])
  case startAuto(agentId: String, name: String, goal: String)

  public var id: String {
    switch self {
    case let .send(p, _): return "send:\(p)"
    case let .startAuto(a, _, _): return "auto:\(a)"
    }
  }

  public var label: String {
    switch self {
    case let .send(_, d): return "Send to \(GlaukaProposal.recipients(d.map(\.name)))"
    case let .startAuto(_, n, _): return "Start auto for \(n)"
    }
  }

  /// „Deck”, „Deck and Docs”, „3 agents” (pełna lista odbiorców i treści stoi nad pigułką).
  public static func recipients(_ names: [String]) -> String {
    switch names.count {
    case 0: return "agent"
    case 1: return names[0]
    case 2: return "\(names[0]) and \(names[1])"
    default: return "\(names.count) agents"
    }
  }

  /// Co dokładnie zrobi klik: (etykieta, treść) — „To Deck” + prompt, „Goal for Docs” + cel.
  public var shown: [(label: String, text: String)] {
    switch self {
    case let .send(_, d): return d.map { ("To \($0.name)", $0.text) }
    case let .startAuto(_, n, g): return [("Goal for \(n)", g)]
    }
  }
}

public enum GlaukaCapsuleEffect: Equatable, Sendable {
  case startRecording
  case stopRecording
  case cancelRecording
  /// Plan w wątku `conversationId` stanu.
  case plan(message: String, aboutId: String?)
  /// Przerwij pytanie w drodze (aplikacja zrywa połączenie; usługa przerywa wtedy model i nic nie dopisuje do wątku).
  case cancelPlan
  case setGoal(agentId: String, goal: String)
  case sendPlan(planId: String, names: [String])
  /// Pole tekstowe dostaje klawiaturę (panel staje się kluczowy).
  case focusText
  /// Klawiatura oddana (panel przestaje być kluczowy).
  case releaseText
  /// Przeczytaj odpowiedź (`say` albo skrót `reply`) w języku rozmowy.
  case speak(text: String, lang: String)
  /// Ucisz mowę (nagranie, wyciszenie, zamknięcie).
  case stopSpeaking
  /// Po końcu mowy + 400 ms otwórz nasłuch FOLLOW (aplikacja odmierza ogon i woła `followOpened`).
  case openFollowMic
  /// Wykonaj akcję z rozmowy (trasa wg rodzaju).
  case runSuggestion(GlaukaSuggestion)
  /// Stuknięcie w kartę prośby o odczyt pliku: usługa czyta zatwierdzony plik i odpowiada na tę samą wiadomość.
  case readFile(id: String)
  /// „no” na karcie prośby.
  case denyRead(id: String)
  /// `POST /api/glauka/did` po wykonanej akcji.
  case reportDid(GlaukaDid)
}

public struct GlaukaGoalTarget: Equatable, Sendable {
  public var id: String
  public var name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// Wątek rozmowy (§4): identyfikator `c_` + 12 hex, 8 wymian, 20 min bez wymiany = nowy wątek.
public enum GlaukaThread {
  public static let maxExchanges = 8
  public static let ttlMs: Double = 20 * 60 * 1000

  /// `^c_[0-9a-f]{12}$` (bajt po bajcie, jak identyfikatory mostu).
  public static func isConversationId(_ s: String) -> Bool {
    let b = Array(s.utf8)
    guard b.count == 14, b[0] == 0x63, b[1] == 0x5F else { return false }
    return b[2...].allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }

  /// Nowy identyfikator z 48 bitów losowych.
  public static func newId(_ random: UInt64 = UInt64.random(in: 0...UInt64.max)) -> String {
    let hex = String(random & 0xFFFF_FFFF_FFFF, radix: 16)
    return "c_" + String(repeating: "0", count: max(0, 12 - hex.count)) + hex
  }
}

/// Jedna wymiana wątku: pytanie właściciela i odpowiedź Glauki.
public struct GlaukaExchange: Equatable, Sendable {
  public var you: String
  /// Chwila odpowiedzi (ms).
  public var at: Double
  /// Krótka odpowiedź (`glauka.say`) albo całe `reply` starego demona.
  public var say: String?
  public var points: [String] = []
  public var lang: String
  public var suggestions: [GlaukaSuggestion] = []
  /// Treść poleceń planu (pokazywana nad „Send to …”).
  public var outgoing: [GlaukaOutgoing] = []
  /// Propozycje starego demona (wysyłka planu, cel auto).
  public var proposals: [GlaukaProposal] = []
  /// Odpowiedź bez pola `glauka` (stary demon).
  public var legacy = false
  /// `glauka.journal` (`partial` → „zapis może być niepełny” mówi model; tu do logu i zrzutów).
  public var journal: String?
  /// Potwierdzenie zmiany modelu wątku (wiersz ze znakiem ✓ nad odpowiedzią).
  public var modelNote: String?
  /// Prompt z tej odpowiedzi stoi jako karta szkicu pod wcięciem (nazwa adresata); wysyła go wyłącznie gest na karcie.
  public var draftFor: String?
  /// Odnośniki pod odpowiedzią (z pola `links` usługi), zdanie o źródle i pliki z wiadomości (prośby i odmowy).
  public var links: [GlaukaLink] = []
  public var source: String?
  public var reads: [GlaukaReadAsk] = []
  /// Id szkicu z tej odpowiedzi: dopisek „under the notch” tylko wtedy, gdy to wciąż bieżąca karta (`underNotch`).
  public var draftId: String?
  /// Prompt bez karty (pod wcięciem czeka inny szkic): zostaje w rozmowie jako tekst do skopiowania, bez wysyłki.
  public var held: GlaukaHeldPrompt?

  public init(you: String, at: Double, say: String?, lang: String) {
    self.you = you
    self.at = at
    self.say = say
    self.lang = lang
  }
}

public struct GlaukaConversation: Equatable, Sendable {
  /// `reply` starego demona w dymku (§5.1: `reply` ≤ 600).
  public static let maxReply = 600

  public private(set) var phase: GlaukaCapsulePhase = .closed
  public private(set) var aboutId: String?
  public private(set) var aboutName: String?
  public private(set) var goalFor: GlaukaGoalTarget?
  public var draft = ""
  /// Wątek (§4).
  public private(set) var conversationId: String
  public private(set) var exchanges: [GlaukaExchange] = []
  /// Pytanie w drodze (dymek pokazuje je nad „Thinking…”).
  public private(set) var pending: String?
  /// Chwila wysłania pytania w drodze (ms; 0 = nieznana): linia „Thinking… 12 s” liczy od niej.
  public private(set) var thinkingSince: Double = 0
  /// Przeglądana wymiana (indeks w `exchanges`); nil = najnowsza.
  public private(set) var viewing: Int?
  /// Akcja w trakcie (id sugestii albo propozycji).
  public private(set) var busyProposal: String?
  /// Jedna szara linia: błąd albo wynik akcji („Sent to Invoices.”).
  public private(set) var note: String?
  /// Odliczanie po zgodzie słowem.
  public private(set) var countdown: GlaukaCountdown?
  /// Głośnik w dymku: cisza do końca wątku.
  public private(set) var muted = false
  /// Bezpieczniki nasłuchu po odpowiedzi.
  public private(set) var loop = GlaukaLoopGuard()
  /// Bieżące nagranie zaczął FOLLOW (bez kliknięcia).
  public private(set) var autoTake = false
  /// Jednorazowa notka głosu („Using Mac voice — …”).
  public private(set) var voiceNote: String?
  /// Ostatnia wymiana (ms) — do 20 min ważności wątku.
  public private(set) var lastAt: Double = 0
  /// Język nagrania (przełącznik PL/EN w polu): `pl` | `en`, domyślnie język z ustawień.
  public private(set) var inputLang: String
  /// Pytanie w drodze padło głosem (odpowiedź czytana tylko wtedy).
  public private(set) var askedByVoice = false
  /// „I can't hear you” w trakcie bieżącego nagrania (nagranie trwa).
  public private(set) var hearWarning: String?
  /// Pierwszy znak skasował nagranie (linia pod polem: „Mic is off while you type”, makieta 02).
  public private(set) var micOffByTyping = false
  /// Plakietka modelu wątku przy nazwie Glauki (`opus · high`); nil = model z Ustawień. Znika z nową rozmową i po 20 min.
  public private(set) var modelBadge: String?
  /// Numer pytania w drodze: rośnie przy każdym pytaniu i przy jego przerwaniu. Odpowiedź, która wraca z innym numerem,
  /// należy do przerwanego pytania i aplikacja ją pomija.
  public private(set) var ticket = 0

  public init(conversationId: String = GlaukaThread.newId(), inputLang: String = "en") {
    self.conversationId = GlaukaThread.isConversationId(conversationId) ? conversationId : GlaukaThread.newId()
    self.inputLang = GlaukaConversation.validLang(inputLang)
  }

  /// `pl` albo `en` (wszystko inne → `en`).
  public static func validLang(_ l: String) -> String { l.lowercased().hasPrefix("pl") ? "pl" : "en" }

  /// Etykieta przełącznika w polu.
  public var inputLangLabel: String { inputLang == "pl" ? "PL" : "EN" }

  /// Przełącznik PL/EN. W trakcie nagrania nowy język obowiązuje od następnego nagrania (bieżące trwa).
  public mutating func toggleLang() {
    inputLang = inputLang == "pl" ? "en" : "pl"
    loop.touched()
  }

  /// Język z ustawień (przy otwarciu rozmowy, gdy właściciel nie przełączał w tej rozmowie).
  public mutating func setInputLang(_ l: String) { inputLang = GlaukaConversation.validLang(l) }

  public var isOpen: Bool { phase != .closed }

  /// Wcześniejsze wymiany wątku nad bieżącą (najstarsza pierwsza): w czasie myślenia wszystkie, inaczej bez ostatniej,
  /// którą pokazuje odpowiedź z akcjami. Rozmowa w widżecie przewija je w jednym widoku.
  public var history: [GlaukaExchange] {
    phase == .thinking || pending != nil ? exchanges : Array(exchanges.dropLast())
  }

  /// Wymiana `index` mówi „· under the notch” tylko wtedy, gdy jej szkic jest bieżącą kartą (`cardDraftId`, zob.
  /// `GlaukaDraftCard.notchDraftId`), i tylko ostatnia z wymian, które ten szkic odświeżały. Pozostałe: samo „Draft for X”.
  public func underNotch(at index: Int, cardDraftId: String?) -> Bool {
    guard let id = cardDraftId, exchanges.indices.contains(index), exchanges[index].draftId == id else { return false }
    return exchanges.lastIndex { $0.draftId == id } == index
  }

  /// Indeks pokazanej wymiany w `exchanges` (przeglądana albo najnowsza).
  public var shownIndex: Int? {
    if let v = viewing, exchanges.indices.contains(v) { return v }
    return exchanges.isEmpty ? nil : exchanges.count - 1
  }

  /// Wymiana w dymku (przeglądana albo najnowsza).
  public var shown: GlaukaExchange? {
    if let v = viewing, exchanges.indices.contains(v) { return exchanges[v] }
    return exchanges.last
  }

  /// „2/3” — pozycja przeglądanej wymiany (nil przy jednej wymianie).
  public var position: (index: Int, count: Int)? {
    guard exchanges.count > 1 else { return nil }
    let i = (viewing.flatMap { exchanges.indices.contains($0) ? $0 : nil } ?? exchanges.count - 1) + 1
    return (i, exchanges.count)
  }

  /// Przeglądana jest starsza wymiana (akcje i zgoda słowem dotyczą tylko najnowszej).
  public var browsing: Bool { viewing != nil && viewing != exchanges.count - 1 }

  /// Ostatnia wiadomość właściciela (pytanie w drodze albo pytanie pokazanej wymiany).
  public var you: String? { pending ?? (phase == .thinking ? nil : shown?.you) }
  /// Odpowiedź w dymku (`say` albo `reply` starego demona).
  public var reply: String? { phase == .thinking ? nil : shown?.say }
  public var points: [String] { phase == .thinking ? [] : (shown?.points ?? []) }
  /// Potwierdzenie zmiany modelu pokazanej wymiany.
  public var modelNote: String? { phase == .thinking ? nil : shown?.modelNote }
  /// Odnośniki, zdanie o źródle i pliki pokazanej odpowiedzi.
  public var links: [GlaukaLink] { phase == .thinking ? [] : (shown?.links ?? []) }
  public var source: String? { phase == .thinking ? nil : shown?.source }
  public var reads: [GlaukaReadAsk] { phase == .thinking ? [] : (shown?.reads ?? []) }
  /// Prośba o odczyt czekająca w najnowszej odpowiedzi (karta „Read …?”); w przeglądanej starszej wymianie jej nie ma.
  public var pendingRead: GlaukaReadAsk? {
    guard phase != .thinking, !browsing else { return nil }
    return exchanges.last?.reads.first { $0.state == .ask }
  }
  /// Akcje najnowszej wymiany (przeglądanie starszej = bez akcji).
  public var suggestions: [GlaukaSuggestion] {
    guard phase != .thinking, !browsing else { return [] }
    return exchanges.last?.suggestions ?? []
  }
  public var proposals: [GlaukaProposal] {
    guard phase != .thinking, !browsing else { return [] }
    return exchanges.last?.proposals ?? []
  }
  /// Treść polecenia nad „Send to …” (sugestia `send` najnowszej wymiany).
  public var outgoingShown: [GlaukaOutgoing] {
    guard suggestions.contains(where: { $0.kind == .send }) else { return [] }
    return exchanges.last?.outgoing ?? []
  }
  /// Język rozmowy (ostatniej odpowiedzi).
  public var lang: String { exchanges.last?.lang ?? "en" }

  /// Podpowiedź w polu / nagłówek kapsuły.
  public var prompt: String {
    if let g = goalFor { return "Goal for \(g.name)?" }
    if let n = aboutName, !n.isEmpty { return "About \(n)" }
    return "Ask Glauka"
  }

  // MARK: otwieranie

  /// Mikrofon pracuje dla tej rozmowy: nagranie, nasłuch albo rozpoznawanie nagranego.
  private var holdsMic: Bool { phase == .recording || phase == .follow || phase == .transcribing }

  /// Klik w sowę. Zamknięta rozmowa: kapsuła; z `listen` (ustawienie „Click starts listening”, domyślnie tak) od razu
  /// nagranie i kursor w polu. Otwarta: z `listen` klik zaczyna albo kończy nagranie (drugi klik wysyła), w trakcie
  /// rozpoznawania i myślenia nic nie robi; bez `listen` — jak dotąd zamyka. Wątek starszy niż 20 min → nowy.
  public mutating func tapOwl(aboutId: String? = nil, aboutName: String? = nil, now: Double = 0,
                              listen: Bool = false) -> [GlaukaCapsuleEffect] {
    if phase != .closed {
      guard listen else { return close() }
      switch phase {
      case .transcribing, .thinking: return []
      case .recording: return wave()
      case .choose, .typing, .reply, .follow:
        let fx = wave()
        return phase == .recording ? fx.filter { $0 != .releaseText } + [.focusText] : fx
      case .closed: return []
      }
    }
    expireIfStale(now: now)
    self.aboutId = aboutId
    self.aboutName = aboutName
    goalFor = nil
    note = nil
    viewing = nil
    loop.touched()
    phase = exchanges.isEmpty ? .choose : .reply
    guard listen else { return [] }
    return wave() + [.focusText]
  }

  /// Pierwszy znak z klawiatury w trakcie klikniętego nagrania: nagranie anulowane, kapsuła w pisaniu, tekst pola
  /// (z tym znakiem) zostaje. W innych fazach to zwykła zmiana szkicu.
  public mutating func typedWhileRecording(_ text: String) -> [GlaukaCapsuleEffect] {
    draft = text
    guard phase == .recording || phase == .follow, !text.isEmpty else { return [] }
    phase = .typing
    autoTake = false
    hearWarning = nil
    micOffByTyping = true
    note = nil
    loop.touched()
    return [.cancelRecording, .focusText]
  }

  /// 3 s bez mowy od startu nagrania (`AutoEndpoint.notHearing`): zdanie z nazwą mikrofonu, nagranie trwa.
  public mutating func notHearing(device: String?) {
    guard phase == .recording, !autoTake else { return }
    hearWarning = GlaukaConversation.cantHear(device: device)
  }

  /// „I can't hear you · Desk Mic USB” — mieści się w polu kapsuły (300 pt); bez nazwy: „· check the mic”.
  public static func cantHear(device: String?) -> String {
    let d = device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return "I can't hear you · " + (d.isEmpty ? "check the mic" : String(d.prefix(18)))
  }

  /// „New chat”: nowy wątek, pusty dymek. Nagranie starego wątku (także rozpoznawane) jest anulowane: jego tekst nie
  /// trafia do nowego.
  public mutating func newChat(id: String = GlaukaThread.newId()) -> [GlaukaCapsuleEffect] {
    var fx: [GlaukaCapsuleEffect] = []
    if holdsMic { fx.append(.cancelRecording) }
    if phase == .thinking { fx.append(.cancelPlan) }
    fx.append(.stopSpeaking)
    let open = phase != .closed
    let keepAbout = (aboutId, aboutName)
    let next = ticket + 1
    self = GlaukaConversation(conversationId: id)
    (aboutId, aboutName) = keepAbout
    ticket = next
    phase = open ? .choose : .closed
    return fx
  }

  /// Przełącznik auto odpowiedział `needs-goal`: kapsuła pyta o cel i od razu daje pole tekstowe.
  public mutating func askGoal(_ target: GlaukaGoalTarget) -> [GlaukaCapsuleEffect] {
    var fx: [GlaukaCapsuleEffect] = []
    if holdsMic { fx.append(.cancelRecording) }
    goalFor = target
    aboutId = target.id
    aboutName = target.name
    pending = nil
    note = nil
    draft = ""
    countdown = nil
    phase = .typing
    return fx + [.focusText]
  }

  public mutating func pencil() -> [GlaukaCapsuleEffect] {
    loop.touched()
    switch phase {
    case .choose, .reply:
      phase = .typing
      note = nil
      return [.focusText]
    case .follow:
      phase = .typing
      autoTake = false
      return [.cancelRecording, .focusText]
    case .typing:
      return [.focusText]
    default:
      return []
    }
  }

  /// Fala (albo garb): klik zaczyna nagrywanie (ucisza mowę: barge-in), drugi klik kończy i wysyła.
  public mutating func wave() -> [GlaukaCapsuleEffect] {
    loop.touched()
    switch phase {
    case .choose, .typing, .reply:
      let wasTyping = phase == .typing
      micOffByTyping = false
      phase = .recording
      autoTake = false
      note = nil
      hearWarning = nil
      countdown = nil
      return (wasTyping ? [.releaseText] : []) + [.stopSpeaking, .startRecording]
    case .follow:
      // Klik w trakcie nasłuchu: to samo nagranie trwa jako zwykłe (koniec drugim klikiem albo ciszą).
      phase = .recording
      autoTake = false
      return []
    case .recording:
      phase = .transcribing
      hearWarning = nil
      return [.stopRecording]
    default:
      return []
    }
  }

  /// Klik w okno widgetu (skorupa, garb) przy otwartej rozmowie NIE zamyka jej (§9, P0 klik-stop): garb sam prowadzi
  /// nagranie. Klik gdzie indziej poza sową i dymkiem — zamyka (jak Esc), chyba że trwa odliczanie zgody.
  /// Autopilot etap 1 (projekt §4 w. 3): w trakcie nagrania, nasłuchu, rozpoznawania i myślenia klik w inne okno
  /// nie zamyka rozmowy — zamyka Esc i ×.
  public mutating func outsideClick(inWidget: Bool) -> [GlaukaCapsuleEffect] {
    guard isOpen, !inWidget else { return [] }
    switch phase {
    case .recording, .transcribing, .thinking, .follow: return []
    default: return close()
    }
  }

  /// Enter w polu tekstowym. W trakcie klikniętego nagrania (pole puste) Enter kończy nagranie i wysyła.
  public mutating func submit(now: Double = 0) -> [GlaukaCapsuleEffect] {
    if phase == .recording, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return wave()
    }
    guard phase == .typing else { return [] }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    draft = ""
    micOffByTyping = false
    loop.touched()
    askedByVoice = false
    return [.releaseText] + utterance(text, now: now)
  }

  /// Galeria 2A (projekt §5): pytanie trafia do aktywnego doradcy, nie do Glauki. Zwraca tekst z pola (po przycięciu;
  /// pusty = pytanie domyślne) albo nil, gdy pole nie przyjmuje teraz pytania. Pole wraca do wyboru, bez wymiany
  /// w rozmowie z Glauką i bez szkicu.
  public mutating func handToAdvisor(voice: String? = nil) -> String? {
    switch phase {
    case .typing, .choose, .reply: guard voice == nil else { return nil }
    case .recording, .transcribing, .follow: guard voice != nil else { return nil }
    default: return nil
    }
    let t = (voice ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
    if voice == nil { draft = "" }
    autoTake = false
    askedByVoice = voice != nil
    phase = exchanges.isEmpty ? .choose : .reply
    return t
  }

  /// Tekst z rozpoznawania mowy (po drugim kliku fali, ciszy albo z FOLLOW).
  public mutating func voiceText(_ text: String, now: Double = 0) -> [GlaukaCapsuleEffect] {
    guard phase == .transcribing || phase == .recording || phase == .follow else { return [] }
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if autoTake {
      autoTake = false
      // Z FOLLOW: szum, halucynacja albo jedno słowo = puste okno (nic nie idzie do planu).
      if WhisperNoise.isNoise(t) {
        loop.emptyWindow()
        phase = exchanges.isEmpty ? .choose : .reply
        return []
      }
      if GlaukaConfirm.classify(t) == .none { loop.autoQuestion() }
    }
    guard !t.isEmpty else {
      phase = exchanges.isEmpty ? .choose : .reply
      if exchanges.isEmpty { note = "I didn't catch that." }
      return []
    }
    askedByVoice = true
    hearWarning = nil
    return utterance(t, now: now)
  }

  /// Nagranie się nie udało (brak zgody, brak mowy, błąd silnika): jedno zdanie, kapsuła zostaje. Z FOLLOW — cicho.
  public mutating func voiceFailed(_ sentence: String) {
    guard phase == .recording || phase == .transcribing || phase == .follow else { return }
    let quiet = autoTake || phase == .follow
    autoTake = false
    hearWarning = nil
    phase = exchanges.isEmpty ? .choose : .reply
    if quiet { loop.emptyWindow() } else { note = sentence }
  }

  /// Wypowiedź właściciela: zgoda / odmowa dla jedynej sugestii `confirm` albo nowa wiadomość do Glauki.
  private mutating func utterance(_ text: String, now: Double) -> [GlaukaCapsuleEffect] {
    if goalFor == nil, !browsing, let last = exchanges.last,
       let target = GlaukaConfirm.target(last.suggestions, answeredAt: last.at, now: now) {
      switch GlaukaConfirm.classify(text) {
      case .confirm:
        guard busyProposal == nil else { break }
        let label = target.confirmText ?? (lang == "pl" ? "Wykonuję" : "Doing it")
        countdown = GlaukaCountdown(suggestionId: target.id, text: label, endsAt: now + GlaukaConfirm.countdownMs)
        note = nil
        phase = .reply
        return [.stopSpeaking]
      case .deny:
        exchanges[exchanges.count - 1].suggestions.removeAll { $0.run == .confirm }
        note = lang == "pl" ? "Dobrze, nic nie wysyłam." : "Okay, nothing sent."
        phase = .reply
        return [.stopSpeaking]
      case .none:
        break
      }
    }
    return send(text, now: now)
  }

  private mutating func send(_ text: String, now: Double) -> [GlaukaCapsuleEffect] {
    expireIfStale(now: now)
    ticket += 1
    pending = text
    thinkingSince = now
    note = nil
    countdown = nil
    viewing = nil
    phase = .thinking
    if let g = goalFor {
      guard let goal = SuperagentCommands.normalizeGoal(text) else {
        pending = nil
        phase = .typing
        note = "Say the goal in a few words."
        return [.focusText]
      }
      return [.setGoal(agentId: g.id, goal: goal)]
    }
    return [.plan(message: text, aboutId: aboutId)]
  }

  private mutating func expireIfStale(now: Double) {
    guard !exchanges.isEmpty, now > 0, lastAt > 0, now - lastAt > GlaukaThread.ttlMs else { return }
    conversationId = GlaukaThread.newId()
    exchanges = []
    viewing = nil
    muted = false
    modelBadge = nil
  }

  // MARK: odpowiedzi

  /// Plan Glauki. Nowy demon (`glauka`): `say` + `points` + sugestie, mowa `say`, akcje `run:"now"` od razu. Stary
  /// demon: `reply` + propozycje (`deliveries`, cel). `name` = nazwa wiersza po id (z migawki).
  @discardableResult
  public mutating func planned(_ r: GlaukaPlanReply, name: (String) -> String?, now: Double = 0,
                               fallbackLang: String = "en") -> [GlaukaCapsuleEffect] {
    guard phase == .thinking else { return [] }
    let you = pending ?? ""
    pending = nil
    let out = r.plan.plan.deliveries.map { d in
      GlaukaOutgoing(agentId: d.agentId, name: d.agentName.isEmpty ? (name(d.agentId) ?? "agent") : d.agentName,
                     text: d.prompt)
    }
    var ex: GlaukaExchange
    var fx: [GlaukaCapsuleEffect] = []
    if let g = r.glauka {
      // Sama prośba o model: zdanie potwierdzenia stoi w wierszu ✓, bez powtórzenia jako odpowiedź.
      ex = GlaukaExchange(you: you, at: now, say: g.say.isEmpty || g.say == g.modelNote ? nil : g.say, lang: g.lang)
      ex.modelNote = g.modelNote
      ex.links = g.links
      ex.source = g.source
      ex.reads = g.reads
      modelBadge = g.modelLabel
      ex.points = g.points
      ex.journal = g.journal
      ex.outgoing = out
      ex.suggestions = g.suggestions.map { s in
        var s = s
        if s.agentName == nil, let a = s.agentId { s.agentName = name(a) }
        return s
      }
      // Prompt stoi jako karta szkicu: w rozmowie nie ma drugiej drogi wysyłki (pigułki ani zgody słowem).
      if let d = g.draft {
        ex.suggestions.removeAll { $0.kind == .send }
        ex.outgoing = []
        ex.draftFor = d.to?.name ?? out.first?.name ?? "agent"
        ex.draftId = d.id
      } else if let h = g.heldPrompt {
        // Prompt czeka za innym szkicem: tekst do skopiowania, bez pigułki wysyłki i bez zgody słowem.
        ex.suggestions.removeAll { $0.kind == .send }
        ex.outgoing = []
        ex.held = h
      }
      if GlaukaThread.isConversationId(g.conversationId) { conversationId = g.conversationId }
      if let say = ex.say, !muted, askedByVoice { fx.append(.speak(text: say, lang: g.lang)) }
      // Wprost wydane „otwórz / obserwuj” (`run:"now"`): jedna akcja od razu po odpowiedzi.
      if let s = ex.suggestions.first(where: { $0.run == .now && ($0.kind == .open || $0.kind == .follow) }) {
        fx.append(.runSuggestion(s))
      }
    } else {
      let reply = GlaukaConversation.clip(r.plan.plan.reply)
      let lang = SpeechLanguage.detect(you, fallback: fallbackLang)
      ex = GlaukaExchange(you: you, at: now, say: reply.isEmpty ? nil : reply, lang: lang)
      ex.legacy = true
      if !out.isEmpty { ex.proposals.append(.send(planId: r.plan.plan.id, deliveries: out)) }
      if let g = r.goal {
        ex.proposals.append(.startAuto(agentId: g.agentId, name: name(g.agentId) ?? "agent", goal: g.goal))
      }
      let short = SpeechPolicy.shorten(reply)
      if !short.isEmpty, !muted, askedByVoice { fx.append(.speak(text: short, lang: lang)) }
    }
    exchanges.append(ex)
    if exchanges.count > GlaukaThread.maxExchanges { exchanges.removeFirst(exchanges.count - GlaukaThread.maxExchanges) }
    lastAt = now
    viewing = nil
    phase = .reply
    if let first = fx.first(where: { if case .runSuggestion = $0 { return true } else { return false } }),
       case let .runSuggestion(s) = first {
      busyProposal = s.id
    }
    return fx
  }

  /// Zgoda na odczyt pliku z karty prośby: prośba znika z odpowiedzi, Glauka myśli nad tą samą wiadomością z plikiem.
  /// Działa tylko dla prośby, która czeka w najnowszej odpowiedzi.
  public mutating func approveRead(_ id: String, now: Double = 0) -> [GlaukaCapsuleEffect] {
    guard phase != .thinking, let ask = pendingRead, ask.request == id else { return [] }
    clearRead(id)
    ticket += 1
    pending = "read \(ask.path)"
    thinkingSince = now
    note = nil
    countdown = nil
    viewing = nil
    phase = .thinking
    return [.readFile(id: id)]
  }

  /// „no” na karcie prośby: prośba znika, pliku nikt nie czyta.
  public mutating func denyRead(_ id: String) -> [GlaukaCapsuleEffect] {
    guard let ask = pendingRead, ask.request == id else { return [] }
    clearRead(id)
    return [.denyRead(id: id)]
  }

  private mutating func clearRead(_ id: String) {
    guard let i = exchanges.indices.last else { return }
    exchanges[i].reads.removeAll { $0.state == .ask && $0.request == id }
  }

  /// Plan się nie udał: zdanie w szarej linii, a pytanie wraca do pola (chyba że w polu stoi już nowy tekst).
  /// Pole NIE przejmuje klawiatury: odpowiedź przychodzi z opóźnieniem, a właściciel może już pisać gdzie indziej
  /// (klawisze nie mogą trafić do Glauki bez jego gestu). Ponowienie: klik w pole albo ✎ i `↵`, bez przepisywania.
  @discardableResult
  public mutating func planFailed(_ sentence: String) -> [GlaukaCapsuleEffect] {
    guard phase == .thinking else { return [] }
    if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let p = pending { draft = p }
    pending = nil
    note = sentence
    phase = .typing
    return []
  }

  /// „esc stop” w trakcie myślenia: pytanie przerwane (połączenie zerwane, usługa przerywa model), prośba wraca do pola,
  /// jedno zdanie w szarej linii. Pole nie przejmuje klawiatury (jak po błędzie): ponowienie to klik w pole i `↵`.
  public mutating func stop() -> [GlaukaCapsuleEffect] {
    guard phase == .thinking else { return [] }
    ticket += 1
    if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let p = pending { draft = p }
    pending = nil
    note = lang == "pl" ? "Przerwane. Nic nie wysłano." : "Stopped. Nothing was sent."
    phase = .typing
    loop.touched()
    return [.cancelPlan]
  }

  /// Linia czekania: „Thinking…”, a po 8 s z sekundami („Thinking… 23 s”) — widać, że Glauka nadal pracuje.
  public func thinkingLine(now: Double) -> String {
    guard phase == .thinking, thinkingSince > 0, now - thinkingSince >= 8_000 else { return "Thinking…" }
    return "Thinking… \(Int((now - thinkingSince) / 1000)) s"
  }

  /// Wynik `/api/superagent/goal` z trybu „cel”.
  public mutating func goalResult(_ outcome: SuperagentOutcome, now: Double = 0) {
    guard phase == .thinking, let g = goalFor else { return }
    switch outcome {
    case .ok:
      var ex = GlaukaExchange(you: pending ?? "", at: now, say: "Auto is on for \(g.name). I'll keep you posted.", lang: "en")
      ex.legacy = true
      exchanges.append(ex)
      if exchanges.count > GlaukaThread.maxExchanges { exchanges.removeFirst() }
      pending = nil
      lastAt = now
      goalFor = nil
      phase = .reply
    case let .refused(s):
      pending = nil
      note = s
      phase = .typing
    }
  }

  // MARK: mowa i nasłuch

  /// Mowa odpowiedzi skończyła się sama (nie przerwana): FOLLOW, gdy wolno (`keepListening`, bezpieczniki, nic nie
  /// czeka na zgodę ani odliczanie). Aplikacja odmierza 400 ms ogona i woła `followOpened`.
  public mutating func speechFinished(keepListening: Bool) -> [GlaukaCapsuleEffect] {
    guard phase == .reply, keepListening, loop.allowsFollow, countdown == nil, busyProposal == nil, goalFor == nil,
          !browsing else { return [] }
    return [.openFollowMic]
  }

  /// Ogon minął: mikrofon się otwiera (nagranie z `auto`). false = stan się zmienił, nie otwierać.
  public mutating func followOpened() -> Bool {
    guard phase == .reply, loop.allowsFollow, countdown == nil else { return false }
    phase = .follow
    autoTake = true
    return true
  }

  /// FOLLOW usłyszał mowę: nagranie trwa jako pytanie (auto-stop po ciszy).
  public mutating func followHeard() {
    guard phase == .follow else { return }
    phase = .recording
  }

  /// FOLLOW bez mowy przez 6 s: cichy koniec, odpowiedź zostaje.
  public mutating func followQuiet() -> [GlaukaCapsuleEffect] {
    guard phase == .follow else { return [] }
    autoTake = false
    loop.emptyWindow()
    phase = .reply
    return [.cancelRecording]
  }

  /// Nagranie skończone ciszą po mowie (auto-stop): jak drugi klik.
  public mutating func silenceStop() -> [GlaukaCapsuleEffect] {
    guard phase == .recording else { return [] }
    phase = .transcribing
    return [.stopRecording]
  }

  /// Głośnik w dymku: cisza do końca wątku (i z powrotem).
  public mutating func toggleMute() -> [GlaukaCapsuleEffect] {
    muted.toggle()
    loop.touched()
    return muted ? [.stopSpeaking] : []
  }

  public mutating func setVoiceNote(_ s: String?) { voiceNote = s }

  // MARK: historia

  /// „‹”: poprzednia wymiana wątku.
  public mutating func showPrevious() {
    guard exchanges.count > 1 else { return }
    let cur = viewing ?? exchanges.count - 1
    viewing = max(0, cur - 1)
    loop.touched()
  }

  /// „›”: następna (ostatnia = wróć do bieżącej).
  public mutating func showNext() {
    guard let v = viewing else { return }
    viewing = v + 1 >= exchanges.count - 1 ? nil : v + 1
    loop.touched()
  }

  // MARK: akcje

  /// Klik w pigułkę sugestii (nowy demon): klik = wykonanie (§6.4); `ask` = pytanie jako kolejna wiadomość.
  public mutating func tapSuggestion(_ id: String, now: Double = 0) -> [GlaukaCapsuleEffect] {
    loop.touched()
    guard busyProposal == nil, let s = suggestions.first(where: { $0.id == id }) else { return [] }
    countdown = nil
    if s.kind == .ask, let t = s.text {
      askedByVoice = false
      return send(t, now: now)
    }
    busyProposal = id
    note = nil
    return [.stopSpeaking, .runSuggestion(s)]
  }

  /// Takt zegara: koniec odliczania = wykonanie sugestii.
  public mutating func tick(now: Double) -> [GlaukaCapsuleEffect] {
    guard let c = countdown, now >= c.endsAt else { return [] }
    countdown = nil
    guard busyProposal == nil, let s = suggestions.first(where: { $0.id == c.suggestionId }) else { return [] }
    busyProposal = s.id
    return [.runSuggestion(s)]
  }

  /// „Cancel” odliczania.
  public mutating func cancelCountdown() {
    guard countdown != nil else { return }
    countdown = nil
    loop.touched()
  }

  /// Wynik sugestii: zdanie w szarej linii, wykonana `send`/`answer`/`stop` znika (plan i pytanie są jednorazowe);
  /// `reportDid` dla dziennika demona.
  public mutating func suggestionDone(_ id: String, ok: Bool, sentence: String?, label: String? = nil) -> [GlaukaCapsuleEffect] {
    guard busyProposal == id else { return [] }
    busyProposal = nil
    let s = exchanges.last?.suggestions.first { $0.id == id }
    if let t = sentence, !t.isEmpty { note = t }
    if ok, !exchanges.isEmpty, let s, s.kind != .open, s.kind != .follow {
      exchanges[exchanges.count - 1].suggestions.removeAll { $0.id == id || ($0.kind == .answer && s.kind == .answer) }
    }
    guard let s else { return [] }
    return [.reportDid(GlaukaDid(conversationId: conversationId, suggestionId: id, kind: s.kind, agentId: s.agentId,
                                 ok: ok, label: label))]
  }

  /// Klik w pigułkę propozycji starego demona — jedyna droga do wysyłki z rozmowy.
  public mutating func tapProposal(_ id: String) -> [GlaukaCapsuleEffect] {
    loop.touched()
    guard busyProposal == nil, let p = proposals.first(where: { $0.id == id }) else { return [] }
    busyProposal = id
    switch p {
    case let .send(planId, d): return [.sendPlan(planId: planId, names: d.map(\.name))]
    case let .startAuto(a, _, g): return [.setGoal(agentId: a, goal: g)]
    }
  }

  /// Wynik propozycji: zdanie w szarej linii, wykonana propozycja znika (plan jest jednorazowy).
  public mutating func proposalDone(_ id: String, sentence: String, ok: Bool) {
    guard busyProposal == id else { return }
    busyProposal = nil
    note = sentence
    if ok, !exchanges.isEmpty { exchanges[exchanges.count - 1].proposals.removeAll { $0.id == id } }
  }

  /// Esc, „×”, klik poza albo drugi klik w sowę. Wątek zostaje (20 min), dymek znika. Pole z kursorem (pisanie
  /// i kliknięte nagranie) oddaje klawiaturę poprzedniemu oknu (F2-APP: Esc → `releaseKey`).
  public mutating func close() -> [GlaukaCapsuleEffect] {
    var fx: [GlaukaCapsuleEffect] = []
    if phase == .recording || phase == .follow { fx.append(.cancelRecording) }
    if phase == .typing || (phase == .recording && !autoTake) { fx.append(.releaseText) }
    micOffByTyping = false
    if phase == .reply || phase == .follow || phase == .thinking { fx.append(.stopSpeaking) }
    if phase == .thinking {
      pending = nil
      ticket += 1
      fx.append(.cancelPlan)
    }
    phase = .closed
    goalFor = nil
    aboutId = nil
    aboutName = nil
    countdown = nil
    note = nil
    viewing = nil
    autoTake = false
    hearWarning = nil
    draft = ""
    return fx
  }

  static func clip(_ s: String) -> String {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.count > maxReply else { return t }
    return String(t.prefix(maxReply - 1)) + "…"
  }
}

/// Kiedy dymek rozmowy gaśnie sam (§9): nigdy, dopóki trwa mowa, nasłuch, nagranie, myślenie albo odliczanie; poza
/// tym po 2 min bez kursora nad dymkiem.
public enum GlaukaBubbleLife {
  public static let idleMs: Double = 120_000

  public static func shouldClose(_ c: GlaukaConversation, speaking: Bool, lastHoverAt: Double, now: Double) -> Bool {
    guard c.isOpen, !speaking, c.countdown == nil, c.busyProposal == nil else { return false }
    switch c.phase {
    case .recording, .transcribing, .thinking, .follow, .typing: return false
    default: return now - lastHoverAt >= idleMs
    }
  }
}
