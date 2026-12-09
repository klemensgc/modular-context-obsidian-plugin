// Onboarding 2, pakiet A (projekt.md §1 reguła 2, §2, §4): lista kroków okna „Get started” ze stanu z faktów.
// „Zrobione” wynika z faktów (hooki, pierwsze zdanie do Glauki, zbiór promptów, włączony doradca, funkcja włączona);
// zapisane są tylko „pominięto”, „nie dla mnie” i „widziano” (`HubFlags`). Bursztyn zapala się wyłącznie, gdy coś
// zepsuło działający produkt albo czeka decyzja rozpoczęta przez użytkownika. Pominięte, „Later” i wyłączone — nigdy.
import Foundation

public enum HubStepID: String, CaseIterable, Sendable, Hashable {
  case connect, glauka, learn, review, advisors, tryNow, phone, secrets, obsidian, tailscale, thisMac, whatsNew

  public enum Group: Sendable { case start, optional, bottom }
  public var group: Group {
    switch self {
    case .connect, .learn, .review, .obsidian, .tailscale: return .start
    case .glauka, .advisors, .tryNow, .phone, .secrets: return .optional
    case .thisMac, .whatsNew: return .bottom
    }
  }

  public var title: String {
    switch self {
    case .connect: return HubCopy.stepConnect
    case .glauka: return HubCopy.stepGlauka
    case .learn: return HubCopy.stepLearn
    case .review: return HubCopy.stepReview
    case .advisors: return HubCopy.stepAdvisors
    case .tryNow: return HubCopy.stepTry
    case .phone: return HubCopy.stepPhone
    case .secrets: return HubCopy.stepSecrets
    case .obsidian: return HubCopy.stepObsidian
    case .tailscale: return HubCopy.stepTailscale
    case .thisMac: return HubCopy.stepThisMac
    case .whatsNew: return HubCopy.stepWhatsNew
    }
  }

  /// Lista „Get started”: pięć pozycji w dowolnej kolejności; „Continue” odwiedza je po kolei.
  public static let core: [HubStepID] = [.connect, .learn, .review, .obsidian, .tailscale]

  /// Kroki schowane z listy (kod zostaje): persona, doradcy, „Try this now”, telefon i sejf. Okno otwiera je tylko
  /// wtedy, gdy ktoś poprosi o nie wprost; landing i „Continue” nigdy na nie nie trafiają.
  public static let hidden: Set<HubStepID> = [.glauka, .advisors, .tryNow, .phone, .secrets]
}

/// Fakty o Macu w chwili rysowania paska. nil = jeszcze nie wiadomo (bez bursztynu z tego powodu).
public struct HubFacts: Equatable, Sendable {
  public var daemonRunning: Bool
  public var hooks: HooksState?
  /// Claude Code jest (usługa: `claude.available`; bez usługi: wykrycie aplikacji). nil = nie wiadomo.
  public var claude: Bool?
  public var codexOnly: Bool
  /// nil = usługa bez `/api/onboarding` (stara) albo nie odpowiada.
  public var onboarding: OnboardingStatus?
  public var serviceMismatch: Bool
  public var remoteOn: Bool
  public var secretsOn: Bool
  public var obsidianOn: Bool
  public var updatesOK: Bool
  public var whatsNewPending: Bool
  public var flags: HubFlagSet
  /// Podgląd Learn nie znalazł żadnej sesji (szlif 12: w pasku „Later”).
  public var learnEmpty = false
  /// Tailscale na tym Macu (`TailscaleProbe.state()`); nil = jeszcze nie sprawdzono.
  public var tailscale: TailscaleState?
  /// Aplikacja Obsidian jest w /Applications albo ~/Applications; nil = jeszcze nie sprawdzono.
  public var obsidianFound: Bool?
  /// Dodatek Obsidian włączony (Settings › Plugins). Wyłączony: pozycja listy nie instaluje i nie liczy się jako krok.
  public var obsidianPlugin = true

