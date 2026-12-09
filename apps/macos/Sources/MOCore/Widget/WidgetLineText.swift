// Teksty linii i etykiet pasa (fix): krótsze opisy w widoku „More” bez ucinania od początku i etykieta wyjaśniająca
// animacje i kropki po najechaniu na lewe skrzydło.
//
// Demon podaje w `detail.text` często SUROWĄ ostatnią wiadomość asystenta (kilka zdań, Markdown, nowe linie), a nazwę
// agenta bierze z jego pierwszego polecenia — obie bywają całym akapitem. Linia ma jedną linię tekstu, więc tu:
//   · `WidgetLineText.name` — jedna linia, najwyżej `nameMax` znaków (wielokropek na granicy słowa);
//   · `WidgetLineText.sentence` — jedno zdanie statusu: pierwsze zdanie, a u czekającego ostatnie pytanie (to ono jest
//     prośbą), bez znaczników Markdown, najwyżej `sentenceMax` znaków; wielokropek zawsze NA KOŃCU;
//   · `WidgetWingLabel` — etykieta pod pasem przy najechaniu na stronę śledzonych i kropki grup: kto i co się dzieje
//     („Deck · phase 2 of 4 · 5/11 agents”, „Following: Deck — working”).
// Czysta logika, testy bez AppKit. Teksty widoczne po angielsku (jak cały widget).
import Foundation

public enum WidgetLineText {
  /// Nazwa: najwyżej tyle znaków (WIDGET-R4: było 24; 13 pt półgruba ≈ 110 pt — demon nazywa agenta pierwszym
  /// poleceniem, więc długie nazwy to norma, a zdanie potrzebuje miejsca).
  public static let nameMax = 16
  /// Zdanie statusu: najwyżej tyle znaków (sędzia pisze „now” ≤ 110 znaków; jedna linia mieści ~55–60 w 520 pt).
  public static let sentenceMax = 90
  /// WIDGET-R4: pełne zdanie przed dopasowaniem do wierszy linii (`WidgetLineFit`): całe pytanie, nie jego początek.
  public static let fullMax = 400

  /// Jedna linia: nowe linie i ciągi odstępów → jedna spacja, bez znaczników Markdown (nagłówki, wypunktowania,
  /// cytaty, pogrubienia, kod w odwróconych apostrofach).
  public static func flatten(_ s: String) -> String {
    var lines: [String] = []
    for raw in s.split(whereSeparator: \.isNewline) {
      var l = raw.trimmingCharacters(in: .whitespaces)
      while let f = l.first, "#>".contains(f) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
      for p in ["- ", "* ", "• ", "+ "] where l.hasPrefix(p) { l = String(l.dropFirst(p.count)) }
      if let r = l.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) { l.removeSubrange(r) }
      if !l.isEmpty { lines.append(l) }
    }
    var out = lines.joined(separator: " ")
    for m in ["**", "__", "`"] { out = out.replacingOccurrences(of: m, with: "") }
    return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// Zdania tekstu (granica: `.`, `?`, `!`, `…` + spacja + wielka litera, cyfra albo cudzysłów; skróty typu „np.”
  /// i numeracja nie tną, bo po nich nie ma wielkiej litery).
  public static func sentences(_ s: String) -> [String] {
    var out: [String] = []
    var cur = ""
    let chars = Array(s)
    var i = 0
    while i < chars.count {
      let c = chars[i]
      cur.append(c)
      if ".?!…".contains(c), i + 2 < chars.count, chars[i + 1] == " " {
        let n = chars[i + 2]
        if n.isUppercase || n.isNumber || "„\"(".contains(n) {
          out.append(cur.trimmingCharacters(in: .whitespaces))
          cur = ""
          i += 2
          continue
        }
      }
      i += 1
    }
    let rest = cur.trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { out.append(rest) }
    return out
  }

