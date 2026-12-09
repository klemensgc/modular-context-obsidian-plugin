// Szkic Glauki do agenta na innym Twoim Macu (lewa powierzchnia) jako czysta maszyna stanów: wiersz adresata ze
// stanem z listy agentów tamtego Maca, prompt, linia klawiszy, podgląd i wysyłka oraz linia, która po `↵` zostaje
// w rozmowie. Bez AppKit i bez sieci: model oddaje efekty (trasy, schowek), wykonuje je `OwnDraftDriver` tym samym
// klientem i tymi samymi decyzjami co panel (`MultiplayerClient`, `MultiplayerSendGate`).
//
// Zasady, których pilnuje (testy w `OwnDraftTests`):
//   · podgląd (`own/preview`) pobiera się raz, po `↵`; pisanie nie woła usługi; zmiana tekstu kasuje podgląd i token;
//   · sam Enter przy wykrytym sekrecie nic nie wysyła: silny sekret nie ma żadnej akcji wysyłki, a zamaskowana wartość
//     wychodzi tylko po `⌘↵` albo kliku, najwcześniej `MultiplayerQuestionPane.reconfirmPauseMs` po pokazaniu maski,
//     z `confirm` podglądu; maska pokazana na nowo (powrót fokusu do szkicu, pokazanie schowanej postaci) liczy
//     przerwę od nowa, a przy schowanej postaci druga zgoda nic nie wysyła;
//   · powtórzenie przytrzymanego klawisza nie jest gestem: `↵`, `⌘↵` i `esc` działają raz, jak w panelu
//     (`MPKeyRoute`), więc ⌘↵ przytrzymany z nawyku przed pojawieniem się maski niczego nie wysyła;
//   · wygasły podgląd (409 `preview-expired`) aplikacja pobiera jeszcze raz i wysyła bez pytania, ale tylko gdy wyjdzie
//     dokładnie ten tekst, który człowiek już zatwierdził;
//   · wysyłka o nieznanym wyniku (brak odpowiedzi albo limit czasu, 409 `in-progress`, błąd usługi po zapisie, 200 bez
//     czytelnego zadania) nie proponuje `↵ try again`: prompt mógł już dojść, a ponowienie wysłałoby go drugi raz.
//     W rozmowie zostaje linia `may have reached mini` i idzie jeden odczyt `outbox`; znalezione zadanie zmienia ją
//     w zwykły stan zadania. `↵ try again` jest tylko po jednoznacznej odmowie usługi, po której nic nie wyszło;
//   · `esc` po `↵`, zanim `own/send` odda numer zadania, nie czyści linii po cichu: prośba czeka na numer i kończy się
//     jednym `outbox/{id}/cancel`; przy wyniku nieznanym czeka na zadanie z odczytu `outbox`; dopiero jednoznaczna
//     odmowa daje `not sent` i szkic wraca;
//   · słowo `stopped` pada tylko przy `interrupt-confirmed`;
//   · tekst z sieci (nazwy) jest danymi: bez znaków sterujących i zmiany kierunku pisma.
import Foundation

// MARK: - odpowiedzi usługi

/// Wiersz `GET /api/multiplayer/own/{peerId}/agents`.
public struct OwnAgent: Decodable, Equatable, Sendable {
  public var sid: String
  public var name: String
  public var project: String?
  /// `claude` | `codex`.
  public var agent: String
  /// `idle` | `working`.
  public var state: String
  public var pending: Bool
  public var canTake: Bool

  public init(sid: String, name: String, project: String? = nil, agent: String = "claude", state: String = "idle",
              pending: Bool = false, canTake: Bool = true) {
    self.sid = sid
    self.name = name
    self.project = project
    self.agent = agent
    self.state = state
    self.pending = pending
    self.canTake = canTake
  }
}

extension MultiplayerDecode {
  private struct OwnAgentsBody: Decodable { var ok: Bool; var agents: [OwnAgent] }
  private struct OwnTaskBody: Decodable { var ok: Bool; var task: MultiplayerOutboxRow }

  public static func ownAgents(_ d: Data) throws -> [OwnAgent] { try JSONDecoder().decode(OwnAgentsBody.self, from: d).agents }
  /// Zadanie z `own/send` (200) albo z `GET outbox/{id}`.
  public static func ownTask(_ d: Data) -> MultiplayerOutboxRow? { try? JSONDecoder().decode(OwnTaskBody.self, from: d).task }
}

extension MultiplayerClient {
  /// Identyfikator w ścieżce: tylko litery, cyfry, `_` i `-` (inaczej trasa nie jest wołana).
  static func safeId(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 80 && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }
  }

  public func ownAgents(peerId: String, _ done: @escaping (Result<[OwnAgent], MultiplayerCallError>) -> Void) {
    guard Self.safeId(peerId) else { done(.failure(.badShape)); return }
    read("own/\(peerId)/agents", MultiplayerDecode.ownAgents, done)
  }

  public func ownTask(id: String, _ done: @escaping (Result<MultiplayerOutboxRow, MultiplayerCallError>) -> Void) {
    guard Self.safeId(id) else { done(.failure(.badShape)); return }
    read("outbox/\(id)", { d in
      guard let t = MultiplayerDecode.ownTask(d) else { throw MultiplayerCallError.badShape }
      return t
    }, done)
  }

  /// Wycofanie promptu albo przerwanie tury (`outbox/{id}/cancel`); wynik w `stop` zadania.
  public func cancelOwn(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    guard Self.safeId(id) else { done(.failed); return }
    call("POST", "outbox/\(id)/cancel", [:], done)
  }
}

// MARK: - adresat i jego stan

/// Agent na innym Twoim Macu: para, nazwa Maca, sesja i nazwa agenta. Nazwy przychodzą z sieci: czyści je ten sam
/// filtr przy tworzeniu i przy każdym późniejszym przypisaniu.
public struct OwnAddressee: Equatable, Sendable {
  public var peerId: String
  public var mac: String { didSet { if mac != OwnText.clean(mac, 40) { mac = OwnText.clean(mac, 40) } } }
  public var sid: String
  public var agent: String { didSet { if agent != OwnText.clean(agent, 80) { agent = OwnText.clean(agent, 80) } } }

  public init(peerId: String, mac: String, sid: String, agent: String) {
    self.peerId = peerId
    self.mac = OwnText.clean(mac, 40)
    self.sid = sid
    self.agent = OwnText.clean(agent, 80)
  }
}