  public init(daemonRunning: Bool = true, hooks: HooksState? = .current, claude: Bool? = true, codexOnly: Bool = false,
              onboarding: OnboardingStatus? = OnboardingStatus(), serviceMismatch: Bool = false, remoteOn: Bool = false,
              secretsOn: Bool = false, obsidianOn: Bool = false, updatesOK: Bool = true, whatsNewPending: Bool = false,
              flags: HubFlagSet = HubFlagSet(), tailscale: TailscaleState? = nil, obsidianFound: Bool? = nil) {
    self.daemonRunning = daemonRunning; self.hooks = hooks; self.claude = claude; self.codexOnly = codexOnly
    self.onboarding = onboarding; self.serviceMismatch = serviceMismatch; self.remoteOn = remoteOn
    self.secretsOn = secretsOn; self.obsidianOn = obsidianOn; self.updatesOK = updatesOK
    self.whatsNewPending = whatsNewPending; self.flags = flags
    self.tailscale = tailscale; self.obsidianFound = obsidianFound
  }

  /// Glauka i doradcy potrzebują silnika: Claude Code (`claude -p`) albo, bez niego, Codexa (`codex exec`). Usługa, która
  /// podaje silnik (`claude.engine`), rozstrzyga sama; starsza usługa myśli tylko przez Claude Code.
  public var needsClaude: Bool {
    if let o = onboarding, o.engineReported { return o.engine == nil }
    return codexOnly || claude == false || onboarding?.claudeAvailable == false
  }
}

public struct HubStepRow: Equatable, Sendable, Identifiable {
  public var id: HubStepID
  public var label: String?
  public var mark: HubMark
  public var title: String { id.title }
  public init(id: HubStepID, label: String?, mark: HubMark) { self.id = id; self.label = label; self.mark = mark }
}

public enum HubSteps {
  public static func derive(_ f: HubFacts) -> [HubStepRow] {
    HubStepID.allCases.map { row($0, f) }
  }