  /// Zdanie statusu linii. `preferQuestion`: agent czeka — wybierz ostatnie zdanie z pytajnikiem (prośba stoi zwykle
  /// na końcu wiadomości); inaczej pierwsze zdanie. Za krótkie pierwsze zdanie („Gotowe.”) dostaje następne.
  public static func sentence(_ s: String, preferQuestion: Bool = false, max: Int = sentenceMax) -> String {
    let flat = flatten(s)
    guard !flat.isEmpty else { return "" }
    let parts = sentences(flat)
    var pick: String
    if preferQuestion, let q = parts.last(where: { $0.hasSuffix("?") }) {
      pick = q
    } else {
      pick = parts.first ?? flat
      if pick.count < 16, parts.count > 1 { pick += " " + parts[1] }
    }
    return clip(pick, max: max)
  }

  /// Nazwa linii: krótka nazwa z reguły bez modelu (`shortName`), najwyżej `max` znaków.
  public static func name(_ s: String, max: Int = nameMax) -> String {
    shortName(s, max: max)
  }

  /// Przedrostki grzecznościowe i rozkazowe (EN, PL), które nie niosą treści nazwy; zdejmowane z początku.
  static let fillerPrefixes: [String] = [
    "please", "can you", "could you", "would you", "will you", "help me", "let's", "lets", "i want to", "i'd like to",
    "i need to", "we need to", "now", "ok", "okay",
    "czy możesz", "czy mozesz", "możesz", "mozesz", "proszę", "prosze", "zrób", "zrob", "chcę", "chce", "sprawdź czy",
    "sprawdz czy", "teraz",
  ]
  /// Słowa funkcyjne pomijane w krótkiej nazwie (gdy zostaje choć jedno inne słowo).
  static let functionWords: Set<String> = [
    "the", "a", "an", "of", "to", "for", "and", "or", "in", "on", "at", "by", "with", "from", "into", "is", "are", "be",
    "this", "that", "my", "our", "your", "it",
    "i", "w", "we", "na", "do", "z", "ze", "że", "czy", "się", "sie", "oraz", "dla", "o", "od", "po", "to", "ten", "ta",
    "jest", "mi", "mnie", "da",
  ]

  /// Krótka nazwa bez modelu: bez wiodącego polecenia `/x`, bez ścieżek i przedrostków („please”, „can you”, „proszę”),
  /// bez słów funkcyjnych; tyle znaczących słów (najwyżej trzy), ile mieści się w `max` w całości — bez wielokropka.
  /// Wielokropek tylko wtedy, gdy już pierwsze słowo jest dłuższe niż `max`. Nazwa krótka zostaje bez zmian.
  public static func shortName(_ s: String, max: Int = nameMax) -> String {
    let flat = flatten(s)
    guard flat.count > max else { return flat }
    var words = flat.split(separator: " ").map(String.init)
    let before = words.count
    if let f = words.first, f.hasPrefix("/"), words.count > 1 { words.removeFirst() }
    // Ścieżki i separatory („/var/…/x.png”, „-”, „—”, „·”).
    words = words.filter { w in
      !(w.contains("/") && w.count > 1) && !w.allSatisfy { "-–—·:|>".contains($0) }
    }
    func clean(_ w: String) -> String { w.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?\"'„”()[]")) }
    var stripped = words.count < before
    var again = true
    while again {
      again = false
      let lower = words.map(clean).joined(separator: " ").lowercased()
      for p in fillerPrefixes where lower == p || lower.hasPrefix(p + " ") {
        let n = p.split(separator: " ").count
        if words.count > n {
          words.removeFirst(n)
          stripped = true
          again = true
        }
        break
      }
    }
    var meaningful = words.map(clean).filter { !$0.isEmpty }
    let content = meaningful.filter { !functionWords.contains($0.lowercased()) }
    if !content.isEmpty { meaningful = content }
    guard let first = meaningful.first else { return clipWords(flat, max: max) }
    if first.count > max { return clipWords(first, max: max) }
    var out = [first]
    for w in meaningful.dropFirst() where out.count < 3 {
      if (out + [w]).joined(separator: " ").count > max { break }
      out.append(w)
    }
    var name = out.joined(separator: " ")
    if stripped, let c = name.first, c.isLowercase { name = c.uppercased() + name.dropFirst() }
    return name
  }

  /// Przycina na granicy słowa (gdy jest w drugiej połowie), wielokropek na końcu; bez wiszącej interpunkcji.
  public static func clip(_ s: String, max: Int) -> String {
    guard s.count > max, max > 1 else { return s }
    var head = String(s.prefix(max - 1))
    if let sp = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: sp) >= max / 2 {
      head = String(head[..<sp])
    }
    while let l = head.last, ",;:–—-(".contains(l) || l == " " { head.removeLast() }
    return head + "…"
  }
}

