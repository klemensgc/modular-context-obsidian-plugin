// Onboarding 2, pakiet A (projekt.md §4.3, makiety 3.1–3.9, plan.md §1): automat ekranu „Learn how you work”.
// Zdarzenie → stan + efekty; efekty wykonuje `HubController` przez `OnboardingClient`. Zgoda „Allow and read” (odczyt
// bez modelu); notatki powstają potem razem z właścicielem w Terminalu (skill „modularos-notes”, `NotesSkill`), nie
// automatem. Budowa zaczęta we wcześniejszej wersji jest tylko pokazana (z „Stop”), nie da się jej tu zacząć od nowa.
// `learn-preview` (same liczby z `stat`) pada WYŁĄCZNIE po otwarciu ekranu albo „Check again” — nigdy wcześniej.
import Foundation

public enum LearnEvent: Equatable, Sendable {
  /// Użytkownik otworzył krok Learn (pierwsze i każde kolejne otwarcie).
  case opened
  case status(LearnStatus)
  case preview(LearnPreview)
  case failure(HubServiceFailure)
  case claude(Bool)
  case allowRead, notNow, openProjects, toggleProject(String), allProjectsOff, projectsDone
  /// „Not now” w oknie otwartym na prośbę agenta (`modularos show past-prompts`): krok pominięty, ale ekran zostaje
  /// z jednym zdaniem potwierdzenia i „Done”, bez cichego powrotu do listy.
  case notNowAsked
  case chooseScope(LearnScope), build, stop, continueReading, deleteRead, deleteAll, checkAgain, tryAgain, startNow
  /// „Delete everything…” po wyborze: notatki i (albo) historia pracy.
  case deleteChosen(notes: Bool, work: Bool)
  /// Ekran wyniku był na wierzchu (wiersz w menu znika).
  case resultShown
  /// „Open in Terminal” / „Copy command” przy notatkach i wynik wykonania efektu.
  case openNotes, copyNotes, notesDone(NotesOutcome)
  /// Odpowiedź „bez dawnych promptów” padła poza tym ekranem: krok zostaje pominięty bez przejścia dalej, a ekran Learn
  /// pokazuje potem stan z „Start now”, nie to samo pytanie. Dziś żadne inne miejsce o to nie pyta (zgoda pada tylko
  /// tutaj, przyciskiem „Allow and read”).
  case declined
}

public enum NotesAction: Equatable, Sendable { case open, copy }
public enum NotesOutcome: Equatable, Sendable { case opened, copied, failed }
/// Zdanie pod pudełkiem notatek: odesłanie do Connect, stara usługa, potwierdzenie albo błąd.
public enum NotesNote: Equatable, Sendable { case needsConnect, oldService, opened, copied, failed }

public enum LearnEffect: Equatable, Sendable {
  case preview
  case read(excluded: [String])
  case stop
  case seen
  case delete
  /// Usunięcie z wyborem: `notes` (zbiór i notatki) i `work` (historia pracy).
  case deleteScoped(notes: Bool, work: Bool)
  case skip
  case unskip
  case next
  case refresh
  case notes(NotesAction, NotesPaths)
}

public struct LearnFlow: Equatable, Sendable {
  public enum Sub: Equatable, Sendable { case main, projects }

  public private(set) var status: LearnStatus?
  public private(set) var preview: LearnPreview?
  public private(set) var previewAsked = false
  public private(set) var sub: Sub = .main
  public private(set) var excluded: Set<String>?
  public private(set) var scope: LearnScope = .days30
  public private(set) var failure: HubServiceFailure?
  public private(set) var skipped: Bool
  public private(set) var claude: Bool
  /// Ostatnia operacja przed błędem (dla „Try again”).
  public private(set) var lastBuildScope: LearnScope?
  public private(set) var notesNote: NotesNote?
  /// Po „Not now” z prośby agenta ekran pokazuje potwierdzenie (do następnego wejścia w krok).
  public private(set) var skipConfirm = false

  public init(skipped: Bool = false, claude: Bool = true, status: LearnStatus? = nil) {
    self.skipped = skipped; self.claude = claude; self.status = status
  }

  var phase: LearnPhase { status?.phase ?? .idle }
  var hasCollection: Bool { status?.collection != nil || [.read, .building, .paused, .learned].contains(phase) }

