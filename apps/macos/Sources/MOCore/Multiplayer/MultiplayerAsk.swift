// Pytanie do osoby (Settings › Multiplayer › <imię>, stan pary po prawej) i prośba do jej agenta (Settings ›
// Multiplayer › <imię>’s agent) jako dane: lista wysłanych pytań albo próśb ze stanem i odpowiedzią, pole, podgląd
// „co wyjdzie” i linia klawiszy. Oba ekrany to ten sam model z rodzajem (`MPAskKind`), nie dwie kopie. Rysuje ten sam
// `MultiplayerSettingsView` co sekcję; tu nie ma AppKit.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerAskTests`):
//   · podgląd pobiera się raz, po `↵`; pisanie nie pyta usługi; każda zmiana tekstu kasuje podgląd i jego token;
//   · wychodzi dokładnie to, co pokazał podgląd (`outbox/send` niesie tylko token), wyłącznie po `⌘↵` albo kliku;
//     sam Enter ani spacja nic nie wysyłają;
//   · tekst, w którym usługa coś zamaskowała, wychodzi tylko po `⌘↵` albo kliku `send as shown`, z drugą zgodą
//     (`confirm` z podglądu; usługa sama odmawia `reconfirm-required` bez niej), i dopiero po
//     `MultiplayerQuestionPane.reconfirmPauseMs` od pokazania maski; silny sekret nie ma żadnej akcji wysyłki;
//   · słowa `queued`, `canceled` i wynik pytania biorą się z odpowiedzi usługi po zapisie, nigdy z samego gestu;
//     503 `not-saved` to jedna czerwona linia z `retry`, tekst w polu zostaje; wycofanie z kolejki, które usługa trzyma
//     tylko w procesie (`cancelSaved:false` w każdym odczycie listy), zostawia wiersz `queued` z czerwoną linią
//     `cancel not saved · ⌘⌫ saves it` i `⌘⌫ cancel question`, także po wyjściu z ekranu i nowym oknie; doręczone
//     pytanie przy 503 zostaje otwarte bez zmian (usługa niczego nie wysłała), z linią `not saved · still open`;
//   · listy aplikacja nie trzyma u siebie: po restarcie aplikacji i usługi ekran wygląda tak samo, bo czyta `outbox`;
//   · tekst od osoby (odpowiedź, powód odmowy, nazwa) jest danymi: bez znaków sterujących i zmiany kierunku pisma;
//   · prośba do agenta: sesję, do której wróci odpowiedź (`answer goes to`), wybiera człowiek z listy usługi
//     (`outbox/sessions`), nigdy tekst prośby; zmiana wyboru kasuje podgląd jak zmiana tekstu, bo podgląd go pieczętuje.
//     Odpowiedź agenta to dane: ekran ma dla niej tylko `⌘C copy answer`, a usługa wkleja ją do sesji bez Entera;
//   · słowo `stopped` pada tylko przy zatrzymaniu potwierdzonym przez tamten Mac (`interrupt-confirmed`); wcześniej
//     `stopping`, bez potwierdzenia `canceled` z bursztynową linią.
import Foundation

/// Do kogo jest ekran: do osoby (pytanie, odpowiada człowiek) albo do jej agenta (prośba, odpowiada agent po zgodzie).
public enum MPAskKind: String, Equatable, Sendable {
  case person, agent
  /// Rodzaj zadania w usłudze.
  public var wire: String { self == .agent ? "ask-agent" : "ask-person" }
}

/// Sesja tego Maca, do której może wrócić odpowiedź agenta (`GET outbox/sessions`).
public struct MPOwnSession: Decodable, Equatable, Sendable {
  public var sid: String
  public var name: String
  public var project: String?
  public init(sid: String, name: String, project: String? = nil) { self.sid = sid; self.name = name; self.project = project }
}

// MARK: odpowiedzi usługi

/// Wiersz `GET /api/multiplayer/outbox` (pola, których używa ekran osoby).
public struct MultiplayerOutboxRow: Decodable, Equatable, Sendable {
  public struct To: Decodable, Equatable, Sendable {
    public var peerId: String
    public var displayName: String?
  }
  public struct Step: Decodable, Equatable, Sendable {
    public var label: String
    public var at: Double?
  }
  public struct Side: Decodable, Equatable, Sendable {
    public var label: String
    public var reason: String?
    /// Co mówi ostatnia nieudana próba o tamtym Macu (`offline` | `closed` | `repair` | `update`); nil = żadna albo
    /// starsza usługa.
    public var why: String?
    public init(label: String, reason: String? = nil, why: String? = nil) { self.label = label; self.reason = reason; self.why = why }
  }
  /// Dlaczego zadanie czeka (`{why, reason}`): niedoręczone (ostatnia próba, powód wstrzymania) albo zgoda tam i blokada
  /// wpisania w sesji drugiej strony (`why: null`, `reason` = nazwa blokady). nil = nic nie trzyma albo starsza usługa.
  public struct Wait: Decodable, Equatable, Sendable {
    public var why: String?
    public var reason: String?
    public init(why: String? = nil, reason: String? = nil) { self.why = why; self.reason = reason }
  }
  public var id: String
  public var to: To
  public var kind: String
  public var state: String
  public var ladder: [Step]
  public var side: Side?
  public var stop: String?
  public var createdAt: Double
  /// Kiedy pytanie skończyło się po tej stronie; nil = otwarte albo starsza usługa.
  public var endedAt: Double?
  /// Początek pytania (do 160 znaków); nil = starsza usługa.
  public var quoteHead: String?
  public var answerHead: String?
  /// `false`: wycofanie trzyma tylko proces usługi (503 `not-saved`); restart przed zapisem przywraca pytanie.
  public var cancelSaved: Bool?
  /// Prośba do agenta: rodzaj wykonawcy u odbiorcy (`codex-task` | `claude-session`), bez nazw.
  public var executor: String?
  /// Sesja, do której wraca odpowiedź (`returnTo`, nil = tylko ten ekran), jej nazwa z chwili podglądu i wynik
  /// doręczenia (`pending` | `delivered-to-agent` | `card-only`, powód w `deliveryNote`, chwila w `deliveryAt`).
  public var returnTo: String?
  public var returnName: String?
  public var delivery: String?
  public var deliveryNote: String?
  public var deliveryAt: Double?
  public var wait: Wait?
  /// Termin decyzji podany przez tamten Mac (24 h od bieżącego wydania, 10 min od starszego), póki zadanie czeka tam na
  /// osobę; nil = jeszcze nie podał albo starsza usługa.
  public var decideBy: Double?

