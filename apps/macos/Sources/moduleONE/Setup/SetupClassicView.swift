// Okno „Repair modularOS” w nowym wyglądzie: pasek boczny stron jak w Ustawieniach (This Mac, Your vault, Installed
// by modularOS, a przy budowie ze źródeł także What modularOS may do), tytuł strony 18 pt i jej treść w przewijanym
// obszarze; arkusz vaulta stoi na miejscu strony. Krój systemowy,
// kolory z `WindowTokens.Classic`, przyciski `moButton`, bez legendy klawiszy i bez fokusu wiersza: każda akcja to
// przycisk. Przycisk zmieniający Maca nie ma skrótu, roli domyślnej ani fokusu klawiatury (Enter, spacja i Tab go nie
// uruchamiają); klik idzie przez `SetupClassic.press`. Widok bez własnego stanu poza rozwinięciem „Show details”.
import MOCore
import SwiftUI

struct SetupClassicView: View {
  let state: SetupViewState
  let perform: (SetupAction) -> Void
  /// „Show details” rozwinięte od razu (uprząż kadrów).
  var detailsOpen = false
  /// Gotowa aplikacja z obrazu .dmg (bez osobnej strony zgód); uprząż kadrów i testy podają tryb wprost.
  var readyApp = ReadyAppWiring.mode == .readyApp

  var body: some View {
    VStack(spacing: 0) {
      ClassicDivider()
      HStack(spacing: 0) {
        if !state.noEngine {
          sidebar
          Rectangle().fill(ClassicUI.line).frame(width: 1)
        }
        ScrollView(.vertical) {
          page
            .padding(.top, WindowTokens.Classic.pageTop)
            .padding(.horizontal, WindowTokens.Classic.pageSide)
            .padding(.bottom, WindowTokens.Classic.pageTop)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .frame(minWidth: WindowTokens.Classic.size.width, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    .background(ClassicUI.fill)
    .environment(\.surfaceKeyHints, false)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(SetupPage.sidebar(readyApp: readyApp), id: \.self) { p in
        let on = p == SetupClassic.selected(state, readyApp: readyApp)
        Button { SetupClassic.select(p, perform: perform) } label: {
          HStack(spacing: 0) {
            Text(verbatim: p.title).font(ClassicUI.body(on ? .semibold : .regular))
              .foregroundStyle(on ? ClassicUI.text : ClassicUI.sideText)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
          }
          .padding(.vertical, 7).padding(.horizontal, 10)
          .background(RoundedRectangle(cornerRadius: WindowTokens.Classic.sideRadius, style: .continuous)
            .fill(on ? ClassicUI.sideOn : Color.clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.title)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 10).padding(.horizontal, 8)
    .frame(width: WindowTokens.Classic.sidebarWidth)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(ClassicUI.side)
  }

  @ViewBuilder private var page: some View {
    if state.noEngine {
      SetupClassicNoEngine(perform: perform)
    } else if let v = state.vaultSheet {
      SetupClassicVaultSheetView(sheet: SetupClassicVaultSheetModel.make(v), perform: perform)
    } else {
      switch SetupClassic.selected(state, readyApp: readyApp) {
      case .mac:
        SetupClassicMacView(page: SetupClassicMacModel.make(state.mac), perform: perform, detailsOpen: detailsOpen)
      case .permissions:
        SetupClassicConsentsPage(consents: SetupClassicDataModel.make(state.permissions), perform: perform)
      case .vault:
        SetupClassicVaultView(page: SetupClassicVaultModel.make(state, readyApp: readyApp), perform: perform)
      case .installed:
        SetupClassicInstalledView(page: SetupClassicInstalledModel.make(state.installed), perform: perform)
      }
    }
  }
}

/// Przycisk okna: `moButton` w roli z modelu. Przycisk zmieniający Maca nie bierze fokusu klawiatury (Tab do niego nie
/// prowadzi, więc spacja go nie uruchomi; decyzja: `SetupClassic.takesKeyboardFocus`); czytnik ekranu naciska go jak
/// zwykły przycisk. Jedyne miejsce w oknie, gdzie powstaje przycisk akcji.
struct SetupClassicButtonView: View {
  let button: SetupClassicButton
  let perform: (SetupAction) -> Void

  private var role: MOButtonRole {
    switch button.role {
    case .primary: return .primary
    case .secondary: return .secondary
    case .quiet: return .quiet
    }
  }

  var body: some View {
    Button { SetupClassic.press(button, perform: perform) } label: { Text(verbatim: button.label) }
      .moButton(role, size: .small, arrow: false)
      .fixedSize()
      .fullOutline(button.role == .secondary)
      .disabled(!button.enabled)
      .focusable(SetupClassic.takesKeyboardFocus(button))
      .accessibilityLabel(button.label)
  }
}

/// Rząd przycisków.
struct SetupClassicButtons: View {
  let buttons: [SetupClassicButton]
  let perform: (SetupAction) -> Void

  var body: some View {
    HStack(spacing: 10) {
      ForEach(buttons) { b in SetupClassicButtonView(button: b, perform: perform) }
    }
  }
}

/// Zdanie o prośbie agenta (`AgentShowRequest.sentence`) dla bieżącej strony okna; nil = okno otwarte przez osobę.
private struct SetupAgentShownKey: EnvironmentKey {
  static let defaultValue: String? = nil
}

extension EnvironmentValues {
  var setupAgentShown: String? {
    get { self[SetupAgentShownKey.self] }
    set { self[SetupAgentShownKey.self] = newValue }
  }
}

/// Tytuł strony i zdania pod nim. Strona otwarta na prośbę agenta ma pod tytułem zdanie o wołającym (jak Ustawienia).
struct SetupClassicHeader: View {
  let title: String
  var lead: [ClassicLine] = []
  /// Arkusz na miejscu strony nie powtarza zdania o prośbie.
  var showsAgentLine = true
  @Environment(\.setupAgentShown) private var agentShown

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      if showsAgentLine, let line = agentShown {
        Text(verbatim: line).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !lead.isEmpty { ClassicLines(lines: lead, font: ClassicUI.body()) }
    }
  }
}

/// Kopia bez silnika: zdanie i polecenie instalacji w pudełku z „Copy”.
struct SetupClassicNoEngine: View {
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SetupClassicHeader(title: SetupCopy.Classic.noEngineTitle, lead: [ClassicLine(SetupCopy.noEngine, .muted)])
      ClassicCommandBox(text: SetupCopy.updateLine) { perform(.copy($0)) }
    }
  }
}