  public static func row(_ id: HubStepID, _ f: HubFacts) -> HubStepRow {
    let skipped = f.flags.skipped.contains(id)
    let notForMe = f.flags.notForMe.contains(id)
    let st = f.onboarding
    func r(_ l: String?, _ m: HubMark) -> HubStepRow { HubStepRow(id: id, label: l, mark: m) }
    // Szlif 12: po aktualizacji z nowościami Learn i Advisors niezaczęte mają w pasku „New”.
    func fresh() -> HubStepRow {
      if skipped { return r(HubCopy.skipped, .skipped) }
      if id == .learn, f.learnEmpty { return r(HubCopy.later, .todo) }
      return f.whatsNewPending ? r(HubCopy.new, .todo) : r(nil, .todo)
    }
    switch id {
    case .connect:
      switch f.hooks {
      case .current?: return r(HubCopy.done, .done)
      case .outdated?, .failed?: return r(HubCopy.needsYou, .attention)
      case .skipped?: return r(HubCopy.skipped, .skipped)
      case .missing?, nil: return skipped ? r(HubCopy.skipped, .skipped) : r(nil, .todo)
      }
    case .glauka:
      if st?.glaukaUsed == true { return r(HubCopy.done, .done) }
      if f.needsClaude { return r(HubCopy.needsClaude, .off) }
      return skipped ? r(HubCopy.skipped, .skipped) : r(nil, .todo)
    case .learn:
      guard let l = st?.learn else { return fresh() }
      switch l.phase {
      case .reading: return r(HubCopy.reading, .progress)
      case .building: return r(HubCopy.writing, .progress)
      case .paused: return r(HubCopy.writing, .progress)
      case .read: return r(HubCopy.readNoNotesYet, .progress)
      case .learned: return r(HubCopy.done, .done)
      case .stopped: return l.collection != nil ? r(HubCopy.readNoNotesYet, .progress) : r(HubCopy.later, .skipped)
      case .failed:
        if l.collection != nil, l.error != .readFailed { return r(HubCopy.readNoNotesYet, .progress) }
        // Błąd po decyzji użytkownika (odczyt albo notatki) czeka na niego; zbiór z błędem notatek nadal jest „1 of 2”.
        return r(HubCopy.needsYou, .attention)
      case .idle:
        if l.collection != nil { return r(HubCopy.readNoNotesYet, .progress) }
        return fresh()
      }
    case .advisors:
      if let n = st?.advisorsEnabled, n > 0 { return r(HubCopy.nOn(n), .done) }
      if f.needsClaude { return r(HubCopy.needsClaude, .off) }
      return fresh()
    case .review:
      // Zrobione dopiero wtedy, gdy notatki są i człowiek je obejrzał; przed notatkami pozycja czeka na Learn.
      guard let l = st?.learn, l.phase == .learned else { return skipped ? r(HubCopy.skipped, .skipped) : r(HubCopy.afterLearn, .off) }
      if l.learned?.seen == true { return r(HubCopy.done, .done) }
      return skipped ? r(HubCopy.skipped, .skipped) : r(nil, .todo)
    case .tryNow:
      return f.flags.trySeen ? r(HubCopy.seen, .done) : r(nil, .todo)
    case .phone, .secrets:
      let on = id == .phone ? f.remoteOn : f.secretsOn
      if on { return r(HubCopy.on, .done) }
      return notForMe ? r(HubCopy.notForMe, .skipped) : r(HubCopy.off, .off)
    case .obsidian:
      // Dodatek wyłączony: pozycja tylko odsyła do Settings › Plugins. Zrobione po wykryciu aplikacji (albo przy
      // podłączonej wtyczce); „Skip” zostawia pozycję niezrobioną.
      if !f.obsidianPlugin { return r(HubCopy.off, .off) }
      if f.obsidianOn { return r(HubCopy.on, .done) }
      if f.obsidianFound == true { return r(HubCopy.installed, .done) }
      return skipped || notForMe ? r(HubCopy.skipped, .skipped) : r(nil, .todo)
    case .tailscale:
      switch f.tailscale {
      case .connected?: return r(HubCopy.connected, .done)
      case .needsLogin?: return skipped ? r(HubCopy.skipped, .skipped) : r(HubCopy.signIn, .todo)
      case .installed?: return skipped ? r(HubCopy.skipped, .skipped) : r(HubCopy.installed, .todo)
      case .none?, nil: return skipped ? r(HubCopy.skipped, .skipped) : r(nil, .todo)
      }
    case .thisMac:
      let n = thisMacProblems(f)
      return n == 0 ? r(HubCopy.allGood, .done) : r(HubCopy.nToFix(n), .attention)
    case .whatsNew:
      return r(nil, f.whatsNewPending ? .new : .off)
    }
  }

  /// Rzeczy, które zepsuły działający produkt (werdykt „This Mac”). Pominięte i wyłączone nie wchodzą.
  public static func thisMacProblems(_ f: HubFacts) -> Int {
    var n = 0
    if !f.daemonRunning { n += 1 }
    if f.daemonRunning, f.hooks == .outdated || f.hooks == .failed { n += 1 }
    if f.daemonRunning, f.serviceMismatch { n += 1 }
    if !f.updatesOK { n += 1 }
    return n
  }

  /// „Continue”: następny krok listy za `step`, który nie jest zrobiony, pominięty ani niedostępny; nil = koniec listy
  /// (okno wraca wtedy do listy).
  public static func next(after step: HubStepID, _ f: HubFacts) -> HubStepID? {
    let core = HubStepID.core
    let start = (core.firstIndex(of: step) ?? -1) + 1
    return core.dropFirst(start).first { open(row($0, f).mark) }
  }

  /// Następny sensowny krok listy (pomarańczowa obwódka): pierwszy wymagający uwagi, potem pierwszy niezrobiony
  /// i niepominięty. nil = nic nie zostało.
  public static func nextUp(_ f: HubFacts) -> HubStepID? {
    let rows = HubStepID.core.map { row($0, f) }
    if let a = rows.first(where: { $0.mark == .attention }) { return a.id }
    return rows.first { open($0.mark) }?.id
  }

  /// Krok, na którym okno otwiera się bez wskazania: następny sensowny krok listy, a gdy wszystko zrobione albo
  /// pominięte — „This Mac”. Nigdy krok schowany.
  public static func landing(_ f: HubFacts) -> HubStepID {
    nextUp(f) ?? .thisMac
  }

