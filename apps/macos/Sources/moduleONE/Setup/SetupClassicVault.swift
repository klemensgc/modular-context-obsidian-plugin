// Strona „Your vault” w nowym wyglądzie: źródła (w gotowej aplikacji przełączniki zgód przy źródłach z „Save”,
// przy budowie ze źródeł dzisiejsze wiersze budowniczego z odnośnikiem do strony zgód), stan budowniczego („Start”,
// przebieg etapów ze „Stop”, szkice z „Open in Obsidian” i „Build again”), zdania blokad bez zmian treści. Budowniczy
// rusza WYŁĄCZNIE z przycisku „Start” albo „Build again” (`.startBuilder`): otwarcie strony, powrót okna na wierzch
// ani zamknięcie arkusza niczego nie uruchamiają. Bez Pythona albo Gita strona mówi jedno zdanie bez poleceń Terminala.
// Do tego arkusz wyboru vaulta („Change…” na This Mac): rodzaj, nazwa albo folder, ostrzeżenia iCloud / Desktop /
// Documents; zapis wyłącznie po „Use this vault” (`.sheetSave`), „Cancel” zamyka bez zapisu.
import MOCore
import SwiftUI

/// Etap budowniczego.
struct SetupClassicStage: Equatable, Identifiable {
  var id: String
  var title: String
  var lines: [ClassicLine]
  var mark: ClassicMark
  var stateLabel: String
}

struct SetupClassicVaultPage: Equatable {
  var title = SetupCopy.Classic.vault
  var lead: [ClassicLine] = []
  /// Brak narzędzi vaulta (gotowa aplikacja): jedno zdanie.
  var missingTools: ClassicLine?
  /// Gotowa aplikacja: przełączniki zgód przy źródłach.
  var consents: SetupClassicConsents?
  /// Budowa ze źródeł: wiersze źródeł budowniczego i odnośnik do strony zgód.
  var sources: [SetupClassicStep] = []
  var sourcesLink: SetupClassicButton?
  /// Sekcja budowy: tytuł, zdania, etapy, przyciski.
  var buildTitle = SetupCopy.Classic.buildGroup
  var buildLines: [ClassicLine] = []
  var stages: [SetupClassicStage] = []
  var buttons: [SetupClassicButton] = []
  var notes: [ClassicLine] = []

  var allButtons: [SetupClassicButton] {
    (consents?.allButtons ?? []) + sources.flatMap(\.buttons) + (sourcesLink.map { [$0] } ?? []) + buttons
  }
}

enum SetupClassicVaultModel {
  typealias C = SetupCopy.Classic

  static func make(_ s: SetupViewState, readyApp: Bool, home: String = SetupFormat.home) -> SetupClassicVaultPage {
    let vm = s.vault
    var p = SetupClassicVaultPage(lead: [ClassicLine(C.vaultLead, .muted)])
    let vaultRow = s.mac.rows.first { $0.id == SetupStepID.vault.rawValue }
    if readyApp, vaultRow?.detail.hasPrefix(C.engineNoVaultToolsPrefix) == true {
      p.missingTools = ClassicLine(C.vaultNoTools, .amber)
    }
    if readyApp {
      p.consents = SetupClassicDataModel.make(s.permissions, builderSources: vm.sources, interview: true, home: home)
    } else {
      p.sources = vm.sources.map(source)
      p.sourcesLink = SetupClassicButton(label: C.consentsLink, action: .page(.permissions), role: .quiet)
    }
    if let m = vm.message { p.notes.append(ClassicLine(m, .text)) }
    switch vm.mode {
    case .sources:
      if let b = vm.startBlocked { p.buildLines.append(ClassicLine(b, .amber)) }
      p.buildLines.append(ClassicLine(C.startLine))
      if vm.connectorsNeeded, !readyApp { p.buildLines.append(ClassicLine(SetupCopy.connectorsHow)) }
      p.buttons = [SetupClassicButton(label: SetupCopy.start, action: .startBuilder, role: .primary, enabled: vm.canStart)]
    case .running:
      p.buildTitle = C.building
      p.buildLines = [ClassicLine(C.watchTheDots)]
      p.stages = vm.stages.map(stage)
      p.buttons = [SetupClassicButton(label: C.stop, action: .stopBuilder)]
      p.notes.append(ClassicLine(C.canClose))
    case .drafts:
      p.buildTitle = C.review
      p.buildLines = [ClassicLine(SetupCopy.nothingFinal),
                      ClassicLine(vm.totals.map { "\($0.1) \($0.0.lowercased())" }.joined(separator: " · "), .text)]
      p.stages = vm.stages.map(stage)
      p.buttons = [SetupClassicButton(label: SetupCopy.openInObsidian, action: .openObsidian),
                   SetupClassicButton(label: SetupCopy.buildAgain, action: .startBuilder, role: .primary)]
      p.notes.append(ClassicLine(SetupCopy.reviewHow))
    }
    return p
  }

