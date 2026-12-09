// Glauka na pulpicie — czysta logika (autopilot etap 1, pakiet F2-APP; projekt
// autopilota §3). Bez AppKit: (1) położenie pływającej sowy 40 × 43 pt na dowolnym ekranie —
// klucz układu ekranów, miejsce domyślne (prawy dolny róg ekranu głównego), dociśnięcie do ekranu i wypchnięcie spod
// skorupy widgetu, strona, w którą rozwija się pigułka i dymek (lustro przy krawędziach), cel upuszczenia na wcięciu;
// (2) pamięć: pozycja osobno dla każdego układu ekranów + „schowana” (przeżywa restart; JSON w UserDefaults
// aplikacji); (3) pozycje pigułki najechania i menu prawego kliku. Układ: punkty ekranu macOS (y w górę).
import CoreGraphics
import Foundation

// MARK: - ekrany

/// Ekran tak, jak widzi go logika położenia (`NSScreen` przepisuje aplikacja).
public struct GlaukaFloatScreen: Equatable, Sendable {
  /// Trwały identyfikator ekranu (`CGDirectDisplayID` albo UUID wyświetlacza) — klucz układu, bez rozdzielczości.
  public var id: String
  public var frame: CGRect
  /// Obszar bez paska menu i Docka.
  public var visible: CGRect
  public var isMain: Bool

  public init(id: String, frame: CGRect, visible: CGRect? = nil, isMain: Bool = false) {
    self.id = id
    self.frame = frame
    self.visible = visible ?? frame
    self.isMain = isMain
  }
}

/// Strona, w którą rozwija się pigułka (i pole) oraz dymek.
public struct GlaukaFloatOpening: Equatable, Sendable {
  /// Pigułka i pole po lewej stronie sowy (przy prawej krawędzi ekranu — lustro).
  public var pillLeft: Bool
  /// Dymek nad sową (przy dolnej krawędzi ekranu); inaczej pod nią.
  public var bubbleAbove: Bool

  public init(pillLeft: Bool, bubbleAbove: Bool) {
    self.pillLeft = pillLeft
    self.bubbleAbove = bubbleAbove
  }
}

/// Postać przy widgecie (`GlaukaPetController`): dom, cel upuszczenia na wcięcie i strefa omijania z jednej ramki,
/// tej, którą widget podaje postaci (`NotchShellFrames.figure`). Jedna ramka dla trzech decyzji, więc nie mogą się
/// rozjechać; ramka ma w spoczynku i po rozwinięciu te same krawędzie boczne, więc miejsce postaci się nie zmienia.
public struct GlaukaWidgetZone: Equatable, Sendable {
  /// Ramka od widgetu; nil = skorupa jeszcze nieznana.
  public var figure: CGRect?

  public init(figure: CGRect?) { self.figure = figure }

  /// Cel upuszczenia na wcięcie; nil = widget nie stoi na ekranie (`live` false) albo ramka nieznana.
  public func drop(live: Bool) -> CGRect? { live ? figure : nil }

  /// Strefy, których postać i dymek nie zasłaniają.
  public var avoid: [CGRect] { figure.map { [$0] } ?? [] }

  /// Dom przy widgecie (nil = ramka nieznana; wtedy róg ekranu z `restore`).
  public func home(_ screens: [GlaukaFloatScreen]) -> CGPoint? {
    guard let f = figure, let m = GlaukaFloatPlacement.main(screens) else { return nil }
    return GlaukaFloatPlacement.home(shellMinX: f.minX, bandBottom: m.visible.maxY)
  }

  /// Miejsce postaci poza przeciąganiem: zapis albo ostatnie miejsce, bez nich dom; zawsze dociśnięte spod ramki.
  public func place(saved: CGPoint?, screens: [GlaukaFloatScreen]) -> CGPoint {
    GlaukaFloatPlacement.restore(saved: saved ?? home(screens), screens: screens, avoid: avoid)
  }
}

public enum GlaukaFloatPlacement {
  /// Sowa (MINIMAL-A D4).
  public static let owl = CGSize(width: 52, height: 56)
  /// Odstęp od krawędzi obszaru ekranu i od skorupy widgetu.
  public static let margin: CGFloat = 8
  /// Miejsce domyślne: tyle od prawej i dolnej krawędzi obszaru ekranu głównego.
  public static let cornerInset: CGFloat = 24
  /// Pigułka / pole obok sowy: 6 pt odstępu + pole 300 pt.
  public static let sideNeed: CGFloat = 306
  /// Dymek pod sową potrzebuje co najmniej tyle (reszta się przewija).
  public static let bubbleNeed: CGFloat = 220
  /// Cel upuszczenia na wcięciu: pas powiększony o tyle w dół i na boki.
  public static let dropSlop: CGFloat = 24

