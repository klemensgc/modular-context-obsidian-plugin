// Pytanie od osoby (Settings › Multiplayer › <imię>, stan `asks you`) jako dane: kto pyta, czym potwierdzono nadawcę,
// treść jako cytat, linie zakresu z usługi, pole odpowiedzi, linia klawiszy z czasem do wygaśnięcia po prawej oraz
// wynik (`answered`, `declined`, `expired`). Rysuje ten sam `MultiplayerSettingsView` co sekcję; tu nie ma AppKit.
// Ten sam model rysuje karta pytania po prawej pod wcięciem (`make(…, notch:)`, rozkład w `RightQuestion`): inny tylko
// tytuł (samo imię), słowo przy `esc` po wyniku i dopasowanie zdań do szerokości karty 300…360 pt.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerQuestionTests`):
//   · tekst od osoby (pytanie, nazwa, login, linie zakresu) jest danymi: bez znaków sterujących i znaków zmiany
//     kierunku pisma; łamanie wiersza zostaje tylko w treści pytania;
//   · `decline` jest zawsze wypisane i klikalne; pierwszy gest tylko otwiera krok powodu, odmawia `↵` albo klik
//     w tym kroku; `esc` wraca do odpowiedzi, której tekst nie przepada;
//   · odpowiedź wychodzi tylko po `⌘↵` albo kliku `send`; sam Enter ani spacja nic nie wysyłają;
//   · odpowiedź, w której usługa coś zamaskowała, wychodzi tylko po `⌘↵` albo kliku `send as shown` (usługa sama
//     odmawia `reconfirm-required` bez drugiej zgody); ten gest liczy się dopiero po `reconfirmPauseMs` od pokazania
//     tekstu po maskowaniu, więc podwójne `⌘↵` albo podwójny klik nie wysyła zmienionego tekstu nawykiem;
//   · słowa `answered` i `declined` pochodzą z karty usługi albo z odpowiedzi 200, nigdy z samego gestu; 503
//     `not-saved` to jedna czerwona linia z `retry`, tekst w polu zostaje;
//   · wynik czyta się z karty usługi, więc po restarcie aplikacji wygląda tak samo; aplikacja nie trzyma go u siebie.
import CoreGraphics
import Foundation

// MARK: odpowiedzi usługi

/// Wiersz `GET /api/multiplayer/inbox`.
public struct MultiplayerInboxRow: Decodable, Equatable, Sendable {
  public struct From: Decodable, Equatable, Sendable {
    public var displayName: String
    public var login: String
  }
  public var id: String
  /// Para, od której przyszła prośba; nil = starsza usługa.
  public var peerId: String?
  public var from: From
  /// W becie tylko `ask-person`; inne rodzaje aplikacja pomija.
  public var kind: String
  public var state: String
  public var remainingMs: Double
  public var quoteHead: String
  public var deliveredAt: Double
  public var seenAt: Double?
  /// Etap 1, opcjonalne: blokada wpisania po zgodzie (`{reason, since}`) i znacznik `note` (`update`).
  public var wait: MPExecWait?
  public var note: String?
  /// Etap 2, opcjonalne (starsza usługa go nie podaje): agent, który odpowiada innym (Superagent). Przed decyzją
  /// mówi, czy może wziąć prośbę (`available`, `why`, `scope`, `contentHash`); po zgodzie, gdzie jest (`stage`), co
  /// proponuje (`proposal`) i o co pyta (`ownerAsk`).
  public var superagent: Superagent?
  /// Etap 2: skrót „Start an agent” (propozycja agenta albo sesja zajęta); nil = nie ma czego zaczynać.
  public var startHash: String?