  public init(id: String, to: To, kind: String = "ask-person", state: String, ladder: [Step] = [], side: Side? = nil,
              stop: String? = nil, createdAt: Double, endedAt: Double? = nil, quoteHead: String?, answerHead: String? = nil,
              cancelSaved: Bool? = nil, executor: String? = nil, returnTo: String? = nil, returnName: String? = nil,
              delivery: String? = nil, deliveryNote: String? = nil, deliveryAt: Double? = nil, wait: Wait? = nil,
              decideBy: Double? = nil) {
    self.wait = wait
    self.decideBy = decideBy
    self.executor = executor
    self.returnTo = returnTo
    self.returnName = returnName
    self.delivery = delivery
    self.deliveryNote = deliveryNote
    self.deliveryAt = deliveryAt
    self.id = id
    self.to = to
    self.kind = kind
    self.state = state
    self.ladder = ladder
    self.side = side
    self.stop = stop
    self.createdAt = createdAt
    self.endedAt = endedAt
    self.quoteHead = quoteHead
    self.answerHead = answerHead
    self.cancelSaved = cancelSaved
  }

  /// Chwila kroku drabiny (`Delivered`, `Seen`, `Answer`).
  public func at(_ label: String) -> Double? { ladder.first { $0.label == label }?.at ?? nil }

  public static let openStates: Set<String> = ["queued", "waiting-for-peer", "held", "delivered", "seen", "allowed", "working"]
  public var isOpen: Bool { Self.openStates.contains(state) }
  /// Wycofanie z kolejki bez zapisu na dysku: pytanie nie jest jeszcze wycofane, `⌘⌫` je zapisuje. Doręczonego
  /// pytania usługa nie wycofuje przed zapisem, więc takiego stanu nie ma.
  public var cancelHeld: Bool { cancelSaved == false && state == "canceled" }
}

/// `GET /api/multiplayer/outbox/{id}`: całe pytanie i cała odpowiedź.
public struct MultiplayerOutboxItem: Decodable, Equatable, Sendable {
  public struct Answer: Decodable, Equatable, Sendable {
    public var text: String
    public var truncated: Bool
    /// Ile wartości zamaskowano po drodze (nil = starsza usługa).
    public var masked: Int?
  }
  public var id: String
  public var quote: String
  public var answer: Answer?
}

/// Podgląd pytania (`POST outbox/preview`): to, co wyjdzie (już zamaskowane), token i druga zgoda.
public struct MultiplayerQuestionPreview: Equatable, Sendable {
  /// Tekst, który wyjdzie.
  public var exact: String
  public var hits: Int
  /// Silny sekret: nic nie wychodzi, tokenu nie ma.
  public var blocked: Bool
  public var token: String?
  /// Druga zgoda dla usługi (`preview.confirm`), gdy coś zamaskowano.
  public var confirm: String?

  public init(exact: String, hits: Int, blocked: Bool, token: String?, confirm: String?) {
    self.exact = exact
    self.hits = hits
    self.blocked = blocked
    self.token = token
    self.confirm = confirm
  }

  /// Odpowiedź 200 trasy `outbox/preview`; nil, gdy kształt jest inny niż kontrakt (wtedy nic nie wychodzi).
  public static func decode(_ d: Data) -> MultiplayerQuestionPreview? {
    guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["ok"] as? Bool == true,
          let p = o["preview"] as? [String: Any], let exact = (p["exact"] as? [String: Any])?["quote"] as? String,
          let hits = (p["masked"] as? [String: Any])?["hits"] as? Int else { return nil }
    let token = p["previewToken"] as? String
    let blocked = p["blocked"] != nil || token == nil
    let confirm = p["confirm"] as? String
    // Zamaskowany tekst bez znaku drugiej zgody nie ma drogi wysyłki.
    if !blocked, hits > 0, confirm == nil { return nil }
    return MultiplayerQuestionPreview(exact: exact, hits: hits, blocked: blocked, token: blocked ? nil : token,
                                      confirm: hits > 0 ? confirm : nil)
  }
}

extension MultiplayerDecode {
  private struct OutboxBody: Decodable { var ok: Bool; var outbox: [MultiplayerOutboxRow] }
  private struct ItemBody: Decodable { var ok: Bool; var task: MultiplayerOutboxItem }
  private struct SentBody: Decodable { var ok: Bool; var task: MultiplayerOutboxRow }
  private struct SessionsBody: Decodable { var ok: Bool; var sessions: [MPOwnSession] }

  public static func outbox(_ d: Data) throws -> [MultiplayerOutboxRow] { try JSONDecoder().decode(OutboxBody.self, from: d).outbox }
  public static func outboxItem(_ d: Data) throws -> MultiplayerOutboxItem { try JSONDecoder().decode(ItemBody.self, from: d).task }
  /// Wiersz zadania z odpowiedzi `outbox/send` (200: zapisane w kolejce).
  public static func sent(_ d: Data) -> MultiplayerOutboxRow? { try? JSONDecoder().decode(SentBody.self, from: d).task }
  public static func returnSessions(_ d: Data) throws -> [MPOwnSession] { try JSONDecoder().decode(SessionsBody.self, from: d).sessions }
}

// MARK: klient

extension MultiplayerClient {
  public func outbox(_ done: @escaping (Result<[MultiplayerOutboxRow], MultiplayerCallError>) -> Void) {
    read("outbox", MultiplayerDecode.outbox, done)
  }

  public func outboxItem(id: String, _ done: @escaping (Result<MultiplayerOutboxItem, MultiplayerCallError>) -> Void) {
    read("outbox/\(id)", MultiplayerDecode.outboxItem, done)
  }

  /// Podgląd pytania do osoby albo prośby do jej agenta (tylko z procesu aplikacji). `returnTo` (tylko prośba do agenta)
  /// = sesja wybrana przez człowieka z `outbox/sessions`; podgląd ją pieczętuje.
  public func previewQuestion(to peerId: String, quote: String, kind: MPAskKind = .person, returnTo: String? = nil,
                              _ done: @escaping (MultiplayerCallResult) -> Void) {
    var body: [String: Any] = ["to": peerId, "kind": kind.wire, "quote": quote]
    if kind == .agent, let returnTo { body["returnTo"] = returnTo }
    call("POST", "outbox/preview", body, done)
  }

  /// Sesje tego Maca, do których może wrócić odpowiedź agenta.
  public func returnSessions(_ done: @escaping (Result<[MPOwnSession], MultiplayerCallError>) -> Void) {
    read("outbox/sessions", MultiplayerDecode.returnSessions, done)
  }

  /// Wysyłka dokładnie tego, co pokazał podgląd; `confirm` tylko po drugiej zgodzie na zamaskowany tekst. Drugi
  /// argument wyniku to ciało odpowiedzi (przy 409 `reconfirm-required` niesie tekst po maskowaniu).
  public func sendQuestion(previewToken: String, confirm: String?, _ done: @escaping (MultiplayerCallResult, Data?) -> Void) {
    var body: [String: Any] = ["previewToken": previewToken]
    if let confirm { body["confirm"] = confirm }
    callWithBody("POST", "outbox/send", body, done)
  }

  /// Wycofanie własnego pytania; 200 dopiero po zapisie na dysk (503 `not-saved`: wycofanie trzyma tylko proces).
  public func cancelQuestion(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "outbox/\(id)/cancel", [:], done)
  }
}

// MARK: stan ekranu

/// Fragment tekstu w polu (w znakach): wartość zamaskowana przez usługę.
public struct MPSpan: Equatable, Sendable {
  public var start: Int
  public var length: Int
  public init(start: Int, length: Int) { self.start = start; self.length = length }
}

