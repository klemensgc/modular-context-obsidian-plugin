// Rozłożona karta pod wcięciem (pytanie z opcjami, zgoda na polecenie) w języku powierzchni: słowo stanu w wierszu
// tytułu, polecenie w wierszach po tyle znaków, ile mieści skorupa, linia klawiszy, trasa klawiszy i kliknięć w linię
// klawiszy oraz uzbrojenie karty, która pojawiła się albo zmieniła pod kursorem. Czysta logika; rysuje
// `Widget/OpenLineView.swift`.
//
// Zgoda: `Allow` (przycisk i `↵`) jest tylko wtedy, gdy karta pokazuje całe polecenie, które zostanie zatwierdzone:
// mieści się w trzech wierszach, usługa go nie przycięła (`truncated`) i nie ma w nim znaków, których nie widać.
// Inaczej w miejscu `Allow` stoi `Open terminal` (tam widać całość), a `Deny` zostaje. Zgoda Codexa dla polecenia
// uciętego przez usługę (`answerInCodex`): zamiast polecenia jedno zdanie, bez `Allow`, sam `Deny`.
//
// Wiersze liczy się w kolumnach kroju mono, nie w znakach: znak szeroki (East Asian Wide i Fullwidth) zajmuje dwie
// kolumny, emoji trzy (rysuje go krój zastępczy szerzej niż dwie kolumny), znak spoza pism o znanej szerokości też
// trzy. Znaki łączone (litera z akcentem, emoji z modyfikatorem) liczą się jako jeden znak. Ostatnie słowo ma pomiar
// prawdziwym krojem (`verified`): wiersz szerszy od miejsca odbiera `Allow`, więc karta nigdy nie zatwierdza wiersza
// ściśniętego albo uciętego na ekranie.
import CoreGraphics
import Foundation

public enum WidgetOpenCard {
  /// Słowo przy `↵` (nazwa podświetlonej opcji) najwyżej tyle znaków.
  public static let enterWordMax = 12

  // MARK: wiersz tytułu

  /// Słowo stanu po nazwie agenta (bursztyn): pytanie albo zgoda.
  public static func stateWord(_ c: WidgetOpenLine.Content) -> String {
    switch c {
    case .question: return "asks"
    case .permission: return "needs approval"
    case .appAsk: return AppAskFace.stateWord
    }
  }

  // MARK: polecenie

  /// Polecenie w karcie zgody: wiersze do narysowania, pełna treść (dymek) i czy widać dokładnie to, co zostanie
  /// zatwierdzone.
  public struct Command: Equatable, Sendable {
    public var lines: [String]
    public var full: String
    public var fullyShown: Bool
    /// Zgoda Codexa dla polecenia uciętego przez usługę: `lines` niesie jedno zdanie, karta nie ma `Allow`.
    public var answerInCodex = false
    /// Szerokość wiersza polecenia (pt), do której łamano wiersze; nil = nieznana (pomiar wtedy odbiera `Allow`).
    public var lineWidth: CGFloat?
    /// Sesja z aplikacji Codex (bez terminala): przycisk do miejsca odpowiedzi mówi „Open Codex”, nie „Open terminal”.
    public var inCodexApp = false
  }

  /// Ile kolumn mieści wiersz polecenia w liście o szerokości `listWidth` (skorupa bez krawędzi 2 × 14 pt): za kolumną
  /// znaku, krój mono 12 pt o szerokości kolumny `cellWidth`. Skorupa 360 pt i JetBrains Mono: 44 kolumny.
  public static func commandChars(listWidth: CGFloat, cellWidth: CGFloat? = nil) -> Int {
    let cw = max(1, cellWidth ?? SurfaceTokens.charWidth)
    return max(8, Int(((listWidth - SurfaceTokens.signColumn) / cw).rounded(.down)))
  }

  /// Polecenie dla listy o szerokości `listWidth` (wiersze w kolumnach `cellWidth`, szerokość wiersza do pomiaru).
  public static func command(_ p: WidgetPermission, listWidth: CGFloat, cellWidth: CGFloat? = nil) -> Command {
    var c = command(p, chars: commandChars(listWidth: listWidth, cellWidth: cellWidth))
    c.lineWidth = listWidth - SurfaceTokens.signColumn
    return c
  }

