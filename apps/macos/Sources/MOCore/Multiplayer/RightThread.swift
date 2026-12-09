// Wątek rozmowy z jedną osobą w powierzchni People pod wcięciem jako dane: odczyt `GET thread/{peerId}` (jeden odczyt
// na cały wątek, z pełnymi tekstami obu stron), rozkład na dymki, separatory dni i linie stanu, lista własnych sesji
// dla „Give to my agent”. Czysta logika bez AppKit; rysunek: `RightSurfacePeopleView` (aplikacja), sterowanie:
// `RightPeopleDriver`.
//
// Zasady, których pilnuje (testy w `RightThreadTests`):
//   · stan pod moją wiadomością bierze się wyłącznie ze stanu wiersza, który przyszedł przez sieć (`queued`,
//     `delivered`, `seen`, `working`, odpowiedź, odmowa…); szkicowanie po drugiej stronie niczego nie wysyła, więc
//     wątek nie ma stanu „pisze” ani żadnego słowa dla stanu, którego nie zna (nieznany stan = brak linii);
//   · gdy moja ostatnia wiadomość czeka, bo ostatnia próba nie dosięgła Maca drugiej osoby (`waiting-for-peer`), pod
//     „Sending…” stoi jedno zdanie przyczyny tymi samymi słowami co w Settings; bez nowych stanów przez sieć;
//   · znaczek „written with their agent” stoi wyłącznie przy odpowiedzi z `answer.viaAgent == true`;
//   · tekst drugiej strony (pytanie, odpowiedź, linia odmowy, nazwa) to dane: bez znaków sterujących i zmiany kierunku
//     pisma, pokazany w całości (zawijany), nic z niego nie jest wykonywane;
//   · „Give to my agent” niczego nie wybiera samo: lista sesji przychodzi z `outbox/sessions`, a tekst trafia do sesji
//     dopiero po kliknięciu jej wiersza (`POST outbox/{id}/give`, wklejka bez Entera); linia pod dymkiem mówi, że nic
//     nie wysłano.
import Foundation

/// `GET /api/multiplayer/thread/{peerId}`: rozmowa z jedną parą, od najstarszej do najnowszej.
public struct MPThread: Decodable, Equatable, Sendable {
  public struct Answer: Decodable, Equatable, Sendable {
    public var text: String
    public var truncated: Bool
    public var masked: Int?
    /// Chwila odpowiedzi (nil = nieznana).
    public var at: Double?
    /// Odpowiedź wysłano, gdy dla tej wiadomości istniał gotowy szkic agenta (starsza usługa: brak pola).
    public var viaAgent: Bool?
    public init(text: String, truncated: Bool = false, masked: Int? = 0, at: Double?, viaAgent: Bool? = false) {
      self.text = text; self.truncated = truncated; self.masked = masked; self.at = at; self.viaAgent = viaAgent
    }
  }

  public struct Item: Decodable, Equatable, Sendable {
    public var id: String
    /// `out` = moja wiadomość, `in` = ich.
    public var dir: String
    public var kind: String
    public var quote: String
    /// `out`: utworzenie, `in`: doręczenie (ms).
    public var at: Double
    public var state: String
    public var ladder: [MultiplayerOutboxRow.Step]?
    public var declineText: String?
    /// Tylko otwarta przychodząca: czas do wygaśnięcia w chwili odczytu.
    public var remainingMs: Double?
    public var answer: Answer?
    public init(id: String, dir: String, kind: String = "ask-person", quote: String, at: Double, state: String,
                ladder: [MultiplayerOutboxRow.Step]? = nil, declineText: String? = nil, remainingMs: Double? = nil,
                answer: Answer? = nil) {
      self.id = id; self.dir = dir; self.kind = kind; self.quote = quote; self.at = at; self.state = state
      self.ladder = ladder; self.declineText = declineText; self.remainingMs = remainingMs; self.answer = answer
    }
    public var mine: Bool { dir == "out" }
  }

  public var peerId: String
  public var displayName: String?
  public var items: [Item]
  /// Są starsze wymiany niż pokazane.
  public var more: Bool
  public init(peerId: String, displayName: String?, items: [Item], more: Bool = false) {
    self.peerId = peerId; self.displayName = displayName; self.items = items; self.more = more
  }
}

extension MultiplayerDecode {
  public static func thread(_ d: Data) throws -> MPThread { try JSONDecoder().decode(MPThread.self, from: d) }
}

/// Wiersz wątku do rysunku (stały `id` na potrzeby listy).
public struct RightThreadRow: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Separator dnia („Today”, „Yesterday”, „3 Dec”).
    case day(String)
    /// Dymek: mój po prawej, ich po lewej.
    case bubble(mine: Bool, text: String)
    /// Linia pod dymkiem (stan, godzina, znaczek), po stronie dymka.
    case meta(mine: Bool, text: String, tone: MPTone)
    /// Otwarta przychodząca wiadomość: czas do wygaśnięcia i przycisk, który otwiera kartę wiadomości.
    case reply(taskId: String, button: String, expires: String)
    /// Pod odpowiedzią drugiej strony: „Give to my agent” (lista własnych sesji) i „Copy”.
    case tools(taskId: String, answer: String)
    /// Po wpisaniu odpowiedzi do własnej sesji: jedna linia, że nic nie wysłano.
    case given(String)
  }
  public var id: String
  public var kind: Kind
  public init(id: String, kind: Kind) { self.id = id; self.kind = kind }
}

