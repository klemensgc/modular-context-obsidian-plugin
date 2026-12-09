// Okno „Repair modularOS”: zdania mówią prawdę w obu trybach. Gotowa aplikacja ma trzy strony (This Mac, Your vault,
// Installed by modularOS), budowa ze źródeł cztery (ze stroną „What modularOS may do”). Każde zdanie, które składa
// `SetupViewBuilders` (strona This Mac z prawdziwego automatu `SetupSession`, szuflady, uwagi, błędy sprawdzania,
// źródła i etapy budowniczego) oraz zdania kontrolera i wiersza Health, nie wskazuje strony ani przycisku, których
// w danym trybie nie ma, a nazwę strony w cudzysłowie bierze z listy stron tego trybu. Prośba o stronę zgód
// w gotowej aplikacji otwiera „Your vault” (okno i kontroler, jedno miejsce prawdy: `SetupPage.shown`). Okno Health
// nazywa okno Repair jego dzisiejszą nazwą. Bez procesów, okien, silnika i usługi.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// Tytuły wierszy, jakie podaje silnik (część to żargon; okno pokazuje nazwy po ludzku).
private let engineTitles: [SetupStepID: String] = [
  .daemon: "Agents service", .hooks: "Agent hooks", .claude: "Claude Code", .claudeLogin: "Signed in to Claude",
  .obsidian: "Obsidian", .vault: "Your vault", .plugin: "modular-context plugin", .pluginOn: "Obsidian connected",
  .claudePerms: "Claude Code permissions in your vault", .fda: "Full Disk Access", .gmail: "Gmail",
  .calendar: "Google Calendar", .clt: "Apple developer tools", .brew: "Homebrew", .packages: "Python, Node and Git",
]

private let onlyIfObsidian = "Only needed if you turn on Set up Obsidian and my vault."
private let noTools = "Not available in this build without Python 3.10 or newer and Git. Run xcode-select --install in Terminal and install Python from python.org, then press Check again."

private func row(_ id: SetupStepID, _ state: SetupState, detail: String = "") -> SetupStepRow {
  let s = id.spec
  return SetupStepRow(id: id, phase: s.phase, order: s.order, title: engineTitles[id] ?? id.rawValue, state: state,
                      detail: detail, fixer: s.fixer, run: s.run, needs: s.consents.contains(.admin) ? [.admin, .network] : [],
                      consent: s.consents, deps: s.deps)
}

/// Automat po jednym `check` z podanymi wierszami (reszta `ok`).
private func session(_ consents: Set<SetupConsentID>, _ rows: [SetupStepID: (SetupState, String)]) -> SetupSession {
  var s = SetupSession(consents: consents, showMeFirst: false, scope: .appWindow)
  _ = s.handle(.start)
  guard let t = s.runningToken else { Issue.record("check nie ruszył"); return s }
  _ = s.handle(.engineEvent(token: t, .start(SetupStartEvent(cmd: "check", engine: "1.1.0", dry: false, ts: ""))))
  for id in SetupStepID.allCases {
    let (st, d) = rows[id] ?? (.ok, "")
    _ = s.handle(.engineEvent(token: t, .step(row(id, st, detail: d))))
  }
  let end = SetupEndEvent(cmd: "check", exit: 3, ok: 0, warn: 0, fail: 0, info: 0, ts: "")
  _ = s.handle(.engineEvent(token: t, .end(end)))
  _ = s.handle(.engineFinished(token: t, .finished(end)))
  return s
}

private let allConsents: Set<SetupConsentID> = [.tools, .admin, .claude, .app, .obsidian, .files, .gmail, .calendar]

/// Stany automatu, które dają wszystkie rodzaje zdań strony This Mac.
private func sessions() -> [SetupSession] {
  var out: [SetupSession] = []
  // Bez zgód: kroki bez zgody i kroki „Only needed if …”.
  out.append(session([], [.claude: (.missing, ""), .claudeLogin: (.missing, ""), .obsidian: (.off, onlyIfObsidian),
                          .vault: (.off, onlyIfObsidian), .plugin: (.off, onlyIfObsidian), .daemon: (.missing, ""),
                          .gmail: (.missing, ""), .packages: (.missing, ""), .clt: (.missing, "")]))
  // Zgody są, zależności nie: „Waits for …”.
  out.append(session(allConsents, [.claude: (.missing, ""), .claudeLogin: (.missing, ""), .daemon: (.broken, "Not running."),
                                   .hooks: (.missing, ""), .vault: (.missing, ""), .plugin: (.missing, ""),
                                   .pluginOn: (.missing, ""), .claudePerms: (.missing, ""), .gmail: (.missing, ""),
                                   .brew: (.missing, ""), .packages: (.missing, "")]))
  // Gotowa aplikacja bez Pythona i Gita (zdanie silnika z poleceniami Terminala).
  out.append(session([.claude, .obsidian], [.vault: (.off, noTools), .plugin: (.off, noTools), .claudePerms: (.off, noTools)]))
  // Uwaga po „Fix” kroku bez zgody i kroku z niespełnioną zależnością.
  var a = session([], [.claude: (.missing, ""), .daemon: (.missing, "")])
  _ = a.handle(.fix(.claude))
  out.append(a)
  var b = session(allConsents, [.claude: (.missing, ""), .claudeLogin: (.missing, "")])
  _ = b.handle(.fix(.claudeLogin))
  out.append(b)
  // Brak Homebrew i Obsidiana: w gotowej aplikacji Homebrew to wiersz ukryty (`SetupAppScope.readyAppHidden`).
  out.append(hiddenDep())
  var d = hiddenDep()
  _ = d.handle(.fix(.obsidian))
  out.append(d)
  return out
}

