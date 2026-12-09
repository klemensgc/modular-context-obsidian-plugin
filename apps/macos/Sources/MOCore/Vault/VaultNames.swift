// Sejf: reguły nazw (projekt §a), nazwy zmiennych środowiska (projekt §c) i skracanie ścieżki od lewej (makiety §1:
// ostatni katalog zawsze widoczny). Czyste funkcje.
import Foundation

public enum VaultNames {
  /// `^[A-Za-z][A-Za-z0-9_.-]{0,63}$`.
  public static func validName(_ s: String) -> Bool {
    guard let f = s.unicodeScalars.first, s.unicodeScalars.count <= 64, isAsciiLetter(f) else { return false }
    return s.unicodeScalars.allSatisfy { isAsciiLetter($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "." || $0 == "-" }
  }

  /// `^[a-z0-9-]{1,24}$`.
  public static func validLabel(_ s: String) -> Bool {
    !s.isEmpty && s.unicodeScalars.count <= 24
      && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
  }

  /// Unikalność bez rozróżniania wielkości liter.
  public static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

  /// Nazwa zmiennej: wielkie litery, `.` i `-` → `_`; login daje `NAME_USERNAME` itd.
  public static func envName(_ name: String, field: String? = nil) -> String {
    var base = String(name.uppercased().map { $0 == "." || $0 == "-" ? "_" : $0 })
    if let f = field, f != "value", f != "text" { base += "_" + f.uppercased() }
    return base
  }

  /// Propozycja nazwy z tytułu (np. „GitHub — personal” → `GITHUB_PERSONAL`); pusta = `SECRET`.
  public static func suggest(from title: String) -> String {
    var out = ""
    var lastUnderscore = false
    for u in title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased().unicodeScalars {
      if isAsciiLetter(u) || ("0"..."9").contains(u) {
        out.unicodeScalars.append(u); lastUnderscore = false
      } else if !out.isEmpty && !lastUnderscore {
        out += "_"; lastUnderscore = true
      }
    }
    while out.hasSuffix("_") { out.removeLast() }
    if let f = out.unicodeScalars.first, !isAsciiLetter(f) { out = "S_" + out }
    if out.isEmpty { out = "SECRET" }
    return String(out.prefix(64))
  }

  /// Ścieżka skracana od lewej do `max` znaków: `…/moduleONE/docs`. Katalog domowy jako `~`.
  public static func shortPath(_ path: String, home: String = NSHomeDirectory(), max: Int = 40) -> String {
    var p = path
    if !home.isEmpty, p == home || p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
    guard p.count > max else { return p }
    let parts = p.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    var acc = ""
    for part in parts.reversed() {
      let next = acc.isEmpty ? part : part + "/" + acc
      if next.count + 2 > max && !acc.isEmpty { break }
      acc = next
    }
    if acc.count + 2 > max { acc = "…" + String(acc.suffix(max - 1)); return acc }
    return "…/" + acc
  }

  /// Ostatni katalog ścieżki (do dziennika: `folder`).
  public static func folder(_ path: String?) -> String? {
    guard let p = path, !p.isEmpty else { return nil }
    return (p as NSString).lastPathComponent
  }

  /// Tekst od agenta: bez znaków sterujących i kierunku, jedna linia, przycięty (karta: 120 znaków).
  public static func untrusted(_ s: String?, max: Int = 120) -> String? {
    guard let s else { return nil }
    let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.map { u -> Unicode.Scalar in
      switch u.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator: return " "
      default: return u
      }
    }))
    let one = cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard !one.isEmpty else { return nil }
    return one.count > max ? String(one.prefix(max - 1)) + "…" : one
  }

  static func isAsciiLetter(_ u: Unicode.Scalar) -> Bool { ("A"..."Z").contains(u) || ("a"..."z").contains(u) }
}
