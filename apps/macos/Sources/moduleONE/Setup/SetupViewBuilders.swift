// Składanie stanu stron „Your Mac” i „Your vault” z automatu i budowniczego (WP-ENABLER etap 2, K-9, D-5, D-6).
// Czyste funkcje bez typów aplikacji: tę samą drogę przechodzi kontroler i uprząż zrzutów, więc zrzuty pokazują
// prawdziwe wiersze z prawdziwych reguł. Teksty po angielsku z `SetupCopy` albo z wiersza silnika. Zdanie, które
// wskazuje stronę albo przycisk, bierze nazwę ze stałych (`SetupCopy.Classic`, `SetupPage.title`) dla trybu okna:
// w gotowej aplikacji przełączniki zgód stoją na „Your vault”, przy budowie ze źródeł na „What modularOS may do”.
import Foundation
import MOCore

enum SetupMacVMBuilder {
  static func make(session s: SetupSession, vaultPath: String, groupOpen: Bool, groupTouched: Bool, drawerHidden: Bool,
                   pluginOnSkipped: Bool, onboardingDone: Bool, transcript: SetupTranscript, home: String,
                   mode: InstallMode = .sourceBuild, serviceStart: Bool = false) -> SetupMacVM {
    var vm = SetupMacVM()
    vm.showMeFirst = s.showMeFirst
    let c = s.checklist
    let consents = s.consents
    // Gotowa aplikacja: bez wierszy budowy (repo, app, narzędzia), także w grupie „Done in Terminal”.
    let visible = c.visibleRows(consents: consents).filter { mode == .sourceBuild || !SetupAppScope.readyAppHidden.contains($0.id) }
    let (main, group) = SetupAppScope.split(visible)
    let vault = vaultPath.isEmpty ? SetupVaultDefault.path(home: home) : vaultPath
    let readyApp = mode == .readyApp

    // Werdykt (K-9).
    switch s.verdict {
    case .checking: vm.title = SetupCopy.checking
    case .ready: vm.title = SetupCopy.everythingReady; vm.lead = SetupCopy.readyLead; vm.ready = true
    case let .left(n): vm.title = SetupCopy.thingsLeft(n)
    }
    vm.canContinue = c.canContinueToTour
    vm.busy = s.runningToken != nil || s.terminalStep != nil

    if case let .failed(f) = s.phase {
      (vm.failure, vm.failureDetail) = failure(f, transcript)
      vm.title = SetupCopy.Classic.thisMac
      vm.lead = SetupCopy.macLead
      vm.ready = false
      return vm
    }

    func row(_ r: SetupStepRow) -> SetupRowVM {
      var v = rowVM(r, session: s, vault: vault, onboardingDone: onboardingDone, home: home, readyApp: readyApp)
      // Gotowa aplikacja nie ma kroków w Terminalu: znacznik „Done in Terminal” byłby nieprawdą.
      if mode == .readyApp { v.chip = nil }
      // Gotowa aplikacja przed gestem: przy usłudze „Start” zamiast „Restart”.
      if serviceStart, r.id == .daemon, let i = v.buttons.firstIndex(where: { $0.action == .fix(.daemon) }) {
        v.buttons[i].label = SetupCopy.serviceStart
      }
      return v
    }
    // Gotowa aplikacja nie ma kroków w Terminalu: bez grupy „Done in Terminal”, wszystko na jednej liście.
    vm.rows = mode == .readyApp ? visible.map(row) : main.map(row)
    vm.group = mode == .readyApp ? [] : group.map(row)
    let attention = SetupAppScope.groupNeedsAttention(group)
    vm.groupOpen = groupTouched ? groupOpen : attention
    vm.groupSummary = summary(group)

    vm.canFix = (vm.rows + vm.group).contains { r in
      r.buttons.contains { b in if case .fix = b.action { return true } else { return false } }
    }
    vm.drawer = drawerHidden ? nil : drawer(s, vault: vault, readyApp: readyApp)
    if c.row(.pluginOn)?.state == .waiting, !pluginOnSkipped {
      vm.obsidianTurn = SetupObsidianTurnVM(vaultPath: SetupFormat.tilde(vault, home: home))
    }
    return vm
  }