/// Obsidian czeka na Homebrew, a vault i wtyczka na Obsidiana (wtyczka także na ukryty krok `repo`).
private func hiddenDep() -> SetupSession {
  session(allConsents, [.brew: (.missing, ""), .obsidian: (.missing, ""), .vault: (.missing, ""), .plugin: (.missing, "")])
}

/// Nazwy ukrytych w gotowej aplikacji kroków tak, jak pokazałby je wiersz (do zdań „Waits for …” i „Another step …”).
private let hiddenNames: [String] = SetupAppScope.readyAppHidden.compactMap { id in
  engineTitles[id].map { SetupClassicMacModel.title(SetupRowVM(id: id.rawValue, title: $0, detail: "", level: .info)) }
} + ["repo", "gh-login", "brew-path"]

/// Wszystkie zdania strony This Mac dla stanu (tytuł, zdanie, wiersze, uwagi, szuflada, przyciski).
private func macSentences(_ s: SetupSession, readyApp: Bool) -> [String] {
  let vm = SetupMacVMBuilder.make(session: s, vaultPath: "", groupOpen: true, groupTouched: true, drawerHidden: false,
                                  pluginOnSkipped: false, onboardingDone: true, transcript: SetupTranscript(),
                                  home: "/Users/demo", mode: readyApp ? .readyApp : .sourceBuild, serviceStart: readyApp)
  var out = [vm.title, vm.lead, vm.groupSummary] + [vm.failure, vm.failureDetail].compactMap { $0 }
  for r in vm.rows + vm.group {
    out += [r.detail] + [r.attention, r.chip].compactMap { $0 } + r.buttons.map(\.label)
  }
  if let d = vm.drawer { out += [d.why, d.time, d.runLabel, d.details] + [d.message].compactMap { $0 } }
  // To, co rysuje widok (nazwy po ludzku, przyciski nieaktywne, zdania pod wierszem).
  let page = SetupClassicMacModel.make(vm)
  out += page.lead.map(\.text) + page.buttonHelp.map(\.text) + SetupClassicMacModel.allButtons(page).map(\.label)
  out += page.steps.flatMap { [$0.title] + $0.lines.map(\.text) }
  return out
}

/// Zdania strony „Your vault” z budowniczego: źródła (bez zgód i ze zgodami) i etapy (bez zgód).
private func vaultSentences(readyApp: Bool) throws -> [String] {
  let plan = try VaultBuilderPlan.decode(try Data(contentsOf: repo.appendingPathComponent("enabler/vault/budowniczy/plan.json")))
  var out: [String] = []
  for consents in [Set<SetupConsentID>(), [.files, .gmail, .calendar]] {
    let b = VaultBuilderRun(vault: "/Users/demo/Vaults/My vault", plan: plan, consents: consents, fullDiskAccessOK: false)
    for blocked in [nil, SetupCopy.builderNeedsVault, SetupCopy.builderNeedsService] {
      let vm = SetupVaultVMBuilder.make(builder: b, markers: [:], consents: consents, folders: ["/Users/demo/Notes"],
                                        checklist: SetupChecklist(), message: nil, blocked: blocked, home: "/Users/demo",
                                        readyApp: readyApp)
      out += [vm.message, vm.startBlocked].compactMap { $0 }
      out += vm.sources.flatMap { [$0.detail] + $0.buttons.map(\.label) }
      out += vm.stages.map(\.detail)
    }
  }
  return out
}

/// Zdania kontrolera (blokady i błędy budowniczego) i wiersza This Mac w oknie Health.
private let controllerSentences: [String] = [
  SetupCopy.builderNeedsVault, SetupCopy.builderNeedsService, SetupCopy.Classic.prepareStopped(3, retry: true),
  SetupCopy.Classic.prepareStopped(3, retry: false), SetupHealthLine.make(verdict: .left(2), repair: true).detail,
  SetupHealthLine.make(verdict: nil, failed: true, repair: true).detail, SetupCopy.Classic.openRepair,
  SetupCopy.Classic.connectorsLine, SetupCopy.Classic.notSaved("Gmail"),
] + ["unreachable", "timeout", "rate-limit", "no-host", "provider-unavailable", "agent-caller", "x"].map(SetupCopy.Classic.builderSentence)

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Nazwy, których w danym trybie nie ma: strony spoza paska bocznego i dawne nazwy stron, okna i usługi.
private func missingNames(readyApp: Bool) -> [String] {
  let shown = SetupPage.sidebar(readyApp: readyApp)
  return SetupPage.allCases.filter { !shown.contains($0) }.map(\.title)
    + ["Your Mac", "Permissions", "Set Up", "Setup", "from the menu bar", "Agents service", "agents service"]
}

