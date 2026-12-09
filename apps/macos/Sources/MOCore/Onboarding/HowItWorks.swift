// Pokaz „How modularOS works” w oknie „Get started”: sześć plansz, każda z krótką zapętloną animacją jednej rzeczy na
// PRAWDZIWYM wcięciu (dane demo, bez usługi). Tu czysta część: plansze i ich teksty, przejścia między planszami
// (Next / Skip / Get started), znacznik obejrzenia i klatki animacji. Widok (`HowItWorksView`) wkłada klatkę do
// prawdziwego `WidgetView` tą samą drogą co przewodnik (`WidgetModel` → `WidgetViewState.make` → `WidgetCanvas`).
//
// Zasada: pokaz niczego nie uruchamia i niczego nie zmienia na Macu — żadnej usługi, agenta, pęku kluczy ani sieci.
// Jedyny zapis to znacznik obejrzenia (`HowItWorksSeen`). Klatki liczą się z czasu pętli i nie mają efektów; pole „+”
// w demo przechodzi wyłącznie przez stany pola i karty, nigdy przez `start()`.
//
// Każde zdanie plansz jest prawdziwe wobec aplikacji: kolory kropek (`WidgetTabState.hue`), „+” widoczny po najechaniu
// (`WidgetPlus.visible`), przypięcie przeciągnięciem kropki na stronę śledzonych (`WidgetSides.default`: kropki po lewej,
// przypięte po prawej), napis pola wyboru (`WidgetPlusCopy.assist`). Testy porównują teksty z tymi stałymi.
import Foundation

/// Plansza pokazu.
public enum HowItWorksSlide: Int, CaseIterable, Equatable, Sendable {
  case dots, allow, plus, pin, people, superagent

  public var title: String {
    switch self {
    case .dots: return "Each dot is one agent."
    case .allow: return "Agents ask before they do something risky."
    case .plus: return "Start a new agent in one sentence."
    case .pin: return "Pin the ones that matter."
    case .people: return "Ask someone else, from the notch."
    case .superagent: return "Let your other agents fill in the context."
    }
  }

  public var text: String {
    switch self {
    case .dots: return "Orange works, yellow waits for you, green is done."
    case .allow: return "Allow or Deny, right at the notch."
    case .plus: return "Move the pointer to the notch and press +."
    case .pin: return "Drag a dot to the right to pin it and watch its progress."
    case .people: return "Set it up first: it needs Tailscale, under More. Then invite one person, and their questions land on your notch."
    case .superagent: return "Tick \u{201C}\(WidgetPlusCopy.assist)\u{201D} and modularOS drafts the prompt for you to approve. Only then it sends what your other agents do and your file \u{201C}\(SuperagentFile.title)\u{201D} to the model."
    }
  }
}

public enum HowItWorksCopy {
  /// Tytuł pokazu (czytnik ekranu, nagłówek sceny).
  public static let title = "How modularOS works"
  /// Cichy odnośnik na liście „Get started” i po kroku Connect.
  public static let link = "How modularOS works · 1 min"
  /// Pozycja menu paska.
  public static let menuItem = "How modularOS works"
  public static let skip = "Skip"
  public static let next = "Next"
  public static let getStarted = "Get started"
  /// Licznik „1 of 6”.
  public static func counter(_ i: Int, of n: Int) -> String { "\(i + 1) of \(n)" }
  /// Podpisy pod kropkami pierwszej planszy (te same słowa co zdanie planszy).
  public static let legendWorks = "works"
  public static let legendWaits = "waits for you"
  public static let legendDone = "done"
  /// Podpis pod prawą stroną pasa na planszy przypinania (kropka przeszła na prawo).
  public static let legendPinned = "pinned"
  /// Settings › About.
  public static let aboutTitle = "First launch"
  public static let aboutHelp = "See the short tour and the Get started list again. Nothing is reset or stopped."
  public static let aboutButton = "Show first-launch again"
}

/// Znacznik „pokaz obejrzany albo pominięty”: jedyny zapis pokazu.
public enum HowItWorksSeen {
  public static let key = "hub.howItWorksSeen"

  public static func seen(_ s: FlagStorage) -> Bool { s.object(forKey: key) as? Bool ?? false }
  public static func mark(_ s: FlagStorage) { if !seen(s) { s.set(true, forKey: key) } }

