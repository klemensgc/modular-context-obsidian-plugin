// Podgląd pracy agenta na innym Twoim Macu (prawa powierzchnia pod wcięciem) jako czysty model: wiersz tytułu z
// hamulcem, Twój prompt, kroki i tekst agenta z `outbox/{id}/live`, odpowiedź, odmowy i końce z `outbox/{id}`, stan
// adresata z `own/{peerId}/agents` oraz jedna linia klawiszy albo zdanie stanu. Bez AppKit i bez sieci: model oddaje
// efekty (odczyty, hamulec, schowek, szkic), wykonuje je `OwnLiveDriver` tym samym klientem co szkic i panel.
// Rysuje `Widget/RightSurfaceLiveView.swift` (aplikacja).
//
// Zasady, których pilnuje (testy w `OwnLiveTests`, model budowany z nagranego strumienia usługi):
//   · praca to ostatnie `liveRows` wierszy; krok narzędzia to jeden wiersz cięty w środku, a najechany wiersz
//     rozwija się w całości (okno wierszy dalej mieści się w `liveRows`); wysokość liczy dokładnie to, co rysowane;
//   · hamulec to sama ikona; jedno kliknięcie albo `⌘.` woła wycofanie raz, potem ikona jest nieczynna. Bez kontaktu
//     z tamtym Makiem (`reconnecting`) jest nieczynna od razu i niczego nie wysyła;
//   · słowo `stopped` pada wyłącznie przy `interrupt-confirmed`; do potwierdzenia jest `stop requested`;
//   · hamulec przed numerem zadania (wysyłka w drodze) nie ginie: idzie tą samą drogą co `esc` szkicu po `↵`
//     (`OwnDesk.stopSending`), czyli jedno wycofanie, gdy numer przyjdzie, a przy cichym ponowieniu po wygasłym
//     podglądzie przerwanie ponowienia (nic nie wychodzi); `esc` tej powierzchni tylko ją zamyka;
//   · odpowiedź nie powtarza Twojego promptu; `nothing was typed` stoi tylko tam, gdzie z usługi wynika, że prompt
//     nie trafił do terminala;
//   · tekst z sieci (kroki, tekst agenta, odpowiedź, powody) jest danymi: bez znaków sterujących i zmiany kierunku;
//   · bez legendy klawiszy (ustawienie „Show keyboard hints” wyłączone) każda akcja ma przycisk ze słowem (`buttons`:
//     Stop, Copy answer, Send another, Send again, Copy prompt, Close), a zdanie stanu jest pełnym zdaniem
//     (`plainStatus`); przyciski idą tą samą trasą co klawisze (`press`), więc Stop działa raz i bez kontaktu jest
//     nieczynny.
import CoreGraphics
import Foundation

// MARK: - odpowiedzi usługi

/// Zdarzenie `GET outbox/{id}/live`: `say`, `tool`, `tool-end`, `state`.
public struct OwnLiveEvent: Decodable, Equatable, Sendable {
  public var seq: Int
  public var kind: String
  public var text: String
  public var elapsedMs: Double
  public var ok: Bool?
  public var cut: Bool?

  public init(seq: Int, kind: String, text: String = "", elapsedMs: Double = 0, ok: Bool? = nil, cut: Bool? = nil) {
    self.seq = seq
    self.kind = kind
    self.text = text
    self.elapsedMs = elapsedMs
    self.ok = ok
    self.cut = cut
  }
}

/// `GET outbox/{id}/live?after=N`.
public struct OwnLiveRead: Decodable, Equatable, Sendable {
  public var events: [OwnLiveEvent]
  public var lastSeq: Int
  /// `connecting` | `on` | `reconnecting` | `limit` | `unavailable` | `stopped` | `ended`.
  public var live: String
  public var steps: Int
  public var lastContactAt: Double?

  public init(events: [OwnLiveEvent], lastSeq: Int, live: String, steps: Int = 0, lastContactAt: Double? = nil) {
    self.events = events
    self.lastSeq = lastSeq
    self.live = live
    self.steps = steps
    self.lastContactAt = lastContactAt
  }
}

/// `GET outbox/{id}` w całości: stan, drabina, powód końca, hamulec, cały prompt i cała odpowiedź.
public struct OwnLiveTask: Decodable, Equatable, Sendable {
  public struct Live: Decodable, Equatable, Sendable {
    public var state: String
    public var lastContactAt: Double?
  }
  public struct Answer: Decodable, Equatable, Sendable {
    public var text: String
    public var truncated: Bool
  }
  public var id: String
  public var kind: String
  public var state: String
  public var ladder: [MultiplayerOutboxRow.Step]
  public var side: MultiplayerOutboxRow.Side?
  public var stop: String?
  public var createdAt: Double
  public var endedAt: Double?
  public var live: Live?
  public var quote: String?
  public var answer: Answer?

  public init(id: String, kind: String = "own-prompt", state: String, ladder: [MultiplayerOutboxRow.Step] = [],
              side: MultiplayerOutboxRow.Side? = nil, stop: String? = nil, createdAt: Double, endedAt: Double? = nil,
              live: Live? = nil, quote: String? = nil, answer: Answer? = nil) {
    self.id = id
    self.kind = kind
    self.state = state
    self.ladder = ladder
    self.side = side
    self.stop = stop
    self.createdAt = createdAt
    self.endedAt = endedAt
    self.live = live
    self.quote = quote
    self.answer = answer
  }

  /// Chwila kroku drabiny (`Delivered`, `Answer`).
  public func at(_ label: String) -> Double? { ladder.first { $0.label == label }?.at ?? nil }
}

extension MultiplayerDecode {
  private struct LiveTaskBody: Decodable { var ok: Bool; var task: OwnLiveTask }

  public static func ownLiveTask(_ d: Data) throws -> OwnLiveTask { try JSONDecoder().decode(LiveTaskBody.self, from: d).task }
  public static func ownLive(_ d: Data) throws -> OwnLiveRead { try JSONDecoder().decode(OwnLiveRead.self, from: d) }
}

extension MultiplayerClient {
  /// Całe zadanie (`GET outbox/{id}`): prompt, odpowiedź, powód końca.
  public func ownLiveTask(id: String, _ done: @escaping (Result<OwnLiveTask, MultiplayerCallError>) -> Void) {
    guard Self.safeId(id) else { done(.failure(.badShape)); return }
    read("outbox/\(id)", MultiplayerDecode.ownLiveTask, done)
  }

  /// Kroki po `after` (`GET outbox/{id}/live`), bez czekania po stronie usługi: aplikacja pyta co sekundę.
  public func ownLive(id: String, after: Int, _ done: @escaping (Result<OwnLiveRead, MultiplayerCallError>) -> Void) {
    guard Self.safeId(id) else { done(.failure(.badShape)); return }
    read("outbox/\(id)/live?after=\(max(0, after))&wait=0", MultiplayerDecode.ownLive, done)
  }
}