/// Stan adresata z ostatniego odczytu listy agentów tamtego Maca.
public enum OwnReach: Equatable, Sendable {
  /// Lista jeszcze nie przyszła (albo usługa nie odpowiedziała).
  case unknown
  case idle
  /// Pracuje albo nie może teraz przyjąć tekstu: prompt czeka tam na wolny terminal.
  case working
  /// Czeka tam na zgodę.
  case pending
  /// 502 `unreachable`: Mac śpi albo jest poza siecią; zadanie czeka 10 minut.
  case asleep
  /// 403 `own-off`: tamten Mac nie przyjmuje promptów z tego.
  case ownOff
  /// Sesji nie ma już na liście tamtego Maca.
  case closed

  /// Wynik odczytu listy. Brak odpowiedzi usługi zostawia poprzedni stan.
  public static func from(_ r: Result<[OwnAgent], MultiplayerCallError>, sid: String, previous: OwnReach) -> OwnReach {
    switch r {
    case let .success(list):
      guard let a = list.first(where: { $0.sid == sid }) else { return .closed }
      if a.pending { return .pending }
      if a.state == "working" || !a.canTake { return .working }
      return .idle
    case let .failure(.refused(status, code)):
      if status == 403 || code == "own-off" { return .ownOff }
      if status == 502 || code == "unreachable" { return .asleep }
      if code == "unknown-peer" || code == "not-active" || code == "not-own-mac" { return .ownOff }
      return previous
    case .failure(.unreachable), .failure(.badShape):
      return previous
    }
  }

  /// Słowo stanu po prawej w wierszu adresata; kropka nil = bez kropki.
  public var word: String {
    switch self {
    case .unknown: return ""
    case .idle: return "idle"
    case .working: return "working · after its turn"
    case .pending: return "needs approval"
    case .asleep: return "asleep"
    case .ownOff: return "isn’t taking prompts"
    case .closed: return "closed"
    }
  }

  public var dot: WidgetTabState? {
    switch self {
    case .idle: return .idle
    case .working: return .working
    case .pending: return .needs
    case .unknown, .asleep, .ownOff, .closed: return nil
    }
  }

  /// Czy `↵` może zacząć wysyłkę.
  public var takesEnter: Bool { self != .ownOff && self != .closed }
}

// MARK: - szkic

public enum OwnDraftPhase: Equatable, Sendable {
  case editing
  /// Po `↵`: podgląd albo wysyłka w drodze (`checking what leaves…`).
  case checking
  /// Silny sekret: nic nie wychodzi, dopóki tekst się nie zmieni.
  case blocked
  /// Zamaskowana wartość: wychodzi `exact` (już zamaskowany) po `⌘↵`, z `confirm`.
  case masked
  /// Usługa jednoznacznie odmówiła i nic nie wyszło: `↵ try again`.
  case couldNotSend
}

public struct OwnDraft: Equatable, Sendable {
  public static let maxText = 4_000
  /// Linia pod promptem przy masce.
  public static let enterAlone = "Enter alone won’t send a changed text"
  public static let checkingLine = "checking what leaves…"

  public var addressee: OwnAddressee
  public private(set) var text: String
  public internal(set) var reach: OwnReach
  public internal(set) var phase: OwnDraftPhase = .editing
  /// Tekst, który wyjdzie (z podglądu), znak drugiej zgody i token.
  public internal(set) var exact: String?
  public internal(set) var hits = 0
  var token: String?
  var confirm: String?
  /// Chwila pokazania maski (ms): przyjście podglądu albo powrót fokusu do szkicu przy masce.
  public internal(set) var maskShownAt: Double = 0
  /// Szkic ma fokus (rozwinięty, maska widoczna). Bez fokusu druga zgoda nic nie wysyła.
  public internal(set) var inView = true
  /// Postać z powierzchnią jest na ekranie. Schowana postać zostaje w oknie przezroczysta (widoki nie znikają),
  /// więc maski nie widać, choć fokus się nie zmienił: druga zgoda nic wtedy nie wysyła.
  public internal(set) var onScreen = true
  /// Fragmenty wpisanego tekstu, które usługa zamaskowała (czerwone przy silnym sekrecie, bursztynowe przy masce).
  public internal(set) var spans: [MPSpan] = []
  /// Tekst, który człowiek zatwierdził (`↵` przy czystym podglądzie, `⌘↵` przy masce); ciche ponowienie po wygasłym
  /// podglądzie wysyła tylko dokładnie ten tekst.
  var approvedExact: String?
  var retriedExpired = false
  /// Podglądy pobrane w tej próbie wysyłki (licznik do testów: jeden na próbę, drugi tylko po wygaśnięciu).
  public internal(set) var previews = 0
  /// Wysyłka w drodze (po podglądzie).
  public internal(set) var sending = false
  /// Chwila ostatniej wysyłki (ms): odczyt `outbox` po wyniku nieznanym szuka zadania od tej chwili.
  public internal(set) var sentAt: Double = 0
  /// Numer ostatniego wywołania (podglądu albo wysyłki); odpowiedź na starsze wywołanie nic nie zmienia.
  public internal(set) var call = 0

  /// Próba wysyłki po `↵` trwa: podgląd albo wysyłka w drodze, także ciche ponowienie po wygasłym podglądzie
  /// (`checking` bez `sending`). Podgląd pracy po prawej stoi dokładnie wtedy, a jego hamulec działa w całym tym czasie.
  public var inFlight: Bool { sending || phase == .checking }

  public init(addressee: OwnAddressee, text: String = "", reach: OwnReach = .unknown) {
    self.addressee = addressee
    self.text = String(text.prefix(OwnDraft.maxText))
    self.reach = reach
  }

  /// Słowo przy `↵`: `run on mini · no one is asked`, przy uśpionym Macu `queue for mini · no one is asked`.
  public var enterWord: String {
    (reach == .asleep ? "queue for " : "run on ") + addressee.mac + " · no one is asked"
  }

  /// Linia pod promptem przy masce: `→ leaves as [redacted:hex]`.
  public var leavesLine: String? {
    guard phase == .masked, let e = exact else { return nil }
    if hits > 1 { return "\(hits) values leave as [redacted:…]" }
    guard let r = e.range(of: "[redacted:"), let close = e[r.upperBound...].firstIndex(of: "]") else { return "leaves as shown" }
    return "leaves as " + e[r.lowerBound...close]
  }