/// Wiersz wysłanego pytania.
public struct MPAskedRow: Equatable, Sendable {
  public var id: String
  /// Pytanie: bez fokusu jedna linia (z wielokropkiem w widoku), z fokusem całe, zawijane w miejscu.
  public var text: String
  /// Słowo stanu i jego kolor, dalszy człon (`13:20`, `6:40 left`) w `tx2`.
  public var word: String
  public var wordTone: MPTone
  public var rest: String?
  /// Miedziana kropka przed słowem stanu: coś trwa.
  public var dot: Bool
  public var focused: Bool
  /// Pytanie zakończone bez odpowiedzi (odmowa, wygaśnięcie, wycofanie, odmowa tam): tekst `tx2`.
  public var quiet: Bool

  public init(id: String, text: String, word: String, wordTone: MPTone, rest: String? = nil, dot: Bool = false,
              focused: Bool = false, quiet: Bool = false) {
    self.id = id
    self.text = text
    self.word = word
    self.wordTone = wordTone
    self.rest = rest
    self.dot = dot
    self.focused = focused
    self.quiet = quiet
  }
}

/// Ekran osoby: pole pytania, podgląd, wysłane pytania z usługi.
public struct MPAskState: Equatable, Sendable {
  public enum Focus: Equatable, Sendable { case field, asked(String) }

  public var peerId: String
  /// Ekran osoby albo ekran jej agenta.
  public var kind: MPAskKind = .person
  /// Prośba do agenta: sesja, do której wróci odpowiedź (nil = `this screen only`), i lista sesji z usługi (nil = jeszcze
  /// nie odczytano).
  public var returnTo: String?
  public var sessions: [MPOwnSession]?
  public var text: String = ""
  public var focus: Focus = .field
  /// Podgląd pobrany po ostatnim `↵` (nil = brak; zmiana tekstu go kasuje).
  public var preview: MultiplayerQuestionPreview?
  /// Sesja odpowiedzi, którą pieczętuje pokazany podgląd (nil = `this screen only`); ekran mówi ją, dopóki podgląd stoi.
  public var previewReturn: MPOwnSession?
  /// Chwila pokazania podglądu (ms); `send as shown` liczy się dopiero po przerwie od niej.
  public var previewAt: Double = 0
  /// Podgląd albo wysyłka w drodze.
  public var previewing = false
  public var sending = false
  public var canceling: String?
  /// Wysłane pytania tej osoby (`GET outbox`), od najstarszego; nil = jeszcze nie odczytano.
  public var rows: [MultiplayerOutboxRow]?
  /// Całe pytanie i odpowiedź wiersza z fokusem (`GET outbox/{id}`).
  public var items: [String: MultiplayerOutboxItem] = [:]
  /// Jedna linia w miejscu linii klawiszy; `retry` ją powtarza; `again` = `↵ preview again`.
  public var sentence: String?
  public var sentenceTone: MPTone = .amber
  public var retry = false
  public var again = false

  public init(peerId: String, kind: MPAskKind = .person) { self.peerId = peerId; self.kind = kind }
}

public enum MultiplayerPersonPane {
  /// Najwięcej znaków pytania (usługa: `QUOTE_MAX`); długość liczy aplikacja.
  public static let quoteMax = 4_000
  /// Czas na decyzję u starszego wydania po drugiej stronie (do 2.6.1: 10 minut), gdy tamten Mac nie podał terminu.
  /// Bieżące wydanie podaje swój termin (`decideBy`, 24 h) i tylko on się liczy.
  public static let oldDecideMs: Double = 600_000

  /// Tamten Mac mówi protokołem sprzed etapu 1 (albo usługa tutaj go nie zna): jego okno decyzji to 10 minut.
  static func oldPeer(_ p: MultiplayerPeer?) -> Bool { (p?.protocol ?? 1) < 2 }

  /// Termin decyzji: podany przez tamten Mac (`decideBy`), a bez niego 10 minut od doręczenia wyłącznie u starszego
  /// wydania; nil = bieżące wydanie jeszcze nie podało terminu (bez odliczania).
  static func deadline(_ r: MultiplayerOutboxRow, peer: MultiplayerPeer?) -> Double? {
    if let d = r.decideBy { return d }
    return oldPeer(peer) ? (r.at("Delivered") ?? r.createdAt) + oldDecideMs : nil
  }

  /// Ile czasu na decyzję dawał tamten Mac (do zdania po wygaśnięciu): `10 min` albo `24 h`.
  static func window(_ r: MultiplayerOutboxRow, peer: MultiplayerPeer?) -> String {
    if let d = r.decideBy, let from = r.at("Delivered") { return span(d - from) }
    return oldPeer(peer) ? "10 min" : "24 h"
  }

  /// Długość okna słowami: minuty do godziny, potem pełne godziny.
  static func span(_ ms: Double) -> String {
    let min = Int((ms / 60_000).rounded())
    return min < 60 ? "\(max(1, min)) min" : "\(Int((Double(min) / 60).rounded())) h"
  }

  /// Czas do terminu: `m:ss`, od godziny w górę pełne godziny (`23 h`).
  static func left(_ ms: Double) -> String {
    ms >= 3_600_000 ? "\(Int((ms / 3_600_000).rounded(.up))) h" : MultiplayerQuestionPane.clock(ms)
  }
  /// Wierszy wysłanych pytań naraz; starsze stoją wyżej, `↑` je odsłania.
  public static let visibleRows = 6
  public static let notSaved = "not saved · nothing was sent"
  public static let cancelNotSaved = "not saved · still queued"
  public static let cancelNotSavedOpen = "not saved · still open"
  /// Linia pod wierszem, którego wycofanie trzyma tylko proces usługi (stan wiersza mówi słowo po prawej).
  public static let cancelHeldLine = "cancel not saved · ⌘⌫ saves it"
  static let secret = "looks like a secret · remove it to send"

  /// Osoba, do której można teraz napisać (para zawarta, nie wstrzymana, klucz potwierdzony, tamten Mac wie o parze).
  public static func askable(_ p: MultiplayerPeer?, _ i: MultiplayerPaneInput) -> Bool {
    guard let p else { return false }
    return p.state == "active" && i.undelivered[p.peerId] == nil
  }

  /// Wysłane pytania (albo prośby do agenta) tej osoby z listy usługi, od najstarszego.
  public static func rows(_ all: [MultiplayerOutboxRow], peer: String, kind: MPAskKind = .person) -> [MultiplayerOutboxRow] {
    all.filter { $0.kind == kind.wire && $0.to.peerId == peer }.sorted { $0.createdAt < $1.createdAt }
  }

