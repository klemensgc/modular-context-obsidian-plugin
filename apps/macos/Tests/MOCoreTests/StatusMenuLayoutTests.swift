// StatusMenuLayoutTests (WP-ONBOARDING2 §3; zastępuje układ DT-14 / UX1 P2): nagłówek — każdy wiersz tabeli §3.2
// z liczbą pojedynczą i mnogą; kolejność i widoczność pozycji §3.3 dla scen ze zrzutów (spokój, ktoś czeka, pięciu
// czekających, hooki, brak hooków, usługa stoi, bez pluginu, tryb device); bez podwójnych separatorów; teksty pozycji.
import Foundation
import MOCore
import Testing

private func agenci(mine: Int = 4, others: Int = 0, waitingMine: Int = 0, workingMine: Int = 0, waitingOthers: Int = 0,
                    waiting: [MenuWaitingAgent] = [], more: Int = 0, tabs: [MenuTab] = [], focus: [String] = [],
                    plugin: Bool = true) -> MenuAgents {
  MenuAgents(mine: mine, others: others, waitingMine: waitingMine, workingMine: workingMine, waitingOthers: waitingOthers,
             waiting: waiting, moreWaiting: more, tabs: tabs, focusNames: focus, pluginConnected: plugin)
}

private func naglowek(_ a: MenuAgents, daemon: StatusMenuDaemon = .running, hooks: HooksState? = .current) -> String {
  StatusMenuLayout.header(StatusMenuInput(daemon: daemon, agents: a, hooks: hooks))
}

private let taby = [MenuTab(id: "t1", name: "Main", focused: false), MenuTab(id: "t2", name: "Backlog", focused: false),
                    MenuTab(id: "t3", name: "Website", focused: false)]
private let czeka = MenuWaitingAgent(id: "a2", name: "Landing copy", ask: .question)

@Suite struct StatusMenuLayoutTests {
  // MARK: nagłówek §3.2

  @Test func naglowekKazdyWierszTabeli() {
    #expect(naglowek(agenci(), daemon: .failed) == "Agents service isn't running")                       // 1
    #expect(naglowek(agenci(), daemon: .starting) == "Starting…")                                        // 2
    for h in [HooksState.missing, .skipped, .failed] {                                                   // 3
      #expect(naglowek(agenci(mine: 0), hooks: h) == "Not connected to your agents")
    }
    #expect(naglowek(agenci(mine: 0), hooks: .outdated) == "No agents running")
    #expect(naglowek(agenci(mine: 2), hooks: .missing) == "2 agents · all quiet", "z agentami: zwykły nagłówek")
    #expect(naglowek(agenci(waitingMine: 1)) == "4 agents · 1 needs you")                                 // 4
    #expect(naglowek(agenci(waitingMine: 2)) == "4 agents · 2 need you")
    #expect(naglowek(agenci(mine: 1, waitingMine: 1)) == "1 agent · 1 needs you")
    #expect(naglowek(agenci(waitingOthers: 2)) == "4 agents · 2 waiting in Recent")                       // 5
    #expect(naglowek(agenci(workingMine: 3)) == "4 agents · 3 working")                                   // 6
    #expect(naglowek(agenci()) == "4 agents · all quiet")                                                 // 7
    #expect(naglowek(agenci(mine: 1)) == "1 agent · all quiet")
    #expect(naglowek(agenci(mine: 0, others: 5, waitingOthers: 1)) == "5 agents running · 1 needs you")  // 8
    #expect(naglowek(agenci(mine: 0, others: 5, waitingOthers: 2)) == "5 agents running · 2 need you")
    #expect(naglowek(agenci(mine: 0, others: 1, waitingOthers: 1)) == "1 agent running · 1 needs you")
    #expect(naglowek(agenci(mine: 0, others: 5)) == "5 agents running · none on your list")              // 9
    #expect(naglowek(agenci(mine: 0)) == "No agents running")                                             // 10
  }

  /// Kolejność wierszy: czekający moi wygrywa z czekającymi w Others i pracującymi.
  @Test func naglowekPierwszyPasujacyWygrywa() {
    #expect(naglowek(agenci(waitingMine: 1, workingMine: 2, waitingOthers: 3)) == "4 agents · 1 needs you")
    #expect(naglowek(agenci(workingMine: 2, waitingOthers: 3)) == "4 agents · 3 waiting in Recent")
  }