  static func failure(_ f: SetupSessionFailure, _ t: SetupTranscript) -> (String, String?) {
    let err = t.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
    switch f {
    case .notAdmin: return (SetupCopy.notAdmin, nil)
    case .unsupportedMac: return (SetupCopy.unsupportedMac, nil)
    case let .engine(exit) where exit == SetupExitCode.usage.rawValue:
      return (SetupCopy.engineRefused, err.isEmpty ? "exit 2" : err)
    case .contract where t.isEmpty:
      return (SetupCopy.emptyStream, err.isEmpty ? nil : err)
    case .engine, .contract, .badInvocation:
      return (SetupCopy.updateApp, err.isEmpty ? nil : err)
    case .process:
      return (SetupCopy.emptyStream, nil)
    }
  }

  static func summary(_ rows: [SetupStepRow]) -> String {
    let bad = rows.filter { $0.state != .ok && $0.state != .off }
    if !bad.isEmpty { return bad.count == 1 ? "1 needs attention." : "\(bad.count) need attention." }
    let names = rows.map(\.title)
    if names.count <= 3 { return names.joined(separator: ", ") + "." }
    return names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more."
  }

  /// Nazwa kroku taka, jaką pokazuje wiersz strony (nazwy silnika bywają żargonem): do zdań „Waits for …”.
  static func stepName(_ id: SetupStepID, _ c: SetupChecklist) -> String {
    SetupClassicMacModel.title(SetupRowVM(id: id.rawValue, title: c.row(id)?.title ?? id.rawValue, detail: "", level: .info))
  }

  /// Zależności, które strona pokazuje: w gotowej aplikacji bez kroków budowy (`SetupAppScope.readyAppHidden`), bo zdanie
  /// nie może wskazywać wiersza, którego na stronie nie ma.
  static func shownDeps(_ d: [SetupStepID], readyApp: Bool) -> [SetupStepID] {
    readyApp ? d.filter { !SetupAppScope.readyAppHidden.contains($0) } : d
  }

  /// „Waits for …” z nazwami widocznych wierszy; same ukryte zależności: zdanie bez nazw i bez poleceń (`hiddenDepsText`).
  static func waitsText(_ d: [SetupStepID], _ c: SetupChecklist, readyApp: Bool, step: SetupStepID? = nil) -> String {
    let shown = shownDeps(d, readyApp: readyApp)
    return shown.isEmpty ? hiddenDepsText(step) : SetupCopy.Classic.waitsFor(shown.map { stepName($0, c) })
  }

  /// Wiersz czeka wyłącznie na kroki, których strona nie pokazuje (gotowa aplikacja). Obsidian (czeka na ukryty Homebrew)
  /// ma krok, który człowiek zrobi sam: instalację z listy „Get started” (sekcja „More”, wiersz Obsidian), potem
  /// „Check again” tej strony. Przy wyłączonym dodatku Obsidian wiersz w „More” ma „Open Plugins” zamiast „Install”,
  /// więc zdanie zaczyna od włączenia dodatku; flaga ta sama co na liście (`Plugins.standard`, jak
  /// `HubController.sources.pluginOn`), nil = odczyt z rejestru. Pozostałe: ogólne zdanie.
  static func hiddenDepsText(_ step: SetupStepID?, obsidianPlugin: Bool? = nil) -> String {
    guard step == .obsidian else { return SetupCopy.needsDeps }
    let install = HubCopy.stepObsidian + " from " + HubCopy.windowTitle + " › " + HubCopy.more + " › "
      + HubCopy.stepObsidian + ", then press " + SetupCopy.Classic.checkAgain + "."
    guard obsidianPlugin ?? Plugins.standard.isOn(.obsidian) else {
      return "Turn on the " + HubCopy.stepObsidian + " plugin in Settings › " + SettingsPage.plugins.title + ", install " + install
    }
    return "Install " + install
  }