  /// Pozycja czeka na człowieka (nie zrobiona, nie pominięta, nie czeka na inny krok).
  static func open(_ m: HubMark) -> Bool { m == .todo || m == .attention || m == .progress }
}

// MARK: - pierwsze okno: trzy kroki do pierwszego agenta

/// Pomocnik (usługa) widziany z kroku 1. Liczy się z faktów: decyzji startu gotowej aplikacji i stanu nadzorcy.
public enum FirstLaunchService: Equatable, Sendable {
  /// Gotowa aplikacja: migawka tego Maca jeszcze trwa (okno pokazuje „Checking this Mac…”).
  case checking
  /// Czeka na „Start modularOS” (gotowa aplikacja przed gestem).
  case waitsForStart
  case starting
  case running
  /// Po geście usługa stoi (zatrzymana z zewnątrz albo przed startem).
  case stopped
  /// Nie ruszyła: prawdziwe zdanie dla człowieka.
  case failed(String)
  /// Na tym Macu jest też budowa ze źródeł: najpierw wybór w oknie Set Up.
  case chooseFirst
  /// Wybrano budowę ze źródeł: ta kopia nie startuje.
  case keepSource

  /// `start` nil = stan gotowej aplikacji jeszcze nieustalony. `supervisor` nil = bez nadzorcy w tej kopii (wtedy
  /// `healthRunning` z odczytu usługi, a `supervisorFailed` = nadzorca nie powstał).
  public static func make(start: ReadyAppStart?, supervisor: SupervisorState?, healthRunning: Bool = false,
                          supervisorFailed: Bool = false) -> FirstLaunchService {
    guard let start else { return .checking }
    switch start {
    case .waitForSetUp: return .waitsForStart
    case .chooseFirst: return .chooseFirst
    case .keepSource: return .keepSource
    case .normal: break
    }
    guard let s = supervisor else {
      if supervisorFailed { return .failed(HubCopy.failLaunch) }
      return healthRunning ? .running : .starting
    }
    switch s {
    case .running: return .running
    case .starting, .restarting, .unhealthy: return .starting
    case .stopped, .stopping: return .stopped
    case .fault(.crashLoop): return .failed(HubCopy.failCrashLoop)
    case .fault(.launchFailed): return .failed(HubCopy.failLaunch)
    case .fault(.orphanSurvived): return .failed(HubCopy.failOrphan)
    case .foreign: return .failed(HubCopy.failForeign)
    case .portConflict: return .failed(HubCopy.failPort)
    }
  }

  public var isRunning: Bool { self == .running }
}

/// Akcja okna pierwszego uruchomienia. Usługę uruchamia wyłącznie `.startService` (przycisk „Start modularOS” albo
/// „Try again” w kroku 1); żadna inna akcja jej nie dotyka.
public enum FirstLaunchAction: Equatable, Sendable, Hashable {
  case startService
  /// Wybór wobec budowy ze źródeł: okno Set Up na stronie „Your Mac” (tam, gdzie jest dziś).
  case chooseSource
  /// Krok 2: ekran Connect w tym samym oknie (także instalacja Claude Code).
  case connect
  /// Krok 3: wcięcie widoczne i pole „+” z przykładowym zdaniem; agent startuje dopiero po „Start” w polu.
  case showMe
  /// Krok 3 z Claude Code („Set up with Claude”): okno się odsuwa, przy wcięciu otwiera się pole „+” przewodnika.
  /// Samo niczego nie czyta, nie zakłada ani nie uruchamia; agent rusza wyłącznie po „Start” w polu.
  case meetGuide
  /// Krok 3 po „Start” bez odpowiedzi Claude: okno Terminala z sesją przewodnika na wierzch (droga klika w linię
  /// wcięcia, `WidgetLineAction.terminal`); bez znanej sesji sam Terminal.
  case showTerminal
  case toggleMore
  /// Okno Set Up na żądanie (naprawa instalacji).
  case repair
  /// Zakończ tę kopię (wybrano budowę ze źródeł: bez tego trzymałaby blokadę jednej instancji).
  case quitCopy
  /// „Work with someone” bez Tailscale: rozwinięta sekcja „More” z pozycją Tailscale.
  case showTailscale
  /// Pozycje sekcji „More”: jak na dawnej liście.
  case hub(HubAction)
  /// Cichy odnośnik „How modularOS works · 1 min”: pokaz w tym samym oknie (niczego nie uruchamia).
  case howItWorks
}