  /// Prompt po `↵` w kawałkach do rysowania: `marked` = wartość, którą usługa zamaskowała (podkreślenie w barwie
  /// maski albo silnego sekretu). Fragmenty spoza tekstu i nachodzące na siebie są pomijane.
  public var promptPieces: [OwnPromptPiece] {
    let chars = Array(text)
    var out: [OwnPromptPiece] = []
    var i = 0
    for s in spans.sorted(by: { $0.start < $1.start })
    where s.start >= i && s.length > 0 && s.start + s.length <= chars.count {
      if s.start > i { out.append(OwnPromptPiece(text: String(chars[i..<s.start]), marked: false)) }
      out.append(OwnPromptPiece(text: String(chars[s.start..<(s.start + s.length)]), marked: true))
      i = s.start + s.length
    }
    if i < chars.count { out.append(OwnPromptPiece(text: String(chars[i...]), marked: false)) }
    return out
  }

  /// Pełna linia klawiszy szkicu; przycina ją `SurfaceYield.keyLine` do szerokości powierzchni. `counter` = `2/2`,
  /// gdy obok czeka drugi szkic.
  public func keys(counter: String? = nil) -> GlaukaKeyLine {
    typealias K = GlaukaSurface.Key
    let esc = K("esc", "")
    switch phase {
    case .checking:
      return GlaukaKeyLine([K("", OwnDraft.checkingLine, tone: .muted)])
    case .blocked:
      return GlaukaKeyLine([K("", "secret in text · remove it to send", tone: .failed), esc])
    case .masked:
      return GlaukaKeyLine([K("⌘↵", "send as shown"), K("esc", "edit")])
    case .couldNotSend:
      return GlaukaKeyLine([K("", "could not send", tone: .failed), K("↵", "try again"), esc])
    case .editing:
      break
    }
    switch reach {
    case .ownOff:
      return GlaukaKeyLine([K("", "\(addressee.mac) takes no prompts from this Mac", tone: .failed), esc])
    case .closed:
      return GlaukaKeyLine([K("", "its session was closed", tone: .failed), esc])
    case .asleep:
      var left = [K("↵", enterWord)]
      if let c = counter { left.append(K("↑↓", c)) }
      return GlaukaKeyLine(left + [esc])
    case .unknown, .idle, .working, .pending:
      var left = [K("↵", enterWord)]
      if let c = counter { left.append(K("↑↓", c)) }
      return GlaukaKeyLine(left + [K("⇥", "Glauka"), K("⌘C", "copy"), esc], [K("⌘D", "speak")])
    }
  }

  // MARK: zdarzenia

  /// Zmiana tekstu: nigdy nie woła usługi; kasuje podgląd, token i maskę. W czasie podglądu i wysyłki tekst stoi.
  public mutating func type(_ t: String) {
    guard phase != .checking else { return }
    let clipped = String(t.prefix(OwnDraft.maxText))
    guard clipped != text else { return }
    text = clipped
    dropPreview()
    phase = .editing
  }

  mutating func dropPreview() {
    exact = nil
    token = nil
    confirm = nil
    hits = 0
    spans = []
    approvedExact = nil
    maskShownAt = 0
  }

  /// `↵`: podgląd (raz). Przy silnym sekrecie, masce, pustym tekście, roli zdjętej albo zamkniętej sesji nic.
  mutating func enter(isRepeat: Bool) -> [OwnDraftEffect] {
    guard !isRepeat, phase == .editing || phase == .couldNotSend, reach.takesEnter,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    dropPreview()
    retriedExpired = false
    return startPreview()
  }

  mutating func startPreview() -> [OwnDraftEffect] {
    phase = .checking
    sending = false
    previews += 1
    return [.preview(to: addressee.peerId, sid: addressee.sid, text: text, call: 0)]
  }

  /// `⌘↵` albo klik `send as shown`: tylko przy masce na widoku, nowym naciśnięciem (nie powtórzeniem przytrzymanego
  /// klawisza) i najwcześniej po przerwie od jej pokazania.
  mutating func sendAsShown(now: Double, isRepeat: Bool) -> [OwnDraftEffect] {
    guard !isRepeat, inView, onScreen, phase == .masked, let t = token, let c = confirm,
          now - maskShownAt >= MultiplayerQuestionPane.reconfirmPauseMs else { return [] }
    approvedExact = exact
    phase = .checking
    sending = true
    sentAt = now
    return [.send(token: t, confirm: c, call: 0)]
  }

  /// Odpowiedź `own/preview`, oceniona tą samą bramką co w panelu.
  mutating func previewed(_ r: MultiplayerCallResult, now: Double) -> [OwnDraftEffect] {
    guard phase == .checking, !sending else { return [] }
    let d = MultiplayerSendGate.decide(r, name: addressee.mac)
    let shown = OwnText.previewText(r)
    if d.actions.contains(.send), let t = d.previewToken {
      // Ciche ponowienie po wygasłym podglądzie: tylko ten sam tekst, który człowiek zatwierdził (także gdy
      // zatwierdził wersję zamaskowaną, a nowy podgląd wraca bez maski).
      if retriedExpired, let a = approvedExact, a != d.exactText {
        dropPreview()
        phase = .couldNotSend
        return []
      }
      exact = d.exactText
      approvedExact = d.exactText
      sending = true
      sentAt = now
      return [.send(token: t, confirm: nil, call: 0)]
    }
    if d.actions.contains(.reconfirm), let t = d.previewToken, let c = d.confirm {
      exact = d.exactText
      hits = shown?.hits ?? 1
      token = t
      confirm = c
      spans = MultiplayerPersonPane.maskedSpans(original: text, masked: d.exactText ?? "")
      if let a = approvedExact, a == d.exactText, retriedExpired {
        sending = true
        sentAt = now
        return [.send(token: t, confirm: c, call: 0)]
      }
      phase = .masked
      maskShownAt = now
      return []
    }
    if let s = shown, s.blocked {
      phase = .blocked
      exact = s.exact
      spans = MultiplayerPersonPane.maskedSpans(original: text, masked: s.exact)
      return []
    }
    if case let .refused(status, code) = r, status == 403 || code == "own-off" {
      reach = .ownOff
      phase = .editing
      return []
    }
    phase = .couldNotSend
    return []
  }

  /// Fokus szkicu. Widok zgłasza `true`, gdy szkic wraca do fokusu albo jego powierzchnia pojawia się na nowo (po
  /// rozmowie, która ją zasłoniła): maska jest wtedy pokazana na nowo i przerwa przed drugą zgodą liczy się od tej chwili.
  mutating func focus(_ on: Bool, now: Double) {
    if on, phase == .masked { maskShownAt = now }
    inView = on
  }

  /// Postać pokazana albo schowana. Pokazanie przy masce pokazuje ją na nowo: przerwa przed drugą zgodą liczy się od
  /// tej chwili.
  mutating func screen(_ on: Bool, now: Double) {
    if on, phase == .masked { maskShownAt = now }
    onScreen = on
  }

