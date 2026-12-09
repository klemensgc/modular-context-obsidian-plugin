// Dziennik bez treści (K0-32, K0-32a; D3 v2 §2.3 pkt 5, §6.2; WP2-04). Dwie warstwy:
//  1. `SafeLog` — linie dziennika budowane tak, żeby treść do nich nie weszła: stuknięcie (współrzędne, znacznik
//     i klasy elementu pod palcem, nigdy jego tekst) i okno cudzej aplikacji (nazwa aplikacji, długość i skrót
//     tytułu, nigdy tytuł). Pierwsza linia obrony: tytułu ani tekstu nie ma w zmiennych, więc nie trafią do logu
//     przez przyszłą interpolację; strażnik w scripts/testy.sh pilnuje, żeby linie `log(` ich nie dokładały.
//  2. `Redaction` — druga linia obrony dla raportu diagnostycznego (Stan + 400 linii logu, WP2-16): ścieżka domowa,
//     nazwa użytkownika, imię właściciela, sekrety, a z linii w starym formacie Ekranika także tytuły okien
//     w „…” i tekst spod palca w polu "el".
// Czysta logika (Foundation, CryptoKit), test: Tests/MOCoreTests/RedactionTests.swift.
import CryptoKit
import Foundation

public enum SafeLog {
  /// Długość tytułu okna w znakach (do logu zamiast tytułu).
  public static func titleLen(_ title: String) -> Int { title.count }

