// Zgoda słowem w rozmowie z Glauką (WP-GLAUKA-ROZMOWA §6.4, G17). Gdy ostatnia odpowiedź ma DOKŁADNIE jedną sugestię
// `run:"confirm"` (wysłanie, odpowiedź agentowi, zatrzymanie), przyszła ≤ 2 min temu w tym samym wątku, a następna
// wypowiedź (głos albo tekst) po normalizacji jest CAŁĄ frazą z listy zgody — klient nie wykonuje od razu, tylko
// pokazuje odliczanie 3 s z `confirmText` i „Cancel”; po 3 s wykonuje. Fraza odmowy porzuca sugestię. Słowa
// wypełniacze („ok”, „okay”, „jasne”, „yeah”) NIE są zgodą: w pętli nasłuchu łatwo je usłyszeć z pokoju albo
// z halucynacji rozpoznawania. Lista identyczna ze stałą `CONFIRM_WORDS` strony modułu (test porównuje z tabelą §6.4).
// Czyste funkcje, bez AppKit.
import Foundation

public enum GlaukaConfirm {
  /// Frazy zgody (§6.4) — dosłownie, w tej kolejności.
  public static let confirmWords = ["tak", "tak wyślij", "wyślij", "dawaj", "yes", "send", "send it", "do it"]
  /// Frazy odmowy (§6.4).
  public static let denyWords = ["nie", "anuluj", "no", "cancel", "stop"]
  /// Odliczanie przed wykonaniem po zgodzie słowem.
  public static let countdownMs: Double = 3000
  /// Zgoda słowem dotyczy odpowiedzi nie starszej niż 2 min.
  public static let windowMs: Double = 120_000
  /// Plan wygasł (demon odpowiedział 409 `expired`).
  public static let expiredSentence = "That plan expired — ask again."

  public enum Verdict: Equatable, Sendable {
    case confirm
    case deny
    case none
  }

  /// Małe litery, bez interpunkcji (także „…”, cudzysłowów i myślników), pojedyncze spacje.
  public static func normalize(_ s: String) -> String {
    let drop = CharacterSet.punctuationCharacters.union(.symbols)
    let scalars = s.lowercased().unicodeScalars.map { drop.contains($0) ? " " : Character($0) }
    return String(scalars).split(whereSeparator: { $0 == " " || $0.isNewline || $0 == "\t" })
      .joined(separator: " ")
  }

  /// Cała wypowiedź jest frazą zgody albo odmowy; inaczej `.none` (zwykła wiadomość do Glauki).
  public static func classify(_ s: String) -> Verdict {
    let n = normalize(s)
    if confirmWords.contains(n) { return .confirm }
    if denyWords.contains(n) { return .deny }
    return .none
  }

  /// Fraza z listy zgody albo odmowy (rozpoznawanie mowy w pętli nasłuchu przepuszcza ją mimo progu 2 słów).
  public static func isPhrase(_ s: String) -> Bool { classify(s) != .none }

  /// Czy zgoda słowem dotyczy tej odpowiedzi: dokładnie jedna sugestia `confirm`, odpowiedź ≤ 2 min.
  public static func target(_ suggestions: [GlaukaSuggestion], answeredAt: Double, now: Double) -> GlaukaSuggestion? {
    let c = suggestions.filter { $0.run == .confirm }
    guard c.count == 1, now - answeredAt >= 0, now - answeredAt <= windowMs else { return nil }
    return c[0]
  }
}

/// Odliczanie po zgodzie słowem („Sending to Invoices… Cancel”).
public struct GlaukaCountdown: Equatable, Sendable {
  public var suggestionId: String
  /// `confirmText` sugestii albo „Sending…”.
  public var text: String
  public var endsAt: Double

  public init(suggestionId: String, text: String, endsAt: Double) {
    self.suggestionId = suggestionId
    self.text = text
    self.endsAt = endsAt
  }

  /// Sekundy do końca (3, 2, 1) do linii odliczania.
  public func secondsLeft(now: Double) -> Int { max(0, Int(((endsAt - now) / 1000).rounded(.up))) }
}