  /// Pokaz staje sam przed listą tylko raz: przy pierwszym otwarciu listy na Macu, który nie przeszedł jeszcze kroku
  /// Connect (nowa instalacja). Osoba po Connect albo z wcześniejszą budową nie dostaje go sama.
  public static func autoShow(_ s: FlagStorage) -> Bool { !seen(s) && !FirstRun.connectDone(storage: s) }
}

/// Przejścia pokazu. `Skip` i ostatnie „Get started” kończą pokaz (lista, znacznik obejrzenia).
public struct HowItWorksTour: Equatable, Sendable {
  public enum Effect: Equatable, Sendable {
    /// Lista „Get started” zamiast pokazu.
    case showList
    /// Zapis znacznika obejrzenia.
    case markSeen
  }

  public let slides: [HowItWorksSlide]
  public private(set) var index = 0

  public init(slides: [HowItWorksSlide] = HowItWorksSlide.allCases) {
    self.slides = slides
  }

  public var slide: HowItWorksSlide { slides[min(index, slides.count - 1)] }
  public var last: Bool { index >= slides.count - 1 }
  public var counter: String { HowItWorksCopy.counter(index, of: slides.count) }
  /// Główny przycisk: „Next”, na ostatniej planszy „Get started”.
  public var primary: String { last ? HowItWorksCopy.getStarted : HowItWorksCopy.next }

  /// „Next” albo „Get started” na ostatniej planszy.
  public mutating func next() -> [Effect] {
    if last { return [.markSeen, .showList] }
    index += 1
    return []
  }

  /// „Skip”: od razu lista.
  public func skip() -> [Effect] { [.markSeen, .showList] }

  /// Zamknięcie okna w trakcie pokazu: obejrzany (nie wraca sam).
  public func closed() -> [Effect] { [.markSeen] }
}

// MARK: - klatki animacji

/// Miejsce kursora w scenie: kotwica, którą widok zamienia na punkt (kropka, „+”, przycisk karty…).
public enum HowItWorksAnchor: Equatable, Sendable {
  /// Prawy dolny róg sceny (kursor wchodzi stamtąd).
  case offstage
  /// Środek kropki agenta po stronie kropek.
  case dot(String)
  /// Strona przypiętych (po prawej od wcięcia), miejsce upuszczenia.
  case pinSide
  /// „+” w pasie.
  case plusButton
  /// „Allow” na karcie zgody.
  case allow
  /// Pole wyboru „Add context from my other agents” w polu „+”.
  case assist
  /// Główny przycisk pola „+” („Start” albo „Prepare”).
  case fieldPrimary
  /// „Start” na karcie przygotowanej przez superagenta.
  case cardStart
}

public struct HowItWorksCursor: Equatable, Sendable {
  public var from: HowItWorksAnchor
  public var to: HowItWorksAnchor
  /// 0 = `from`, 1 = `to` (widok wygładza ruch).
  public var t: Double
  public var pressed = false

  public init(from: HowItWorksAnchor, to: HowItWorksAnchor, t: Double, pressed: Bool = false) {
    self.from = from
    self.to = to
    self.t = t
    self.pressed = pressed
  }

  public static func at(_ a: HowItWorksAnchor, pressed: Bool = false) -> HowItWorksCursor {
    HowItWorksCursor(from: a, to: a, t: 1, pressed: pressed)
  }
}

/// Pytanie od osoby (plansza Multiplayera): karta po prawej pod wcięciem.
public struct HowItWorksPersonQuestion: Equatable, Sendable {
  public var name: String
  public var text: String
}

/// Przeciągana kropka: agent i postęp drogi od kropki do strony przypiętych (0…1).
public struct HowItWorksDrag: Equatable, Sendable {
  public var id: String
  public var t: Double
}