  /// Klucz układu ekranów: posortowane identyfikatory (zmiana rozdzielczości nie zmienia klucza; odłączenie monitora —
  /// tak, i wtedy obowiązuje miejsce domyślne albo zapis dla tego układu).
  public static func layoutKey(_ screens: [GlaukaFloatScreen]) -> String {
    screens.map(\.id).sorted().joined(separator: "+")
  }

  public static func main(_ screens: [GlaukaFloatScreen]) -> GlaukaFloatScreen? {
    screens.first(where: \.isMain) ?? screens.first
  }

  /// Runda 3 (K1): dom postaci przy widgecie — lewa krawędź = lewa krawędź skorupy − 8 − 52, góra = dół pasa + 3
  /// (punkty ekranu, y w górę; `bandBottom` = dolna krawędź pasa).
  public static func home(shellMinX: CGFloat, bandBottom: CGFloat) -> CGPoint {
    CGPoint(x: shellMinX - margin - owl.width, y: bandBottom - 3 - owl.height)
  }

  /// Prawy dolny róg obszaru ekranu głównego; brak ekranów → (0, 0).
  public static func defaultOrigin(_ screens: [GlaukaFloatScreen]) -> CGPoint {
    guard let m = main(screens) else { return .zero }
    return CGPoint(x: m.visible.maxX - cornerInset - owl.width, y: m.visible.minY + cornerInset)
  }

  /// Ekran, na którym leży środek sowy; inaczej najbliższy; inaczej główny.
  public static func screen(for origin: CGPoint, _ screens: [GlaukaFloatScreen]) -> GlaukaFloatScreen? {
    let c = CGPoint(x: origin.x + owl.width / 2, y: origin.y + owl.height / 2)
    if let s = screens.first(where: { $0.frame.contains(c) }) { return s }
    return screens.min { distance(c, $0.frame) < distance(c, $1.frame) } ?? main(screens)
  }

  /// Sowa zawsze cała na obszarze swojego ekranu i nigdy pod skorupą widgetu (`avoid` = pas + skorupa, punkty ekranu).
  public static func clamp(_ origin: CGPoint, screens: [GlaukaFloatScreen], avoid: [CGRect] = []) -> CGPoint {
    guard let s = screen(for: origin, screens) else { return origin }
    var o = inside(origin, s.visible)
    for z in avoid where !z.isEmpty && rect(o).intersects(z.insetBy(dx: -margin, dy: -margin)) {
      // Wypchnięcie pod skorupę (skorupa wisi u góry ekranu, więc w dół jest zawsze miejsce).
      o.y = z.minY - margin - owl.height
      o = inside(o, s.visible)
    }
    return o
  }

  /// Miejsce po starcie / zmianie ekranów: zapis dla tego układu, gdy jego środek leży na którymś ekranie; inaczej
  /// prawy dolny róg ekranu głównego. Zawsze dociśnięte (`clamp`).
  public static func restore(saved: CGPoint?, screens: [GlaukaFloatScreen], avoid: [CGRect] = []) -> CGPoint {
    if let p = saved {
      let c = CGPoint(x: p.x + owl.width / 2, y: p.y + owl.height / 2)
      if screens.contains(where: { $0.frame.contains(c) }) { return clamp(p, screens: screens, avoid: avoid) }
    }
    return clamp(defaultOrigin(screens), screens: screens, avoid: avoid)
  }

  /// Strona pigułki i dymku: tam, gdzie jest miejsce. Sufit dymku nad sową to dół skorupy widgetu, gdy leży nad sową
  /// (dymek nie nachodzi na skorupę).
  public static func opening(_ origin: CGPoint, screens: [GlaukaFloatScreen], avoid: [CGRect] = []) -> GlaukaFloatOpening {
    guard let s = screen(for: origin, screens) else { return GlaukaFloatOpening(pillLeft: false, bubbleAbove: false) }
    let r = rect(origin)
    let right = s.visible.maxX - r.maxX, left = r.minX - s.visible.minX
    let pillLeft = right < sideNeed && left > right
    var ceiling = s.visible.maxY
    for z in avoid where !z.isEmpty && z.minX < r.maxX + sideNeed && z.maxX > r.minX - sideNeed && z.minY >= r.maxY {
      ceiling = min(ceiling, z.minY)
    }
    let below = r.minY - s.visible.minY, above = ceiling - r.maxY
    return GlaukaFloatOpening(pillLeft: pillLeft, bubbleAbove: below < bubbleNeed && above > below)
  }