  /// `esc`: przy masce i silnym sekrecie wraca do pisania (tekst zostaje); w czasie podglądu go porzuca.
  mutating func escapeInPlace() -> Bool {
    switch phase {
    case .masked, .blocked, .couldNotSend:
      dropPreview()
      phase = .editing
      return true
    case .checking where !sending:
      phase = .editing
      return true
    default:
      return false
    }
  }
}

/// Kawałek promptu po `↵` (`OwnDraft.promptPieces`).
public struct OwnPromptPiece: Equatable, Sendable {
  public var text: String
  public var marked: Bool
  public init(text: String, marked: Bool) { self.text = text; self.marked = marked }
}

/// Efekty dla sterownika (trasy i schowek). `line` = lokalny numer linii w rozmowie.
public enum OwnDraftEffect: Equatable, Sendable {
  /// `call` = numer wywołania nadany przez `OwnDesk`; wynik wraca z tym samym numerem.
  case preview(to: String, sid: String, text: String, call: Int)
  case send(token: String, confirm: String?, call: Int)
  case cancel(line: Int, taskId: String)
  case readTask(line: Int, taskId: String)
  /// Jeden odczyt `outbox` po wysyłce o nieznanym wyniku: czy zadanie powstało.
  case findTask(line: Int)
  case readAgents(peerId: String)
  case copy(String)
}

// MARK: - linia w rozmowie

/// Linia po `↵`: `✓ mini › Deploy typed · 14:02`. Słowo zmienia się w miejscu z odczytów `outbox/{id}`.
public struct OwnLine: Equatable, Sendable {
  public enum Mark: String, Sendable { case check = "✓", dot = "●", cross = "✗", square = "■" }
  public enum Tone: Equatable, Sendable { case value, working, failed, muted }

  public var id: Int
  public var addressee: OwnAddressee
  public var taskId: String?
  public var mark: Mark
  public var tone: Tone
  public var word: String
  /// Koniec: odczyty ustają.
  public var final: Bool
  /// `esc` po `↵`: prośba o wycofanie czeka na numer zadania albo na zapis.
  public var cancelWanted: Bool
  var cancelSent = false
  /// Ostatnie wycofanie nie zostało zapisane (503 `not-saved`): ponowienie przy kolejnym odczycie albo `⌘R`.
  public internal(set) var cancelNotSaved = false
  var lastRead: Double = 0
  /// Ostatni znany stan zadania (z wysyłki albo odczytu): linia wraca do niego, gdy wycofanie zostało odrzucone.
  var lastTask: MultiplayerOutboxRow?

  public init(id: Int, addressee: OwnAddressee, taskId: String? = nil, mark: Mark = .check, tone: Tone = .value,
              word: String, final: Bool = false, cancelWanted: Bool = false) {
    self.id = id
    self.addressee = addressee
    self.taskId = taskId
    self.mark = mark
    self.tone = tone
    self.word = word
    self.final = final
    self.cancelWanted = cancelWanted
  }

  /// `mini › Deploy` (nazwy 600) i słowo w `tx2`.
  public var title: String { "\(addressee.mac) › \(addressee.agent)" }
  public var text: String { "\(mark.rawValue) \(title) \(word)" }

  public static let stopRequested = "stop requested…"
  static let terminal: Set<String> = ["answered", "declined", "expired", "failed", "canceled"]
  public static let notSent = "not sent"
  /// Wynik wysyłki nieznany: prompt mógł dojść, ponowienie wysłałoby go drugi raz.
  public static func mayHaveReached(_ mac: String) -> String { "may have reached \(mac)" }

  /// Słowo i znak ze stanu zadania.
  public static func describe(_ t: MultiplayerOutboxRow, cancelWanted: Bool, zone: TimeZone)
    -> (mark: Mark, tone: Tone, word: String, final: Bool)
  {
    let end = clock(t.endedAt ?? t.createdAt, zone)
    switch t.state {
    case "answered":
      return (.check, .value, "answer · \(clock(t.endedAt ?? t.at("Answer") ?? t.createdAt, zone))", true)
    case "canceled":
      // Przerwanie tury czeka na potwierdzenie tamtego Maca: usługa trzyma `canceled` ze stopem w toku, linia dalej
      // czyta zadanie (jak karta External). Koniec dopiero przy `interrupt-confirmed`, `interrupt-unconfirmed` albo
      // `queue-canceled`.
      if t.stop == "interrupt-requested" || t.stop == "cancel-requested" { return (.dot, .working, stopRequested, false) }
      if t.stop == "interrupt-confirmed" { return (.square, .value, "stopped · \(end)", true) }
      return (.square, .value, "canceled · \(end)", true)
    case "declined":
      // Tamten Mac zatrzymał turę u siebie: prompt był wpisany, więc nie „nothing was typed”.
      if t.side?.reason?.hasPrefix("Stopped by") == true { return (.square, .value, "ended there · \(end)", true) }
      return (.cross, .failed, "refused · nothing was typed", true)
    case "expired":
      return (.cross, .failed, "expired · \(end)", true)
    case "failed":
      switch t.side?.reason {
      case "own-off"?: return (.cross, .failed, "refused · nothing was typed", true)
      case "unreachable"?, "agent-unavailable"?: return (.cross, .failed, "expired · \(end)", true)
      // Poszło do terminala bez potwierdzenia: wynik nieznany, kropka przygaszona (jak `may have reached mini`).
      case "not-confirmed"?: return (.dot, .muted, "not confirmed · \(end)", true)
      default: return (.cross, .failed, "failed · \(end)", true)
      }
    default:
      break
    }
    if cancelWanted || t.stop == "cancel-requested" || t.stop == "interrupt-requested" || t.state == "canceling" {
      return (.dot, .working, stopRequested, false)
    }
    switch t.state {
    case "working": return (.check, .value, "typed · \(clock(t.createdAt, zone))", false)
    case "held": return (.check, .value, "queued", false)
    default: return (.check, .value, "sent · \(clock(t.createdAt, zone))", false)
    }
  }

  static func clock(_ ms: Double, _ zone: TimeZone) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: ms / 1000))
  }
}

// MARK: - szkic i linie razem

/// Szkic do agenta na innym Twoim Macu i linie po `↵`. Niezależny od szkiców Glauki na tym Macu: żadne zdarzenie
/// jednego nie zmienia drugiego.
public struct OwnDesk: Equatable, Sendable {
  /// Odczyt listy agentów co 10 s, gdy szkic stoi; stan zadania co 3 s, dopóki linia nie jest końcem.
  public static let agentsEveryMs: Double = 10_000
  public static let taskEveryMs: Double = 3_000
  /// Linia przestaje pytać o stan po tylu ms (prompt żyje najwyżej 10 minut).
  public static let taskWatchMs: Double = 15 * 60_000

