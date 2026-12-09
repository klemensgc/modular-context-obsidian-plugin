// Agent Gallery, pakiet 2A (projekt §5 „Jak doradca odpowiada”, kontrakt §2 `/advisor/ask`): pytanie do aktywnego
// doradcy i jego opinia w dymku przy sowie. Doradca tylko radzi: nie ma adresata, listy agentów ani „Send”.
// Do agenta prowadzi wyłącznie „Draft this with Glauka” → istniejąca droga `/api/glauka/draft` z polem `advice`,
// karta pod wcięciem, wysyłka po kliknięciu człowieka.
import Foundation

public struct GlaukaAdvice: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case idle
    case thinking(advisorId: String, name: String, since: Double)
    case shown(AdvisorOpinion)
    case failed(advisorId: String, name: String, sentence: String)
  }

  public static let defaultQuestion = "What do you think about what I'm working on?"
  public static let askPill = "Ask about what I'm working on"

  public private(set) var phase: Phase = .idle
  /// Szlif 11: pytanie padło z Look (linia czekania „Looking… · <doradca>” zamiast „Thinking…”).
  public private(set) var fromLook = false
  public init() {}

  /// Linia czekania w dymku: z Look „Looking… · <doradca>”, inaczej „Thinking…”.
  public func waitingLine(now: Double) -> String {
    guard case let .thinking(_, name, since) = phase else { return "" }
    return fromLook ? GlaukaLookHint.waiting(advisor: name) : Self.thinkingLine(since: since, now: now)
  }

  public var opinion: AdvisorOpinion? { if case let .shown(o) = phase { return o }; return nil }
  public var isThinking: Bool { if case .thinking = phase { return true }; return false }

  /// Ciało `/api/glauka/advisor/ask`. Puste pytanie = domyślne. Temat „auto”, chyba że pytanie padło z Look.
  /// Celowo bez `to`, `agentId` i listy agentów.
  public static func askBody(advisorId: String, message: String, spoken: Bool, lang: String? = nil,
                             look: GlaukaLookPayload? = nil) -> [String: Any] {
    let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
    var o: [String: Any] = ["advisorId": advisorId, "message": m.isEmpty ? defaultQuestion : String(m.prefix(2000)),
                            "spoken": spoken]
    if let lang { o["lang"] = lang }
    if let look { o["subject"] = ["kind": "look", "look": look.json] } else { o["subject"] = ["kind": "auto"] }
    return o
  }

  /// Numer bieżącego pytania: wynik innego (zamkniętego albo wcześniejszego) pytania nie zmienia karty.
  public private(set) var question = 0

  /// Start pytania; `false` = już czeka na poprzednie (jedno naraz, jak w usłudze). Numer pytania: `question`.
  public mutating func ask(advisorId: String, name: String, now: Double, fromLook: Bool = false) -> Bool {
    if isThinking { return false }
    self.fromLook = fromLook
    question += 1
    phase = .thinking(advisorId: advisorId, name: name, since: now)
    return true
  }

  /// Opinia przychodzi tylko na kartę, która na nią czeka; zamknięta karta nie wraca.
  public mutating func answered(_ o: AdvisorOpinion) {
    if isThinking { phase = .shown(o) }
  }
  /// Opinia pytania `question`; false = karta zamknięta albo czeka na inne pytanie (wynik pominięty, bez mowy).
  @discardableResult
  public mutating func answered(_ o: AdvisorOpinion, question q: Int) -> Bool {
    guard isThinking, q == question else { return false }
    phase = .shown(o)
    return true
  }
  public mutating func failed(_ f: GalleryFailure) {
    if case let .thinking(id, name, _) = phase { phase = .failed(advisorId: id, name: name, sentence: f.sentence) }
  }
  /// Błąd pytania `question`: tylko na karcie tego pytania.
  public mutating func failed(_ f: GalleryFailure, question q: Int) {
    guard q == question else { return }
    failed(f)
  }
  /// Zamknięcie karty unieważnia pytanie w drodze.
  public mutating func dismiss() {
    if isThinking { question += 1 }
    phase = .idle
  }

  /// „Thinking…” pod nagłówkiem doradcy; po 8 s dopowiedzenie, że czyta kontekst.
  public static func thinkingLine(since: Double, now: Double) -> String {
    now - since > 8 ? "Thinking… reading your files takes a moment." : "Thinking…"
  }

  /// Wiadomość dla Glauki przy „Draft this with Glauka” — materiał w opinii, Glauka pisze prompt Twoim stylem.
  public static func draftMessage(_ o: AdvisorOpinion) -> String {
    "Write a prompt from \(o.name)'s advice."
  }
}

extension GlaukaDraftClient {
  /// Szkic z opinii doradcy: ta sama trasa co zwykły szkic, pole `advice` (kontrakt §2 „Zmiana w /draft”).
  public static func adviceDraftBody(opinionId: String, message: String, conversationId: String? = nil) -> [String: Any] {
    var o = draftBody(message: message, conversationId: conversationId)
    o["advice"] = ["opinionId": opinionId]
    return o
  }
}
