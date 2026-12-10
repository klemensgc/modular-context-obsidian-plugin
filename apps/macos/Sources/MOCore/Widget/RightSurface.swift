// Prawa powierzchnia pod wcięciem: jedno okno za prawą krawędzią skorupy z listą agentów wybranego Twojego Maca
// (wybór adresata szkicu). Czysta logika bez AppKit: położenie z geometrii skorupy i ekranu, wiersze listy, linia
// klawiszy, ruch kursora (↑↓ agent, ←→ Mac), wybór (`↵ pick`, który niczego nie wysyła) i odczyty usługi co 10 s.
// Rysuje `Widget/RightSurfacePanel.swift` (aplikacja).
//
// Zasady, których pilnuje (testy w `RightSurfaceTests`):
//   · powierzchnia stoi po prawej stronie skorupy, `shellGap` od niej, `bandGap` pod pasem i najmniej
//     `NotchMetrics.screenMargin` od krawędzi ekranu, szeroka 300…360 pt. Gdy obok skorupy tyle miejsca nie ma, staje pod
//     najniższą możliwą skorupą przy prawej krawędzi ekranu: nigdy po lewej stronie skorupy, nigdy na niej. Krawędź
//     skorupy jest liczona jak dla rozłożonej, więc rozkładanie skorupy nie przesuwa powierzchni;
//   · lista nie ma szkicu, wiersza pytania ani linii rozmowy: wiersze to tytuł, agenci, zdania stanu i inne Maki.
//     Szkic do agenta na innym Macu stoi po prawej tylko wtedy, gdy postać Glauki jest wyłączona (`RightDraft`, jedna
//     rzecz naraz z listą i podglądem); z postacią rysuje go jak dotąd lewa powierzchnia;
//   · „Ask for context” stoi tylko przy agencie, który przyjmuje prompt (`OwnContextPrompt.offered`), i otwiera szkic
//     z gotowym zdaniem; niczego nie wysyła;
//   · żaden wiersz nie wychodzi poza powierzchnię: długa lista agentów to okno wierszy wokół kursora (↑↓ i kółko je
//     przesuwają), a tytuł, pozostałe Maki i linia klawiszy stoją; wysokość liczy dokładnie to, co rysowane;
//   · linia klawiszy stoi tylko przy fokusie, a fokus ma jedna powierzchnia naraz (lewa albo prawa);
//   · `↵ pick` wybiera adresata szkicu po lewej i nie woła żadnej trasy wysyłki; klik w wiersz agenta to ten sam
//     jeden gest; klawisze okna idą jedną trasą (`RightSurfaceRoute`), która połyka powtórzenie `↵` i `esc`;
//   · nazwy z sieci przechodzą przez ten sam filtr co szkic (`OwnText.clean`).
import CoreGraphics
import Foundation

// MARK: - położenie

/// Skorupa i ekran w układzie AppKit (y w górę), z których liczy się miejsce prawej powierzchni.
public struct RightSurfaceAnchor: Equatable, Sendable {
  public var screen: CGRect
  /// Dolna krawędź pasa (y).
  public var bandBottom: CGFloat
  /// Prawa krawędź skorupy rozłożonej (`NotchGeometry.expandedShell`): stała przy rozkładaniu.
  public var shellRight: CGFloat
  /// Najniższe miejsce, do którego skorupa z listą albo kartą może urosnąć (sufit listy: `listCeiling`, najwyżej 80 %
  /// wysokości ekranu).
  public var shellFloor: CGFloat

  public init(screen: CGRect, bandBottom: CGFloat, shellRight: CGFloat, shellFloor: CGFloat) {
    self.screen = screen
    self.bandBottom = bandBottom
    self.shellRight = shellRight
    self.shellFloor = shellFloor
  }

  /// Z geometrii wcięcia i szerokości skrzydeł pasa (te same liczby, z których widget rysuje skorupę).
  public init(geometry g: NotchGeometry, leftWing: CGFloat, rightWing: CGFloat) {
    let shell = g.expandedShell(left: g.wingWidth(leftWing), right: g.wingWidth(rightWing))
    let tallest = g.expandedShell(bodyHeight: .greatestFiniteMagnitude, left: g.wingWidth(leftWing), right: g.wingWidth(rightWing))
    self.init(screen: g.screen.frame, bandBottom: g.screen.frame.maxY - g.bandHeight, shellRight: shell.maxX,
              shellFloor: tallest.minY)
  }
}

public enum RightSurfacePlacement {
  /// Margines od krawędzi ekranu: ten sam co skorupy.
  public static var screenMargin: CGFloat { NotchMetrics().screenMargin }

  /// Rozmiar powierzchni: zwykła karta (360 × ≤320) albo duży panel People (560 × 300…520, etap 3).
  public enum Size: Equatable, Sendable {
    case standard, people

    var width: CGFloat { self == .people ? SurfaceTokens.peopleWidth : SurfaceTokens.width }
    var minWidth: CGFloat { self == .people ? SurfaceTokens.peopleMinWidth : SurfaceTokens.minWidth }
    var minHeight: CGFloat { self == .people ? SurfaceTokens.peopleMinHeight : 0 }
    var maxHeight: CGFloat { self == .people ? SurfaceTokens.peopleMaxHeight : SurfaceTokens.maxHeight }
  }

  /// Prostokąt czarnej powierzchni (układ AppKit) dla treści o wysokości `height` (najwyżej `maxHeight` rozmiaru).
  /// `below` = powierzchnia stoi pod skorupą, bo obok niej nie mieści się `minWidth`.
  public static func frame(_ a: RightSurfaceAnchor, height: CGFloat, size: Size = .standard) -> (rect: CGRect, below: Bool) {
    let h = min(max(size.minHeight, height), size.maxHeight)
    let x = a.shellRight + SurfaceTokens.shellGap
    let room = a.screen.maxX - screenMargin - x
    if room >= size.minWidth {
      let top = a.bandBottom - SurfaceTokens.bandGap
      return (CGRect(x: x, y: top - h, width: min(size.width, room), height: h), false)
    }
    // Pod skorupą, przy prawej krawędzi ekranu: ta sama strona, nigdy na skorupie.
    let w = min(size.width, max(0, a.screen.width - 2 * screenMargin))
    let top = a.shellFloor - SurfaceTokens.shellGap
    return (CGRect(x: a.screen.maxX - screenMargin - w, y: top - h, width: w, height: h), true)
  }