public struct FirstLaunchButton: Equatable, Sendable, Identifiable {
  public var label: String
  public var action: FirstLaunchAction
  public var enabled: Bool
  public var primary: Bool
  public var id: String { label }
  public init(_ label: String, _ action: FirstLaunchAction, enabled: Bool = true, primary: Bool = false) {
    self.label = label; self.action = action; self.enabled = enabled; self.primary = primary
  }
}

public enum FirstLaunchStep: String, CaseIterable, Sendable { case start, connect, firstAgent }

/// Wiersz listy: znak stanu (albo ikona), tytuł, jedno zdanie, przycisk i ciche odnośniki.
public struct FirstLaunchRow: Equatable, Sendable, Identifiable {
  public var id: String
  public var title: String
  public var text: String
  public var mark: HubMark
  public var next: Bool
  /// Zdanie jest błędem (bursztynowy znak przy wierszu).
  public var error: Bool
  /// Pomocnik rusza (łuk w znaku zamiast przycisku).
  public var busy: Bool
  public var button: FirstLaunchButton?
  public var links: [FirstLaunchButton]
  public var progress: HubInstallProgress?
  /// Klik w wiersz (nil = wiersz nieklikalny).
  public var opens: FirstLaunchAction?
  /// Ikona zamiast znaku stanu (SF Symbol), np. przy naprawie.
  public var icon: String?

  public init(id: String, title: String, text: String, mark: HubMark, next: Bool = false, error: Bool = false,
              busy: Bool = false, button: FirstLaunchButton? = nil, links: [FirstLaunchButton] = [],
              progress: HubInstallProgress? = nil, opens: FirstLaunchAction? = nil, icon: String? = nil) {
    self.id = id; self.title = title; self.text = text; self.mark = mark; self.next = next; self.error = error
    self.busy = busy; self.button = button; self.links = links; self.progress = progress; self.opens = opens
    self.icon = icon
  }
}

/// Fakty okna pierwszego uruchomienia poza `HubFacts`.
public struct FirstLaunchFacts: Equatable, Sendable {
  public var service: FirstLaunchService
  public var hub: HubFacts
  /// Claude Code nie wykryty (usługa albo, przed jej startem, znane miejsca instalacji). nil = nie wiadomo.
  public var claudeMissing: Bool?
  /// Codex na Macu (można podłączyć bez Claude Code).
  public var codex: Bool
  /// Claude odpowiedział w kroku 3 (zapamiętane albo widoczne teraz): sesja przewodnika wywołała `modularos` albo
  /// któraś sesja skończyła turę. Sama żywa sesja tego nie daje.
  public var firstAgent: Bool
  /// Od „Start” w polu przewodnika minęło `GuideStartWatch.waitSeconds`, a Claude nie odpowiedział.
  public var guideWaiting: Bool
  /// „Show me” nie mógł otworzyć pola „+” (wcięcie jeszcze niegotowe).
  public var showMeProblem: String?
  public var moreOpen: Bool
  /// Linia informacji o raportach na tym ekranie: budowa zbiera, nic nie wyłącza, a informacji jeszcze nie pokazano
  /// (albo pokazano ją w tym oknie i raporty są włączone).
  public var reportsNotice: Bool

  /// Brak Claude Code dla listy: odpowiedź pomocnika rozstrzyga; przed nią dysk liczy się tylko wtedy, gdy Claude
  /// Code znalazł (brak na dysku = „nie wiadomo”, bo instalacji bywa więcej, niż znamy miejsc). Dzięki temu zdanie
  /// o wymaganiu nie pada, zanim pomocnik potwierdzi brak.
  public static func claudeMissing(helper: Bool?, onDisk: Bool?) -> Bool? {
    if let h = helper { return !h }
    return onDisk == true ? false : nil
  }