/// Tarcza w nagłówku wątku: kto to jest (te same dane co karta wiadomości), widoczne po kliknięciu.
public struct RightThreadIdentity: Equatable, Sendable {
  public var login: String
  public var words: String?
  public static let verified = "Verified by Tailscale"
}

/// Lista „Give to my agent”: sesje tego Maca, które przyjmują prompt (nil = czyta się), wybór w drodze i zdanie po
/// odmowie usługi.
public struct RightThreadGive: Equatable, Sendable {
  public var taskId: String
  public var sessions: [MPOwnSession]?
  public var busy: String?
  public var failed: String?
  public init(taskId: String, sessions: [MPOwnSession]? = nil, busy: String? = nil, failed: String? = nil) {
    self.taskId = taskId; self.sessions = sessions; self.busy = busy; self.failed = failed
  }
}

/// Wątek do rysunku.
public struct RightThreadView: Equatable, Sendable {
  public var peerId: String
  public var name: String
  public var metal: String
  public var identity: RightThreadIdentity?
  public var identityOpen: Bool
  /// nil = pierwszy odczyt jeszcze w drodze.
  public var rows: [RightThreadRow]?
  public var more: Bool
  /// Pierwszy odczyt się nie udał.
  public var failed: Bool
  public var give: RightThreadGive?
}

public enum RightThread {
  // MARK: słowa (tylko stany, które przychodzą przez sieć)

  public static let sending = "Sending…"
  public static let delivered = "Delivered ✓✓"
  public static let seen = "Seen"
  public static let working = "Working"
  public static let declined = "Declined"
  public static let expired = "Expired"
  public static let failed = "Didn’t arrive"
  public static let canceled = "Canceled"
  public static let canceling = "Canceling…"
  public static let viaAgent = "written with their agent"
  public static let reply = "Reply"
  public static let open = "Open"
  public static let give = "Give to my agent"
  public static let copy = "Copy"
  public static let olderInSettings = "Older messages are in Settings."
  public static let loading = "Loading the conversation…"
  public static let unreachable = "The conversation didn’t load. It tries again in a moment."
  public static let noSessions = "No session on this Mac takes a prompt right now."
  public static let pickSession = "Pick the session that gets the text. Nothing is sent."
  public static let readingSessions = "Checking your sessions…"
  /// Przyczyna pod „Sending…”, gdy ostatnia próba nie dosięgła ich Maca (te same słowa co w Settings).
  public static let notReached = "Their Mac can’t be reached over Tailscale yet."

  public static func placeholder(_ name: String) -> String { "Message \(name)…" }
  public static func given(_ session: String) -> String { "In \(session)’s prompt · not sent" }

  /// Słowo stanu pod moją wiadomością bez odpowiedzi; nil = brak linii (odpowiedź jest dymkiem, a stanu, którego
  /// aplikacja nie zna, nie zgaduje).
  public static func outWord(_ state: String) -> String? {
    switch state {
    case "queued", "waiting-for-peer", "held": return sending
    case "delivered": return delivered
    case "seen": return seen
    case "allowed", "working": return working
    case "canceling": return canceling
    case "declined": return declined
    case "expired": return expired
    case "failed": return failed
    case "canceled": return canceled
    default: return nil
    }
  }

  /// Słowo pod ich wiadomością, gdy nie czeka już na mnie i nie ma mojej odpowiedzi; nil = brak linii.
  public static func inWord(_ state: String) -> String? {
    switch state {
    case "allowed", "working", "answer-ready": return working
    case "declined": return declined
    case "expired": return expired
    case "failed": return failed
    case "canceled": return canceled
    default: return nil
    }
  }

  /// Stany, które przy mojej ostatniej wiadomości mówią, co dzieje się teraz (przy starszych linii nie ma).
  static let transient: Set<String> = ["queued", "waiting-for-peer", "held", "delivered", "seen", "allowed", "working", "canceling"]
  static let openIn: Set<String> = ["received", "answering"]

  // MARK: rozkład

