// Okno „Repair modularOS” w nowym wyglądzie: czyste dane, które rysuje widok (`SetupClassicView`), składane
// z `SetupViewState`. Strona This Mac: werdykt, zdanie, przyciski strony („Fix everything”, „Check again”), wiersze
// kroków z nazwą po ludzku, opisem zawsze widocznym, znakiem stanu i przyciskiem przy wierszu, a pod wierszem
// szuflada (podgląd poleceń z „Run”, przebieg ze „Stop”, Terminal, błąd z „Try again”, „Show details” i „Copy
// details”). Krok, który czeka albo nie ma zgody, ma przycisk nieaktywny i zdanie, dlaczego.
// Twarda linia: każda akcja to przycisk; jedyne wejście z przycisku do kontrolera to `SetupClassic.press`, które
// nieaktywnemu przyciskowi nic nie robi. Model niczego nie uruchamia przy składaniu, a otwarcie okna, zmiana strony
// i rozwinięcie szczegółów nie dają żadnej akcji. Teksty z `SetupCopy.Classic` (po angielsku).
import Foundation
import MOCore

/// Wygląd przycisku (`moButton`): główny, z obrysem, sam tekst.
enum SetupClassicRole: Equatable { case primary, secondary, quiet }

/// Przycisk okna.
struct SetupClassicButton: Equatable, Identifiable {
  var label: String
  var action: SetupAction
  var role: SetupClassicRole = .secondary
  var enabled = true

  var id: String { label + "|" + String(describing: action) }

  /// Zmienia coś na Macu: tylko świadome kliknięcie (bez skrótu, bez roli domyślnej, bez fokusu klawiatury).
  var changesMac: Bool { SetupColumnModel.changesMac(action) }
}

enum SetupClassic {
  /// Klik w przycisk okna (ta sama funkcja, którą woła każdy przycisk widoku). Nieaktywny: nic.
  static func press(_ b: SetupClassicButton, perform: (SetupAction) -> Void) {
    guard b.enabled else { return }
    perform(b.action)
  }

  /// Klik w przełącznik zgody (ta sama funkcja, którą woła każdy przełącznik widoku). Nieaktywny: nic.
  static func flip(_ t: SetupClassicToggle, perform: (SetupAction) -> Void) {
    guard t.enabled else { return }
    perform(t.action)
  }

  /// Klik w pozycję paska bocznego: tylko zmiana strony.
  static func select(_ p: SetupPage, perform: (SetupAction) -> Void) { perform(.page(p)) }

  /// Strona pokazana w oknie i wybrana w pasku bocznym (gotowa aplikacja: strona zgód to „Your vault”).
  static func selected(_ s: SetupViewState, readyApp: Bool = false) -> SetupPage {
    SetupPage.shown(s.page, readyApp: readyApp)
  }

  /// Czy przycisk może dostać fokus klawiatury (Tab, potem spacja). Przycisk zmieniający Maca nigdy: uruchamia go
  /// wyłącznie kliknięcie. Jedyne miejsce tej decyzji; woła je każdy przycisk okna (`SetupClassicButtonView`).
  static func takesKeyboardFocus(_ b: SetupClassicButton) -> Bool { !b.changesMac }

  /// Wybór wobec budowy ze źródeł jeszcze nie zapadł albo wybrano „Keep the source build”: jedyna treść strony.
  static func choosing(_ s: SetupViewState) -> Bool { s.mac.choice != nil && s.mac.rows.isEmpty && s.mac.failure == nil }

  /// Tytuł okna: przy wyborze wobec budowy ze źródeł „Choose which modularOS runs”, inaczej `base`.
  static func windowTitle(_ s: SetupViewState, base: String) -> String {
    choosing(s) ? SetupCopy.Classic.chooseTitle : base
  }
}

/// Szuflada pod wierszem kroku.
struct SetupClassicDrawer: Equatable {
  enum Kind: Equatable { case preview, running, terminal, yourTurn, failed, finished }
  var step: String
  var kind: Kind
  /// Zdania na górze („modularOS will run:”, „Working…”, zdanie Terminala, zdanie błędu).
  var lead: [ClassicLine] = []
  /// Pudełko polecenia (polecenia `$ …`, przy przebiegu ostatnie wiersze wyjścia).
  var box: String?
  /// Zdania pod pudełkiem (dlaczego, czas).
  var notes: [ClassicLine] = []
  var progress = false
  var buttons: [SetupClassicButton] = []
  /// „Show details” (kod, polecenia, wyjście, folder logów): ten sam tekst co „Copy details”.
  var details: String?
}

/// Ramka „Your turn” (jedno kliknięcie w Obsidianie).
struct SetupClassicNotice: Equatable {
  var title: String
  var lines: [ClassicLine]
  var buttons: [SetupClassicButton]
}