  static func rowVM(_ r: SetupStepRow, session s: SetupSession, vault: String, onboardingDone: Bool,
                    home: String, readyApp: Bool = false) -> SetupRowVM {
    let c = s.checklist
    var vm = SetupRowVM(id: r.id.rawValue, title: r.title, detail: r.detail, level: r.level)
    switch s.phase {
    case let .running(id, _) where id == r.id: vm.running = true
    case let .preview(id) where id == r.id: vm.running = true
    case let .waiting(id, .terminal) where id == r.id: vm.running = true
    default: break
    }
    if r.phase == .bootstrap && r.state == .ok && SetupAppScope.inVerdict(r.id) { vm.chip = SetupCopy.doneInTerminal }
    if r.id == .vault {
      vm.detail = r.state == .ok ? SetupFormat.tilde(vault, home: home)
        : r.state == .missing ? "Will be created in \(SetupFormat.tilde(vault, home: home))." : r.detail
    }
    if r.state == .off, r.detail.isEmpty { vm.detail = SetupCopy.skippedOff }
    // Gotowa aplikacja bez Pythona albo Gita: bez poleceń Terminala (zdanie silnika je ma).
    if readyApp, r.state == .off, r.detail.hasPrefix(SetupCopy.Classic.engineNoVaultToolsPrefix) {
      vm.detail = SetupCopy.Classic.noVaultToolsRow
    }
    // Krok wyłączony, bo brak zgody: gdzie stoi jej przełącznik (strona zależy od trybu).
    if r.state == .off, !c.missingConsents(r.id, consents: s.consents).isEmpty {
      vm.detail += (vm.detail.isEmpty ? "" : " ") + SetupCopy.Classic.switchIsOn(readyApp: readyApp)
    }

    var buttons: [SetupButtonVM] = []
    let busy = s.runningToken != nil
    if !s.scope.hasButton(r.id) {
      // D-6: repo i app bez przycisku; aktualizacja tą samą linią w Terminalu.
      if r.state != .ok { vm.detail = SetupCopy.updateInTerminal }
    } else {
      switch c.fixability(r.id, consents: s.consents) {
      case let .success(a):
        switch a {
        case .engine: buttons.append(SetupButtonVM(label: SetupCopy.fix, action: .fix(r.id), enabled: !busy))
        case .terminal: buttons.append(SetupButtonVM(label: SetupCopy.openTerminal, action: .fix(r.id), enabled: !busy))
        case .app:
          switch r.id {
          case .daemon: buttons.append(SetupButtonVM(label: "Restart", action: .fix(r.id), enabled: !busy))
          case .hooks: if onboardingDone { buttons.append(SetupButtonVM(label: "Connect…", action: .fix(r.id), enabled: !busy)) }
          case .pluginOn: buttons.append(SetupButtonVM(label: SetupCopy.skipForNow, action: .skipPluginOn, role: .quiet))
          case .fda: buttons.append(SetupButtonVM(label: SetupCopy.openSettings, action: .openFullDiskAccess))
          default: break
          }
        case .human: buttons.append(SetupButtonVM(label: SetupCopy.openConnectors, action: .openConnectors))
        }
      case let .failure(why):
        switch why {
        case let .deps(d):
          vm.dimmed = true
          vm.detail = waitsText(d, c, readyApp: readyApp, step: r.id)
        case .consent:
          vm.dimmed = true
          if r.state != .off {
            vm.detail = SetupCopy.needsConsent
            vm.attention = SetupCopy.Classic.turnOnIn(readyApp: readyApp)
          }
        case .nothingToDo, .notFixable: break
        }
      }
    }
    if r.id == .vault { buttons.insert(SetupButtonVM(label: SetupCopy.change, action: .changeVault, role: .quiet, enabled: !busy), at: 0) }
    if case let .attention(id, a) = s.phase, id == r.id {
      vm.attention = attentionText(a, c, readyApp: readyApp, step: r.id)
      // To samo zdanie co w wierszu (zależność tylko ukryta w gotowej aplikacji): bez powtórzenia pod wierszem.
      if vm.attention == vm.detail { vm.attention = nil }
      if c.fixability(r.id, consents: s.consents).isSuccess, let i = buttons.firstIndex(where: { $0.action == .fix(r.id) }) {
        buttons[i].label = SetupCopy.tryAgain
      }
    }
    vm.buttons = buttons
    return vm
  }

  static func attentionText(_ a: SetupAttention, _ c: SetupChecklist, readyApp: Bool = false,
                            step: SetupStepID? = nil) -> String {
    switch a {
    case .needsConsent: return SetupCopy.Classic.turnOnIn(readyApp: readyApp)
    case let .needsDeps(d):
      let shown = shownDeps(d, readyApp: readyApp)
      if shown.isEmpty { return hiddenDepsText(step) }
      return SetupCopy.needsDeps + " (" + shown.map { stepName($0, c) }.joined(separator: ", ") + ")"
    case let .commandFailed(code): return SetupCopy.commandFailed + " (code \(code))"
    case .verifyFailed: return SetupCopy.verifyFailed
    case .cancelled: return SetupCopy.cancelled
    case .timedOut: return SetupCopy.timedOut
    }
  }

