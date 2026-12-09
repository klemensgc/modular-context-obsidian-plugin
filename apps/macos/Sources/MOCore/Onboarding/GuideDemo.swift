// Scenariusz przewodnika onboardingu v2 (WP-ONBOARDING2 §5.3–5.4, D10): dla każdej sceny i chwili pętli liczy
// migawkę demona (`AgentsSnapshot`) z danymi demo, powód rozwinięcia, `WidgetInteraction`, stan skupienia i dodatki
// sceny (impulsy, paski czasu, sowa, podświetlenie menu). Scena w aplikacji (`GuideStage`) wkłada to do PRAWDZIWEGO
// widgetu tą samą drogą co kontroler (`WidgetModel` → `WidgetViewState.make` → `WidgetCanvas`), więc miniatura nie
// rozjedzie się z produktem; widok niczego nie decyduje.
//
// „Try it” (§5.3): każde działanie użytkownika w scenie wstrzymuje scenariusz — klatkę liczy wtedy stan użytkownika
// (`GuideUser`) zamiast osi czasu; po `GuideLoop.idleResumeMs` bez ruchu pętla zaczyna się od początku, a stan
// użytkownika znika. Dane demo są stałe (nic z maszyny): taby Main, Backlog, Website, Docs; agenci Main, Landing copy,
// Release notes, Docs; w Others Old CLI (test pilnuje, że innych nazw w migawkach nie ma). Bez AppKit, bez zegara.
//
// scena zna stan tego Maca (`GuideSetup`: hooki, plugin Obsidiana).
// Bez pluginu demo nie ma tabów, agenci są w Terminalu (`inPlugin: false`) i zaczynają pod Others — jak u nowej osoby;
// kropki po prawej to wtedy otwarci agenci (`openDots`). Sceny 5–7 nie przypinają nikogo w animacji (lewe skrzydło
// zostaje puste, aż użytkownik sam przypnie albo przeciągnie tab); ekran `focus` przy braku pluginu pomija automat.
import CoreGraphics
import Foundation

/// Co jest podłączone na tym Macu (scena pokazuje tylko to, co użytkownik naprawdę zobaczy).
public struct GuideSetup: Equatable, Sendable {
  /// Hooki Claude Code aktualne (bez nich karta `claude · Terminal` jest wygaszona).
  public var hooks: Bool
  /// Plugin Obsidiana podłączony (bez niego brak tabów, agenci zaczynają pod Others).
  public var plugin: Bool
  /// Claude Code nie ma na tym Macu: karta przykładowa i ekran karty mówią o sesji Codexa.
  public var codexOnly: Bool

  public init(hooks: Bool = true, plugin: Bool = true, codexOnly: Bool = false) {
    self.hooks = hooks
    self.plugin = plugin
    self.codexOnly = codexOnly
  }
}

/// Scena ekranu przewodnika.
public enum GuideScene: String, CaseIterable, Equatable, Sendable {
  case welcome, sources, card, notify, focus, glauka, finish

  public init?(step: OnboardingStep) { self.init(rawValue: step.rawValue) }
}

/// Stan „Try it” (kliknięcia i najechania w scenie). Czasy w ms tego samego zegara co `elapsedMs` pętli.
public struct GuideUser: Equatable, Sendable {
  /// Kursor nad skorupą (`card`: rozwinięcie trzyma się, póki kursor jest nad nią).
  public var hover = false
  public var hoverRow: String?
  /// `card`: wybrana opcja i chwila kliknięcia (karta znika po `GuideDemo.answerMs`).
  public var answered: Int?
  public var answeredAtMs: Int?
  /// `card`: klik w mikrofon karty (zdanie pod sceną, bez nagrywania).
  public var voice = false
  /// `notify`: pinezki i dzwonki kliknięte w demo.
  public var pins: [String: WidgetPin] = [:]
  /// `notify`: limit pinezek (jak w produkcie) — ostatnia próba przekroczenia.
  public var pinLimitHit = false
  /// `focus`: zmiany skupienia z gestu albo z menu prawego kliku; `dragging` = tab w trakcie przeciągania.
  public var focus = WidgetFocusOverrides()
  public var dragging: String?
  /// `glauka`: kursor w strefie peta (sowa wysunięta), klik w sowę (kapsuła), klik w ołówek albo falę (zdanie).
  public var petOut = false
  public var petCapsule = false
  public var petHint = false

