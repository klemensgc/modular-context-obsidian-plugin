// Zgody na dane w nowym wyglądzie: przełączniki przy źródłach (Claude Code, Obsidian, foldery, Gmail, Calendar),
// przy każdym źródle jedno zdanie po ludzku, co modularOS z nim zrobi, wiersze folderów z „Remove”, „Add folder…”
// przez systemowe okno wyboru, błąd folderu przy wierszu folderów, WhatsApp i źródła spoza tego wydania wyszarzone
// z „Coming later”, zdanie o konektorach i zdanie o danych do autorów zawsze widoczne. Przełącznik zmienia tylko wybór
// w oknie; zapis robi wyłącznie „Save” (`.continueConsents`), aktywny tylko przy zmianach i bez błędu folderu.
// Wyjątek z umowy produktu: wyłączenie zapisanego źródła danych działa od razu (kontroler), a wiersz mówi to wprost,
// z prawdą o notatkach już w vaulcie. Przy budowie ze źródeł ta sekcja jest stroną „What modularOS may do”, w gotowej
// aplikacji stoi na stronie „Your vault”. Dane: `SetupClassicDataModel`.
import MOCore
import SwiftUI

/// Przełącznik zgody: stan w oknie i akcja przełączenia (tylko wybór, poza wyłączeniem zapisanego źródła danych).
struct SetupClassicToggle: Equatable {
  var on: Bool
  var action: SetupAction
  var enabled = true
}

/// Wiersz folderu (tytuł = ścieżka, bez powtórzenia w opisie).
struct SetupClassicFolder: Equatable, Identifiable {
  var id: String
  var title: String
  var missing: Bool
  var remove: SetupClassicButton
}

/// Wiersz zgody albo źródła.
struct SetupClassicConsentRow: Equatable, Identifiable {
  var id: String
  var title: String
  var lines: [ClassicLine]
  /// nil = źródło spoza tego wydania (wyszarzone, „Coming later”).
  var toggle: SetupClassicToggle?
  var dimmed = false
  var buttons: [SetupClassicButton] = []
  var folders: [SetupClassicFolder] = []
  /// „Add folder…” (otwiera systemowe okno wyboru) i zdania pod nim (licznik, błąd folderu).
  var addFolder: SetupClassicButton?
  var folderLines: [ClassicLine] = []
}

/// Sekcja zgód: grupy, „Save” i zdania stałe.
struct SetupClassicConsents: Equatable {
  struct Group: Equatable {
    var title: String
    var rows: [SetupClassicConsentRow]
  }
  var groups: [Group] = []
  /// Zdanie o konektorach (Gmail i Kalendarz idą przez konto Claude): zawsze widoczne.
  var connectors: ClassicLine = ClassicLine(SetupCopy.Classic.connectorsLine)
  var save: SetupClassicButton
  var saveLines: [ClassicLine] = []
  /// Zdania po zapisie albo po wyłączeniu („Turned off. Notes already in your vault stay…”), błąd odczytu.
  var notes: [ClassicLine] = []
  /// Zdanie o tym, co trafia do autorów: zawsze widoczne.
  var footer: ClassicLine = ClassicLine(SetupCopy.consentsFooter)

  /// Wszystkie przyciski sekcji (testy, twarda linia).
  var allButtons: [SetupClassicButton] {
    groups.flatMap { $0.rows }.flatMap { r in r.buttons + r.folders.map(\.remove) + (r.addFolder.map { [$0] } ?? []) } + [save]
  }

  var allToggles: [SetupClassicToggle] { groups.flatMap { $0.rows }.compactMap(\.toggle) }
}

enum SetupClassicDataModel {
  typealias C = SetupCopy.Classic