// MARK: - wiersze

/// Barwa tekstu i znaku w podglądzie (wartości z `SurfaceTokens`, kolory rysuje aplikacja).
public enum OwnLiveTone: Equatable, Sendable { case text, value, muted, working, waiting, failed }

/// Wiersz treści podglądu: jeden albo kilka wierszy wizualnych (już zawiniętych), znak w kolumnie i wcięcie.
public struct OwnLiveRow: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Twój prompt: `›` w miedzi w kolumnie 0, tekst od kolumny znaku.
    case prompt
    /// Tekst agenta albo zdanie interfejsu: od kolumny znaku, bez znaku.
    case say
    /// Krok narzędzia: znak w kolumnie znaku, tekst o kolejną kolumnę dalej, jeden wiersz cięty w środku.
    case step
    /// Odpowiedź: `✓` w kolumnie 0, tekst od kolumny znaku.
    case answer
  }
  /// Numer zdarzenia (kroki i tekst agenta) albo stały numer ujemny (prompt, zdania, odpowiedź).
  public var id: Int
  public var kind: Kind
  public var sign: String?
  public var signTone: OwnLiveTone
  /// Znak pogrubiony (`?` przy zgodzie).
  public var signBold: Bool
  public var lines: [String]
  public var tone: OwnLiveTone
  /// Pełny tekst wiersza, gdy jest cięty (najechanie go rozwija).
  public var full: String?

  public init(id: Int, kind: Kind, sign: String? = nil, signTone: OwnLiveTone = .muted, signBold: Bool = false,
              lines: [String], tone: OwnLiveTone, full: String? = nil) {
    self.id = id
    self.kind = kind
    self.sign = sign
    self.signTone = signTone
    self.signBold = signBold
    self.lines = lines
    self.tone = tone
    self.full = full
  }
}

/// Hamulec w wierszu tytułu.
public enum OwnLiveStop: Equatable, Sendable {
  case none
  /// Czynny; podpis dla podpowiedzi i czytnika (`Cancel prompt`, `Stop turn`).
  case active(String)
  /// Nieczynny (`muted`): poproszono już albo nie ma kontaktu.
  case inactive(String)

  public var label: String? {
    switch self {
    case .none: return nil
    case let .active(l), let .inactive(l): return l
    }
  }
}

/// Wiersz tytułu: nazwy (już przycięte), tuż za nimi słowo stanu (i dalszy człon w `value`), przy prawej hamulec.
public struct OwnLiveTitle: Equatable, Sendable {
  public var mac: String
  public var agent: String
  public var word: String
  public var wordTone: OwnLiveTone
  public var rest: String?
  public var stop: OwnLiveStop
}

/// Cały ekran podglądu: tytuł, prompt, wiersze treści, linia klawiszy, wysokość.
public struct OwnLiveScreen: Equatable, Sendable {
  public var title: OwnLiveTitle
  /// Twój prompt (z `partGap` pod nim) albo nil.
  public var prompt: OwnLiveRow?
  public var rows: [OwnLiveRow]
  /// Nad oknem wierszy są wcześniejsze: góra zanika na `fadeHeight`.
  public var fade: Bool
  /// Kontakt zerwany: wiersze pracy w kryciu `staleAlpha`.
  public var stale: Bool
  public var keys: GlaukaKeyLine
  /// Odpowiedź dłuższa niż mieści powierzchnia: przewija się w środku od góry.
  public var scrolls: Bool
  public var height: CGFloat
  /// Zdanie dla czytnika ekranu (cały tytuł z podpisem hamulca).
  public var accessibility: String
  /// Bez legendy klawiszy: przyciski w miejscu linii klawiszy, nad nimi zdanie stanu (wiersze już zawinięte).
  public var buttons: [OwnLiveButton] = []
  public var plainStatus: [String] = []
  public var plainTone: OwnLiveTone = .value
  /// Wysokość i przewijanie w układzie z przyciskami.
  public var plainHeight: CGFloat = 0
  public var plainScrolls = false
}

/// Przycisk podglądu: słowo, klawisz tej samej trasy (`OwnLive.press`), rola i czy czynny.
public struct OwnLiveButton: Equatable, Sendable {
  public enum Role: Equatable, Sendable { case primary, secondary, quiet }
  public var title: String
  public var key: OwnLiveKey
  public var role: Role
  public var enabled: Bool

  public init(_ title: String, _ key: OwnLiveKey, _ role: Role, enabled: Bool = true) {
    self.title = title
    self.key = key
    self.role = role
    self.enabled = enabled
  }
}

// MARK: - podgląd

/// Skąd podgląd bierze zadanie: wysyłka w drodze (zanim usługa oddała numer) albo linia w rozmowie po lewej.
public enum OwnLiveSource: Equatable, Sendable {
  /// Szkic po `↵`: podgląd i wysyłka tej próby od wywołania `sinceCall`.
  case sending(sinceCall: Int)
  case line(Int)
}

/// Klawisz podglądu.
public enum OwnLiveKey: Equatable, Sendable { case escape, stop, copy, enter, retry }

/// Efekty dla sterownika.
public enum OwnLiveEffect: Equatable, Sendable {
  case readTask(String)
  case readLive(String, after: Int)
  case readAgents(String)
  /// Hamulec: przez `OwnDesk` (linia w rozmowie idzie tym samym torem).
  case stop
  case copy(String)
  /// Szkic po lewej z tym adresatem i tekstem (`↵ send again`, `↵ send another`); fokus przechodzi na lewo.
  case draft(OwnAddressee, text: String)
  case close
}

public struct OwnLive: Equatable, Sendable {
  /// Odczyty: kroki co sekundę, zadanie co 2 s, lista agentów co 10 s, dopóki podgląd stoi.
  public static let liveEveryMs: Double = 1_000
  public static let taskEveryMs: Double = 2_000
  public static let agentsEveryMs: Double = 10_000
  /// Prompt do własnego Maca żyje 10 minut (odliczanie przy `can’t take it yet`, rachunek `expired`).
  public static let ttlMs: Double = 10 * 60_000
  /// Rząd przycisków w układzie bez legendy klawiszy (mały przycisk okien).
  public static let buttonRow = CGFloat(ButtonTokens.heightSmall)

  public private(set) var source: OwnLiveSource
  public private(set) var addressee: OwnAddressee
  public private(set) var prompt: String
  public private(set) var taskId: String?
  public private(set) var task: OwnLiveTask?
  public private(set) var events: [OwnLiveEvent] = []
  public private(set) var after = 0
  public private(set) var live = "connecting"
  public private(set) var lastContactAt: Double?
  public private(set) var reach: OwnReach = .unknown
  /// Hamulec poproszony (kliknięcie albo linia w rozmowie czeka na wycofanie).
  public private(set) var stopAsked = false
  /// Wycofanie z kolejki nie zostało zapisane (503 `not-saved`).
  public private(set) var cancelNotSaved = false
  public private(set) var focused: Bool
  /// Rozwinięty wiersz (najechanie).
  public private(set) var hovered: Int?
  public var zone: TimeZone
  var taskReadAt: Double = -.infinity
  var liveReadAt: Double = -.infinity
  var agentsReadAt: Double = -.infinity

