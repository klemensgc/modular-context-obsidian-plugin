// Wiersze listy bez „samego tekstu, który się urywa” (WIDGET-R4: wiersz nie pokazuje samego uciętego tekstu). Czysta logika, testy bez AppKit:
//   · `WidgetToolPhrase` — surowa linia narzędzia z demona („Bash(npm test)”, „WebFetch(https://…)”) → krótki czasownik
//     („Running tests”, „Fetching a page”); pracujący agent nigdy nie pokazuje surowego wywołania;
//   · `WidgetPermissionText` — zwinięta zgoda słowami: opis, który Claude Code dołącza do wywołania narzędzia
//     (`permission.description` od demona), a bez niego nazwa narzędzia + pierwszy sensowny człon komendy bez ścieżek
//     tymczasowych („Allow Bash: npm run build”); surowa komenda dopiero po rozłożeniu linii;
//   · `WidgetLineFit` — ile tekstu mieści się w jednym albo dwóch wierszach linii (czeka i nieobejrzany koniec: do dwóch,
//     linia 44 pt), cięcie zawsze na granicy słowa.
// Teksty widoczne po angielsku.
import CoreGraphics
import Foundation

public enum WidgetToolPhrase {
  /// Krótka fraza dla surowej linii narzędzia; nil = to nie jest linia narzędzia (zostaje zdanie statusu).
  /// Rozpoznaje „Tool(args)”, „Tool: args” i samą nazwę znanego narzędzia; `mcp__serwer__narzędzie` = „Using a tool”.
  public static func phrase(_ raw: String) -> String? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    if s.lowercased().hasPrefix("thinking") { return "Thinking" }
    var tool = s, args = ""
    if let open = s.firstIndex(of: "("), s.hasSuffix(")"), s[..<open].allSatisfy(isToolChar), open > s.startIndex {
      tool = String(s[..<open])
      args = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
    } else if let colon = s.firstIndex(of: ":"), s[..<colon].allSatisfy(isToolChar), colon > s.startIndex {
      tool = String(s[..<colon])
      args = String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
    } else if !s.allSatisfy(isToolChar) {
      return nil
    }
    if tool.hasPrefix("mcp__") { return "Using a tool" }
    guard let known = verb(tool: tool, args: args) else { return nil }
    return known
  }

  static func isToolChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

  static func verb(tool: String, args: String) -> String? {
    switch tool {
    case "Bash", "BashOutput", "Shell": return bash(args)
    case "Read", "NotebookRead": return "Reading files"
    case "Edit", "MultiEdit", "NotebookEdit": return "Editing files"
    case "Write": return "Writing a file"
    case "Grep", "Glob", "LS", "Search": return "Searching the code"
    case "WebFetch": return "Fetching a page"
    case "WebSearch": return "Searching the web"
    case "Task", "Agent": return "Working with a subagent"
    case "TodoWrite", "TaskCreate", "TaskUpdate": return "Planning the next steps"
    case "Skill": return "Using a skill"
    case "KillShell", "KillBash": return "Stopping a command"
    default: return nil
    }
  }

  /// Bash: czasownik z pierwszego sensownego członu komendy.
  static func bash(_ args: String) -> String {
    let cmd = WidgetPermissionText.firstCommand(args)?.lowercased() ?? args.lowercased()
    let words = cmd.split(separator: " ").map(String.init)
    let joined = " " + words.joined(separator: " ") + " "
    if joined.contains(" test") || joined.contains("pytest") || joined.contains("vitest") || joined.contains("jest ") {
      return "Running tests"
    }
    if joined.contains(" build") || words.first == "make" || words.first == "tsc" || words.first == "xcodebuild" {
      return "Building"
    }
    if words.first == "git" { return words.count > 1 && words[1] == "push" ? "Pushing changes" : "Using git" }
    if words.first == "gh" { return "Using GitHub" }
    if joined.contains(" install ") || words.first == "brew" { return "Installing packages" }
    if ["ls", "find", "grep", "rg", "cat", "head", "tail", "sed", "wc"].contains(words.first ?? "") { return "Reading files" }
    if ["curl", "wget"].contains(words.first ?? "") { return "Fetching a page" }
    return "Running a command"
  }
}