  static func drawer(_ s: SetupSession, vault: String, readyApp: Bool = false) -> SetupDrawerVM? {
    let c = s.checklist
    func title(_ id: SetupStepID) -> String { c.row(id)?.title ?? id.rawValue }
    func minutes(_ id: SetupStepID) -> String { SetupFormat.minutes(c.row(id)?.minutes ?? 0...0) }
    if case let .waiting(id, .yourTurn) = s.phase {
      var msg = SetupCopy.terminalTurn
      if c.row(id)?.needsAdmin == true { msg += " " + SetupCopy.passwordHint }
      return SetupDrawerVM(step: id, stepTitle: title(id), commands: [], why: "", output: [], time: minutes(id),
                           mode: .yourTurn, message: msg)
    }
    guard let live = s.live else { return nil }
    let id = live.id
    let mode: SetupDrawerVM.Mode
    var message: String?
    var retry = false
    var failed = false
    var failCode: Int?
    var runLabel = SetupCopy.run
    switch s.phase {
    case .preview(id):
      mode = .preview
      if c.row(id)?.run == .terminal {
        // Krok z hasłem albo logowaniem: plan, potem Terminal (hasło wpisuje człowiek w `sudo`, nie w aplikacji).
        runLabel = SetupCopy.openTerminal
        message = SetupCopy.terminalTurn + (c.row(id)?.needsAdmin == true ? " " + SetupCopy.passwordHint : "")
      }
    case .running(id, _): mode = .running
    case .waiting(id, .terminal):
      mode = .terminal
      message = SetupCopy.terminalOpened + (c.row(id)?.needsAdmin == true ? " " + SetupCopy.passwordHint : "")
    case let .attention(aid, a) where aid == id:
      mode = .finished
      switch a {
      case let .commandFailed(code):
        failed = true
        message = SetupCopy.commandFailed
        failCode = code
      case .verifyFailed:
        failed = true
        message = SetupCopy.verifyFailed
      default: message = attentionText(a, c, readyApp: readyApp, step: id)
      }
      if case .success = c.fixability(id, consents: s.consents) { retry = s.scope.hasButton(id) }
    case .waiting(id, .human(_, let hint)):
      mode = .finished
      message = hint.isEmpty ? nil : hint
    default:
      return nil
    }
    let out = live.lines.suffix(60).map { $0.line }
    let cmds = live.commands.isEmpty ? live.planned : live.commands
    let why = cmds.first?.why ?? ""
    // Zdanie o haśle tylko raz: gdy silnik już je mówi w „why”, nie doklejamy drugiego (recenzja, nice 5).
    if let m = message, why.lowercased().contains("password"), m.hasSuffix(" " + SetupCopy.passwordHint) {
      message = String(m.dropLast(SetupCopy.passwordHint.count + 1))
    }
    var details = ""
    if failed {
      var d = ["modularOS setup · \(title(id)) (\(id.rawValue))"]
      if let code = failCode { d.append("Exit code: \(code)") }
      d += cmds.map { "$ " + $0.sh }
      if !out.isEmpty { d.append("Output (last lines):"); d += out.suffix(30) }
      d.append("Full log: " + SetupCopy.logFolder)
      details = d.joined(separator: "\n")
    }
    return SetupDrawerVM(step: id, stepTitle: title(id), commands: cmds.map(\.sh),
                         why: why, output: Array(out), time: minutes(id), mode: mode,
                         message: message, canRetry: retry, runLabel: runLabel, failed: failed, details: details)
  }
}

private extension Result {
  var isSuccess: Bool { if case .success = self { return true } else { return false } }
}

/// Wiersz wyboru wobec instalacji ze źródeł (gotowa aplikacja) z fazy automatu `SourceChoiceFlow`.
enum SourceChoiceVMBuilder {
  /// Wybór jeszcze nie zapadł (albo jest w toku): wiersz jest jedyny na stronie.
  static func pending(_ phase: SourceChoiceFlow.Phase) -> Bool {
    switch phase {
    case .switched, .kept: return false
    default: return true
    }
  }