  /// Ile kolumn kroju mono zajmuje znak (grafem). Jedna: pisma, które krój rysuje w swojej kolumnie (łacina, greka,
  /// cyrylica, interpunkcja, strzałki, ramki). Dwie: East Asian Wide i Fullwidth. Trzy: emoji i wszystko inne, czego
  /// szerokości nie znamy (krój zastępczy bywa szerszy) — wtedy wiersz jest krótszy, nigdy szerszy niż miejsce.
  public static func cells(_ ch: Character) -> Int {
    let scalars = Array(ch.unicodeScalars)
    guard let base = scalars.first else { return 0 }
    if scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F })
      || (scalars.count > 1 && base.properties.isEmoji && !base.isASCII) {
      return 3
    }
    let v = base.value
    if narrow.contains(where: { $0.contains(v) }) { return 1 }
    if wide.contains(where: { $0.contains(v) }) { return 2 }
    return 3
  }

  /// Kolumny całego tekstu (suma `cells`).
  public static func cells(_ s: Substring) -> Int { s.reduce(0) { $0 + cells($1) } }

  private static let narrow: [ClosedRange<UInt32>] = [
    0x20...0x7E, 0xA0...0x2FF, 0x370...0x3FF, 0x400...0x52F, 0x1E00...0x1FFF, 0x2010...0x2027, 0x2030...0x205E,
    0x2070...0x209F, 0x20A0...0x20C0, 0x2100...0x214F, 0x2190...0x23FF, 0x2500...0x25FF, 0x2600...0x27BF,
    0xFFFD...0xFFFD,
  ]
  private static let wide: [ClosedRange<UInt32>] = [
    0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
    0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF00...0xFF60,
    0xFFE0...0xFFE6, 0x20000...0x2FFFD, 0x30000...0x3FFFD,
  ]

  /// Ostatnie słowo pomiaru: `measure` podaje szerokość wiersza narysowanego tym samym krojem co karta. Gdy którykolwiek
  /// wiersz jest szerszy od `lineWidth` (albo szerokość jest nieznana), karta nie pokazuje polecenia w całości:
  /// `fullyShown` = false, a w miejscu `Allow` stoi `Open terminal`.
  public static func verified(_ c: Command, measure: (String) -> CGFloat) -> Command {
    guard c.fullyShown else { return c }
    var out = c
    guard let w = c.lineWidth, w > 0 else { out.fullyShown = false; return out }
    if c.lines.contains(where: { measure($0) > w + 0.01 }) { out.fullyShown = false }
    return out
  }

  /// Znaki, których nie widać albo które zmieniają kolejność wyświetlania (sterujące, kierunek pisma, zerowej
  /// szerokości). Nowa linia i tabulator są widoczne (nowy wiersz, odstęp).
  static let hidden: CharacterSet = {
    var s = CharacterSet.controlCharacters
    s.remove(charactersIn: "\n\t")
    s.insert(charactersIn: "\u{00AD}\u{061C}\u{115F}\u{1160}\u{180E}\u{2028}\u{2029}\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}"
      + "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2060}\u{2061}\u{2062}\u{2063}\u{2064}\u{2066}\u{2067}\u{2068}\u{2069}"
      + "\u{3164}\u{FEFF}\u{FFA0}")
    return s
  }()

  /// Polecenie `Bash npm run build` w wierszach po `chars` kolumn (łamane na spacji, inaczej twardo), najwyżej
  /// `WidgetLineLayout.maxCommandLines`. Dłuższe: pierwsze wiersze bez ostatniego i koniec polecenia po `…` (cięcie
  /// w środku); wtedy `fullyShown` = false.
  public static func command(_ p: WidgetPermission, chars: Int) -> Command {
    var c = wrapped(p, chars: chars)
    c.inCodexApp = p.inCodexApp
    return c
  }

  private static func wrapped(_ p: WidgetPermission, chars: Int) -> Command {
    let raw = p.tool.isEmpty ? p.command : "\(p.tool) \(p.command)"
    if p.answerInCodex {
      return Command(lines: [WidgetPermission.tooLongCodexText], full: raw, fullyShown: false, answerInCodex: true)
    }
    var invisible = false
    let shown = String(String.UnicodeScalarView(raw.unicodeScalars.map { u -> Unicode.Scalar in
      if hidden.contains(u) { invisible = true; return "\u{FFFD}" }
      return u == "\t" ? " " : u
    }))
    let all = wrap(shown, chars: max(1, chars))
    let maxLines = WidgetLineLayout.maxCommandLines
    if all.count <= maxLines {
      return Command(lines: all, full: shown, fullyShown: !p.truncated && !invisible)
    }
    var tail = Substring(all.last!)
    while tail.count > 1, cells(tail) > max(1, chars - 1) { tail = tail.dropFirst() }
    return Command(lines: Array(all.prefix(maxLines - 1)) + [SurfaceYield.ellipsis + tail], full: shown, fullyShown: false)
  }

  /// Wiersze po najwyżej `chars` kolumn (`cells`). Każda nowa linia zaczyna wiersz; dłuższy akapit łamie się po
  /// ostatniej spacji w wierszu (spacja zostaje na końcu wiersza), a bez spacji twardo. Żaden znak nie ginie; znak
  /// szerszy niż cały wiersz stoi sam w swoim wierszu (pomiar `verified` odbierze wtedy `Allow`).
  static func wrap(_ s: String, chars: Int) -> [String] {
    var out: [String] = []
    for para in s.split(separator: "\n", omittingEmptySubsequences: false) {
      var rest = Substring(para)
      if rest.isEmpty { out.append(""); continue }
      while cells(rest) > chars {
        // Najdłuższy początek, który mieści się w `chars` kolumnach (co najmniej jeden znak).
        var end = rest.startIndex
        var used = 0
        while end < rest.endIndex {
          let w = cells(rest[end])
          if used + w > chars, end > rest.startIndex { break }
          used += w
          end = rest.index(after: end)
          if used >= chars { break }
        }
        let head = rest[..<end]
        if end < rest.endIndex, let sp = head.lastIndex(of: " "), sp > head.startIndex {
          let cut = rest.index(after: sp)
          out.append(String(rest[..<cut]))
          rest = rest[cut...]
        } else {
          out.append(String(head))
          rest = rest[end...]
        }
      }
      if !rest.isEmpty { out.append(String(rest)) }
    }
    return out.isEmpty ? [""] : out
  }

  // MARK: linia klawiszy

  /// Linia klawiszy rozłożonej karty. `picked` = zaznaczone opcje wyboru wielokrotnego, `recording` = trwa dyktowanie
  /// odpowiedzi dla tego agenta (`voiceLine` = częściowa transkrypcja albo notka mikrofonu).
  public static func keyLine(_ open: WidgetOpenLine, command: Command? = nil, picked: Int = 0, recording: Bool = false,
                             voiceLine: String? = nil) -> GlaukaKeyLine {
    let later = GlaukaSurface.Key("esc", "later")
    switch open.content {
    case let .question(q):
      if q.inTerminal { return GlaukaKeyLine([GlaukaSurface.Key("", WidgetLines.answerInTerminal)]) }
      switch open.row.send {
      case .sending?: return GlaukaKeyLine([GlaukaSurface.Key("", "sending…", tone: .muted)])
      case .sent?: return GlaukaKeyLine([GlaukaSurface.Key("", "✓ answer sent")])
      case let .failed(t)?: return GlaukaKeyLine([GlaukaSurface.Key("", t, tone: .failed), later], speak(q))
      case nil: break
      }
      if recording {
        let heard = voiceLine.flatMap { $0.isEmpty ? nil : $0 } ?? "listening…"
        return GlaukaKeyLine([GlaukaSurface.Key("⌘D", "send"), GlaukaSurface.Key("", heard, tone: .waiting)])
      }
      if q.multi {
        let send: [GlaukaSurface.Key] = picked > 0 ? [GlaukaSurface.Key("", "send \(picked)")] : []
        return GlaukaKeyLine(send + [later], speak(q))
      }
      guard q.answerable, let first = q.options.first else { return GlaukaKeyLine([later], speak(q)) }
      let n = q.options.count
      return GlaukaKeyLine([GlaukaSurface.Key(n == 1 ? "1" : "1–\(min(9, n))", "pick"),
                            GlaukaSurface.Key("↵", SurfaceYield.cut(first.label, to: enterWordMax)), later], speak(q))
    case .permission:
      // Gdy polecenie nie mieści się na karcie, terminal otwiera już lewy przycisk: linia klawiszy go nie powtarza.
      // Zgoda Codexa bez `Allow` nie ma lewego przycisku, więc `open terminal` zostaje.
      let terminal = approveAction(command) == .terminal && command != nil ? [] : [GlaukaSurface.Key("", "open terminal")]
      switch open.row.send {
      case let .sent(o)?: return GlaukaKeyLine([GlaukaSurface.Key("", o == 1 ? "✓ allowed" : "denied")])
      case .sending?: return GlaukaKeyLine([GlaukaSurface.Key("", "sending…", tone: .muted)])
      case let .failed(t)?: return GlaukaKeyLine([GlaukaSurface.Key("", t, tone: .failed), later], terminal)
      case nil: return GlaukaKeyLine([later], terminal)
      }
    case .appAsk:
      // Pytanie aplikacji nie ma klawiszy: tylko przycisk i „Not now” na karcie.
      return GlaukaKeyLine([])
    }
  }

  private static func speak(_ q: WidgetAgentQuestion) -> [GlaukaSurface.Key] {
    q.steps > 1 ? [] : [GlaukaSurface.Key("⌘D", "speak")]
  }

  // MARK: podpowiedzi klawiszy

  /// Skróty na karcie tylko wtedy, gdy klawisze naprawdę do niej trafiają (`keyed` = skorupa ma fokus klawiatury).
  /// Panel wcięcia dziś klawiatury nie bierze (`NotchPanel.canBecomeKey` = false), więc bez fokusu przyciski mają same
  /// słowa, a linia klawiszy tylko pozycje działające kliknięciem, bez znaków klawiszy — `↵` wciśnięty za podpowiedzią
  /// trafiłby do aplikacji pod spodem. Z fokusem wygląd kadru B7: skrót w przycisku i pełna linia klawiszy.
  public struct Hints: Equatable, Sendable {
    /// Skrót w lewym przycisku zgody i w `Deny`; nil = przycisk z samym słowem.
    public var approveKey: String?
    public var denyKey: String?
    public var line: GlaukaKeyLine
    /// Słowo pozycji pokazanej bez znaku klawisza → klawisz, którego trasą idzie klik (`later` → `esc`, głos → `⌘D`).
    public var clickNames: [String: String]

    /// Nazwa pozycji linii dla `route` przy kliku.
    public func name(_ k: GlaukaSurface.Key) -> String {
      k.key.isEmpty ? (clickNames[k.word] ?? k.word) : k.key
    }
  }

  public static func hints(_ open: WidgetOpenLine, command: Command? = nil, picked: Int = 0, recording: Bool = false,
                           voiceLine: String? = nil, keyed: Bool) -> Hints {
    let full = keyLine(open, command: command, picked: picked, recording: recording, voiceLine: voiceLine)
    if keyed { return Hints(approveKey: "↵", denyKey: "⌘⌫", line: full, clickNames: [:]) }
    var names: [String: String] = [:]
    func clickable(_ keys: [GlaukaSurface.Key]) -> [GlaukaSurface.Key] {
      keys.compactMap { k in
        switch k.key {
        case "": return k
        case "esc", "⌘D":
          names[k.word] = k.key
          return GlaukaSurface.Key("", k.word, tone: k.tone)
        // Cyfry i `↵` opcji: bez klawiatury opcję wybiera klik w jej wiersz.
        default: return nil
        }
      }
    }
    let line = GlaukaKeyLine(clickable(full.left), clickable(full.right))
    return Hints(approveKey: nil, denyKey: nil, line: line, clickNames: names)
  }

  // MARK: przyciski zgody

  /// Co robi lewy przycisk karty zgody (i `↵`): `Allow` tylko przy całym poleceniu na karcie (`fullyShown`), inaczej
  /// terminal; zgoda Codexa dla polecenia uciętego przez usługę: nil = lewego przycisku nie ma (sam `Deny`). Bez
  /// polecenia z budowy treści: terminal. Ta sama decyzja dla przycisku w widoku i dla `↵`.
  public static func approveAction(_ c: Command?) -> Action? {
    guard let c else { return .terminal }
    if c.answerInCodex { return nil }
    return c.fullyShown ? .allow : .terminal
  }

  /// Tytuł lewego przycisku karty zgody: `Allow`, `Open terminal` (`Open Codex` dla sesji z aplikacji Codex, gdzie
  /// ten sam przycisk otwiera rozmowę w aplikacji) albo nil (przycisku nie ma).
  public static func approveTitle(_ c: Command) -> String? {
    switch approveAction(c) {
    case .allow?: return "Allow"
    case .terminal?: return c.inCodexApp ? "Open Codex" : "Open terminal"
    default: return nil
    }
  }

  // MARK: trasa klawiszy i kliknięć w linię klawiszy

  /// Co robi klawisz albo klik w pozycję linii klawiszy.
  public enum Action: Equatable, Sendable {
    /// Opcja pytania (od 0) z jednym wyborem: wysyła odpowiedź.
    case option(Int)
    /// Wybór wielokrotny: wysyła zaznaczone.
    case sendPicked
    case allow
    case deny
    /// Odkłada kartę (z powrotem do listy); niczego nie odmawia.
    case later
    /// Dyktowanie odpowiedzi (start albo koniec i wysyłka).
    case speak
    /// Terminal agenta.
    case terminal
    case none
  }

  /// Klawisz fizyczny → nazwa pozycji (`"1"`…`"9"`, `↵`, `esc`, `⌘⌫`, `⌘D`); nil = klawisz bez znaczenia w karcie.
  public static func keyName(keyCode: UInt16, command: Bool) -> String? {
    let digits: [UInt16: String] = [18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
                                    83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9"]
    switch keyCode {
    case 36, 76: return command ? nil : "↵"
    case 53: return "esc"
    case 51: return command ? "⌘⌫" : nil
    case 2: return command ? "⌘D" : nil
    default: return command ? nil : digits[keyCode]
    }
  }

  /// Trasa jednej pozycji: klawisz (`keyName`) albo klik w pozycję linii klawiszy (`key`, a dla pozycji bez klawisza
  /// jej słowo). Powtórzenie przytrzymanego klawisza nic nie robi. W trakcie wysyłki i po niej działa tylko `esc`.
  /// `Allow` tylko przy całym poleceniu na karcie (`command.fullyShown`); inaczej `↵` otwiera terminal.
  public static func route(_ key: String, open: WidgetOpenLine, command: Command? = nil, picked: Int = 0,
                           isRepeat: Bool = false) -> Action {
    // Pytanie aplikacji odpowiada się wyłącznie kliknięciem w przycisk karty: żaden klawisz (`↵`, spacja, cyfry, `⌘↵`,
    // `esc`) ani pozycja linii klawiszy nic nie robi, także przy otwartym polu „+”.
    if case .appAsk = open.content { return .none }
    if isRepeat { return .none }
    if key == "esc" { return .later }
    let busy: Bool
    switch open.row.send {
    case .sending?, .sent?: busy = true
    default: busy = false
    }
    if key == "open terminal" || key == WidgetLines.answerInTerminal { return .terminal }
    if busy { return .none }
    switch open.content {
    case let .question(q):
      if q.inTerminal { return key == "↵" ? .terminal : .none }
      if key == "⌘D" { return q.steps > 1 ? .none : .speak }
      if q.multi { return key.hasPrefix("send ") && picked > 0 ? .sendPicked : .none }
      guard q.answerable else { return .none }
      if key == "↵" { return q.options.isEmpty ? .none : .option(0) }
      if let d = Int(key), d >= 1, d <= min(9, q.options.count) { return .option(d - 1) }
      return .none
    case .permission:
      switch key {
      case "↵": return approveAction(command) ?? .terminal
      case "⌘⌫": return .deny
      default: return .none
      }
    case .appAsk:
      return .none
    }
  }

  // MARK: tożsamość karty

  /// Co karta prosi zatwierdzić: wiersz, rodzaj, id prośby i treść. Zmiana którejkolwiek części to inna karta (zegar
  /// uzbrojenia od nowa); stan wysyłki i opis słowami jej nie zmieniają. nil = karty nie ma.
  public static func identity(_ open: WidgetOpenLine?) -> String? {
    guard let open else { return nil }
    let sep = "\u{1F}"
    switch open.content {
    case let .question(q):
      return (["q", open.row.id, q.requestId ?? "", q.text, q.multi ? "multi" : "one", String(q.steps)]
        + q.options.map(\.label)).joined(separator: sep)
    case let .permission(p):
      return ["p", open.row.id, p.requestId ?? "", p.tool, p.command, p.truncated ? "cut" : "whole",
              p.answerInCodex ? "codex" : "-"].joined(separator: sep)
    case let .appAsk(a):
      return ["a", open.row.id, a.id, open.ask?.contentKey ?? a.card].joined(separator: sep)
    }
  }

  // MARK: klawiatura skorupy

  /// Najmniejszy warunek, przy którym skorupa mogłaby wziąć klawiaturę: rozłożona karta i kursor stojący w niej od
  /// `autoOpenArmMs`. Panel wcięcia dziś klawiatury nie bierze wcale (`NotchPanel.canBecomeKey` = false).
  public static func takesKeyboard(card: Bool, cursorSinceMs: Int?, nowMs: Int) -> Bool {
    guard card, let t = cursorSinceMs else { return false }
    return nowMs - t >= WidgetLineTiming.autoOpenArmMs
  }
}