  /// Sowa upuszczona na wcięcie (środek w pasie powiększonym o `dropSlop`) = schowaj do pasa.
  public static func isDrop(_ origin: CGPoint, band: CGRect) -> Bool {
    guard !band.isEmpty else { return false }
    let c = CGPoint(x: origin.x + owl.width / 2, y: origin.y + owl.height / 2)
    return band.insetBy(dx: -dropSlop, dy: -dropSlop).contains(c)
  }

  public static func rect(_ origin: CGPoint) -> CGRect { CGRect(origin: origin, size: owl) }

  private static func inside(_ o: CGPoint, _ v: CGRect) -> CGPoint {
    CGPoint(x: min(max(v.minX + margin, o.x), v.maxX - margin - owl.width),
            y: min(max(v.minY + margin, o.y), v.maxY - margin - owl.height))
  }

  private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
    let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
    return (dx * dx + dy * dy).squareRoot()
  }
}

// MARK: - pamięć (przeżywa restart)

public struct GlaukaFloatMemory: Codable, Equatable, Sendable {
  public struct Point: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ p: CGPoint) { x = Double(p.x); y = Double(p.y) }
    public var cg: CGPoint { CGPoint(x: x, y: y) }
  }

  /// Klucz układu ekranów → miejsce sowy (lewy dolny róg, punkty ekranu).
  public var positions: [String: Point] = [:]
  /// Schowana do pasa przez właściciela.
  public var hidden = false

  public init(positions: [String: Point] = [:], hidden: Bool = false) {
    self.positions = positions
    self.hidden = hidden
  }

  /// Najwyżej tyle układów (najstarsze nie mają kolejności — przy przepełnieniu zostaje bieżący i 15 innych).
  public static let maxLayouts = 16
  public static let defaultsKey = "glauka.float.v1"

  public func position(layout: String) -> CGPoint? { positions[layout]?.cg }

  public mutating func save(_ p: CGPoint, layout: String) {
    positions[layout] = Point(p)
    if positions.count > GlaukaFloatMemory.maxLayouts {
      for k in positions.keys.sorted() where k != layout && positions.count > GlaukaFloatMemory.maxLayouts {
        positions[k] = nil
      }
    }
  }

  public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

  /// Pobłażliwy odczyt: śmieci = pusta pamięć (widoczna, miejsce domyślne).
  public static func decode(_ data: Data?) -> GlaukaFloatMemory {
    guard let d = data, let m = try? JSONDecoder().decode(GlaukaFloatMemory.self, from: d) else { return GlaukaFloatMemory() }
    return m
  }

  public static func load(_ defaults: UserDefaults = .standard) -> GlaukaFloatMemory {
    decode(defaults.data(forKey: defaultsKey))
  }

  public func store(_ defaults: UserDefaults = .standard) { defaults.set(encoded(), forKey: GlaukaFloatMemory.defaultsKey) }
}

// MARK: - pigułka najechania i menu prawego kliku

public enum GlaukaFloatPillItem: String, Equatable, Sendable, CaseIterable {
  case talk, type, look, hide
  /// Bez Claude Code: napis „needs Claude” zamiast Write i Speak; klik pokazuje dymek z „Install Claude Code”.
  case needsClaude

  public var title: String { title(lookKey: GlaukaFloatFlags.defaultLookKey) }

  /// Słowo pozycji (bez skrótu): „Talk”, „Type”, „Look”, „Hide”.
  public var word: String {
    switch self {
    case .talk: return "Speak"
    case .type: return "Write"
    case .look: return "Look"
    case .hide: return "Hide"
    case .needsClaude: return NeedsClaude.label
    }
  }

  /// Skrót rysowany obok słowa (przygaszony mono; widget ma dolny próg 12 pt, `WidgetUI.minSize`); tylko Look i tylko gdy skrót nie jest Off (szlif Z4b).
  public func key(lookKey: String?) -> String? { self == .look ? lookKey : nil }