  public init(source: OwnLiveSource, addressee: OwnAddressee, prompt: String, taskId: String? = nil, focused: Bool = false,
              zone: TimeZone = .current) {
    self.source = source
    self.addressee = addressee
    self.prompt = prompt
    self.taskId = taskId
    self.focused = focused
    self.zone = zone
  }

  // MARK: zdarzenia

  /// Stan szkicu i linii po lewej. Zwraca false, gdy podgląd nie ma już czego pokazać (wysyłka odrzucona i szkic
  /// wrócił, linia bez zadania skończyła się).
  public mutating func sync(_ desk: OwnDesk) -> Bool {
    if case let .sending(since) = source {
      if let id = desk.callLines.filter({ $0.key >= since }).min(by: { $0.key < $1.key })?.value {
        source = .line(id)
      } else {
        guard let d = desk.draft, d.inFlight else { return false }
        prompt = d.exact ?? d.text
        stopAsked = false
        return true
      }
    }
    guard case let .line(id) = source, let l = desk.lines.first(where: { $0.id == id }) else {
      // Linia zniknęła z rozmowy (zamknięcie powierzchni): podgląd zostaje przy tym, co już wie.
      return taskId != nil
    }
    if l.taskId == nil, l.final { return false }
    if let t = l.taskId, t != taskId {
      taskId = t
      taskReadAt = -.infinity
      liveReadAt = -.infinity
    }
    stopAsked = l.cancelWanted && !l.final
    cancelNotSaved = l.cancelNotSaved
    return true
  }

  public mutating func task(_ r: Result<OwnLiveTask, MultiplayerCallError>) {
    guard case let .success(t) = r, t.id == taskId else { return }
    task = t
    if let q = t.quote { prompt = q }
    if let l = t.live {
      if events.isEmpty { live = l.state }
      if let c = l.lastContactAt { lastContactAt = max(lastContactAt ?? 0, c) }
    }
  }

  /// Odczyt kroków. Usługa po restarcie tamtej strony zaczyna od nowa (`lastSeq` mniejszy niż znany): wtedy podgląd
  /// zaczyna od zera.
  public mutating func live(_ r: Result<OwnLiveRead, MultiplayerCallError>) {
    guard case let .success(v) = r else { return }
    if v.lastSeq < after {
      events = []
      after = 0
      liveReadAt = -.infinity
      return
    }
    let fresh = v.events.filter { $0.seq > after }.sorted { $0.seq < $1.seq }
    events.append(contentsOf: fresh)
    after = max(after, v.lastSeq, fresh.last?.seq ?? 0)
    live = v.live
    if let c = v.lastContactAt { lastContactAt = max(lastContactAt ?? 0, c) }
  }

  public mutating func agents(_ r: Result<[OwnAgent], MultiplayerCallError>) {
    reach = OwnReach.from(r, sid: addressee.sid, previous: reach)
  }

  public mutating func focus(_ on: Bool) { focused = on }

  public mutating func hover(_ id: Int?) { hovered = id }

  /// Takt: odczyty, dopóki podgląd stoi. Po końcu zadania kroki i zadanie nie są już czytane; lista agentów tak
  /// (zdjęta rola zmienia linię klawiszy także po odpowiedzi).
  public mutating func tick(now: Double) -> [OwnLiveEffect] {
    var fx: [OwnLiveEffect] = []
    if let id = taskId {
      let ended = task.map { OwnLive.terminal.contains($0.state) && $0.stop.map(OwnLive.stopPending.contains) != true } ?? false
      if !ended || !OwnLive.liveDone.contains(live), now - liveReadAt >= OwnLive.liveEveryMs {
        liveReadAt = now
        fx.append(.readLive(id, after: after))
      }
      if !ended, now - taskReadAt >= OwnLive.taskEveryMs {
        taskReadAt = now
        fx.append(.readTask(id))
      }
    }
    if now - agentsReadAt >= OwnLive.agentsEveryMs, MultiplayerClient.safeId(addressee.peerId) {
      agentsReadAt = now
      fx.append(.readAgents(addressee.peerId))
    }
    return fx
  }

  static let terminal: Set<String> = ["answered", "declined", "expired", "failed", "canceled"]
  static let stopPending: Set<String> = ["interrupt-requested", "cancel-requested"]
  static let liveDone: Set<String> = ["ended", "stopped", "unavailable"]

  /// Klawisz albo klik. `⌘.` i klik w ikonę to ten sam hamulec.
  public mutating func press(_ k: OwnLiveKey, now: Double) -> [OwnLiveEffect] {
    let p = phase(now: now)
    switch k {
    case .escape:
      return [.close]
    case .stop:
      guard case .active = stopIcon(p) else { return [] }
      stopAsked = true
      return [.stop]
    case .retry:
      guard cancelNotSaved, case .open = p else { return [] }
      cancelNotSaved = false
      stopAsked = true
      return [.stop]
    case .copy:
      if case .answered = p, let a = task?.answer?.text { return [.copy(a)] }
      // Wynik nieznany: tekst do skopiowania jest, ale `↵` otwiera pusty szkic (nigdy ten sam prompt drugi raz).
      if p.sendsAgain || p == .notConfirmed { return [.copy(prompt)] }
      return []
    case .enter:
      if p.sendsAgain { return [.draft(addressee, text: prompt)] }
      if p.sendsAnother, !(p == .answered && reach == .ownOff) { return [.draft(addressee, text: "")] }
      return []
    }
  }

  // MARK: stan

  /// Faza podglądu z zadania, kroków, listy agentów i hamulca.
  public enum Phase: Equatable, Sendable {
    case open
    case answered
    /// Przerwanie potwierdzone przez tamten Mac.
    case stopped
    /// Przerwanie poproszone, bez potwierdzenia.
    case unconfirmed
    /// Wycofane, zanim cokolwiek wyszło.
    case queueCanceled
    /// Wycofane, choć wcześniejsza wysyłka mogła dojść; tamten Mac nie potwierdził.
    case maybeReached
    case canceled
    /// Tamten Mac zatrzymał turę u siebie (`declined`, powód od niego).
    case endedThere(String)
    /// Odmowa `own-off` (rola nienadana, przełącznik wyłączony, za stary czas wysyłki).
    case refused
    case expired(OwnLiveExpiry)
    /// `agent-unavailable` przed upływem 10 minut przy sesji obecnej na liście: nic nie wyszło do terminala.
    case notTyped
    /// `not-confirmed`: prompt poszedł do terminala, ale ani hook, ani jeden późniejszy odczyt transkryptu go nie
    /// pokazał. Mógł dojść; ponowienie wpisałoby go drugi raz, więc karta nie proponuje tego samego tekstu pod `↵`.
    case notConfirmed
    case failed(String)

