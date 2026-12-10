// Stan widoku widgetu (WP-DESKTOP DT-6/DT-7/DT-13): z modelu migawki (`WidgetModel`), maszyny (`WidgetStateMachine`),
// kolejki alarmów (`AlarmFlow`) i łączności liczy dokładnie to, co rysuje SwiftUI — kropki pasa, tarczę, linie
// i wysokość treści. Widok (cel aplikacji) niczego nie wylicza, tylko rysuje; tu są testy.
//
// Układ wg makiet Notch:
// - spoczynek (`Notch-spoczynek`): lewe skrzydło = motyw obserwowanego
//   (`WingMotif`: linia postępu z iskrą i liczbą, ptaszek → zielona kropka, oddychająca kropka, śpiąca Glauka) +
//   kropki pozostałych alarmów do kliknięcia (ack, kolor tonu, najwyżej `maxAlarmDots`); alarm obserwowanego niesie
//   sam motyw; prawe = jedna kropka na tab pluginu (`tabs` demona, kolor stanu tabu, bezczynny przygaszony, tab
//   z czekającym oddycha, najwyżej 6), a bez `tabs` (stary plugin) kropki otwartych, nie-bezczynnych agentów
//   (najwyżej 5); bez „+N”, jedyny tekst to liczba mono motywu. Każde skrzydło ma WŁASNĄ szerokość z treści
//   (`leftWing`, `rightWing`; ANIM: skrzydła zajmują minimum miejsca i rosną z treścią), skorupa
//   jest w spoczynku niesymetryczna (`NotchGeometry.restingShell(left:right:)`), więc nic nie wchodzi pod wcięcie;
// - rozwinięty przez najechanie / przypięty (`-najechanie`, `-przypiety`, `-bez-obserwowanego`): tarcza 44 pt
//   (tylko obserwowany), przy „pyta” linia pytania z „Answer”, kreska, jedna linia „kto czeka” z „Answer”, wiersz
//   Glauki (medalion + zdanie) z mikrofonem, a po przypięciu także „Open board” — od UX1 P1 wyłącznie w trybie
//   z tablicą testową (`boardAvailable`); pinezka w pasie;
// - rozszerzenie alarmu (`-alarm-gotowe`, `-alarm-pyta`, `-porazka`): tarcza w tonie alarmu (✓ / ? / !), etykieta
//   DONE / NEEDS YOU / FAILED, przy „pyta” pytanie z „Answer”, wiersz Glauki z głośnikiem (dźwięk zagrał w demonie)
//   albo „Show log” przy porażce; przy kilku alarmach „1 OF N” zamiast czasu (klik = następny).
// W pasie rozwiniętej skorupy nie ma motywu (tarcza jest w treści); kropki alarmów są wszystkie, jak przed ANIM.
// UX1 P1: krótka informacja po kliknięciu (`notice`, np. „No terminal for this agent.”) zastępuje na chwilę zdanie
// Glauki w wierszu Glauki (mina spokoju) — w treści sprzed R2.
// Kierunek A (WP-MINIMAL-A, 16.11): demon z `mine` → treść = linie 26 pt (`WidgetLinesBody`, `WidgetLines.swift`);
// wysokość treści liczona w MOCore co do punktu, sufit skorupy 240 pt z pasem.
import CoreGraphics
import Foundation

/// Element pasa po jednej stronie wcięcia.
public enum WidgetBandItem: Equatable, Sendable {
  /// Motyw obserwowanego w spoczynku (zastąpił mini pierścień).
  case motif(WingMotif)
  /// Kropka otwartego agenta (stary plugin bez `tabs`).
  case dot(WidgetHue)
  /// Kropka tabu pluginu; `dimmed` = tab bezczynny (szary przygaszony).
  case tab(id: String, name: String, hue: WidgetHue, dimmed: Bool)
  /// Kropka alarmu do kliknięcia (ack); `sending` = żądanie w drodze (wygaszona).
  case alarm(key: String, hue: WidgetHue, sending: Bool)
  /// Mała kropka kolejnego przypiętego agenta obok motywu (R2, D5: przy 2–5 przypiętych).
  case mini(WidgetHue)
  /// R3 S1: 1–3 linie tabów w skupieniu (lewe skrzydło), jedna pod drugą.
  case focusLines([WidgetFocusLine])
  /// Znak końca ważnego workflowu (WIDGET-R4): ptaszek (zieleń) albo krzyżyk (czerwień) + „x/x” mono 12 pt. `seen` =
  /// obejrzany koniec w strefie przegranych (ten sam znak, nieruchomy); nieobejrzany stoi przy wcięciu.
  case endMark(id: String, hue: WidgetHue, label: String?, seen: Bool)
  /// R3 S2: kropka przegranego na zewnętrznym końcu skrzydła (WIDGET-R4: ta sama wielkość co każda kropka pasa).
  case loser(hue: WidgetHue, target: WidgetLeftTarget)
  /// R3 S1: luka po kropce taba przeniesionej na lewo (pusty pierścień, 30 % krycia); reszta kropek nie przesuwa się.
  case gap(tabId: String)
  /// FOLLOW §2.3: 1–3 wiersze śledzonych przy wcięciu; `mirrored` = strona po prawej (kropka przy wcięciu po lewej).
  case followRows([WidgetFollowLine], mirrored: Bool)
  /// przygaszone „+N” mono 12 na zewnętrznym końcu strony śledzonych — tylu śledzonych
  /// terminali nie mieści się w dwóch rzędach (odróżnia się od „+N” odcinków położeniem: poza rzędami).
  case followMore(Int)
  /// Pytanie od osoby czeka: głowa osoby 27 × 22 pt z bursztynowym krążkiem `?` (liczba przy kilku pytaniach), na
  /// prawym końcu prawego skrzydła. Klik otwiera ekran pytania.
  case personAsk(peerId: String, metal: String, count: Int, questionId: String)
  /// Znaki Twoich Maków (Multiplayer włączony): komórki 27 × 22 pt co 8 pt, znak stanu przy każdym Macu, głowa
  /// osoby z pytaniem na końcu i `+N`, gdy nie wszystko mieści się w budżecie (`MacWing`).
  case macs(MacWing)
  /// „+” na zewnętrznym końcu strony kropek: nowy agent z wcięcia (`WidgetPlus`). Cichy znak, pole kliknięcia
  /// `WidgetPlusLayout.hit`; nie ma menu prawego kliku. Miejsce stoi w pasie zawsze, znak widać tylko przy
  /// `WidgetViewState.plusVisible`.
  case plus

