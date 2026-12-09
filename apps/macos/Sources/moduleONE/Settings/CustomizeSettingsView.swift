// Akcje i arkusz projektu sekcji Settings › customize (WP-FOLLOW-CUSTOMIZE §5): źródło kropek, strony pasa, projekty
// (grupy własne: arkusz z nazwą i folderami), śledzone („unfollow all”). Wiersze: `SettingsRows.customize`; zapis:
// `CustomizeActions` (`SettingsController`). Arkusz w wyglądzie okien klasycznych (`WindowTokens.Classic`).
import AppKit
import MOCore
import SwiftUI

struct CustomizeActions {
  var setDots: (WidgetDotsSetting) -> Void = { _ in }
  var setSides: (WidgetSides) -> Void = { _ in }
  var newProject: () -> Void = {}
  var editProject: (WidgetProjectRow) -> Void = { _ in }
  var unfollowAll: () -> Void = {}
  // Arkusz.
  var setDraftName: (String) -> Void = { _ in }
  var addFolders: () -> Void = {}
  var removeFolder: (String) -> Void = { _ in }
  var saveDraft: () -> Void = {}
  var cancelDraft: () -> Void = {}
  var deleteDraft: () -> Void = {}
}

/// Arkusz projektu w wyglądzie okien klasycznych (jak arkusz uprawnień): nazwa, foldery (każdy z „Remove”),
/// „Add folder…”, „Delete project”, „Cancel”, „Save”. Ścieżki w całości, zawijane. Zachowanie bez zmian: zapis tylko
/// przyciskiem „Save” (albo po cichu Enterem), „Cancel” i Esc zamykają bez zapisu.
struct CustomizeProjectSheet: View {
  let draft: CustomizeProjectDraft
  let actions: CustomizeActions
  @State private var name: String = ""
  @State private var started = false
  typealias UI = SettingsClassicUI
  static let width: CGFloat = 520

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: draft.isNew ? CustomizePane.sheetNew : CustomizePane.sheetEdit).font(UI.title()).foregroundStyle(UI.text)
      label(CustomizePane.nameLabel).padding(.top, 14)
      TextField("", text: Binding(get: { started ? name : draft.name }, set: { name = $0; started = true; actions.setDraftName($0) }),
                prompt: Text(verbatim: "telemetry"))
        .textFieldStyle(.plain)
        .font(UI.body())
        .foregroundStyle(UI.text)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
        .focusEffectDisabled()
      label(CustomizePane.foldersLabel).padding(.top, 14)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(draft.folders, id: \.self) { f in
          HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
            Text(verbatim: CustomizeProjectSheet.short(f)).font(UI.body()).foregroundStyle(UI.text)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
            Button { actions.removeFolder(f) } label: { Text(verbatim: CustomizeSheetCopy.remove) }
              .moButton(.quiet, size: .small, arrow: false).fixedSize()
              .help(CustomizeSheetCopy.removeHelp)
              .accessibilityLabel(CustomizeSheetCopy.remove + " " + CustomizeProjectSheet.short(f))
          }
          .padding(.vertical, 6)
          ClassicDivider()
        }
      }
      Button { actions.addFolders() } label: { Text(verbatim: CustomizePane.addFolder) }
        .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
        .disabled(draft.folders.count >= CustomizePane.foldersMax)
        .padding(.top, 10)
      Text(verbatim: CustomizePane.sheetNote).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
      if let e = draft.error {
        Text(verbatim: e).font(UI.help()).foregroundStyle(ClassicUI.red).padding(.top, 8)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 12) {
        if !draft.isNew {
          // Cichy tekst w czerwieni (nie przycisk wypełniony): usuwa tylko grupę, foldery zostają.
          Button(action: actions.deleteDraft) {
            Text(verbatim: CustomizePane.delete).font(UI.body()).foregroundStyle(ClassicUI.red)
              .frame(height: 28).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(CustomizeSheetCopy.deleteHelp)
        }
        Spacer(minLength: 8)
        Button { actions.cancelDraft() } label: { Text(verbatim: CustomizePane.cancel) }
          .moButton(.quiet, size: .small, arrow: false).fixedSize()
          .keyboardShortcut(.cancelAction)
        Button { actions.saveDraft() } label: { Text(verbatim: CustomizePane.save) }
          .moButton(.primary, size: .small, arrow: false).fixedSize()
          .disabled(!draft.canSave)
          .keyboardShortcut(.defaultAction)
      }
      .padding(.top, 20)
    }
    .padding(.top, WindowTokens.Classic.pageTop)
    .padding(.horizontal, WindowTokens.Classic.pageSide)
    .padding(.bottom, WindowTokens.Classic.pageSide)
    .frame(width: CustomizeProjectSheet.width, alignment: .topLeading)
    .fixedSize(horizontal: false, vertical: true)
    .background(UI.fill)
    .environment(\.colorScheme, .dark)
  }

  private func label(_ t: String) -> some View {
    Text(verbatim: t).font(UI.body(.semibold)).foregroundStyle(UI.muted).padding(.bottom, 6)
  }

  /// `~/…` zamiast katalogu domowego (sam widok; do demona idzie pełna ścieżka).
  static func short(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }
}

/// Teksty arkusza, których nie ma w `CustomizePane`.
enum CustomizeSheetCopy {
  static let remove = "Remove"
  static let removeHelp = "Remove folder"
  static let deleteHelp = "Removes the project, not the folders"
}