    var sendsAgain: Bool {
      switch self {
      case .refused, .expired, .notTyped, .failed: return true
      default: return false
      }
    }

    var sendsAnother: Bool {
      switch self {
      case .answered, .stopped, .unconfirmed, .queueCanceled, .maybeReached, .canceled, .endedThere, .notConfirmed: return true
      default: return false
      }
    }
  }

  public enum OwnLiveExpiry: Equatable, Sendable {
    case notDelivered
    case silentAfter(Double)
    case sessionClosed
    case busy
  }

  public func phase(now: Double) -> Phase {
    guard let t = task else { return .open }
    switch t.state {
    case "answered": return .answered
    case "canceled":
      switch t.stop {
      case "interrupt-confirmed"?: return .stopped
      case "interrupt-unconfirmed"?: return .unconfirmed
      case "queue-canceled"?: return .queueCanceled
      case "cancel-unconfirmed"?: return .maybeReached
      case "interrupt-requested"?, "cancel-requested"?: return .open
      default: return .canceled
      }
    case "declined":
      let r = OwnLive.clean(t.side?.reason ?? "")
      return r.hasPrefix("Stopped by") ? .endedThere(r) : .refused
    case "expired":
      if let d = t.at("Delivered") { return .expired(.silentAfter(d)) }
      return .expired(.notDelivered)
    case "failed":
      switch t.side?.reason {
      case "own-off"?: return .refused
      case "unreachable"?:
        if let d = t.at("Delivered") { return .expired(.silentAfter(d)) }
        return .expired(.notDelivered)
      case "agent-unavailable"?:
        if reach == .closed { return .expired(.sessionClosed) }
        let end = t.endedAt ?? now
        if reach != .unknown, let d = t.at("Delivered"), end - d >= OwnLive.ttlMs { return .expired(.busy) }
        return .notTyped
      case "not-confirmed"?: return .notConfirmed
      case let r?: return .failed(OwnLive.clean(r))
      case nil: return .failed("error")
      }
    default:
      return .open
    }
  }

  /// Agent zaczął pracę nad tym promptem: od tej chwili hamulec przerywa turę.
  public var started: Bool {
    task?.state == "working" || events.contains { $0.kind != "state" || $0.text == "working" }
  }

  /// Wycofanie albo przerwanie czeka na potwierdzenie.
  var stopRequested: Bool {
    (stopAsked && !cancelNotSaved)
      || task.map { $0.state == "canceling" || ($0.stop.map(OwnLive.stopPending.contains) ?? false) } ?? false
  }

  /// Prompt doręczony, a agent nie może go jeszcze przyjąć (trwa tura, niepusty edytor): czekanie, nie błąd.
  var cantTake: Bool {
    guard let t = task, ["delivered", "seen", "allowed"].contains(t.state), !started else { return false }
    return reach == .working
  }

  func stopIcon(_ p: Phase) -> OwnLiveStop {
    guard p == .open else { return .none }
    let label = started ? "Stop turn" : "Cancel prompt"
    if stopRequested || live == "reconnecting" { return .inactive(label) }
    return .active(label)
  }

  // MARK: ekran