  /// Tab z czekającym agentem (stan `needs` → bursztyn) oddycha jak lewa bursztynowa kropka (ANIM dec. 7); reszta
  /// prawego skrzydła bez ruchu.
  public var breathes: Bool {
    if case let .tab(_, _, hue, dimmed) = self { return hue == .amber && !dimmed }
    return false
  }

  /// Szerokość elementu w pasie (pt).
  public var width: CGFloat {
    switch self {
    case let .motif(m): return m.width
    case .dot, .tab, .alarm, .gap: return WidgetLayout.dot
    case .mini, .loser: return WidgetLayout.miniDot
    case let .focusLines(l): return WidgetFocusLayout.width(l)
    case let .followRows(l, _): return WidgetFollowLayout.width(l)
    case let .endMark(_, _, label, _): return WidgetWorkflowEnds.markWidth(label: label)
    case let .followMore(n): return WidgetFollowLayout.textWidth("+\(n)")
    case .personAsk: return WidgetPersonAskLayout.width
    case let .macs(w): return w.width
    case .plus: return WidgetPlusLayout.hit
    }
  }
}

/// Komórka głowy osoby w pasie (pytanie od osoby czeka).
public enum WidgetPersonAskLayout {
  public static let width: CGFloat = 27
  public static let height: CGFloat = 22
  /// Krążek: średnica, znak, pierścień i ile wystaje poza komórkę w prawo i w dół.
  public static let badge: CGFloat = 11
  public static let badgeGlyph: CGFloat = 9
  public static let badgeRing: CGFloat = 2
  public static let badgeOut = CGSize(width: 6, height: 4)
}

public extension WidgetViewState {
  /// Wiersz strony śledzonych o tym `id` (agent albo grupa), po której stronie by nie stał.
  func followLine(_ id: String) -> WidgetFollowLine? {
    for i in left + right {
      if case let .followRows(lines, _) = i, let l = lines.first(where: { $0.id == id }) { return l }
    }
    return nil
  }

  /// Znak pytania od osoby na prawym końcu prawego skrzydła: dokłada jedną komórkę, gdy pytanie czeka, nic więcej
  /// w pasie nie zmienia (kolejność i szerokość reszty bez zmian).
  func withPersonAsk(_ a: MultiplayerBandAsk?) -> WidgetViewState {
    guard let a else { return self }
    var s = self
    let item = WidgetBandItem.personAsk(peerId: a.peerId, metal: a.metal, count: a.count, questionId: a.questionId)
    s.rightWing += (s.right.isEmpty && !s.pinned ? 0 : WidgetLayout.dotGap) + item.width
    s.right.append(item)
    return s
  }

  /// Etykieta pod pasem słowami przypinania: przedrostek „Following: ” z `WidgetWingLabel` staje się „Pinned: ”.
  static func pinnedWords(_ label: String) -> String {
    let old = "Following: "
    return label.hasPrefix(old) ? WidgetFollowCopy.following + ": " + label.dropFirst(old.count) : label
  }

  /// Wejście kontrolera: prawy koniec prawego skrzydła to jedna grupa komórek `[znaki Twoich Maków…, sowa People]`
  /// w budżecie szerokości (`MacWing.layout`, nadmiar w `+N`; sowa nie ustępuje miejsca znakom i stoi raz). Znaki
  /// przychodzą tylko dla aktywnych par własnych Maków przy włączonym Multiplayerze i dodatku Other Macs (sterownik
  /// `OwnBandDriver`); bez nich zostaje sama sowa albo nic, czyli pas jak bez Maków. Głowy osoby tu nie ma: pytania
  /// osób liczy sowa (`owl.count`), więc `person` nie zmienia pasa.
  func withPeers(_ macs: [MacSignCell], person _: MultiplayerBandAsk? = nil, owl: MacWingOwl? = nil,
                 budget: CGFloat) -> WidgetViewState {
    guard !macs.isEmpty else { return withOwl(owl) }
    var s = self
    let wing = MacWing.layout(macs.map(MacWingCell.mac) + (owl.map { [MacWingCell.owl($0)] } ?? []), budget: budget)
    let item = WidgetBandItem.macs(wing)
    s.rightWing += (s.right.isEmpty && !s.pinned ? 0 : WidgetLayout.dotGap) + item.width
    s.right.append(item)
    return s
  }

  /// To samo co `withPeers` po filtrze widoczności przy wcięciu (`NotchVisibility`): bez ukrytych Maków (reszta układa
  /// się jak przy mniejszej liczbie Maków, `+N` przeliczone) i bez ukrytej sowy (także gdy coś czeka na decyzję).
  func withPeers(_ macs: [MacSignCell], owl: MacWingOwl?, budget: CGFloat, visibility v: NotchVisibility) -> WidgetViewState {
    withPeers(v.visibleMacs(macs), owl: v.owl(owl), budget: budget)
  }

  /// Sowa People na prawym końcu prawego skrzydła: jedna komórka, reszta pasa bez zmian.
  func withOwl(_ owl: MacWingOwl?) -> WidgetViewState {
    guard let owl else { return self }
    var s = self
    let item = WidgetBandItem.macs(MacWing(cells: [.owl(owl)]))
    s.rightWing += (s.right.isEmpty && !s.pinned ? 0 : WidgetLayout.dotGap) + item.width
    s.right.append(item)
    return s
  }

  /// „+” (nowy agent) na ZEWNĘTRZNYM końcu strony kropek: po prawej za wszystkim (także za sową People), po lewej przed
  /// wszystkim. Skrzydła są przyklejone do wcięcia od strony kamery, więc dołożenie elementu na zewnętrznym końcu nie
  /// przesuwa kropek, przypiętego ani sowy People — rośnie tylko skorupa na zewnątrz. Miejsce jest zarezerwowane także
  /// w spoczynku (`visible` = false: pusto, bez kliknięć), więc pojawienie się znaku po najechaniu niczego nie przesuwa.
  func withPlus(_ on: Bool, visible: Bool) -> WidgetViewState {
    guard on else { return self }
    var s = self
    s.plusVisible = visible
    if sides.followOnLeft {
      s.rightWing += (s.right.isEmpty && !s.pinned ? 0 : WidgetLayout.dotGap) + WidgetPlusLayout.hit
      s.right.append(.plus)
    } else {
      s.leftWing += (s.left.isEmpty ? 0 : WidgetLayout.dotGap) + WidgetPlusLayout.hit
      s.left.insert(.plus, at: 0)
    }
    return s
  }