/// Jedna klatka planszy.
public struct HowItWorksFrame: Equatable, Sendable {
  /// Migawka jak z `GET /api/agents?monitor=1` (dane demo).
  public var snapshot: AgentsSnapshot
  public var reason: WidgetExpandReason?
  public var interaction = WidgetInteraction()
  /// Pole albo karta „+” (nil = zamknięte).
  public var plus: WidgetPlus?
  /// „+” widoczny w pasie (najechanie).
  public var plusShown = false
  /// Sowa People na prawym końcu pasa (nil = bez sowy).
  public var owl: MacWingOwl?
  /// Pytanie od osoby pod sową (nil = bez karty).
  public var question: HowItWorksPersonQuestion?
  public var drag: HowItWorksDrag?
  public var cursor: HowItWorksCursor?
  /// Podpisy kolorów pod pasem (plansza kropek).
  public var legend = false
  /// Podpis „pinned” pod prawą stroną pasa (plansza przypinania, po przeciągnięciu).
  public var pinnedNote = false

  public init(snapshot: AgentsSnapshot) { self.snapshot = snapshot }

  /// Część klatki, która zmienia prawdziwy widget (bez kursora i bez ducha): widget przelicza się tylko przy jej zmianie.
  public func sameWidget(_ o: HowItWorksFrame) -> Bool {
    snapshot == o.snapshot && reason == o.reason && interaction == o.interaction && plus == o.plus
      && plusShown == o.plusShown && owl == o.owl && question == o.question && legend == o.legend
      && pinnedNote == o.pinnedNote
  }
}

public enum HowItWorksDemo {
  /// Długość pętli planszy (ms): ruch 2–4 s i chwila stania na kadrze końcowym.
  public static func loopMs(_ s: HowItWorksSlide) -> Int {
    switch s {
    case .dots, .allow, .pin, .people: return 4_200
    case .plus: return 4_600
    case .superagent: return 5_400
    }
  }

  /// Kadr końcowy (ograniczenie ruchu: plansza stoi na nim).
  public static func endMs(_ s: HowItWorksSlide) -> Int { loopMs(s) - 1 }

  /// Jedyne nazwy w danych demo.
  public static let names: Set<String> = ["Main", "Landing copy", "Release notes", "Docs", "Signup form", "Changelog",
                                          "Nora"]
  static let now0: Double = 1_763_215_200_000
  /// Folder demo pola „+”.
  public static let folder = WidgetPlusFolder(id: "demo-site", label: "~/site")
  public static let plusText = "Fix the signup form"
  public static let assistText = "Write the changelog for this release"
  /// Prompt „przygotowany przez superagenta” (wiedza o pozostałych agentach w treści, bez znaczników).
  public static let assistPrompt = "Write the changelog for this release. Landing copy is still writing the homepage, "
    + "so leave that part out and check the new checkout flow."
  public static let question = HowItWorksPersonQuestion(
    name: "Nora", text: "Is the pricing page ready for me to review today?")

  static func progress(_ e: Int, _ a: Int, _ b: Int) -> Double {
    guard b > a else { return 1 }
    return min(1, max(0, Double(e - a) / Double(b - a)))
  }

  // MARK: dane

  static func agent(_ id: String, _ name: String, _ group: String, last: Double, detail: String? = nil,
                    tasks: WidgetTasks? = nil) -> WidgetAgent {
    var a = WidgetAgent(id: id, name: name, group: group, lastActive: now0 - last, inPlugin: true)
    a.detailText = detail
    a.tasks = tasks
    if group == "working" { a.elapsedMs = last == 0 ? 20_000 : 240_000 }
    return a
  }

  /// Migawka jak z dzisiejszej usługi: kropka = agent (`groups`, źródło `agents`), przypięci w `follow` z postępem zadań.
  static func snapshot(_ agents: [WidgetAgent], pinned: [String] = []) -> AgentsSnapshot {
    var s = AgentsSnapshot(now: now0, agents: agents)
    s.mine = WidgetMine(visible: agents.map(\.id), others: [])
    s.mine?.unseenKnown = true
    s.glauka = false
    s.plannerAvailable = false
    s.alarmSound = false
    s.spawnAvailable = true
    func state(_ a: WidgetAgent) -> WidgetTabState {
      switch a.group {
      case "working": return .working
      case "needs": return .needs
      case "done": return .done
      default: return .idle
      }
    }
    s.groups = WidgetGroupsState(source: .agents, items: agents.enumerated().map { i, a in
      WidgetGroup(id: groupId(a.id), kind: .agent, name: a.name, order: i, state: state(a), open: 1, urgentId: a.id,
                  agents: [a.id], followed: pinned.contains(a.id))
    })
    s.follow = WidgetFollowState(items: agents.filter { pinned.contains($0.id) }.map { a in
      let p = a.tasks.map { t in
        WidgetFollowProgress(kind: .tasks, label: "\(t.done)/\(t.total)", fraction: Double(t.done) / Double(max(1, t.total)))
      }
      return WidgetFollowItem(key: "agent:" + a.id, kind: .agent, id: a.id, name: a.name, at: now0 - 60_000,
                              state: state(a), urgentId: a.id, agents: [a.id], progress: p)
    })
    return s
  }