  /// `builderSources`: wiersze źródeł budowniczego (stan konektora Gmail i Kalendarza z przyciskiem „Open Claude
  /// connectors”) dokładane do wierszy zgód na stronie „Your vault”; `interview`: wiersz rozmowy (zawsze włączona).
  static func make(_ vm: SetupPermissionsVM, builderSources: [SetupRowVM] = [], interview: Bool = false,
                   home: String = SetupFormat.home) -> SetupClassicConsents {
    let invalidFolder = vm.folderError != nil || !vm.missingFolders.isEmpty
    let canSave = vm.changed && !vm.saving && !invalidFolder && vm.loadError == nil
    var out = SetupClassicConsents(save: SetupClassicButton(label: C.save, action: .continueConsents, role: .primary,
                                                            enabled: canSave))
    // Zapis przerwany przez silnik: zdanie przy „Save” mówi, czy coś się zapisało, a pod nim, czego nie zapisano.
    if vm.saving {
      out.saveLines = [ClassicLine(C.saving)]
    } else if let f = vm.saveFailure {
      out.saveLines = [ClassicLine(f.partial ? C.savePartial : C.saveNone, .amber)] + (f.detail.isEmpty ? [] : [ClassicLine(f.detail)])
    } else if !vm.missingFolders.isEmpty {
      out.saveLines = [ClassicLine(C.saveMissingFolder, .amber)]
    } else if !vm.changed {
      out.saveLines = [ClassicLine(C.saveNothing)]
    } else {
      out.saveLines = [ClassicLine(C.saveHelp)]
    }
    if let e = vm.loadError {
      out.notes = [ClassicLine(e, .text)]
      out.save.enabled = false
      return out
    }
    if let n = vm.note { out.notes.append(ClassicLine(n, .text)) }
    let tech = vm.tech.filter(\.enabled).map { row($0, vm: vm, home: home) }
    if !tech.isEmpty { out.groups.append(.init(title: C.setupGroup, rows: tech)) }
    var data: [SetupClassicConsentRow] = []
    if interview { data.append(SetupClassicConsentRow(id: "interview", title: C.interview, lines: [ClassicLine(C.interviewLine)])) }
    for f in vm.data where f.enabled {
      var r = row(f, vm: vm, home: home)
      // Stan konektora z budowniczego (tylko dla źródła włączonego i zapisanego).
      if let b = builderSources.first(where: { $0.id == f.id.rawValue }), f.on, vm.saved.contains(f.id) {
        r.lines.append(ClassicLine(b.detail, b.level == .warn ? .amber : .muted))
        for btn in b.buttons where btn.action == .openConnectors {
          r.buttons.append(SetupClassicButton(label: btn.label, action: btn.action, role: .secondary, enabled: btn.enabled))
          r.lines.append(ClassicLine(C.openConnectorsNote))
        }
      }
      data.append(r)
    }
    // WhatsApp i źródła spoza tego wydania: wyszarzone, bez przełącznika.
    for name in C.comingLaterSources {
      data.append(SetupClassicConsentRow(id: "later:" + name, title: name, lines: [ClassicLine(C.comingLater)], toggle: nil,
                                         dimmed: true))
    }
    out.groups.append(.init(title: C.sourcesGroup, rows: data))
    return out
  }

  static func row(_ f: SetupPermissionsVM.Field, vm: SetupPermissionsVM, home: String) -> SetupClassicConsentRow {
    var r = SetupClassicConsentRow(id: f.id.rawValue, title: f.title,
                                   lines: [ClassicLine(C.consentLine(f.id, codexOnMac: f.codexOnMac))])
    if f.doneInTerminal { r.lines.append(ClassicLine(SetupCopy.doneInTerminal)) }
    r.toggle = SetupClassicToggle(on: f.on, action: .toggleConsent(f.id, !f.on), enabled: !vm.saving)
    // Wyłączenie zapisanego źródła danych działa od razu: zdanie mówi to przed kliknięciem.
    if f.id.group == .data, f.on, vm.saved.contains(f.id) { r.lines.append(ClassicLine(C.revokeNow)) }
    guard f.id == .files, f.on else { return r }
    r.folders = vm.folders.map { p in
      SetupClassicFolder(id: p, title: SetupFormat.tilde(p, home: home), missing: vm.missingFolders.contains(p),
                         remove: SetupClassicButton(label: C.remove, action: .removeFolder(p), role: .quiet,
                                                    enabled: !vm.saving))
    }
    let room = vm.folders.count < SetupFolderRule.maxFolders
    r.addFolder = SetupClassicButton(label: C.addFolder, action: .addFolder, enabled: room && !vm.saving)
    r.folderLines = [ClassicLine(C.foldersCount(vm.folders.count))]
    if let e = vm.folderError { r.folderLines.append(ClassicLine(e, .red)) }
    return r
  }
}