  public struct Superagent: Decodable, Equatable, Sendable {
    public struct Proposal: Decodable, Equatable, Sendable {
      public var summary: String
      public var project: String?
      public var at: Double
      public var contentHash: String?
    }
    public struct OwnerAsk: Decodable, Equatable, Sendable {
      public var text: String
      public var askedAt: Double
      public var replied: Bool
    }
    public var available: Bool
    /// `not-in-beta`, `no-claude`, `no-projects`; nil = może.
    public var why: String?
    public var projects: [String]
    public var scope: [String]?
    public var contentHash: String?
    public var alwaysAllow: Bool
    /// nil = przed decyzją; true = zgoda przez „Always allow”.
    public var auto: Bool?
    /// `queued`, `working`, `needs-person`, `asks-owner`; nil = przed decyzją albo po końcu.
    public var stage: String?
    public var since: Double?
    public var proposal: Proposal?
    public var ownerAsk: OwnerAsk?
    public var tries: Int?

    public init(available: Bool, why: String? = nil, projects: [String] = [], scope: [String]? = nil, contentHash: String? = nil,
                alwaysAllow: Bool = false, auto: Bool? = nil, stage: String? = nil, since: Double? = nil, proposal: Proposal? = nil,
                ownerAsk: OwnerAsk? = nil, tries: Int? = nil) {
      self.available = available; self.why = why; self.projects = projects; self.scope = scope; self.contentHash = contentHash
      self.alwaysAllow = alwaysAllow; self.auto = auto; self.stage = stage; self.since = since; self.proposal = proposal
      self.ownerAsk = ownerAsk; self.tries = tries
    }
  }

  /// Domyślnie okno decyzji bieżącej usługi (24 h, `DECIDE_MS`).
  public init(id: String, peerId: String?, from: From, kind: String = "ask-person", state: String = "received",
              remainingMs: Double = MPExecWait.decideMs, quoteHead: String = "", deliveredAt: Double = 0, seenAt: Double? = nil,
              wait: MPExecWait? = nil, note: String? = nil) {
    self.wait = wait
    self.note = note
    self.id = id
    self.peerId = peerId
    self.from = from
    self.kind = kind
    self.state = state
    self.remainingMs = remainingMs
    self.quoteHead = quoteHead
    self.deliveredAt = deliveredAt
    self.seenAt = seenAt
  }

  /// Pytanie do osoby, które czeka na decyzję.
  public var isOpenQuestion: Bool { kind == "ask-person" && MultiplayerInboxCard.openStates.contains(state) && remainingMs > 0 }
  /// Prośba do agenta, która czeka na zgodę albo odmowę.
  public var isOpenAgentRequest: Bool { kind == "ask-agent" && MultiplayerInboxCard.openStates.contains(state) && remainingMs > 0 }
  /// Coś od osoby czeka na decyzję tutaj (pytanie albo prośba do agenta): znak w pasie, powiadomienie, wiersz osoby.
  public var isOpenItem: Bool { isOpenQuestion || isOpenAgentRequest }
  /// Rodzaje, które aplikacja pokazuje (inne pomija).
  public static let shownKinds: Set<String> = ["ask-person", "ask-agent"]
}

/// Karta `GET /api/multiplayer/inbox/{id}` (pola, których używa ekran pytania).
public struct MultiplayerInboxCard: Decodable, Equatable, Sendable {
  public struct From: Decodable, Equatable, Sendable {
    public var displayName: String
    public var login: String
    public var verified: Bool
    public var keyWords: String?
  }
  public struct Answer: Decodable, Equatable, Sendable {
    public var text: String
    public var truncated: Bool
    public var masked: Int
  }
  /// Kto odpowiada na prośbę do agenta (po zgodzie): rodzaj, nazwa folderu projektu, tryb, nazwa sesji.
  public struct Executor: Decodable, Equatable, Sendable {
    public var kind: String
    public var project: String?
    public var mode: String?
    public var session: String?
    public init(kind: String, project: String? = nil, mode: String? = nil, session: String? = nil) {
      self.kind = kind; self.project = project; self.mode = mode; self.session = session
    }
  }
  public static let openStates: Set<String> = ["received", "answering"]

