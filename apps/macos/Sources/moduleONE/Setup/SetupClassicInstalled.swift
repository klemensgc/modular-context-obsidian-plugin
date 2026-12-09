// Strona „Installed by modularOS” w nowym wyglądzie: lista tego, co modularOS zainstalował (nazwa, data w jednej
// linii, „Copy command”, „Undo…”), zdania o kolejności cofania i o tym, że vault i notatki nigdy nie są kasowane.
// „Undo…” tylko otwiera arkusz potwierdzenia: „Undo this?” z DOKŁADNYMI poleceniami w pudełku, ostrzeżeniem (np.
// Homebrew przy budowie ze źródeł), „Undo” (`.confirmUndo`, jedyna akcja, która cofa) i „Cancel” (`.cancelUndo`).
// Zamknięcie okna z otwartym arkuszem niczego nie uruchamia. Dane: `SetupClassicInstalledModel`. Wiersze polecenia
// `modularos` i notki dla Claude dokłada `SetupAgentLinkInstalled` (jeden wiersz, ścieżki w szarych wierszach — każda
// linia `detail` osobno — i arkusz bez polecenia); plik zostawiony po cofnięciu ma wiersz z „Show in Finder”.
import MOCore
import SwiftUI

struct SetupClassicInstalledRow: Equatable, Identifiable {
  var id: String
  var title: String
  /// Data („Nov 15, 12:04”): krótka, nigdy łamana.
  var when: String
  var lines: [ClassicLine]
  var buttons: [SetupClassicButton]
}

/// Arkusz potwierdzenia cofnięcia.
struct SetupClassicUndoSheet: Equatable {
  var title = SetupCopy.Classic.undoTitle
  var what: String
  var lead: ClassicLine
  /// Polecenia dokładnie tak, jak je uruchomi modularOS (`$ …`); nil = bez polecenia.
  var commands: String?
  var warning: ClassicLine?
  var note: ClassicLine
  var buttons: [SetupClassicButton]
}

struct SetupClassicInstalledPage: Equatable {
  var title = SetupCopy.Classic.installed
  var lead: [ClassicLine] = []
  var rows: [SetupClassicInstalledRow] = []
  var notes: [ClassicLine] = []
  var confirm: SetupClassicUndoSheet?

  var allButtons: [SetupClassicButton] { rows.flatMap(\.buttons) + (confirm?.buttons ?? []) }
}

enum SetupClassicInstalledModel {
  typealias C = SetupCopy.Classic

  static func make(_ vm: SetupInstalledVM) -> SetupClassicInstalledPage {
    var p = SetupClassicInstalledPage(lead: [ClassicLine(C.installedLead)])
    p.rows = vm.rows.map { r in
      var b: [SetupClassicButton] = []
      if !r.copy.isEmpty { b.append(SetupClassicButton(label: C.copyCommand, action: .copy(r.copy), role: .quiet)) }
      if r.canUndo { b.append(SetupClassicButton(label: C.undo, action: .undo(r.id), enabled: !vm.busy)) }
      // Plik zostawiony po cofnięciu: zamiast „Undo…” tylko pokazanie w Finderze.
      if r.id == SetupAgentLinkInstalled.keptRowID {
        b.append(SetupClassicButton(label: AgentCopy.showInFinder, action: .undo(SetupAgentLinkInstalled.revealID)))
      }
      return SetupClassicInstalledRow(id: r.id, title: r.what, when: r.when,
                                      lines: r.detail.map { $0.split(separator: "\n").map { ClassicLine(String($0)) } }
                                        ?? (r.copy.isEmpty ? [ClassicLine(C.noCommand)] : []),
                                      buttons: b)
    }
    // Zaraz po cofnięciu mówi zdanie o cofnięciu, nie „…not installed anything yet”.
    if vm.rows.isEmpty && vm.message == nil { p.notes.append(ClassicLine(SetupCopy.nothingInstalled, .text)) }
    if let m = vm.message { p.notes.append(ClassicLine(m, .text)) }
    // Kolejność cofania tylko wtedy, gdy jest co cofać (wiersz zostawionego pliku nie ma „Undo…”).
    if vm.rows.contains(where: \.canUndo) { p.notes.append(ClassicLine(SetupCopy.undoOrder)) }
    p.notes.append(ClassicLine(SetupCopy.neverDeleted))
    if let c = vm.confirm {
      p.confirm = SetupClassicUndoSheet(
        what: c.what,
        lead: ClassicLine(vm.confirmLead ?? (c.commands.isEmpty ? C.undoNoCommand : C.undoRuns), .text),
        commands: c.commands.isEmpty ? nil : c.commands.map { "$ " + $0 }.joined(separator: "\n"),
        warning: vm.confirmWarning.map { ClassicLine($0, .amber) },
        note: ClassicLine(SetupCopy.neverDeleted),
        buttons: [SetupClassicButton(label: SetupCopy.undoConfirmRun, action: .confirmUndo, role: .primary, enabled: !vm.busy),
                  SetupClassicButton(label: SetupCopy.cancel, action: .cancelUndo, role: .quiet)])
    }
    return p
  }
}

// MARK: - widoki

struct SetupClassicInstalledView: View {
  let page: SetupClassicInstalledPage
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SetupClassicHeader(title: page.title, lead: page.lead)
      if let c = page.confirm { SetupClassicUndoSheetView(sheet: c, perform: perform).padding(.top, 14) }
      if !page.rows.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(page.rows.enumerated()), id: \.element.id) { i, r in
            if i > 0 { ClassicDivider() }
            ClassicRow(title: r.title, lines: r.lines) {
              HStack(spacing: 10) {
                Text(verbatim: r.when).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted)
                  .lineLimit(1)
                  .fixedSize()
                // Przy otwartym arkuszu przyciski listy nieaktywne (jeden wybór naraz).
                SetupClassicButtons(buttons: page.confirm == nil ? r.buttons : r.buttons.map { var b = $0; b.enabled = false; return b },
                                    perform: perform)
              }
            }
          }
        }
        .padding(.top, 10)
      }
      ClassicLines(lines: page.notes).padding(.top, 10)
    }
  }
}

/// Arkusz „Undo this?”: karta z dokładnymi poleceniami przed „Undo”.
struct SetupClassicUndoSheetView: View {
  let sheet: SetupClassicUndoSheet
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: sheet.title).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      Text(verbatim: sheet.what).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true)
      ClassicLines(lines: [sheet.lead], font: ClassicUI.body())
      if let c = sheet.commands { ClassicCommandBox(text: c) }
      if let w = sheet.warning { ClassicLines(lines: [w]) }
      ClassicLines(lines: [sheet.note])
      SetupClassicButtons(buttons: sheet.buttons, perform: perform).padding(.top, 4)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ClassicUI.side))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ClassicUI.line, lineWidth: 1))
  }
}