  /// Wiersz źródła budowniczego (budowa ze źródeł): zdania budowniczego bez zmian.
  static func source(_ r: SetupRowVM) -> SetupClassicStep {
    let mark: ClassicMark = r.level == .ok ? .done : r.level == .warn ? .attention : .off
    let state = r.level == .ok ? C.stateDone : r.level == .warn ? C.stateToDo : C.stateOff
    let buttons = r.buttons.map { b in
      SetupClassicButton(label: b.label, action: b.action, role: b.role == .quiet ? .quiet : .secondary, enabled: b.enabled)
    }
    return SetupClassicStep(id: r.id, title: r.title, lines: [ClassicLine(r.detail, r.level == .warn ? .amber : .muted)],
                            mark: mark, stateLabel: state, dimmed: r.dimmed, buttons: buttons)
  }

  static func stage(_ st: SetupStageVM) -> SetupClassicStage {
    let mark: ClassicMark = st.running ? .working : st.level == .ok ? .done : .todo
    let state = st.running ? C.stateWorking : st.level == .ok ? C.stateDone : C.stateWaits
    return SetupClassicStage(id: st.id, title: st.agent, lines: st.detail.isEmpty ? [] : [ClassicLine(st.detail)],
                             mark: mark, stateLabel: state)
  }
}

// MARK: - arkusz vaulta

struct SetupClassicVaultSheet: Equatable {
  var title = SetupCopy.vaultSheetTitle
  var createNew: Bool
  /// Rodzaj vaulta: przełączenie (`.sheetMode`) niczego nie zapisuje.
  var kind: [(id: String, label: String, action: SetupAction)]
  var name: String?
  var pathLine: ClassicLine?
  var folder: String?
  var chooseFolder: SetupClassicButton?
  var warnings: [ClassicLine] = []
  var note: ClassicLine
  var buttons: [SetupClassicButton]

  static func == (a: SetupClassicVaultSheet, b: SetupClassicVaultSheet) -> Bool {
    a.title == b.title && a.createNew == b.createNew && a.kind.map(\.id) == b.kind.map(\.id) && a.name == b.name
      && a.pathLine == b.pathLine && a.folder == b.folder && a.chooseFolder == b.chooseFolder && a.warnings == b.warnings
      && a.note == b.note && a.buttons == b.buttons
  }

  /// Wszystkie akcje arkusza jako przyciski (pozycje listy rodzaju też: testy i twarda linia).
  var allButtons: [SetupClassicButton] {
    kind.map { SetupClassicButton(label: $0.label, action: $0.action, role: .quiet) } + (chooseFolder.map { [$0] } ?? []) + buttons
  }
}

enum SetupClassicVaultSheetModel {
  typealias C = SetupCopy.Classic

  static func make(_ v: SetupVaultSheetVM, home: String = SetupFormat.home) -> SetupClassicVaultSheet {
    let use = SetupClassicButton(label: SetupCopy.useThisVault, action: .sheetSave, role: .primary,
                                 enabled: !v.path.isEmpty && v.error == nil)
    var s = SetupClassicVaultSheet(createNew: v.createNew,
                                   kind: [("new", C.newVault, .sheetMode(true)), ("existing", C.existingVault, .sheetMode(false))],
                                   note: ClassicLine(C.vaultSheetNote),
                                   buttons: [use, SetupClassicButton(label: SetupCopy.cancel, action: .sheetCancel, role: .quiet)])
    if v.createNew {
      s.name = v.name
      if !v.path.isEmpty { s.pathLine = ClassicLine(SetupFormat.tilde(v.path, home: home)) }
    } else {
      s.folder = v.existingPath.isEmpty ? C.noFolderChosen : SetupFormat.tilde(v.existingPath, home: home)
      s.chooseFolder = SetupClassicButton(label: SetupCopy.chooseFolder, action: .sheetChooseFolder)
    }
    s.warnings = v.warnings.map { ClassicLine($0, .amber) } + (v.error.map { [ClassicLine($0, .red)] } ?? [])
    s.warnings.append(ClassicLine(v.warnings.contains(SetupVaultDefault.warning(.iCloud)) ? SetupCopy.vaultICloud
                                    : SetupCopy.vaultLocal))
    return s
  }
}