/// Nazwy w cudzysłowie „…”: muszą być stronami paska bocznego w tym trybie.
private func quoted(_ s: String) -> [String] {
  s.components(separatedBy: "“").dropFirst().compactMap { $0.components(separatedBy: "”").first }
}

@Suite struct SetupTekstyTests {
  /// Każde zdanie z `SetupViewBuilders` (oba tryby) i zdania kontrolera: bez stron i przycisków, których w tym trybie
  /// nie ma; nazwa strony w cudzysłowie tylko z paska bocznego tego trybu. Pada po przywróceniu „Your Mac”,
  /// „Permissions”, „from the menu bar” albo strony zgód w gotowej aplikacji.
  @Test func zdaniaNieOdsylajaDoNieistniejacychStron() throws {
    for readyApp in [true, false] {
      var all = controllerSentences + (try vaultSentences(readyApp: readyApp))
      for s in sessions() { all += macSentences(s, readyApp: readyApp) }
      #expect(all.count > 60, "\(all.count)")
      let titles = SetupPage.sidebar(readyApp: readyApp).map(\.title)
      for text in Set(all) where !text.isEmpty {
        for bad in missingNames(readyApp: readyApp) { #expect(!text.contains(bad), "readyApp=\(readyApp): „\(bad)” w: \(text)") }
        for q in quoted(text) { #expect(titles.contains(q), "readyApp=\(readyApp): „\(q)” w: \(text)") }
        // Gotowa aplikacja: zdania o zależnościach nie wymieniają wierszy, których na stronie nie ma.
        if readyApp, text.hasPrefix("Waits for") || text.hasPrefix(SetupCopy.needsDeps) {
          for h in hiddenNames { #expect(!text.contains(h), "ukryty krok „\(h)” w: \(text)") }
        }
      }
      // Zdania, które wskazują stronę z przełącznikami, są w tym zbiorze (test nie przechodzi na pusto).
      let page = SetupCopy.Classic.consentsPage(readyApp: readyApp)
      #expect(all.contains { $0.contains("“" + page + "”") }, "readyApp=\(readyApp)")
      #expect(all.contains(SetupCopy.Classic.waitsFor([SetupCopy.Classic.helper])), "readyApp=\(readyApp)")
    }
  }

  /// Strona z przełącznikami zgód: w gotowej aplikacji „Your vault”, przy budowie ze źródeł „What modularOS may do”;
  /// nazwa z `SetupPage.title` (jedno miejsce).
  @Test func stronaZgodZJednegoMiejsca() {
    #expect(SetupCopy.Classic.consentsPage(readyApp: true) == SetupPage.vault.title)
    #expect(SetupCopy.Classic.consentsPage(readyApp: false) == SetupPage.permissions.title)
    #expect(SetupCopy.Classic.turnOnIn(readyApp: true).contains(SetupCopy.Classic.save))
    #expect(SetupCopy.windowTitle == SetupCopy.Classic.windowTitle)
  }

  /// Krok bez zgody: znak „Needs permission” jak dotąd i zdanie, gdzie stoi przełącznik, dla trybu okna.
  @Test func krokBezZgodyMowiGdzieWlaczyc() throws {
    for readyApp in [true, false] {
      let vm = SetupMacVMBuilder.make(session: sessions()[0], vaultPath: "", groupOpen: true, groupTouched: true,
                                      drawerHidden: false, pluginOnSkipped: false, onboardingDone: true,
                                      transcript: SetupTranscript(), home: "/Users/demo", mode: readyApp ? .readyApp : .sourceBuild)
      let claude = try #require(vm.rows.first { $0.id == "claude" })
      #expect(claude.detail == SetupCopy.needsConsent && claude.attention == SetupCopy.Classic.turnOnIn(readyApp: readyApp))
      let step = try #require(SetupClassicMacModel.make(vm).steps.first { $0.id == "claude" })
      #expect(step.mark == .attention && step.stateLabel == SetupCopy.Classic.stateNeedsPermission)
      #expect(step.lines.map(\.text).contains(SetupCopy.Classic.turnOnIn(readyApp: readyApp)))
      let obsidian = try #require((vm.rows + vm.group).first { $0.id == "obsidian" })
      #expect(obsidian.detail == onlyIfObsidian + " " + SetupCopy.Classic.switchIsOn(readyApp: readyApp))
    }
  }

  /// Gotowa aplikacja bez Pythona i Gita: wiersz This Mac bez poleceń Terminala, a strona „Your vault” nadal
  /// rozpoznaje ten stan (jedno zdanie zamiast poleceń).
  @Test func bezNarzedziBezPolecenTerminala() throws {
    var v = SetupViewState()
    v.mac = SetupMacVMBuilder.make(session: sessions()[2], vaultPath: "", groupOpen: false, groupTouched: false,
                                   drawerHidden: false, pluginOnSkipped: false, onboardingDone: true,
                                   transcript: SetupTranscript(), home: "/Users/demo", mode: .readyApp)
    let vault = try #require(v.mac.rows.first { $0.id == "vault" })
    #expect(vault.detail == SetupCopy.Classic.noVaultToolsRow)
    #expect(!vault.detail.contains("Terminal") && !vault.detail.contains("xcode-select"))
    #expect(SetupClassicVaultModel.make(v, readyApp: true).missingTools?.text == SetupCopy.Classic.vaultNoTools)
  }

  /// Prośba o stronę zgód w gotowej aplikacji otwiera „Your vault” (okno i kontroler); budowa ze źródeł bez zmian.
  @Test @MainActor func prosbaOStroneZgodOtwieraYourVault() async throws {
    #expect(SetupWindow.startPage(.permissions, mode: .readyApp) == .vault)
    #expect(SetupWindow.startPage(.permissions, mode: .sourceBuild) == .permissions)
    for p in SetupPage.allCases {
      #expect(SetupWindow.startPage(p, mode: .readyApp) == SetupPage.shown(p, readyApp: true))
      #expect(SetupPage.sidebar(readyApp: true).contains(SetupWindow.startPage(p, mode: .readyApp)), "\(p)")
    }
    for (mode, want) in [(InstallMode.readyApp, SetupPage.vault), (.sourceBuild, .permissions)] {
      let c = SetupController(testClient: SetupEngineClient(executable: "/nonexistent/modularos-setup", environment: [:],
                                                            cwd: "/", runner: NoEngine()))
      c.installMode = mode
      c.perform(.page(.permissions))
      #expect(c.view.page == want, "\(mode)")
      c.perform(.page(.mac))
      c.show(page: .permissions)
      #expect(c.view.page == want, "\(mode)")
    }
  }

  /// Okno Health: przycisk przy wierszu This Mac i w szczegółach otwiera okno Repair i nosi jego nazwę.
  @Test func healthNazywaOknoRepair() {
    #expect(RowView.healthTitle(.openSetup, row: "health.setup") == SetupCopy.Classic.openRepair)
    #expect(RowView.title(.openSetup) == SetupCopy.Classic.openRepair)
    #expect(RowView.healthTitle(.retryDaemon, row: "health.service") == HealthSummary.fixTitle(.retryDaemon, row: "health.service"))
    #expect(SetupHealthLine.make(verdict: .left(2), repair: true).detail == SetupCopy.thingsLeft(2) + ".")
    #expect(SetupHealthLine.make(verdict: nil, failed: true, repair: true).detail.contains(SetupCopy.Classic.openRepair))
  }

  /// Wiersz hooków w Ustawieniach i pozycja menu w stanie błędu nazywają okno i krok, które naprawdę się otwierają:
  /// wykonawca akcji (`SettingsWindow.command`, `StatusMenu.updateHooks`) podaje oknu krok ze stałej. Zdanie wiersza
  /// Ustawień nazywa tylko to, co człowiek zobaczy po otwarciu: każda nazwa miejsca w zdaniu (okna, kroki, strony okna
  /// Repair, okno Health) stoi w tytule okna albo wśród tekstów ekranu docelowego (`ThisMac.make`) w obu jego
  /// wariantach.
  @Test func hookiWBledzieNazywajaToCoSieOtwiera() throws {
    let row = ClaudePane.hooksRow(HooksVerdict(state: .failed), skipped: false)
    let step = ClaudePane.failedOpens
    #expect(row.subtitle.contains(HubCopy.windowTitle), "\(row.subtitle)")
    #expect(!row.subtitle.contains(step.title), "nazwa kroku nie stoi na ekranie: \(row.subtitle)")
    let places = [HubCopy.windowTitle, HealthSummary.title, SetupCopy.Classic.windowTitle, HubCopy.more]
      + HubStepID.allCases.map(\.title) + SetupPage.allCases.map(\.title)
    let named = places.filter { row.subtitle.contains($0) }
    #expect(!named.isEmpty)
    #expect(step == .thisMac)
    for facts in [HubFacts(daemonRunning: true, hooks: .failed, claude: true), HubFacts(daemonRunning: true, hooks: .current, claude: true)] {
      let target = ThisMac.make(ThisMacInput(facts: facts))
      let seen = [HubCopy.windowTitle] + target.allText
      for n in named { #expect(seen.contains { $0.contains(n) }, "„\(n)” nie stoi na ekranie \(target.title)") }
    }
    let windowSrc = try String(contentsOf: app.appendingPathComponent("Hub/HubWindow.swift"), encoding: .utf8)
    #expect(windowSrc.contains("window.title = HubCopy.windowTitle"))
    #expect(row.trailing == .button(OnbButton(HubCopy.openAction, style: .secondary, action: .settings(.openStatus))))
    #expect(!row.subtitle.contains(HealthSummary.title) && !row.subtitle.contains(SetupCopy.Classic.windowTitle))
    let settings = try String(contentsOf: app.appendingPathComponent("Settings/SettingsWindow.swift"), encoding: .utf8)
    #expect(settings.contains("case .openStatus:\n      HubWindow.show(.\(step.rawValue))"))

    let menu = StatusMenuHooks.failed.sentence
    #expect(menu.contains(HubCopy.windowTitle + " › " + StatusMenuHooks.opens.title), "\(menu)")
    #expect(!menu.contains(SetupCopy.Classic.windowTitle) && !menu.contains(HealthSummary.title))
    let actions = try String(contentsOf: app.appendingPathComponent("App/StatusMenu.swift"), encoding: .utf8)
    #expect(actions.contains("@objc func updateHooks(_ sender: Any?) { HubWindow.show(.\(StatusMenuHooks.opens.rawValue)) }"))
    let items = try String(contentsOf: app.appendingPathComponent("App/StatusMenuItems.swift"), encoding: .utf8)
    #expect(items.contains("case let .hooks(h):\n      let i = item(h.title, #selector(StatusMenuActions.updateHooks(_:)), target)"))
    // Krok This Mac i Connect to kroki okna Get started (pasek kroków bierze tytuł z tej samej stałej).
    #expect(HubStepID.thisMac.title == HubCopy.stepThisMac && HubStepID.connect.title == HubCopy.stepConnect)
  }

  /// Gotowa aplikacja: Obsidian czeka na Homebrew, którego wiersza na stronie nie ma, więc zdanie nie wymienia
  /// Homebrew (ogólne zdanie bez poleceń); przy budowie ze źródeł wiersz Homebrew jest, a zdanie go nazywa.
  @Test func gotowaAplikacjaNieWymieniaUkrytychKrokow() throws {
    func obsidian(_ readyApp: Bool, _ s: SetupSession) throws -> SetupRowVM {
      let vm = SetupMacVMBuilder.make(session: s, vaultPath: "", groupOpen: true, groupTouched: true, drawerHidden: false,
                                      pluginOnSkipped: false, onboardingDone: true, transcript: SetupTranscript(),
                                      home: "/Users/demo", mode: readyApp ? .readyApp : .sourceBuild)
      return try #require((vm.rows + vm.group).first { $0.id == "obsidian" })
    }
    // Gotowa aplikacja: Obsidian dostaje krok, który człowiek zrobi sam (lista Get started › More › Obsidian), i przycisk
    // „Check again” tej strony; bez nazwy ukrytego kroku i bez poleceń Terminala.
    let next = SetupMacVMBuilder.hiddenDepsText(.obsidian)
    #expect(try obsidian(true, hiddenDep()).detail == next)
    #expect(!next.contains("Homebrew") && !next.contains("Terminal") && next != SetupCopy.needsDeps)
    #expect(SetupMacVMBuilder.hiddenDepsText(.plugin) == SetupCopy.needsDeps)
    var hf = HubFacts(hooks: .current)
    hf.obsidianPlugin = true
    let list = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: hf))
    #expect(list.more.contains { $0.title == HubCopy.stepObsidian && $0.button?.label == HubCopy.install })
    #expect(next.contains(HubCopy.windowTitle + " › " + HubCopy.more + " › " + HubCopy.stepObsidian))
    let page = SetupClassicMacModel.make(SetupMacVMBuilder.make(session: hiddenDep(), vaultPath: "", groupOpen: true,
                                                                groupTouched: true, drawerHidden: false, pluginOnSkipped: false,
                                                                onboardingDone: true, transcript: SetupTranscript(),
                                                                home: "/Users/demo", mode: .readyApp))
    #expect(SetupClassicMacModel.allButtons(page).map(\.label).contains(SetupCopy.Classic.checkAgain), "przycisk ze zdania stoi na stronie")
    // Dodatek Obsidian wyłączony: wiersz w „More” ma „Open Plugins” zamiast „Install”, więc zdanie zaczyna od włączenia
    // dodatku na stronie Plugins Ustawień; włączony: zdanie jak wyżej, od instalacji.
    let off = SetupMacVMBuilder.hiddenDepsText(.obsidian, obsidianPlugin: false)
    var hfOff = HubFacts(hooks: .current)
    hfOff.obsidianPlugin = false
    let listOff = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: hfOff))
    #expect(listOff.more.contains { $0.title == HubCopy.stepObsidian && $0.button?.label == HubCopy.openPlugins })
    #expect(off.hasPrefix("Turn on the " + HubCopy.stepObsidian + " plugin in Settings › " + SettingsPage.plugins.title), "\(off)")
    #expect(off.contains(HubCopy.windowTitle + " › " + HubCopy.more + " › " + HubCopy.stepObsidian))
    #expect(SetupMacVMBuilder.hiddenDepsText(.obsidian, obsidianPlugin: true).hasPrefix("Install " + HubCopy.stepObsidian + " from "))
    #expect(SetupMacVMBuilder.hiddenDepsText(.plugin, obsidianPlugin: false) == SetupCopy.needsDeps)
    #expect(next.contains(SetupCopy.Classic.checkAgain))
    #expect(try obsidian(false, hiddenDep()).detail == SetupCopy.Classic.waitsFor(["Homebrew"]))
    var d = hiddenDep()
    _ = d.handle(.fix(.obsidian))
    #expect(try obsidian(true, d).detail == next && obsidian(true, d).attention == nil, "bez powtórzenia")
    #expect(try obsidian(false, d).attention == SetupCopy.needsDeps + " (Homebrew)")
  }