  /// Skrót tytułu okna do logu: pierwsze 8 znaków hex SHA-256 tekstu UTF-8 (to samo okno = ten sam skrót, tytułu
  /// nie da się odczytać). Pusty tytuł → "".
  public static func titleTag(_ title: String) -> String {
    guard !title.isEmpty else { return "" }
    return SHA256.hash(data: Data(title.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
  }

  /// Okno cudzej aplikacji w linii logu: „Safari (tytuł 14 zn., #3fa2b1c0)” albo „Safari (bez tytułu)”.
  public static func window(app: String, titleLen: Int, titleTag: String) -> String {
    titleLen > 0 ? "\(app) (tytuł \(titleLen) zn., #\(titleTag))" : "\(app) (bez tytułu)"
  }

  /// Linia stuknięcia z wyniku sondy strony (`{x, y, tag, cls}` jako JSON; Touch/TouchInput.swift):
  /// `stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card.active"}`. Z wyniku sondy brane są wyłącznie
  /// `x`, `y`, `tag` i `cls` (klasy przycięte do 40 znaków, rozdzielone kropką) — każde inne pole (np. tekst
  /// elementu) przepada. Brak wyniku albo nie-JSON → „→ ?”.
  public static func tap(x: Double, y: Double, probe: String?) -> String {
    let head = "stuknięcie " + String(format: "%.3f,%.3f", x, y) + " → "
    guard let p = probe, let d = p.data(using: .utf8),
          let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return head + "?" }
    func int(_ k: String) -> String { (o[k] as? NSNumber).map { String($0.intValue) } ?? "null" }
    var el = "null"
    if let tag = o["tag"] as? String {
      let t = String(tag.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(32))
      let cls = ((o["cls"] as? String).map { String($0.prefix(40)) } ?? "")
        .split(whereSeparator: { $0.isWhitespace })
        .map { $0.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
        .filter { !$0.isEmpty }
      el = "\"" + ([t] + cls).joined(separator: ".") + "\""
    }
    return head + "{\"x\":\(int("x")),\"y\":\(int("y")),\"el\":\(el)}"
  }
}

/// Redakcja linii logu do raportu diagnostycznego (D3 v2 §6.2). Kolejność: tytuły i tekst spod palca (stary format),
/// sekrety, ścieżka domowa → `~`, nazwa użytkownika → `<user>`, imię właściciela → `<owner>`.
public struct Redaction: Sendable {
  /// Katalog domowy (np. `/Users/jan`); nil = bez tej reguły.
  public var home: String?
  /// Krótka nazwa użytkownika macOS; nil albo krótsza niż 2 znaki = bez tej reguły.
  public var userName: String?
  /// Imię właściciela z `owner.name` (K0-13); w raporcie tylko `ownerNameSet: true`, w logu `<owner>`.
  public var ownerName: String?

  public init(home: String? = nil, userName: String? = nil, ownerName: String? = nil) {
    self.home = home
    self.userName = userName
    self.ownerName = ownerName
  }

  public static let redacted = "<redacted>"

  /// Wiele linii naraz (separator `\n` zostaje).
  public func text(_ s: String) -> String {
    s.split(separator: "\n", omittingEmptySubsequences: false).map { line(String($0)) }.joined(separator: "\n")
  }

  public func line(_ input: String) -> String {
    var s = input
    // Tytuł okna w cudzysłowie „…” (format Evict sprzed WP2-04).
    s = Redaction.replace(s, #"„[^”\n]*”"#) { _ in "„\(Redaction.redacted)”" }
    // Tekst spod palca w polu "el" (sonda sprzed WP2-04: "ZNACZNIK.klasy tekst"): zostaje część do pierwszej spacji.
    s = Redaction.replace(s, #""el"\s*:\s*"((?:[^"\\]|\\.)*)""#) { m in
      let v = m[1] ?? ""
      let keep = v.prefix(while: { !$0.isWhitespace })
      return "\"el\":\"\(keep)\""
    }
    // Sekrety.
    s = Redaction.replace(s, #"sk-ant-[A-Za-z0-9_-]+"#) { _ in Redaction.redacted }
    s = Redaction.replace(s, #"Bearer\s+\S+"#) { _ in "Bearer \(Redaction.redacted)" }
    s = Redaction.replace(s, #"(?i)\btoken=\S+"#) { m in String((m[0] ?? "token=").prefix(6)) + Redaction.redacted }
    s = Redaction.replaceHex(s)
    // Ścieżka domowa, nazwa użytkownika, imię właściciela.
    if let h = home, h.count > 1 {
      let p = NSRegularExpression.escapedPattern(for: h.hasSuffix("/") ? String(h.dropLast()) : h)
      s = Redaction.replace(s, p + #"(?![A-Za-z0-9._-])"#) { _ in "~" }
    }
    if let u = userName, u.count >= 2 {
      let p = #"(?<![A-Za-z0-9._-])"# + NSRegularExpression.escapedPattern(for: u) + #"(?![A-Za-z0-9_-])"#
      s = Redaction.replace(s, p) { _ in "<user>" }
    }
    if let o = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines), o.count >= 2 {
      // Do trzech liter końcówki (odmiana: „Tadeusza”, „Tadeuszowi”); bez rozróżniania wielkości liter.
      let p = #"(?i)(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: o) + #"\p{L}{0,3}(?![\p{L}\p{N}_])"#
      s = Redaction.replace(s, p) { _ in "<owner>" }
    }
    return s
  }

  /// Ciągi hex ≥ 32 znaków → `<redacted>`, poza wartościami pól `sha256` / `dockdSHA256` (sumy plików do Stanu).
  static func replaceHex(_ s: String) -> String {
    replace(s, #"(?<![0-9A-Fa-f])[0-9A-Fa-f]{32,}(?![0-9A-Fa-f])"#) { m in
      let before = m.prefix.suffix(24)
      if before.range(of: #"(?i)sha256["']?\s*[:=]\s*["']?$"#, options: .regularExpression) != nil { return m[0] ?? "" }
      return redacted
    }
  }

  /// Dopasowanie: grupy (0 = całość) i tekst przed dopasowaniem.
  struct Match {
    let groups: [String?]
    let prefix: Substring
    subscript(_ i: Int) -> String? { i < groups.count ? groups[i] : nil }
  }

  /// Zamiana każdego dopasowania wzorca wynikiem `f` (od końca, żeby zakresy się nie przesuwały).
  static func replace(_ s: String, _ pattern: String, _ f: (Match) -> String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
    let ns = s as NSString
    var out = s
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
      let groups: [String?] = (0..<m.numberOfRanges).map { i in
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
      }
      let prefix = Substring(ns.substring(to: m.range.location))
      let rep = f(Match(groups: groups, prefix: prefix))
      if let r = Range(m.range, in: out) { out.replaceSubrange(r, with: rep) }
    }
    return out
  }
}