  /// Znaki Twoich Maków na prawym końcu prawego skrzydła, a za nimi głowa osoby z pytaniem: jedna grupa komórek
  /// w budżecie szerokości (`MacWing.layout`). Bez Maków to samo co `withPersonAsk` (pas bez zmian).
  func withMacs(_ macs: [MacSignCell], person: MultiplayerBandAsk?, budget: CGFloat) -> WidgetViewState {
    guard !macs.isEmpty else { return withPersonAsk(person) }
    var s = self
    let wing = MacWing.layout(macs.map(MacWingCell.mac) + (person.map { [MacWingCell.person($0)] } ?? []), budget: budget)
    let item = WidgetBandItem.macs(wing)
    s.rightWing += (s.right.isEmpty && !s.pinned ? 0 : WidgetLayout.dotGap) + item.width
    s.right.append(item)
    return s
  }
}

/// Rozkład skrzydeł pasa (WIDGET2, ANIM): szerokość treści i ramki elementów. Ten sam rachunek co `WidgetBand`
/// (HStack z odstępem `dotGap`, pinezka 14 pt z odstępem 6 pt na końcu prawego skrzydła). Skrzydła liczone osobno.
public enum WidgetBandLayout {
  public static let pinWidth: CGFloat = 14
  public static let pinLead: CGFloat = 6

  /// Szerokość treści jednego skrzydła.
  public static func width(_ items: [WidgetBandItem], pinned: Bool = false) -> CGFloat {
    var w = items.reduce(0) { $0 + $1.width } + WidgetLayout.dotGap * CGFloat(max(0, items.count - 1))
    if pinned { w += (items.isEmpty ? 0 : WidgetLayout.dotGap) + pinLead + pinWidth }
    return w
  }

  /// Ramki elementów skrzydła (+ pinezki na końcu, gdy `pinned`) w strefie `zone` (układ ekranu): lewe skrzydło
  /// od lewej krawędzi strefy (`leading`), prawe do prawej (`!leading`); pionowo na środku pasa.
  public static func frames(_ items: [WidgetBandItem], pinned: Bool = false, in zone: CGRect,
                            leading: Bool) -> [CGRect] {
    var sizes = items.map(\.width)
    var gaps = Array(repeating: WidgetLayout.dotGap, count: max(0, sizes.count - 1))
    if pinned {
      if !sizes.isEmpty { gaps.append(WidgetLayout.dotGap + pinLead) } else { gaps = [] }
      sizes.append(pinWidth)
    }
    let total = sizes.reduce(0, +) + gaps.reduce(0, +) + (pinned && items.isEmpty ? pinLead : 0)
    var x = leading ? zone.minX : zone.maxX - total
    if pinned && items.isEmpty { x += pinLead }
    var out: [CGRect] = []
    let heights = items.map { i -> CGFloat in
      if case let .motif(m) = i, case .progress = m { return WingLayout.labelSize }
      if case .focusLines = i { return zone.height }
      if case .followRows = i { return zone.height }
      if case .endMark = i { return WidgetWorkflowEnds.labelSize }
      if case .followMore = i { return WidgetFollowLayout.label }
      if case .personAsk = i { return WidgetPersonAskLayout.height }
      if case .macs = i { return SurfaceTokens.macCell.height }
      if case .plus = i { return WidgetPlusLayout.hit }
      return i.width
    } + (pinned ? [pinWidth] : [])
    for (i, w) in sizes.enumerated() {
      let h = i < heights.count ? heights[i] : w
      out.append(CGRect(x: x, y: zone.midY - h / 2, width: w, height: h))
      x += w + (i < gaps.count ? gaps[i] : 0)
    }
    return out
  }
}

/// Linia tabów w rozwiniętej skorupie (WIDGET2): nazwy tabów z kropkami pod prawym skrzydłem.
public struct WidgetTabLabel: Equatable, Sendable {
  public var name: String
  public var hue: WidgetHue
  public var dimmed: Bool

  public init(name: String, hue: WidgetHue, dimmed: Bool) {
    self.name = name
    self.hue = hue
    self.dimmed = dimmed
  }
}

/// Znak w środku dużej tarczy.
public enum WidgetHeadMark: Equatable, Sendable {
  case progress(done: Int, total: Int)
  case check, question, exclamation
  case none
}

/// Tarcza 44 pt z nazwą i linią pod nią.
public struct WidgetHead: Equatable, Sendable {
  public var agentId: String
  public var name: String
  public var hue: WidgetHue
  /// Długość łuku 0…1; nil = bez miary (łuk obraca się).
  public var fraction: Double?
  public var mark: WidgetHeadMark
  /// Linia pod nazwą (zwykły tekst) albo etykieta (`label`: mono, wersaliki, kolor tonu).
  public var status: String
  public var label: Bool
  /// Prawy górny róg: czas tury („12 MIN”) albo pozycja w kolejce („1 OF 3”); nil = puste.
  public var corner: String?
  /// Klik w róg przełącza kolejkę („1 OF N”).
  public var cornerCycles: Bool
  /// Łuk pulsuje (tylko „pyta” w rozszerzeniu alarmu: „bursztyn tylko tu pulsuje”).
  public var pulse: Bool

  public init(agentId: String, name: String, hue: WidgetHue, fraction: Double?, mark: WidgetHeadMark, status: String,
              label: Bool, corner: String? = nil, cornerCycles: Bool = false, pulse: Bool = false) {
    self.agentId = agentId
    self.name = name
    self.hue = hue
    self.fraction = fraction
    self.mark = mark
    self.status = status
    self.label = label
    self.corner = corner
    self.cornerCycles = cornerCycles
    self.pulse = pulse
  }
}

/// Linia pytania pod tarczą („Merge to master or open a PR?” + „Answer”).
public struct WidgetQuestion: Equatable, Sendable {
  public var agentId: String
  public var text: String
  /// Alarm potwierdzany przez „Answer” (nil = bez alarmu).
  public var alarmKey: String?
}