  public var id: String
  public var peerId: String?
  public var from: From
  public var kind: String
  public var scope: [String]
  public var quote: String
  public var remainingMs: Double
  public var state: String
  public var reason: String?
  public var contentHash: String
  public var answer: Answer?
  public var seenAt: Double?
  public var deliveredAt: Double
  /// Powód odmowy wpisany na tym Macu; nil = bez powodu albo starsza usługa.
  public var declineText: String?
  /// Kiedy prośba skończyła się tutaj (ms); nil = jeszcze otwarta albo starsza usługa.
  public var decidedAt: Double?
  /// Wykonawca prośby do agenta; nil = przed zgodą, pytanie do osoby albo starsza usługa.
  public var executor: Executor?
  /// Co dało zatrzymanie pracy agenta: `requested`, `confirmed`, `failed`; nil = nic nie zatrzymywano.
  public var stop: String?
  /// false = zatrzymanie działa, ale usługa go jeszcze nie zapisała.
  public var declineSaved: Bool?
  /// Kiedy druga osoba odebrała odpowiedź (ms); nil = jeszcze nie odebrała albo starsza usługa.
  public var answerReadAt: Double?
  /// Odpowiedź, której druga osoba nie dostanie (`key-changed`, `unsealed`); nil = nic nie wstrzymano.
  public var withheld: String?
  /// Etap 1, opcjonalne (starsza usługa ich nie podaje): po zgodzie blokada sesji, która nie przyjmuje jeszcze promptu
  /// (`{reason, since}`), i znacznik `note` (`update` = prośba o aktualizację modularOS).
  public var wait: MPExecWait?
  public var note: String?
  /// Etap 2, opcjonalne (starsza usługa go nie podaje): agent, który odpowiada innym (Superagent). Przed decyzją
  /// mówi, czy może wziąć prośbę (`available`, `why`, `scope`, `contentHash`); po zgodzie, gdzie jest (`stage`), co
  /// proponuje (`proposal`) i o co pyta (`ownerAsk`).
  public var superagent: Superagent?
  /// Etap 2: skrót „Start an agent” (propozycja agenta albo sesja zajęta); nil = nie ma czego zaczynać.
  public var startHash: String?

  public struct Superagent: Decodable, Equatable, Sendable {
    public struct Proposal: Decodable, Equatable, Sendable {
      public var summary: String
      public var project: String?
      public var at: Double
      public var contentHash: String?
    }
    public struct OwnerAsk: Decodable, Equatable, Sendable {
      public var text: String
      public var askedAt: Double
      public var replied: Bool
    }
    public var available: Bool
    /// `not-in-beta`, `no-claude`, `no-projects`; nil = może.
    public var why: String?
    public var projects: [String]
    public var scope: [String]?
    public var contentHash: String?
    public var alwaysAllow: Bool
    /// nil = przed decyzją; true = zgoda przez „Always allow”.
    public var auto: Bool?
    /// `queued`, `working`, `needs-person`, `asks-owner`; nil = przed decyzją albo po końcu.
    public var stage: String?
    public var since: Double?
    public var proposal: Proposal?
    public var ownerAsk: OwnerAsk?
    public var tries: Int?

    public init(available: Bool, why: String? = nil, projects: [String] = [], scope: [String]? = nil, contentHash: String? = nil,
                alwaysAllow: Bool = false, auto: Bool? = nil, stage: String? = nil, since: Double? = nil, proposal: Proposal? = nil,
                ownerAsk: OwnerAsk? = nil, tries: Int? = nil) {
      self.available = available; self.why = why; self.projects = projects; self.scope = scope; self.contentHash = contentHash
      self.alwaysAllow = alwaysAllow; self.auto = auto; self.stage = stage; self.since = since; self.proposal = proposal
      self.ownerAsk = ownerAsk; self.tries = tries
    }
  }