  /// Wysyłka, od której człowiek odszedł `esc`, zanim usługa oddała numer zadania. Każda czeka na swój numer
  /// wywołania osobno: kilka takich wysyłek naraz (kolejne szkice) kończy się tyloma wycofaniami.
  struct Escaped: Equatable, Sendable {
    var line: Int
    var call: Int
    var draft: OwnDraft
  }

  public private(set) var draft: OwnDraft?
  public private(set) var lines: [OwnLine] = []
  var escaped: [Int: Escaped] = [:]
  /// Linie po wysyłce o nieznanym wyniku, które czekają na jeden odczyt `outbox`: czego w nim szukać.
  struct Lookup: Equatable, Sendable {
    var peerId: String
    /// Tekst, który wyszedł (z podglądu); lista `outbox` niesie jego początek (`quoteHead`).
    var exact: String
    var since: Double
  }
  var lookups: [Int: Lookup] = [:]
  /// Linia powstała z wysyłki o danym numerze wywołania (podgląd po prawej przechodzi z wysyłki na jej linię).
  public private(set) var callLines: [Int: Int] = [:]
  /// Zapas na zaokrąglenia zegara między chwilą wysyłki w aplikacji a `createdAt` zadania w usłudze.
  static let clockSlackMs: Double = 5_000
  var nextLine = 1
  var nextCall = 1
  var agentsReadAt: Double = -.infinity
  var lineStarted: [Int: Double] = [:]
  /// Fokus zgłoszony przez widok szkicu: szkic rozwinięty i wybrany na swojej powierzchni (nie wiersz pytania, nie
  /// szkic Glauki).
  var viewFocus = true
  /// Klawiaturę ma lista po prawej (jej okno jest kluczowe).
  var listFocus = false
  /// Fokus na szkicu: zgłosił go widok i lista po prawej nie ma klawiatury. Utrata klawiatury przez listę przywraca
  /// fokus zgłoszony ostatnio przez widok, nigdy stały. Nowy szkic go dziedziczy.
  var focused: Bool { viewFocus && !listFocus }
  /// Postać na ekranie (zgłasza ją widok); nowy szkic to dziedziczy.
  var onScreen = true
  public var zone: TimeZone = .current

  public init(zone: TimeZone = .current) { self.zone = zone }

  /// Nowy szkic (wybór adresata, `↵ send again`, `↵ send another`). Od razu czyta stan adresata.
  /// Szkic, którego wysyłka jest w drodze, zostaje do wyniku (inaczej wynik nie miałby gdzie wrócić, a zadanie
  /// powstałoby bez linii w rozmowie); `esc` go zdejmuje i zostawia linię czekającą na numer.
  public mutating func open(_ a: OwnAddressee, text: String = "", now: Double) -> [OwnDraftEffect] {
    if draft?.sending == true { return [] }
    let known = draft.flatMap { $0.addressee.peerId == a.peerId && $0.addressee.sid == a.sid ? $0.reach : nil }
    draft = OwnDraft(addressee: a, text: text, reach: known ?? .unknown)
    let f = focused
    draft?.inView = f
    draft?.onScreen = onScreen
    agentsReadAt = now
    return [.readAgents(peerId: a.peerId)]
  }

  /// `↵ pick` z listy po prawej. Ten sam adresat nic nie zmienia (wraca tylko fokus). Inny dostaje nowy szkic z tym
  /// samym tekstem: w pisaniu, bez podglądu, maski i tokenu, więc druga zgoda poprzedniego adresata nie przechodzi na
  /// nowego, a nic nie wychodzi przed jego własnym podglądem. Szkic z wysyłką w drodze zostaje (jak przy `open`).
  public mutating func pick(_ a: OwnAddressee, now: Double) -> [OwnDraftEffect] {
    if draft?.addressee == a { return [] }
    return open(a, text: draft?.text ?? "", now: now)
  }

  public mutating func type(_ t: String) { draft?.type(t) }

  public mutating func enter(isRepeat: Bool) -> [OwnDraftEffect] {
    guard var d = draft else { return [] }
    let fx = d.enter(isRepeat: isRepeat)
    draft = d
    return tag(fx)
  }

  public mutating func sendAsShown(now: Double, isRepeat: Bool) -> [OwnDraftEffect] {
    guard var d = draft else { return [] }
    let fx = d.sendAsShown(now: now, isRepeat: isRepeat)
    draft = d
    return tag(fx)
  }

  /// Każde wywołanie podglądu i wysyłki dostaje numer; szkic pamięta ostatni.
  private mutating func tag(_ fx: [OwnDraftEffect]) -> [OwnDraftEffect] {
    fx.map { e in
      switch e {
      case let .preview(to, sid, text, _):
        let n = nextCall; nextCall += 1; draft?.call = n
        return .preview(to: to, sid: sid, text: text, call: n)
      case let .send(token, confirm, _):
        let n = nextCall; nextCall += 1; draft?.call = n
        return .send(token: token, confirm: confirm, call: n)
      default:
        return e
      }
    }
  }

  /// Fokus klawiatury na szkicu (rozwinięty i wybrany) albo gdzie indziej (szkic Glauki, wiersz pytania); zgłasza
  /// go widok.
  public mutating func focus(_ on: Bool, now: Double) {
    viewFocus = on
    let f = focused
    draft?.focus(f, now: now)
  }

  /// Lista po prawej dostała albo straciła klawiaturę. Z nią szkic nie ma fokusu; bez niej ma taki, jaki zgłosił widok.
  public mutating func listFocus(_ on: Bool, now: Double) {
    listFocus = on
    let f = focused
    draft?.focus(f, now: now)
  }

  /// Postać pokazana albo schowana (widok zgłasza zmianę).
  public mutating func screen(_ on: Bool, now: Double) {
    onScreen = on
    draft?.screen(on, now: now)
  }

  /// Odpowiedź `own/preview`; odpowiedź na starsze wywołanie (inny tekst, inny szkic) nic nie zmienia.
  public mutating func previewed(_ r: MultiplayerCallResult, call: Int, now: Double) -> [OwnDraftEffect] {
    guard var d = draft, d.call == call else { return [] }
    let fx = d.previewed(r, now: now)
    draft = d
    return tag(fx)
  }