/// Prawa strona wiersza Glauki.
public struct WidgetTrailing: Equatable, Sendable {
  /// „Open board” (tylko przypięty i tylko w trybie z tablicą testową, UX1 P1).
  public var openBoard = false
  public var mic = false
  /// Głośnik: dźwięk alarmu zagrał w demonie (znaczek, nie przycisk).
  public var speaker = false
  /// „Show log” przy porażce w rozszerzeniu alarmu: agent i alarm do potwierdzenia.
  public var showLog: (agentId: String, alarmKey: String?)?

  public init(openBoard: Bool = false, mic: Bool = false, speaker: Bool = false,
              showLog: (agentId: String, alarmKey: String?)? = nil) {
    self.openBoard = openBoard
    self.mic = mic
    self.speaker = speaker
    self.showLog = showLog
  }

  public var isEmpty: Bool { !openBoard && !mic && !speaker && showLog == nil }

  public static func == (l: WidgetTrailing, r: WidgetTrailing) -> Bool {
    l.openBoard == r.openBoard && l.mic == r.mic && l.speaker == r.speaker
      && l.showLog?.agentId == r.showLog?.agentId && l.showLog?.alarmKey == r.showLog?.alarmKey
  }
}

/// Treść rozwiniętej skorupy pod pasem.
public struct WidgetBody: Equatable, Sendable {
  /// `lines` = linie kierunku A (demon z `mine`); `overview`/`alarm` = treść sprzed R2 (stary demon).
  public enum Kind: String, Equatable, Sendable { case overview, alarm, lines }

  public var kind: Kind
  public var head: WidgetHead?
  public var question: WidgetQuestion?
  /// Nazwy tabów (pierwszy wiersz treści, pod kropkami prawego skrzydła); puste = bez wiersza.
  public var tabs: [WidgetTabLabel] = []
  /// Kreska między tarczą a „kto czeka”.
  public var divider: Bool
  public var waiting: WidgetWaitingLine?
  /// Zdanie Glauki; nil = wiersz Glauki bez medalionu (wyłącznik) albo bez wiersza, gdy `trailing` też pusty.
  public var glauka: GlaukaRemarkLine?
  public var trailing: WidgetTrailing
  /// Linie kierunku A; nil w treści sprzed R2.
  public var lines: WidgetLinesBody?

  public init(kind: Kind, head: WidgetHead? = nil, question: WidgetQuestion? = nil, divider: Bool = false,
              waiting: WidgetWaitingLine? = nil, glauka: GlaukaRemarkLine? = nil, trailing: WidgetTrailing = .init()) {
    self.kind = kind
    self.head = head
    self.question = question
    self.divider = divider
    self.waiting = waiting
    self.glauka = glauka
    self.trailing = trailing
  }

  /// Wiersz Glauki (medalion + zdanie i/lub przyciski) jest rysowany.
  public var hasGlaukaRow: Bool { glauka != nil || !trailing.isEmpty }
}

/// Liczby układu z makiet (pt). Jedno miejsce: widok rysuje z nich, a wysokość treści liczy się tu.
public enum WidgetLayout {
  public static let padTop: CGFloat = 10
  /// Bez tarczy treść zaczyna się wyżej (`Notch-bez-obserwowanego`: `padding-top:6px`).
  public static let padTopNoHead: CGFloat = 6
  public static let padBottom: CGFloat = 16
  public static let padSide: CGFloat = 20
  public static let gap: CGFloat = 12
  public static let head: CGFloat = 44
  public static let divider: CGFloat = 1
  /// Wiersz („kto czeka”, Glauka bez mikrofonu): `min-height:28px`.
  public static let row: CGFloat = 28
  /// Wiersz nazw tabów (WIDGET2): jedna linia mono 12 pt.
  public static let tabsRow: CGFloat = 16
  /// Wiersz z przyciskiem mikrofonu (32 pt).
  public static let rowWithMic: CGFloat = 32
  /// Linia pytania przylega do tarczy (`margin-top:-4px`) i zaczyna się pod nazwą (`padding-left:58px`).
  public static let questionPull: CGFloat = 4
  public static let questionIndent: CGFloat = 58
  public static let ring: CGFloat = 44
  public static let dot: CGFloat = 7
  public static let dotGap: CGFloat = 7
  public static let medallion: CGFloat = 28
  public static let mic: CGFloat = 32
  /// Pole kliknięcia kropki alarmu (kropka ma 7 pt; makieta nie rysuje pola, palec/kursor potrzebuje więcej).
  public static let alarmHit: CGFloat = 22
  /// Kropka kolejnego przypiętego (R2, D5) i przegranego (R3 S2). WIDGET-R4: jedna wielkość kropek w całym pasie — było 4 pt.
  public static let miniDot: CGFloat = dot

  /// Wysokość treści pod pasem (bez pasa).
  public static func bodyHeight(_ b: WidgetBody) -> CGFloat {
    if let l = b.lines { return l.height }
    var rows: [CGFloat] = []
    if !b.tabs.isEmpty { rows.append(tabsRow) }
    if b.head != nil { rows.append(head) }
    if b.question != nil { rows.append(row - questionPull) }
    if b.divider { rows.append(divider) }
    if b.waiting != nil { rows.append(row) }
    if b.hasGlaukaRow { rows.append(b.trailing.mic ? rowWithMic : row) }
    guard !rows.isEmpty else { return 0 }
    let top = b.head != nil ? padTop : padTopNoHead
    return top + rows.reduce(0, +) + gap * CGFloat(rows.count - 1) + padBottom
  }
}

/// Czas tury w rogu tarczy („12 MIN”). Poniżej minuty „<1 MIN”, od godziny „1 H 05”.
public enum WidgetClock {
  public static func corner(ms: Double) -> String {
    let m = Int(max(0, ms) / 60_000)
    if m < 1 { return "<1 MIN" }
    if m < 60 { return "\(m) MIN" }
    let rest = m % 60
    return "\(m / 60) H " + (rest < 10 ? "0\(rest)" : "\(rest)")
  }
}

/// Pamięć długości tury: alarm „skończył” pokazuje, ile pracował (`elapsedMs` znika z wiersza po końcu tury).
public struct WidgetTurnMemory: Equatable, Sendable {
  public private(set) var lastElapsed: [String: Double] = [:]

  public init() {}