  /// Okno prawej powierzchni: prostokąt czarnej powierzchni i szerokość treści albo nil, gdy okna nie ma. Okno stoi
  /// tylko wtedy, gdy powierzchnia jest widoczna, jest co pokazać (przyszła lista Twoich Maków), Multiplayer jest
  /// włączony (flaga i gest) i widget stoi na ekranie. Pusta czerń bez tytułu nie stoi nigdy.
  public static func window(_ s: RightSurface, multiplayer: Bool, anchor: RightSurfaceAnchor?) -> (rect: CGRect, width: CGFloat)? {
    guard s.visible, s.current != nil else { return nil }
    return window(height: { s.height(width: $0) }, multiplayer: multiplayer, anchor: anchor)
  }

  /// Okno dla treści o wysokości zależnej od szerokości (lista albo podgląd pracy): to samo miejsce i te same warunki.
  public static func window(height: (CGFloat) -> CGFloat, multiplayer: Bool, anchor: RightSurfaceAnchor?, size: Size = .standard)
    -> (rect: CGRect, width: CGFloat)?
  {
    guard multiplayer, let a = anchor else { return nil }
    let width = frame(a, height: 0, size: size).rect.width
    return (frame(a, height: height(width), size: size).rect, width)
  }
}

// MARK: - klawisze

/// Klawisz prawej powierzchni.
public enum RightKey: Equatable, Sendable { case up, down, left, right, pick, escape }

/// Modyfikatory zdarzenia klawisza w surowych bitach `NSEvent.ModifierFlags` (MOCore bez AppKit; zgodność bitów
/// pilnuje test).
public struct RightKeyFlags: OptionSet, Equatable, Sendable {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let capsLock = RightKeyFlags(rawValue: 1 << 16)
  public static let shift = RightKeyFlags(rawValue: 1 << 17)
  public static let control = RightKeyFlags(rawValue: 1 << 18)
  public static let option = RightKeyFlags(rawValue: 1 << 19)
  public static let command = RightKeyFlags(rawValue: 1 << 20)
  public static let numericPad = RightKeyFlags(rawValue: 1 << 21)
  public static let function = RightKeyFlags(rawValue: 1 << 23)
}

/// Co okno listy robi ze zdarzeniem klawisza.
public enum RightKeyRoute: Equatable, Sendable {
  /// Nie nasz klawisz: zdarzenie idzie dalej.
  case pass
  /// Nasz klawisz, ale nic się nie dzieje (powtórzenie przytrzymanego `↵` albo `esc`).
  case swallow
  case key(RightKey)
}

public enum RightSurfaceRoute {
  /// Jedna trasa klawiszy listy po prawej. Z ⌘, ⌥, ⌃ albo ⇧ żaden klawisz nie jest listy (skróty innych powierzchni
  /// idą dalej); bity strzałek i klawiatury numerycznej (`function`, `numericPad`) i Caps Lock nie przeszkadzają.
  /// `↵` i `esc` działają raz: powtórzenie przytrzymanego klawisza nic nie robi, więc jeden przytrzymany Enter nie
  /// wybiera adresata i zaraz potem nie trafia w szkic. Strzałki chodzą także z powtórzenia.
  public static func route(keyCode: UInt16, flags: RightKeyFlags, isRepeat: Bool) -> RightKeyRoute {
    guard flags.intersection([.command, .option, .control, .shift]).isEmpty else { return .pass }
    let k: RightKey
    switch keyCode {
    case 126: k = .up
    case 125: k = .down
    case 123: k = .left
    case 124: k = .right
    case 36, 76: k = .pick
    case 53: k = .escape
    default: return .pass
    }
    if isRepeat, k == .pick || k == .escape { return .swallow }
    return .key(k)
  }

  /// Kółko myszy albo gładzik (`scrollingDeltaY`, już z kierunkiem z ustawień systemu): o ile wierszy przesunąć okno
  /// listy i co zostaje do następnego zdarzenia. Gładzik (`precise`) liczy punkty, wiersz co `rowHeight`; kółko
  /// liczy linie, wiersz co linię. Ruch treści w dół (dodatnia delta) pokazuje wcześniejsze wiersze.
  public static func wheel(carry: CGFloat, delta: CGFloat, precise: Bool) -> (rows: Int, carry: CGFloat) {
    let step: CGFloat = precise ? SurfaceTokens.rowHeight : 1
    let total = carry + delta
    let n = Int((total / step).rounded(.towardZero))
    return (-n, total - CGFloat(n) * step)
  }

  /// Klik w pozycję linii klawiszy listy (klik nie jest powtórzeniem): `↑↓` = `↓`, `←→` = `→`.
  public static func click(_ k: GlaukaSurface.Key) -> RightKey? {
    switch k.key {
    case "↑↓": return .down
    case "←→": return .right
    case "↵": return .pick
    case "esc": return .escape
    default: return nil
    }
  }
}

// MARK: - lista Maków i agentów

/// Stan listy agentów jednego Maca z ostatniego odczytu `own/{peerId}/agents`.
public enum RightMacList: Equatable, Sendable {
  /// Odczyt jeszcze nie przyszedł.
  case loading
  case agents([OwnAgent])
  /// 403 `own-off`: tamten Mac nie przyjmuje promptów z tego (rola nienadana albo zdjęta).
  case ownOff
  /// 502 `unreachable`: Mac śpi albo jest poza siecią.
  case asleep

  /// Wynik odczytu. Brak odpowiedzi usługi i nieznana odmowa zostawiają poprzedni stan.
  public static func from(_ r: Result<[OwnAgent], MultiplayerCallError>, previous: RightMacList) -> RightMacList {
    switch r {
    case let .success(list):
      return .agents(list.map { a in
        var c = a
        c.name = OwnText.clean(a.name, 80)
        c.project = a.project.map { OwnText.clean($0, 80) }
        return c
      })
    case let .failure(.refused(status, code)):
      if status == 403 || code == "own-off" || code == "not-own-mac" || code == "unknown-peer" || code == "not-active" {
        return .ownOff
      }
      if status == 502 || code == "unreachable" { return .asleep }
      return previous
    case .failure(.unreachable), .failure(.badShape):
      return previous
    }
  }

  /// Wartość po prawej w wierszu Maca: liczba agentów albo stan.
  public var value: String {
    switch self {
    case .loading: return ""
    case let .agents(a): return a.isEmpty ? "no agents" : a.count == 1 ? "1 agent" : "\(a.count) agents"
    case .ownOff: return "isn’t taking prompts"
    case .asleep: return "asleep"
    }
  }
}