  /// Wynik `own/send`.
  public mutating func sent(_ r: MultiplayerCallResult, call: Int, now: Double) -> [OwnDraftEffect] {
    if let e = escaped[call] { return sentAfterEscape(r, e, now: now) }
    guard var d = draft, d.call == call, d.sending else { return [] }
    switch r {
    case let .ok(data):
      // 200 bez czytelnego zadania: usługa przyjęła prompt, ale linia nie ma numeru (jak wynik nieznany).
      guard let task = MultiplayerDecode.ownTask(data) else { return unknownOutcome(d) }
      let id = nextLine
      nextLine += 1
      var line = OwnLine(id: id, addressee: d.addressee, taskId: task.id, word: "")
      OwnDesk.apply(task, to: &line, now: now, zone: zone)
      lines.append(line)
      callLines[call] = id
      lineStarted[id] = now
      draft = nil
      return []
    case .refused(409, "preview-expired") where !d.retriedExpired:
      d.retriedExpired = true
      let fx = d.startPreview()
      draft = d
      return tag(fx)
    case .refused(403, "own-off"):
      d.sending = false
      d.reach = .ownOff
      d.phase = .editing
      d.dropPreview()
      draft = d
      return []
    default:
      break
    }
    if OwnDesk.unknown(r) { return unknownOutcome(d) }
    d.sending = false
    d.phase = .couldNotSend
    draft = d
    return []
  }

  /// Czy wynik `own/send` zostawia niewiadomą, czy prompt wyszedł: brak odpowiedzi albo limit czasu, 409 `in-progress`
  /// (ta sama wysyłka jest właśnie zapisywana), błąd usługi inny niż 503 `not-saved` (mógł paść po zapisie) i 200.
  /// Pozostałe odmowy są jednoznaczne: nic nie zostało zapisane.
  static func unknown(_ r: MultiplayerCallResult) -> Bool {
    switch r {
    case .failed, .ok, .refused(409, "in-progress"): return true
    case .refused(503, "not-saved"): return false
    case let .refused(status, _): return status >= 500
    }
  }

  /// Wysyłka o nieznanym wyniku: szkic się zamyka (bez `↵ try again`), w rozmowie zostaje linia `may have reached
  /// mini`, a jeden odczyt `outbox` szuka zadania.
  private mutating func unknownOutcome(_ d: OwnDraft) -> [OwnDraftEffect] {
    let id = nextLine
    nextLine += 1
    callLines[d.call] = id
    lines.append(OwnLine(id: id, addressee: d.addressee, mark: .dot, tone: .muted, word: OwnLine.mayHaveReached(d.addressee.mac)))
    lookups[id] = OwnDesk.lookup(d)
    draft = nil
    return [.findTask(line: id)]
  }

  private static func lookup(_ d: OwnDraft) -> Lookup {
    Lookup(peerId: d.addressee.peerId, exact: d.approvedExact ?? d.exact ?? d.text, since: d.sentAt)
  }

  /// Wynik jedynego odczytu `outbox` po wysyłce o nieznanym wyniku. Znalezione zadanie (prompt do tego Maca, ten sam
  /// tekst, nie starsze niż wysyłka, bez innej linii) zmienia linię w zwykły stan zadania; prośba o wycofanie idzie
  /// wtedy raz. Bez zadania albo bez odpowiedzi linia zostaje przy `may have reached mini` i nie pyta dalej.
  public mutating func found(_ r: Result<[MultiplayerOutboxRow], MultiplayerCallError>, line id: Int, now: Double) -> [OwnDraftEffect] {
    guard let look = lookups.removeValue(forKey: id), let i = index(id) else { return [] }
    let known = Set(lines.compactMap(\.taskId))
    if case let .success(rows) = r, let t = OwnDesk.match(rows, look, known: known) {
      lines[i].taskId = t.id
      lineStarted[id] = now
      OwnDesk.apply(t, to: &lines[i], now: now, zone: zone)
      if lines[i].cancelWanted, !lines[i].final {
        lines[i].cancelSent = true
        return [.cancel(line: id, taskId: t.id)]
      }
      return []
    }
    lines[i].final = true
    lines[i].cancelWanted = false
    return []
  }

  /// Najnowsze zadanie z listy, które pasuje do wysyłki o nieznanym wyniku.
  static func match(_ rows: [MultiplayerOutboxRow], _ l: Lookup, known: Set<String>) -> MultiplayerOutboxRow? {
    let text = Array(l.exact.utf16)
    return rows.filter { r in
      guard r.kind == "own-prompt", r.to.peerId == l.peerId, !known.contains(r.id), r.createdAt >= l.since - clockSlackMs,
            let h = r.quoteHead, !h.isEmpty else { return false }
      let head = Array(h.utf16)
      return head.count >= min(text.count, 160) && text.starts(with: head)
    }.max { $0.createdAt < $1.createdAt }
  }

  /// `esc` przed numerem zadania: z numerem przychodzi jedno wycofanie; przy wyniku nieznanym czeka na zadanie
  /// z odczytu `outbox`; po jednoznacznej odmowie linia mówi `not sent`, a szkic wraca (jeśli w międzyczasie nie
  /// otwarto innego). Wynik pasuje do swojej wysyłki po numerze wywołania.
  private mutating func sentAfterEscape(_ r: MultiplayerCallResult, _ e: Escaped, now: Double) -> [OwnDraftEffect] {
    escaped[e.call] = nil
    guard let i = index(e.line) else { return [] }
    if case let .ok(data) = r {
      if let task = MultiplayerDecode.ownTask(data) {
        lines[i].taskId = task.id
        lines[i].lastTask = task
        lines[i].cancelSent = true
        lineStarted[e.line] = now
        return [.cancel(line: e.line, taskId: task.id)]
      }
    }
    // Wynik nieznany: szkic nie wraca (drugi `↵` = drugi prompt); jeden odczyt `outbox` szuka zadania, a znalezione
    // dostaje jedno wycofanie.
    if OwnDesk.unknown(r) {
      lines[i].mark = .dot
      lines[i].tone = .muted
      lines[i].word = OwnLine.mayHaveReached(e.draft.addressee.mac)
      lookups[e.line] = OwnDesk.lookup(e.draft)
      return [.findTask(line: e.line)]
    }
    lines[i].mark = .cross
    lines[i].tone = .failed
    lines[i].word = OwnLine.notSent
    lines[i].final = true
    lines[i].cancelWanted = false
    if draft == nil {
      var d = e.draft
      d.sending = false
      d.phase = .editing
      d.dropPreview()
      d.inView = focused
      d.onScreen = onScreen
      if case .refused(403, "own-off") = r { d.reach = .ownOff }
      draft = d
    }
    return []
  }