  public init(id: String, peerId: String?, from: From, kind: String = "ask-person", scope: [String], quote: String,
              remainingMs: Double, state: String, reason: String? = nil, contentHash: String, answer: Answer? = nil,
              seenAt: Double? = nil, deliveredAt: Double = 0, declineText: String? = nil, decidedAt: Double? = nil,
              executor: Executor? = nil, stop: String? = nil, declineSaved: Bool? = nil, answerReadAt: Double? = nil,
              withheld: String? = nil) {
    self.id = id
    self.peerId = peerId
    self.from = from
    self.kind = kind
    self.scope = scope
    self.quote = quote
    self.remainingMs = remainingMs
    self.state = state
    self.reason = reason
    self.contentHash = contentHash
    self.answer = answer
    self.seenAt = seenAt
    self.deliveredAt = deliveredAt
    self.declineText = declineText
    self.decidedAt = decidedAt
    self.executor = executor
    self.stop = stop
    self.declineSaved = declineSaved
    self.answerReadAt = answerReadAt
    self.withheld = withheld
  }

  public var isOpen: Bool { MultiplayerInboxCard.openStates.contains(state) }
}

/// Po zgodzie: blokada wejścia wybranej sesji, która trzyma prompt (nazwa z `BUSY_REASONS` usługi), i od kiedy.
public struct MPExecWait: Decodable, Equatable, Sendable {
  public var reason: String
  public var since: Double?
  public init(reason: String, since: Double? = nil) { self.reason = reason; self.since = since }

  /// Okno decyzji bieżącej usługi (`DECIDE_MS`, 24 h); starsze wydania po drugiej stronie podają swoje 10 minut same.
  public static let decideMs: Double = 86_400_000
  /// Jak długo usługa próbuje wpisać prompt do zajętej sesji (`EXEC_WAIT_MS`).
  public static let tries = "It tries for 10 min."

  /// Dlaczego sesja jeszcze nie wzięła promptu, słowami człowieka.
  public static func why(_ reason: String) -> String {
    switch reason {
    case "draft": return "there’s unsent text in its prompt"
    case "busy", "not-idle": return "it’s working"
    case "pending": return "it’s waiting on a permission question"
    case "rate-limited": return "too many prompts in a row"
    default: return "its terminal isn’t ready"
    }
  }

  /// „Waiting for <session> · <why>”.
  public static func line(session: String, reason: String) -> String { "Waiting for \(session) · \(why(reason))" }
}

/// Druga zgoda z odpowiedzi 409 `reconfirm-required`: tekst po maskowaniu i znak zgody.
public struct MultiplayerReconfirm: Decodable, Equatable, Sendable {
  public struct Masked: Decodable, Equatable, Sendable { public var text: String; public var hits: Int }
  public var masked: Masked
  public var confirm: String

  public static func decode(_ d: Data?) -> MultiplayerReconfirm? { d.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
}

extension MultiplayerDecode {
  private struct InboxBody: Decodable { var ok: Bool; var inbox: [MultiplayerInboxRow] }
  private struct CardBody: Decodable { var ok: Bool; var card: MultiplayerInboxCard }

  public static func inbox(_ d: Data) throws -> [MultiplayerInboxRow] { try JSONDecoder().decode(InboxBody.self, from: d).inbox }
  public static func card(_ d: Data) throws -> MultiplayerInboxCard { try JSONDecoder().decode(CardBody.self, from: d).card }
}

// MARK: klient

extension MultiplayerClient {
  public func inbox(_ done: @escaping (Result<[MultiplayerInboxRow], MultiplayerCallError>) -> Void) {
    read("inbox", MultiplayerDecode.inbox, done)
  }

  public func inboxCard(id: String, _ done: @escaping (Result<MultiplayerInboxCard, MultiplayerCallError>) -> Void) {
    read("inbox/\(id)", MultiplayerDecode.card, done)
  }

  /// Nadawca widzi `seen` (tylko z procesu aplikacji).
  public func seen(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/seen", [:], done)
  }

  /// Odpowiedź na pytanie z `contentHash` pokazanej karty; `confirm` tylko po ponownej zgodzie na zamaskowany tekst.
  /// Drugi argument wyniku to ciało odpowiedzi (przy 409 `reconfirm-required` niesie tekst po maskowaniu).
  public func answer(id: String, contentHash: String, text: String, confirm: String? = nil,
                     _ done: @escaping (MultiplayerCallResult, Data?) -> Void) {
    var body: [String: Any] = ["contentHash": contentHash, "text": text]
    if let confirm { body["confirm"] = confirm }
    callWithBody("POST", "inbox/\(id)/answer", body, done)
  }