  // MARK: pozycje §3.3

  @Test func spokoj() {
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(tabs: taby)))
    #expect(e == [.header("4 agents · all quiet"), .separator, .focus(title: "Pinned agents: None", tabs: taby),
                  .separator, .settings, .setUp, .showGuide, .quit])
    #expect(!e.contains { if case .module = $0 { return true } else { return false } }, "bez wiersza modułu poza device")
  }

  @Test func ktosCzeka() {
    let t = [MenuTab(id: "t1", name: "Main", focused: true)] + taby.dropFirst()
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(waitingMine: 1, waiting: [czeka], tabs: t, focus: ["Main"])))
    #expect(e == [.header("4 agents · 1 needs you"), .waiting(czeka), .separator,
                  .focus(title: "Pinned agents: Main", tabs: t), .separator, .settings, .setUp, .showGuide, .quit])
    #expect(e[1].dot && e[1].isAction)
  }

  @Test func pieciuCzekajacychTrzyWierszePlusReszta() {
    let w = (1...3).map { MenuWaitingAgent(id: "a\($0)", name: "A\($0)", ask: .waiting) }
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(waitingMine: 5, waiting: w, more: 2, tabs: taby)))
    #expect(Array(e[1...4]) == w.map(StatusMenuEntry.waiting) + [.moreWaiting(2)])
    #expect(!StatusMenuEntry.moreWaiting(2).isAction)
    #expect(StatusMenuLayout.moreWaiting(2) == "+2 more waiting")
  }

  @Test func hookiPodNaglowkiemTylkoGdyTrzeba() {
    let out = StatusMenuLayout.entries(StatusMenuInput(hooks: .outdated))
    #expect(Array(out.prefix(2)) == [.header("No agents running"), .hooks(.outdated)])
    #expect(StatusMenuHooks.outdated.title == "Update Agent Hooks…")
    #expect(StatusMenuHooks.outdated.sentence == "modularOS changed. Update so new sessions keep reporting.")
    let brak = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(mine: 0), hooks: .missing))
    #expect(Array(brak.prefix(2)) == [.header("Not connected to your agents"), .hooks(.connect(dot: true))])
    #expect(StatusMenuHooks.connect(dot: true).title == "Connect Your Agents…")
    #expect(StatusMenuHooks.connect(dot: true).sentence == "Without hooks the widget stays empty.")
    #expect(StatusMenuHooks.failed.title == "Fix Agent Hooks…")
    #expect(StatusMenuHooks.failed.sentence == "Something is off. Opens Get started › Connect your agents.")
    #expect(!StatusMenuEntry.hooks(.connect(dot: false)).dot, "pominięte świadomie: bez kropki")
    #expect(StatusMenuEntry.hooks(.connect(dot: true)).dot && StatusMenuEntry.hooks(.failed).dot)
    for h in [HooksState.current, nil] {
      #expect(!StatusMenuLayout.entries(StatusMenuInput(hooks: h)).contains { if case .hooks = $0 { true } else { false } })
    }
  }

  @Test func uslugaStoi() {
    let e = StatusMenuLayout.entries(StatusMenuInput(daemon: .failed, agents: agenci(waiting: [czeka], tabs: taby), hooks: .outdated))
    #expect(e == [.header("Agents service isn't running"), .restartService, .separator, .settings, .setUp, .showGuide, .quit])
    #expect(StatusMenuEntry.restartService.dot && StatusMenuEntry.restartService.isAction)
    #expect(StatusMenuLayout.restartService == "Restart Agents Service")
  }

  @Test func bezPluginuBezFocusu() {
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(mine: 0, others: 5, plugin: false)))
    #expect(Array(e.prefix(2)) == [.header("5 agents running · none on your list"),
                                    .hint("Pin agents in the notch to keep them on your list")])
    #expect(!StatusMenuEntry.hint(StatusMenuLayout.pinHint).isAction)
    #expect(!e.contains { if case .focus = $0 { return true } else { return false } })
    // Plugin bez tabów też bez pozycji; samo skupienie (taby zniknęły) — pozycja zostaje.
    #expect(!StatusMenuLayout.entries(StatusMenuInput(agents: agenci(tabs: []))).contains { if case .focus = $0 { true } else { false } })
    let tylko = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(tabs: [], focus: ["Docs"], plugin: false)))
    #expect(tylko.contains(.focus(title: "Pinned agents: Docs", tabs: [])))
  }

  @Test func trybDeviceIRestart() {
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(tabs: taby), runsDevice: true, module: .unconfirmed,
                                                     restartNeeded: true))
    #expect(e == [.header("4 agents · all quiet"), .restartForMode, .module(.unconfirmed), .separator,
                  .focus(title: "Pinned agents: None", tabs: taby), .separator, .settings,
                  .setUp, .showGuide, .quit])
    #expect(StatusMenuEntry.restartForMode.dot && StatusMenuEntry.restartForMode.symbol == nil)
    #expect(StatusMenuLayout.restartForMode == "Restart to Apply Mode")
    // K0-86: bez modułu na USB nic nie jest błędem.
    let bez = StatusMenuLayout.entries(StatusMenuInput(runsDevice: true, module: .noDriver, modulePresent: false))
    #expect(bez.contains(.module(.absent)) && !StatusMenuEntry.module(.absent).isAction)
    #expect(StatusMenuEntry.module(.noDriver).isAction)
    #expect(StatusMenuLayout.moduleTitle(.absent) == "moduleONE: not connected")
    #expect(StatusMenuLayout.moduleTitle(.unconfirmed) == "moduleONE: connected · check its screen")
  }

  @Test func aktualizacje() {
    let teraz = StatusMenuLayout.entries(StatusMenuInput(update: .install(version: "1.0.1")))
    #expect(teraz[1] == .installUpdate(version: "1.0.1") && teraz[1].dot)
    #expect(!StatusMenuLayout.flat(teraz).contains(.checkUpdates), "jest pozycja 4 — bez Check for Updates")
    #expect(StatusMenuLayout.installUpdateTitle("1.0.1") == "Install Update 1.0.1…")
    #expect(StatusMenuLayout.installUpdateTitle(nil) == "Install Update…")
    let spr = StatusMenuLayout.entries(StatusMenuInput(update: .check))
    #expect(Array(spr.suffix(5)) == [.settings, .setUp, .showGuide, .checkUpdates, .quit])
    #expect(!StatusMenuLayout.flat(StatusMenuLayout.entries(StatusMenuInput(update: nil))).contains(.checkUpdates))
  }

  /// Build lokalny: nowsza wersja na main = „Update modularOS… · N changes” u góry, bez
  /// „Check for Updates…” na dole; bez nowszej wersji — „Check for Updates…” jak przy Sparkle.
  @Test func aktualizacjaZGita() {
    let jest = StatusMenuLayout.entries(StatusMenuInput(update: .available(changes: 3)))
    #expect(jest[1] == .updateApp(changes: 3))
    #expect(!StatusMenuLayout.flat(jest).contains(.checkUpdates), "jest nowsza wersja — bez Check for Updates")
    #expect(jest[1].isAction && !jest[1].dot && jest[1].symbol == "arrow.down.circle", "wyraźne, ale bez kropki")
    #expect(StatusMenuLayout.updateAppTitle(3) == "Update modularOS… · 3 changes")
    #expect(StatusMenuLayout.updateAppTitle(1) == "Update modularOS… · 1 change")
    #expect(StatusMenuLayout.updateAppTitle(nil) == "Update modularOS…")
    #expect(StatusMenuLayout.updateAppTitle(0) == "Update modularOS…")
    let brak = StatusMenuLayout.entries(StatusMenuInput(update: .check))
    #expect(!brak.contains { if case .updateApp = $0 { return true } else { return false } })
    #expect(StatusMenuLayout.flat(brak).contains(.checkUpdates))
  }

  /// Sygnały dawnej białej kropki na ikonie są pozycjami menu.
  @Test func sygnalyDawnejKropkiSaWMenu() {
    // prośby na tablicy bez widocznego czekającego agenta → „N decisions waiting” z kropką, nieklikalne
    let p = StatusMenuLayout.entries(StatusMenuInput(pending: 2))
    #expect(p.contains(.pendingRequests(2)))
    #expect(StatusMenuEntry.pendingRequests(2).dot && !StatusMenuEntry.pendingRequests(2).isAction)
    #expect(StatusMenuEntry.pendingRequests(2).symbol == nil)
    #expect(StatusMenuLayout.pendingRequests(1) == "1 decision waiting")
    #expect(StatusMenuLayout.pendingRequests(2) == "2 decisions waiting")
    #expect(!StatusMenuLayout.entries(StatusMenuInput()).contains(.pendingRequests(0)), "zero próśb: bez wiersza")
    // widać czekającego agenta: on niesie sygnał, bez drugiego wiersza
    let a = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(waiting: [czeka]), pending: 1))
    #expect(a.contains(.waiting(czeka)) && !a.contains(.pendingRequests(1)))
    // usługa nie działa: bez wiersza próśb (liczba byłaby nieaktualna)
    #expect(!StatusMenuLayout.entries(StatusMenuInput(daemon: .failed, pending: 2)).contains(.pendingRequests(2)))
    // hooki nieaktualne i przypomnienie Sparkle — pozycje z kropką
    #expect(StatusMenuLayout.entries(StatusMenuInput(hooks: .outdated)).contains(.hooks(.outdated)))
    #expect(StatusMenuLayout.entries(StatusMenuInput(update: .install(version: "1.0.2"))).contains(.installUpdate(version: "1.0.2")))
  }

  /// Podmenu „Mode” usunięte (D5): w menu nie ma wyboru trybu.
  @Test func bezPodmenuMode() {
    for i in [StatusMenuInput(), StatusMenuInput(runsDevice: true, restartNeeded: true)] {
      #expect(StatusMenuLayout.entries(i).allSatisfy { e in
        switch e {
        case .header, .hint, .restartService, .hooks, .installUpdate, .waiting, .moreWaiting, .module, .separator, .sounds,
             .focus, .following, .restartForMode, .showGuide, .setupMac, .healthCheck, .settings, .checkUpdates, .quit,
             .updateApp, .pendingRequests, .restartToUpdate, .preparingUpdate, .prepareFailed, .glauka, .glaukaDesk, .help, .perspective, .secrets, .setUp, .learning, .notesReady, .askClaude, .notch, .peopleWaiting: return true
        }
      })
    }
  }

  /// „Talk to the modularOS guide…”: tylko przy włączonym przełączniku sterowania i obecnym Claude Code, zaraz po
  /// „Settings…”. Pozycja jest akcją (otwiera pole przewodnika), nie ma kropki „czeka na ciebie”.
  @Test func askClaudeTylkoZPrzelacznikiemIClaudeCode() throws {
    func entries(_ sw: Bool, _ claude: Bool) -> [StatusMenuEntry] {
      var i = StatusMenuInput()
      i.agentSwitch = sw
      i.claudeCode = claude
      return StatusMenuLayout.entries(i)
    }
    for (sw, claude) in [(false, false), (false, true), (true, false)] {
      #expect(!entries(sw, claude).contains(.askClaude), "przełącznik \(sw), Claude Code \(claude)")
    }
    let on = entries(true, true)
    let i = try #require(on.firstIndex(of: .settings))
    #expect(on[i + 1] == .askClaude, "\(on)")
    #expect(StatusMenuEntry.askClaude.isAction && !StatusMenuEntry.askClaude.dot)
    #expect(StatusMenuLayout.askClaude == "Talk to the modularOS guide…")
    #expect(on.filter { $0 == .askClaude }.count == 1)
  }

  @Test func separatoryNigdyNaBrzeguAniPodwojne() {
    let sceny: [StatusMenuInput] = [
      StatusMenuInput(), StatusMenuInput(daemon: .failed), StatusMenuInput(daemon: .starting),
      StatusMenuInput(agents: agenci(waiting: [czeka], tabs: taby), hooks: .outdated, update: .install(version: nil)),
      StatusMenuInput(runsDevice: true, restartNeeded: true), StatusMenuInput(update: .check),
    ]
    for i in sceny {
      let u = StatusMenuLayout.entries(i)
      #expect(u.first != .separator && u.last != .separator)
      for (a, b) in zip(u, u.dropFirst()) { #expect(!(a == .separator && b == .separator)) }
    }
  }

  // MARK: teksty

  @Test func dzwiekIFocusTytuly() {
    #expect(StatusMenuLayout.soundsTitle(on: false) == "Sounds: Off")
    #expect(StatusMenuLayout.soundsTitle(on: true) == "Sounds: On")
    #expect(StatusMenuEntry.sounds(on: false).isAction)
    #expect(StatusMenuLayout.focusTitle([]) == "Pinned agents: None")
    #expect(StatusMenuLayout.focusTitle(["Main"]) == "Pinned agents: Main")
    #expect(StatusMenuLayout.focusTitle(["Main", "Docs"]) == "Pinned agents: Main, Docs")
    #expect(StatusMenuLayout.focusTitle(["Main", "Docs", "Web"]) == "Pinned agents: 3")
    #expect(StatusMenuLayout.focusTitle(["Bardzo długa nazwa taba"]) == "Pinned agents: Bardzo długa nazw…")
    #expect(StatusMenuLayout.focusLead == "Pinned agents can interrupt you")
    #expect(StatusMenuLayout.clearFocus == "Unpin All")
  }

  @Test func wierszAgenta() {
    #expect(StatusMenuLayout.agentTitle("Landing copy") == "Landing copy")
    let dluga = String(repeating: "x", count: 40)
    #expect(StatusMenuLayout.agentTitle(dluga) == String(repeating: "x", count: 35) + "…")
    #expect(StatusMenuLayout.agentTitle(String(repeating: "y", count: 36)).count == 36)
    #expect(StatusMenuLayout.agentTitle("  ") == "Agent")
    #expect(StatusMenuLayout.agentSentence(.permission) == "Asks for permission")
    #expect(StatusMenuLayout.agentSentence(.question) == "Asks a question")
    #expect(StatusMenuLayout.agentSentence(.waiting) == "Waiting for you")
    #expect(StatusMenuLayout.showGuide == "How modularOS works" && StatusMenuLayout.healthCheck == "Health Check…")
  }

  // MARK: menu, okna i teksty

  /// Podpowiedź tylko, gdy działają wyłącznie agenci spoza listy i usługa żyje.
  @Test func podpowiedzTylkoBezMoichAgentow() {
    #expect(StatusMenuLayout.hint(StatusMenuInput(agents: agenci(mine: 0, others: 3))) == "Pin agents in the notch to keep them on your list")
    #expect(StatusMenuLayout.hint(StatusMenuInput(agents: agenci(mine: 1, others: 3))) == nil)
    #expect(StatusMenuLayout.hint(StatusMenuInput(agents: agenci(mine: 0, others: 0))) == nil)
    #expect(StatusMenuLayout.hint(StatusMenuInput(daemon: .failed, agents: agenci(mine: 0, others: 3))) == nil)
    let e = StatusMenuLayout.entries(StatusMenuInput(agents: agenci(mine: 0, others: 3, waitingOthers: 1)))
    #expect(Array(e.prefix(2)) == [.header("3 agents running · 1 needs you"), .hint(StatusMenuLayout.pinHint)])
  }

  /// Każda pozycja akcji ma ikonę (kropka ● albo symbol), wiersze stanu — nie; dźwięk widać na ikonie.
  @Test func ikonyPrzyWszystkichAkcjach() {
    let akcje: [StatusMenuEntry] = [.restartService, .hooks(.outdated), .hooks(.connect(dot: false)), .installUpdate(version: nil),
                                    .waiting(czeka), .module(.noDriver), .sounds(on: false), .sounds(on: true),
                                    .focus(title: "Pinned agents: None", tabs: []), .restartForMode, .showGuide, .setupMac, .healthCheck, .settings,
                                    .checkUpdates, .updateApp(changes: 3), .updateApp(changes: nil), .quit]
    for a in akcje {
      #expect(a.isAction)
      #expect(a.dot != (a.symbol != nil), "dokładnie jedno: kropka albo symbol — \(a)")
    }
    for i in [StatusMenuEntry.header("x"), .hint("x"), .moreWaiting(1), .separator, .module(.absent)] {
      #expect(i.symbol == nil && !i.dot)
    }
    #expect(StatusMenuEntry.sounds(on: false).symbol == "speaker.slash")
    #expect(StatusMenuEntry.sounds(on: true).symbol == "speaker.wave.2")
    #expect(StatusMenuEntry.glauka.isAction && !StatusMenuEntry.glauka.dot)  // GLAUKA-AUTOPILOT F2: Show/Hide Glauka
    #expect(StatusMenuEntry.glaukaDesk.isAction && !StatusMenuEntry.glaukaDesk.dot)  // Galeria 1A: Agent Gallery…
    #expect(StatusMenuEntry.healthCheck.symbol == "stethoscope" && StatusMenuEntry.settings.symbol == "gearshape")
    #expect(StatusMenuEntry.focus(title: "", tabs: []).symbol == "scope" && StatusMenuEntry.showGuide.symbol == "play.circle")
    #expect(StatusMenuEntry.setupMac.symbol == "checklist" && !StatusMenuEntry.setupMac.dot)
  }

  /// Onboarding 2 (kadr 7.1): jedno „Get started…” tuż pod Settings, bez „Show Guide” / „Set Up This Mac…” / „Health Check…”.
  @Test func setUpThisMacPodShowGuide() {
    let sceny: [StatusMenuInput] = [
      StatusMenuInput(), StatusMenuInput(daemon: .failed), StatusMenuInput(daemon: .starting),
      StatusMenuInput(agents: agenci(waiting: [czeka], tabs: taby), hooks: .outdated, update: .install(version: nil)),
      StatusMenuInput(runsDevice: true, restartNeeded: true), StatusMenuInput(update: .check),
    ]
    for i in sceny {
      let e = StatusMenuLayout.flat(StatusMenuLayout.entries(i))
      guard let g = e.firstIndex(of: .settings), g + 1 < e.count else { Issue.record("brak Settings"); continue }
      #expect(e[g + 1] == .setUp)
      // Pokaz „How modularOS works” zaraz pod „Get started…” (dawny selektor „Show Guide”).
      #expect(g + 2 < e.count && e[g + 2] == .showGuide)
      #expect(e.filter { $0 == .setUp }.count == 1 && e.filter { $0 == .showGuide }.count == 1 && !e.contains(.setupMac))
    }
    #expect(StatusMenuLayout.setUp == "Get started…", "pozycja menu otwiera listę Get started")
    #expect(StatusMenuLayout.setupMac == "Set Up This Mac…")
    #expect(StatusMenuEntry.setupMac.isAction)
  }

  // MARK: Galeria 1A — cztery grupy MECE (projekt §2)

  @Test func galeriaGrupyNowGlaukaAgentsApp() {
    var input = StatusMenuInput(agents: agenci(tabs: taby), runsDevice: true, module: .absent, soundsOn: true)
    input.glauka = true
    input.gallery = true
    let e = StatusMenuLayout.entries(input)
    #expect(!StatusMenuLayout.flat(e).contains { if case .sounds = $0 { true } else { false } }, "Sounds w Settings › Notifications")
    let g = e.split(separator: .separator).map(Array.init)
    #expect(g.count == 4)
    #expect(g[0].first == .header("4 agents · all quiet") && g[0].contains(.module(.absent)))
    #expect(g[1] == [.glauka, .glaukaDesk])
    #expect(g[2] == [.focus(title: "Pinned agents: None", tabs: taby)])
    #expect(g[3] == [.settings, .setUp, .showGuide, .quit])
    // wiersze na najwyższym poziomie (zrzut referencyjny 13 → 9; tu bez hooków)
    #expect(e.filter { $0 != .separator }.count <= 9)
  }

  @Test func galeriaPerspectiveTylkoZDoradcami() {
    var i = StatusMenuInput(agents: agenci(tabs: taby))
    i.glauka = true
    i.gallery = true
    #expect(!StatusMenuLayout.entries(i).contains { if case .perspective = $0 { true } else { false } })
    i.advisors = ["First principles", "Leverage"]
    let e = StatusMenuLayout.entries(i)
    #expect(e.contains(.perspective(active: "Glauka", names: ["Glauka", "First principles", "Leverage"])))
    let g = e.split(separator: .separator).map(Array.init)
    #expect(g[1] == [.glauka, .perspective(active: "Glauka", names: ["Glauka", "First principles", "Leverage"]), .glaukaDesk])
    #expect(StatusMenuLayout.perspectiveTitle("Leverage") == "Perspective: Leverage")
    #expect(StatusMenuEntry.perspective(active: "", names: []).symbol == "person.2")
  }

  /// Wartości domyślne (dodatki wyłączone): bez pozycji Glauki, perspektyw, biurka i Secrets, także gdy ich dane są.
  @Test func wylaczoneDodatkiBezPozycjiWMenu() {
    var i = StatusMenuInput(agents: agenci(tabs: taby))
    i.advisors = ["First principles"]
    let e = StatusMenuLayout.flat(StatusMenuLayout.entries(i))
    #expect(!e.contains(.glauka) && !e.contains(.glaukaDesk))
    #expect(!e.contains { if case .perspective = $0 { true } else if case .secrets = $0 { true } else { false } })
    // każdy dodatek odsłania tylko swoje pozycje
    i.glauka = true
    var f = StatusMenuLayout.entries(i)
    #expect(f.contains(.glauka) && !f.contains(.glaukaDesk))
    #expect(f.contains { if case .perspective = $0 { true } else { false } })
    i.glauka = false
    i.gallery = true
    i.secretsActive = 0
    f = StatusMenuLayout.entries(i)
    #expect(f.contains(.glaukaDesk) && f.contains(.secrets(active: 0)) && !f.contains(.glauka))
  }

  @Test func galeriaTytuly() {
    #expect(StatusMenuLayout.glaukaDesk == "Agent Gallery…")
    #expect(StatusMenuLayout.glaukaTitle(hidden: false, key: "⌥G") == "Hide Glauka ⌥G")
    #expect(StatusMenuLayout.glaukaTitle(hidden: true, key: "⌥G") == "Show Glauka ⌥G")
    #expect(StatusMenuLayout.glaukaTitle(hidden: true, key: nil) == "Show Glauka")
    #expect(StatusMenuEntry.help(items: []).symbol == "questionmark.circle" && StatusMenuEntry.help(items: []).isAction)
    #expect(StatusMenuEntry.glaukaDesk.symbol == "rectangle.stack.person.crop")
  }

  // MARK: licznik próśb Multiplayera (Hide zawsze chowa sowę People, MULTIPLAYER-OD-NOWA §3)

  /// Liczba obok ikony: „ N” przy czekających prośbach, pusto przy zerze; zaległe rutyny niczego nie dokładają
  /// (`showsRoutineCount = false`).
  @Test func licznikPrzyIkonie() {
    var i = StatusMenuInput(agents: agenci())
    #expect(StatusMenuLayout.badge(i) == "")
    i.waitingCount = 1
    #expect(StatusMenuLayout.badge(i) == " 1")
    i.waitingCount = 12
    #expect(StatusMenuLayout.badge(i) == " 12")
    #expect(StatusMenuLayout.iconLine(i) == "modularOS — 4 agents · all quiet · 12 requests are waiting for you")
    i.waitingCount = 0
    i.routinesDue = 5
    #expect(!StatusMenuLayout.showsRoutineCount)
    #expect(StatusMenuLayout.badge(i) == "", "rutyny ukryte: bez liczby")
    #expect(StatusMenuLayout.iconLine(i) == "modularOS — 4 agents · all quiet")
    i.waitingCount = 2
    #expect(StatusMenuLayout.badge(i) == " 2", "rutyny nie dokładają do liczby próśb")
  }

  /// Wiersz u góry menu (zaraz pod nagłówkiem), liczba pojedyncza i mnoga, z kropką i akcją; przy zerze (także przy
  /// wyłączonym Multiplayerze, `NotchVisibility.waitingCount` = 0) wiersza nie ma.
  @Test func wierszCzekajacychProsb() {
    var i = StatusMenuInput(agents: agenci(waitingMine: 1, waiting: [czeka]))
    #expect(!StatusMenuLayout.entries(i).contains { if case .peopleWaiting = $0 { true } else { false } })
    i.waitingCount = NotchVisibility.waitingCount(asks: 2, pairing: true, multiplayerOn: false)
    #expect(i.waitingCount == 0 && !StatusMenuLayout.entries(i).contains { if case .peopleWaiting = $0 { true } else { false } })
    i.waitingCount = NotchVisibility.waitingCount(asks: 1, pairing: false, multiplayerOn: true)
    let one = StatusMenuLayout.entries(i)
    #expect(one[0] == .header("4 agents · 1 needs you") && one[1] == .peopleWaiting(1) && one[2] == .waiting(czeka))
    #expect(StatusMenuLayout.peopleWaiting(1) == "1 request is waiting for you")
    i.waitingCount = 3
    #expect(StatusMenuLayout.entries(i)[1] == .peopleWaiting(3))
    #expect(StatusMenuLayout.peopleWaiting(3) == "3 requests are waiting for you")
    #expect(StatusMenuEntry.peopleWaiting(3).dot && StatusMenuEntry.peopleWaiting(3).isAction)
    #expect(StatusMenuEntry.peopleWaiting(3).symbol == nil, "kropka zajmuje miejsce ikony")
  }
}