  public init(service: FirstLaunchService, hub: HubFacts, claudeMissing: Bool? = nil, codex: Bool = false,
              firstAgent: Bool = false, showMeProblem: String? = nil, moreOpen: Bool = false, guideWaiting: Bool = false,
              reportsNotice: Bool = false) {
    self.service = service; self.hub = hub; self.claudeMissing = claudeMissing; self.codex = codex
    self.firstAgent = firstAgent; self.showMeProblem = showMeProblem; self.moreOpen = moreOpen
    self.guideWaiting = guideWaiting; self.reportsNotice = reportsNotice
  }
}

/// Linia informacji o raportach na pierwszym ekranie „Get started”: jedno zdanie i odnośnik do Settings › About
/// (przełącznik). Raporty wychodzą od chwili, gdy linia stanęła na ekranie (zapis robi okno), bez kliknięcia.
public struct FirstLaunchReportsLine: Equatable, Sendable {
  public var text: String
  public var link: FirstLaunchButton

  public static let standard = FirstLaunchReportsLine(
    text: TelemetryCopy.firstLine, link: FirstLaunchButton(TelemetryCopy.firstLineLink, .hub(.telemetrySettings)))
}

/// Lista „Get started”: trzy kroki w stałej kolejności z licznikiem „N of 3 done.”, wiersz „Work with someone” pod
/// nimi i zwinięta sekcja „More” (Learn, Review, Obsidian, Tailscale, naprawa). Czysta funkcja faktów.
public struct FirstLaunchList: Equatable, Sendable {
  public var checking: Bool
  public var steps: [FirstLaunchRow]
  /// Zdanie o wymaganiu Claude Code pod nagłówkiem (nil = Claude Code wykryty albo jeszcze nie wiadomo).
  public var requirement: String?
  public var moreOpen: Bool
  public var more: [FirstLaunchRow]
  /// Tailscale zrobiony (wiersz „Work with someone” może zapraszać).
  public var tailscaleReady: Bool
  /// Linia informacji o raportach pod listą (jedno zdanie) z odnośnikiem do przełącznika; nil = bez linii.
  public var reports: FirstLaunchReportsLine?

  public var title: String { HubCopy.windowTitle }
  public var done: Int { steps.filter { $0.mark == .done }.count }
  public var sub: String { HubCopy.firstSub(done) }
  public var footer: String { HubCopy.checklistFooter }

  public init(checking: Bool, steps: [FirstLaunchRow], requirement: String?, moreOpen: Bool, more: [FirstLaunchRow],
              tailscaleReady: Bool, reports: FirstLaunchReportsLine? = nil) {
    self.checking = checking; self.steps = steps; self.requirement = requirement; self.moreOpen = moreOpen
    self.more = more; self.tailscaleReady = tailscaleReady; self.reports = reports
  }

  public static func make(_ f: FirstLaunchFacts, installing: [HubStepID: HubInstallProgress] = [:]) -> FirstLaunchList {
    var steps = [start(f.service), connect(f), firstAgent(f)]
    if let i = steps.firstIndex(where: { HubSteps.open($0.mark) }) {
      steps[i].next = true
      if var b = steps[i].button, b.enabled { b.primary = true; steps[i].button = b }
    }
    let old = HubChecklist.make(f.hub, installing: installing)
    let more = [HubStepID.learn, .review, .obsidian, .tailscale].compactMap { id in old.rows.first { $0.id == id } }
      .map(Self.wrap) + [repair]
    let tailscaleReady = old.rows.first { $0.id == .tailscale }?.mark == .done
    return FirstLaunchList(checking: f.service == .checking, steps: steps,
                           requirement: requirement(f),
                           moreOpen: f.moreOpen, more: more, tailscaleReady: tailscaleReady,
                           reports: f.reportsNotice && f.service != .checking ? .standard : nil)
  }