public extension WidgetOpenCard {
  /// Karta, którą uzbraja `WidgetOpenCardArm`: rozłożona karta albo karta najpilniejszego stojąca w liście, ale tylko
  /// przy rozwiniętej skorupie. Karta w liście ma Allow, Deny i kafle opcji, więc czeka na uzbrojenie tak samo.
  static func armedCard(_ lines: WidgetLinesBody?, expanded: Bool) -> WidgetOpenLine? {
    expanded ? lines?.open : nil
  }
}

/// Uzbrojenie rozłożonej karty. Karta, która pojawiła się pod kursorem albo zmieniła treść bez kliknięcia (inna karta,
/// inny agent, następna prośba tego samego agenta), przyjmuje odpowiedź — klik, klawisz, Allow, cyfrę — dopiero po
/// `autoOpenArmMs`; karta rozłożona kliknięciem od razu. Akcja na innym wierszu niż karta nie czeka.
public struct WidgetOpenCardArm: Equatable, Sendable {
  public private(set) var identity: String?
  public private(set) var rowId: String?
  /// Od kiedy liczy się uzbrojenie (nil = uzbrojona od razu).
  public private(set) var sinceMs: Int?

  public init() {}

  /// Karta na ekranie po przeliczeniu widoku (`WidgetOpenCard.identity`; nil = brak karty). `byClick` = użytkownik
  /// właśnie rozłożył ten wiersz kliknięciem. Zwraca true, gdy karta jest inna niż dotąd.
  @discardableResult
  public mutating func observe(_ identity: String?, nowMs: Int, byClick: Bool = false) -> Bool {
    guard identity != self.identity else { return false }
    self.identity = identity
    rowId = identity.flatMap { $0.split(separator: "\u{1F}", maxSplits: 2).dropFirst().first.map(String.init) }
    sinceMs = identity == nil || byClick ? nil : nowMs
    return identity != nil
  }