  /// Ekran przy szerokości `width` i chwili `now` (zegar, odliczanie, czas bez kontaktu).
  public func screen(width: CGFloat = SurfaceTokens.width, now: Double) -> OwnLiveScreen {
    let p = phase(now: now)
    let mac = addressee.mac
    let stop = stopIcon(p)
    let t0 = start(now)
    var word = OwnLive.clock(now - t0)
    var tone: OwnLiveTone = .value
    var rest: String?
    var showPrompt = true
    var body: [OwnLiveRow] = []
    var keys = GlaukaKeyLine([.init("esc", "")])
    var stale = false
    let end = task?.endedAt ?? now
    typealias K = GlaukaSurface.Key

    switch p {
    case .open:
      body = work(width: width, pending: reach == .pending && started)
      if live == "reconnecting" {
        word = "not live · " + OwnLive.clock(now - (lastContactAt ?? t0))
        tone = .waiting
        stale = true
      } else if reach == .pending, started {
        word = "needs approval"
        tone = .waiting
        showPrompt = false
      } else if cantTake {
        word = "can’t take it yet"
        body = OwnLive.paragraphs(["its terminal is busy or has unsent text", "your prompt is typed in when it is free, or expires in 10 minutes"],
                                  tones: [.text, .value], width: width)
      }
      keys = openKeys(now: now, width: width)
    case .answered:
      word = "done · " + OwnLive.clock(end - t0)
      showPrompt = false
      body = lastSteps(1, mark: nil, width: width) + answerRows(width: width)
      keys = reach == .ownOff
        ? GlaukaKeyLine([K("⌘C", "copy answer"), K("esc", "")], [K("", "prompts are off there", tone: .muted)])
        : GlaukaKeyLine([K("⌘C", "copy answer"), K("↵", "send another"), K("esc", "")])
    case .stopped:
      word = "stopped · " + OwnLive.clock(end - t0)
      showPrompt = false
      body = interrupted(width: width) + [note(-20, "the turn was interrupted on \(mac)", .text, width),
                                          note(-21, "what it already did stays done", .value, width)]
      keys = another
    case .unconfirmed:
      word = "canceled · " + OwnLive.time(end, zone)
      showPrompt = false
      body = interrupted(width: width) + [note(-20, "\(mac) did not confirm the turn stopped", .waiting, width)]
      keys = another
    case let .endedThere(reason):
      word = "ended there · " + OwnLive.time(end, zone)
      showPrompt = false
      body = interrupted(width: width) + [note(-20, reason, .value, width), note(-21, "what it already did stays done", .value, width)]
      keys = another
    case .queueCanceled:
      word = "canceled · " + OwnLive.time(end, zone)
      body = [note(-20, "nothing was typed on \(mac)", .text, width)]
      keys = another
    case .maybeReached:
      word = "canceled · " + OwnLive.time(end, zone)
      body = [note(-20, "may have reached \(mac)", .text, width), note(-21, "not confirmed there", .value, width)]
      keys = another
    case .canceled:
      word = "canceled · " + OwnLive.time(end, zone)
      keys = another
    case .refused:
      word = "isn’t taking prompts"
      tone = .failed
      body = [note(-20, "nothing was typed on \(mac)", .text, width),
              OwnLiveRow(id: -21, kind: .say, lines: RightSurface.helpWrap(mac, chars: OwnLive.chars(width: width, col: 1)),
                         tone: .value)]
      keys = again
    case let .expired(e):
      word = "expired"
      tone = .failed
      rest = " · " + OwnLive.time(end, zone)
      switch e {
      case .notDelivered:
        body = [note(-20, "not delivered within 10 min", .text, width), note(-21, "nothing was typed on \(mac)", .value, width)]
      case let .silentAfter(d):
        body = [note(-20, "no answer from \(mac) for 10 min", .text, width),
                note(-21, "it was delivered at \(OwnLive.time(d, zone))", .value, width)]
      case .sessionClosed:
        body = [note(-20, "its session was closed", .text, width), note(-21, "nothing was typed on \(mac)", .value, width)]
      case .busy:
        body = [note(-20, "its agent stayed busy for 10 min", .text, width), note(-21, "nothing was typed on \(mac)", .value, width)]
      }
      keys = again
    case .notTyped:
      word = "failed"
      tone = .failed
      body = [note(-20, "nothing was typed on \(mac)", .text, width), note(-21, "its agent could not take it", .value, width)]
      keys = again
    case .notConfirmed:
      word = "not confirmed"
      tone = .waiting
      showPrompt = false
      body = [note(-20, "may have reached \(mac)", .text, width), note(-21, "it did not confirm it was typed", .value, width),
              note(-22, "check there before sending again", .value, width)]
      keys = GlaukaKeyLine([.init("↵", "send another"), .init("⌘C", "copy prompt"), .init("esc", "")])
    case let .failed(reason):
      word = "failed"
      tone = .failed
      body = [note(-20, "refused by \(mac) · \(reason)", .text, width)]
      keys = again
    }

    let promptRow = showPrompt ? promptRow(width: width) : nil
    let names = titleNames(word: word + (rest ?? ""), stop: stop != .none, width: width)
    let title = OwnLiveTitle(mac: names.mac, agent: names.agent, word: word, wordTone: tone, rest: rest, stop: stop)
    // Okno wierszy pracy: ostatnie `liveRows` wierszy wizualnych; rozwinięty (najechany) wiersz liczy się w całości.
    var shown = body
    var fade = false
    if p == .open || p == .stopped || p == .unconfirmed {
      let fit = OwnLive.window(body, rows: SurfaceTokens.liveRows)
      fade = fit.count < body.count
      shown = fit
    }
    let lines = CGFloat(shown.reduce(0) { $0 + $1.lines.count } + (promptRow?.lines.count ?? 0))
    var h = SurfaceTokens.titleTop + SurfaceTokens.rowHeight + SurfaceTokens.titleGap + lines * SurfaceTokens.bodyLeading
      + SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight + SurfaceTokens.padBottom
    if promptRow != nil { h += SurfaceTokens.partGap }
    let scrolls = h > SurfaceTokens.maxHeight
    let speech = [title.mac + " › " + title.agent, word + (rest ?? ""), stop.label].compactMap { $0 }.joined(separator: ", ")
    // Układ bez legendy klawiszy: zdanie stanu (zawinięte) i rząd przycisków w miejscu linii klawiszy.
    let status = plainStatus(p, now: now)
    let statusLines = status.map { OwnLive.wrap($0.text, OwnLive.chars(width: width, col: 0)) } ?? []
    var plain = h - SurfaceTokens.keyLineHeight + OwnLive.buttonRow
    if !statusLines.isEmpty { plain += CGFloat(statusLines.count) * SurfaceTokens.bodyLeading + SurfaceTokens.keyLineTop }
    return OwnLiveScreen(title: title, prompt: promptRow, rows: shown, fade: fade, stale: stale,
                         keys: SurfaceYield.keyLine(keys, width: width), scrolls: scrolls,
                         height: min(h, SurfaceTokens.maxHeight), accessibility: speech,
                         buttons: buttons(p, stop: stop), plainStatus: statusLines, plainTone: status?.tone ?? .value,
                         plainHeight: min(plain, SurfaceTokens.maxHeight), plainScrolls: plain > SurfaceTokens.maxHeight)
  }

  /// Przyciski fazy. Każdy idzie trasą klawisza (`press`): Stop jest nieczynny po prośbie i bez kontaktu, Copy answer
  /// bez odpowiedzi, Send another nie stoi, gdy tamten Mac zdjął rolę.
  func buttons(_ p: Phase, stop: OwnLiveStop) -> [OwnLiveButton] {
    var b: [OwnLiveButton] = []
    switch p {
    case .open:
      if cancelNotSaved {
        b.append(OwnLiveButton("Stop again", .retry, .primary))
      } else {
        switch stop {
        case .active: b.append(OwnLiveButton("Stop", .stop, .secondary))
        case .inactive: b.append(OwnLiveButton("Stop", .stop, .secondary, enabled: false))
        case .none: break
        }
      }
    case .answered:
      b.append(OwnLiveButton("Copy answer", .copy, .primary, enabled: task?.answer.map { !$0.text.isEmpty } ?? false))
      if reach != .ownOff { b.append(OwnLiveButton("Send another", .enter, .secondary)) }
    case .stopped, .unconfirmed, .endedThere, .queueCanceled, .maybeReached, .canceled:
      b.append(OwnLiveButton("Send another", .enter, .primary))
    case .refused, .expired, .notTyped, .failed:
      b.append(OwnLiveButton("Send again", .enter, .primary))
      b.append(OwnLiveButton("Copy prompt", .copy, .secondary))
    case .notConfirmed:
      b.append(OwnLiveButton("Send another", .enter, .primary))
      b.append(OwnLiveButton("Copy prompt", .copy, .secondary))
    }
    b.append(OwnLiveButton("Close", .escape, .quiet))
    return b
  }

  /// Zdanie stanu w układzie z przyciskami: to samo, co mówi linia klawiszy, pełnym zdaniem i bez skrótów.
  func plainStatus(_ p: Phase, now: Double) -> (text: String, tone: OwnLiveTone)? {
    let mac = addressee.mac
    if p == .answered { return reach == .ownOff ? ("Prompts from this Mac are off there now.", .muted) : nil }
    guard p == .open else { return nil }
    if cancelNotSaved { return ("The stop wasn’t saved, so the prompt is still queued.", .failed) }
    if stopRequested { return ("Stop requested. Waiting for \(mac) to confirm.", .value) }
    if live == "reconnecting" { return ("Lost contact with \(mac) for now. The turn keeps going there.", .waiting) }
    if reach == .pending, started { return ("Waiting for an answer on \(mac) or on your phone.", .waiting) }
    if reach == .ownOff, started { return ("Prompts are off there now, so this turn is being stopped.", .value) }
    if cantTake {
      let deadline = (task?.at("Delivered") ?? start(now)) + OwnLive.ttlMs
      return ("It is typed in when its terminal is free. Time left: " + OwnLive.clock(max(0, deadline - now)) + ".", .value)
    }
    switch live {
    case "limit": return ("Steps are no longer shown. The answer still comes back.", .value)
    case "unavailable": return ("Steps can’t be shown. The answer still comes back.", .value)
    case "stopped": return ("\(mac) stopped sharing the steps.", .value)
    case "connecting": return ("Connecting to \(mac)…", .value)
    default: return nil
    }
  }