  public var excludedPaths: [String] { (excluded ?? preview?.defaultExcluded ?? []).sorted() }

  public mutating func handle(_ e: LearnEvent) -> [LearnEffect] {
    switch e {
    case .opened:
      failure = nil
      skipConfirm = false
      // Przed zgodą tylko liczby i nazwy folderów; po odczycie podgląd nie jest potrzebny.
      if !hasCollection, phase == .idle, !skipped, !previewAsked { previewAsked = true; return [.preview] }
      return []
    case let .status(s):
      status = s
      if failure == .unreachable || failure == .oldService { failure = nil }
      return []
    case let .preview(p):
      preview = p
      if excluded == nil { excluded = p.defaultExcluded }
      return []
    case let .failure(f):
      failure = f
      return []
    case let .claude(c):
      claude = c
      return []
    case .allowRead:
      guard preview != nil, !(preview?.empty ?? true) else { return [] }
      sub = .main
      skipped = false
      return [.read(excluded: excludedPaths)]
    case .notNow:
      // „Not now” przy zgodzie odczytu = pominięcie kroku; przy notatkach = krok zostaje „1 of 2”, idziemy dalej.
      if hasCollection { return [.next] }
      skipped = true
      return [.skip, .next]
    case .notNowAsked:
      if hasCollection { return [.next] }
      skipped = true
      skipConfirm = true
      return [.skip]
    case .declined:
      // Po zgodzie i odczycie odpowiedź już padła: odmowa w innym miejscu niczego nie zmienia.
      if hasCollection || status?.consented == true || skipped { return [] }
      skipped = true
      return [.skip]
    case .startNow:
      skipped = false
      skipConfirm = false
      previewAsked = true
      return [.unskip, .preview]
    case .openProjects:
      sub = .projects
      return []
    case let .toggleProject(p):
      var x = excluded ?? preview?.defaultExcluded ?? []
      if x.contains(p) { x.remove(p) } else { x.insert(p) }
      excluded = x
      return []
    case .allProjectsOff:
      excluded = Set(preview?.projects.map(\.path) ?? [])
      return []
    case .projectsDone:
      sub = .main
      return []
    case let .chooseScope(s):
      scope = s
      return []
    case .build:
      // Learn w Terminalu: okno Set Up nie zaczyna budowy automatem (zostaje w Agent Gallery).
      return []
    case .stop:
      return [.stop]
    case .continueReading:
      return [.read(excluded: excludedPaths)]
    case .deleteRead, .deleteAll:
      preview = nil
      previewAsked = false
      excluded = nil
      return [.delete]
    case let .deleteChosen(notes, work):
      guard notes || work else { return [] }
      if notes { preview = nil; previewAsked = false; excluded = nil }
      return [.deleteScoped(notes: notes, work: work)]
    case .checkAgain:
      previewAsked = true
      return [.preview]
    case .tryAgain:
      failure = nil
      return [.refresh]
    case .resultShown:
      if phase == .learned, status?.learned?.seen == false { return [.seen] }
      return []
    case .openNotes, .copyNotes:
      // Bez Claude Code (brak albo niepołączony) — tylko zdanie z odesłaniem do Connect, nic się nie otwiera.
      guard claude else { notesNote = .needsConnect; return [] }
      guard let p = status?.notes else { notesNote = .oldService; return [] }
      notesNote = nil
      return [.notes(e == .openNotes ? .open : .copy, p)]
    case let .notesDone(o):
      notesNote = o == .opened ? .opened : o == .copied ? .copied : .failed
      return []
    }
  }
}

// MARK: - ekran

public enum LearnScreen {
  /// Z wyłączonym dodatkiem Glauka zdanie pod tytułem nie obiecuje szkiców Glauki ani doradców (ta sama flaga co wiersz
  /// „Sends to a model”); bez Claude Code krok tylko czyta.
  static func lead(_ f: LearnFlow, glauka: Bool) -> String {
    !f.claude ? HubCopy.learnLeadNoClaude : glauka ? HubCopy.learnLead : HubCopy.learnLeadNoGlauka
  }