  static func make(phase: SourceChoiceFlow.Phase, evidence: [SourceInstallEvidence], home: String) -> SetupRowVM {
    let tilde = { (p: String) in SetupFormat.tilde(p, home: home) }
    var r = SetupRowVM(id: "source-build", title: SetupCopy.sourceRow, detail: SetupCopy.sourceAsk, level: .warn)
    let found = evidence.map { SetupCopy.evidence($0, tilde: tilde) }.joined(separator: "\n")
    switch phase {
    case .ask:
      r.buttons = [SetupButtonVM(label: SetupCopy.useThisApp, action: .useThisApp),
                   SetupButtonVM(label: SetupCopy.keepSourceBuild, action: .keepSourceBuild, role: .quiet)]
      r.attention = found.isEmpty ? nil : found
    case .previewing:
      r.running = true
      r.detail = SetupCopy.sourceChecking
    case let .confirm(plan):
      r.detail = SetupCopy.sourceConfirm
      r.attention = plan.shownPaths.map(tilde).joined(separator: "\n")
      r.buttons = [SetupButtonVM(label: SetupCopy.switchButton, action: .confirmSwitch, role: .accent),
                   SetupButtonVM(label: SetupCopy.cancel, action: .cancelSwitch, role: .quiet)]
    case .switching:
      r.running = true
      r.detail = SetupCopy.sourceSwitching
    case .switched:
      r.level = .ok
      r.detail = SetupCopy.sourceSwitched
      r.buttons = [SetupButtonVM(label: SetupCopy.goBackToSource, action: .revertSwitch, role: .quiet)]
    case .kept:
      r.level = .info
      r.detail = SetupCopy.sourceKept
      r.buttons = [SetupButtonVM(label: SetupCopy.useThisApp, action: .useThisApp, role: .quiet),
                   SetupButtonVM(label: SetupCopy.quitThisCopy, action: .quitThisCopy)]
      r.attention = ([SetupCopy.sourceKeptNext] + (found.isEmpty ? [] : [found])).joined(separator: "\n")
    case .reverting:
      r.running = true
      r.detail = SetupCopy.sourceReverting
    case let .failed(e):
      r.level = .fail
      r.detail = SetupCopy.sourceAsk
      r.attention = SetupCopy.switchError(e, tilde: tilde)
      r.buttons = [SetupButtonVM(label: SetupCopy.useThisApp, action: .useThisApp),
                   SetupButtonVM(label: SetupCopy.keepSourceBuild, action: .keepSourceBuild, role: .quiet)]
    }
    return r
  }
}

enum SetupVaultVMBuilder {
  static func make(builder: VaultBuilderRun?, markers: [String: VaultBuilderMarker], consents: Set<SetupConsentID>,
                   folders: [String], checklist c: SetupChecklist, message: String?, blocked: String?,
                   home: String, readyApp: Bool = false) -> SetupVaultVM {
    var vm = SetupVaultVM()
    vm.message = message
    vm.startBlocked = blocked
    vm.canStart = blocked == nil && builder?.isRunning != true
    vm.sources = sources(consents: consents, folders: folders, c: c, home: home, readyApp: readyApp)
    vm.connectorsNeeded = vm.sources.contains { $0.buttons.contains { $0.action == .openConnectors } }
    guard let b = builder else { return vm }
    // WhatsApp nie ma w tym buildzie: etapu nie pokazujemy na liście przebiegu i wyniku (recenzja, nice 2).
    vm.stages = b.decisions.filter { st, d in !(d == .skipNoConsent && st.consents == [.whatsapp]) }
      .map { st, d in stage(st, d, b, markers, readyApp: readyApp) }
    switch b.phase {
    case .preparing, .addingProject, .spawning, .running: vm.mode = .running
    case .finished:
      vm.mode = .drafts
      let t = VaultBuilderRun.totals(Array(markers.values))
      let n = SetupCopy.draftTotals
      vm.totals = [(n[0], t.created), (n[1], t.skipped), (n[2], t.pending)]
    case .idle, .stopped, .failed: vm.mode = .sources
    }
    return vm
  }