  public init() {}
}

/// Duch przeciąganej kropki (`focus`): `t` 0 = kropka taba po prawej, 1 = punkt upuszczenia po lewej wcięcia.
public struct GuideGhost: Equatable, Sendable {
  public var tabId: String
  public var t: Double
}

/// Karta źródła w dolnym rogu sceny (`sources`).
public enum GuideSource: String, Equatable, Sendable { case claude, tab }

/// Impuls biegnący po linii od karty do pasa: `t` 0…1.
public struct GuidePulse: Equatable, Sendable {
  public var from: GuideSource
  public var t: Double
}

/// Pasek czasu tury pod listą (`notify`).
public struct GuideTimerBar: Equatable, Sendable {
  public var label: String
  public var fraction: Double
  /// Podpis po dobiegnięciu do końca („stays quiet”, „opens the widget”); nil w trakcie.
  public var outcome: String?
}

/// Sowa w scenie `glauka` (prawdziwy `GlaukaPetRoot` z lokalnym magazynem).
public struct GuidePet: Equatable, Sendable {
  public var out: Bool
  /// Kapsuła z ołówkiem i falą.
  public var capsule: Bool
  /// Dymek bez rozmowy.
  public var bubble: String?
}

/// Jedna klatka sceny.
public struct GuideFrame: Equatable, Sendable {
  /// Migawka jak z `GET /api/agents?monitor=1` (dane demo).
  public var snapshot: AgentsSnapshot
  public var reason: WidgetExpandReason?
  public var interaction: WidgetInteraction
  /// Widoczny stan skupienia (migawka + nadpisania z gestu); nil = scena bez skupienia.
  public var focus: WidgetFocusModeState?
  /// Pet aktywny (bez śpiącej mini-Glauki w lewym skrzydle).
  public var petActive = false
  /// Zdanie pod sceną z „Try it” (mikrofon karty, ołówek Glauki, limit pinezek).
  public var caption: String?
  public var ghost: GuideGhost?
  public var pulse: GuidePulse?
  /// Karty źródeł świecą (impuls doszedł).
  public var lit: Set<GuideSource> = []
  /// Karty źródeł wygaszone (gałąź niepodłączona na tym Macu: bez impulsu, bez zielonej kropki).
  public var dimmed: Set<GuideSource> = []
  /// Karty źródeł widoczne (`sources`).
  public var cards = false
  public var bars: [GuideTimerBar] = []
  /// Glif głośnika przy alarmie (`notify`): nil = brak, true = pełny, false = przekreślony.
  public var speaker: Bool?
  public var pet: GuidePet?
  /// `finish`: `GuideMenuItem.id` podświetlonej pozycji i zdanie obok niej.
  public var menuHighlight: String?
  public var menuNote: String?

  public init(snapshot: AgentsSnapshot, reason: WidgetExpandReason? = nil, interaction: WidgetInteraction = WidgetInteraction()) {
    self.snapshot = snapshot
    self.reason = reason
    self.interaction = interaction
  }

  /// Widget rozwinięty w tej klatce.
  public var expanded: Bool { reason != nil }
}

/// Pętla sceny z „Try it”: działanie użytkownika wstrzymuje scenariusz, po `idleResumeMs` ciszy pętla od nowa.
public struct GuideLoop: Equatable, Sendable {
  public static let idleResumeMs = 6_000
  public let loopMs: Int
  /// Chwila początku pętli (zegar wołającego, ms).
  public private(set) var originMs: Int
  public private(set) var lastActionMs: Int?

  public init(loopMs: Int, nowMs: Int) {
    self.loopMs = max(1, loopMs)
    originMs = nowMs
  }