  /// Zapisuje czas tury pracującej tarczy; agenci spoza migawki są zapominani.
  public mutating func observe(_ m: WidgetModel) {
    if let f = m.focus, f.group == "working", let e = f.elapsedMs { lastElapsed[f.agentId] = e }
    let keep = Set(m.alarms.map(\.agentId) + [m.focus?.agentId].compactMap { $0 })
    lastElapsed = lastElapsed.filter { keep.contains($0.key) }
  }

  public func elapsed(_ agentId: String) -> Double? { lastElapsed[agentId] }
}

/// Cały stan widoku.
public struct WidgetViewState: Equatable, Sendable {
  public var presentation: WidgetPresentation
  public var pinned: Bool
  public var left: [WidgetBandItem]
  public var right: [WidgetBandItem]
  /// nil w spoczynku.
  public var body: WidgetBody?
  /// Szerokość treści lewego i prawego skrzydła (osobno, ANIM) — z nich `NotchGeometry` liczy skorupę.
  public var leftWing: CGFloat = 0
  public var rightWing: CGFloat = 0
  /// Tab pod kursorem (R2, D4): nazwa pod kropką; nil = brak.
  public var tabHover: WidgetTabHover?
  /// Runda 2: demon podaje `mine` (lista moich agentów, pas bez zmian przy rozwinięciu, kłódka zamiast pinezki).
  public var mine = false
  /// R3 S2: kto zajmuje lewe skrzydło (mostek W1 → W2).
  public var leftKind: WidgetLeftKind = .empty
  /// R3 S1: widoczny stan skupienia (z nadpisaniami); nil = stary demon (bez gestu i bez menu).
  public var focus: WidgetFocusModeState?
  /// FOLLOW: widoczny stan Follow (demon + nadpisania); nil = stary demon (UI R3).
  public var follow: WidgetFollowState?
  /// Strony pasa (fizyczne miejsce śledzonych i kropek). `left`/`right` niżej to strony
  /// FIZYCZNE; która z nich jest stroną śledzonych, mówi `sides.followSide`.
  public var sides: WidgetSides = .default
  /// „+” w pasie widoczny i klikalny (`WidgetPlus.visible`); false = jego miejsce stoi puste i nie przyjmuje kliknięć.
  public var plusVisible = false

  /// Najwięcej kropek alarmów w lewym skrzydle (bez „+N”; reszta czeka w kolejce i w rozwinięciu).
  public static let maxAlarmDots = 3

  public init(presentation: WidgetPresentation = .resting, pinned: Bool = false, left: [WidgetBandItem] = [],
              right: [WidgetBandItem] = [], body: WidgetBody? = nil) {
    self.presentation = presentation
    self.pinned = pinned
    self.left = left
    self.right = right
    self.body = body
  }

  /// Wysokość treści pod pasem (0 w spoczynku).
  public var bodyHeight: CGFloat { body.map(WidgetLayout.bodyHeight) ?? 0 }

  public static let empty = WidgetViewState()

  // MARK: budowa

  /// - Parameters:
  ///   - reason: powód rozwinięcia z maszyny (nil = spoczynek).
  ///   - micAvailable: mikrofon do Glauki ma sens (planer komendanta dostępny, most głosu jest).
  ///   - pulse: licznik akcji obserwowanego (iskra linii postępu, ANIM).
  ///   - boardAvailable: okno tablicy wolno otworzyć (tryb `testBoard`, UX1 P2) — inaczej bez „Open board”.
  ///   - notice: krótka informacja po kliknięciu (UX1 P1) w miejscu zdania Glauki; nil = zwykłe zdanie.
  public static func make(model m: WidgetModel, reason: WidgetExpandReason?, flow: AlarmFlow, link: AgentsLink,
                          turns: WidgetTurnMemory = WidgetTurnMemory(), micAvailable: Bool = true,
                          pulse: WidgetWingPulse = WidgetWingPulse(), boardAvailable: Bool = true,
                          notice: String? = nil, interaction: WidgetInteraction = WidgetInteraction(),
                          r3: WidgetR3Context = WidgetR3Context()) -> WidgetViewState {
    var s = WidgetViewState(presentation: reason == nil ? .resting : .expanded, pinned: reason == .pinned)
    let queue: [WidgetAlarmItem]
    if case .up = link { queue = flow.queue } else { queue = [] }
    if m.isMine {
      return makeMine(model: m, reason: reason, flow: flow, link: link, queue: queue, micAvailable: micAvailable,
                      pulse: pulse, notice: notice, interaction: interaction, r3: r3, state: s)
    }
    let motif = s.presentation == .resting
      ? wingMotif(model: m, queue: queue, flow: flow, link: link, pulse: pulse) : nil
    let (l, r) = band(model: m, queue: queue, flow: flow, motif: motif)
    // Demon bez `mine` (starszy): motyw i alarmy zawsze po lewej, kropki po prawej — ten pas nie zna stron.
    // `sides` mówi kontrolerowi, gdzie szukać kropek.
    s.sides = .followingDots
    s.left = l
    s.right = r
    s.leftWing = WidgetBandLayout.width(l)
    s.rightWing = WidgetBandLayout.width(r, pinned: s.pinned)
    guard let reason else { return s }

    let mic = micAvailable && m.plannerAvailable != false && link == .up
    if reason == .alarm, let a = flow.current, case .up = link {
      s.body = alarmBody(a, model: m, flow: flow, turns: turns)
    } else {
      s.body = overviewBody(model: m, queue: queue, link: link, pinned: reason == .pinned && boardAvailable, mic: mic)
    }
    if let notice, !notice.isEmpty {
      s.body?.glauka = GlaukaRemarkLine(text: notice, tone: nil, face: .calm, source: .notice)
    }
    return s
  }