  private var another: GlaukaKeyLine { GlaukaKeyLine([.init("↵", "send another"), .init("esc", "")]) }
  private var again: GlaukaKeyLine {
    GlaukaKeyLine([.init("↵", "send again"), .init("⌘C", "copy prompt"), .init("esc", "")])
  }

  /// Linia u dołu w czasie pracy: jedno zdanie stanu (część główna i poboczna) albo `esc`.
  private func openKeys(now: Double, width: CGFloat) -> GlaukaKeyLine {
    typealias K = GlaukaSurface.Key
    let mac = addressee.mac
    if cancelNotSaved {
      return GlaukaKeyLine([K("", "not saved · still queued", tone: .failed), K("⌘R", "retry"), K("esc", "")])
    }
    if stopRequested {
      return GlaukaKeyLine([K("", "stop requested")], [K("", "waiting for \(mac) to confirm", tone: .muted)])
    }
    if live == "reconnecting" {
      return GlaukaKeyLine([K("", "reconnecting", tone: .waiting)], [K("", "the turn keeps going", tone: .muted)])
    }
    if reach == .pending, started {
      // Jedyne zdanie z nazwą: nazwa Maca jest cięta na końcu, zdanie zostaje całe.
      let fixed = "answer on  or on your phone".count
      let room = Int(((width - 2 * SurfaceTokens.padSide) / SurfaceTokens.keyCharWidth).rounded(.down)) - fixed
      return GlaukaKeyLine([K("", "answer on \(SurfaceYield.cut(mac, to: max(1, room))) or on your phone", tone: .waiting)])
    }
    if reach == .ownOff, started {
      return GlaukaKeyLine([K("", "prompts are off there now")], [K("", "stopping this turn…", tone: .muted)])
    }
    if cantTake {
      let deadline = (task?.at("Delivered") ?? start(now)) + OwnLive.ttlMs
      return GlaukaKeyLine([K("esc", "")], [K("", OwnLive.clock(max(0, deadline - now)) + " left")])
    }
    switch live {
    case "limit":
      return GlaukaKeyLine([K("", "view limit reached")], [K("", "the answer still comes back", tone: .muted)])
    case "unavailable":
      return GlaukaKeyLine([K("", "not live")], [K("", "the answer still comes back", tone: .muted)])
    case "stopped":
      return GlaukaKeyLine([K("", "\(mac) stopped sharing the steps")])
    case "connecting":
      return GlaukaKeyLine([K("", "connecting")])
    default:
      return GlaukaKeyLine([K("esc", "")])
    }
  }

  /// Początek liczenia zegara: doręczenie (tam zaczyna się praca), inaczej utworzenie zadania; bez zadania `now`.
  private func start(_ now: Double) -> Double { task.flatMap { $0.at("Delivered") ?? $0.createdAt } ?? now }

  // MARK: wiersze treści

  /// Ile znaków 12 pt mieści się od kolumny `col` (0, 1 = kolumna znaku, 2 = wcięcie kroku).
  static func chars(width: CGFloat, col: Int) -> Int {
    let signChars = Int((SurfaceTokens.signColumn / SurfaceTokens.charWidth).rounded(.up))
    return max(1, SurfaceYield.bodyChars(width: width) - col * signChars)
  }

  private func promptRow(width: CGFloat) -> OwnLiveRow? {
    let t = OwnLive.clean(prompt)
    guard !t.isEmpty else { return nil }
    let n = OwnLive.chars(width: width, col: 1)
    var lines = OwnLive.wrap(t, n)
    if lines.count > 2 { lines = [lines[0], SurfaceYield.cut(lines[1] + " " + lines[2], to: n)] }
    return OwnLiveRow(id: -1, kind: .prompt, sign: "›", signTone: .working, signBold: true, lines: lines, tone: .value)
  }

  /// Zdanie interfejsu w jednym wierszu od kolumny znaku (nazwa Maca jest cięta na końcu).
  private func note(_ id: Int, _ text: String, _ tone: OwnLiveTone, _ width: CGFloat) -> OwnLiveRow {
    OwnLiveRow(id: id, kind: .say, lines: [SurfaceYield.cut(text, to: OwnLive.chars(width: width, col: 1))], tone: tone)
  }

  static func paragraphs(_ texts: [String], tones: [OwnLiveTone], width: CGFloat) -> [OwnLiveRow] {
    texts.enumerated().map { i, t in
      OwnLiveRow(id: -30 - i, kind: .say, lines: wrap(t, chars(width: width, col: 1)), tone: tones[i])
    }
  }

  /// Kroki i tekst agenta z nagranego strumienia. Krok bez końca jest w toku (`●`); przy zgodzie ostatni taki krok
  /// dostaje `?`; `mark` zastępuje znak ostatniego kroku w toku (`■` po przerwaniu).
  private func rows(pending: Bool, mark: String?, width: CGFloat) -> [OwnLiveRow] {
    var out: [OwnLiveRow] = []
    var openStep: Int?
    for e in events {
      switch e.kind {
      case "say":
        let text = OwnLive.paragraphs(e.text)
        guard !text.isEmpty else { continue }
        let n = OwnLive.chars(width: width, col: 1)
        let lines = text.flatMap { OwnLive.wrap($0, n) }
        out.append(OwnLiveRow(id: e.seq, kind: .say, lines: lines, tone: .text))
      case "tool":
        let text = OwnLive.clean(e.text)
        let n = OwnLive.chars(width: width, col: 2)
        let cut = OwnLive.cutMiddle(text, to: n)
        let lines = hovered == e.seq && cut != text ? OwnLive.wrap(text, n) : [cut]
        out.append(OwnLiveRow(id: e.seq, kind: .step, sign: "●", signTone: .working, lines: lines, tone: .value,
                              full: cut != text ? text : nil))
        openStep = out.count - 1
      case "tool-end":
        guard let i = openStep else { continue }
        if e.ok == false {
          out[i].sign = "✗"; out[i].signTone = .failed; out[i].tone = .text
        } else {
          out[i].sign = "✓"; out[i].signTone = .muted; out[i].tone = .muted
        }
        openStep = nil
      default:
        continue
      }
    }
    if let i = openStep {
      if let m = mark {
        out[i].sign = m; out[i].signTone = .muted; out[i].tone = .muted
      } else if pending {
        out[i].sign = "?"; out[i].signTone = .waiting; out[i].signBold = true; out[i].tone = .text
      }
    }
    return out
  }