  /// Ruch użytkownika w scenie (najechanie, klik, przeciągnięcie).
  public mutating func act(atMs now: Int) { lastActionMs = now }

  /// Czas w lokalnym zegarze pętli (do znaczników `GuideUser`).
  public func local(_ now: Int) -> Int { now - originMs }

  /// Krok zegara: czas w pętli, czy scena jest w „Try it” i czy pętla właśnie zaczęła się od nowa (wtedy stan
  /// użytkownika trzeba wyzerować).
  public mutating func tick(nowMs now: Int) -> (elapsedMs: Int, interactive: Bool, restarted: Bool) {
    if let a = lastActionMs {
      if now - a < GuideLoop.idleResumeMs { return (local(now), true, false) }
      lastActionMs = nil
      originMs = now
      return (0, false, true)
    }
    let e = local(now)
    return (((e % loopMs) + loopMs) % loopMs, false, false)
  }
}

public enum GuideDemo {
  /// Długość pętli sceny (ms, §5.4).
  public static func loopMs(_ s: GuideScene) -> Int {
    switch s {
    case .welcome, .card, .glauka, .finish: return 8_000
    case .sources: return 7_000
    case .notify, .focus: return 9_000
    }
  }

  /// Klatka statyczna (ograniczenie ruchu, zrzuty).
  public static func keyframeMs(_ s: GuideScene) -> Int {
    switch s {
    case .welcome: return 5_000
    case .sources: return 4_500
    case .card: return 2_500
    case .notify: return 5_500
    case .focus: return 4_000
    case .glauka: return 4_500
    case .finish: return 3_000
    }
  }

  /// Wybrana opcja znika z karty po tym czasie (jak w animacji: 3,5 s wciśnięta → 4,0 s karta znika).
  public static let answerMs = 500
  /// Limit pinezek (jak `WidgetController`: 5 przypiętych).
  public static let maxPins = 5
  /// Limit tabów w skupieniu w przewodniku (produkt: 3). Trzy linie skupienia w pasie 32 pt sceny nie mieszczą się
  /// czytelnie (recenzja `onb-g08-focus-3`), a przewodnik uczy gestu, nie limitu.
  public static let maxFocus = 2

  /// Jedyne nazwy, jakie wolno pokazać w miniaturze (§5.3).
  public static let names: Set<String> = ["Main", "Backlog", "Website", "Docs", "Landing copy", "Release notes", "Old CLI"]

  // MARK: dane demo

  static let now0: Double = 1_763_215_200_000

  /// Agenci demo w kształcie demona; `ids` = kogo pokazać, `landing` = stan „Landing copy”.
  struct Cast {
    var tabs: [String: WidgetTabState] = [:]
    var agents: [String] = []
    var landing: Landing = .waiting
    var mainGroup = "working"
    var release = "done"
    var pins: [String: WidgetPin] = [:]
    var others = false
    var focus: [String]?
    var autoBell: [String] = []
    var alarmMain = false
    var glauka = false
    /// Pytanie z opcjami (karta 2 opcji + głos); false = sam tekst czekania (mniejsza karta, scena `welcome`).
    var options = true
    /// Mikrofon do Glauki pod listą (`commander.plannerAvailable`); scena `card` bez niego, żeby karta zmieściła się w 300 pt.
    var planner = true
    /// Plugin Obsidiana: false = agenci w Terminalu, bez tabów; „moi” to tylko przypięci, reszta pod Others.
    var plugin = true

    enum Landing: Equatable { case working, waiting }
  }

  static let tabOrder: [(id: String, name: String)] = [("t1", "Main"), ("t2", "Backlog"), ("t3", "Website"), ("t4", "Docs")]