/// Wiersz kroku.
struct SetupClassicStep: Equatable, Identifiable {
  var id: String
  var title: String
  var lines: [ClassicLine]
  var mark: ClassicMark
  var stateLabel: String
  var dimmed = false
  var buttons: [SetupClassicButton] = []
  var drawer: SetupClassicDrawer?
  var notice: SetupClassicNotice?
  /// Przyciski pod opisem zamiast z prawej (długie ścieżki).
  var buttonsBelow = false
}

/// Strona This Mac.
struct SetupClassicMacPage: Equatable {
  var title: String
  var lead: [ClassicLine] = []
  var buttons: [SetupClassicButton] = []
  /// Zdania przy przyciskach strony (ile kroków zrobi „Fix everything”).
  var buttonHelp: [ClassicLine] = []
  /// Błąd sprawdzania: szczegóły z narzędzia (pudełko pod „Show details”).
  var failureDetails: String?
  var steps: [SetupClassicStep] = []
  /// Grupa „Done in Terminal” (budowa ze źródeł).
  var group: Group?
  /// „Show each step before it runs”: stan przełącznika (nil = bez wiersza).
  var showFirst: Bool?
  /// Szuflada albo ramka kroku, którego nie ma na liście.
  var drawer: SetupClassicDrawer?
  var notice: SetupClassicNotice?

  struct Group: Equatable {
    var title: String
    var summary: String
    var open: Bool
    var toggle: SetupClassicButton
    var steps: [SetupClassicStep]
  }
}

enum SetupClassicMacModel {
  typealias C = SetupCopy.Classic

  static func make(_ vm: SetupMacVM) -> SetupClassicMacPage {
    if let f = vm.failure {
      var p = SetupClassicMacPage(title: C.thisMac, lead: [ClassicLine(f, .text)])
      p.failureDetails = vm.failureDetail
      p.buttons = [SetupClassicButton(label: C.checkAgain, action: .recheck)]
      return p
    }
    if let c = vm.choice, vm.rows.isEmpty {
      // Wybór wobec budowy ze źródeł: jedyna treść strony, ze zdaniem, że zamknięcie okna kończy tę kopię.
      var p = SetupClassicMacPage(title: vm.title, lead: [ClassicLine(vm.lead, .muted)])
      p.steps = [step(c, vm: vm)]
      return p
    }
    var p = SetupClassicMacPage(title: vm.title)
    p.lead = [ClassicLine(vm.ready ? vm.lead : C.macLead(showFirst: vm.showMeFirst), .muted)]
    let all = vm.rows + vm.group
    let fixable = all.filter { r in r.buttons.contains { if case .fix = $0.action { return true } else { return false } } }
    if !vm.ready, vm.canFix {
      p.buttons.append(SetupClassicButton(label: C.fixEverything, action: .fixEverything, role: .primary, enabled: !vm.busy))
      p.buttonHelp.append(ClassicLine(C.fixEverythingHelp(fixable.count)))
      // Przed gestem kolejka uruchamia też pomocnika (krok usługi ma wtedy „Start modularOS”).
      if !vm.fixTakesEnter, fixable.contains(where: { $0.id == SetupStepID.daemon.rawValue }) {
        p.buttonHelp.append(ClassicLine(C.fixEverythingStartsHelper))
      }
    }
    p.buttons.append(SetupClassicButton(label: C.checkAgain, action: .recheck, enabled: !vm.busy))
    if vm.ready { p.buttons.append(SetupClassicButton(label: C.done, action: .done)) }
    if let c = vm.choice { p.steps.append(step(c, vm: vm)) }
    p.steps += vm.rows.map { step($0, vm: vm) }
    if !vm.group.isEmpty {
      p.group = .init(title: C.doneInTerminal, summary: vm.groupSummary, open: vm.groupOpen,
                      toggle: SetupClassicButton(label: vm.groupOpen ? C.hide : C.show, action: .toggleGroup, role: .quiet),
                      steps: vm.groupOpen ? vm.group.map { step($0, vm: vm) } : [])
    }
    p.showFirst = vm.showMeFirst
    // Szuflada i ramka Obsidiana stoją pod swoim wierszem; gdy wiersza nie widać, pod listą.
    let shown = Set(p.steps.map(\.id) + (p.group?.steps.map(\.id) ?? []))
    if let d = vm.drawer, !shown.contains(d.step.rawValue) { p.drawer = drawer(d) }
    if vm.drawer == nil, let t = vm.obsidianTurn, !shown.contains(SetupStepID.pluginOn.rawValue) { p.notice = notice(t) }
    return p
  }

  // MARK: wiersz