  /// Odmowa pytania; powód (najwyżej 80 znaków) widzi druga osoba, pusty = bez powodu.
  public func declineQuestion(id: String, reason: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/decline", reason.isEmpty ? [:] : ["reason": reason], done)
  }
}

// MARK: stan ekranu

/// Ekran pytania od osoby: karta z usługi i to, co człowiek pisze. Wynik (`answered`, `declined`, `expired`) bierze się
/// wyłącznie z karty.
public struct MPQuestionState: Equatable, Sendable {
  public enum Step: Equatable, Sendable {
    /// Pole odpowiedzi.
    case answer
    /// Po `decline`: pole powodu.
    case reason
    /// Usługa zamaskowała część odpowiedzi: pokazany tekst wychodzi dopiero po `⌘↵` albo kliku.
    case reconfirm(masked: String, hits: Int, confirm: String)
  }

  public var id: String
  /// nil = jeszcze nie odczytano.
  public var card: MultiplayerInboxCard?
  /// Chwila odczytu karty (ms), od niej liczy się `remainingMs`.
  public var cardAt: Double = 0
  public var answer: String = ""
  public var reason: String = ""
  public var step: Step = .answer
  /// Wywołanie w drodze (`saving…`).
  public var saving: Bool = false
  /// Pozycja w kolejce pytań tej osoby (od 1) i ich liczba.
  public var position: Int = 1
  public var count: Int = 1
  /// Jedna linia w miejscu linii klawiszy i czy `retry` ją powtarza.
  public var sentence: String?
  public var sentenceTone: MPTone = .amber
  public var retry: Bool = false
  /// Chwila pokazania tekstu po maskowaniu (ms); `send as shown` liczy się dopiero po `reconfirmPauseMs` od niej.
  public var reconfirmAt: Double = 0
  /// Tekst szkicu agenta, który poszedł do wysyłki z karty pod wcięciem (druga zgoda wysyła właśnie jego); nil = tekst
  /// z pola odpowiedzi. Ekran w Ustawieniach go nie ustawia.
  public var draftText: String?

  public init(id: String) { self.id = id }
}

public enum MultiplayerQuestionPane {
  public static let answerMax = 16_000
  public static let reasonMax = 80
  public static let notSaved = "not saved · nothing was sent"
  /// Przerwa między pokazaniem tekstu po maskowaniu a gestem, który go wysyła (drugi gest nie może być odruchem).
  public static let reconfirmPauseMs: Double = 1_000
  /// Najwięcej znaków imienia w tytule (`Multiplayer › ` zostawia na stan resztę kolumny).
  static let nameMax = 16

  /// Tekst od osoby jako dane, z łamaniem wiersza (treść pytania i odpowiedzi): reszta jak `MultiplayerPane.clean`.
  public static func cleanMultiline(_ s: String) -> String {
    s.split(separator: "\n", omittingEmptySubsequences: false).map { MultiplayerPane.clean(String($0)) }.joined(separator: "\n")
  }

  /// Linia zakresu z usługi: mała pierwsza litera, bez kropki na końcu.
  public static func scopeLine(_ s: String) -> String {
    var t = MultiplayerPane.clean(s).trimmingCharacters(in: .whitespaces)
    while t.hasSuffix(".") { t.removeLast() }
    guard let f = t.first else { return t }
    return f.lowercased() + t.dropFirst()
  }

  /// Imię w tytule: w jednej linii, ucięte wielokropkiem.
  public static func shortName(_ s: String) -> String {
    let n = MultiplayerPane.clean(s)
    return n.count <= nameMax ? n : String(n.prefix(nameMax - 1)) + "…"
  }

  /// Ile zostało do wygaśnięcia (ms) w chwili `now`.
  public static func remaining(_ q: MPQuestionState, now: Double) -> Double {
    guard let c = q.card else { return 0 }
    return max(0, c.remainingMs - max(0, now - q.cardAt))
  }