  static func snapshot(_ c: Cast) -> AgentsSnapshot {
    var rows: [WidgetAgent] = []
    func has(_ id: String) -> Bool { c.agents.contains(id) }
    if has("main") {
      var a = WidgetAgent(id: "main", name: "Main", group: c.mainGroup,
                          tasks: WidgetTasks(done: c.mainGroup == "done" ? 5 : 3, total: 5,
                                             current: c.mainGroup == "done" ? "" : "Editing checkout.ts"),
                          elapsedMs: c.mainGroup == "working" ? 720_000 : nil, lastActive: now0 - 1_000, inPlugin: c.plugin)
      if c.mainGroup == "working" { a.detailText = "Editing checkout.ts" }
      a.canInterrupt = c.mainGroup == "working"
      a.tabId = "t1"
      if c.mainGroup == "done" { a.turnMs = 240_000 }
      rows.append(a)
    }
    if has("landing") {
      var a = WidgetAgent(id: "landing", name: "Landing copy", group: c.landing == .waiting ? "needs" : "working",
                          elapsedMs: c.landing == .working ? 4_000 : nil, lastActive: now0 - 120_000, inPlugin: c.plugin)
      a.tabId = "t2"
      if c.landing == .waiting && !c.options {
        a.detailText = "Which headline should the hero use?"
      } else if c.landing == .waiting {
        a.question = WidgetAgentQuestion(text: "Which headline should the hero use?",
                                         options: [WidgetQuestionOption(label: "Short and bold"),
                                                   WidgetQuestionOption(label: "Longer, with proof")],
                                         requestId: "demo-1")
      } else {
        a.detailText = "Writing the hero"
      }
      rows.append(a)
    }
    if has("release") {
      var a = WidgetAgent(id: "release", name: "Release notes", group: c.release, lastActive: now0 - 300_000,
                          inPlugin: c.plugin)
      a.tabId = "t3"
      if c.release == "working" { a.elapsedMs = 90_000; a.detailText = "Writing release notes" }
      rows.append(a)
    }
    if has("docs") {
      var a = WidgetAgent(id: "docs", name: "Docs", group: "idle", lastActive: now0 - 900_000, inPlugin: c.plugin)
      a.tabId = "t4"
      rows.append(a)
    }
    if c.others {
      rows.append(WidgetAgent(id: "cli", name: "Old CLI", group: "idle", lastActive: now0 - 600_000, inPlugin: false))
    }
    var s = AgentsSnapshot(now: now0, agents: rows)
    let urgency = ["landing", "main", "release", "docs"]
    let pinnedFirst = urgency.filter { has($0) && c.pins[$0]?.pinned == true }
    let rest = urgency.filter { has($0) && c.pins[$0]?.pinned != true }
    // Bez pluginu „moi” to tylko przypięci (demon: przypięci + żywi w terminalach pluginu); reszta pod Others.
    let visible = c.plugin ? pinnedFirst + rest : pinnedFirst
    let others = (c.plugin ? [] : rest) + (c.others ? ["cli"] : [])
    s.mine = WidgetMine(visible: visible, others: others, pins: c.pins,
                        othersWaiting: others.filter { id in rows.first { $0.id == id }?.group == "needs" },
                        autoBell: c.autoBell)
    s.glauka = c.glauka
    s.plannerAvailable = c.planner
    s.alarmSound = false
    // Pas bez tabów (`nil`) pokazuje otwartych agentów (`openDots`) — tak jak bez pluginu albo przed pierwszym tabem.
    s.tabs = c.plugin && !c.tabs.isEmpty ? tabOrder.compactMap { t in
      guard let st = c.tabs[t.id] else { return nil }
      return WidgetTab(id: t.id, name: t.name, order: tabOrder.firstIndex { $0.id == t.id } ?? 0, state: st,
                       open: st == .idle ? 0 : 1)
    } : nil
    if let f = c.focus, c.plugin {
      s.focusMode = WidgetFocusModeState(max: maxFocus, tabs: f.enumerated().map { i, id in
        let name = tabOrder.first { $0.id == id }?.name ?? ""
        let wf: WidgetFocusWorkflow? = id == "t1"
          ? WidgetFocusWorkflow(id: "demo-wf", name: "Main", phase: 3, phases: 5, fraction: 0.6) : nil
        return WidgetFocusModeTab(tabId: id, name: name, at: now0 - Double(10 - i) * 60_000,
                                  state: c.tabs[id] ?? .idle, urgentId: nil, agents: [], workflow: wf)
      })
    }
    if c.alarmMain {
      s.alarms = [WidgetAlarm(id: "main", kind: "done", at: now0 - 500,
                              remark: WidgetRemark(tone: "ok", text: "Main finished, 5 of 5."), turnMs: 240_000, quiet: false)]
    }
    return s
  }