  /// Zdanie o konektorach pod źródłami nie przeczy zdaniu przy folderach: oba mówią, że tekst folderów idzie do
  /// Anthropic przez konto Claude. Okno pokazuje to zdanie (nie dawne „Folders are read here on this Mac.”).
  @Test func zdanieOKonektorachZgodneZFolderami() {
    let line = SetupCopy.Classic.connectorsLine
    #expect(!line.contains("read here on this Mac"))
    #expect(line.contains("folders") && line.contains("Anthropic through your Claude account"))
    #expect(SetupCopy.Classic.consentLine(.files).contains("Anthropic through your Claude account"))
    #expect(SetupClassicDataModel.make(SetupPermissionsVM()).connectors.text == line)
  }

  /// Przerwany zapis zgód rozpoznaje osobne pole stanu, nie początek zdania: to samo zdanie w `note` nie daje
  /// bursztynowego „Save”, a pole bez zdania w `note` daje.
  @Test func bladZapisuZPolaStanu() {
    var p = SetupPermissionsVM()
    p.note = SetupCopy.Classic.savePartial + " consent d.gmail: refused"
    let byText = SetupClassicDataModel.make(p)
    #expect(!byText.saveLines.contains(ClassicLine(SetupCopy.Classic.savePartial, .amber)), "\(byText.saveLines)")
    p.note = nil
    p.saveFailure = .init(partial: false, detail: SetupCopy.Classic.notSaved("Gmail"))
    #expect(SetupClassicDataModel.make(p).saveLines == [ClassicLine(SetupCopy.Classic.saveNone, .amber),
                                                         ClassicLine("Gmail was not saved.")])
    p.saveFailure?.partial = true
    #expect(SetupClassicDataModel.make(p).saveLines.first == ClassicLine(SetupCopy.Classic.savePartial, .amber))
  }

  /// Wariant zdania z Codexem wynika z flagi modelu (`Field.codexOnMac`), nie z treści pola; flagę ustawia kontroler
  /// z zgody silnika (jedno miejsce rozpoznania).
  @Test func wariantCodexaZFlagi() throws {
    func line(body: String, codex: Bool) throws -> String? {
      var p = SetupPermissionsVM()
      p.tech = [.init(id: .claude, title: "Set up Claude Code", body: body, on: false, doneInTerminal: false,
                      advanced: false, codexOnMac: codex)]
      let row = try #require(SetupClassicDataModel.make(p).groups.flatMap(\.rows).first { $0.id == "t.claude" })
      return row.lines.first?.text
    }
    #expect(try line(body: "Installs Claude Code.", codex: true) == SetupCopy.Classic.consentLine(.claude, codexOnMac: true))
    #expect(try line(body: "Optional here: anything.", codex: false) == SetupCopy.Classic.consentLine(.claude))
    func consent(_ id: SetupConsentID, _ body: String) -> SetupConsent {
      SetupConsent(id: id, group: id.group, title: "t", body: body, unlocks: [], on: false, defaultOn: false, available: true,
                   at: "", source: nil, folders: [])
    }
    let engine = "Optional here: Codex is already on this Mac. Installs Claude Code and opens the sign-in page for your Claude account. Glauka, notes and advisors use it."
    #expect(SetupController.codexOnMac(consent(.claude, engine)))
    #expect(!SetupController.codexOnMac(consent(.claude, "Installs Claude Code, opens the sign-in page.")))
    #expect(!SetupController.codexOnMac(consent(.obsidian, engine)))
    // Zdanie silnika z enabler/bin/modularos-setup (ten sam początek, który rozpoznaje kontroler).
    let script = try String(contentsOf: repo.appendingPathComponent("enabler/bin/modularos-setup"), encoding: .utf8)
    #expect(script.contains("CT_BODY=\"" + SetupController.engineCodexBody))
  }

  /// Ekran Learn bez dodatku Glauka nie mówi o szkicach Glauki. Domyślna wartość
  /// pochodzi z rejestru aplikacji (`Plugins.widgetStore`).
  @Test func learnBezGlaukiBezSzkicow() throws {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(LearnPreview(sources: [.init(id: "claude", path: "/Users/demo/.claude", files: 10, bytes: 1_000)],
                                       oldest: "2025-03-02T00:00:00Z", historyLines: 10,
                                       projects: [.init(name: "landing", path: "/u/landing", count: 3, privateHint: false)])))
    func sends(_ s: HubScreen) -> String? {
      for case let .table(rows) in s.blocks { if let r = rows.first(where: { $0.label == HubCopy.sends }) { return r.value } }
      return nil
    }
    #expect(sends(LearnScreen.make(f, glauka: false)) == HubCopy.sendsValueNoClaude)
    #expect(sends(LearnScreen.make(f, glauka: true)) == HubCopy.sendsValue)
    #expect(!(sends(LearnScreen.make(f, glauka: false)) ?? "").contains("Glauka"))
    // Zdanie pod tytułem z tej samej flagi: bez Glauki ani słowa o jej szkicach (każdy stan ekranu z tym zdaniem).
    let off = LearnScreen.make(f, glauka: false)
    #expect(off.lead == HubCopy.learnLeadNoGlauka && !off.allText.contains { $0.contains("Glauka") }, "\(off.allText)")
    #expect(LearnScreen.make(f, glauka: true).lead == HubCopy.learnLead)
    #expect(LearnScreen.make(LearnFlow(), glauka: false).lead == HubCopy.learnLeadNoGlauka)
    // Jedna droga do flagi: okno podaje ją jawnie z `sources.pluginOn(.glauka)`.
    let hub = try String(contentsOf: app.appendingPathComponent("Hub/HubController.swift"), encoding: .utf8)
    #expect(hub.contains("screen = LearnScreen.make(learn, glauka: Self.sources.pluginOn(.glauka),"))
  }

  /// Zdanie odsyłające do okna, strony albo przycisku buduje nazwę ze stałych: w literałach aplikacji nie ma „Set Up”,
  /// „Setup”, „Your Mac” ani „Permissions” poza listą dozwolonych (z powodem). Logi i komentarze się nie liczą.
  @Test func nazwyMiejscTylkoZeStalych() throws {
    let words = try NSRegularExpression(pattern: #"Set Up|\bSetup\b|\bYour Mac\b|\bPermissions\b"#)
    let literal = try NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
    let root = app.deletingLastPathComponent()
    var found: [String] = []
    var used = Set<String>()
    let files = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
    for f in files where f.hasSuffix(".swift") && !f.contains(".generated.") {
      let text = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
      for line in text.components(separatedBy: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("//") || t.contains("log(") || t.contains("Log(") { continue }
        let ns = line as NSString
        for m in literal.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
          let lit = ns.substring(with: m.range(at: 1))
          guard words.firstMatch(in: lit, range: NSRange(location: 0, length: (lit as NSString).length)) != nil else { continue }
          if let a = placeWordsAllowed.first(where: { f.hasSuffix($0.file) && $0.literal == lit }) {
            used.insert(a.file + "|" + a.literal)
          } else {
            found.append(f + ": " + lit)
          }
        }
      }
    }
    #expect(found.isEmpty, "\(found)")
    // Lista dozwolonych nie trzyma martwych wpisów (każdy wpis pasuje do literału w kodzie).
    for a in placeWordsAllowed { #expect(used.contains(a.file + "|" + a.literal), "\(a.file): \(a.literal)") }
  }

  /// Okno Health: przycisk przy wierszu This Mac idzie prawdziwą drogą wiersza (`RowView.healthFix`, ta sama funkcja
  /// co w oknie) i nosi nazwę okna Repair; bez możliwości naprawy przycisku nie ma.
  @Test func healthPrzyciskRepairPrawdziwaDroga() {
    let r = StatusRow(id: "health.setup", group: .health, label: SetupCopy.thisMacRow, level: .warn, detail: "2 things left.",
                      fix: .openSetup)
    #expect(RowView.healthFix(r, canPerform: { _ in true }) == SetupCopy.Classic.openRepair)
    #expect(RowView.healthFix(r, canPerform: { _ in false }) == nil)
    #expect(RowView.detailFix(r, canPerform: { _ in true }) == SetupCopy.Classic.openRepair)
    let rows = HealthSummary.rows(HealthInput(thisMac: SetupHealthLine.make(verdict: .left(2), repair: true)))
    let setup = rows.first { $0.id == "health.setup" }
    #expect(setup.flatMap { RowView.healthFix($0, canPerform: { _ in true }) } == SetupCopy.Classic.openRepair)
  }

  /// Zdania aktualizatora (budowa ze źródeł) o logowaniu do GitHuba i brakujących narzędziach opisują drogę, która
  /// istnieje: pozycja menu „Get started…”, sekcja „More”, wiersz „Repair this install” z przyciskiem „Open”, który
  /// otwiera okno Repair na stronie This Mac. Każde ogniwo drogi sprawdzone w kodzie, który je rysuje albo wykonuje.
  @Test func zdaniaAktualizatoraPrawdziwaDroga() throws {
    let path = HubCopy.more + " › " + HubCopy.repairTitle + " › " + HubCopy.repairAction
    for cls in ["dostep", "narzedzia"] {
      let z = GitUpdateCopy.sentence(errorClass: cls)
      #expect(z.contains(HubCopy.menuItem) && z.contains(path), "\(cls): \(z)")
      #expect(!z.contains("Set Up") && !z.contains("Setup") && !z.contains(HubCopy.detailsForSupport), "\(cls): \(z)")
    }
    #expect(StatusMenuLayout.setUp == HubCopy.menuItem)
    let list = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: HubFacts(hooks: .current)))
    let repair = try #require(list.more.last)
    #expect(repair.title == HubCopy.repairTitle && repair.button?.label == HubCopy.repairAction && repair.button?.action == .repair)
    let hub = try String(contentsOf: app.appendingPathComponent("Hub/HubController.swift"), encoding: .utf8)
    #expect(hub.contains("case .chooseSource, .repair: Self.sources.openSetUp()"))
    #expect(hub.contains("var openSetUp: () -> Void = { SetupWindow.show(page: .mac) }"))
  }

  /// Notka widgetu o brakującym modelu mowy nie odsyła do okna Health (menu do niego nie prowadzi, a przy notce nie ma
  /// przycisku); podpowiedź plakietki modelu w rozmowie z Glauką idzie drogą paska Ustawień › strona › sekcja.
  @Test func notkiWidgetuBezNieistniejacejDrogi() {
    let voice = WidgetVoiceNotice.modelMissing.text
    #expect(!voice.contains(HealthSummary.title) && !voice.contains("Health"), "\(voice)")
    let help = GlaukaConversationSurface.modelHelp
    #expect(help.contains("Settings › " + SettingsPage.agents.title + " › " + SettingsSection.models.title), "\(help)")
    #expect(SettingsSection.models.page == .agents && SettingsPage.sidebar.contains(.agents))
  }

  /// Etykieta przycisku z wiersza Ustawień: reszta małą literą (okno pisze wielką tylko pierwszą), nazwy okien i stron
  /// w pisowni ze stałych. Przez prawdziwą drogę wiersza (`SettingsRows.row`).
  @Test func etykietyPrzyciskowZachowujaNazwyWlasne() {
    func word(_ label: String) -> String? {
      SettingsRows.row(OnbRow(id: "x", icon: .terminal, title: "X", subtitle: "",
                              trailing: .button(OnbButton(label, style: .secondary, action: .settings(.openStatus)))),
                       perform: { _ in }).run?.word
    }
    #expect(word("Open " + HubCopy.windowTitle) == "open " + HubCopy.windowTitle)
    #expect(word("Open " + HubStepID.thisMac.title) == "open " + HubStepID.thisMac.title)
    #expect(word("Open " + SetupCopy.Classic.windowTitle + "…") == "open " + SetupCopy.Classic.windowTitle + "…")
    #expect(word("Install Hooks…") == "install hooks…")
    #expect(word(HubCopy.openAction) == "open")
  }

  /// „What's new”: pozycja dawnej wersji nazywa dzisiejsze okno i krok ze stałych.
  @Test func coNowegoNazywaDzisiejszeOkno() throws {
    let item = try #require(WhatsNew.all.first { $0.level == 3 && $0.text.contains(HubCopy.windowTitle) })
    #expect(item.text.contains(HubCopy.stepConnect))
    #expect(!WhatsNew.all.contains { $0.title.contains("Set Up") || $0.text.contains("Set Up") || $0.text.contains("Health Check") })
  }
}