  /// `8:42`.
  public static func clock(_ ms: Double) -> String {
    let s = Int((ms / 1000).rounded(.up))
    return "\(s / 60):" + String(format: "%02d", s % 60)
  }

  /// Godzina wyniku (`14:07`).
  public static func hour(_ ms: Double?, zone: TimeZone) -> String? {
    guard let ms else { return nil }
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    let d = c.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
    return String(format: "%d:%02d", d.hour ?? 0, d.minute ?? 0)
  }

  /// Stan wyniku: karta zamknięta przez usługę albo odliczanie doszło do zera.
  public static func outcome(_ q: MPQuestionState, now: Double) -> String? {
    guard let c = q.card else { return nil }
    if !c.isOpen { return c.state }
    return remaining(q, now: now) <= 0 ? "expired" : nil
  }

  /// Znaki tekstu w kolumnie treści (za kolumną znaku) przy szerokości powierzchni `width`: 44 przy 360 pt, 35 przy 300.
  public static func columns(_ width: CGFloat) -> Int {
    Int(((width - 2 * SurfaceTokens.padSide - SurfaceTokens.signColumn) / SurfaceTokens.charWidth).rounded(.down))
  }

  /// Ekran pytania. `notch` = szerokość karty po prawej pod wcięciem (300…360 pt): ten sam stan i te same akcje, tytuł
  /// samym imieniem (bez drogi Ustawień), `esc` po wyniku bez słowa, zdania dopasowane do szerokości karty, wiersz
  /// z tarczą łamany przed loginem. nil = ekran w Ustawieniach.
  public static func make(_ q: MPQuestionState, now: Double, zone: TimeZone = .current, notch: CGFloat? = nil)
    -> MultiplayerPaneModel {
    var m = makeLines(q, now: now, zone: zone, notch: notch)
    if let w = notch {
      m = notchWords(m)
      // Imię cięte na końcu tak, żeby stan po prawej został cały (8 pt odstępu przed stanem).
      let room = Int(((w - 2 * SurfaceTokens.padSide - SurfaceTokens.dotToName) / SurfaceTokens.charWidth).rounded(.down))
      let n = MultiplayerPane.clean(q.card?.from.displayName ?? "")
      m.title = n.isEmpty ? "…" : SurfaceYield.cut(n, to: max(1, room - m.state.count))
    }
    return m
  }

  /// Karta pod wcięciem mówi tymi samymi słowami co ekran pytania w Ustawieniach (`MultiplayerSettingsClassic.screen*`):
  /// stan (`asks you` → `Asks you a question`, `decline?` → `Declining`), tarcza, podpowiedzi pól i zdania pod cytatem.
  /// Tekst od osoby (cytat, odpowiedź, powód, login, kod) zostaje bez zmian; akcje i ich trasa też.
  static func notchWords(_ m: MultiplayerPaneModel) -> MultiplayerPaneModel {
    var m = m
    m.state = MultiplayerSettingsClassic.screenState(m.state)
    m.lines = m.lines.map { l in
      switch l {
      case let .text(t, .dim): return .text(MultiplayerSettingsClassic.screenSentence(t), .dim)
      case .text, .quote, .kv: return l
      default: return MultiplayerSettingsClassic.screenLine(l)
      }
    }
    // Zdanie zapisu (`not saved · nothing was sent`) zostaje z ` · `: linia klawiszy skraca je w tym miejscu, a karta bez
    // legendy pisze je od wielkiej litery.
    return m
  }