  static let allTabs: [String: WidgetTabState] = ["t1": .working, "t2": .needs, "t3": .done, "t4": .idle]

  // MARK: klatka

  /// Klatka sceny w chwili `elapsedMs` pętli; `user` != nil = „Try it” (klatkę liczy stan użytkownika). `setup` = co
  /// jest podłączone na tym Macu (bez pluginu: Terminal i Others, bez tabów).
  public static func frame(scene: GuideScene, elapsedMs e: Int, user: GuideUser? = nil, soundsOn: Bool = false,
                           setup: GuideSetup = GuideSetup()) -> GuideFrame {
    let p = setup.plugin
    switch scene {
    case .welcome: return welcome(e, plugin: p)
    case .sources: return sources(e, setup: setup)
    case .card: return user.map { card(user: $0, at: e, plugin: p) } ?? card(e, plugin: p)
    case .notify: return user.map { notify(user: $0, at: e, plugin: p) } ?? notify(e, soundsOn: soundsOn, plugin: p)
    case .focus: return user.map { focus(user: $0) } ?? focus(e)
    case .glauka: return user.map { glauka(user: $0, plugin: p) } ?? glauka(e, plugin: p)
    case .finish: return finish(e, plugin: p)
    }
  }

  static func progress(_ e: Int, from a: Int, to b: Int) -> Double {
    guard b > a else { return 1 }
    return min(1, max(0, Double(e - a) / Double(b - a)))
  }

  // 1 · welcome (8 s): pusty pas → trzy kropki → bursztyn → rozwinięcie → zwinięcie → zieleń. Bez pluginu lista
  // pokazuje te same trzy wiersze pod otwartym „Others” (tak zobaczy je nowa osoba).
  static func welcome(_ e: Int, plugin: Bool) -> GuideFrame {
    var c = Cast()
    c.plugin = plugin
    c.options = false                                                   // lista trzech wierszy mieści się w scenie
    if e >= 600 { c.tabs["t1"] = .working; c.agents.append("main") }
    if e >= 1_400 { c.tabs["t2"] = .working; c.agents.append("landing"); c.landing = .working }
    if e >= 2_200 { c.tabs["t3"] = .working; c.agents.append("release"); c.release = "working" }
    if e >= 3_400 { c.tabs["t2"] = .needs; c.landing = .waiting }
    if e >= 7_400 { c.tabs["t3"] = .done; c.release = "done" }
    // Kierunek A: czekający z Recent i tak wchodzi do trzech linii (bez szuflady).
    return GuideFrame(snapshot: snapshot(c), reason: e >= 4_600 && e < 6_600 ? .hover : nil)
  }

  // 5 · sources (7 s): impuls z karty `claude · Terminal` do prawej strony pasa → zapala się kropka agenta; impuls
  // z karty taba do prawej strony → kropka staje się kropką taba. Oba kończą się kropką po prawej (lewa strona to
  // skupienie, ekran 8). Niepodłączona gałąź (hooki albo plugin) jest wygaszona: bez impulsu i bez kropki.
  static func sources(_ e: Int, setup: GuideSetup) -> GuideFrame {
    var c = Cast()
    c.plugin = setup.plugin
    let fade = e >= 5_500
    let agentOn = setup.hooks && e >= 1_400 && !fade
    let tabOn = setup.plugin && e >= 3_900 && !fade
    if agentOn { c.agents = ["main"] }
    if tabOn { c.tabs = ["t1": agentOn ? .working : .idle] }
    var f = GuideFrame(snapshot: snapshot(c))
    f.cards = true
    if !setup.hooks { f.dimmed.insert(.claude) }
    if !setup.plugin { f.dimmed.insert(.tab) }
    if setup.hooks && e >= 500 && e < 1_400 { f.pulse = GuidePulse(from: .claude, t: progress(e, from: 500, to: 1_400)) }
    if setup.plugin && e >= 3_000 && e < 3_900 { f.pulse = GuidePulse(from: .tab, t: progress(e, from: 3_000, to: 3_900)) }
    if agentOn { f.lit.insert(.claude) }
    if tabOn { f.lit.insert(.tab) }
    return f
  }