  /// Czy akcja na wierszu `rowId` może iść: karta tego wiersza po `autoOpenArmMs` od pojawienia się albo zmiany.
  public func armed(rowId id: String, nowMs: Int) -> Bool {
    guard id == rowId else { return true }
    return WidgetAutoOpen.armed(shownAtMs: sinceMs, now: nowMs)
  }
}

// MARK: - karta R2

/// Karta pytania i zgody pod wcięciem: nagłówek z kropką, nazwą i czasem, pytanie krojem zwykłym 15 pt
/// do trzech wierszy (dłuższe z „Show more”), opcje jako kafle z plakietką cyfry, zgoda z poleceniem krojem maszynowym
/// w bloku i dwie pigułki Allow / Deny. Wymiary tu, wysokość liczy `R2CardLayout.geometry`, widok rysuje w tych ramkach.
public enum R2CardLayout {
  /// Nagłówek karty: kropka, nazwa, słowo stanu, czas.
  public static let header: CGFloat = 30
  /// Margines wewnętrzny karty i odstęp między jej częściami.
  public static let pad: CGFloat = 12
  public static let gap: CGFloat = 10
  public static let radius: CGFloat = 14
  /// Odstęp karty od krawędzi skorupy (karta jest szersza od listy o 2 × 4 pt).
  public static let inset: CGFloat = 10
  /// Wiersz pytania (krój zwykły 15 pt) i przycisk „Show more” pod nim.
  public static let questionLine: CGFloat = 20
  public static let showMore: CGFloat = 20
  /// Pytanie po „Show more” najwyżej tyle wierszy (dalej przewijają się opcje).
  public static let questionFullMax = 14
  /// Kafel opcji: najmniej 36 pt, odstęp 6, plakietka 22 pt, promienie 10 / 6.
  public static let option: CGFloat = 36
  public static let optionGap: CGFloat = 6
  public static let optionPadV: CGFloat = 7
  public static let optionLead: CGFloat = 7
  public static let optionTrail: CGFloat = 10
  public static let optionLabelLine: CGFloat = 17
  public static let optionDescLine: CGFloat = 16
  public static let optionLines = 2
  public static let badge: CGFloat = 22
  public static let badgeGap: CGFloat = 9
  public static let optionRadius: CGFloat = 10
  public static let badgeRadius: CGFloat = 6
  /// Tytuł zgody („Allow Bash?”).
  public static let titleLine: CGFloat = 20
  /// Blok polecenia: wiersz krojem maszynowym 12 / 17, marginesy 10 × 8, promień 8.
  public static let commandLine: CGFloat = SurfaceTokens.bodyLeading
  public static let commandPadH: CGFloat = 10
  public static let commandPadV: CGFloat = 8
  public static let commandRadius: CGFloat = 8
  /// Rząd pigułek Allow / Deny i rząd stanu pod opcjami.
  public static let action: CGFloat = 30
  public static let footer: CGFloat = 28
  /// Szacunek znaków w wierszu (zanim kontroler zmierzy krojem): średnia szerokość znaku w pt.
  public static let questionChar: CGFloat = 8.2
  public static let labelChar: CGFloat = 7.0
  public static let descChar: CGFloat = 6.6

