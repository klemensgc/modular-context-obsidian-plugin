// Settings › remote access (WP-REMOTE PLAN §11): akcje (`RemoteActions`, aplikacja: `RemoteWiring`) i arkusze nad
// oknem Ustawień: włączenie (zdanie z §11, „Turn On” / „Cancel”), hasło (dwa pola, „Generate”, ≥ 10 znaków; hasło
// widoczne tylko po „Generate”, żeby dało się je przepisać na telefon) i reset z potwierdzeniem. Wiersze:
// `SettingsRows.remote` (z `RemotePane.rows`, MOCore). Arkusze w wyglądzie okien klasycznych (`WindowTokens.Classic`)
// niczego nie zapisują same: włączenie, zapis hasła i reset tylko z kliknięcia.
import AppKit
import MOCore
import SwiftUI

struct RemoteActions {
  var setEnabled: (Bool) -> Void = { _ in }
  /// true = zapisano (arkusz się zamyka).
  var setPassword: (String) -> Bool = { _ in false }
  /// nil = wyczyść; true = zapisano.
  var setOrigin: (String?) -> Bool = { _ in false }
  /// „Detect”: propozycja adresu albo nil (wynik na wątku głównym).
  var detect: (@escaping (String?) -> Void) -> Void = { done in done(nil) }
  var copy: (String) -> Void = { s in
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
  }
  var revoke: (String) -> Void = { _ in }
  var allow: (String) -> Void = { _ in }
  var deny: (String) -> Void = { _ in }
  var unlock: () -> Void = {}
  var setPush: (Bool) -> Void = { _ in }
  var setTailnetOnly: (Bool) -> Void = { _ in }
  var reset: () -> Void = {}
}

// MARK: - arkusze

/// Rama arkusza w wyglądzie okien klasycznych (jak arkusz uprawnień): tytuł 18 pogrubiony, treść, tło okna.
struct RemoteSheetFrame<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  typealias UI = SettingsClassicUI

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: title).font(UI.title()).foregroundStyle(UI.text).padding(.bottom, 10)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      content
    }
    .padding(.top, WindowTokens.Classic.pageTop)
    .padding(.horizontal, WindowTokens.Classic.pageSide)
    .padding(.bottom, WindowTokens.Classic.pageSide)
    .frame(width: 520, alignment: .topLeading)
    .fixedSize(horizontal: false, vertical: true)
    .background(UI.fill)
  }
}

/// Zdanie arkusza (13, przygaszone, zawijane).
private struct RemoteSheetText: View {
  let text: String
  var body: some View {
    Text(verbatim: text).font(SettingsClassicUI.body()).foregroundStyle(SettingsClassicUI.muted).lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// Przycisk arkusza (`moButton`, bez strzałki).
private struct RemoteSheetButton: View {
  let title: String
  var role: MOButtonRole = .secondary
  let action: () -> Void
  var body: some View {
    Button(action: action) { Text(verbatim: title) }
      .moButton(role, size: .small, arrow: false).fixedSize()
      .fullOutline(role == .secondary)
  }
}

struct RemoteEnableSheet: View {
  let turnOn: () -> Void
  let cancel: () -> Void
  var body: some View {
    RemoteSheetFrame(title: "Turn on remote access?") {
      RemoteSheetText(text: RemotePane.enableSheet)
      HStack(spacing: 12) {
        Spacer()
        RemoteSheetButton(title: RemotePane.cancel, role: .quiet, action: cancel).keyboardShortcut(.cancelAction)
        RemoteSheetButton(title: RemotePane.turnOn, action: turnOn)
      }
      .padding(.top, 20)
    }
  }
}

struct RemotePasswordSheet: View {
  let save: (String) -> Bool
  let copy: (String) -> Void
  let cancel: () -> Void
  @State var first = ""
  @State var second = ""
  /// Hasło z „Generate” — tylko wtedy widoczne (do przepisania na telefon).
  @State var generated: String?
  @State var failed = false

  private var problem: String? {
    if first.isEmpty && second.isEmpty { return nil }
    if first.count < RemotePassword.minLength { return "At least \(RemotePassword.minLength) characters." }
    if first != second { return "The two passwords differ." }
    return nil
  }

  private var canSave: Bool { !first.isEmpty && problem == nil }

  var body: some View {
    RemoteSheetFrame(title: RemotePane.passwordSheetTitle) {
      label("New password")
      field(SecureField("", text: $first))
      label("Repeat it").padding(.top, 10)
      field(SecureField("", text: $second))
      // Wygenerowane hasło w pudełku z „Copy” (pismo maszynowe: litery i cyfry nie mylą się przy przepisywaniu).
      if let g = generated { ClassicCommandBox(text: g, copyLabel: "Copy") { copy($0) }.padding(.top, 12) }
      Text(verbatim: failed ? "Couldn't save it. Try again." : (problem ?? RemotePane.passwordSheetNote))
        .font(SettingsClassicUI.help())
        .foregroundStyle(problem != nil || failed ? ClassicUI.red : SettingsClassicUI.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 10)
      HStack(spacing: 12) {
        RemoteSheetButton(title: "Generate", role: .quiet) {
          let g = RemotePassword.generate()
          generated = g; first = g; second = g
        }
        Spacer()
        RemoteSheetButton(title: RemotePane.cancel, role: .quiet, action: cancel).keyboardShortcut(.cancelAction)
        RemoteSheetButton(title: "Save") { failed = !save(first) }.disabled(!canSave)
      }
      .padding(.top, 18)
    }
  }

  private func label(_ t: String) -> some View {
    Text(verbatim: t).font(SettingsClassicUI.body(.semibold)).foregroundStyle(SettingsClassicUI.muted).padding(.bottom, 6)
  }

  private func field(_ f: some View) -> some View {
    f.textFieldStyle(.plain).font(SettingsClassicUI.body()).foregroundStyle(SettingsClassicUI.text)
      .padding(.horizontal, 8).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
      .focusEffectDisabled()
  }
}

struct RemoteResetSheet: View {
  let reset: () -> Void
  let cancel: () -> Void
  var body: some View {
    RemoteSheetFrame(title: "Reset remote access?") {
      RemoteSheetText(text: RemotePane.resetConfirm)
      HStack(spacing: 12) {
        Spacer()
        RemoteSheetButton(title: RemotePane.cancel, role: .quiet, action: cancel).keyboardShortcut(.cancelAction)
        RemoteSheetButton(title: "Reset", action: reset)
      }
      .padding(.top, 20)
    }
  }
}