  /// „Reads from”: bez Claude Code i bez jego sesji na Macu czytany jest tylko katalog Codexa.
  static func readsFrom(_ f: LearnFlow, _ p: LearnPreview?) -> String {
    guard !f.claude, let p, !p.sources.isEmpty else { return HubCopy.readsFromValue }
    return p.sources.contains { $0.id == "claude" && $0.files > 0 } ? HubCopy.readsFromValue : HubCopy.readsFromCodex
  }

  /// „Sends to a model”: zdanie o szkicach Glauki tylko z Claude Code i włączonym dodatkiem Glauka.
  public static func sendsValue(claude: Bool, glauka: Bool) -> String {
    claude && glauka ? HubCopy.sendsValue : HubCopy.sendsValueNoClaude
  }

  /// Ekran Learn w liście ekranów polecenia (`modularos show past-prompts`): klucz znacznika `AgentShowRequest`.
  public static let agentScreen = "past-prompts"

  /// `glauka` = dodatek Glauka włączony; okno podaje go jawnie z `HubController.sources.pluginOn(.glauka)`. Bez podania
  /// (testy, uprząż) zdania jak przy włączonym dodatku. `shown` = okno otwarto na prośbę agenta: nad pytaniem o zgodę
  /// zdanie o wołającym i o tym, że decyduje człowiek (ekran bez tej decyzji, np. „nothing to read yet”, go nie ma).
  /// Znacznik niczego nie zgadza; zgodę daje wyłącznie „Allow and read”. `guideRunning` = żyje sesja przewodnika:
  /// wtedy (i przy prośbie agenta) wiersz „Next, if you want” nie obiecuje promptów w rozmowie przewodnika.
  public static func make(_ f: LearnFlow, now: Date = Date(), timeZone: TimeZone = .current,
                          glauka: Bool = true, shown: AgentShowRequest? = nil, guideRunning: Bool = false) -> HubScreen {
    var s = screen(f, now: now, timeZone: timeZone, glauka: glauka, guideLater: shown == nil && !guideRunning)
    if let r = shown, s.primary?.action == .allowRead { s.blocks.insert(.notice(r.sentence, .none), at: 0) }
    return s
  }

  static func screen(_ f: LearnFlow, now: Date, timeZone: TimeZone, glauka: Bool, guideLater: Bool = true) -> HubScreen {
    let title = HubCopy.learnTitle
    if f.failure == .unreachable && f.status == nil {
      return HubScreen(title: title, lead: lead(f, glauka: glauka), blocks: [.message(HubCopy.serviceDown)],
                       primary: HubButton("Restart", .restartService))
    }
    if f.failure == .oldService {
      return HubScreen(title: title, lead: lead(f, glauka: glauka), blocks: [.message(HubCopy.mismatch)],
                       primary: HubButton(HubCopy.checkForUpdates, .checkUpdates))
    }
    let s = f.status ?? LearnStatus()
    switch s.phase {
    case .reading:
      return reading(s)
    case .read:
      return read(f, s, now: now)
    case .building, .paused:
      return building(f, s, now: now)
    case .learned:
      return learned(s)
    case .stopped:
      // Zatrzymana budowa (albo odczyt) przy gotowym zbiorze: ekran po odczycie z notatkami w Terminalu.
      if s.collection != nil || s.building != nil { return read(f, s, now: now) }
      let d = s.reading?.done ?? 0, t = s.reading?.total ?? 0
      return HubScreen(title: HubCopy.readingTitle, blocks: [.message(HubCopy.readStopped(d, t))],
                       primary: HubButton(HubCopy.continueReading, .continueReading),
                       secondary: [HubButton(HubCopy.deleteWhatWasRead, .deleteRead)])
    case .failed:
      return failed(f, s)
    case .idle:
      if s.collection != nil { return read(f, s, now: now) }
      if f.skipped, f.skipConfirm {
        return HubScreen(title: title, blocks: [.notice(HubCopy.learnSkippedConfirm, .empty)],
                         primary: HubButton(HubCopy.done, .next))
      }
      if f.skipped {
        return HubScreen(title: title, lead: lead(f, glauka: glauka), blocks: [.notice(HubCopy.learnSkipped, .empty)],
                         primary: HubButton(HubCopy.startNow, .learnStart))
      }
      guard let p = f.preview else {
        return HubScreen(title: title, lead: lead(f, glauka: glauka),
                         blocks: [.table([HubTableRow(HubCopy.readsFrom, readsFrom(f, nil)),
                                          HubTableRow(HubCopy.howMuch, "Counting files…")])],
                         primary: HubButton(HubCopy.allowAndRead, .allowRead, enabled: false),
                         secondary: [HubButton(HubCopy.notNow, .notNow)])
      }
      if p.empty {
        return HubScreen(title: title, lead: lead(f, glauka: glauka), blocks: [.notice(HubCopy.nothingToRead, .empty)],
                         primary: HubButton(HubCopy.continue, .next), secondary: [HubButton(HubCopy.checkAgain, .checkAgain)])
      }
      return f.sub == .projects ? projects(f, p) : consent(f, p, glauka: glauka, guideLater: guideLater)
    }
  }