  /// Odpowiedź agenta z cudzego Maca do pokazania: bez całych sekwencji sterujących terminala (CSI `ESC [ … m`, OSC
  /// `ESC ] … BEL`, także z `U+FFFD` w miejscu `ESC`, jak je zostawia usługa), potem bez pozostałych znaków sterujących
  /// i zmiany kierunku pisma. Zwykły tekst, bez linków i formatowania.
  public static func answerText(_ s: String) -> String {
    var out = s
    for p in ["[\u{1B}\u{FFFD}]\\[[0-9;?]*[ -/]*[@-~]", "[\u{1B}\u{FFFD}]\\][^\u{07}\u{1B}\u{FFFD}]{0,512}(\u{07}|[\u{1B}\u{FFFD}]\\\\)?"] {
      out = out.replacingOccurrences(of: p, with: "", options: .regularExpression)
    }
    return MultiplayerQuestionPane.cleanMultiline(out)
  }

  /// Nazwa sesji w zdaniu (najwyżej `max` znaków, z wielokropkiem).
  static func sessionName(_ s: String?, max: Int = 16) -> String {
    let n = MultiplayerPane.clean(s ?? "").trimmingCharacters(in: .whitespaces)
    if n.isEmpty { return "that session" }
    return n.count <= max ? n : String(n.prefix(max - 1)) + "…"
  }

  /// Sesja, do której wróci odpowiedź: przy pokazanym podglądzie ta, którą on pieczętuje (bieżąca lista jej nie
  /// zmienia); bez podglądu wybrana sesja, o ile stoi na liście usługi. nil = `this screen only`.
  static func returnSession(_ a: MPAskState) -> MPOwnSession? {
    if a.preview != nil { return a.previewReturn }
    guard let sid = a.returnTo else { return nil }
    return a.sessions?.first { $0.sid == sid }
  }

  /// Wartość wiersza `answer goes to`: krótki tytuł sesji z `returnSession` (usługa podaje go bez nazwy projektu
  /// z przodu) albo `this screen only`.
  static func returnValue(_ a: MPAskState) -> String {
    returnSession(a).map { sessionName(MultiplayerAgentRequestPane.sessionTitle($0.name, project: $0.project), max: 20) }
      ?? "this screen only"
  }

  /// Projekt sesji z `returnSession` jako osobna przygaszona etykieta przy wartości `answer goes to` (nil = bez sesji
  /// albo bez projektu).
  static func returnDetail(_ a: MPAskState) -> String? {
    guard let p = returnSession(a)?.project.map({ MultiplayerPane.clean($0).trimmingCharacters(in: .whitespaces) }),
          !p.isEmpty else { return nil }
    return sessionName(p, max: 16)
  }

  /// Następna wartość `answer goes to` po `⇥`: sesje po kolei, na końcu `this screen only` (nil).
  public static func nextReturn(_ a: MPAskState) -> String? {
    let ids = (a.sessions ?? []).map(\.sid)
    guard !ids.isEmpty else { return nil }
    guard let now = a.returnTo, let i = ids.firstIndex(of: now) else { return ids[0] }
    return i + 1 < ids.count ? ids[i + 1] : nil
  }

  /// Wartości zamaskowane przez usługę jako fragmenty wpisanego tekstu: tekst po maskowaniu dzieli się na znaczniki
  /// `[redacted:…]` i to, co zostało bez zmian; fragmenty między stałymi częściami to wartości ukryte. Gdy tekst po
  /// maskowaniu nie pasuje do wpisanego, wynik jest pusty (podkreśleń nie ma, linia `→` mówi dalej, co wyjdzie).
  public static func maskedSpans(original: String, masked: String) -> [MPSpan] {
    let o = Array(original), m = Array(masked)
    var literals: [[Character]] = [[]]
    var i = 0
    let open = Array("[redacted:")
    while i < m.count {
      if m[i] == "[", i + open.count <= m.count, Array(m[i..<(i + open.count)]) == open,
         let close = m[(i + open.count)...].firstIndex(of: "]") {
        literals.append([])
        i = close + 1
      } else {
        literals[literals.count - 1].append(m[i])
        i += 1
      }
    }
    guard literals.count > 1, o.starts(with: literals[0]) else { return [] }
    var p = literals[0].count
    var spans: [MPSpan] = []
    for k in 1..<literals.count {
      let lit = literals[k]
      let end: Int
      if k == literals.count - 1 {
        guard o.count - lit.count >= p, Array(o[(o.count - lit.count)...]) == lit else { return [] }
        end = o.count - lit.count
      } else if lit.isEmpty {
        // Dwa znaczniki obok siebie: jedna ukryta wartość.
        continue
      } else {
        guard let at = find(lit, in: o, from: p) else { return [] }
        end = at
      }
      if end > p { spans.append(MPSpan(start: p, length: end - p)) }
      p = end + lit.count
    }
    return spans
  }

  private static func find(_ needle: [Character], in hay: [Character], from: Int) -> Int? {
    guard !needle.isEmpty, hay.count >= needle.count else { return nil }
    var s = from
    while s + needle.count <= hay.count {
      if Array(hay[s..<(s + needle.count)]) == needle { return s }
      s += 1
    }
    return nil
  }

  /// `ADMIN_PASS=[redacted:password]`: pierwszy znacznik z przylegającym do niego wyrazem (najwyżej 34 znaki).
  public static func maskedFragment(_ masked: String) -> String {
    guard let r = masked.range(of: "[redacted:") else { return masked }
    let end = masked[r.upperBound...].firstIndex(of: "]").map { masked.index(after: $0) } ?? masked.endIndex
    var start = r.lowerBound
    while start > masked.startIndex, !masked[masked.index(before: start)].isWhitespace { start = masked.index(before: start) }
    var stop = end
    while stop < masked.endIndex, !masked[stop].isWhitespace { stop = masked.index(after: stop) }
    let f = MultiplayerPane.clean(String(masked[start..<stop]))
    return f.count <= 34 ? f : "…" + String(f.suffix(33))
  }