  static func cardCast(landing: Cast.Landing, plugin: Bool, pinned: Bool) -> Cast {
    var c = Cast()
    c.plugin = plugin
    c.tabs = allTabs
    c.agents = ["landing"]                                              // karta pytania z opcjami i głosem: 300 pt sceny
    c.planner = false
    c.landing = landing
    if pinned { c.pins = ["landing": WidgetPin(pinned: true)] }
    if landing == .working { c.tabs["t2"] = .working }
    return c
  }

  /// Bez pluginu animacja `card` przypina „Landing copy” (tak trafia na listę z Others) — od tej chwili.
  static let cardPinMs = 2_000

  // 6 · card (8 s): najechanie → [bez pluginu: pinezka przenosi agenta z Others na listę] → opcja wciśnięta → karta
  // znika, wiersz „pracuje” → zwinięcie.
  static func card(_ e: Int, plugin: Bool) -> GuideFrame {
    let answered = e >= 4_000
    let pinned = !plugin && e >= cardPinMs
    var f = GuideFrame(snapshot: snapshot(cardCast(landing: answered ? .working : .waiting, plugin: plugin, pinned: pinned)),
                       reason: e >= 1_000 && e < 6_000 ? .hover : nil)
    if e >= 3_500 && e < 4_000 { f.interaction.sends["landing"] = .sending(option: 0) }
    // Kierunek A: pytanie rozkłada się po kliknięciu w linię (tu: od 1,6 s do odpowiedzi).
    if e >= 1_600 && !answered { f.interaction.mode = .open("landing") }
    return f
  }

  static func card(user u: GuideUser, at e: Int, plugin: Bool) -> GuideFrame {
    var gone = false
    // Pinezka z „Try it” wchodzi do migawki (jak po potwierdzeniu przez demona): bez pluginu przenosi agenta z Others.
    let pinned = u.pins["landing"]?.pinned == true
    var f = GuideFrame(snapshot: snapshot(cardCast(landing: .waiting, plugin: plugin, pinned: pinned)))
    if let opt = u.answered {
      if let t = u.answeredAtMs, e - t >= answerMs { gone = true } else { f.interaction.sends["landing"] = .sending(option: opt) }
    }
    if gone { f.snapshot = snapshot(cardCast(landing: .working, plugin: plugin, pinned: pinned)) }
    f.reason = u.hover ? .hover : nil
    f.interaction.hoverRow = u.hoverRow
    if u.hoverRow == "landing" && !gone { f.interaction.mode = .open("landing") }
    if u.voice { f.caption = GuideCopy.cardVoice }
    if u.pinLimitHit { f.caption = WidgetCommands.pinLimitText }
    return f
  }

  /// Dzwonek przy Main bez pinezki (z pluginem Main jest na liście i tak); bez pluginu Main przypięty — inaczej
  /// zostałby pod Others.
  static func notifyCast(bell: Bool, alarm: Bool, plugin: Bool) -> Cast {
    var c = Cast()
    c.plugin = plugin
    c.options = false                                                   // lista bez karty z opcjami: mieści się w scenie
    c.tabs = allTabs
    c.agents = ["main", "landing", "release", "docs"]
    c.pins = ["main": WidgetPin(pinned: !plugin, bell: bell)]
    if alarm {
      c.mainGroup = "done"
      c.tabs["t1"] = .done
      c.alarmMain = true
    }
    return c
  }

