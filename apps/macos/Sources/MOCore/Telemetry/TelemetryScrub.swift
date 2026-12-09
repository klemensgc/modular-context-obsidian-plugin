// Czyściciel tekstu zgłoszenia po stronie aplikacji: port `scrubString` z `core/packages/daemon/src/telemetry/scrub.ts`
// (kroki w tej samej kolejności: sekrety z `core/journal-mask.ts`, dane osobowe z `core/pii-mask.ts`, adres URL,
// katalog domowy, ścieżka, nazwa komputera, nazwa użytkownika, host *.ts.net, IPv4, IPv6, limit długości; nazwa
// komputera przed loginem, bo nazwa hosta często zawiera login).
// Używany, gdy usługa nie odpowiada: tekst, który formularz pokazuje do akceptacji i zapisuje w kolejce, jest już
// czysty, a usługa przy odczycie nie ma w nim czego zmienić (pokazane = wysłane).
//
// Wzorce są przepisane dosłownie ze składni JS i przechodzą przez `js(_:)`: `\w`, `\d`, `\s` i `\b` znaczą to samo co
// w JS (ASCII; granica słowa liczona po ASCII), a nie to, co w ICU (Unicode). Zgodność z usługą trzyma wspólny
// wektor `core/packages/shared/telemetry/scrub-vector.json` (sprawdzany po obu stronach).
//
// Krok nazw z magazynów usługi (projekty, sesje) zostaje w usłudze: aplikacja przy martwej usłudze ich nie zna.
// Czyste funkcje, bez stanu; nic nie jest logowane.
import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(SystemConfiguration)
import SystemConfiguration
#endif

/// Słownik czyszczenia (jak `ScrubContext` usługi; katalogów domowych może być kilka).
public struct TelemetryScrubContext: Equatable, Sendable {
  /// Katalogi domowe (→ `~`).
  public var homes: [String]
  /// Nazwy użytkownika (→ `<user>`).
  public var userNames: [String]
  /// Nazwa komputera we wszystkich wariantach (→ `<host>`).
  public var hostNames: [String]
  /// Inne znane nazwy (→ `<name>`).
  public var names: [String]
  /// Limit długości po czyszczeniu, w punktach kodowych (jak `[...s]` w usłudze).
  public var maxLength: Int

  public init(homes: [String] = [], userNames: [String] = [], hostNames: [String] = [], names: [String] = [],
              maxLength: Int = 8192) {
    self.homes = homes; self.userNames = userNames; self.hostNames = hostNames; self.names = names; self.maxLength = maxLength
  }

  /// Słownik tego Maca: katalog domowy, login i pełna nazwa użytkownika, nazwa komputera ze wszystkich źródeł
  /// systemu (nazwa hosta, nazwa lokalna, nazwa komputera) we wszystkich wariantach. Liczony raz.
  public static let system: TelemetryScrubContext = {
    var homes: [String] = []
    var users: [String] = []
    var hosts: [String] = []
    if let h = ProcessInfo.processInfo.environment["HOME"] { homes.append(h) }
    homes.append(NSHomeDirectory())
    users.append(NSUserName())
    users.append(NSFullUserName())
    #if canImport(Darwin)
    if let pw = getpwuid(getuid()) {
      if let d = pw.pointee.pw_dir { homes.append(String(cString: d)) }
      if let n = pw.pointee.pw_name { users.append(String(cString: n)) }
    }
    var buf = [CChar](repeating: 0, count: 256)
    if gethostname(&buf, buf.count) == 0 { hosts.append(String(cString: buf)) }
    #endif
    #if canImport(SystemConfiguration)
    if let n = SCDynamicStoreCopyLocalHostName(nil) as String? { hosts.append(n) }
    if let n = SCDynamicStoreCopyComputerName(nil, nil) as String? { hosts.append(n) }
    #endif
    return TelemetryScrubContext(homes: TelemetryScrub.unique(homes), userNames: TelemetryScrub.unique(users),
                                 hostNames: TelemetryScrub.unique(hosts.flatMap(TelemetryScrub.hostVariants)))
  }()
}