  /// Zdanie pod nagłówkiem: wymaganie Claude Code tylko wtedy, gdy nie ma ani Claude Code, ani Codexa (wtedy naprawdę
  /// nic nie zadziała bez płatnego planu Claude). Z Codexem bez Claude Code zdanie mówi, co działa, bez wymagania.
  static func requirement(_ f: FirstLaunchFacts) -> String? {
    guard f.claudeMissing == true else { return nil }
    return f.codex ? HubCopy.claudeMissingCodex : HubCopy.claudeRequired
  }

  /// Krok 1: jedyny przycisk, który uruchamia pomocnika.
  static func start(_ s: FirstLaunchService) -> FirstLaunchRow {
    var r = FirstLaunchRow(id: FirstLaunchStep.start.rawValue, title: HubCopy.stepStart, text: HubCopy.startLead, mark: .todo)
    switch s {
    case .checking, .waitsForStart:
      r.button = FirstLaunchButton(HubCopy.startButton, .startService, enabled: s != .checking)
    case .starting:
      r.text = HubCopy.starting; r.mark = .progress; r.busy = true
    case .running:
      r.text = HubCopy.running; r.mark = .done
    case .stopped:
      r.text = HubCopy.stoppedRow
      r.button = FirstLaunchButton(HubCopy.startButton, .startService)
    case let .failed(msg):
      r.text = msg; r.mark = .attention; r.error = true
      r.button = FirstLaunchButton(HubCopy.tryAgain, .startService)
    case .chooseFirst:
      r.text = HubCopy.chooseFirstRow; r.mark = .attention
      r.button = FirstLaunchButton(HubCopy.choose, .chooseSource)
    case .keepSource:
      r.text = HubCopy.keepSourceRow; r.mark = .off
      r.button = FirstLaunchButton(HubCopy.change, .chooseSource)
      r.links = [FirstLaunchButton(HubCopy.quitThisCopy, .quitCopy)]
    }
    return r
  }

  /// Krok 2: dostępny po kroku 1; bez Claude Code (i bez Codexa) instalacja jednym przyciskiem.
  static func connect(_ f: FirstLaunchFacts) -> FirstLaunchRow {
    var r = FirstLaunchRow(id: FirstLaunchStep.connect.rawValue, title: HubCopy.stepConnect, text: HubCopy.connectTodo,
                           mark: .todo)
    guard f.service.isRunning else {
      r.text = HubCopy.connectLocked; r.mark = .off
      r.button = FirstLaunchButton(HubCopy.connectAction, .connect, enabled: false)
      return r
    }
    r.opens = .connect
    switch HubSteps.row(.connect, f.hub).mark {
    case .done: r.text = HubCopy.connectDone; r.mark = .done
    case .attention:
      r.text = HubCopy.connectOutdated; r.mark = .attention
      r.button = FirstLaunchButton(HubCopy.updateAction, .connect)
    case .skipped:
      r.text = HubCopy.connectSkippedRow; r.mark = .skipped
      r.button = FirstLaunchButton(HubCopy.connectAction, .connect)
    default:
      if f.claudeMissing == true && !f.codex {
        r.text = HubCopy.claudeRequired
        r.button = FirstLaunchButton(HubCopy.installClaude, .connect)
      } else {
        r.button = FirstLaunchButton(HubCopy.connectAction, .connect)
      }
    }
    return r
  }

  /// Krok 3 z Claude Code (albo, póki nie wiadomo, bez wykrytego braku): „Set up with Claude” — pierwszym agentem jest
  /// Claude w folderze przewodnika. Bez Claude Code (sam Codex) przewodnik nie ruszy: zostaje „Show me” z przykładowym
  /// zdaniem.
  public static func guideAvailable(_ f: FirstLaunchFacts) -> Bool { f.claudeMissing != true }