  /// Kropki pasa (WIDGET2, ANIM). Lewe skrzydło: motyw obserwowanego (spoczynek) + pozostałe alarmy do kliknięcia
  /// (alarm, który niesie motyw, nie ma drugiej kropki); prawe: taby albo (stary plugin) otwarci agenci bez alarmu.
  /// Bez „+N”.
  static func band(model m: WidgetModel, queue: [WidgetAlarmItem], flow: AlarmFlow,
                   motif: WingMotif?) -> ([WidgetBandItem], [WidgetBandItem]) {
    var left: [WidgetBandItem] = []
    if let motif { left.append(.motif(motif)) }
    let merged = motif?.alarmKey
    left += queue.filter { $0.key != merged }.prefix(maxAlarmDots)
      .map { .alarm(key: $0.key, hue: $0.tone.hue, sending: flow.isSending($0.key)) }
    let right: [WidgetBandItem]
    if let tabs = m.tabs {
      right = tabs.prefix(WidgetModel.maxTabDots).map {
        .tab(id: $0.id, name: $0.name, hue: $0.state.hue, dimmed: $0.state == .idle)
      }
    } else {
      let alarmAgents = Set(queue.map(\.agentId))
      right = m.openDots.filter { !alarmAgents.contains($0.agentId) }.prefix(WidgetModel.maxOpenDots)
        .map { .dot($0.kind.hue) }
    }
    return (left, right)
  }

  static func focusHue(_ f: WidgetFocus) -> WidgetHue { groupHue(f.group, failed: f.failed) }

  /// Kolor grupy agenta na pasie widgetu (pracuje, czeka, skończył, bezczynny); tej samej funkcji używa karta Glauki.
  public static func groupHue(_ group: String, failed: Bool = false) -> WidgetHue {
    switch group {
    case "working": return .cu
    case "needs": return failed ? .red : .amber
    case "done": return .green
    default: return .dim
    }
  }

  /// Łuk tarczy: miara z `tasks`; bez miary — pełny dla skończonych/błędu, nil (obraca się) dla pracy, 0.6 dla „pyta”.
  static func focusFraction(_ f: WidgetFocus) -> Double? {
    if let x = f.ring.fraction, f.group == "working" || (f.group == "needs" && !f.failed) { return x }
    switch f.group {
    case "working": return nil
    case "needs": return f.failed ? 1 : 0.6
    case "done": return 1
    default: return 0
    }
  }

  static func overviewBody(model m: WidgetModel, queue: [WidgetAlarmItem], link: AgentsLink, pinned: Bool,
                           mic: Bool) -> WidgetBody {
    var b = WidgetBody(kind: .overview)
    if case .up = link, let tabs = m.tabs {
      b.tabs = tabs.prefix(WidgetModel.maxTabDots).map {
        WidgetTabLabel(name: $0.name.isEmpty ? "Tab" : $0.name, hue: $0.state.hue, dimmed: $0.state == .idle)
      }
    }
    if case .up = link, let f = m.focus {
      var h = WidgetHead(agentId: f.agentId, name: f.name, hue: focusHue(f), fraction: focusFraction(f), mark: .none,
                         status: f.status, label: false)
      switch f.group {
      case "working":
        if case let .measured(done, total) = f.ring { h.mark = .progress(done: done, total: total) }
        if h.status.isEmpty { h.status = "Working" }
        h.corner = f.elapsedMs.map(WidgetClock.corner)
      case "needs" where f.failed:
        h.mark = .exclamation
        h.status = "Failed"
        h.label = true
      case "needs":
        h.mark = .question
        h.status = "Needs you"
        h.label = true
        let alarm = queue.first { $0.agentId == f.agentId }
        b.question = WidgetQuestion(agentId: f.agentId, text: f.status.isEmpty ? waitingText(m.rows[f.agentId]) : f.status,
                                    alarmKey: alarm?.key)
      case "done":
        h.mark = .check
        h.status = "Done"
        h.label = true
      default:
        if h.status.isEmpty { h.status = "Idle" }
      }
      b.head = h
    }
    if case .up = link { b.waiting = m.waiting }
    b.divider = b.head != nil && b.waiting != nil
    b.glauka = RemarkModel.line(model: m, queue: queue, link: link)
    b.trailing = WidgetTrailing(openBoard: pinned, mic: mic)
    return b
  }

  /// Dymek pytania bez treści: sesja Codexa czeka w Codexie, inne czekają na odpowiedź tutaj.
  static func waitingText(_ a: WidgetAgent?) -> String {
    a?.waitsInCodex == true || a?.provider == "codex" ? "Waiting in Codex." : "Waiting for your answer."
  }

  static func alarmBody(_ a: WidgetAlarmItem, model m: WidgetModel, flow: AlarmFlow,
                        turns: WidgetTurnMemory) -> WidgetBody {
    var b = WidgetBody(kind: .alarm)
    let name = a.name.isEmpty ? (m.focus?.agentId == a.agentId ? m.focus!.name : "Agent") : a.name
    var h = WidgetHead(agentId: a.agentId, name: name, hue: a.tone.hue, fraction: 1, mark: .check, status: "Done",
                       label: true)
    switch a.tone {
    case .ok:
      break
    case .urgent:
      h.mark = .question
      h.status = "Needs you"
      h.pulse = true
      if let f = m.focus, f.agentId == a.agentId, let x = f.ring.fraction { h.fraction = x } else { h.fraction = 0.6 }
      b.question = WidgetQuestion(agentId: a.agentId, text: a.detail.isEmpty ? waitingText(m.rows[a.agentId]) : a.detail,
                                  alarmKey: a.key)
    case .fail:
      h.mark = .exclamation
      h.status = "Failed"
    }
    if let p = flow.position, p.count > 1 {
      h.corner = "\(p.index) OF \(p.count)"
      h.cornerCycles = true
    } else {
      h.corner = turns.elapsed(a.agentId).map(WidgetClock.corner)
    }
    b.head = h
    let line = RemarkModel.visible(m.glauka) ? RemarkModel.line(alarm: a) : nil
    b.glauka = line
    if a.tone == .fail {
      b.trailing = WidgetTrailing(showLog: (a.agentId, a.key))
    } else {
      b.trailing = WidgetTrailing(speaker: m.alarmSound == true && !a.quiet)
    }
    return b
  }
}

/// Nazwa tabu pod kropką (R2, D4): mega minimalistyczny podgląd — sama nazwa. FOLLOW: nazwa grupy kropki (tab,
/// projekt, agent, „reszta”), po tej stronie, po której stoją kropki.
public struct WidgetTabHover: Equatable, Sendable {
  public var tabId: String
  /// Tekst etykiety: nazwa tabu, a przy kropce grupy i stronie śledzonych — kto i co się dzieje (`WidgetWingLabel`).
  public var name: String
  /// Pozycja kropki w skrzydle (0…); widok liczy z niej środek kropki.
  public var index: Int
  /// Strona pasa, pod którą stoi etykieta (kropki albo strona śledzonych; wynika z `sides`).
  public var side: WidgetBandSide
  /// Środek elementu w układzie okna panelu (strona śledzonych: liczy kontroler z ramek pasa); nil = z `index`.
  public var x: CGFloat?