  /// Kropka agenta w pasie (grupa jednego agenta).
  public static func groupId(_ agentId: String) -> String { "agent:" + agentId }

  /// Pole „+” w demo: otwarte, folder demo, bez Codexa, bez okna Terminala.
  static func field(_ text: String, assist: Bool = false) -> WidgetPlus {
    var p = WidgetPlus()
    p.update(folders: [folder], defaultId: folder.id, codex: false, opensTerminal: false)
    p.restoreAssist(false)
    _ = p.toggle()
    p.type(text)
    if assist { _ = p.toggleAssist() }
    return p
  }

  // MARK: klatka

  public static func frame(_ s: HowItWorksSlide, ms e: Int) -> HowItWorksFrame {
    switch s {
    case .dots: return dots(e)
    case .allow: return allow(e)
    case .plus: return plus(e)
    case .pin: return pin(e)
    case .people: return people(e)
    case .superagent: return superagent(e)
    }
  }

  // 1 · kropki: trzy agenci pracują → jeden czeka na Ciebie → drugi skończył; podpisy kolorów.
  static func dots(_ e: Int) -> HowItWorksFrame {
    let landing = e >= 1_000 ? "needs" : "working"
    let release = e >= 2_000 ? "done" : "working"
    var f = HowItWorksFrame(snapshot: snapshot([
      agent("main", "Main", "working", last: 1_000, detail: "Editing checkout.ts"),
      agent("landing", "Landing copy", landing, last: 2_000, detail: landing == "needs" ? "Which headline should the hero use?" : "Writing the hero"),
      agent("release", "Release notes", release, last: 3_000, detail: release == "done" ? nil : "Writing release notes"),
    ]))
    f.legend = e >= 2_600
    return f
  }

  // 2 · zgoda: kropka czeka → rozwinięcie z kartą „Allow Bash?” → kursor klika „Allow” → „Allowed” (kadr końcowy).
  static func allow(_ e: Int) -> HowItWorksFrame {
    var rel = agent("release", "Release notes", "needs", last: 2_000)
    rel.permission = WidgetPermission(tool: "Bash", command: "npm run build", requestId: "demo-p1")
    var f = HowItWorksFrame(snapshot: snapshot([rel, agent("main", "Main", "working", last: 1_000, detail: "Editing checkout.ts")]))
    f.reason = e >= 500 ? .hover : nil
    if e >= 1_950 { f.interaction.sends["release"] = .sent(option: 1) }
    if e >= 700 && e < 2_700 {
      f.cursor = HowItWorksCursor(from: .offstage, to: .allow, t: progress(e, 700, 1_700), pressed: e >= 1_800 && e < 1_950)
    }
    return f
  }

  // 3 · „+”: najechanie → „+” → pole → pisanie → „Start” → nowa kropka i nowy wiersz (kadr końcowy).
  static func plus(_ e: Int) -> HowItWorksFrame {
    let started = e >= 3_150
    var agents = [agent("main", "Main", "working", last: 1_000, detail: "Editing checkout.ts"),
                  agent("docs", "Docs", "idle", last: 600_000)]
    if started { agents.insert(agent("signup", "Signup form", "working", last: 0, detail: "Reading the form"), at: 0) }
    var f = HowItWorksFrame(snapshot: snapshot(agents))
    let hover = e >= 300
    f.reason = hover ? .hover : nil
    f.plusShown = hover
    if e >= 1_150 && !started {
      let n = Int((Double(plusText.count) * progress(e, 1_300, 2_300)).rounded(.down))
      f.plus = field(String(plusText.prefix(n)))
    }
    if e >= 300 && e < 1_150 {
      f.cursor = HowItWorksCursor(from: .offstage, to: .plusButton, t: progress(e, 300, 1_000), pressed: e >= 1_000)
    } else if e >= 1_150 && e < 3_150 {
      f.cursor = HowItWorksCursor(from: .plusButton, to: .fieldPrimary, t: progress(e, 2_300, 2_900),
                                  pressed: e >= 3_000)
    }
    return f
  }