/// Element strony śledzonych pod kursorem: `id` pozycji (agent, grupa) albo znaku końca, rodzaj i środek w oknie.
public struct WidgetWingHover: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// Wiersz śledzonych albo mała kropka śledzonego (`WidgetFollowItem.id`).
    case follow(String)
    /// Znak końca ważnego workflowu (duży albo mała kropka obejrzanego).
    case end(String)
  }

  public var target: Target
  /// Środek elementu w układzie okna panelu (pt) — tam staje etykieta.
  public var x: CGFloat
  /// Najwięcej znaków etykiety, jakie mieści okno panelu (`WidgetWingLabel.maxChars(width:)`); nil = `WidgetWingLabel.max`.
  public var maxChars: Int?

  public init(target: Target, x: CGFloat, maxChars: Int? = nil) {
    self.target = target
    self.x = x
    self.maxChars = maxChars
  }

  /// Element pasa i (dla wierszy) numer wiersza → cel etykiety; nil = śpiąca Glauka i inne bez etykiety.
  public static func target(_ item: WidgetBandItem, row: Int = 0) -> Target? {
    switch item {
    case let .followRows(lines, _): return lines.indices.contains(row) ? .follow(lines[row].id) : nil
    case let .endMark(id, _, _, _): return .end(id)
    case let .loser(_, target):
      switch target {
      case let .agent(id), let .group(id), let .tab(id): return .follow(id)
      case let .workflowEnd(id): return .end(id)
      }
    default: return nil
    }
  }
}

/// Etykieta pod pasem (najechanie na stronę śledzonych albo na kropkę grupy): kto i co się dzieje, jednym zdaniem.
public enum WidgetWingLabel {
  /// Tekst etykiety dla elementu pod kursorem; nil = nic do powiedzenia (pozycja zniknęła z migawki).
  public static func text(_ h: WidgetWingHover, follow: WidgetFollowState, model m: WidgetModel) -> String? {
    switch h.target {
    case let .follow(id): return follow.item(id).map { self.follow($0, model: m, max: h.maxChars ?? max) }
    case let .end(id): return m.workflowEnds?.first { $0.id == id }.map { end($0) }
    }
  }

  /// Najwięcej znaków etykiety (≈ 330 pt w 13 pt).
  public static let max = 56
  /// Średnia szerokość znaku Inter Tight 13 pt z zapasem (pt): 56 znaków ≈ 330 pt.
  public static let charWidth: CGFloat = 6
  /// Kapsuła: 8 pt wcięcia z obu stron, 2 pt obwódki, 4 pt marginesu od krawędzi okna z obu stron.
  public static let chrome: CGFloat = 8 * 2 + 2 + 4 * 2

  /// Ile znaków etykiety mieści okno panelu o szerokości `width` (podpis ucina się po pełnej pozycji, gdy
  /// kapsuła nie mieści się w oknie); nigdy więcej niż `max`, nigdy mniej niż 12.
  public static func maxChars(width: CGFloat) -> Int {
    Swift.min(max, Swift.max(12, Int(((width - chrome) / charWidth).rounded(.down))))
  }

  /// Słowo stanu (kolor kropki słowami): bursztyn = czeka, czerwień = utknął, pomarańcz = pracuje, zieleń = skończył,
  /// szary = bezczynny.
  /// `codex`: śledzona sesja Codexa czeka na odpowiedź w Codexie („waiting in Codex”).
  public static func stateWord(_ s: WidgetTabState, codex: Bool = false) -> String {
    switch s {
    case .needs: return codex ? "waiting in Codex" : "waiting for you"
    case .stuck: return "stuck"
    case .working: return "working"
    case .done: return "finished"
    case .idle: return "idle"
    }
  }