/// Twój Mac na liście: para, nazwa, znak z pasa i lista agentów.
public struct RightMac: Equatable, Sendable {
  public var peerId: String
  public var name: String
  /// Etykieta znaku (`1`, `2`…): kolejny numer w kolejności pasa, dopóki para nie ma własnej etykiety.
  public var label: String
  public var list: RightMacList

  public init(peerId: String, name: String, label: String, list: RightMacList = .loading) {
    self.peerId = peerId
    self.name = OwnText.clean(name, 40)
    self.label = label
    self.list = list
  }
}

/// Wiersz agenta (22 pt): kropka stanu, nazwa 600, projekt, słowo stanu po prawej.
public struct RightAgentRow: Equatable, Sendable {
  public var sid: String
  public var name: String
  public var project: String?
  public var word: String
  public var dot: WidgetTabState
  /// Do agenta da się pisać (Codex nie przyjmuje promptów z innego Maca): inaczej cały wiersz przygaszony.
  public var usable: Bool
  /// Kursor listy (podświetlenie przy fokusie).
  public var cursor: Bool
  /// Adresat otwartego szkicu (pierścień wokół kropki).
  public var ring: Bool
  /// Przy wierszu stoi „Ask for context” (agent przyjmuje prompt teraz).
  public var askable: Bool = false
}

/// Wiersz prawej powierzchni. Innych nie ma: szkic, wiersz pytania i linie rozmowy żyją po lewej.
public enum RightRow: Equatable, Sendable {
  /// Wiersz tytułu: nazwa Maca (600) po lewej, wartość i cichy przycisk „Hide from the notch” po prawej.
  case title(name: String, value: String)
  case agent(RightAgentRow)
  /// Zdanie stanu (17 pt), od kolumny znaku; `strong` = kolor tekstu, inaczej kolor wartości.
  case note(String, strong: Bool)
  /// Inny Twój Mac (22 pt): znak, nazwa, wartość po prawej; klik albo ←→ go rozwija.
  case mac(index: Int, label: String, name: String, value: String)
}

/// Co otwiera klik w znak Maca w pasie (ten sam znacznik „otwarte” co odpowiedź).
public enum RightSignMark: Equatable, Sendable { case none, working, needsApproval, answer, refused }
public enum RightOpens: Equatable, Sendable { case list, live, answer, refused }

/// Prawa powierzchnia: Maki, rozwinięty Mac, kursor, fokus i odczyty. Wątek główny.
public struct RightSurface: Equatable, Sendable {
  /// Odczyt listy co 10 s, dopóki powierzchnia stoi.
  public static let refreshMs: Double = 10_000

  public private(set) var macs: [RightMac] = []
  /// Rozwinięty Mac (indeks w `macs`); rozwinięty jest zawsze jeden.
  public private(set) var expanded = 0
  public private(set) var cursor: String?
  /// Pierwszy widoczny wiersz agenta rozwiniętego Maca. Lista dłuższa niż mieści powierzchnia przewija się w środku
  /// (`agentWindow`): tytuł, pozostałe Maki i linia klawiszy stoją, a okno wierszy idzie za kursorem.
  public private(set) var top = 0
  /// Liczba Twoich Maków z ostatniego odczytu `GET own`; nil = jeszcze nie czytano.
  public private(set) var ownCount: Int?
  /// Fokus klawiatury na tej powierzchni (lewa go wtedy nie ma).
  public private(set) var focused = false
  /// Otwarta wprost (menu, strzałka w wierszu adresata); bez tego stoi tylko przy szkicu do innego Maca.
  public private(set) var opened = false
  /// Adresat otwartego szkicu po lewej (pierścień); nil = szkicu nie ma.
  public private(set) var ring: OwnAddressee?
  /// Sesje z odpowiedzią, której jeszcze nie otwarto: zielona kropka.
  public var done: Set<String> = []
  /// Mac, o który poproszono, zanim przyszła lista Maków.
  private var wanted: String?
  private var lastRead: Double = -.infinity

  public init() {}

  /// Powierzchnia stoi: otwarta wprost albo przy szkicu do innego Maca.
  public var visible: Bool { opened || ring != nil }

  public var current: RightMac? { macs.indices.contains(expanded) ? macs[expanded] : nil }

  // MARK: zdarzenia

  /// Otwarcie wprost (menu, strzałka przy adresacie): Mac `peerId` (albo pierwszy), z fokusem albo bez.
  public mutating func show(peerId: String?, focus: Bool, now: Double) -> [RightEffect] {
    opened = true
    if focus { focused = true }
    if let p = peerId { expand(peerId: p) }
    lastRead = now
    return [.readOwn]
  }

  /// Szkic po lewej (adresat) albo jego brak. Nowy adresat rozwija swojego Maca.
  public mutating func draft(_ a: OwnAddressee?, now: Double) -> [RightEffect] {
    let before = ring
    ring = a
    guard let a, before?.peerId != a.peerId || before == nil else { return [] }
    expand(peerId: a.peerId)
    if before == nil, !opened {
      lastRead = now
      return [.readOwn]
    }
    return current.map { [.readAgents($0.peerId)] } ?? []
  }

  /// Fokus klawiatury przyszedł albo odszedł (okno stało się kluczowe albo przestało). Z fokusem dochodzi linia
  /// klawiszy, więc okno wierszy może się zmniejszyć: kursor zostaje w nim.
  public mutating func focus(_ on: Bool) {
    focused = on
    follow()
  }

  /// Zamknięcie: nic nie stoi, nic nie jest odpytywane.
  public mutating func close() {
    opened = false
    focused = false
  }

  /// Odczyt `GET own` bez otwierania powierzchni: tylko liczba Twoich Maków (menu pasa nie pokazuje `Your Macs`,
  /// gdy żadnego nie ma).
  public mutating func count(_ r: Result<[MultiplayerOwnMac], MultiplayerCallError>) {
    if case let .success(list) = r { ownCount = list.count }
  }