  public init(tabId: String, name: String, index: Int, side: WidgetBandSide = .right) {
    self.tabId = tabId
    self.name = name
    self.index = index
    self.side = side
  }
}

public extension WidgetViewState {
  /// Runda 2 (demon z `mine`): pas IDENTYCZNY w spoczynku i po rozwinięciu (D1 — kropki tabów, linia i lewe skrzydło
  /// nie zmieniają pozycji ani treści; skorupa rośnie wokół nich), bez pinezki panelu w pasie (D3: kłódka „Keep open”
  /// w rogu treści), lewe skrzydło wg D5, treść = lista moich agentów.
  internal static func makeMine(model m: WidgetModel, reason: WidgetExpandReason?, flow: AlarmFlow, link: AgentsLink,
                                queue: [WidgetAlarmItem], micAvailable: Bool, pulse: WidgetWingPulse, notice: String?,
                                interaction i: WidgetInteraction, r3: WidgetR3Context = WidgetR3Context(),
                                state: WidgetViewState) -> WidgetViewState {
    var s = state
    s.mine = true
    if link == .up, let follow = r3.follow {
      return makeFollow(model: m, reason: reason, flow: flow, link: link, queue: queue, micAvailable: micAvailable,
                        notice: notice, interaction: i, r3: r3, follow: follow, state: s)
    }
    let pinned = WidgetList.leftWing(model: m, queue: queue, flow: flow, link: link, pulse: pulse, interaction: i)
    // R3 S2: lewe skrzydło składa się z końca workflowu, skupienia, biegnącego workflowu i przypiętego.
    let focus = link == .up ? r3.focus : nil
    let lw = WidgetLeftWing.compose(model: link == .up ? m : WidgetModel.empty, pinnedItems: pinned, focus: focus,
                                    pulse: pulse, petActive: r3.petActive, autoRings: r3.autoRings, hidden: r3.hidden)
    s.leftKind = lw.kind
    s.focus = focus
    s.sides = r3.sides
    // R3 S1: kropka taba w skupieniu (albo właśnie przeciągana) zostawia lukę — reszta kropek się nie przesuwa.
    let dots: [WidgetBandItem] = band(model: m, queue: queue, flow: flow, motif: nil).1.map { item in
      if case let .tab(id, _, _, _) = item, focus?.contains(id) == true || i.draggingTab == id { return .gap(tabId: id) }
      return item
    }
    // strona śledzonych (skupienie, workflow, przypięty) tam, gdzie mówi `sides`; po prawej lustro
    // (zwycięzca przy wcięciu, przegrani na zewnątrz — widok odwraca też wnętrze linii).
    if r3.sides.followOnLeft {
      s.left = lw.items
      s.right = dots
    } else {
      s.left = dots
      s.right = WidgetFollowWing.mirrored(lw.items)
    }
    s.leftWing = WidgetBandLayout.width(s.left)
    s.rightWing = WidgetBandLayout.width(s.right)
    let dotItems = r3.sides.followOnLeft ? s.right : s.left
    if let id = i.tabHover, let idx = dotItems.firstIndex(where: { if case let .tab(tid, _, _, _) = $0 { return tid == id }; return false }),
       case let .tab(_, name, _, _) = dotItems[idx] {
      s.tabHover = WidgetTabHover(tabId: id, name: name.isEmpty ? "Tab" : name, index: idx, side: r3.sides.dotsSide)
    }
    guard reason != nil else { return s }
    // WIDGET-R4: rozwinięty widget nie rysuje etykiet pod pasem — leżałyby na liniach (nazwa grupy jest w filtrach).
    s.tabHover = nil
    var b = WidgetBody(kind: .lines)
    b.lines = WidgetLines.body(model: m, interaction: i, link: link, follow: nil, r3: r3, keepOpen: reason == .pinned)
    s.body = b
    return s
  }
}

public extension WidgetViewState {
  /// FOLLOW (§2.3, §3, §5.1): strona śledzonych (`WidgetFollowWing`) i strona kropek (grupy ze stacku; bez `groups` —
  /// taby jak dotąd), przypięte do stron fizycznych wg `sides`. Pas identyczny w spoczynku i po rozwinięciu (D1).
  internal static func makeFollow(model m: WidgetModel, reason: WidgetExpandReason?, flow: AlarmFlow, link: AgentsLink,
                                  queue: [WidgetAlarmItem], micAvailable: Bool, notice: String?,
                                  interaction i: WidgetInteraction, r3: WidgetR3Context, follow: WidgetFollowState,
                                  state: WidgetViewState) -> WidgetViewState {
    var s = state
    s.follow = follow
    s.sides = r3.sides
    // GLAUKA-AUTOPILOT F2: głowa schowanej Glauki zależy od lokalnej postaci, nie od komentarzy po zdarzeniach (`m.glauka`).
    let sleeping: WidgetBandItem? = (r3.petActive || !r3.glaukaCharacter) ? nil : .motif(.sleeping)
    let fw = WidgetFollowWing.compose(model: m, follow: follow, sleeping: sleeping, autoRings: r3.autoRings,
                                      hidden: r3.hidden)
    let dots: [WidgetBandItem]
    if let g = m.groups {
      dots = WidgetGroupDots.items(g, follow: follow, dragging: i.draggingTab)
    } else {
      // Demon z `follow`, ale bez `groups`: taby jak R3, śledzony tab (`tab:<id>`) zostawia lukę.
      dots = band(model: m, queue: queue, flow: flow, motif: nil).1.map { item in
        if case let .tab(id, _, _, _) = item, follow.contains("tab:\(id)") || follow.contains(id) || i.draggingTab == id {
          return .gap(tabId: id)
        }
        return item
      }
    }
    if r3.sides.followOnLeft {
      s.left = fw.items
      s.right = dots
    } else {
      s.left = dots
      s.right = WidgetFollowWing.mirrored(fw.items)
    }
    s.leftKind = fw.kind
    s.leftWing = WidgetBandLayout.width(s.left)
    s.rightWing = WidgetBandLayout.width(s.right)
    let dotSide = r3.sides.dotsSide
    let dotItems = r3.sides.followOnLeft ? s.right : s.left
    if let id = i.tabHover, let idx = dotItems.firstIndex(where: { if case let .tab(tid, _, _, _) = $0 { return tid == id }; return false }),
       case let .tab(_, name, _, _) = dotItems[idx] {
      s.tabHover = WidgetTabHover(tabId: id, name: name.isEmpty ? (m.groups == nil ? "Tab" : "Group") : name, index: idx,
                                  side: dotSide)
    }
    // Kropka grupy: kto i co się dzieje, nie sama nazwa.
    if var th = s.tabHover, let grp = m.groups?.group(th.tabId) {
      th.name = WidgetViewState.pinnedWords(WidgetWingLabel.group(name: grp.name, state: grp.state,
                                                                  followed: grp.followed || follow.contains(grp.id)))
      s.tabHover = th
    }
    // Strona śledzonych pod kursorem w spoczynku: etykieta pod pasem zamiast rozwijania.
    if reason == nil, let wh = i.wingHover, let text = WidgetWingLabel.text(wh, follow: follow, model: m) {
      s.tabHover = WidgetTabHover(tabId: "wing", name: WidgetViewState.pinnedWords(text), index: 0, side: r3.sides.followSide)
      s.tabHover?.x = wh.x
    }
    guard reason != nil else { return s }
    s.tabHover = nil   // WIDGET-R4: jak wyżej — przy rozwiniętym widgecie bez etykiet pod pasem.
    var b = WidgetBody(kind: .lines)
    b.lines = WidgetLines.body(model: m, interaction: i, link: link, follow: follow, r3: r3, keepOpen: reason == .pinned)
    s.body = b
    return s
  }
}