  /// Nazwa po ludzku (nazwy silnika bywają żargonem).
  static func title(_ r: SetupRowVM) -> String {
    switch r.id {
    case SetupStepID.daemon.rawValue: return C.helper
    case SetupStepID.hooks.rawValue: return C.hooks
    case SetupStepID.claudeLogin.rawValue: return C.signedIn
    case SetupStepID.plugin.rawValue: return C.plugin
    case SetupStepID.pluginOn.rawValue: return C.pluginOn
    case SetupStepID.claudePerms.rawValue: return C.claudePerms
    default: return r.title
    }
  }

  /// Zdanie o tym, czym jest krok (stoi nad zdaniem stanu).
  static func body(_ r: SetupRowVM) -> String? {
    switch r.id {
    case SetupStepID.daemon.rawValue: return C.helperBody
    case SetupStepID.hooks.rawValue: return C.hooksBody
    case SetupStepID.claudeLogin.rawValue: return r.level == .ok ? nil : C.signInBody
    default: return nil
    }
  }

  /// Etykieta przycisku po ludzku: „Start modularOS” zamiast „Start”, „Sign in…” zamiast „Open Terminal” przy logowaniu.
  static func label(_ b: SetupButtonVM) -> String {
    switch b.action {
    case .fix(.daemon) where b.label == SetupCopy.serviceStart: return C.startHelper
    case .fix(.claudeLogin) where b.label == SetupCopy.openTerminal: return C.signIn
    default: return b.label
    }
  }

  static func role(_ b: SetupButtonVM) -> SetupClassicRole {
    switch b.role {
    case .accent: return .primary
    case .quiet: return .quiet
    case .secondary: return .secondary
    }
  }

  /// Przycisk, który krok dostałby bez przeszkody (dla kroku, który czeka albo nie ma zgody).
  static func blockedLabel(_ id: String) -> String {
    switch id {
    case SetupStepID.daemon.rawValue: return C.startHelper
    case SetupStepID.claudeLogin.rawValue: return C.signIn
    case SetupStepID.hooks.rawValue: return C.connect
    case SetupStepID.gmail.rawValue, SetupStepID.calendar.rawValue: return SetupCopy.openConnectors
    default: return C.fix
    }
  }

  /// Znak stanu i jego nazwa dla czytnika ekranu.
  static func mark(_ r: SetupRowVM) -> (ClassicMark, String) {
    if r.running { return (.working, C.stateWorking) }
    switch r.level {
    case .ok: return (.done, C.stateDone)
    case .warn:
      if r.dimmed, r.detail == SetupCopy.needsConsent { return (.attention, C.stateNeedsPermission) }
      return r.dimmed ? (.waits, C.stateWaits) : (.todo, C.stateToDo)
    case .fail: return (.error, C.stateError)
    case .info: return r.dimmed ? (.waits, C.stateWaits) : (.off, C.stateOff)
    }
  }

  static func step(_ r: SetupRowVM, vm: SetupMacVM) -> SetupClassicStep {
    let (m, state) = mark(r)
    var lines: [ClassicLine] = []
    if let b = body(r) { lines.append(ClassicLine(b)) }
    if !r.detail.isEmpty {
      let tone: ClassicLine.Tone = r.level == .fail ? .red : r.dimmed && m == .attention ? .amber : .muted
      lines.append(ClassicLine(r.detail, tone))
    }
    let drawer = vm.drawer.flatMap { $0.step.rawValue == r.id ? self.drawer($0) : nil }
    // Uwaga po kroku (np. „This step did not work…”): w szufladzie, gdy ta jest otwarta; inaczej pod opisem.
    if drawer == nil, let a = r.attention { lines += a.components(separatedBy: "\n").map { ClassicLine($0, .text) } }
    if let chip = r.chip { lines.append(ClassicLine(chip)) }
    var buttons = r.buttons.map { SetupClassicButton(label: label($0), action: $0.action, role: role($0), enabled: $0.enabled) }
    // Ta sama akcja w szufladzie (np. „Try again”): jeden przycisk, w szufladzie.
    if let d = drawer { buttons.removeAll { b in d.buttons.contains { $0.action == b.action } } }
    // Krok czeka albo nie ma zgody: przycisk zostaje widoczny, nieaktywny; zdanie wyżej mówi dlaczego.
    let acts = buttons.contains { b in
      switch b.action {
      case .fix, .openConnectors, .openFullDiskAccess: return true
      default: return false
      }
    }
    if r.dimmed, !acts, r.id != "source-build" {
      buttons.append(SetupClassicButton(label: blockedLabel(r.id), action: blockedAction(r.id), enabled: false))
    }
    var s = SetupClassicStep(id: r.id, title: title(r), lines: lines, mark: m, stateLabel: state, dimmed: r.dimmed,
                             buttons: buttons, drawer: drawer)
    if r.id == SetupStepID.pluginOn.rawValue, vm.drawer == nil, let t = vm.obsidianTurn {
      let n = notice(t)
      s.notice = n
      s.buttons.removeAll { b in n.buttons.contains { $0.action == b.action } }
    }
    // Wybór wobec budowy ze źródeł: przyciski pod śladami (ścieżki w całości, bez ściskania kolumny).
    s.buttonsBelow = r.id == "source-build"
    return s
  }