public enum TelemetryScrub {
  // MARK: składnia JS → ICU

  private static let wordChars = "A-Za-z0-9_"
  /// `\s` z JS (ICU nie ma w `\s` znaków \v ani U+FEFF).
  private static let spaceChars = #"\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
  private static let wordBoundary = "(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"

  /// Wzorzec w składni JS (bez flagi `u` dla `\w`/`\d`/`\b`) → wzorzec ICU o tej samej semantyce. Klasa zanegowana
  /// wewnątrz zbioru (`[\s\S]`) staje się zbiorem zagnieżdżonym, co ICU łączy jak sumę.
  static func js(_ pattern: String) -> String {
    var out = ""
    var inClass = false
    let c = Array(pattern)
    var i = 0
    while i < c.count {
      let ch = c[i]
      if ch == "\\", i + 1 < c.count {
        let n = c[i + 1]
        switch (n, inClass) {
        case ("w", false): out += "[\(wordChars)]"
        case ("w", true): out += wordChars
        case ("W", _): out += "[^\(wordChars)]"
        case ("d", false): out += "[0-9]"
        case ("d", true): out += "0-9"
        case ("D", _): out += "[^0-9]"
        case ("s", false): out += "[\(spaceChars)]"
        case ("s", true): out += spaceChars
        case ("S", _): out += "[^\(spaceChars)]"
        case ("b", false): out += wordBoundary
        default: out.append(ch); out.append(n)
        }
        i += 2
        continue
      }
      if ch == "[", !inClass { inClass = true } else if ch == "]", inClass { inClass = false }
      out.append(ch)
      i += 1
    }
    return out
  }

  static func re(_ jsPattern: String, _ flags: String = "") -> NSRegularExpression {
    var o: NSRegularExpression.Options = []
    if flags.contains("i") { o.insert(.caseInsensitive) }
    if flags.contains("m") { o.insert(.anchorsMatchLines) }
    return try! NSRegularExpression(pattern: js(jsPattern), options: o)
  }

  /// Zamiana jak `String.replace` z wyrażeniem globalnym i funkcją: dopasowanie i grupy, które zaszły (jak
  /// `g.filter(string)` w usłudze).
  static func replace(_ s: String, _ re: NSRegularExpression, _ f: (String, [String]) -> String) -> String {
    let ns = s as NSString
    let ms = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
    guard !ms.isEmpty else { return s }
    var out = ""
    var at = 0
    for m in ms {
      out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
      var groups: [String] = []
      if m.numberOfRanges > 1 {
        for g in 1..<m.numberOfRanges where m.range(at: g).location != NSNotFound { groups.append(ns.substring(with: m.range(at: g))) }
      }
      out += f(ns.substring(with: m.range), groups)
      at = m.range.location + m.range.length
    }
    out += ns.substring(from: at)
    return out
  }