  public static func make(_ i: MultiplayerPaneInput, _ a: MPAskState, zone: TimeZone = .current) -> MultiplayerPaneModel {
    let peer = i.peers.first { $0.peerId == a.peerId }
    let who = MultiplayerQuestionPane.shortName(peer?.displayName ?? "")
    let name = MultiplayerPane.clean(peer?.displayName ?? "")
    let agent = a.kind == .agent
    // Na ekranie agenta człon `<imię>’s agent`: imię najwyżej 10 znaków, stan pary nigdy nie jest ucinany.
    let short = name.count <= 10 ? name : String(name.prefix(9)) + "…"
    let titled = agent ? "\(short.isEmpty ? "…" : short)’s agent" : (who.isEmpty ? "…" : who)
    var m = MultiplayerPaneModel(title: "\(MultiplayerPane.title) › \(titled)", state: "", stateTone: .tx2,
                                 lines: [], keys: [], sentence: nil, focusOrder: [], focus: .askField)
    m.stateWhole = true
    switch peer?.state {
    case "active"?: m.state = "paired"; m.stateTone = .tx2
    case "paused"?: m.state = "paused"; m.stateTone = .dim
    case "key-changed"?: m.state = "key changed"; m.stateTone = .amber
    case nil: m.state = "removed"; m.stateTone = .dim
    default: m.state = "not paired"; m.stateTone = .dim
    }
    let back = MPKey(.esc, "esc", "back", .leavePerson)
    let esc = MPKey(.esc, "esc", "", .cancel)
    let side = MPKey(.down, "↑↓", agent ? "request" : "question", .move(1))
    let rows = a.rows ?? []
    var lines: [MPLine] = []

    // Wysłane pytania: okno sześciu wierszy, które idzie za fokusem.
    var start = max(0, rows.count - visibleRows)
    if case let .asked(id) = a.focus, let idx = rows.firstIndex(where: { $0.id == id }), idx < start { start = idx }
    let noun = agent ? "request" : "question"
    if start > 0 { lines.append(.text(start == 1 ? "1 earlier \(noun) · ↑ to see it" : "\(start) earlier \(noun)s · ↑ to see them", .dim)) }
    var rowKeys: [MPKey]?
    for r in rows[start..<min(rows.count, start + visibleRows)] {
      let focused = a.focus == .asked(r.id)
      let (row, sub, keys) = askedRow(r, a, name: name, focused: focused, now: i.now, zone: zone, peer: peer)
      lines.append(.asked(row))
      if focused {
        lines += sub
        rowKeys = keys + [back, side]
      }
    }

    // Pole pytania i podgląd.
    let askable = askable(peer, i)
    let fieldFocused = a.focus == .field
    let marks = a.preview.map { maskedSpans(original: a.text, masked: $0.exact) } ?? []
    let placeholder = agent ? MultiplayerPane.fit("ask \(name)’s agent", "ask their agent", max: 44) : "ask \(name.isEmpty ? "them" : name)"
    lines.append(.draft(a.text, placeholder: placeholder, focused: fieldFocused && askable,
                        cursor: fieldFocused && askable && a.preview == nil && !a.sending && !a.previewing, marks: marks,
                        markTone: a.preview?.blocked == true ? .red : .amber))
    // Prośba do agenta: dokąd wróci odpowiedź (wybiera `⇥` z pola). Pokazany podgląd ją pieczętuje: wtedy zamiast wiersza
    // stoi samo zdanie liczone z pieczęci.
    let lands = returnSession(a).map { s in
      MultiplayerPane.fit("answer: pasted into \(sessionName(MultiplayerAgentRequestPane.sessionTitle(s.name, project: s.project), max: 20)), not sent", "answer: pasted into that session, not sent", max: 44)
    } ?? "its answer stays on this screen"
    if agent, askable, a.preview == nil {
      lines.append(.valueRow("answer goes to", value: returnValue(a), detail: returnDetail(a)))
    }
    if let p = a.preview, !p.blocked, fieldFocused {
      if p.hits == 0 {
        lines.append(.signed("→", "leaves exactly as typed", sign: .tx2, tone: .tx2))
        if agent {
          lines.append(.text(MultiplayerPane.fit("\(name) must allow it before any agent runs", "they must allow it before any agent runs", max: 44), .tx2))
          lines.append(.text(lands, .dim))
        } else {
          let w = oldPeer(peer) ? "10 min" : "24 h"
          lines.append(.text(MultiplayerPane.fit("\(name) has \(w) to answer once it arrives", "they have \(w) to answer once it arrives", max: 44), .dim))
        }
      } else {
        let what = p.hits > 1 ? "\(p.hits) values leave as [redacted:…]" : "leaves as \(maskedFragment(p.exact))"
        lines.append(.signed("→", what, sign: .amber, tone: .amber))
        if agent {
          lines.append(.text(MultiplayerPane.fit("\(name) must allow it before any agent runs", "they must allow it before any agent runs", max: 44), .tx2))
          lines.append(.text(lands, .dim))
        } else {
          lines.append(.text("Enter alone won’t send a changed text", .dim))
        }
      }
    } else if rows.isEmpty, a.text.isEmpty, a.rows != nil, askable {
      if agent {
        lines.append(.text(MultiplayerPane.fit("\(name) must allow it before any agent runs", "they must allow it before any agent runs", max: 44), .dim))
        lines.append(.text(MultiplayerPane.fit("\(name) picks the agent and the project", "they pick the agent and the project", max: 44), .dim))
      } else {
        lines.append(.text(MultiplayerPane.fit("\(name) answers by hand · nothing runs there", "they answer by hand · nothing runs there", max: 44), .dim))
        lines.append(.text("question and answer stay in both journals", .dim))
      }
    }
    m.lines = lines
    m.focusOrder = rows.map { .asked($0.id) } + [.askField]
    if case let .asked(id) = a.focus { m.focus = .asked(id) }

    // Linia klawiszy.
    if let rk = rowKeys {
      m.keys = rk
    } else if !askable {
      m.keys = [back]
      switch peer?.state {
      case "paused"?: m.sentence = (MultiplayerPane.fit("\(name) is paused · resume in people to ask", "paused · resume in people to ask", max: 44), .dim)
      case "key-changed"?: m.sentence = (MultiplayerPane.fit("check \(name)’s new code first", "check their new code first", max: 44), .amber)
      case nil: m.sentence = (MultiplayerPane.fit("\(name) is no longer in people", "no longer in people", max: 44), .dim)
      default: m.sentence = ("finish pairing first", .amber)
      }
      m.sentenceKeys = [esc]
    } else if let p = a.preview {
      if p.blocked {
        m.keys = [MPKey(.esc, "esc", "edit", .editQuestion)]
        m.sentence = (secret, .red)
        m.sentenceKeys = m.keys
      } else if p.hits == 0 {
        let word = agent ? MultiplayerPane.fit("send to \(name)’s agent", "send", max: 24) : MultiplayerPane.fit("send to \(name)", "send", max: 20)
        m.keys = [MPKey(.cmdEnter, "⌘↵", word, .sendQuestion), MPKey(.esc, "esc", "edit", .editQuestion)]
      } else {
        m.keys = [MPKey(.cmdEnter, "⌘↵", "send as shown", .sendQuestionAsShown), MPKey(.esc, "esc", "edit", .editQuestion)]
      }
    } else {
      m.keys = agent ? [MPKey(.enter, "↵", "preview", .previewQuestion), MPKey(.tab, "⇥", "answer to", .cycleReturn), back]
        : [MPKey(.enter, "↵", "preview", .previewQuestion), back]
      if a.text.count > quoteMax { m.sentence = ("too long · 4000 characters at most", .red); m.sentenceKeys = [esc] }
    }
    if a.previewing { m.sentence = ("checking what leaves…", .dim); m.sentenceKeys = [] }
    if a.sending || a.canceling != nil { m.sentence = ("saving…", .dim); m.sentenceKeys = [] }
    if let s = a.sentence, !a.sending, !a.previewing, a.canceling == nil {
      m.sentence = (s, a.sentenceTone)
      var beside: [MPKey] = []
      if a.retry {
        let r = MPKey(.cmdR, "⌘R", "retry", .retry, keeps: true)
        m.keys.insert(r, at: 0)
        beside.append(r)
      }
      if a.again {
        let k = MPKey(.enter, "↵", "preview again", .previewQuestion)
        m.keys = [k] + m.keys.filter { $0.action != .sendQuestion && $0.action != .sendQuestionAsShown }
        beside.append(k)
      }
      m.sentenceKeys = beside + [esc]
    }
    return m
  }