  /// „Look ⌥V”, przy skrócie Off samo „Look”.
  public func title(lookKey: String?) -> String {
    key(lookKey: lookKey).map { "\(word) \($0)" } ?? word
  }
}

public enum GlaukaFloatMenuItem: Equatable, Sendable {
  case talk
  /// „Look ⌥V” (szlif Z4d): widoczne na tych samych warunkach co w pigułce; `key` nil = skrót Off.
  case look(key: String?)
  /// Okno „Glauka's desk” (F4-APP).
  case openDesk
  case muteVoice(on: Bool)
  case hide

  public var title: String {
    switch self {
    case .talk: return "Talk"
    case let .look(key): return GlaukaFloatPillItem.look.title(lookKey: key)
    case .openDesk: return "Agent Gallery…"
    case .muteVoice: return "Mute voice"
    case .hide: return "Hide Glauka"
    }
  }

  public var enabled: Bool { true }

  /// Bez Claude Code Talk i Look są wyszarzone; Agent Gallery, wyciszenie i chowanie działają jak zawsze.
  public func enabled(needsClaude: Bool) -> Bool {
    guard needsClaude else { return enabled }
    switch self {
    case .talk, .look: return false
    case .openDesk, .muteVoice, .hide: return true
    }
  }
}

public enum GlaukaFloatFlags {
  /// Skrót Look, gdy ustawienia go nie podają (domyślny ⌥V).
  public static let defaultLookKey = "⌥V"
  /// Powrót z pasa na ostatnie miejsce (s).
  public static let returnDuration = 0.35

  /// Pozycje pigułki; `look` = usługa umie szkic (`loop.capability.draft`, szlif Z4a) — stara usługa: bez Look.
  /// Runda 3 (K1): obok postaci tylko „Write” i „Speak”; Look zostaje pod ⌥V i w menu prawego kliku.
  /// Bez Claude Code: „needs Claude” i Hide (sowa zostaje na pulpicie, nic nie wysyła).
  public static func pill(look: Bool, needsClaude: Bool = false) -> [GlaukaFloatPillItem] {
    needsClaude ? [.needsClaude, .hide] : [.type, .talk]
  }

  /// Menu prawego kliku; Look po Talk na tych samych warunkach co w pigułce (szlif Z4d).
  public static func menu(muted: Bool, look: Bool = false, lookKey: String? = defaultLookKey) -> [GlaukaFloatMenuItem] {
    (look ? [.talk, .look(key: lookKey)] : [.talk]) + [.openDesk, .muteVoice(on: muted), .hide]
  }

  /// Kapsuła wyboru ołówek | fala przy otwartej rozmowie: znika, gdy dymek odpowiedzi jest na ekranie — kolejne
  /// pytanie zaczyna klik w sowę (szlif Z12a).
  public static func showsChoice(hasReply: Bool) -> Bool { !hasReply }
}

// MARK: - linia podpowiedzi pod polem (makieta 02)

public enum GlaukaFloatHint {
  /// Słuchanie z kliknięcia albo pisanie po skasowanym nagraniu; nil = bez linii.
  public static func line(_ c: GlaukaConversation) -> String? {
    switch c.phase {
    case .recording where !c.autoTake: return "↵ send · esc cancel · type to write instead"
    case .typing where c.micOffByTyping: return "Mic is off while you type"
    default: return nil
    }
  }
}

// MARK: - pole „mów albo pisz”: tekst i ton w nagraniu (makieta 02, szlif Z11c)

public enum GlaukaInputTone: Equatable, Sendable {
  /// „Listening… or type” — przygaszone.
  case idle
  /// Słowa na żywo — zwykły tekst (`WidgetUI.tx`).
  case live
  /// „I can't hear you · <mikrofon>” — pomarańczowe.
  case warning
}

public enum GlaukaInputHint {
  public static let idle = "Listening… or type"

  public static func make(hearWarning: String?, heard: String?) -> (text: String, tone: GlaukaInputTone) {
    if let w = hearWarning { return (w, .warning) }
    if let h = heard?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { return (h, .live) }
    return (idle, .idle)
  }

  /// Segmenty przełącznika języka „PL EN” (Z11b): kolejność stała, aktywny = język wejścia.
  public static func langSegments(_ inputLang: String) -> [(label: String, on: Bool)] {
    [("PL", inputLang == "pl"), ("EN", inputLang != "pl")]
  }
}