  /// Szerokość treści karty przy liście o szerokości `listWidth` (skorupa bez krawędzi 2 × 14 pt).
  public static func innerWidth(listWidth: CGFloat) -> CGFloat {
    listWidth + 2 * (SurfaceTokens.rowEdge - inset) - 2 * pad
  }

  /// Szerokość tekstu w kaflu opcji.
  public static func optionTextWidth(inner: CGFloat) -> CGFloat {
    inner - optionLead - badge - badgeGap - optionTrail
  }

  /// Szerokość wiersza polecenia w bloku.
  public static func commandWidth(inner: CGFloat) -> CGFloat { inner - 2 * commandPadH }

  /// Wysokość kafla: dwa marginesy, wiersze tytułu i opisu, najmniej 36 pt.
  public static func optionHeight(_ l: WidgetOptionLines) -> CGFloat {
    let text = optionLabelLine * CGFloat(max(1, l.label)) + (l.desc > 0 ? 1 + optionDescLine * CGFloat(l.desc) : 0)
    return max(option, 2 * optionPadV + text)
  }

  static func estimate(_ s: String, width: CGFloat, char: CGFloat, max m: Int) -> Int {
    WidgetLineLayout.estimateLines(s, perLine: max(8, Int(width / char)), max: m)
  }

  /// Geometria karty. `measure` = liczby wierszy zmierzone krojem w kontrolerze (nil = szacunek), `full` = użytkownik
  /// kliknął „Show more”, `dictation` = dodatek dyktowania włączony (mikrofon w karcie), `bodyMax` = miejsce na treść.
  public static func geometry(_ content: WidgetOpenLine.Content, row: WidgetListRow, listWidth: CGFloat,
                              cellWidth: CGFloat?, measure: WidgetCardMeasure?, full: Bool, dictation: Bool,
                              room: CGFloat) -> (card: WidgetCardGeometry, command: WidgetOpenCard.Command?) {
    let inner = innerWidth(listWidth: listWidth)
    var g = WidgetCardGeometry()
    var natural: CGFloat = 0
    var cmd: WidgetOpenCard.Command?
    switch content {
    case let .question(q):
      let all = measure?.questionLines ?? estimate(q.text, width: inner, char: questionChar, max: questionFullMax)
      g.questionMore = all > WidgetLineLayout.maxQuestionLines && !full
      g.questionLines = full ? min(questionFullMax, max(1, all)) : min(WidgetLineLayout.maxQuestionLines, max(1, all))
      let tw = optionTextWidth(inner: inner)
      g.optionLines = q.options.enumerated().map { i, o in
        if let m = measure?.options, i < m.count { return m[i] }
        return WidgetOptionLines(label: estimate(o.label, width: tw, char: labelChar, max: optionLines),
                                 desc: o.description.isEmpty ? 0
                                   : estimate(o.description, width: tw, char: descChar, max: optionLines))
      }
      g.options = g.optionLines.map(optionHeight)
      g.footer = q.inTerminal || q.multi || q.steps > 1 || row.send != nil || (dictation && q.answerable)
      g.dictation = dictation && q.answerable && !q.multi
      let opts = g.options.reduce(0, +) + optionGap * CGFloat(max(0, g.options.count - 1))
      let top = questionLine * CGFloat(g.questionLines) + (g.questionMore ? showMore : 0)
      let bottom = g.footer ? gap + footer : 0
      g.optionsHeight = opts
      natural = top + (g.options.isEmpty ? 0 : gap + opts) + bottom
      // Za mało miejsca: przewijają się tylko kafle.
      let chrome = header + pad
      if chrome + natural > room, !g.options.isEmpty {
        g.optionsHeight = max(option, opts - (chrome + natural - room))
        g.scrolls = true
        natural = top + gap + g.optionsHeight + bottom
      }
    case let .permission(p):
      let cw = commandWidth(inner: inner)
      var c = WidgetOpenCard.command(p, chars: max(8, Int((cw / max(1, cellWidth ?? SurfaceTokens.charWidth)).rounded(.down))))
      c.lineWidth = cw
      cmd = c
      g.commandLines = c.answerInCodex ? 1 : min(WidgetLineLayout.maxCommandLines, max(1, c.lines.count))
      natural = titleLine + gap + commandLine * CGFloat(g.commandLines) + 2 * commandPadV + gap + action
    case let .appAsk(a):
      let face = AppAskFace(id: a.id, name: "", hue: .amber, agentId: nil, sentence: AgentCopy.caller(a.caller),
                            card: a.card, button: a.button, notNow: AgentCopy.notNow, folder: AppAskFace.folder(a.folder),
                            expires: "", expiresAmber: false, armed: false)
      return appAskGeometry(face, listWidth: listWidth)
    }
    g.body = natural
    g.card = header + natural + pad
    return (g, cmd)
  }
}