  /// Wiersze wątku: separatory dni, dymki obu stron, linie stanu i przyciski. `readAt` = chwila odczytu (odliczanie
  /// otwartych przychodzących), `given` = linie po wpisaniu odpowiedzi do własnej sesji (zadanie → nazwa sesji).
  public static func rows(_ t: MPThread, now: Double, readAt: Double, zone: TimeZone, given: [String: String] = [:]) -> [RightThreadRow] {
    var out: [RightThreadRow] = []
    var lastDay: String?
    func day(_ at: Double, _ key: String) {
      let d = dayLabel(at, now: now, zone: zone)
      if d != lastDay { out.append(RightThreadRow(id: "day:\(key)", kind: .day(d))); lastDay = d }
    }
    let lastOut = t.items.last { $0.mine }?.id
    let lastAnswer = t.items.last { $0.mine && $0.state == "answered" && $0.answer != nil }?.id
    for it in t.items {
      day(it.at, it.id)
      let quote = MultiplayerQuestionPane.cleanMultiline(it.quote)
      out.append(RightThreadRow(id: "q:\(it.id)", kind: .bubble(mine: it.mine, text: quote)))
      let line = it.declineText.map { MultiplayerPane.clean($0).trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
      if it.mine {
        if it.state == "answered", let a = it.answer {
          if let at = a.at { day(at, "a:\(it.id)") }
          out.append(RightThreadRow(id: "a:\(it.id)", kind: .bubble(mine: false, text: MultiplayerPersonPane.answerText(a.text))))
          var meta = a.at.map { clock($0, zone: zone) } ?? ""
          if a.viaAgent == true { meta += meta.isEmpty ? viaAgent : " · \(viaAgent)" }
          if a.truncated { meta += meta.isEmpty ? "shortened" : " · shortened" }
          if !meta.isEmpty { out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: false, text: meta, tone: .dim))) }
          if it.id == lastAnswer {
            out.append(RightThreadRow(id: "t:\(it.id)", kind: .tools(taskId: it.id, answer: MultiplayerPersonPane.answerText(a.text))))
            if let s = given[it.id] { out.append(RightThreadRow(id: "g:\(it.id)", kind: .given(Self.given(s)))) }
          }
        } else if it.state == "declined", let line {
          out.append(RightThreadRow(id: "d:\(it.id)", kind: .bubble(mine: false, text: line)))
          out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: false, text: declined, tone: .dim)))
        } else if let w = outWord(it.state), !transient.contains(it.state) || it.id == lastOut {
          out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: true, text: w, tone: .dim)))
          if it.state == "waiting-for-peer" {
            out.append(RightThreadRow(id: "w:\(it.id)", kind: .meta(mine: true, text: notReached, tone: .amber)))
          }
        }
      } else {
        if openIn.contains(it.state) {
          let left = max(0, (it.remainingMs ?? 0) - max(0, now - readAt))
          out.append(RightThreadRow(id: "r:\(it.id)", kind: .reply(taskId: it.id, button: it.kind == "ask-agent" ? open : reply,
                                                                    expires: expires(left))))
        } else if it.state == "answered", let a = it.answer {
          if let at = a.at { day(at, "a:\(it.id)") }
          out.append(RightThreadRow(id: "a:\(it.id)", kind: .bubble(mine: true, text: MultiplayerPersonPane.answerText(a.text))))
          if let at = a.at { out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: true, text: clock(at, zone: zone), tone: .dim))) }
        } else if it.state == "declined", let line {
          out.append(RightThreadRow(id: "d:\(it.id)", kind: .bubble(mine: true, text: line)))
          out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: true, text: declined, tone: .dim)))
        } else if let w = inWord(it.state) {
          out.append(RightThreadRow(id: "m:\(it.id)", kind: .meta(mine: false, text: w, tone: .dim)))
        }
      }
    }
    return out
  }

  /// „Expires in M:SS”.
  public static func expires(_ ms: Double) -> String {
    let s = Int((max(0, ms) / 1000).rounded(.down))
    return "Expires in \(s / 60):" + String(format: "%02d", s % 60)
  }

  /// Godzina „HH:mm” w strefie Maca.
  public static func clock(_ at: Double, zone: TimeZone) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: at / 1000))
  }

  /// Separator dnia: „Today”, „Yesterday”, inaczej „3 Dec” (z rokiem, gdy inny niż teraz).
  public static func dayLabel(_ at: Double, now: Double, zone: TimeZone) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    let a = Date(timeIntervalSince1970: at / 1000), n = Date(timeIntervalSince1970: now / 1000)
    if cal.isDate(a, inSameDayAs: n) { return "Today" }
    if let y = cal.date(byAdding: .day, value: -1, to: n), cal.isDate(a, inSameDayAs: y) { return "Yesterday" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = cal.component(.year, from: a) == cal.component(.year, from: n) ? "d MMM" : "d MMM yyyy"
    return f.string(from: a)
  }

  /// Zdanie po odmowie `outbox/{id}/give` (nic nie wpisano).
  public static func giveRefusal(_ code: String?) -> String {
    switch code {
    case "busy": return "That session is busy. Pick another one."
    case "terminal-app": return "That session’s terminal can’t take text from here."
    case "codex": return "A Codex session can’t take text from here."
    case "not-own-session": return "That session works for someone else."
    case "unknown-session": return "That session is gone. Pick another one."
    case "no-answer": return "There is no answer to give yet."
    default: return "That didn’t go through. Nothing was typed."
    }
  }
}