public enum WidgetPermissionText {
  /// Zdanie zwiniętej zgody: „Allow: Run the test suite” (opis z wywołania narzędzia), bez opisu „Allow Bash: npm run
  /// build” (pierwszy sensowny człon komendy), Edit/Write: „Allow Edit: rates.ts” (sama nazwa pliku), inaczej
  /// „Allow WebFetch?”.
  public static func collapsed(_ p: WidgetPermission) -> String {
    let tool = p.tool.isEmpty ? "this" : p.tool
    if let d = p.description, !d.isEmpty {
      return "Allow: " + WidgetLineText.flatten(d)
    }
    if tool == "Bash", let c = firstCommand(p.command) { return "Allow Bash: \(c)" }
    if let file = fileName(p.command) { return "Allow \(tool): \(file)" }
    if let host = host(p.command) { return "Allow \(tool): \(host)" }
    return "Allow \(tool)?"
  }

  /// Pierwszy sensowny człon komendy powłoki: bez `cd …`, `export …`, przypisań zmiennych, bez ścieżek i flag; najwyżej
  /// trzy słowa („npm run build”, „git push”, „python3”). nil = nic sensownego (same ścieżki).
  public static func firstCommand(_ command: String) -> String? {
    let flat = command.replacingOccurrences(of: "\n", with: " ")
    var segments: [String] = []
    var cur = ""
    var chars = Array(flat)
    chars.append(" ")
    var i = 0
    while i < chars.count - 1 {
      let c = chars[i], n = chars[i + 1]
      if (c == "&" && n == "&") || (c == "|" && n == "|") { segments.append(cur); cur = ""; i += 2; continue }
      if c == ";" || c == "|" { segments.append(cur); cur = ""; i += 1; continue }
      cur.append(c)
      i += 1
    }
    segments.append(cur)
    let skip: Set<String> = ["cd", "pushd", "popd", "export", "source", ".", "set", "unset", "sleep", "echo", "true"]
    for seg in segments {
      var words = seg.split(separator: " ").map(String.init).filter { !$0.isEmpty }
      while let w = words.first, w.contains("="), !w.hasPrefix("-"), !w.contains("/") || w.firstIndex(of: "=")! < w.firstIndex(of: "/")! {
        words.removeFirst()
      }
      guard let first = words.first, !skip.contains(first) else { continue }
      var out: [String] = []
      for w in words {
        if w.hasPrefix("-") || w.contains("/") || w.hasPrefix("\"") || w.hasPrefix("'") || w.hasPrefix("$") || w.hasPrefix("~") { break }
        out.append(w)
        if out.count == 3 { break }
      }
      if out.isEmpty, let base = first.split(separator: "/").last { out = [String(base)] }
      if !out.isEmpty { return out.joined(separator: " ") }
    }
    return nil
  }

  /// Nazwa pliku z polecenia Edit/Write (`Edit: /a/b/rates.ts · one occurrence` albo JSON z `file_path`).
  static func fileName(_ command: String) -> String? {
    let firstLine = command.split(separator: "\n").first.map(String.init) ?? command
    for p in [#""file_path"\s*:\s*"([^"]+)""#, #"^\w+:\s*([^\s·]+)"#] {
      for src in [firstLine, command] {
        if let path = capture(src, p), path.contains("/") || path.contains("."),
           let last = path.split(separator: "/").last, !last.isEmpty { return String(last) }
      }
    }
    return nil
  }

  /// Host z adresu w poleceniu (WebFetch).
  static func host(_ command: String) -> String? {
    guard let r = command.range(of: #"https?://[^\s"/]+"#, options: .regularExpression) else { return nil }
    let u = String(command[r])
    return u.components(separatedBy: "://").last
  }

  static func capture(_ s: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
          let r = Range(m.range(at: 1), in: s) else { return nil }
    return String(s[r])
  }
}

/// Ile tekstu mieści linia (WIDGET-R4). Szacunek znakami (Inter Tight 13 pt, ok. 6,5 pt na znak): pole tekstu linii przy
/// skorupie 400 pt ma ok. 300 pt (wcięcie 18 + kropka z obwódką 11 + odstępy 16 + róg 40 + margines 16), czyli ok. 46
/// znaków (zmierzone w uprzęży R4: ok. 5,6 pt na znak, czyli ok. 54); liczymy 48, żeby widok nigdy nie ucinał sam (wtedy wielokropek mógłby wypaść w środku słowa).
public enum WidgetLineFit {
  /// Znaki mono 12 pt w wierszu skorupy 360 pt (nazwa i zdanie razem).
  public static let charsPerLine = 38
  /// Odstęp nazwy od zdania i glif ptaszka zajmują tyle znaków.
  public static let nameGap = 2
  public static let glyphChars = 2
  /// Najkrótsze miejsce na zdanie w pierwszym wierszu (bardzo długa nazwa).
  public static let minRoom = 12