public extension R2CardLayout {
  /// Pytanie aplikacji: zdanie o wołającym krojem 15 pt (wiersze po 20 pt), treść `card` krojem 13 pt (wiersze po
  /// 17 pt, cała, bez ucinania), szary wiersz folderu i rząd z „Not now” i przyciskiem.
  static let askCardLine: CGFloat = 17
  static let askCardChar: CGFloat = 6.6
  /// Szary wiersz folderu z odstępem 4 pt nad nim.
  static let askFolderLine: CGFloat = 22
  static let askSentenceGap: CGFloat = 6

  /// Geometria karty pytania aplikacji. Wiersze zmierzone krojem w kontrolerze (`face.cardLines`) mają pierwszeństwo
  /// przed szacunkiem.
  static func appAskGeometry(_ face: AppAskFace, listWidth: CGFloat) -> (card: WidgetCardGeometry, command: WidgetOpenCard.Command?) {
    let inner = innerWidth(listWidth: listWidth)
    var g = WidgetCardGeometry()
    let sentence = face.sentenceLines ?? estimate(face.sentence, width: inner, char: questionChar, max: 3)
    let card = face.cardLines ?? estimate(face.card, width: inner, char: askCardChar, max: 16)
    g.questionLines = max(1, sentence)
    g.commandLines = max(1, card)
    let natural = questionLine * CGFloat(g.questionLines) + askSentenceGap + askCardLine * CGFloat(g.commandLines)
      + (face.folder != nil ? askFolderLine : 0) + gap + action
    g.body = natural
    g.card = header + natural + pad
    return (g, nil)
  }
}