  private func work(width: CGFloat, pending: Bool) -> [OwnLiveRow] { rows(pending: pending, mark: nil, width: width) }

  /// Po przerwaniu: ostatni tekst agenta i ostatni krok (ze znakiem `■`, gdy był w toku).
  private func interrupted(width: CGFloat) -> [OwnLiveRow] {
    let all = rows(pending: false, mark: "■", width: width)
    var keep: [OwnLiveRow] = []
    if let s = all.last(where: { $0.kind == .say }) { keep.append(s) }
    if let st = all.last(where: { $0.kind == .step }) { keep.append(st) }
    return keep.sorted { $0.id < $1.id }
  }

  /// Ostatnie `n` zakończone kroki (nad odpowiedzią).
  private func lastSteps(_ n: Int, mark: String?, width: CGFloat) -> [OwnLiveRow] {
    Array(rows(pending: false, mark: mark, width: width).filter { $0.kind == .step && $0.sign == "✓" }.suffix(n))
  }

  /// Odpowiedź: `✓` i akapity w całości (przewija się od góry, gdy jest dłuższa niż powierzchnia).
  private func answerRows(width: CGFloat) -> [OwnLiveRow] {
    guard let a = task?.answer?.text else { return [] }
    let text = OwnLive.paragraphs(a)
    guard !text.isEmpty else { return [] }
    let n = OwnLive.chars(width: width, col: 1)
    return [OwnLiveRow(id: -40, kind: .answer, sign: "✓", signTone: .value, lines: text.flatMap { OwnLive.wrap($0, n) },
                       tone: .text)]
  }

  /// Ostatnie wiersze, które mieszczą się w `rows` wierszach wizualnych (wiersz, który się nie mieści, odpada cały).
  static func window(_ rows: [OwnLiveRow], rows cap: Int) -> [OwnLiveRow] {
    var used = 0
    var out: [OwnLiveRow] = []
    for r in rows.reversed() {
      if used + r.lines.count > cap {
        if out.isEmpty { out.append(OwnLiveRow(id: r.id, kind: r.kind, sign: r.sign, signTone: r.signTone, signBold: r.signBold,
                                               lines: Array(r.lines.suffix(cap)), tone: r.tone, full: r.full)) }
        break
      }
      used += r.lines.count
      out.append(r)
    }
    return out.reversed()
  }

  /// Nazwy w wierszu tytułu: słowo stanu i hamulec zostają; najpierw ustępuje nazwa Maca (do 6 znaków), potem agenta.
  private func titleNames(word: String, stop: Bool, width: CGFloat) -> (mac: String, agent: String) {
    let brake = stop ? SurfaceTokens.stopIcon + SurfaceTokens.dotToName : 0
    let room = Int(((width - 2 * SurfaceTokens.padSide - brake) / SurfaceTokens.charWidth).rounded(.down)) - word.count - 1
    return SurfaceYield.names(mac: addressee.mac, agent: addressee.agent, room: room)
  }

  // MARK: tekst

  /// Tekst z sieci jako dane, w jednej linii.
  static func clean(_ s: String) -> String { MultiplayerPane.clean(s).trimmingCharacters(in: .whitespaces) }

  /// Akapity tekstu z sieci (podział na liniach), każdy oczyszczony; puste odpadają.
  static func paragraphs(_ s: String) -> [String] {
    s.components(separatedBy: .newlines).map(clean).filter { !$0.isEmpty }
  }

  /// Zawijanie po słowach do `n` znaków; słowo dłuższe niż wiersz jest dzielone twardo.
  public static func wrap(_ s: String, _ n: Int) -> [String] {
    guard n > 0 else { return [s] }
    var lines: [String] = []
    var cur = ""
    for w in s.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
      var word = w
      while word.count > n {
        if !cur.isEmpty { lines.append(cur); cur = "" }
        lines.append(String(word.prefix(n)))
        word = String(word.dropFirst(n))
      }
      if cur.isEmpty { cur = word } else if cur.count + 1 + word.count <= n { cur += " " + word } else {
        lines.append(cur)
        cur = word
      }
    }
    if !cur.isEmpty || lines.isEmpty { lines.append(cur) }
    return lines
  }

  /// Cięcie w środku do `n` znaków (z wielokropkiem): widać początek polecenia i jego koniec.
  public static func cutMiddle(_ s: String, to n: Int) -> String {
    guard s.count > n else { return s }
    guard n > 2 else { return SurfaceYield.cut(s, to: n) }
    let head = (n - 1 + 1) / 2, tail = n - 1 - head
    return String(s.prefix(head)) + SurfaceYield.ellipsis + String(s.suffix(tail))
  }

  /// Zegar `m:ss` (od godziny `h:mm:ss`).
  public static func clock(_ ms: Double) -> String {
    let s = max(0, Int(ms / 1000))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
  }

  /// Godzina `HH:mm` w strefie aplikacji.
  public static func time(_ ms: Double, _ zone: TimeZone) -> String { OwnLine.clock(ms, zone) }

  // MARK: klawisze okna

  /// Trasa klawiszy podglądu: `esc`, `⌘.`, `⌘C`, `↵`, `⌘R`. `↵` i `esc` działają raz (powtórzenie przytrzymanego
  /// klawisza nic nie robi), z innymi modyfikatorami żaden klawisz nie jest podglądu.
  public static func route(keyCode: UInt16, flags: RightKeyFlags, isRepeat: Bool) -> OwnLiveKeyRoute {
    let mods = flags.intersection([.command, .option, .control, .shift])
    let k: OwnLiveKey
    switch (keyCode, mods) {
    case (53, []): k = .escape
    case (36, []), (76, []): k = .enter
    case (47, [.command]): k = .stop
    case (8, [.command]): k = .copy
    case (15, [.command]): k = .retry
    default: return .pass
    }
    if isRepeat { return .swallow }
    return .key(k)
  }

  /// Klik w pozycję linii klawiszy.
  public static func click(_ k: GlaukaSurface.Key) -> OwnLiveKey? {
    switch k.key {
    case "esc": return .escape
    case "↵": return .enter
    case "⌘C": return .copy
    case "⌘R": return .retry
    default: return nil
    }
  }
}

/// Co okno podglądu robi ze zdarzeniem klawisza.
public enum OwnLiveKeyRoute: Equatable, Sendable {
  case pass
  case swallow
  case key(OwnLiveKey)
}

// MARK: - sterownik