  // 7 · notify (9 s): dzwonek przy Main (lista) → zwinięcie, krótka tura cicho (pasek do 2,4 s) → długa tura (do 4,4 s)
  // budzi widget (alarm 4,5 s) → powrót 8,0 s. Paski tylko przy zwiniętym widgecie (rozwinięta lista by je zasłoniła).
  static func notify(_ e: Int, soundsOn: Bool, plugin: Bool) -> GuideFrame {
    let alarm = e >= 4_500 && e < 8_000
    var f = GuideFrame(snapshot: snapshot(notifyCast(bell: e >= 1_000, alarm: alarm, plugin: plugin)))
    // Kierunek A: alarm = jedna linia samoczynna (powód `line`, tryb `auto`).
    if e < 1_600 { f.reason = .pinned } else if alarm { f.reason = .line; f.interaction.mode = .auto }
    if e >= 1_600 && e < 4_500 {
      let q = progress(e, from: 1_600, to: 2_400)
      f.bars.append(GuideTimerBar(label: GuideCopy.barQuick, fraction: q, outcome: q >= 1 ? GuideCopy.barQuiet : nil))
    }
    if e >= 2_500 && e < 4_500 {
      let l = progress(e, from: 2_500, to: 4_400)
      f.bars.append(GuideTimerBar(label: GuideCopy.barLong, fraction: l, outcome: l >= 1 ? GuideCopy.barWakes : nil))
    }
    if alarm { f.speaker = soundsOn }
    return f
  }

  static func notify(user u: GuideUser, at e: Int, plugin: Bool) -> GuideFrame {
    var f = GuideFrame(snapshot: snapshot(notifyCast(bell: false, alarm: false, plugin: plugin)), reason: .pinned)
    f.interaction.pinOverrides = u.pins
    if u.pinLimitHit { f.caption = WidgetCommands.pinLimitText }
    return f
  }

  /// Klik w pinezkę albo dzwonek w demo (limit pinezek jak w produkcie). `base` = stan z migawki.
  public static func toggle(_ u: inout GuideUser, id: String, bell: Bool, base: [String: WidgetPin]) {
    var p = u.pins[id] ?? base[id] ?? WidgetPin()
    if bell { p.bell.toggle() } else { p.pinned.toggle() }
    if !bell, p.pinned {
      var pinned = Set(base.filter { $0.value.pinned }.map(\.key))
      for (k, v) in u.pins { if v.pinned { pinned.insert(k) } else { pinned.remove(k) } }
      if pinned.count >= maxPins {
        u.pinLimitHit = true
        return
      }
    }
    u.pinLimitHit = false
    u.pins[id] = p
  }

  static func focusCast(focused: [String], alarm: Bool = false) -> Cast {
    var c = Cast()
    c.tabs = allTabs
    c.agents = ["main", "landing"]                                      // krótka lista: lupa pod nią zostaje widoczna
    c.options = false
    c.focus = []
    if !focused.isEmpty {
      c.focus = focused
      c.autoBell = focused.contains("t1") ? ["main"] : []
    }
    if alarm {
      c.mainGroup = "done"
      c.tabs["t1"] = .done
      c.alarmMain = true
    }
    return c
  }

  /// Chwile osi `focus` (ms): przeciąganie, upuszczenie, skutek (Main kończy turę → widget się otwiera), powrót.
  static let focusDragMs = (800, 1_700)
  static let focusAlarmMs = (2_800, 5_400)
  static let focusBackMs = (6_000, 7_000)

  // 8 · focus (9 s): duch kropki Main na lewo od wcięcia → linia skupienia → Main kończy długą turę i widget otwiera
  // się sam (dzwonek z automatu skupienia) → zwinięcie → duch wraca → lewe skrzydło puste.
  static func focus(_ e: Int) -> GuideFrame {
    let on = e >= focusDragMs.1 && e < focusBackMs.1
    let alarm = e >= focusAlarmMs.0 && e < focusAlarmMs.1
    var f = GuideFrame(snapshot: snapshot(focusCast(focused: on ? ["t1"] : [], alarm: alarm)))
    f.focus = f.snapshot.focusMode
    if alarm { f.reason = .alarm }
    if e >= focusDragMs.0 && e < focusDragMs.1 {
      f.ghost = GuideGhost(tabId: "t1", t: progress(e, from: focusDragMs.0, to: focusDragMs.1))
      f.interaction.draggingTab = "t1"
    }
    if e >= focusBackMs.0 && e < focusBackMs.1 {
      f.ghost = GuideGhost(tabId: "t1", t: 1 - progress(e, from: focusBackMs.0, to: focusBackMs.1))
    }
    return f
  }