  /// `guideLater`: przewodnik ruszy dopiero po zgodzie, więc dostanie skill notatek (zdanie `nextIfGuide` prawdziwe).
  static func consent(_ f: LearnFlow, _ p: LearnPreview, glauka: Bool = true, guideLater: Bool = true) -> HubScreen {
    let since = HubCopy.monthYear(p.oldest)
    let x = Set(f.excludedPaths)
    let rows = [
      HubTableRow(HubCopy.readsFrom, readsFrom(f, p)),
      HubTableRow(HubCopy.howMuch, "\(HubCopy.count(p.files, "session file")) · \(HubCopy.size(p.bytes))",
                  sub: "\(since) to today · \(HubCopy.count(p.projects.count, "project"))"),
      HubTableRow(HubCopy.keeps, HubCopy.keepsValue),
      HubTableRow(HubCopy.sends, sendsValue(claude: f.claude, glauka: glauka)),
      HubTableRow(HubCopy.nextIf, !f.claude ? HubCopy.nextIfNoClaude
                    : guideLater ? HubCopy.nextIfValue + " " + HubCopy.nextIfGuide : HubCopy.nextIfValue),
      HubTableRow(HubCopy.leavesOut, HubCopy.leavesOutValue(p.projects.filter { x.contains($0.path) }.count, p.projects.count),
                  link: HubButton(HubCopy.change, .openProjects)),
    ]
    return HubScreen(title: HubCopy.learnTitle, lead: lead(f, glauka: glauka), blocks: [.table(rows), .note(HubCopy.learnSoFar)],
                     primary: HubButton(HubCopy.allowAndRead, .allowRead), secondary: [HubButton(HubCopy.notNow, .notNow)])
  }

  /// Wybór projektów (3.2): wyłączone na górze, potem najwięksi; reszta jako jedno zdanie.
  static func projects(_ f: LearnFlow, _ p: LearnPreview) -> HubScreen {
    let x = Set(f.excludedPaths)
    let sorted = p.projects.sorted { (x.contains($0.path) ? 0 : 1, -$0.count) < (x.contains($1.path) ? 0 : 1, -$1.count) }
    let shown = Array(sorted.prefix(7))
    let items = shown.map { pr in
      HubItem(pr.name, trailing: x.contains(pr.path) && pr.privateHint ? HubCopy.looksPrivate : HubCopy.count(pr.count, "line"),
              toggle: !x.contains(pr.path), toggleAction: .toggleProject(pr.path))
    }
    var blocks: [HubBlock] = [.items(header: nil, items)]
    if p.projects.count > shown.count { blocks.append(.note(HubCopy.moreProjects(p.projects.count - shown.count))) }
    return HubScreen(title: HubCopy.projectsTitle, lead: HubCopy.projectsLead, blocks: blocks,
                     primary: HubButton(HubCopy.done, .projectsDone), links: [HubButton(HubCopy.turnAllOff, .allProjectsOff)])
  }

  static func reading(_ s: LearnStatus) -> HubScreen {
    let d = s.reading?.done ?? 0, t = s.reading?.total ?? 0
    return HubScreen(title: HubCopy.readingTitle, lead: HubCopy.readingLead,
                     blocks: [.progress(label: HubCopy.filesProgress(d, t), done: d, total: t), .note(HubCopy.readingNote)],
                     primary: HubButton(HubCopy.continue, .next), secondary: [HubButton(HubCopy.stop, .stop)])
  }