  static func stage(_ st: VaultBuilderStage, _ d: VaultBuilderDecision, _ b: VaultBuilderRun,
                    _ markers: [String: VaultBuilderMarker], readyApp: Bool = false) -> SetupStageVM {
    var vm = SetupStageVM(id: st.id, agent: stageNames[st.id] ?? st.agent, detail: "", level: .info)
    if let m = markers[st.id] {
      vm.level = .ok
      vm.detail = VaultBuilderRun.line(m)
      vm.trailing = "Done"
      return vm
    }
    switch b.phase {
    case .spawning(st.id): vm.running = true; vm.detail = "Starting the agent…"; vm.trailing = "Starting"
    case .running(st.id): vm.running = true; vm.detail = "Working. Answer it in the widget when it asks."; vm.trailing = "Working"
    default:
      switch d {
      case .run: vm.detail = st.id == "05-weave" ? "Links your notes and asks which people get a card." : "Waits for the step before."
      case .alreadyDone: vm.level = .ok; vm.detail = "Done."; vm.trailing = "Done"
      case .skipNoConsent:
        // WhatsApp: pole widoczne i wyłączone w tym buildzie (zlecenie pkt 8).
        vm.detail = st.consents == [.whatsapp] ? SetupCopy.whatsAppNotInBuild : SetupCopy.Classic.offTurnOn(readyApp: readyApp)
      case .skipNeedsFullDiskAccess: vm.detail = "Needs Full Disk Access for modularOS."
      case .skipNothingToWeave: vm.detail = "Nothing to link yet."
      }
    }
    return vm
  }

  /// Nazwy etapów po ludzku tam, gdzie nazwa agenta jest żargonem (agent w widgecie zachowuje swoją).
  static let stageNames = ["05-weave": "Vault · Links and people"]

  static func sources(consents: Set<SetupConsentID>, folders: [String], c: SetupChecklist, home: String,
                      readyApp: Bool = false) -> [SetupRowVM] {
    var rows = [SetupRowVM(id: "interview", title: "Interview", detail: SetupCopy.interviewSource, level: .ok)]
    if consents.contains(.files) {
      let list = folders.prefix(2).map { SetupFormat.tilde($0, home: home) }.joined(separator: ", ")
        + (folders.count > 2 ? " and \(folders.count - 2) more" : "")
      let n = folders.count == 1 ? "1 folder" : "\(folders.count) folders"
      rows.append(SetupRowVM(id: "files", title: "Folders I choose", detail: "\(n) · \(list)", level: .ok,
                             buttons: [SetupButtonVM(label: SetupCopy.change, action: .page(.permissions), role: .quiet)]))
    } else {
      rows.append(SetupRowVM(id: "files", title: "Folders I choose", detail: SetupCopy.Classic.offTurnOn(readyApp: readyApp), level: .info,
                             dimmed: true))
    }
    for (id, step, title, window) in [(SetupConsentID.gmail, SetupStepID.gmail, "Gmail", "Last 30 days"),
                                      (.calendar, .calendar, "Google Calendar", "Last and next 30 days")] {
      guard consents.contains(id) else {
        rows.append(SetupRowVM(id: id.rawValue, title: title, detail: SetupCopy.Classic.offTurnOn(readyApp: readyApp), level: .info,
                               dimmed: true))
        continue
      }
      if c.row(step)?.state == .ok {
        rows.append(SetupRowVM(id: id.rawValue, title: title, detail: "\(window) · \(title) connected.", level: .ok))
      } else {
        rows.append(SetupRowVM(id: id.rawValue, title: title, detail: "\(window) · Not connected in Claude yet.", level: .warn,
                               buttons: [SetupButtonVM(label: SetupCopy.openConnectors, action: .openConnectors)]))
      }
    }
    // WhatsApp: pole widoczne i wyłączone w tym buildzie (zlecenie pkt 8, Q-7).
    rows.append(SetupRowVM(id: "whatsapp", title: "WhatsApp", detail: SetupCopy.whatsAppNotInBuild, level: .info, dimmed: true))
    return rows
  }
}

extension SetupInstalledVM {
  /// `2026-11-15T12:04:00Z` → „Nov 15, 12:04” (strefa Maca).
  static func when(_ ts: String) -> String {
    let iso = ISO8601DateFormatter()
    guard let d = iso.date(from: ts) else { return ts }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "MMM d, HH:mm"
    return f.string(from: d)
  }
}
