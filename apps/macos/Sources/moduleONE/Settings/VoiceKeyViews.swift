// Klocki klucza głosu (GLOS, 14.11) wspólne dla Ustawień › Voice i ekranu onboardingu „Better voice (optional)”:
//   · `VoiceKeyControl` — bez klucza: `SecureField` „Paste API key” + „Save” (tekst idzie z pola prosto do `save`
//     i pole się czyści; wartość nie trafia do stanu, akcji ani logu); z kluczem: maska „sk_…••••” + „Remove”;
//   · `VoiceKeyRow`, `VoiceSuperagentRow`, `VoiceTestRow` — wiersze w języku `Onb-*` (tytuł 16 pt, podpis 14 pt).
// Zapis klucza z onboardingu idzie przez `VoiceKeyActions` w środowisku (okno onboardingu wstawia `AppKeys`).
// Bez typów aplikacji poza `OnbTheme`/`MOButtonStyle` (kompilują to narzędzia zrzutów).
import MOCore
import SwiftUI

/// Akcje klucza z widoku (wartość klucza tylko w `save`).
struct VoiceKeyActions {
  var save: (String) -> Void = { _ in }
  var remove: () -> Void = {}
  var setSuperagent: (Bool) -> Void = { _ in }
  var test: () -> Void = {}
}

private struct VoiceKeyActionsKey: EnvironmentKey {
  static let defaultValue = VoiceKeyActions()
}

extension EnvironmentValues {
  var voiceKeyActions: VoiceKeyActions {
    get { self[VoiceKeyActionsKey.self] }
    set { self[VoiceKeyActionsKey.self] = newValue }
  }
}

/// Pole na klucz albo maska z „Remove”.
struct VoiceKeyControl: View {
  let key: KeyStatus
  let save: (String) -> Void
  let remove: () -> Void
  @State private var draft = ""

  var body: some View {
    HStack(spacing: 10) {
      switch key {
      case let .stored(masked, _):
        Text(masked).font(OnbFont.mono(14)).foregroundStyle(OnbColor.tx).lineLimit(1)
        Button("Remove", action: remove).moButton(.secondary, size: .small)
      case .unreadable:
        Text("Unreadable").font(OnbFont.ui(14)).foregroundStyle(OnbColor.amber)
        Button("Remove", action: remove).moButton(.secondary, size: .small)
      case .none:
        SecureField("", text: $draft, prompt: Text(VoicePaneCopy.keyPlaceholder).foregroundColor(OnbColor.dim))
          .textFieldStyle(.plain)
          .font(OnbFont.mono(13))
          .foregroundStyle(OnbColor.tx)
          .padding(.horizontal, 10)
          .frame(width: 190, height: 32)
          .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(OnbColor.secBorder, lineWidth: 1))
          .onSubmit(commit)
        Button("Save", action: commit).moButton(.secondary, size: .small).disabled(draft.isEmpty)
      }
    }
    .fixedSize()
  }

  private func commit() {
    let v = draft
    draft = ""
    save(v)
  }
}

/// Wiersz w stylu `Onb-*`: tytuł + podpis po lewej, kontrolka po prawej.
struct VoiceRow<T: View>: View {
  let title: String
  let subtitle: String
  var tone: Color = OnbColor.tx2
  var verticalPadding: CGFloat = 12
  @ViewBuilder let trailing: () -> T

  var body: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(OnbFont.ui(16, .semibold)).foregroundStyle(OnbColor.tx)
        Text(subtitle).font(OnbFont.ui(14)).foregroundStyle(tone).lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing()
    }
    .padding(.vertical, verticalPadding)
  }
}

/// Klucz ElevenLabs (pole albo maska).
struct VoiceKeyRow: View {
  let pane: VoiceKeyPane
  let actions: VoiceKeyActions
  var verticalPadding: CGFloat = 12

  var body: some View {
    VoiceRow(title: VoicePaneCopy.keyTitle, subtitle: VoicePaneCopy.keySub(pane),
             tone: pane.invalid != nil || pane.key == .unreadable ? OnbColor.amber : OnbColor.tx2,
             verticalPadding: verticalPadding) {
      VoiceKeyControl(key: pane.key, save: actions.save, remove: actions.remove)
    }
  }
}

/// „Allow superagent to use this key” (domyślnie wyłączony; bez klucza wygaszony).
struct VoiceSuperagentRow: View {
  let pane: VoiceKeyPane
  let actions: VoiceKeyActions
  var verticalPadding: CGFloat = 12

  var body: some View {
    let enabled = pane.key.masked != nil
    VoiceRow(title: VoicePaneCopy.superagentTitle, subtitle: VoicePaneCopy.superagentSub,
             verticalPadding: verticalPadding) {
      OnbToggle(on: pane.key.superagent, enabled: enabled, set: actions.setSuperagent)
    }
    .opacity(enabled ? 1 : 0.55)
  }
}

/// „Test voice” z wynikiem obok.
struct VoiceTestButton: View {
  let test: VoiceTestState
  let run: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Button(VoicePaneCopy.testLabel, action: run).moButton(.secondary, size: .small)
      if let line = VoicePaneCopy.testLine(test) {
        Text(line).font(OnbFont.ui(13)).foregroundStyle(OnbColor.dim).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
