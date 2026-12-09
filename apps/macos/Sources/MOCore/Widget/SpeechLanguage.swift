// Język wypowiedzi właściciela (WP-GLAUKA-ROZMOWA §1.2, §7.2): Glauka odpowiada i mówi w języku pytania, nie profilu.
// Nowy demon podaje `glauka.lang`; przy starym demonie (bez pola `glauka`) aplikacja zgaduje sama tą samą heurystyką
// co demon (`detectLang` w `core/packages/daemon/src/core/glauka-intent.ts`): polskie znaki → `pl`, inaczej przewaga
// słów z krótkich list PL/EN, remis → język zapasowy (profil). Czysta funkcja, bez AppKit.
import Foundation

public enum SpeechLanguage {
  static let plChars = Set("ąćęłńóśźżĄĆĘŁŃÓŚŹŻ")
  static let plWords: Set<String> = [
    "co", "czy", "jak", "jest", "nie", "tak", "się", "na", "do", "mnie", "mi", "dziś", "dzisiaj", "wczoraj",
    "zrobiliśmy", "robiliśmy", "zrobilismy", "czeka", "czekają", "otwórz", "otworz", "powiedz", "wyślij", "wyslij",
    "każ", "kaz", "zatrzymaj", "teraz", "dzieje", "agent", "jaki", "jaka", "jakie", "był", "było", "była", "a", "i",
    "z", "w", "o", "go", "tego", "jego", "tam", "prompt", "wysłałem", "ten", "to",
  ]
  static let enWords: Set<String> = [
    "what", "the", "did", "we", "is", "are", "today", "yesterday", "to", "it", "open", "tell", "send", "now",
    "happening", "waiting", "for", "on", "do", "does", "my", "me", "i", "you", "and", "a", "an", "of", "in", "what's",
    "whats", "how", "which", "show", "stop", "ask", "answer", "follow", "push", "please", "that", "this", "with",
    "there", "going", "who", "need", "needs",
  ]

  /// `pl` | `en` dla tekstu; pusty tekst albo remis → `fallback` (gdy nie `pl`/`en` — `en`, jak demon).
  public static func detect(_ text: String, fallback: String = "en") -> String {
    let fb = fallback == "pl" ? "pl" : "en"
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return fb }
    if t.contains(where: { plChars.contains($0) }) { return "pl" }
    var pl = 0, en = 0
    for w in words(t.lowercased()) {
      let inPl = plWords.contains(w), inEn = enWords.contains(w)
      if inPl && !inEn { pl += 1 } else if inEn && !inPl { en += 1 }
    }
    return pl > en ? "pl" : en > pl ? "en" : fb
  }

  /// Słowa jak `/[a-ząćęłńóśźż']+/g` demona (apostrof zostaje: „what's”).
  static func words(_ s: String) -> [String] {
    var out: [String] = []
    var cur = ""
    for c in s {
      if ("a"..."z").contains(c) || plChars.contains(c) || c == "'" {
        cur.append(c)
      } else if !cur.isEmpty {
        out.append(cur)
        cur = ""
      }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
  }
}