  /// Odczyt `GET own`: Maki w kolejności pasa, każdy z dotychczasową listą agentów; potem odczyt agentów każdego.
  /// Pusta lista zamyka powierzchnię otwartą wprost: nie ma czego wybrać, więc nie stoi pusta czerń.
  public mutating func own(_ r: Result<[MultiplayerOwnMac], MultiplayerCallError>) -> [RightEffect] {
    guard case let .success(list) = r else { return [] }
    ownCount = list.count
    if list.isEmpty {
      macs = []
      expanded = 0
      cursor = nil
      top = 0
      close()
      return []
    }
    let keep = expanded < macs.count ? macs[expanded].peerId : nil
    macs = list.enumerated().map { i, m in
      RightMac(peerId: m.peerId, name: m.displayName, label: "\(i + 1)",
               list: macs.first { $0.peerId == m.peerId }?.list ?? .loading)
    }
    if let w = wanted ?? ring?.peerId ?? keep { expand(peerId: w) }
    expanded = min(expanded, max(0, macs.count - 1))
    fixCursor()
    return macs.compactMap { MultiplayerClient.safeId($0.peerId) ? .readAgents($0.peerId) : nil }
  }

  /// Odczyt `own/{peerId}/agents`.
  public mutating func agents(_ r: Result<[OwnAgent], MultiplayerCallError>, peerId: String) {
    guard let i = macs.firstIndex(where: { $0.peerId == peerId }) else { return }
    macs[i].list = RightMacList.from(r, previous: macs[i].list)
    if i == expanded { fixCursor() }
  }

  /// Takt: co 10 s ta sama para odczytów, dopóki powierzchnia stoi.
  public mutating func tick(now: Double) -> [RightEffect] {
    guard visible, now - lastRead >= Self.refreshMs else { return [] }
    lastRead = now
    return [.readOwn]
  }

  // MARK: klawisze

  /// `↑↓`: po agentach rozwiniętego Maca, z pominięciem tych, do których nie da się pisać.
  public mutating func move(_ d: Int) {
    let ids = usable.map(\.sid)
    guard !ids.isEmpty else { return }
    if let c = cursor, let i = ids.firstIndex(of: c) {
      cursor = ids[min(max(0, i + d), ids.count - 1)]
    } else {
      cursor = ids.first
    }
    follow()
  }

  /// Kółko myszy albo gładzik nad listą: okno wierszy o `d` w dół (ujemne w górę). Kursor zostaje w oknie: gdy z niego
  /// wypada, staje na najbliższym agencie w oknie, do którego da się pisać.
  public mutating func scroll(_ d: Int) {
    guard case let .agents(list)? = current?.list else { return }
    let w = agentWindow(count: list.count)
    let start = min(max(0, w.lowerBound + d), max(0, list.count - w.count))
    top = start
    let shown = start..<min(list.count, start + w.count)
    if let c = cursor, let i = list.firstIndex(where: { $0.sid == c }), shown.contains(i) { return }
    let ok = shown.filter { Self.takesPrompts(list[$0]) }
    guard let first = ok.first, let last = ok.last else { return }
    let below = cursor.flatMap { c in list.firstIndex { $0.sid == c } }.map { $0 >= shown.upperBound } ?? false
    cursor = list[below ? last : first].sid
  }

  /// `←→`: rozwija sąsiedniego Maca w kolejności pasa i od razu czyta jego listę.
  public mutating func switchMac(_ d: Int) -> [RightEffect] {
    guard !macs.isEmpty else { return [] }
    let n = min(max(0, expanded + d), macs.count - 1)
    guard n != expanded else { return [] }
    expanded = n
    cursor = nil
    top = 0
    fixCursor()
    return [.readAgents(macs[n].peerId)]
  }

  /// Klik w wiersz innego Maca.
  public mutating func expandMac(_ i: Int) -> [RightEffect] { switchMac(i - expanded) }

  /// Klik w wiersz agenta: kursor na nim.
  public mutating func point(_ sid: String) {
    if usable.contains(where: { $0.sid == sid }) { cursor = sid }
    follow()
  }

  /// `↵ pick`: adresat szkicu. Nic nie wysyła; fokus przechodzi na szkic po lewej, powierzchnia stoi przy szkicu.
  public mutating func pick() -> OwnAddressee? {
    guard let m = current, let c = cursor, let a = usable.first(where: { $0.sid == c }) else { return nil }
    focused = false
    opened = false
    return OwnAddressee(peerId: m.peerId, mac: m.name, sid: a.sid, agent: a.name)
  }

  /// „Ask for context” przy agencie `sid`: adresat szkicu z gotowym zdaniem, tylko gdy agent przyjmuje prompt. Nic nie
  /// wysyła; jak `pick`, fokus przechodzi na szkic.
  public mutating func ask(_ sid: String) -> OwnAddressee? {
    guard let m = current, case let .agents(list) = m.list, let a = list.first(where: { $0.sid == sid }),
          OwnContextPrompt.offered(a) else { return nil }
    cursor = sid
    focused = false
    opened = false
    return OwnAddressee(peerId: m.peerId, mac: m.name, sid: a.sid, agent: a.name)
  }

  /// `esc back`: oddaje fokus szkicowi; bez szkicu zamyka powierzchnię.
  public mutating func escape() -> RightEscape {
    focused = false
    if ring != nil {
      opened = false
      return .toDraft
    }
    close()
    return .closed
  }

  // MARK: wiersze

  /// Agenci rozwiniętego Maca, do których da się pisać.
  private var usable: [OwnAgent] {
    guard case let .agents(a)? = current?.list else { return [] }
    return a.filter(Self.takesPrompts)
  }

  /// Do sesji Codexa nie da się pisać z innego Maca (usługa odmawia `codex-unsupported`).
  static func takesPrompts(_ a: OwnAgent) -> Bool { a.agent != "codex" }

  private mutating func expand(peerId: String) {
    if let i = macs.firstIndex(where: { $0.peerId == peerId }) {
      if i != expanded {
        cursor = nil
        top = 0
      }
      expanded = i
      wanted = nil
      fixCursor()
    } else {
      wanted = peerId
    }
  }

  /// Kursor na adresacie szkicu, gdy jest na tym Macu, inaczej na pierwszym agencie, do którego da się pisać.
  private mutating func fixCursor() {
    defer { follow() }
    let ids = usable.map(\.sid)
    if let c = cursor, ids.contains(c) { return }
    if let r = ring, r.peerId == current?.peerId, ids.contains(r.sid) { cursor = r.sid; return }
    cursor = ids.first
  }

  /// Okno wierszy idzie za kursorem: zapamiętuje początek, przy którym kursor jest widoczny.
  private mutating func follow() {
    guard case let .agents(list)? = current?.list else { top = 0; return }
    top = agentWindow(count: list.count).lowerBound
  }

  // MARK: przewijanie