/// Liczby wierszy karty zmierzone krojem (kontroler, `NSString.boundingRect`).
public struct WidgetCardMeasure: Equatable, Sendable {
  /// Klucz pomiaru: agent i treść pytania (inna treść = nowy pomiar).
  public static func key(agentId: String, question q: WidgetAgentQuestion) -> String {
    ([agentId, q.text] + q.options.map { $0.label + "\u{1F}" + $0.description }).joined(separator: "\u{1E}")
  }

  /// Pytanie w całości (bez limitu trzech wierszy).
  public var questionLines: Int
  public var options: [WidgetOptionLines]
  public init(questionLines: Int, options: [WidgetOptionLines]) {
    self.questionLines = questionLines
    self.options = options
  }
}

/// Wiersze kafla opcji: tytuł i opis (0 = bez opisu), każde najwyżej `R2CardLayout.optionLines`.
public struct WidgetOptionLines: Equatable, Sendable {
  public var label: Int
  public var desc: Int
  public init(label: Int, desc: Int) {
    self.label = label
    self.desc = desc
  }
}

/// Geometria karty R2: co i w ilu wierszach rysuje widok.
public struct WidgetCardGeometry: Equatable, Sendable {
  public var questionLines = 0
  /// Pytanie dłuższe niż trzy wiersze: pod nim „Show more”.
  public var questionMore = false
  public var optionLines: [WidgetOptionLines] = []
  /// Wysokości kafli i wysokość ich obszaru (mniejsza od sumy, gdy kafle się przewijają).
  public var options: [CGFloat] = []
  public var optionsHeight: CGFloat = 0
  public var scrolls = false
  /// Rząd pod opcjami (stan wysyłki, „Send N”, odpowiedź w terminalu, mikrofon dyktowania).
  public var footer = false
  /// Mikrofon w karcie (tylko z dodatkiem dyktowania).
  public var dictation = false
  public var commandLines = 0
  /// Treść karty pod nagłówkiem (bez dolnego marginesu) i cała karta (nagłówek + treść + margines).
  public var body: CGFloat = 0
  public var card: CGFloat = 0
  public init() {}
}