/// Stan rund 3 i kierunku A trzymany przez kontroler, potrzebny do widoku (czysta wartość).
public struct WidgetR3Context: Equatable, Sendable {
  /// Widoczny stan skupienia (demon + nadpisania optymistyczne); nil = stary demon.
  public var focus: WidgetFocusModeState?
  /// Pet Glauki działa (W2): bez śpiącej mini-Glauki w lewym skrzydle.
  public var petActive = false
  /// Postać Glauki włączona lokalnie (ustawienie `glaukaCharacter`); false = bez głowy w pasie.
  public var glaukaCharacter = true
  /// Taby z niebieską obwódką auto (W2).
  public var autoRings: Set<String> = []
  /// FOLLOW: widoczny stan Follow (demon + nadpisania); nil = stary demon.
  public var follow: WidgetFollowState?
  /// FOLLOW §5: strony pasa (`widget-settings.json` → `sides`).
  public var sides: WidgetSides = .default
  /// FOLLOW §4: zapamiętany filtr projektu (nil = „All”) i szerokość wiersza filtrów do upakowania chipów.
  public var filterProject: String?
  public var listWidth: CGFloat = 364
  /// Kursor nad skorupą: lista ma fokus i pokazuje swoją linię klawiszy.
  public var listFocus = false
  // MARK: kierunek A
  /// Wysokość pasa (sufit treści = 240 − pas).
  public var bandHeight: CGFloat = 38
  /// Superagent z mostka W2 (nil = stary demon albo brak pola) i notka jego linii (4 s).
  public var superagent: SuperagentView?
  public var superNote: String?
  /// Etap 3: wiersze agenta, który odpowiada innym (`mpRuns` z `/api/agents`); puste = brak albo starsza usługa.
  public var mpRuns: [MPRunLine] = []
  /// Linia samoczynna na ekranie (tryb `auto`).
  public var autoLine: WidgetAutoKind?
  /// Notka po kliknięciu (§4.10).
  public var note: WidgetNote?
  /// Zmierzona krojem liczba linii pytania rozłożonej linii (nil = szacunek MOCore). Wiersze polecenia zgody liczy
  /// MOCore w kolumnach kroju mono (`WidgetOpenCard.command`).
  public var openQuestionLines: Int?
  /// Szerokość kolumny kroju treści, który naprawdę rysuje (JetBrains Mono albo krój zastępczy); nil = 7,2 pt.
  public var cellWidth: CGFloat?
  /// WIDGET-R4: rozmowa z Glauką słucha (przycisk Glauki): nil = nie; tekst = transkrypcja na żywo („” = jeszcze nic).
  public var listening: String?
  /// Wiersze pochodzenia po id agenta (Mac docelowy); puste bez Multiplayera, więc lista rysuje się jak dotąd.
  public var trails: [String: WidgetLineOrigin] = [:]
  /// Legendy klawiszy (ustawienie „Show keyboard hints”, domyślnie wyłączone): bez nich ani lista, ani karta nie
  /// pokazują linii klawiszy; skróty działają dalej.
  public var keyHints = false
  /// Dodatek dyktowania włączony: mikrofon i dyktowanie odpowiedzi w karcie pytania.
  public var dictation = false
  /// Liczba Maków, których agentów widać (ten Mac + inne z Multiplayera); wiersz „this Mac” tylko przy więcej niż jednym.
  public var macCount = 1
  /// Wiersze kart zmierzone krojem po `WidgetCardMeasure.key` (brak = szacunek MOCore).
  public var cardMeasures: [String: WidgetCardMeasure] = [:]

  /// Pomiar karty tego wiersza (pytanie o tej treści), nil = szacunek.
  public func measure(_ row: WidgetListRow) -> WidgetCardMeasure? {
    guard case let .question(q) = row.card else { return nil }
    return cardMeasures[WidgetCardMeasure.key(agentId: row.id, question: q)]
  }
  /// Sufit skorupy z pasem (`WidgetLineLayout.ceiling(screenHeight:)`).
  public var ceiling: CGFloat = WidgetLineLayout.listCeiling
  /// Agenci, których pytanie rozwinięto przyciskiem „Show more”.
  public var showMore: Set<String> = []
  /// Znaki workflowów zdjęte z pasa (dwuklik, „Dismiss”).
  public var hidden = WidgetHiddenWorkflows()
  /// Wiersze ukryte przy wcięciu („Hide”): tylko w „Others”, nigdy na górze listy ani jako karta w liście.
  public var hiddenAgents: Set<String> = []

  public init(focus: WidgetFocusModeState? = nil, petActive: Bool = false, autoRings: Set<String> = []) {
    self.focus = focus
    self.petActive = petActive
    self.autoRings = autoRings
  }
}