  /// Część stała powierzchni: góra, dół, tytuł, linia klawiszy przy fokusie i `others` wierszy pozostałych Maków.
  private func fixedHeight(others: Int) -> CGFloat {
    var h = SurfaceTokens.titleTop + SurfaceTokens.padBottom + SurfaceTokens.rowHeight + SurfaceTokens.titleGap
    if others > 0 { h += SurfaceTokens.partGap + CGFloat(others) * SurfaceTokens.rowHeight }
    if keys != nil { h += SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight }
    return h
  }

  /// Wysokość treści rozwiniętego Maca, której nie da się skrócić: zdania stanu, a przy liście agentów jeden wiersz.
  private var bodyFloor: CGFloat {
    switch current?.list {
    case .agents(let a)? where !a.isEmpty: return SurfaceTokens.rowHeight
    case .agents?: return 2 * SurfaceTokens.bodyLeading
    case .ownOff?:
      let n = Self.helpLines(current?.name ?? "", width: SurfaceTokens.minWidth).count
      return CGFloat(1 + n) * SurfaceTokens.bodyLeading
    case .asleep?: return SurfaceTokens.bodyLeading
    case .loading?, nil: return 0
    }
  }

  /// Indeksy pozostałych Maków (w kolejności pasa), które się mieszczą: najbliżsi rozwiniętego, żeby `←→` szło po
  /// widocznych. Zwykle wszyscy.
  private var shownOthers: [Int] {
    let all = macs.indices.filter { $0 != expanded }
    let room = SurfaceTokens.maxHeight - fixedHeight(others: 0) - bodyFloor - SurfaceTokens.partGap
    let cap = max(0, Int((room / SurfaceTokens.rowHeight).rounded(.down)))
    guard all.count > cap else { return all }
    let before = all.filter { $0 < expanded }.count
    let start = min(max(0, before - cap / 2), all.count - cap)
    return Array(all[start..<(start + cap)])
  }

  /// Wiersze agentów, które się mieszczą (najwyżej `maxHeight` całej powierzchni), wokół kursora: zaczyna od `top` i
  /// przesuwa się tylko tyle, ile trzeba, żeby kursor był widoczny.
  func agentWindow(count: Int) -> Range<Int> {
    let others = shownOthers.count
    let room = SurfaceTokens.maxHeight - fixedHeight(others: others)
    let cap = max(1, Int((room / SurfaceTokens.rowHeight).rounded(.down)))
    guard count > cap else { return 0..<count }
    var start = min(max(0, top), count - cap)
    if case let .agents(list)? = current?.list, let c = cursor, let i = list.firstIndex(where: { $0.sid == c }) {
      if i < start { start = i }
      if i >= start + cap { start = i - cap + 1 }
    }
    return start..<(start + cap)
  }

  /// Słowo i kropka stanu agenta.
  public func state(_ a: OwnAgent) -> (word: String, dot: WidgetTabState) {
    if !Self.takesPrompts(a) { return ("Codex · no prompts", .idle) }
    if a.pending { return ("needs approval", .needs) }
    if a.state == "working" || !a.canTake { return ("working · after its turn", .working) }
    return ("idle", done.contains(a.sid) ? .done : .idle)
  }

  /// Wiersze od góry: tytuł, agenci albo zdania stanu, potem pozostałe Maki (oddzielone `partGap`). Długa lista
  /// agentów daje tylko wiersze z okna wokół kursora (`agentWindow`), więc całość mieści się w `maxHeight`.
  public func rows(width: CGFloat = SurfaceTokens.width) -> (main: [RightRow], others: [RightRow]) {
    guard let m = current else { return ([], []) }
    let t = Self.title(m.name, value: m.list.value, width: width)
    var main: [RightRow] = [.title(name: t.name, value: t.value)]
    switch m.list {
    case .loading: break
    case let .agents(list) where list.isEmpty:
      main.append(.note("open an agent on \(m.name) first", strong: false))
      main.append(.note("new sessions cannot be started from here", strong: false))
    case let .agents(list):
      for a in list[agentWindow(count: list.count)] {
        let s = state(a)
        let ask = OwnContextPrompt.offered(a)
        // Przy „Ask for context” przycisk stoi w miejscu słowa stanu (stan mówi kropka): nazwa ustępuje przyciskowi.
        let cut = SurfaceYield.listRow(name: a.name, project: a.project, state: ask ? OwnContextPrompt.button : s.word,
                                       width: width)
        main.append(.agent(RightAgentRow(sid: a.sid, name: cut.name, project: cut.project, word: s.word, dot: s.dot,
                                         usable: Self.takesPrompts(a), cursor: focused && a.sid == cursor,
                                         ring: ring?.peerId == m.peerId && ring?.sid == a.sid, askable: ask)))
      }
    case .ownOff:
      main.append(.note("prompts from this Mac are off there", strong: false))
      for line in Self.helpLines(m.name, width: width) { main.append(.note(line, strong: true)) }
    case .asleep:
      main.append(.note("its agents show up when it wakes", strong: false))
    }
    let others: [RightRow] = shownOthers.map { i in
      let o = macs[i]
      let room = SurfaceYield.bodyChars(width: width) - Self.signChars - o.list.value.count - 1
      return .mac(index: i, label: o.label, name: SurfaceYield.cut(o.name, to: max(1, room)), value: o.list.value)
    }
    return (main, others)
  }

  /// Zdanie pomocy przy odmowie tamtego Maca (`own-off`): co zrobić na tamtym Macu. Droga w Ustawieniach z
  /// `AgentCopy.settingsPath`, nazwa części jak na ekranie Multiplayera.
  public static func ownOffHelp(_ mac: String) -> String {
    "On \(mac), open modularOS › \(AgentCopy.settingsPath(.plugins, .multiplayer)), then under "
      + "\(MultiplayerSettingsClassic.Copy.myMacs) allow prompts from this Mac."
  }

  /// To samo zdanie zawinięte po słowach do szerokości powierzchni (od kolumny znaku), bez cięcia w środku.
  static func helpLines(_ mac: String, width: CGFloat) -> [String] {
    helpWrap(mac, chars: max(1, SurfaceYield.bodyChars(width: width) - Int((SurfaceTokens.signColumn / SurfaceTokens.charWidth).rounded(.up))))
  }

  /// Zawijanie zdania pomocy do `chars` znaków: znak `›` drogi zostaje przy słowie przed nim, więc żaden wiersz nie
  /// zaczyna się od `›`.
  static func helpWrap(_ mac: String, chars: Int) -> [String] {
    let glue = "\u{00A0}"
    return OwnLive.wrap(ownOffHelp(mac).replacingOccurrences(of: " ›", with: glue + "›"), chars)
      .map { $0.replacingOccurrences(of: glue, with: " ") }
  }