  /// Pozycja śledzona: postęp workflowu („Deck · phase 2 of 4 · 5/11 agents”), zadania („Invoices · Parse PDF · 3/5”),
  /// inaczej stan słowami („Following: Deck — working”).
  public static func follow(_ it: WidgetFollowItem, model m: WidgetModel, max: Int = WidgetWingLabel.max) -> String {
    let name = it.name.isEmpty ? (it.kind == .agent ? "Agent" : "Group") : it.name
    guard it.present else { return WidgetLineText.clip("Following: \(name) — not open", max: max) }
    let row = m.rows[it.kind == .agent ? it.id : (it.urgentId ?? "")]
    // biegnące, potem nieobejrzane końce („Deck · build 3/3 · lint 2/5 · review ✓”),
    // ucięte po pełnej pozycji z „+N”.
    if it.kind == .agent, it.state != .needs, let st = WidgetWorkflowStack.stack(row, ends: m.workflowEnds) {
      return WidgetWorkflowStack.caption(agent: name, minis: st, max: max)
    }
    if let p = it.progress, it.state != .needs {
      var parts = [name]
      switch p.kind {
      case .workflow:
        // Znak mówi, czym jest: „Workflow running · <nazwa workflowu> · phase 1 of 2”.
        let wf = WidgetWorkflowStack.run(it, model: m) ?? row.flatMap { WidgetModel.focusWorkflow($0, now: m.daemonNow) }
        var tail: String?
        if let wf {
          if let c = wf.currentPhase, !wf.phases.isEmpty { tail = "phase \(c) of \(wf.phases.count)" }
          else if wf.total > 0 { tail = "\(wf.done)/\(wf.total) agents" }
        } else if let l = p.label {
          tail = "phase \(l.replacingOccurrences(of: "/", with: " of "))"
        }
        // Nazwa skraca się całymi słowami tak, by stan („phase 1 of 2”) zawsze się zmieścił.
        let wfName = WidgetLineText.flatten(wf?.name ?? "")
        let room = Swift.min(32, Swift.max(8, max - runningWord.count - 3 - (tail.map { $0.count + 3 } ?? 0)))
        parts = [runningWord, wfName.isEmpty ? WidgetLineText.name(name, max: room) : workflowName(wfName, max: room)]
          + (tail.map { [$0] } ?? [])
      case .tasks:
        if let cur = row?.tasks?.current, !cur.isEmpty { parts.append(WidgetLineText.sentence(cur, max: 28)) }
        if let l = p.label { parts.append(l) }
      }
      if parts.count > 1 { return WidgetLineText.clip(parts.joined(separator: " · "), max: max) }
    }
    let codex = it.kind == .agent && row?.waitsInCodex == true
    return WidgetLineText.clip("Following: \(name) — \(stateWord(it.state, codex: codex))", max: max)
  }

  static let runningWord = "Workflow running"

  /// Nazwa workflowu (często „slowo-slowo-slowo”) do `max` znaków: cięta na granicy członu (spacja, „-”, „_”), nigdy
  /// w środku członu; bez żadnej granicy — krótka nazwa jak dotąd.
  static func workflowName(_ s: String, max: Int) -> String {
    guard s.count > max else { return s }
    let head = String(s.prefix(Swift.max(1, max - 1)))
    guard let cut = head.lastIndex(where: { $0 == " " || $0 == "-" || $0 == "_" }), cut > head.startIndex else {
      return WidgetLineText.name(s, max: max)
    }
    return String(head[..<cut]) + "…"
  }

  /// Znak końca workflowu słowami: „Workflow finished · Deck”, „Workflow failed · Deck”; bez nazwy samo
  /// „Workflow finished”.
  public static func end(_ e: WidgetWorkflowEnd) -> String {
    let word = e.failed ? "Workflow failed" : "Workflow finished"
    let n = WidgetLineText.flatten(e.name)
    return WidgetLineText.clip(n.isEmpty ? word : "\(word) · \(workflowName(n, max: max - word.count - 3))", max: max)
  }

  /// Kropka grupy (tab, projekt): „Backlog — waiting for you”; śledzona z przedrostkiem „Following:”.
  public static func group(name: String, state: WidgetTabState, followed: Bool) -> String {
    let n = name.isEmpty ? "Group" : name
    return WidgetLineText.clip("\(followed ? "Following: " : "")\(n) — \(stateWord(state))", max: max)
  }
}