  // 4 · przypinanie: kursor chwyta kropkę → przeciąga ją na prawą stronę → po prawej rośnie pasek postępu.
  static func pin(_ e: Int) -> HowItWorksFrame {
    let pinned = e >= 1_900
    let done = !pinned ? 1 : e < 2_500 ? 2 : e < 3_100 ? 3 : 4
    let main = agent("main", "Main", "working", last: 1_000, detail: "Editing checkout.ts",
                     tasks: WidgetTasks(done: done, total: 5, current: "Editing checkout.ts"))
    var f = HowItWorksFrame(snapshot: snapshot(
      [main, agent("landing", "Landing copy", "working", last: 2_000, detail: "Writing the hero"),
       agent("docs", "Docs", "idle", last: 600_000)],
      pinned: pinned ? ["main"] : []))
    if e >= 900 && e < 1_900 {
      let t = progress(e, 900, 1_800)
      f.drag = HowItWorksDrag(id: "main", t: t)
      f.interaction.draggingTab = groupId("main")
      f.cursor = HowItWorksCursor(from: .dot("main"), to: .pinSide, t: t, pressed: true)
    } else if e < 900 {
      f.cursor = HowItWorksCursor(from: .offstage, to: .dot("main"), t: progress(e, 0, 750), pressed: e >= 780)
    } else if e < 2_400 {
      f.cursor = .at(.pinSide)
    }
    f.pinnedNote = e >= 2_400
    return f
  }

  // 5 · Multiplayer: sowa People po prawej → przychodzi pytanie od osoby → karta pod sową.
  static func people(_ e: Int) -> HowItWorksFrame {
    var f = HowItWorksFrame(snapshot: snapshot([
      agent("main", "Main", "working", last: 1_000, detail: "Editing checkout.ts"),
      agent("landing", "Landing copy", "working", last: 2_000, detail: "Writing the hero"),
    ]))
    f.owl = MacWingOwl(count: e >= 900 ? 1 : 0)
    if e >= 1_400 { f.question = question }
    return f
  }

  // 6 · superagent: pole „+” z tekstem → zaznaczenie pola wyboru → „Prepare” → niebieska karta → „Start” → nowy
  // agent na liście (kadr końcowy).
  static func superagent(_ e: Int) -> HowItWorksFrame {
    let started = e >= 4_250
    var agents = [agent("landing", "Landing copy", "working", last: 2_000, detail: "Writing the homepage")]
    if started { agents.insert(agent("changelog", "Changelog", "working", last: 0, detail: "Reading recent changes"), at: 0) }
    var f = HowItWorksFrame(snapshot: snapshot(agents))
    f.reason = .hover
    f.plusShown = true
    if !started {
      var p = field(assistText, assist: e >= 1_000)
      if e >= 1_850 {
        _ = p.prepare()
        if e >= 2_700 {
          let spawn = CommanderSpawn(project: folder.id, projectLabel: folder.label, prompt: assistPrompt, provider: "claude")
          let plan = CommanderPlan(id: "demo-plan", reply: "Changelog", spawn: spawn)
          _ = p.prepared(token: 1, .success(CommanderPlanReply(plan: plan)))
        }
      }
      f.plus = p
    }
    if e < 1_100 {
      f.cursor = HowItWorksCursor(from: .offstage, to: .assist, t: progress(e, 200, 900), pressed: e >= 950)
    } else if e < 1_900 {
      f.cursor = HowItWorksCursor(from: .assist, to: .fieldPrimary, t: progress(e, 1_150, 1_700), pressed: e >= 1_750)
    } else if e < 4_250 {
      f.cursor = HowItWorksCursor(from: .fieldPrimary, to: .cardStart, t: progress(e, 3_100, 3_900),
                                  pressed: e >= 4_050)
    }
    return f
  }
}