  /// Komórka znaku Maca w wierszu (22 pt i 8 pt do nazwy) w znakach 12 pt.
  static let signChars = Int(((SurfaceTokens.rowHeight + SurfaceTokens.dotToName) / SurfaceTokens.charWidth).rounded(.up))

  /// Miejsce na cichy przycisk „Hide from the notch” na końcu wiersza tytułu (tekst 14 pt i 8 pt odstępu przed nim).
  public static let titleHideRoom: CGFloat = 148

  /// Wiersz tytułu: przycisk „Hide from the notch” zostaje cały; najpierw ustępuje nazwa Maca (do 6 znaków), potem
  /// wartość po prawej. Cięcie zawsze na końcu, z wielokropkiem.
  static func title(_ name: String, value: String, width: CGFloat) -> (name: String, value: String) {
    let chars = SurfaceYield.bodyChars(width: width - titleHideRoom)
    let keep = min(name.count, SurfaceYield.macMinChars)
    let valueRoom = max(1, chars - keep - 1)
    let v = value.count > valueRoom ? cutTrimmed(value, to: valueRoom) : value
    return (SurfaceYield.cut(name, to: max(1, chars - v.count - 1)), v)
  }

  /// Cięcie na końcu bez spacji przed wielokropkiem.
  private static func cutTrimmed(_ s: String, to n: Int) -> String {
    guard n > 1 else { return SurfaceYield.cut(s, to: n) }
    let head = String(s.prefix(n - 1))
    return head.trimmingCharacters(in: .whitespaces) + SurfaceYield.ellipsis
  }

  /// Linia klawiszy, tylko przy fokusie. `↑↓` i `↵ pick` tylko przy agentach, do których da się pisać, `←→` tylko
  /// przy więcej niż jednym Macu.
  public var keys: GlaukaKeyLine? {
    guard focused else { return nil }
    var k: [GlaukaSurface.Key] = []
    let agents = !usable.isEmpty
    if agents { k.append(.init("↑↓", "agent")) }
    if macs.count > 1 { k.append(.init("←→", "Mac")) }
    if agents { k.append(.init("↵", "pick")) }
    k.append(.init("esc", "back"))
    return GlaukaKeyLine(k)
  }

  /// Wysokość powierzchni z tokenów: tytuł 8 pt od góry, 3 pt pod nim, wiersze listy 22 pt, zdania 17 pt, `partGap`
  /// przed pozostałymi Makami, linia klawiszy przy fokusie i dół 10 pt. Liczy dokładnie wiersze z `rows`, które przy
  /// długiej liście są już oknem mieszczącym się w `maxHeight`; `min` to tylko zabezpieczenie.
  public func height(width: CGFloat = SurfaceTokens.width) -> CGFloat {
    let r = rows(width: width)
    var h = SurfaceTokens.titleTop + SurfaceTokens.padBottom
    for row in r.main {
      switch row {
      case .title: h += SurfaceTokens.rowHeight + SurfaceTokens.titleGap
      case .agent, .mac: h += SurfaceTokens.rowHeight
      case .note: h += SurfaceTokens.bodyLeading
      }
    }
    if !r.others.isEmpty { h += SurfaceTokens.partGap + CGFloat(r.others.count) * SurfaceTokens.rowHeight }
    if keys != nil { h += SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight }
    return min(h, SurfaceTokens.maxHeight)
  }

  /// Klik w znak Maca w pasie: co się otwiera i czy znak gaśnie z otwarciem. Przy szkicu do tego Maca zawsze lista.
  public static func opens(_ mark: RightSignMark, draftToThisMac: Bool) -> (opens: RightOpens, clears: Bool) {
    if draftToThisMac { return (.list, false) }
    switch mark {
    case .none: return (.list, false)
    case .working: return (.live, false)
    case .needsApproval: return (.live, false)
    case .answer: return (.answer, true)
    case .refused: return (.refused, true)
    }
  }
}

public enum RightEffect: Equatable, Sendable {
  case readOwn
  case readAgents(String)
}

public enum RightEscape: Equatable, Sendable { case toDraft, closed }

// MARK: - trasa `GET own`

extension MultiplayerClient {
  /// Twoje Maki, do których stąd można pisać (`GET own`).
  public func ownMacs(_ done: @escaping (Result<[MultiplayerOwnMac], MultiplayerCallError>) -> Void) {
    read("own", MultiplayerDecode.own, done)
  }
}

// MARK: - sterownik

/// Wykonuje odczyty prawej powierzchni na prawdziwym kliencie (`MultiplayerClient`), tymi samymi trasami co panel.
/// Wysyłki tu nie ma: wybór adresata oddaje `picked`, a szkic po lewej wysyła sam. Bez włączonego Multiplayera
/// (`isOn`) nic się nie otwiera i nic nie jest odpytywane. Wątek główny.
public final class RightSurfaceDriver {
  public private(set) var surface = RightSurface()
  private let client: MultiplayerClient
  private let isOn: () -> Bool
  private let clock: () -> Double
  /// Wołane po każdej zmianie (widok).
  public var changed: () -> Void = {}
  /// `↵ pick`: adresat szkicu po lewej.
  public var picked: (OwnAddressee) -> Void = { _ in }
  /// „Ask for context”: adresat szkicu z gotowym zdaniem (`OwnContextPrompt.text`).
  public var asked: (OwnAddressee) -> Void = { _ in }
  /// `esc back` przy szkicu: klawiatura wraca na lewą powierzchnię.
  public var back: () -> Void = {}
  /// Okno listy dostało albo straciło klawiaturę (szkic po lewej traci albo odzyskuje fokus).
  public var keyChanged: (Bool) -> Void = { _ in }

  public init(client: MultiplayerClient, isOn: @escaping () -> Bool, clock: @escaping () -> Double) {
    self.client = client
    self.isOn = isOn
    self.clock = clock
  }

  public func show(peerId: String? = nil, focus: Bool) {
    guard isOn() else { return }
    run(surface.show(peerId: peerId, focus: focus, now: clock()))
  }

  /// Sama liczba Twoich Maków (`GET own`) dla menu pasa; bez włączonego Multiplayera nic nie jest odpytywane.
  public func probe() {
    guard isOn() else { return }
    client.ownMacs { [weak self] r in
      guard let self else { return }
      self.surface.count(r)
      self.changed()
    }
  }