  private func index(_ id: Int) -> Int? { lines.firstIndex { $0.id == id } }

  /// `esc`. Przy masce, sekrecie i nieudanej wysyłce wraca do pisania. Po `↵`, zanim usługa odda numer zadania, szkic
  /// znika, a w rozmowie zostaje linia `stop requested…`. W pisaniu szkic się zamyka. Powtórzenie przytrzymanego `esc`
  /// nic nie robi (inaczej drugi takt zamknąłby szkic, z którego pierwszy zdjął maskę).
  public mutating func escape(now: Double, isRepeat: Bool) -> [OwnDraftEffect] {
    guard !isRepeat, var d = draft else { return [] }
    if d.sending {
      let id = nextLine
      nextLine += 1
      lines.append(OwnLine(id: id, addressee: d.addressee, mark: .dot, tone: .working, word: OwnLine.stopRequested,
                           cancelWanted: true))
      escaped[d.call] = Escaped(line: id, call: d.call, draft: d)
      callLines[d.call] = id
      draft = nil
      return []
    }
    if d.escapeInPlace() { draft = d; return [] }
    draft = nil
    return []
  }

  /// Hamulec z podglądu po prawej, zanim usługa oddała numer zadania: ta sama droga co `esc` szkicu po `↵`. Wysyłka
  /// w drodze zostawia linię `stop requested…` i kończy się jednym wycofaniem, gdy numer przyjdzie. Podgląd w drodze
  /// (także ciche ponowienie po 409 `preview-expired`, po którym usługa nic nie zapisała) jest porzucany, a szkic wraca
  /// do pisania. Poza próbą wysyłki nic.
  public mutating func stopSending(now: Double) -> [OwnDraftEffect] {
    guard draft?.inFlight == true else { return [] }
    return escape(now: now, isRepeat: false)
  }

  /// Hamulec z podglądu po prawej dla linii z numerem zadania: jedno wycofanie (`outbox/{id}/cancel`); linia mówi
  /// `stop requested…` do wyniku. Drugi raz nic, dopóki poprzednie wycofanie czeka; po 503 `not-saved` ponownie.
  public mutating func stop(line id: Int) -> [OwnDraftEffect] {
    guard let i = index(id), !lines[i].final, !lines[i].cancelSent else { return [] }
    guard let tid = lines[i].taskId else {
      // Numeru jeszcze nie ma (wynik nieznany, odczyt `outbox` w drodze): wycofanie pójdzie ze znalezionym zadaniem.
      lines[i].cancelWanted = true
      return []
    }
    lines[i].cancelWanted = true
    lines[i].cancelSent = true
    lines[i].cancelNotSaved = false
    lines[i].mark = .dot
    lines[i].tone = .working
    lines[i].word = OwnLine.stopRequested
    return [.cancel(line: id, taskId: tid)]
  }

  public func copy() -> [OwnDraftEffect] {
    guard let d = draft else { return [] }
    return [.copy(d.text)]
  }

  /// Odczyt listy agentów adresata.
  public mutating func agents(_ r: Result<[OwnAgent], MultiplayerCallError>, peerId: String) {
    guard var d = draft, d.addressee.peerId == peerId else { return }
    d.reach = OwnReach.from(r, sid: d.addressee.sid, previous: d.reach)
    draft = d
  }

  /// Odczyt `outbox/{id}`.
  public mutating func task(_ r: Result<MultiplayerOutboxRow, MultiplayerCallError>, line id: Int, now: Double) -> [OwnDraftEffect] {
    guard let i = index(id), case let .success(t) = r, t.id == lines[i].taskId else { return [] }
    OwnDesk.apply(t, to: &lines[i], now: now, zone: zone)
    // Wycofanie, którego usługa nie zapisała (503 `not-saved`) albo które nie dostało odpowiedzi: ponowienie przy
    // kolejnym odczycie.
    if lines[i].cancelWanted, !lines[i].cancelSent, !lines[i].final {
      lines[i].cancelSent = true
      return [.cancel(line: id, taskId: t.id)]
    }
    return []
  }

  /// Wynik `outbox/{id}/cancel`: 200 → stan przyjdzie z odczytu; 409 `finished` → zwykły koniec; 503 `not-saved` i brak
  /// odpowiedzi → ponowienie przy następnym odczycie. Każda inna odmowa kończy prośbę: linia wraca do ostatniego znanego
  /// stanu zadania, bez obietnicy wycofania, i wycofanie nie idzie już ani razu.
  public mutating func canceled(_ r: MultiplayerCallResult, line id: Int) {
    guard let i = index(id) else { return }
    switch r {
    case .ok: lines[i].cancelNotSaved = false; return
    case .refused(409, "finished"): lines[i].cancelWanted = false
    case .refused(503, "not-saved"):
      lines[i].cancelSent = false
      lines[i].cancelNotSaved = true
    case .failed: lines[i].cancelSent = false
    case .refused:
      lines[i].cancelWanted = false
      lines[i].cancelNotSaved = false
      if let t = lines[i].lastTask { OwnDesk.describe(t, into: &lines[i], zone: zone) }
    }
  }

  private static func apply(_ t: MultiplayerOutboxRow, to line: inout OwnLine, now: Double, zone: TimeZone) {
    if t.stop != nil || OwnLine.terminal.contains(t.state) { line.cancelWanted = false }
    describe(t, into: &line, zone: zone)
    line.lastTask = t
    line.lastRead = now
  }

  private static func describe(_ t: MultiplayerOutboxRow, into line: inout OwnLine, zone: TimeZone) {
    let d = OwnLine.describe(t, cancelWanted: line.cancelWanted, zone: zone)
    line.mark = d.mark
    line.tone = d.tone
    line.word = d.word
    line.final = d.final
  }

  /// Zamknięcie powierzchni: linie, które się skończyły, znikają z rozmowy; otwarte i czekające na numer zadania
  /// zostają do końca.
  public mutating func dismissFinished() {
    let waiting = Set(escaped.values.map(\.line))
    lines.removeAll { $0.final && !waiting.contains($0.id) }
  }

  /// Multiplayer wyłączony: szkic i linie znikają, nic już nie jest odpytywane. Fokus i widoczność zgłoszone przez
  /// widok zostają (następny szkic je dziedziczy).
  public mutating func reset() {
    let (v, l, s) = (viewFocus, listFocus, onScreen)
    self = OwnDesk(zone: zone)
    viewFocus = v
    listFocus = l
    onScreen = s
  }