  private static func makeLines(_ q: MPQuestionState, now: Double, zone: TimeZone, notch: CGFloat?) -> MultiplayerPaneModel {
    let name = shortName(q.card?.from.displayName ?? "")
    var m = MultiplayerPaneModel(title: "\(MultiplayerPane.title) › \(name.isEmpty ? "…" : name)", state: "", stateTone: .tx,
                                 lines: [], keys: [], sentence: nil, focusOrder: [], focus: .question)
    m.stateWhole = true
    // Pod wcięciem karta nie ma drogi wstecz: po wyniku samo `esc` (zamyka kartę, pytanie zostaje w usłudze).
    let back = MPKey(.esc, "esc", notch == nil ? "back" : "", .later)
    let cols = notch.map(columns) ?? 44
    guard let c = q.card else {
      m.state = "…"; m.stateTone = .dim
      m.keys = [back]
      if let s = q.sentence { m.sentence = (s, q.sentenceTone) }
      return m
    }
    let who = MultiplayerPane.clean(c.from.displayName)
    let quote = cleanMultiline(c.quote)
    let out = outcome(q, now: now)
    let left = remaining(q, now: now)
    let decline = MPKey(.cmdDelete, "⌘⌫", "decline", .armDecline, keeps: true)
    var lines: [MPLine] = []

    switch out {
    case "answered"?:
      m.state = ["answered", hour(c.decidedAt, zone: zone)].compactMap { $0 }.joined(separator: " · "); m.stateTone = .tx2
      lines = [.quote(quote, done: true)]
      if let a = c.answer { lines.append(.signed("✓", cleanMultiline(a.text), sign: .tx2, tone: .tx2)) }
      lines.append(.text(MultiplayerPane.fit("saved · \(who)’s Mac collects it from here", "saved · their Mac collects it from here", max: cols), .dim))
      m.keys = (c.answer == nil ? [] : [MPKey(.cmdC, "⌘C", "copy answer", .copyAnswer, side: false)]) + [back]
    case "declined"?:
      m.state = ["declined", hour(c.decidedAt, zone: zone)].compactMap { $0 }.joined(separator: " · "); m.stateTone = .dim
      lines = [.quote(quote, done: true)]
      let r = MultiplayerPane.clean(c.declineText ?? "")
      if !r.isEmpty {
        lines.append(.signed("✗", r, sign: .red, tone: .tx2))
        lines.append(.text(MultiplayerPane.fit("saved · \(who) sees declined and this line", "saved · they see declined and this line", max: cols), .dim))
      } else {
        lines.append(.text(MultiplayerPane.fit("saved · \(who) sees declined", "saved · they see declined", max: cols), .dim))
      }
      m.keys = [back]
    case let s?:
      // `expired` i każde inne zakończenie bez decyzji tutaj (usunięta para, nowy klucz, wycofane przez nadawcę).
      m.state = s == "expired" ? "expired" : (s == "canceled" ? "canceled" : "closed"); m.stateTone = s == "expired" ? .red : .dim
      lines = [.quote(quote, done: true)]
      if !q.answer.isEmpty { lines.append(.signed("›", q.answer, sign: .dim, tone: .tx2)) }
      let tail = s == "expired" ? "nothing was sent · \(who) sees expired" : "nothing was sent"
      lines.append(.text(MultiplayerPane.fit(tail, "nothing was sent · they see expired", max: cols), .dim))
      m.keys = (q.answer.isEmpty ? [] : [MPKey(.cmdC, "⌘C", "copy your text", .copyText, side: false)]) + [back]
    case nil:
      m.state = q.count > 1 ? "asks you · \(q.position) of \(q.count)" : "asks you"; m.stateTone = .tx
      // Kto pyta i czym go potwierdzono; w kroku powodu kolumna zostaje przy pytaniu i polu (jak w makiecie).
      if q.step != .reason {
        let login = MultiplayerPane.clean(c.from.login)
        let shield = "verified by Tailscale · \(login)"
        // Pod wcięciem wiersz mówi „Verified by Tailscale as <login>” (o znak dłuższy niż ` · `).
        if notch != nil, shield.count + 1 > cols {
          // Pod wcięciem: login pod tarczą w kolumnie tekstu, długi cięty w środku (zostaje początek i domena).
          lines = [.shield("verified by Tailscale"), .text(middleCut(login, to: cols), .tx2)]
        } else {
          lines = [.shield(shield)]
        }
        lines += [.kv(key: "code", value: c.from.keyWords ?? "—", strong: false), .gap]
      }
      // Bursztyn poniżej dwóch minut, liczonych tak jak wyświetlane sekundy (`2:00` jeszcze nie).
      let expires = MPSide(text: "expires \(clock(left))", tone: (left / 1000).rounded(.up) < 120 ? .amber : .dim)
      switch q.step {
      case .answer:
        lines += [.quote(quote, done: false), .gap]
        lines += c.scope.map { .text(scopeLine($0), .dim) }
        lines += [.gap, .answerField(q.answer, placeholder: "type your answer", focused: true)]
        m.keys = [MPKey(.cmdEnter, "⌘↵", "send", .sendAnswer), decline, MPKey(.esc, "esc", "later", .later)]
        m.side = expires
        if q.answer.count > answerMax { m.sentence = ("too long · 16,000 characters at most", .red) }
      case .reason:
        m.state = "decline?"; m.stateTone = .amber
        lines += [.quote(quote, done: true), .gap,
                  .answerField(q.reason, placeholder: MultiplayerPane.fit("reason for \(who) · optional", "reason · optional", max: cols - 2),
                               focused: true),
                  .text(MultiplayerPane.fit("\(who) sees this line · 80 characters at most", "they see this line · 80 characters at most", max: cols), .dim)]
        m.keys = [MPKey(.enter, "↵", "decline", .sendDecline, keeps: true), MPKey(.esc, "esc", "back", .back)]
        m.side = expires
      case let .reconfirm(masked, hits, _):
        lines += [.quote(quote, done: true), .gap,
                  .signed("→", hits > 1 ? "\(hits) values leave as [redacted:…]" : "leaves as shown below", sign: .amber, tone: .amber),
                  .signed("›", masked, sign: .amber, tone: .tx),
                  .text("nothing was sent yet · only this text leaves", .dim)]
        m.keys = [MPKey(.cmdEnter, "⌘↵", "send as shown", .sendAsShown), decline, MPKey(.esc, "esc", "edit", .back)]
      }
      if q.saving { m.sentence = ("saving…", .dim) }
    }
    m.lines = lines
    if let s = q.sentence {
      m.sentence = (s, q.sentenceTone)
      if q.retry { m.keys.insert(MPKey(.cmdR, "⌘R", "retry", .retry, keeps: true), at: 0) }
      // `retry` i `decline` obok pełnego zdania nie mieszczą się w 50 znakach: zdanie traci jedno słowo.
      // Pod wcięciem zdanie skraca reguła ustępowania karty (`RightQuestion.keyLine`).
      if notch == nil, s == notSaved, MultiplayerPane.lineChars(s, m.visibleKeys) > 50 {
        m.sentence = ("not saved · nothing sent", q.sentenceTone)
      }
    }
    return m
  }