/// Literały ze słowami, które w zdaniu byłyby nazwą miejsca, a są dozwolone: definicje miejsca, słowa ogólne i to, czego
/// paczka tekstów nie może zmienić (z powodem). Każdy nowy literał z „Set Up”, „Setup”, „Your Mac” albo „Permissions”
/// spoza tej listy wywraca test, więc nazwa miejsca w nowym zdaniu musi przyjść ze stałej (`HubCopy`,
/// `SetupCopy.Classic`, `SetupPage.title`, `HealthSummary`).
private let placeWordsAllowed: [(file: String, literal: String, why: String)] = [
  ("MOCore/Setup/SetupCopy.swift", "Set Up This Mac…", "SetupCopy.menuItem: pozycji nie ma w menu (StatusMenuLayoutTests)"),
  ("MOCore/Permissions/PermissionAsk.swift", "Permissions", "tytuł samego arkusza zgód (definicja miejsca)"),
  ("moduleONE/Status/StatusWindow.swift", "Permissions", "nagłówek grupy w Details for support (definicja miejsca)"),
  ("moduleONE/App/AppLocation.swift", "The board, agent hooks and updates work only from the Applications folder. Setup continues after the move.", "słowo ogólne, nie nazwa okna"),
  ("MOCore/Onboarding/OnboardingScreen.swift", "macOS may ask to quit and reopen modularOS after a switch. Setup picks up right here.", "stary przewodnik, słowo ogólne"),
  ("MOCore/Remote/RemotePane.swift", "Your Mac's name on your private network.", "dzierżawczo, nie nazwa strony"),
  ("MOCore/Multiplayer/MultiplayerInviteModel.swift", "Your Mac’s clock and theirs are more than a minute apart. Set both to automatic time.",
   "dzierżawczo, nie nazwa strony"),
  ("moduleONE/Settings/SettingsRows.swift", "Permissions, hooks and the guide in one window.",
   "dawne Ustawienia w kolumnie, niewidoczne przy Ustawieniach klasycznych (wiersz wraca z przełącznikiem okna)"),
  ("MOCore/Setup/SetupWindowRules.swift", "The setup check did not finish. Open Setup to see why.",
   "wariant bez `repair`, przypięty w teście logiki SetupWindowTests; okno używa `repair: true`"),
  ("MOCore/Setup/SetupWindowRules.swift", " in Setup.", "jak wyżej"),
  ("MOCore/Setup/VaultBuilderRun.swift", "Claude Code was not found. Check Your Mac, then press Start again.",
   "plik tylko do odczytu; okno pokazuje SetupCopy.Classic.builderSentence"),
]

private let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

/// Wykonawca silnika, który niczego nie uruchamia (kontroler w teście tylko zmienia strony).
private final class NoEngine: SetupProcessRunning, @unchecked Sendable {
  final class H: StreamingProcessHandle, @unchecked Sendable { func cancel() {}; var pid: Int32 { 0 } }
  func start(_ spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
             completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle {
    queue.async { completion(StreamingProcessResult(termination: .exited(1), elapsedMs: 1, killed: false)) }
    return H()
  }
}