  /// Takt: odczyt listy adresata (co 10 s przy szkicu) i stanu otwartych linii (co 3 s).
  public mutating func tick(now: Double) -> [OwnDraftEffect] {
    var fx: [OwnDraftEffect] = []
    if let d = draft, now - agentsReadAt >= OwnDesk.agentsEveryMs {
      agentsReadAt = now
      fx.append(.readAgents(peerId: d.addressee.peerId))
    }
    for i in lines.indices where !lines[i].final {
      guard let tid = lines[i].taskId, now - lines[i].lastRead >= OwnDesk.taskEveryMs else { continue }
      if let s = lineStarted[lines[i].id], now - s > OwnDesk.taskWatchMs { lines[i].final = true; continue }
      lines[i].lastRead = now
      fx.append(.readTask(line: lines[i].id, taskId: tid))
    }
    return fx
  }
}

// MARK: - tekst z sieci

enum OwnText {
  /// Ten sam filtr co tekst od drugiej osoby (`MultiplayerPane.clean`: znaki sterujące, zmiana kierunku pisma,
  /// znaki zerowej szerokości, separatory linii, znaczniki), jedna linia, przycięte do `max` znaków.
  static func clean(_ s: String, _ max: Int) -> String {
    let out = MultiplayerPane.clean(s)
    return out.count <= max ? out : String(out.prefix(max - 1)) + "…"
  }

  /// `exact.text`, `masked.hits` i blokada z odpowiedzi `own/preview` (do podkreśleń).
  static func previewText(_ r: MultiplayerCallResult) -> (exact: String, hits: Int, blocked: Bool)? {
    guard case let .ok(d) = r, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let p = o["preview"] as? [String: Any], let e = (p["exact"] as? [String: Any])?["text"] as? String else { return nil }
    let hits = ((p["masked"] as? [String: Any])?["hits"] as? Int) ?? 0
    return (e, hits, p["blocked"] != nil || !(p["previewToken"] is String))
  }
}

// MARK: - sterownik

/// Wykonuje efekty szkicu na prawdziwym kliencie (`MultiplayerClient`), tymi samymi trasami co panel. Bez włączonego
/// Multiplayera (`isOn`) nic się nie otwiera i nic nie wychodzi. Wątek główny.
public final class OwnDraftDriver {
  public private(set) var desk: OwnDesk
  private let client: MultiplayerClient
  private let isOn: () -> Bool
  private let clock: () -> Double
  private let copy: (String) -> Void
  /// Wołane po każdej zmianie (widok).
  public var changed: () -> Void = {}

  public init(client: MultiplayerClient, isOn: @escaping () -> Bool, clock: @escaping () -> Double,
              zone: TimeZone = .current, copy: @escaping (String) -> Void = { _ in }) {
    self.client = client
    self.isOn = isOn
    self.clock = clock
    self.copy = copy
    self.desk = OwnDesk(zone: zone)
  }

  public func open(_ a: OwnAddressee, text: String = "") {
    guard isOn() else { return }
    run(desk.open(a, text: text, now: clock()))
  }

  /// `↵ pick` z listy po prawej (`OwnDesk.pick`).
  public func pick(_ a: OwnAddressee) {
    guard isOn() else { return }
    run(desk.pick(a, now: clock()))
  }

  public func type(_ t: String) { desk.type(t); changed() }
  public func enter(isRepeat: Bool) { guard isOn() else { return }; run(desk.enter(isRepeat: isRepeat)) }
  public func sendAsShown(isRepeat: Bool) { guard isOn() else { return }; run(desk.sendAsShown(now: clock(), isRepeat: isRepeat)) }
  public func escape(isRepeat: Bool) { run(desk.escape(now: clock(), isRepeat: isRepeat)) }

  /// Fokus klawiatury na szkicu albo gdzie indziej; zmiana tylko wtedy, gdy coś się zmieniło.
  public func focus(_ on: Bool) {
    let before = desk
    desk.focus(on, now: clock())
    if desk != before { changed() }
  }
  /// Lista po prawej dostała albo straciła klawiaturę; zmiana tylko wtedy, gdy coś się zmieniło.
  public func listFocus(_ on: Bool) {
    let before = desk
    desk.listFocus(on, now: clock())
    if desk != before { changed() }
  }
  /// Postać pokazana albo schowana; zmiana tylko wtedy, gdy coś się zmieniło.
  public func screen(_ on: Bool) {
    let before = desk
    desk.screen(on, now: clock())
    if desk != before { changed() }
  }
  public func copyText() { run(desk.copy()) }
  /// Hamulec z podglądu po prawej (`OwnDesk.stopSending`, `OwnDesk.stop(line:)`).
  public func stopSending() { guard isOn() else { return }; run(desk.stopSending(now: clock())) }
  public func stop(line id: Int) { guard isOn() else { return }; run(desk.stop(line: id)) }
  public func dismissFinished() { desk.dismissFinished(); changed() }

  /// Takt; przy wyłączonym Multiplayerze szkic i linie znikają (takt w aplikacji wtedy staje).
  public func tick() {
    guard isOn() else {
      if desk.draft != nil || !desk.lines.isEmpty { desk.reset(); changed() }
      return
    }
    run(desk.tick(now: clock()))
  }

  private func run(_ fx: [OwnDraftEffect]) {
    changed()
    for e in fx { perform(e) }
  }

  private func perform(_ e: OwnDraftEffect) {
    switch e {
    case let .preview(to, sid, text, call):
      client.preview(to: to, sid: sid, text: text) { [weak self] r in
        guard let self else { return }
        self.run(self.desk.previewed(r, call: call, now: self.clock()))
      }
    case let .send(token, confirm, call):
      client.send(previewToken: token, confirm: confirm) { [weak self] r in
        guard let self else { return }
        self.run(self.desk.sent(r, call: call, now: self.clock()))
      }
    case let .cancel(line, taskId):
      client.cancelOwn(id: taskId) { [weak self] r in
        self?.desk.canceled(r, line: line)
        self?.changed()
      }
    case let .readTask(line, taskId):
      client.ownTask(id: taskId) { [weak self] r in
        guard let self else { return }
        self.run(self.desk.task(r, line: line, now: self.clock()))
      }
    case let .findTask(line):
      client.outbox { [weak self] r in
        guard let self else { return }
        self.run(self.desk.found(r, line: line, now: self.clock()))
      }
    case let .readAgents(peerId):
      client.ownAgents(peerId: peerId) { [weak self] r in
        self?.desk.agents(r, peerId: peerId)
        self?.changed()
      }
    case let .copy(t):
      copy(t)
    }
  }
}