// MARK: - widoki

struct SetupClassicVaultView: View {
  let page: SetupClassicVaultPage
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SetupClassicHeader(title: page.title, lead: page.lead)
      if let m = page.missingTools { ClassicLines(lines: [m], font: ClassicUI.body()).padding(.top, 10) }
      if let c = page.consents { SetupClassicConsentsView(consents: c, perform: perform) }
      if !page.sources.isEmpty {
        SetupClassicSectionTitle(title: SetupCopy.Classic.sourcesGroup).padding(.top, 18)
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(page.sources.enumerated()), id: \.element.id) { i, s in
            if i > 0 { ClassicDivider() }
            SetupClassicStepView(step: s, perform: perform)
          }
        }
        if let l = page.sourcesLink { SetupClassicButtonView(button: l, perform: perform).padding(.top, 6) }
      }
      ClassicDivider().padding(.top, 18)
      SetupClassicSectionTitle(title: page.buildTitle).padding(.top, 14)
      if !page.buildLines.isEmpty { ClassicLines(lines: page.buildLines).padding(.top, 2) }
      if !page.stages.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(page.stages.enumerated()), id: \.element.id) { i, st in
            if i > 0 { ClassicDivider() }
            ClassicRow(mark: st.mark, title: st.title, lines: st.lines, stateLabel: st.stateLabel) { EmptyView() }
          }
        }
        .padding(.top, 8)
      }
      SetupClassicButtons(buttons: page.buttons, perform: perform).padding(.top, 12)
      if !page.notes.isEmpty { ClassicLines(lines: page.notes).padding(.top, 10) }
    }
  }
}

/// Arkusz wyboru vaulta: karta na miejscu strony (pasek boczny zostaje).
struct SetupClassicVaultSheetView: View {
  let sheet: SetupClassicVaultSheet
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SetupClassicHeader(title: sheet.title, showsAgentLine: false)
      VStack(alignment: .leading, spacing: 0) {
        ClassicRow(title: SetupCopy.Classic.vaultKind,
                   lines: [ClassicLine(sheet.createNew ? SetupCopy.createVault : SetupCopy.useExistingVault)]) {
          SettingsMenuButton(options: sheet.kind.map { SettingsOption(id: $0.id, word: $0.label) },
                             selected: sheet.createNew ? "new" : "existing") { id in
            if let k = sheet.kind.first(where: { $0.id == id }) { perform(k.action) }
          }
          .accessibilityLabel(SetupCopy.Classic.vaultKind)
        }
        ClassicDivider()
        if let name = sheet.name {
          ClassicRow(title: SetupCopy.vaultName, lines: sheet.pathLine.map { [$0] } ?? []) {
            SetupClassicNameField(value: name) { perform(.sheetName($0)) }
          }
        } else if let folder = sheet.folder {
          ClassicRow(title: SetupCopy.Classic.vaultFolder, lines: [ClassicLine(folder, .text)]) {
            if let b = sheet.chooseFolder { SetupClassicButtonView(button: b, perform: perform) }
          }
        }
      }
      .padding(.top, 10)
      ClassicLines(lines: sheet.warnings).padding(.top, 10)
      HStack(alignment: .center, spacing: 12) {
        SetupClassicButtons(buttons: sheet.buttons, perform: perform)
        ClassicLines(lines: [sheet.note])
      }
      .padding(.top, 14)
    }
    .padding(16)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ClassicUI.side))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ClassicUI.line, lineWidth: 1))
  }
}

/// Pole nazwy vaulta: każda zmiana tylko aktualizuje propozycję ścieżki (`.sheetName`), niczego nie zapisuje.
struct SetupClassicNameField: View {
  let value: String
  let change: (String) -> Void

  var body: some View {
    TextField("", text: Binding(get: { value }, set: { change($0) }), prompt: Text(verbatim: SetupCopy.vaultName))
      .textFieldStyle(.plain)
      .font(ClassicUI.body())
      .foregroundStyle(ClassicUI.text)
      .padding(.horizontal, 8).frame(width: 200, height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
      .focusEffectDisabled()
      .accessibilityLabel(SetupCopy.vaultName)
  }
}