/// Wykonuje efekty podglądu na prawdziwym kliencie (`MultiplayerClient`), tymi samymi trasami co szkic; hamulec
/// i nowy szkic idą przez `OwnDraftDriver`, więc linia w rozmowie po lewej idzie tym samym torem. Bez włączonego
/// Multiplayera (`isOn`) nic się nie otwiera i nic nie jest odpytywane. Wątek główny.
public final class OwnLiveDriver {
  public private(set) var live: OwnLive?
  private let client: MultiplayerClient
  private weak var own: OwnDraftDriver?
  private let isOn: () -> Bool
  private let clock: () -> Double
  private let copy: (String) -> Void
  private let zone: TimeZone
  /// Wołane po każdej zmianie (widok, położenie okna).
  public var changed: () -> Void = {}
  /// Nowy szkic po lewej dostał fokus (`↵ send another`, `↵ send again`) albo podgląd zamknięto przy szkicu.
  public var left: () -> Void = {}
  /// Podgląd wysyłki w drodze zamknięty `esc`: ta sama wysyłka (także jej ciche ponowienie) go nie otwiera.
  private var dismissed = false

  public init(client: MultiplayerClient, own: OwnDraftDriver, isOn: @escaping () -> Bool, clock: @escaping () -> Double,
              zone: TimeZone = .current, copy: @escaping (String) -> Void = { _ in }) {
    self.client = client
    self.own = own
    self.isOn = isOn
    self.clock = clock
    self.zone = zone
    self.copy = copy
  }

  /// Podgląd linii z rozmowy (klik w linię), z fokusem albo bez.
  public func show(line id: Int, focus: Bool) {
    guard isOn(), let desk = own?.desk, let l = desk.lines.first(where: { $0.id == id }) else { return }
    var v = OwnLive(source: .line(id), addressee: l.addressee, prompt: "", taskId: l.taskId, focused: focus, zone: zone)
    guard v.sync(desk) else { return }
    live = v
    run(live?.tick(now: clock()) ?? [])
  }

  /// Zmiana szkicu i linii po lewej. Wysyłka po `↵` otwiera podgląd tej próby (bez fokusu: to gest człowieka, nie
  /// przyjście czegoś z sieci); nowy szkic do innego adresata go zamyka (po prawej stoi wtedy lista).
  public func desk(_ d: OwnDesk) {
    guard isOn() else { if live != nil { live = nil; changed() }; return }
    if dismissed, d.draft?.inFlight != true { dismissed = false }
    if let dr = d.draft, dr.sending, !dismissed {
      // Ta sama próba (także ciche ponowienie po wygasłym podglądzie) zostaje przy swoim podglądzie.
      var tracking = false
      if case let .sending(since)? = live?.source { tracking = since <= dr.call }
      if !tracking {
        live = OwnLive(source: .sending(sinceCall: dr.call), addressee: dr.addressee, prompt: dr.exact ?? dr.text,
                       focused: false, zone: zone)
      }
    } else if let dr = d.draft, let v = live, dr.addressee != v.addressee, dr.phase == .editing {
      live = nil
      changed()
      return
    }
    guard var v = live else { return }
    let before = v
    guard v.sync(d) else {
      live = nil
      changed()
      return
    }
    let fx = v.tick(now: clock())
    live = v
    if v != before || !fx.isEmpty { run(fx) }
  }

  public func tick() {
    guard isOn() else { if live != nil { live = nil; changed() }; return }
    guard var v = live else { return }
    let fx = v.tick(now: clock())
    live = v
    // Zegar, odliczanie i czas bez kontaktu zmieniają się co sekundę.
    run(fx)
  }

  public func focus(_ on: Bool) {
    guard live?.focused != on, live != nil else { return }
    live?.focus(on)
    changed()
  }

  public func hover(_ id: Int?) {
    guard live != nil, live?.hovered != id else { return }
    live?.hover(id)
    changed()
  }

  public func press(_ k: OwnLiveKey) {
    guard var v = live else { return }
    let fx = v.press(k, now: clock())
    live = v
    run(fx)
  }

  public func close() {
    guard live != nil else { return }
    live = nil
    changed()
  }

  private func run(_ fx: [OwnLiveEffect]) {
    changed()
    for e in fx { perform(e) }
  }

  private func perform(_ e: OwnLiveEffect) {
    switch e {
    case let .readTask(id):
      client.ownLiveTask(id: id) { [weak self] r in
        guard let self, self.live?.taskId == id else { return }
        self.live?.task(r)
        self.changed()
      }
    case let .readLive(id, after):
      client.ownLive(id: id, after: after) { [weak self] r in
        guard let self, self.live?.taskId == id, self.live?.after == after else { return }
        self.live?.live(r)
        self.changed()
      }
    case let .readAgents(peerId):
      client.ownAgents(peerId: peerId) { [weak self] r in
        guard let self, self.live?.addressee.peerId == peerId else { return }
        self.live?.agents(r)
        self.changed()
      }
    case .stop:
      guard let v = live else { return }
      switch v.source {
      case .sending:
        own?.stopSending()
        // Próba przerwana przed zapisem (ciche ponowienie): szkic wraca do pisania po lewej i bierze klawiaturę.
        if let d = own?.desk.draft, !d.inFlight {
          if live != nil { live = nil; changed() }
          left()
        }
      case let .line(id): own?.stop(line: id)
      }
    case let .copy(t):
      copy(t)
    case let .draft(a, text):
      live?.focus(false)
      changed()
      own?.open(a, text: text)
      left()
    case .close:
      if case .sending? = live?.source { dismissed = true }
      let draft = own?.desk.draft != nil
      live = nil
      changed()
      if draft { left() }
    }
  }
}

// MARK: - co stoi po prawej

/// Prawa powierzchnia pokazuje jedną rzecz naraz: listę agentów, podgląd pracy, kartę sterowania albo kartę pytania
/// od osoby.
public enum RightContent: Equatable, Sendable {
  case none, list, live, control, question
  /// Szkic do agenta na innym Macu, gdy postać Glauki jest wyłączona (z postacią rysuje go lewa powierzchnia).
  case draft

  /// Karta pytania od osoby (otwarta klikiem w głowę osoby albo w powiadomienie) wygrywa: otwarcie innej rzeczy po
  /// prawej ją zamyka. Potem lista otwarta wprost (menu, strzałka przy adresacie, `⇥`); potem karta sterowania (Mac
  /// docelowy), potem podgląd; potem lista przy szkicu do innego Maca. Szkic do adresata podglądu (`↵ send another`)
  /// zostawia podgląd po prawej. `draft` = szkic stoi po prawej (postać Glauki wyłączona, szkic istnieje i jego
  /// wysyłka nie jest w drodze): wygrywa z podglądem i listą przy szkicu, bo to tam człowiek pisze; po wysyłce wraca
  /// podgląd.
  public static func pick(list: RightSurface, live: OwnLive?, control: Bool = false, question: Bool = false,
                          draft: Bool = false) -> RightContent {
    if question { return .question }
    if list.opened, list.current != nil { return .list }
    if control { return .control }
    if draft { return .draft }
    if live != nil { return .live }
    if list.visible, list.current != nil { return .list }
    return .none
  }
}