  /// Wiersz wysłanego pytania, wiersze pod nim (z fokusem) i jego klawisze (bez `esc back` i `↑↓`).
  static func askedRow(_ r: MultiplayerOutboxRow, _ a: MPAskState, name: String, focused: Bool, now: Double, zone: TimeZone,
                       peer: MultiplayerPeer? = nil) -> (MPAskedRow, [MPLine], [MPKey]) {
    if a.kind == .agent, let out = agentRow(r, a, name: name, focused: focused, now: now, zone: zone, peer: peer) { return out }
    let item = a.items[r.id]
    let head = MultiplayerPane.clean(r.quoteHead ?? "")
    let full = item.map { MultiplayerQuestionPane.cleanMultiline($0.quote) } ?? head
    var row = MPAskedRow(id: r.id, text: focused ? full : head, word: "", wordTone: .tx2, focused: focused)
    let hour = { (ms: Double?) in MultiplayerQuestionPane.hour(ms, zone: zone) }
    let n = { (named: String, plain: String) in MultiplayerPane.fit(named, plain, max: 44) }
    var sub: [MPLine] = []
    var keys: [MPKey] = []
    let asked = hour(r.createdAt).map { "asked \($0)" }
    let delivered = hour(r.at("Delivered")).map { "delivered \($0)" }
    let seen = hour(r.at("Seen")).map { "seen \($0)" }
    let ended = { (word: String) in hour(r.endedAt ?? r.at("Answer")).map { "\(word) \($0)" } }
    let agent = a.kind == .agent
    let cancel = MPKey(.cmdDelete, "⌘⌫", agent ? "cancel request" : "cancel question", .cancelQuestion(r.id), keeps: true)
    let again = MPKey(.enter, "↵", "ask again", .askAgain(r.id))
    let things = agent ? "requests" : "questions"
    // Wycofanie z kolejki bez zapisu: wiersz w stanie sprzed wycofania.
    let state = r.cancelHeld ? "queued" : r.state
    switch state {
    case "queued", "waiting-for-peer", "held":
      row.word = "queued"; row.dot = true
      switch r.side?.reason {
      case "not-accepting"?:
        sub = [.text(n("\(name) isn’t taking \(things) right now", "they aren’t taking \(things) right now"), .tx2),
               .text("it keeps trying for 24 h, then expires", .tx2)]
      case "paused"?:
        sub = [.text(n("\(name) paused \(things) from you", "they paused \(things) from you"), .tx2),
               .text("it keeps trying for 24 h, then expires", .tx2)]
      case "key-changed"?:
        sub = [.text(n("\(name)’s key changed · check the new code", "their key changed · check the new code"), .tx2),
               .text("it waits until you confirm it in people", .tx2)]
      case "not-confirmed"?:
        sub = [.text(n("compare \(name)’s code in people first", "compare their code in people first"), .tx2)]
      case "clock-skew"?:
        sub = [.text("the clocks differ by more than 60 s", .tx2), .text("set both Macs to automatic time", .tx2)]
      case "too-many-open"?:
        sub = [.text(n("\(name) has too many open \(things)", "they have too many open \(things)"), .tx2),
               .text("it keeps trying for 24 h, then expires", .tx2)]
      default:
        // Etap 1: te same cztery przyczyny co w rozmowie (`MPWaitCause`), z kluczem naprawy, gdy jest.
        if let c = MPWaitCause.of(why: r.wait?.why ?? r.side?.why, reason: r.wait?.reason ?? r.side?.reason, peer: peer) {
          sub = c.lines(name).map { .text($0, .tx2) }
          if let f = c.fix(a.peerId, peer: peer), let k = fixKey(f, name: name) { keys.append(k) }
        } else {
          sub = [.text(n("\(name)’s Mac hasn’t taken it yet", "their Mac hasn’t taken it yet"), .tx2),
                 .text("it keeps trying for 24 h, then expires", .tx2)]
        }
      }
      if r.cancelHeld { sub = [.text(cancelHeldLine, .red)] }
      if let asked { sub.append(.text(asked, .dim)) }
      keys = keys + [cancel]
    case "delivered", "seen", "allowed", "working":
      // Termin podany przez tamten Mac; bez niego (starsze wydanie) 10 minut od doręczenia.
      let end = deadline(r, peer: peer)
      row.word = state == "delivered" ? "delivered" : "seen"; row.dot = true
      if let end, end - now > 0 { row.rest = "\(left(end - now)) left" }
      if let until = hour(end) { sub.append(.text(n("\(name) has until \(until) to answer", "they have until \(until) to answer"), .tx2)) }
      sub.append(.text([asked, delivered, seen].compactMap { $0 }.joined(separator: " · "), .dim))
      keys = [cancel]
    case "canceling":
      row.word = "canceling"; row.dot = true; row.wordTone = .dim
      sub = [.text(n("\(name)’s Mac is told to drop it", "their Mac is told to drop it"), .tx2)]
      if let asked { sub.append(.text(asked, .dim)) }
    case "answered":
      row.word = "answered"; row.rest = hour(r.endedAt ?? r.at("Answer"))
      let text = item?.answer?.text ?? r.answerHead ?? ""
      if !text.isEmpty { sub.append(.signed("✓", MultiplayerQuestionPane.cleanMultiline(text), sign: .tx2, tone: .tx)) }
      sub.append(.text([asked, seen, ended("answered")].compactMap { $0 }.joined(separator: " · "), .dim))
      keys = text.isEmpty ? [] : [MPKey(.cmdC, "⌘C", "copy answer", .copyAnswer, side: false)]
    case "declined":
      row.word = "declined"; row.wordTone = .red; row.rest = hour(r.endedAt); row.quiet = true
      let reason = MultiplayerPane.clean(r.side?.reason ?? "")
      if !reason.isEmpty { sub.append(.signed("✗", reason, sign: .red, tone: .tx)) }
      sub.append(.text([asked, seen, ended("declined")].compactMap { $0 }.joined(separator: " · "), .dim))
      keys = [again]
    case "expired":
      row.word = "expired"; row.wordTone = .red; row.rest = hour(r.endedAt); row.quiet = true
      // Doręczone → miał je tyle, ile dał tamten Mac (24 h, starsze wydanie 10 min); niedoręczone, ale wysyłka mogła dojść
      // (odpowiedź na nią zginęła, a tamten Mac nie odpowiedział na pytanie o zadanie) → mogło tam dojść; inaczej nigdy
      // nie doszło.
      if r.at("Delivered") != nil {
        let w = window(r, peer: peer)
        sub = [.text(agent ? n("\(name)’s Mac had it for \(w) · no decision", "their Mac had it for \(w) · no decision")
                     : n("\(name)’s Mac had it for \(w) · no answer", "their Mac had it for \(w) · no answer"), .tx2)]
      } else if r.side?.reason == "may-have-reached" {
        sub = [.text(n("may have reached \(name)’s Mac", "may have reached their Mac"), .tx2), .text("no answer in 24 h", .tx2)]
      } else {
        sub = [.text(n("never reached \(name)’s Mac in 24 h", "never reached their Mac in 24 h"), .tx2)]
      }
      sub.append(.text([asked, delivered].compactMap { $0 }.joined(separator: " · "), .dim))
      keys = [again]
    case "canceled":
      row.word = "canceled"; row.wordTone = .dim; row.rest = hour(r.endedAt); row.quiet = true
      // Doręczone → tamten Mac dostał wycofanie; niedoręczone i niepotwierdzone (odpowiedź na wysyłkę zginęła) →
      // mogło tam dojść; inaczej nic stąd nie wyszło.
      sub = [.text(r.at("Delivered") != nil ? n("\(name)’s Mac was told to drop it", "their Mac was told to drop it")
                   : r.stop == "cancel-unconfirmed" ? n("may have reached \(name)’s Mac", "may have reached their Mac")
                   : n("removed before \(name)’s Mac took it", "removed before their Mac took it"), .tx2),
             .text([asked, ended("canceled")].compactMap { $0 }.joined(separator: " · "), .dim)]
      keys = [again]
    default:
      // `failed`: tamten Mac odmówił albo kontakt się urwał.
      row.word = "refused"; row.wordTone = .red; row.rest = hour(r.endedAt); row.quiet = true
      let why: String
      switch r.side?.reason {
      case "not-paired"?: why = n("\(name)’s Mac no longer knows this Mac", "their Mac no longer knows this Mac")
      case "not-in-beta"?: why = n("\(name)’s modularOS can’t take it", "their modularOS can’t take it")
      case "unreachable"?, "lost-contact"?, "lost-task"?: why = n("lost contact with \(name)’s Mac", "lost contact with their Mac")
      case "unsealed"?: why = "not sealed here · nothing left this Mac"
      default: why = n("\(name)’s Mac refused it", "their Mac refused it")
      }
      sub = [.text(why, .tx2), .text([asked, ended("refused")].compactMap { $0 }.joined(separator: " · "), .dim)]
      keys = [again]
      // Zadanie zakończone `not-paired` przed tym wydaniem: para po tamtej stronie zginęła; Reconnect ją odnawia.
      if r.side?.reason == "not-paired", peer?.reconnectable == true, let k = fixKey(.reconnect(a.peerId), name: name) {
        keys = [k, again]
      }
    }
    if row.word == "answered" { row.wordTone = .tx2 }
    return (row, focused ? sub : [], keys)
  }