  /// Krok 3: po podłączeniu (albo świadomym pominięciu) „Set up with Claude” (albo „Show me”) otwiera pole „+”. Po
  /// „Start” bez odpowiedzi Claude przez `GuideStartWatch.waitSeconds` wiersz mówi, gdzie patrzeć, i daje „Show Terminal”.
  static func firstAgent(_ f: FirstLaunchFacts) -> FirstLaunchRow {
    let guide = guideAvailable(f)
    let label = guide ? HubCopy.setUpWithClaude : HubCopy.showMe
    let action: FirstLaunchAction = guide ? .meetGuide : .showMe
    var r = FirstLaunchRow(id: FirstLaunchStep.firstAgent.rawValue, title: HubCopy.stepFirstAgent,
                           text: guide ? HubCopy.firstAgentGuideLead : HubCopy.firstAgentLead, mark: .todo)
    if f.firstAgent {
      r.text = HubCopy.firstAgentDone; r.mark = .done
      // Krok zalicza tura dowolnej sesji, więc wejście do przewodnika zostaje jako cichy odnośnik.
      if guide { r.links = [FirstLaunchButton(label, action)] }
      return r
    }
    guard f.service.isRunning, WidgetGate.hooksReady(f.hub.hooks) else {
      r.text = HubCopy.firstAgentLocked; r.mark = .off
      r.button = FirstLaunchButton(label, action, enabled: false)
      return r
    }
    if let p = f.showMeProblem { r.text = p; r.error = true }
    r.button = FirstLaunchButton(label, action)
    if guide, f.guideWaiting, f.showMeProblem == nil {
      r.text = HubCopy.guideNoAnswer
      r.mark = .progress
      r.button = FirstLaunchButton(HubCopy.showTerminal, .showTerminal)
      r.links = [FirstLaunchButton(label, action)]
    }
    return r
  }

  static let repair = FirstLaunchRow(id: "repair", title: HubCopy.repairTitle, text: HubCopy.repairText, mark: .off,
                                     button: FirstLaunchButton(HubCopy.repairAction, .repair), icon: "wrench.and.screwdriver")

  /// Pozycja dawnej listy w sekcji „More”: te same zdania i akcje, bez pomarańczowego „następnego kroku”.
  static func wrap(_ r: HubChecklistRow) -> FirstLaunchRow {
    func b(_ h: HubButton) -> FirstLaunchButton { FirstLaunchButton(h.label, .hub(h.action), enabled: h.enabled) }
    return FirstLaunchRow(id: r.id.rawValue, title: r.title, text: r.text, mark: r.mark, button: r.button.map(b),
                          links: r.links.map(b), progress: r.progress, opens: r.opens ? .hub(.goTo(r.id)) : nil)
  }
}

/// Czas od „Start” w polu przewodnika (krok 3). Licznik startów i chwilę ostatniego „Start” podaje sterownik pola
/// (`PlusAgentDriver.guideLaunches`, `lastGuideLaunchAt`), więc zegar liczy od prawdziwego kliknięcia, także gdy okno
/// „Get started” było wtedy zamknięte. Bez chwili sterownika chwilą startu jest pierwsza obserwacja wzrostu licznika
/// (zdanie o braku odpowiedzi nigdy nie pada przed czasem). Czysta logika bez zegara: chwile podaje wołający.
public struct GuideStartWatch: Equatable, Sendable {
  /// Po tylu sekundach od „Start” bez odpowiedzi Claude wiersz kroku 3 mówi, gdzie patrzeć.
  public static let waitSeconds: TimeInterval = 60

  public private(set) var launches = 0
  public private(set) var startedAt: Date?

  public init() {}

  /// Nowa wartość licznika. Wzrost = nowy „Start” (zegar od `launchedAt`, chwili kliknięcia ze sterownika, a bez niej
  /// od tej chwili); spadek = nowy sterownik (zegar stoi). Chwila z przyszłości liczy się jako teraz.
  public mutating func observe(launches n: Int, launchedAt: Date? = nil, now: Date) {
    if n > launches { startedAt = min(launchedAt ?? now, now) } else if n < launches { startedAt = nil }
    launches = n
  }

  /// Minęło `waitSeconds` od ostatniego „Start”.
  public func waiting(now: Date) -> Bool {
    guard let s = startedAt else { return false }
    return now.timeIntervalSince(s) >= Self.waitSeconds
  }
}