  /// Pomiar krojem: szerokość tekstu w pt (`bold` = nazwa półgruba). Ustawia aplikacja
  /// (Inter Tight 13 pt); nil = szacunek znakami (`charsPerLine`, MOCore bez kroju i testy).
  public typealias Measure = @Sendable (_ text: String, _ bold: Bool) -> CGFloat
  nonisolated(unsafe) public static var measure: Measure?
  /// Szerokość pola tekstu wiersza przy skorupie 360 pt: 360 − krawędź 14 − kropka 6 − 3 odstępy po 8 − róg 22 −
  /// krawędź 14 = 280; 2 pt zapasu na zaokrąglenia kroju.
  public static let textWidth: CGFloat = 278
  /// Znak `✓` albo `✗` ze spacją (dwa znaki mono 12 pt).
  public static let glyphWidth: CGFloat = 14.4

  /// Zdanie dopasowane do linii: `allowTall` = linia może urosnąć do dwóch wierszy (czeka, nieobejrzany koniec);
  /// `forced` = wysokość zamrożona przy rozwiniętej skorupie (true = dwa wiersze, false = jeden) — treść się dopasowuje,
  /// wysokość nie skacze. Z pomiarem krojem liczba wierszy = zawinięcie słowami przy `textWidth`; bez niego szacunek.
  public static func fit(name: String, sentence: String, glyph: Bool = false, allowTall: Bool,
                         forced: Bool? = nil, measure m: Measure? = WidgetLineFit.measure) -> (sentence: String, tall: Bool) {
    guard let m else {
      let used = (name.isEmpty ? 0 : name.count + nameGap) + (glyph ? glyphChars : 0)
      let room1 = max(minRoom, charsPerLine - used)
      let room2 = room1 + charsPerLine
      let tall: Bool
      if let f = forced { tall = f } else { tall = allowTall && sentence.count > room1 }
      return (WidgetLineText.clipWords(sentence, max: tall ? room2 : room1), tall)
    }
    let need = rows(name: name, sentence: sentence, glyph: glyph, measure: m)
    let tall = forced ?? (allowTall && need > 1)
    let maxRows = tall ? 2 : 1
    guard need > maxRows else { return (sentence, tall) }
    // Za długie: najdłuższy początek (całe słowa) z wielokropkiem, który się mieści.
    let words = sentence.split(separator: " ").map(String.init)
    var lo = 0, hi = words.count
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      let t = trimmed(words.prefix(mid).joined(separator: " ")) + "…"
      if rows(name: name, sentence: t, glyph: glyph, measure: m) <= maxRows { lo = mid } else { hi = mid - 1 }
    }
    if lo == 0 { return (WidgetLineText.clipWords(sentence, max: max(2, minRoom)), tall) }
    return (trimmed(words.prefix(lo).joined(separator: " ")) + "…", tall)
  }

  static func trimmed(_ s: String) -> String {
    var h = s
    while let l = h.last, ",;:–—-(".contains(l) || l == " " { h.removeLast() }
    return h
  }

  /// Ile wierszy zajmie akapit „nazwa␣␣[glif]zdanie” zawinięty słowami przy `textWidth`.
  public static func rows(name: String, sentence: String, glyph: Bool, measure m: Measure) -> Int {
    let space = m(" ", false)
    var tokens: [(CGFloat, Bool)] = name.split(separator: " ").map { (m(String($0), true), true) }
    var lead: CGFloat = glyph ? glyphWidth : 0
    if !name.isEmpty { lead += m("  ", false) - space }
    tokens += sentence.split(separator: " ").map { (m(String($0), false), false) }
    var rows = 1, x: CGFloat = 0, first = true
    for (k, t) in tokens.enumerated() {
      var w = t.0
      if k == name.split(separator: " ").count { w += lead }    // pierwsze słowo zdania niesie odstęp i glif
      let add = first ? w : space + w
      if !first && x + add > textWidth { rows += 1; x = w } else { x += add }
      first = false
    }
    return rows
  }
}

public extension WidgetLineText {
  /// Cięcie na granicy słowa (WIDGET-R4): najwyżej `max` znaków razem z wielokropkiem, wielokropek nigdy w środku słowa
  /// i bez wiszącej interpunkcji. Wyjątek: pierwsze słowo dłuższe niż `max` (np. ścieżka) — cięte twardo.
  static func clipWords(_ s: String, max: Int) -> String {
    guard s.count > max, max > 1 else { return s }
    var head = String(s.prefix(max - 1))
    let nextIsSpace = s.dropFirst(max - 1).first == " "
    if !nextIsSpace, let sp = head.lastIndex(of: " ") { head = String(head[..<sp]) }
    while let l = head.last, ",;:–—-(".contains(l) || l == " " { head.removeLast() }
    if head.isEmpty { head = String(s.prefix(max - 1)) }
    return head + "…"
  }
}