  /// Wiersz wysłanej prośby do agenta w stanach, które ma tylko prośba (zgoda, praca, zatrzymanie, odpowiedź agenta
  /// z linią doręczenia, porażka po zgodzie); nil = stan jak dla pytania (kolejka, odmowa, wygaśnięcie, odmowa tam).
  static func agentRow(_ r: MultiplayerOutboxRow, _ a: MPAskState, name: String, focused: Bool, now: Double, zone: TimeZone,
                       peer: MultiplayerPeer? = nil) -> (MPAskedRow, [MPLine], [MPKey])? {
    let item = a.items[r.id]
    let head = MultiplayerPane.clean(r.quoteHead ?? "")
    let full = item.map { MultiplayerQuestionPane.cleanMultiline($0.quote) } ?? head
    var row = MPAskedRow(id: r.id, text: focused ? full : head, word: "", wordTone: .tx2, focused: focused)
    let hour = { (ms: Double?) in MultiplayerQuestionPane.hour(ms, zone: zone) }
    let n = { (named: String, plain: String) in MultiplayerPane.fit(named, plain, max: 44) }
    let asked = hour(r.createdAt).map { "asked \($0)" }
    let seen = hour(r.at("Seen")).map { "seen \($0)" }
    let allowed = hour(r.at("Allowed")).map { "allowed \($0)" }
    let ended = { (word: String) in hour(r.endedAt ?? r.at("Answer")).map { "\(word) \($0)" } }
    let hours = { (parts: [String?]) in MPLine.text(parts.compactMap { $0 }.joined(separator: " · "), .dim) }
    let cancel = MPKey(.cmdDelete, "⌘⌫", "cancel request", .cancelQuestion(r.id), keeps: true)
    let stop = MPKey(.cmdDelete, "⌘⌫", "stop", .cancelQuestion(r.id), keeps: true)
    let again = MPKey(.enter, "↵", "ask again", .askAgain(r.id))
    let worked = r.at("Working") != nil || r.state == "working"
    let asking = r.stop == "interrupt-requested" || r.stop == "cancel-requested"
    var sub: [MPLine] = []
    var keys: [MPKey] = []
    // Zatrzymanie poproszone, tamten Mac jeszcze go nie potwierdził: nigdy `stopped`.
    let stopping = asking && worked && ["working", "canceling", "canceled", "declined"].contains(r.state)
    switch stopping ? "stopping" : r.state {
    case "delivered", "seen":
      let end = deadline(r, peer: peer)
      row.word = r.state; row.dot = true
      if let end, end - now > 0 { row.rest = "\(left(end - now)) left" }
      if let until = hour(end) { sub.append(.text(n("\(name) has until \(until) to allow it", "they have until \(until) to allow it"), .tx2)) }
      sub.append(hours([asked, hour(r.at("Delivered")).map { "delivered \($0)" }, seen]))
      keys = [cancel]
    case "allowed":
      // Zgoda tam, prompt jeszcze nie wpisany; blokada sesji tam (`wait.reason`) = agent zajęty.
      row.word = "allowed"; row.dot = true
      let busy = r.wait?.reason != nil
      sub = [.text(busy ? n("\(name) allowed it · their agent is busy", "allowed · their agent is busy")
                        : n("\(name) allowed it · the agent hasn’t started", "allowed · the agent hasn’t started"), .tx2),
             hours([asked, seen, allowed])]
      keys = [cancel]
    case "working":
      row.word = "working"; row.dot = true
      if let w = r.at("Working") { row.rest = MultiplayerQuestionPane.clock(max(0, now - w)) }
      switch r.executor {
      case "codex-task"?: sub.append(.text(n("a Codex task works on it on \(name)’s Mac", "a Codex task works on it on their Mac"), .tx2))
      case "claude-session"?: sub.append(.text("a Claude Code session works on it there", .tx2))
      default: sub.append(.text(n("an agent works on it on \(name)’s Mac", "an agent works on it on their Mac"), .tx2))
      }
      sub.append(hours([asked, allowed, hour(r.at("Working")).map { "working \($0)" }]))
      keys = [stop]
    case "stopping":
      row.word = "stopping"; row.dot = true
      sub = [.text(r.state == "declined" ? n("\(name) is stopping it · not confirmed yet", "they are stopping it · not confirmed yet")
                   : n("asked \(name)’s Mac to stop it · not confirmed", "asked their Mac to stop it · not confirmed"), .tx2),
             hours([asked, allowed])]
    case "canceled" where r.stop == "interrupt-confirmed":
      row.word = "stopped"; row.wordTone = .dim; row.rest = hour(r.endedAt); row.quiet = true
      sub = [.signed("■", n("stopped by you · \(name)’s Mac confirmed it", "stopped by you · their Mac confirmed it"), sign: .dim, tone: .tx2),
             hours([asked, allowed, ended("stopped")])]
      keys = [again]
    case "declined" where r.stop == "interrupt-confirmed":
      row.word = "stopped"; row.wordTone = .dim; row.rest = hour(r.endedAt); row.quiet = true
      sub = [.signed("■", n("stopped by \(name)", "stopped by them"), sign: .dim, tone: .tx2), hours([asked, allowed, ended("stopped")])]
      keys = [again]
    case "canceled" where r.stop == "interrupt-unconfirmed", "declined" where r.stop == "interrupt-unconfirmed":
      row.word = "canceled"; row.wordTone = .dim; row.rest = hour(r.endedAt); row.quiet = true
      sub = [.text(r.state == "declined" ? n("\(name) stopped it · no confirmation it ended", "stopped there · no confirmation it ended")
                   : "no confirmation · it may have kept working", .amber),
             .text("an answer that comes later is dropped here", .dim)]
      keys = [again]
    case "answered":
      row.word = "answered"; row.wordTone = .tx2; row.rest = hour(r.endedAt ?? r.at("Answer"))
      let text = item?.answer?.text ?? r.answerHead ?? ""
      // Odpowiedź agenta to tekst z cudzego Maca: zwykły tekst bez znaków sterujących, bez akcji poza kopiowaniem.
      if !text.isEmpty { sub.append(.signed("✓", answerText(text), sign: .tx2, tone: .tx)) }
      if let k = item?.answer?.masked, k > 0 {
        sub.append(.text(k == 1 ? "1 value was masked before it left" : "\(k) values were masked before they left", .tx2))
      }
      if item?.answer?.truncated == true { sub.append(.text("cut at 16,000 characters", .tx2)) }
      sub += deliveryLines(r, zone: zone)
      sub.append(hours([asked, allowed, ended("answered")]))
      keys = text.isEmpty ? [] : [MPKey(.cmdC, "⌘C", "copy answer", .copyAnswer, side: false)]
    case "failed" where r.at("Allowed") != nil:
      row.word = "failed"; row.wordTone = .red; row.rest = hour(r.endedAt); row.quiet = true
      switch r.side?.reason {
      case "agent-unavailable"?: sub.append(.text(n("no agent on \(name)’s Mac was free in time", "no agent on their Mac was free in time"), .tx2))
      case "not-confirmed"?:
        sub.append(.text(n("may have reached the agent on \(name)’s Mac", "may have reached the agent on their Mac"), .tx2))
        sub.append(.text("its terminal did not confirm it", .tx2))
      case "no-codex"?, "codex-session"?, "codex-unsupported"?, "bad-project"?, "bypass-session"?:
        sub.append(.text(n("nothing on \(name)’s Mac could answer", "nothing on their Mac could answer"), .tx2))
      default: sub.append(.text(n("the agent on \(name)’s Mac ended with no answer", "the agent on their Mac ended with no answer"), .tx2))
      }
      sub.append(hours([asked, allowed, ended("failed")]))
      keys = [again]
    default:
      return nil
    }
    return (row, focused ? sub : [], keys)
  }