  /// Akcja nieaktywnego przycisku (nigdy wykonana: `press` pomija nieaktywne).
  static func blockedAction(_ id: String) -> SetupAction {
    if let s = SetupStepID(rawValue: id) { return .fix(s) }
    return .recheck
  }

  // MARK: szuflada

  static func drawer(_ d: SetupDrawerVM) -> SetupClassicDrawer {
    var out = SetupClassicDrawer(step: d.step.rawValue, kind: .preview)
    let commands = d.commands.map { "$ " + $0 }
    switch d.mode {
    case .preview:
      out.kind = .preview
      out.lead = [ClassicLine(C.willRun, .text)]
      out.box = commands.isEmpty ? nil : commands.joined(separator: "\n")
      if !d.why.isEmpty { out.notes.append(ClassicLine(d.why)) }
      if let m = d.message { out.notes.append(ClassicLine(m)) }
      out.notes.append(ClassicLine(d.time))
      out.buttons = [SetupClassicButton(label: d.runLabel, action: .run(d.step), role: .primary),
                     SetupClassicButton(label: C.cancel, action: .stop, role: .quiet)]
    case .running:
      out.kind = .running
      out.lead = [ClassicLine(C.working, .text)]
      out.progress = true
      let tail = commands + d.output.suffix(6)
      out.box = tail.isEmpty ? nil : tail.joined(separator: "\n")
      if !d.why.isEmpty { out.notes.append(ClassicLine(d.why)) }
      out.notes.append(ClassicLine(d.time))
      out.buttons = [SetupClassicButton(label: C.stop, action: .stop)]
    case .terminal:
      out.kind = .terminal
      out.lead = [ClassicLine(d.message ?? SetupCopy.terminalOpened, .text)]
      out.progress = true
      // Polecenia kroku w pudełku także w trakcie pracy w Terminalu (człowiek widzi, co tam ma się wykonać).
      out.box = commands.isEmpty ? nil : commands.joined(separator: "\n")
      // „Check again” po powrocie z Terminala: kończy czekanie i sprawdza Maca od nowa (to samo co dawne „Stop”).
      out.buttons = [SetupClassicButton(label: C.checkAgain, action: .stop)]
    case .yourTurn:
      out.kind = .yourTurn
      out.lead = [ClassicLine(d.message ?? SetupCopy.terminalTurn, .text)]
      out.notes.append(ClassicLine(d.time))
      out.buttons = [SetupClassicButton(label: C.openTerminal, action: .openTerminal(d.step), role: .primary)]
    case .finished:
      out.kind = d.failed ? .failed : .finished
      if let m = d.message { out.lead = [ClassicLine(m, d.failed ? .red : .text)] }
      if d.canRetry { out.buttons.append(SetupClassicButton(label: C.tryAgain, action: .fix(d.step))) }
      if d.failed {
        out.details = d.details
        out.buttons.append(SetupClassicButton(label: C.copyDetails, action: .copy(d.details), role: .quiet))
      }
      out.buttons.append(SetupClassicButton(label: C.hide, action: .hideDrawer, role: .quiet))
    }
    return out
  }

  static func notice(_ t: SetupObsidianTurnVM) -> SetupClassicNotice {
    SetupClassicNotice(title: SetupCopy.obsidianTurnTitle,
                       lines: [ClassicLine(SetupCopy.obsidianTurnBody, .text), ClassicLine(SetupCopy.obsidianTrustNote),
                               ClassicLine(SetupCopy.openFolderAsVault(t.vaultPath))],
                       buttons: [SetupClassicButton(label: C.openObsidian, action: .openObsidian, role: .primary),
                                 SetupClassicButton(label: SetupCopy.skipForNow, action: .skipPluginOn, role: .quiet)])
  }

  /// Wszystkie przyciski strony (strona, wiersze, szuflady, ramki): do testów i do sprawdzenia twardej linii.
  static func allButtons(_ p: SetupClassicMacPage) -> [SetupClassicButton] {
    func of(_ s: SetupClassicStep) -> [SetupClassicButton] {
      s.buttons + (s.drawer?.buttons ?? []) + (s.notice?.buttons ?? [])
    }
    return p.buttons + p.steps.flatMap(of) + (p.group.map { [$0.toggle] + $0.steps.flatMap(of) } ?? [])
      + (p.drawer?.buttons ?? []) + (p.notice?.buttons ?? [])
  }
}