  static func read(_ f: LearnFlow, _ s: LearnStatus, now: Date) -> HubScreen {
    let c = s.collection
    var blocks: [HubBlock] = []
    let groups = s.recent.prefix(3).map { g in
      HubItem(g.project, text: "\(g.agent.isEmpty ? "main" : g.agent) · \(g.src == "codex" ? "Codex" : "Claude Code")",
              trailing: "\(HubCopy.count(g.count, "prompt")) · \(ago(g.lastAt, now: now))")
    }
    if !groups.isEmpty { blocks.append(.items(header: nil, Array(groups))) }
    if let k = c?.skippedFiles, k > 0 { blocks.append(.note(HubCopy.filesLeftOut(k))) }
    let lead = HubCopy.readLead(c?.prompts ?? 0, c?.projects ?? 0, HubCopy.monthYear(c?.from), local: provablyLocal(s))
    if !f.claude {
      // Notatki piszą się w sesji Claude Code: bez niego jeden komunikat zamiast pudełka Terminala.
      blocks.append(.message(HubCopy.noClaudeNotes))
      return HubScreen(title: HubCopy.readTitle, lead: lead, blocks: blocks,
                       primary: HubButton(HubCopy.seeYourPrompts, .seePrompts),
                       secondary: [HubButton(HubCopy.installClaude, .installClaude)],
                       links: [HubButton(HubCopy.deleteEverything, .deleteAll)])
    }
    blocks.append(.box(title: HubCopy.terminalBoxTitle, text: HubCopy.terminalBoxText, choices: []))
    if let n = notesBlock(f) { blocks.append(n) }
    // Po odczycie ekran pokazuje stan z drogą do przeglądu i do usunięcia (wybór „Delete everything…”), nie pytanie.
    var links = [HubButton(HubCopy.seeYourPrompts, .seePrompts), HubButton(HubCopy.deleteEverything, .deleteAll)]
    if f.notesNote == .needsConnect { links.insert(HubButton(HubCopy.goToConnect, .goTo(.connect)), at: 0) }
    return HubScreen(title: HubCopy.readTitle, lead: lead,
                     blocks: blocks, primary: HubButton(HubCopy.openInTerminal, .openNotesTerminal),
                     secondary: [HubButton(HubCopy.copyCommand, .copyNotesCommand)],
                     links: links)
  }

  /// „Nothing has left this Mac” tylko w czystym stanie po odczycie: bez budowy automatem (trwającej, wstrzymanej,
  /// zatrzymanej albo z błędem) i bez wyniku automatu czekającego na Apply — tam model mógł już dostać prompty.
  static func provablyLocal(_ s: LearnStatus) -> Bool {
    s.phase == .read && s.building == nil && s.error == nil && s.vault?.pending != true
  }

  static func notesBlock(_ f: LearnFlow) -> HubBlock? {
    switch f.notesNote {
    case .needsConnect?: return .message(HubCopy.notesNeedConnect)
    case .oldService?: return .message(HubCopy.mismatch)
    case .failed?: return .message(HubCopy.notesFailed)
    case .opened?: return .notice(HubCopy.notesOpened, .none)
    case .copied?: return .notice(HubCopy.notesCopied, .none)
    case nil: return nil
    }
  }

  /// Budowa automatem zaczęta we wcześniejszej wersji: ekran po odczycie + jeden uczciwy wiersz z „Stop”.
  /// Nowej budowy z tego okna nie da się zacząć (tylko Agent Gallery).
  static func building(_ f: LearnFlow, _ s: LearnStatus, now: Date) -> HubScreen {
    let b = s.building
    let row = HubItem(HubCopy.earlierBuildTitle, text: HubCopy.earlierBuild(b?.callsUsed ?? 0, b?.callsPlanned ?? 0),
                      mark: .progress, button: HubButton(HubCopy.stop, .stop))
    var scr = read(f, s, now: now)
    scr.blocks.insert(.items(header: nil, [row]), at: 0)
    return scr
  }