  public func draft(_ a: OwnAddressee?) {
    guard isOn() || a == nil else { return }
    let before = surface
    let fx = surface.draft(a, now: clock())
    if surface != before || !fx.isEmpty { run(fx) }
  }

  public func focus(_ on: Bool) {
    guard surface.focused != on else { return }
    surface.focus(on)
    changed()
  }

  public func setDone(_ sids: Set<String>) {
    guard surface.done != sids else { return }
    surface.done = sids
    changed()
  }

  public func move(_ d: Int) { surface.move(d); changed() }
  public func scroll(_ d: Int) { surface.scroll(d); changed() }
  public func switchMac(_ d: Int) { run(surface.switchMac(d)) }
  public func expandMac(_ i: Int) { run(surface.expandMac(i)) }
  public func point(_ sid: String) { surface.point(sid); changed() }

  /// Okno listy stało się kluczowe albo przestało: fokus listy i zgłoszenie dla szkicu po lewej (zawsze, także gdy
  /// fokus listy już był taki, bo szkic liczy swój fokus z obu stron).
  public func keyWindow(_ on: Bool) {
    focus(on)
    keyChanged(on)
  }

  /// Klawisz z trasy (`RightSurfaceRoute`) albo klik w pozycję linii klawiszy.
  public func press(_ k: RightKey) {
    switch k {
    case .up: move(-1)
    case .down: move(1)
    case .left: switchMac(-1)
    case .right: switchMac(1)
    case .pick: pick()
    case .escape: if escape() == .toDraft { back() }
    }
  }

  /// Klik w wiersz agenta: jeden gest wybiera dokładnie ten wiersz. Wiersz, do którego nie da się pisać, nic nie
  /// wybiera (także nie agenta, na którym stał kursor).
  public func choose(_ sid: String) {
    surface.point(sid)
    guard surface.cursor == sid else { changed(); return }
    pick()
  }

  public func pick() {
    guard let a = surface.pick() else { return }
    changed()
    picked(a)
  }

  /// Klik w „Ask for context” przy agencie `sid` (tylko przy agencie, który przyjmuje prompt).
  public func askContext(_ sid: String) {
    guard isOn(), let a = surface.ask(sid) else { return }
    changed()
    asked(a)
  }

  @discardableResult
  public func escape() -> RightEscape {
    let r = surface.escape()
    changed()
    return r
  }

  public func close() { surface.close(); changed() }

  /// Takt; przy wyłączonym Multiplayerze powierzchnia znika.
  public func tick() {
    guard isOn() else {
      if surface.visible { surface = RightSurface(); changed() }
      return
    }
    run(surface.tick(now: clock()))
  }

  private func run(_ fx: [RightEffect]) {
    changed()
    for e in fx { perform(e) }
  }

  private func perform(_ e: RightEffect) {
    switch e {
    case .readOwn:
      client.ownMacs { [weak self] r in
        guard let self else { return }
        self.run(self.surface.own(r))
      }
    case let .readAgents(peerId):
      client.ownAgents(peerId: peerId) { [weak self] r in
        self?.surface.agents(r, peerId: peerId)
        self?.changed()
      }
    }
  }
}

// MARK: - spięcie z szkicem po lewej

public enum RightSurfaceLink {
  /// Lista po prawej i szkic do agenta na innym Macu po lewej: `↵ pick` i klik w wiersz wybierają adresata szkicu
  /// (`OwnDraftDriver.pick`, bez żadnej wysyłki), `esc back` oddaje klawiaturę lewej powierzchni (`left`), a
  /// klawiatura okna listy odbiera szkicowi fokus (`OwnDraftDriver.listFocus`). Szkic odzyskuje fokus dopiero, gdy
  /// okno listy naprawdę straci klawiaturę, i tylko taki, jaki ostatnio zgłosił widok: `esc back` przy fokusie w
  /// wierszu pytania nie robi szkicu widocznym. Ta sama trasa w aplikacji i w testach.
  public static func wire(_ right: RightSurfaceDriver, to own: OwnDraftDriver, left: @escaping () -> Void) {
    right.picked = { [weak own] a in
      own?.pick(a)
      left()
    }
    // „Ask for context”: szkic z gotowym zdaniem; wysyła dopiero Send człowieka.
    right.asked = { [weak own] a in
      own?.open(a, text: OwnContextPrompt.text)
      left()
    }
    right.back = left
    right.keyChanged = { [weak own] on in own?.listFocus(on) }
  }
}

// MARK: - szkic po prawej (bez postaci Glauki)

/// Akcja szkicu po prawej: przycisk albo klawisz okna. Ten sam `OwnDraftDriver`, te same bramki co szkic po lewej.
public enum RightDraftAction: Equatable, Sendable {
  /// Send: podgląd `own/preview`; czysty tekst wychodzi od razu jednym `own/send`, tekst zmieniony przez maskę czeka.
  case send
  /// Send as shown: druga zgoda na tekst zmieniony przez maskę (tylko kliknięciem albo ⌘↵, nigdy samym Enterem).
  case sendAsShown
  /// Jeden krok wstecz (`esc`): przy masce, sekrecie i nieudanej wysyłce powrót do pisania, w pisaniu zamknięcie.
  case escape
  /// Cancel: zamknięcie szkicu bez wysyłki (z każdego stanu poza wysyłką w drodze).
  case cancel
  /// Lista agentów tamtego Maca (wybór innego adresata).
  case agents
}

/// Przycisk szkicu: słowo, akcja, rola (główny, zwykły, cichy) i czy czynny.
public struct RightDraftButton: Equatable, Sendable {
  public enum Role: Equatable, Sendable { case primary, secondary, quiet }
  public var title: String
  public var action: RightDraftAction
  public var role: Role
  public var enabled: Bool

  public init(_ title: String, _ action: RightDraftAction, _ role: Role, enabled: Bool = true) {
    self.title = title
    self.action = action
    self.role = role
    self.enabled = enabled
  }
}

/// Zdanie pod promptem: tekst i barwa.
public struct RightDraftNote: Equatable, Sendable {
  public enum Tone: Equatable, Sendable { case value, waiting, failed }
  public var text: String
  public var tone: Tone
  public init(_ text: String, _ tone: Tone = .value) { self.text = text; self.tone = tone }
}