// MARK: - widok

/// Sekcja zgód (grupy przełączników, „Save”, zdania stałe).
struct SetupClassicConsentsView: View {
  let consents: SetupClassicConsents
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !consents.notes.isEmpty { ClassicLines(lines: consents.notes, font: ClassicUI.body()).padding(.top, 10) }
      ForEach(Array(consents.groups.enumerated()), id: \.offset) { _, g in
        SetupClassicSectionTitle(title: g.title).padding(.top, 18)
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(g.rows.enumerated()), id: \.element.id) { i, r in
            if i > 0 { ClassicDivider() }
            SetupClassicConsentRowView(row: r, perform: perform)
          }
        }
      }
      ClassicLines(lines: [consents.connectors]).padding(.top, 8)
      HStack(alignment: .center, spacing: 12) {
        SetupClassicButtonView(button: consents.save, perform: perform)
        ClassicLines(lines: consents.saveLines)
      }
      .padding(.top, 14)
      ClassicLines(lines: [consents.footer]).padding(.top, 14)
    }
  }
}

/// Nagłówek grupy (13 pt półgruby, przygaszony, jak w Ustawieniach).
struct SetupClassicSectionTitle: View {
  let title: String
  var body: some View {
    Text(verbatim: title).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.muted)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.bottom, 2)
      .accessibilityAddTraits(.isHeader)
  }
}

struct SetupClassicConsentRowView: View {
  let row: SetupClassicConsentRow
  let perform: (SetupAction) -> Void

  var body: some View {
    ClassicRow(title: row.title, lines: row.lines, dimmed: row.dimmed) {
      HStack(spacing: 10) {
        SetupClassicButtons(buttons: row.buttons, perform: perform)
        if let t = row.toggle { SetupClassicToggleView(title: row.title, toggle: t, perform: perform) }
      }
    } below: {
      if row.addFolder != nil || !row.folders.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(row.folders) { f in
            HStack(alignment: .center, spacing: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: f.title).font(ClassicUI.body()).foregroundStyle(f.missing ? ClassicUI.red : ClassicUI.text)
                  .fixedSize(horizontal: false, vertical: true)
                  .textSelection(.enabled)
                if f.missing { ClassicLines(lines: [ClassicLine(SetupCopy.folderMissing, .red)]) }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              SetupClassicButtonView(button: f.remove, perform: perform)
            }
            .padding(.vertical, 6)
            ClassicDivider()
          }
          HStack(alignment: .center, spacing: 12) {
            if let a = row.addFolder { SetupClassicButtonView(button: a, perform: perform) }
            ClassicLines(lines: row.folderLines)
          }
          .padding(.top, 8)
        }
        .padding(.leading, 16)
        .padding(.top, 6)
      }
    }
  }
}

/// Przełącznik zgody jak w Ustawieniach. Bez fokusu klawiatury: wyłączenie zapisanego źródła danych zapisuje od razu,
/// więc spacja nie może go przełączyć.
struct SetupClassicToggleView: View {
  let title: String
  let toggle: SetupClassicToggle
  let perform: (SetupAction) -> Void

  var body: some View {
    Toggle(isOn: Binding(get: { toggle.on }, set: { _ in SetupClassic.flip(toggle, perform: perform) })) {
      Text(verbatim: title)
    }
    .toggleStyle(SettingsSwitchStyle())
    .disabled(!toggle.enabled)
    .focusable(false)
    .accessibilityLabel(title)
  }
}