  static func focus(user u: GuideUser) -> GuideFrame {
    var f = GuideFrame(snapshot: snapshot(focusCast(focused: [])))
    f.focus = u.focus.apply(to: f.snapshot.focusMode, tabs: f.snapshot.tabs, daemonNow: f.snapshot.now)
    let on = Set(f.focus?.tabs.map(\.tabId) ?? [])
    f.snapshot.mine?.autoBell = on.contains("t1") ? ["main"] : []
    f.interaction.draggingTab = u.dragging
    return f
  }

  /// Nadpisanie skupienia z gestu albo menu (do `maxFocus` tabów — kolejny zastępuje najstarszy, liczy `apply`).
  public static func setFocus(_ u: inout GuideUser, tabId: String, on: Bool, atMs: Int) {
    let name = tabOrder.first { $0.id == tabId }?.name ?? ""
    u.focus.set(tabId, WidgetFocusOverride(on: on, atMs: atMs, name: name, state: allTabs[tabId] ?? .idle))
    // Demo nie ma demona, który potwierdzi zmianę: zastąpiony (najstarszy) tab i zdjęte taby wypadają z nadpisań,
    // żeby kolejne zmiany liczyły się od tego, co widać (jak po potwierdzeniu `focusMode` przez demona).
    let s = snapshot(focusCast(focused: []))
    let shown = Set(u.focus.apply(to: s.focusMode, tabs: s.tabs, daemonNow: s.now)?.tabs.map(\.tabId) ?? [])
    for (id, o) in u.focus.entries where !o.on || !shown.contains(id) { u.focus.remove(id) }
  }

  static func glaukaCast(plugin: Bool) -> Cast {
    var c = Cast()
    c.plugin = plugin
    c.tabs = allTabs
    c.agents = ["main", "landing", "release"]
    return c
  }

  // 9 · glauka (8 s): sowa wysuwa się → kapsuła → dymek → chowa się.
  static func glauka(_ e: Int, plugin: Bool) -> GuideFrame {
    var f = GuideFrame(snapshot: snapshot(glaukaCast(plugin: plugin)))
    f.petActive = true
    let out = e >= 1_000 && e < 6_500
    f.pet = GuidePet(out: out, capsule: e >= 2_500 && e < 4_000, bubble: e >= 4_000 && e < 6_500 ? GuideCopy.glaukaSays : nil)
    return f
  }

  static func glauka(user u: GuideUser, plugin: Bool) -> GuideFrame {
    var f = GuideFrame(snapshot: snapshot(glaukaCast(plugin: plugin)))
    f.petActive = true
    f.pet = GuidePet(out: u.petOut || u.petCapsule, capsule: u.petCapsule, bubble: nil)
    if u.petHint { f.caption = GuideCopy.glaukaListens }
    return f
  }

  // 10 · finish (8 s): podświetlenie wędruje po Sounds, Health Check, Settings, Show Guide.
  static func finish(_ e: Int, plugin: Bool) -> GuideFrame {
    var c = Cast()
    c.plugin = plugin
    c.tabs = allTabs
    c.agents = ["main", "landing", "release", "docs"]
    var f = GuideFrame(snapshot: snapshot(c))
    let slot = e < 1_000 ? nil : min(GuideCopy.menuTour.count - 1, (e - 1_000) / 2_000)
    if let i = slot {
      f.menuHighlight = GuideCopy.menuTour[i].id
      f.menuNote = GuideCopy.menuTour[i].note
    }
    return f
  }
}