  static func unique(_ a: [String]) -> [String] {
    var seen = Set<String>()
    return a.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  // MARK: sekrety (`journal-mask.ts`)

  private struct Rule {
    let kind: String
    let re: NSRegularExpression
    let replace: ((String, [String]) -> String)?
    init(_ kind: String, _ pattern: String, _ flags: String = "", _ replace: ((String, [String]) -> String)? = nil) {
      self.kind = kind; self.re = TelemetryScrub.re(pattern, flags); self.replace = replace
    }
  }

  private static func R(_ kind: String) -> String { "[redacted:\(kind)]" }
  private static func head(_ kind: String) -> (String, [String]) -> String { { _, g in "\(g.first ?? "")\(R(kind))" } }
  private static func headSpace(_ kind: String) -> (String, [String]) -> String { { _, g in "\(g.first ?? "") \(R(kind))" } }
  private static func keySep(_ kind: String) -> (String, [String]) -> String {
    { _, g in "\(g.count > 0 ? g[0] : "")\(g.count > 1 ? g[1] : "")\(R(kind))" }
  }
  private static let cookieValue = re(#"=([^;\s]{1,4096})"#)

  private static let secretRules: [Rule] = [
    Rule("private-key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----)?"#),
    Rule("anthropic-key", #"\bsk-ant-[A-Za-z0-9_-]{8,}"#),
    Rule("openai-key", #"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}"#),
    Rule("github-token", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}|\bgithub_pat_[A-Za-z0-9_]{20,}"#),
    Rule("gitlab-token", #"\bglpat-[A-Za-z0-9_-]{20}"#),
    Rule("hf-token", #"\bhf_[A-Za-z0-9]{30,}"#),
    Rule("npm-token", #"\bnpm_[A-Za-z0-9]{36}"#),
    Rule("slack-token", #"\bxox[abprs]-[A-Za-z0-9-]{8,}"#),
    Rule("aws-key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
    Rule("google-key", #"\bAIza[0-9A-Za-z_-]{35}"#),
    Rule("jwt", #"\beyJ[A-Za-z0-9_-]{4,}\.eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}"#),
    Rule("slack-webhook", #"hooks\.slack\.com\/services\/[^\s"'<>]+"#, "", { _, _ in "hooks.slack.com/services/\(R("slack-webhook"))" }),
    Rule("sendgrid-key", #"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}"#),
    Rule("digitalocean-token", #"\bdo[por]_v1_[A-Za-z0-9]{20,}"#),
    Rule("discord-webhook", #"discord(?:app)?\.com\/api\/webhooks\/[^\s"'<>]+"#, "", { _, _ in "discord.com/api/webhooks/\(R("discord-webhook"))" }),
    Rule("telegram-token", #"(?<![A-Za-z0-9_])(?:bot)?\d{6,}:AA[A-Za-z0-9_-]{30,}"#),
    Rule("secret-key", #"\bwhsec_[A-Za-z0-9]{24,}"#),
    Rule("posthog-key", #"(?<![A-Za-z0-9_])ph[cx]_[A-Za-z0-9]{20,}"#),
    Rule("service-token", #"\bya29\.[A-Za-z0-9_-]{20,}"#),
    Rule("service-token", #"(?<![A-Za-z0-9])(?:gsk|shpat|shpss|shpca|shppa|ntn|re|lin_api|fw)_[A-Za-z0-9]{20,}"#),
    Rule("service-token", #"\b(?:xapp|pplx)-[A-Za-z0-9-]{20,}"#),
    Rule("service-token", #"\bsq0(?:atp|csp)-[A-Za-z0-9_-]{20,}"#),
    Rule("service-token", #"\bEAA[A-Za-z0-9]{60,}"#),
    Rule("service-token", #"\bkey-[A-Za-z0-9]{32}\b"#),
    Rule("service-token", #"\bAC[a-fA-F0-9]{32}\b"#),
    Rule("telegram-token", #"(?<![A-Za-z0-9_])\d{8,10}:[A-Za-z0-9_-]{35}(?![A-Za-z0-9_-])"#),
    Rule("url-credentials", #":\/\/[^\s/:@]*:[^\s/@]+@"#, "", { _, _ in "://\(R("url-credentials"))@" }),
    Rule("url-credentials", #":\/\/(?!\[redacted:)[A-Za-z0-9_-]{20,}@"#, "", { _, _ in "://\(R("url-credentials"))@" }),
    Rule("bearer", #"\b(Authorization\s*:\s*(?:Basic|Bearer|Token|Digest))\s+\S+"#, "i", headSpace("bearer")),
    Rule("bearer", #"\b(bearer)\s+(?!\[redacted:)[A-Za-z0-9._-]{20,}"#, "i", headSpace("bearer")),
    Rule("db-password", #"((?<![\w-])(?:mysql|mysqldump|mysqladmin|mariadb)\b[^\n]{0,400}?\s-p)(?!\[redacted:)([^\s-]\S{2,})"#, "",
         head("db-password")),
    Rule("docker-password", #"(\bdocker\s+login\b[^\n]{0,400}?\s(?:-p|--password)(?:\s+|=))(?!\[redacted:)([^\s-]\S*)"#, "i",
         head("docker-password")),
    Rule("cli-password",
         #"((?<![\w-])(?:sshpass\s+-p\s*|(?:mongo|mongosh|mongodump|mongorestore)\b[^\n]{0,400}?\s(?:-p|--password)(?:\s+|=)|redis-cli\b[^\n]{0,400}?\s(?:-a|--pass)(?:\s+|=)))(?!\[redacted:)([^\s-]\S{2,})"#,
         "", head("cli-password")),
    Rule("curl-password", #"(\bcurl\b[^\n]{0,400}?\s(?:-u|--user)(?:\s+|=)["']?[^\s:"']+:)(?!\[redacted:)([^\s"']{3,})"#, "",
         head("curl-password")),
    Rule("netrc",
         #"(^[ \t]*(?:machine[ \t]+\S+|default)\b[^\n]*(?:\n(?![ \t]*(?:machine|default)\b)[^\n]*){0,3}?\bpassword[ \t]+)(?!\[redacted:)(\S+)"#,
         "im", head("netrc")),
    Rule("assignment", #"(?<![A-Za-z0-9_])([A-Z][A-Z0-9_]{0,64}_KEY)(["']?\s*[:=]\s*["']?)(?!\[redacted:)(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})"#,
         "", keySep("assignment")),
    Rule("secret-key", #"(?<![A-Za-z0-9])(?:sk|rk|pk)_(?:live_|test_)?[A-Za-z0-9]{20,}"#),
    Rule("assignment",
         #"(?<![A-Za-z0-9])([A-Za-z0-9_.-]{0,64}?(?:password|passwd|passphrase|pass|pwd|secret|token|api[ _-]?key|access[_-]?key|private[_-]?key|account[_-]?key|credentials?|auth(?!or)|cookie|session(?:id)?|hasło|haslo|klucz)[A-Za-z0-9_-]{0,64})(?<!type)(?<!name)(?<!tokens)(?<!bypass)(["']?\s*[:=]\s*["']?|\t+)(?![^\s"',;}]*\[redacted:)(?!(?:await|new)\s)(?![A-Za-z_$][\w$.]*\()(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})"#,
         "i", keySep("assignment")),
    Rule("phrase",
         #"(?<![\p{L}\p{N}_])((?:password|passphrase|hasło|haslo|api[ -]?key|klucz(?: api| do [\p{L}\p{N}_.-]+)?)\s+(?:is|was|to|jest|=)\s+)(?!\[redacted:)(?![A-Za-z_$][\w$.]*\()([^\s"',;]{3,})"#,
         "i", head("phrase")),
    Rule("phrase", #"(?<![\p{L}\p{N}_-])((?:pass|pwd|passwd)\s+)(?!\[redacted:)(?=\S*[0-9!@#$%^&*])([^\s"',;]{6,})"#, "i", head("phrase")),
    Rule("hex", #"(?<![0-9a-fA-F])[0-9a-fA-F]{40,}(?![0-9a-fA-F])"#, "", { m, _ in GlaukaLookPolicy.entropy(m.lowercased()) >= 3 ? R("hex") : m }),
    Rule("base64", #"[A-Za-z0-9+/_-]{40,}={0,2}"#, "", { m, _ in
      if m.contains("/") && m.rangeOfCharacter(from: CharacterSet(charactersIn: "+=")) == nil { return m }
      let ascii = { (set: String) in m.unicodeScalars.contains { set.unicodeScalars.contains($0) } }
      return GlaukaLookPolicy.entropy(m) >= 4.2 && ascii("0123456789") && ascii("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        && ascii("abcdefghijklmnopqrstuvwxyz") ? R("base64") : m
    }),
    Rule("secret-key", #"\btskey-[a-z]{2,12}-[A-Za-z0-9-]{10,}"#),
    Rule("assignment", #"\b((?:Set-)?Cookie:[ \t]*)([^\r\n]{1,4096})"#, "i", { _, g in
      let h = g.count > 0 ? g[0] : ""
      let rest = g.count > 1 ? g[1] : ""
      if rest.contains("=") {
        return h + replace(rest, cookieValue) { m2, v in (v.first ?? "").hasPrefix("[redacted:") ? m2 : "=\(R("assignment"))" }
      }
      return h + (rest.hasPrefix("[redacted:") ? rest : R("assignment"))
    }),
    Rule("cli-password", #"((?<![\w-])--(?:password|passwd|pass|token|secret|api-key|auth-token|access-token)[ \t]+)(?!\[redacted:)(?!-)(\S{3,512})"#,
         "", head("cli-password")),
    Rule("private-key", #"(\[redacted:private-key\])[[\s]--[\n]]*\n[A-Za-z0-9+/=\s]{16,}"#, "", { _, g in "\(g.first ?? "")\n\(R("private-key"))" }),
    Rule("bearer", #"\b(Basic|Token)[ \t]+(?!\[redacted:)[A-Za-z0-9+/=._-]{20,}"#, "", headSpace("bearer")),
  ]

  private static let continued = re(#"\\\r?\n[ \t]*"#)

  /// Sekrety (`maskText` usługi): trafienie → `[redacted:<rodzaj>]`. Bez trafień zwraca tekst wejściowy.
  public static func maskSecrets(_ text: String) -> String {
    guard !text.isEmpty else { return "" }
    let joined = replace(text, continued) { _, _ in "" }
    var out = joined
    for r in secretRules { out = replace(out, r.re) { m, g in r.replace?(m, g) ?? R(r.kind) } }
    return out == joined ? text : out
  }

  // MARK: dane osobowe (`pii-mask.ts`)

  static func digits(_ s: String) -> [Int] { s.unicodeScalars.compactMap { ("0"..."9").contains($0) ? Int($0.value - 48) : nil } }

  static func peselValid(_ s: String) -> Bool {
    let d = digits(s)
    guard d.count == 11 else { return false }
    let w = [1, 3, 7, 9, 1, 3, 7, 9, 1, 3]
    let sum = (0..<10).reduce(0) { $0 + w[$1] * d[$1] }
    let month = (d[2] * 10 + d[3]) % 20
    guard (1...12).contains(month) else { return false }
    return (10 - sum % 10) % 10 == d[10]
  }

  static func nipValid(_ s: String) -> Bool {
    let d = digits(s)
    guard d.count == 10 else { return false }
    let w = [6, 5, 7, 2, 3, 4, 5, 6, 7]
    let c = (0..<9).reduce(0) { $0 + w[$1] * d[$1] } % 11
    return c != 10 && c == d[9]
  }

  static func luhnValid(_ s: String) -> Bool {
    let d = digits(s)
    guard (13...19).contains(d.count), Set(d).count > 1 else { return false }
    var sum = 0
    for (i, x) in d.reversed().enumerated() {
      var n = x
      if i % 2 == 1 { n *= 2; if n > 9 { n -= 9 } }
      sum += n
    }
    return sum % 10 == 0
  }

  private static let ibanShape = re(#"^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$"#)
  private static let anySpace = re(#"\s"#)

  static func ibanValid(_ s: String) -> Bool {
    let t = replace(s, anySpace) { _, _ in "" }.uppercased()
    guard ibanShape.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil else { return false }
    let r = Array(t.unicodeScalars.dropFirst(4)) + Array(t.unicodeScalars.prefix(4))
    var rem = 0
    for ch in r {
      let v = ("0"..."9").contains(ch) ? String(ch) : String(Int(ch.value) - 55)
      for c in v.unicodeScalars { rem = (rem * 10 + Int(c.value - 48)) % 97 }
    }
    return rem == 1
  }

  private struct PiiRule { let kind: String; let re: NSRegularExpression; let ok: ((String) -> Bool)? }
  private static let piiRules: [PiiRule] = [
    PiiRule(kind: "email", re: re(#"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b"#), ok: nil),
    PiiRule(kind: "account", re: re(#"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b"#), ok: ibanValid),
    PiiRule(kind: "account", re: re(#"(?<![\d-])\d{2}(?:[ ]?\d{4}){6}(?![\d-])"#),
            ok: { ibanValid("PL" + digits($0).map(String.init).joined()) }),
    PiiRule(kind: "card", re: re(#"(?<![\d-])\d(?:[ -]?\d){12,18}(?![\d-])"#), ok: luhnValid),
    PiiRule(kind: "id", re: re(#"(?<![\d-])\d{11}(?![\d-])"#), ok: peselValid),
    PiiRule(kind: "id", re: re(#"(?<![\d-])(?:\d{3}-\d{3}-\d{2}-\d{2}|\d{3}-\d{2}-\d{2}-\d{3}|\d{10})(?![\d-])"#), ok: nipValid),
    PiiRule(kind: "phone", re: re(#"(?<![\w+])\+\d{1,3}[ .-]?(?:\(?\d{1,4}\)?[ .-]?){2,4}\d{2,4}(?![\w])"#),
            ok: { (8...15).contains(digits($0).count) }),
    PiiRule(kind: "phone", re: re(#"(?<![\w.:/-])(?:\(?0?\d{2}\)?[ -]?)?\d{3}[ -]\d{3}[ -]\d{3}(?![\w:/-]|\.\d)"#), ok: nil),
    PiiRule(kind: "phone", re: re(#"(?<![\w.:/#-])[4-8]\d{8}(?![\w:/-]|\.\d)"#), ok: nil),
  ]

  /// Dane osobowe (`maskPii` usługi): e-mail, rachunek, karta, PESEL/NIP, telefon → `[rodzaj]`.
  public static func maskPii(_ text: String) -> String {
    guard !text.isEmpty else { return "" }
    var out = text
    for r in piiRules { out = replace(out, r.re) { m, _ in (r.ok.map { $0(m) } ?? true) ? "[\(r.kind)]" : m } }
    return out
  }

  // MARK: kroki `scrubString`

  private static let url = re(#"\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s"'<>]+"#, "i")
  private static let path = re(#"(?<![\w<>.:/-])(?:~|\.{1,2})?\/[^\s"'<>:]+|(?<![\w])[A-Za-z]:\\[^\s"'<>]+"#)
  private static let tailnet = re(#"\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.ts\.net\b"#, "i")
  private static let ipv4 = re(#"(?<![\w.])\d{1,3}(?:\.\d{1,3}){3}(?![\w.])"#)
  private static let ipv6 = re(#"(?<![\w:])(?=[0-9a-f:]*(?:::|[a-f]))(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![\w:])"#, "i")
  private static let trailingSlashes = re(#"\/+$"#)

  /// Odstęp w nazwie (jak `NAME_GAP` usługi): biały znak w rozumieniu JS (także twarda spacja), podkreślnik, myślnik.
  private static let nameGap = "[\(spaceChars)_\\x{2010}-\\x{2015}\\-]+"
  private static let nameGapRe = try! NSRegularExpression(pattern: nameGap)

  /// Nazwa jako wzorzec: przy granicy słowa odstępy w nazwie pasują do każdego odstępu w tekście (jak `namePattern`).
  static func namePattern(_ w: String, flexible: Bool) -> String {
    guard flexible else { return NSRegularExpression.escapedPattern(for: w) }
    let ns = w as NSString
    var parts: [String] = []
    var at = 0
    for m in nameGapRe.matches(in: w, range: NSRange(location: 0, length: ns.length)) {
      parts.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
      at = m.range.location + m.range.length
    }
    parts.append(ns.substring(from: at))
    let joined = parts.filter { !$0.isEmpty }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: nameGap)
    return joined.isEmpty ? NSRegularExpression.escapedPattern(for: w) : joined
  }

  /// Słowa z listy (od 3 jednostek UTF-16, najdłuższe najpierw) → znacznik; `wordBoundary` = granica liter i cyfr Unicode.
  static func replaceWords(_ s: String, _ words: [String], _ token: String, wordBoundary: Bool) -> String {
    let list = words.enumerated().filter { $0.element.utf16.count >= 3 }
      .sorted { $0.element.utf16.count != $1.element.utf16.count ? $0.element.utf16.count > $1.element.utf16.count : $0.offset < $1.offset }
      .map { namePattern($0.element, flexible: wordBoundary) }
    guard !list.isEmpty else { return s }
    let body = list.joined(separator: "|")
    let p = wordBoundary ? "(?<![\\p{L}\\p{N}_])(?:\(body))(?![\\p{L}\\p{N}_])" : body
    guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return s }
    return replace(s, r) { _, _ in token }
  }

  /// Warianty nazwy komputera (jak `hostVariants` usługi): bez `.local`, spacje na myślniki, bez apostrofów, z `.local`.
  public static func hostVariants(_ name: String) -> [String] {
    let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !base.isEmpty else { return [] }
    let local = try! NSRegularExpression(pattern: #"\.local$"#, options: [.caseInsensitive])
    let spaces = re(#"\s+"#)
    let quotes = try! NSRegularExpression(pattern: "['\u{2019}]")
    let dash = { (s: String) in replace(s, spaces) { _, _ in "-" } }
    let noQuote = { (s: String) in replace(s, quotes) { _, _ in "" } }
    var out = unique([base, replace(base, local) { _, _ in "" }, dash(base), noQuote(base)])
    for v in out { out = unique(out + [noQuote(dash(v)), "\(v).local"]) }
    return out.filter { $0.utf16.count >= 3 }
  }

  /// Tekst po wszystkich krokach czyszczenia usługi (`scrubString`).
  public static func scrub(_ s: String, _ ctx: TelemetryScrubContext) -> String {
    var out = maskSecrets(s)
    out = maskPii(out)
    out = replace(out, url) { _, _ in "<url>" }
    for h in ctx.homes.sorted(by: { $0.utf16.count > $1.utf16.count }) where h.utf16.count > 1 {
      let home = replace(h, trailingSlashes) { _, _ in "" }
      if !home.isEmpty { out = out.replacingOccurrences(of: home, with: "~", options: .literal) }
    }
    out = replace(out, path) { _, _ in "<path>" }
    out = replaceWords(out, ctx.hostNames, "<host>", wordBoundary: false)
    out = replaceWords(out, ctx.userNames, "<user>", wordBoundary: true)
    out = replace(out, tailnet) { _, _ in "<tailnet-host>" }
    out = replace(out, ipv4) { _, _ in "<ip>" }
    out = replace(out, ipv6) { _, _ in "<ip>" }
    out = replaceWords(out, ctx.names, "<name>", wordBoundary: true)
    if out.unicodeScalars.count > ctx.maxLength {
      var v = String.UnicodeScalarView()
      v.append(contentsOf: out.unicodeScalars.prefix(ctx.maxLength))
      out = String(v)
    }
    return out
  }

  private static let maskToken = re(#"\[redacted:[a-z0-9-]{1,40}\]|\[(?:email|phone|id|account|card)\]|<(?:path|url|user|ip|host|tailnet-host|name)>"#)

  /// Miejsca zamaskowane przez czyściciel (jak `maskedCount` usługi).
  public static func maskedCount(before: String, after: String) -> Int {
    let n = { (s: String) in maskToken.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) }
    return max(0, n(after) - n(before))
  }
}