  static func learned(_ s: LearnStatus) -> HubScreen {
    guard let l = s.learned else {
      return HubScreen(title: HubCopy.learnedTitle, primary: HubButton(HubCopy.continue, .next))
    }
    let lines = LearnedLines.make(l)
    // Szlif 13: pierwsza linia (zdanie o projektach) półgruba, tytuły notatek zwykłe, znaczniki po prawej.
    let items = lines.map { HubItem($0.text, trailing: $0.tag, weight: $0.tag == nil ? .semibold : .regular) }
    var blocks: [HubBlock] = [.items(header: nil, items)]
    if let v = s.vault {
      blocks.append(.note(HubCopy.notesCount(v.topics + v.preferences + v.decisions, v.topics, v.preferences, v.decisions)))
    }
    var scr = HubScreen(title: HubCopy.learnedTitle,
                        lead: HubCopy.learnedLead(l.prompts, l.projects, HubCopy.dayMonth(l.from), HubCopy.dayMonth(l.to)),
                        blocks: blocks, primary: HubButton(HubCopy.continue, .next),
                        secondary: [HubButton(HubCopy.openYourVault, .openVault)],
                        links: [HubButton(HubCopy.deleteEverything, .deleteAll)])
    scr.owl = true
    return scr
  }

  /// Szlif 11 (makieta 3.9): gdy prompty są już przeczytane, ekran błędu mówi to zdaniem pod tytułem.
  static func failed(_ f: LearnFlow, _ s: LearnStatus) -> HubScreen {
    // Błąd automatu z wcześniejszej wersji przy gotowym zbiorze: dalej notatki w Terminalu (automatu tu nie ma).
    if s.collection != nil, s.error != .readFailed { return read(f, s, now: Date()) }
    var scr = failedCore(f, s)
    if scr.lead == nil, s.collection != nil, s.error != .limit { scr.lead = HubCopy.readSavedNoNotes }
    return scr
  }

  static func failedCore(_ f: LearnFlow, _ s: LearnStatus) -> HubScreen {
    let t = s.building != nil ? HubCopy.writingTitle : HubCopy.learnTitle
    switch s.error ?? .internalError {
    case .notSignedIn:
      return HubScreen(title: t, blocks: [.message(HubCopy.notSignedIn)], primary: HubButton(HubCopy.tryAgain, .tryAgain),
                       secondary: [HubButton(HubCopy.openTerminal, .openTerminal), HubButton(HubCopy.notNow, .notNow)])
    case .noAnswer:
      return HubScreen(title: t, blocks: [.message(HubCopy.noAnswer)], primary: HubButton(HubCopy.tryAgain, .tryAgain),
                       secondary: [HubButton(HubCopy.notNow, .notNow)])
    case .noClaude:
      return HubScreen(title: t, blocks: [.message(HubCopy.noClaudeNotes)], primary: HubButton(HubCopy.installClaude, .installClaude),
                       secondary: [HubButton(HubCopy.notNow, .notNow)])
    case .limit:
      return building(f, LearnStatus(phase: .paused, consented: true).with(s.building).withCollection(s), now: Date())
    case .readFailed, .internalError:
      return HubScreen(title: t, blocks: [.message(HubCopy.internalError)], primary: HubButton(HubCopy.tryAgain, .tryAgain),
                       secondary: [HubButton(HubCopy.notNow, .notNow)])
    }
  }

  /// „2 h ago”, „5 min ago”, „3 d ago”.
  public static func ago(_ iso: String?, now: Date) -> String {
    guard let iso, let d = parse(iso) else { return "recently" }
    let s = max(0, Int(now.timeIntervalSince(d)))
    if s < 3600 { return "\(max(1, s / 60)) min ago" }
    if s < 86_400 { return "\(s / 3600) h ago" }
    return "\(s / 86_400) d ago"
  }

  /// Godzina wznowienia „14:20” w strefie użytkownika.
  public static func clock(_ iso: String?, timeZone: TimeZone) -> String {
    guard let iso, let d = parse(iso) else { return "a later hour" }
    var c = Calendar(identifier: .gregorian)
    c.timeZone = timeZone
    let h = c.component(.hour, from: d), m = c.component(.minute, from: d)
    return String(format: "%02d:%02d", h, m)
  }

  static func parse(_ iso: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: iso) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: iso)
  }
}

extension LearnStatus {
  func with(_ b: Building?) -> LearnStatus { var s = self; s.building = b; return s }
  func withCollection(_ o: LearnStatus) -> LearnStatus { var s = self; s.collection = o.collection; s.recent = o.recent; s.notes = o.notes; return s }
}