  /// Klucz naprawy pary pod wierszem pytania (tylko `⌘↵` albo klik); własna aktualizacja nie ma klucza w kolumnie.
  static func fixKey(_ f: MPPairFix, name: String) -> MPKey? {
    switch f {
    case let .reconnect(id): return MPKey(.cmdEnter, "⌘↵", "reconnect", .reconnect(id))
    case let .askUpdate(id): return MPKey(.cmdEnter, "⌘↵", "ask to update", .askUpdate(id))
    case .update: return nil
    }
  }

  /// Linia doręczenia odpowiedzi agenta: gdzie jest teraz (w polu sesji, niewysłana; czeka na sesję; tylko tutaj).
  /// `pasted … not sent` tylko wtedy, gdy usługa podała oba: doręczenie i powód `pasted`; doręczenie bez niego (usługa
  /// starsza albo inna) mówi tylko, że odpowiedź może też być w sesji. Bez znanego doręczenia nic nie czeka.
  static func deliveryLines(_ r: MultiplayerOutboxRow, zone: TimeZone) -> [MPLine] {
    let s = sessionName(r.returnName)
    guard r.returnTo != nil else { return [.text("stays on this screen", .tx2)] }
    switch r.delivery {
    case "delivered-to-agent"? where r.deliveryNote == "pasted":
      let at = MultiplayerQuestionPane.hour(r.deliveryAt, zone: zone).map { " · \($0)" } ?? ""
      return [.text("pasted into \(s)\(at)", .tx2), .text("not sent · it waits there for your ↵", .dim)]
    case "delivered-to-agent"?:
      return [.text("stays here · it may also be in \(s)", .amber)]
    case "pending"?:
      return [.signed("•", "waiting for \(s) to be free", sign: .copper, tone: .tx2)]
    default:
      switch r.deliveryNote {
      case "gone"?: return [.text("stays here · \(s) is closed", .tx2)]
      case "codex"?: return [.text("stays here · Codex can’t take it yet", .tx2)]
      case "permissions"?: return [.text("stays here · \(s) may skip permission asks", .tx2)]
      case "never-free"?: return [.text("stays here · \(s) was never free", .tx2)]
      case "not-accepting"?: return [.text("stays here · requests are off on this Mac", .tx2)]
      case "pair"?: return [.text("stays here · the pair changed", .tx2)]
      case "terminal-app"?: return [.text("stays here · Terminal.app would send it", .tx2)]
      case "unsure"?: return [.text("stays here · it may also be in \(s)", .amber)]
      default: return [.text("stays here · \(s) didn’t take it", .tx2)]
      }
    }
  }

  /// Odmowa usługi przy podglądzie albo wysyłce → jedna linia (nil = bez interfejsu, tylko dziennik).
  public static func refusalText(status: Int?, code: String?, name: String) -> (String, MPTone)? {
    guard let status else { return ("the service didn’t answer · try again", .amber) }
    switch code {
    case "not-saved": return (notSaved, .red)
    case "preview-expired", "blocked-or-unknown-preview": return ("the preview expired", .amber)
    case "paused": return (MultiplayerPane.fit("\(name) is paused · resume in people to ask", "paused · resume in people to ask", max: 44), .dim)
    case "not-paired", "unknown-peer", "not found": return (MultiplayerPane.fit("\(name) is no longer in people", "no longer in people", max: 44), .dim)
    case "not-confirmed": return (MultiplayerPane.fit("compare \(name)’s code first", "compare their code first", max: 44), .amber)
    case "in-progress": return ("still saving · try again in a moment", .dim)
    case "not-in-beta": return ("not in this beta", .dim)
    case "finished": return ("it has already ended", .dim)
    case "app-only", "agent-caller", "unidentified-caller": return nil
    default: return ("refused by the service · \(code ?? String(status))", .amber)
    }
  }
}