  /// Tekst cięty w środku do `max` znaków (początek i koniec zostają, np. login z domeną).
  public static func middleCut(_ s: String, to max: Int) -> String {
    guard s.count > max, max > 2 else { return s.count > max ? SurfaceYield.cut(s, to: max) : s }
    let tail = (max - 1) / 2
    let head = max - 1 - tail
    return String(s.prefix(head)) + SurfaceYield.ellipsis + String(s.suffix(tail))
  }

  /// Odmowa usługi na ekranie pytania → jedna linia (nil = bez interfejsu, tylko dziennik).
  public static func refusalText(status: Int?, code: String?, name: String) -> (String, MPTone)? {
    guard let status else { return ("the service didn’t answer · try again", .amber) }
    switch code {
    case "not-saved": return (notSaved, .red)
    case "content-changed": return ("the question changed · read it again", .amber)
    case "strong-secret": return ("looks like a secret · remove it", .red)
    case "secret-in-reason": return ("reason looks like a secret · remove it", .red)
    case "in-progress": return ("still saving · try again in a moment", .dim)
    case "unknown-task": return (MultiplayerPane.fit("\(name)’s question is no longer here", "this question is no longer here", max: 40), .dim)
    case "not-in-beta": return ("not in this beta", .dim)
    case "app-only", "agent-caller", "unidentified-caller": return nil
    default: return ("refused by the service · \(code ?? String(status))", .amber)
    }
  }
}