/// Co rysuje szkic po prawej: adresat, prompt (pole albo tekst po podglądzie z zaznaczonymi wartościami), zdania
/// i przyciski. Każda akcja ma przycisk; klawisze działają po cichu tą samą trasą.
public struct RightDraftScreen: Equatable, Sendable {
  public var mac: String
  public var agent: String
  public var reachWord: String
  public var reachDot: WidgetTabState?
  public var reachFailed: Bool
  /// Prompt jest polem do pisania (inaczej tekst po podglądzie, `pieces`).
  public var editable: Bool
  public var pieces: [OwnPromptPiece]
  /// Zaznaczenia to silny sekret (czerwień), inaczej maska (bursztyn).
  public var blocked: Bool
  /// Przy masce: dokładnie ten tekst wyjdzie (już zamaskowany przez usługę).
  public var leaves: String?
  public var notes: [RightDraftNote]
  public var buttons: [RightDraftButton]
}

public enum RightDraft {
  /// Ekran szkicu ze stanu `OwnDraft`.
  public static func screen(_ d: OwnDraft) -> RightDraftScreen {
    let mac = d.addressee.mac, agent = d.addressee.agent
    let hasText = !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    var notes: [RightDraftNote] = []
    var buttons: [RightDraftButton] = []
    let cancel = RightDraftButton("Cancel", .cancel, .secondary)
    switch d.phase {
    case .checking:
      notes = [RightDraftNote("Checking what leaves this Mac…")]
      buttons = [cancel]
    case .masked:
      notes = [RightDraftNote(d.hits > 1 ? "\(d.hits) underlined values are hidden before they leave this Mac."
                                          : "The underlined value is hidden before it leaves this Mac.", .waiting),
               RightDraftNote("Check what leaves, then click Send as shown. Enter alone won’t send it.")]
      buttons = [RightDraftButton("Send as shown", .sendAsShown, .primary), RightDraftButton("Edit", .escape, .secondary), cancel]
    case .blocked:
      notes = [RightDraftNote("A secret is in the text. Remove it to send.", .failed)]
      buttons = [RightDraftButton("Edit", .escape, .primary), cancel]
    case .couldNotSend:
      notes = [RightDraftNote("Could not send. Nothing left this Mac.", .failed)]
      buttons = [RightDraftButton("Try again", .send, .primary, enabled: hasText && d.reach.takesEnter), cancel]
    case .editing:
      switch d.reach {
      case .ownOff:
        notes = [RightDraftNote("\(mac) takes no prompts from this Mac.", .failed), RightDraftNote(RightSurface.ownOffHelp(mac))]
        buttons = [RightDraftButton("Other agents", .agents, .secondary), cancel]
      case .closed:
        notes = [RightDraftNote("Its session was closed. Pick another agent.", .failed)]
        buttons = [RightDraftButton("Other agents", .agents, .secondary), cancel]
      case .asleep:
        notes = [RightDraftNote("\(mac) is asleep. Your prompt is typed in when it wakes, within 10 minutes.")]
        buttons = [RightDraftButton("Send", .send, .primary, enabled: hasText), cancel]
      case .unknown, .idle, .working, .pending:
        notes = [RightDraftNote("It is typed into \(agent) on \(mac). No one there is asked.")]
        buttons = [RightDraftButton("Send", .send, .primary, enabled: hasText), cancel]
      }
    }
    return RightDraftScreen(mac: mac, agent: agent, reachWord: d.reach.word, reachDot: d.reach.dot,
                            reachFailed: d.reach == .ownOff, editable: d.phase == .editing || d.phase == .couldNotSend,
                            pieces: d.promptPieces, blocked: d.phase == .blocked,
                            leaves: d.phase == .masked ? d.exact : nil, notes: notes, buttons: buttons)
  }

  /// Klik w przycisk (i klawisz okna) na sterowniku szkicu. Kliknięcie nie jest powtórzeniem klawisza.
  /// `agents` wykonuje wołający (lista po prawej).
  public static func press(_ a: RightDraftAction, _ own: OwnDraftDriver, isRepeat: Bool = false) {
    switch a {
    case .send: own.enter(isRepeat: isRepeat)
    case .sendAsShown: own.sendAsShown(isRepeat: isRepeat)
    case .escape: own.escape(isRepeat: isRepeat)
    case .cancel:
      // Zamknięcie bez wysyłki: krok wstecz, aż szkicu nie ma. Wysyłka w drodze zostaje (jej podgląd stoi po prawej).
      for _ in 0..<3 {
        guard let d = own.desk.draft, !d.sending else { return }
        own.escape(isRepeat: false)
      }
    case .agents: break
    }
  }

  /// Co okno robi z klawiszem przy szkicu.
  public enum KeyRoute: Equatable, Sendable {
    case pass
    case swallow
    case act(RightDraftAction)
  }

  /// Trasa klawiszy okna przy szkicu: sam Enter nie wysyła nigdy (szkic z gotowym zdaniem „Ask for context” ma fokus,
  /// więc przypadkowy Enter nie może nic wysłać do drugiego Maca); świadome ⌘Enter to Send w pisaniu i druga zgoda
  /// przy masce; `esc` to krok wstecz. Powtórzenie przytrzymanego klawisza nic nie robi; w czasie składania znaków
  /// (metoda wprowadzania) Enter i `esc` należą do pola. Reszta idzie do pola tekstu.
  public static func route(keyCode: UInt16, flags: RightKeyFlags, isRepeat: Bool, phase: OwnDraftPhase,
                           composing: Bool) -> KeyRoute {
    let mods = flags.intersection([.command, .option, .control, .shift])
    switch keyCode {
    case 36, 76:
      if composing { return .pass }
      if mods == [.command] {
        if isRepeat { return .swallow }
        switch phase {
        case .masked: return .act(.sendAsShown)
        case .editing, .couldNotSend: return .act(.send)
        default: return .swallow
        }
      }
      guard mods.isEmpty else { return .pass }
      return .swallow
    case 53:
      if composing { return .pass }
      guard mods.isEmpty else { return .pass }
      return isRepeat ? .swallow : .act(.escape)
    default:
      return .pass
    }
  }
}

// MARK: - People po prawej

/// Co stoi po prawej pod wcięciem: powierzchnia People albo jedna z rzeczy `RightContent`. Jedna rzecz naraz: otwarcie
/// People zamyka listę, podgląd, kartę sterowania i kartę pytania, a otwarcie każdej z nich zamyka People.
public enum RightShown: Equatable, Sendable {
  case people
  case other(RightContent)

  public static func pick(people: Bool, other: RightContent) -> RightShown { people ? .people : .other(other) }

  /// Treść spoza People (`.none`, gdy stoi People).
  public var content: RightContent {
    if case let .other(c) = self { return c }
    return .none
  }
}
