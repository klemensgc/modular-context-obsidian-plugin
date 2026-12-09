// Krok „Connect your agents” w oknie „Get started” (ekran z `ConnectScreen.make`, MOCore). Wygląd listy kroków
// i Ustawień: kolory `HubClassicColor` (`WindowTokens.Classic`), krój `HubClassicFont`, klocki `HubClassicParts`
// (wiersze, komunikat ze znakiem, pudełko polecenia z Copy), przełącznik jak w Ustawieniach, przyciski `MOButtonStyle`.
// Na ekranie instalacji Claude Code zdanie „Stuck? …” i odnośnik „Copy prompt” (prompt do schowka, nic na Macu;
// odnośnik mówi „Copied” przez 2 s, bez okna i dźwięku). Jedno ciche zdanie (`quiet`) pod tym, co doda Connect, albo
// pod komunikatem: czego nie da się dodać, powód porażki drugiego zapisu, z cichym odnośnikiem obok (`quietLink`).
// Bez stanu poza arkuszem „Show changes” (`DiffSheet`). Żaden przycisk nie jest domyślny: „Connect” (zapis hooków),
// „Install Claude Code” (Terminal), „Undo” i przełącznik Codexa uruchamia wyłącznie kliknięcie, bez fokusu klawiatury
// (`getStartedKeys`, decyzja: `GetStartedKeys.takesKeyboardFocus`).
import MOCore
import SwiftUI

/// Widok ekranu (kolory i elementy okna „Get started”).
struct ConnectView: View {
  static let width: CGFloat = 600
  let screen: ConnectScreen
  /// Szerokość kolumny (samodzielne okno 600; w oknie Set Up szerokość ekranu kroku).
  var width: CGFloat = ConnectView.width
  var horizontalPadding: CGFloat = 40
  let perform: (ConnectEvent) -> Void
  let copy: (String) -> Void
  /// W oknie Set Up: bez napisu „modularOS”, tytuł 24 pt, odstęp górny 40, a przyciski, zdanie pod nimi
  /// i odnośniki przypięte na dole pod przewijaną treścią — jak stopka `HubScreenView`.
  var embedded = false
  @State private var showDiff = false
  /// Polecenie schowane pod „Show command” rozwinięte (uprząż kadrów ustawia od razu).
  @State var commandShown = false
  /// „Copy prompt” właśnie skopiował (odnośnik mówi „Copied”); uprząż kadrów ustawia od razu.
  @State var promptCopied = false

  var body: some View {
    Group {
      if embedded {
        VStack(alignment: .leading, spacing: 0) {
          ScrollView(.vertical, showsIndicators: false) {
            content.padding(.horizontal, horizontalPadding).padding(.top, 40).padding(.bottom, 12)
              .frame(width: width, alignment: .leading)
          }
          footer.padding(.horizontal, horizontalPadding).padding(.top, 8).padding(.bottom, 24)
            .frame(width: width, alignment: .leading)
        }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          content
          footer.padding(.top, 22)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 44)
        .padding(.bottom, 32)
        .frame(width: width, alignment: .leading)
      }
    }
    .background(HubClassicColor.bg)
    .sheet(isPresented: $showDiff) { DiffSheet(diff: screen.diff ?? "", close: { showDiff = false }) }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !embedded {
        Text("modularOS").font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.dim)
          .padding(.bottom, 14)
      }
      Text(screen.title).font(HubClassicFont.ui(embedded ? 24 : 26, .semibold)).foregroundStyle(HubClassicColor.tx)
        .tracking(embedded ? -0.3 : 0)
        .fixedSize(horizontal: false, vertical: true)
      Text(screen.lead).font(HubClassicFont.ui(15)).foregroundStyle(HubClassicColor.tx2).lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 8)
      // Na ekranie zapisu trzy rzeczy, które doda Connect, stoją nad wierszami stanu (widoczne bez przewijania).
      if !screen.tips.isEmpty, !screen.rows.isEmpty { tips.padding(.top, embedded ? 16 : 22) }
      if !screen.rows.isEmpty || screen.codex != nil { rows.padding(.top, embedded ? 16 : 22) }
      if !screen.tips.isEmpty, screen.rows.isEmpty { tips.padding(.top, 18) }
      if let m = screen.message {
        HooksMessage(message: m, perform: { _ in }, size: 13).padding(.top, 16)
      }
      // Na ekranie wierszy ciche zdanie stoi pod rzeczami (w `tips`); na pozostałych ekranach tutaj.
      if let q = screen.quiet, screen.rows.isEmpty || screen.tips.isEmpty { quietLine(q).padding(.top, 14) }
      if let c = screen.command {
        if screen.commandHidden && !commandShown {
          Button { commandShown = true } label: { Text(ConnectCopy.showCommand) }
            .moButton(.quiet, size: .small)
            .getStartedKeys(.view)
            .padding(.top, 12)
        } else {
          HooksCommandBox(command: c, perform: { a in if case let .copy(t) = a { copy(t) } }).padding(.top, 14)
        }
      }
      if let p = screen.helpPrompt { helpPrompt(p).padding(.top, 14) }
      if !embedded, let n = screen.note { note(n).padding(.top, 16) }
    }
  }

  /// „Stuck? …” i odnośnik „Copy prompt”: tekst promptu do schowka, nic na Macu się nie zmienia.
  private func helpPrompt(_ p: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(ConnectCopy.promptHelp).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
      Button {
        copy(p)
        promptCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + AgentCopy.copiedSeconds) { promptCopied = false }
      } label: { Text(promptCopied ? AgentCopy.copied : ConnectCopy.copyPrompt) }
        .moButton(.quiet, size: .small)
        .getStartedKeys(.view)
    }
  }

  /// Ciche zdanie i odnośnik obok (np. „Try again”); bez ramki i bez czerwieni: główny przycisk zostaje drogą dalej.
  private func quietLine(_ q: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(q).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
      if let l = screen.quietLink { link(l).fixedSize() }
      Spacer(minLength: 0)
    }
  }

  private func note(_ n: String) -> some View {
    Text(n).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim).lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 0) {
      if embedded {
        // Notatka (podgląd zmian, kopia, cofnięcie) stoi nad przyciskami w przypiętej stopce: przewijana treść
        // nie chowa jej pod rzędem przycisków.
        if let n = screen.note { note(n).padding(.bottom, 12) }
        // Odnośniki w wierszu przycisków, gdy się mieszczą; inaczej w linii pod nimi (bez wyjścia za krawędź).
        ViewThatFits(in: .horizontal) {
          buttons
          VStack(alignment: .leading, spacing: 10) {
            buttonsOnly
            HStack(spacing: 18) { ForEach(screen.links) { l in link(l) }; Spacer(minLength: 0) }
          }
        }
      } else {
        buttons
      }
      if let s = screen.small {
        Text(s).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim).lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 10)
      }
      if !embedded, !screen.links.isEmpty { links.padding(.top, 14) }
    }
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(Array(screen.rows.enumerated()), id: \.element.id) { i, r in
        HubClassicLine()
        OnbRowView(row: r, perform: { _ in })
        if i == 0, let c = screen.codex {
          HubClassicLine()
          HStack(spacing: 12) {
            OnbRowView(row: c, perform: { _ in })
            HubClassicSwitch(on: screen.codexOn, enabled: screen.codexEnabled, press: .connect(.toggleCodex(!screen.codexOn))) {
              perform(.toggleCodex(!screen.codexOn))
            }
              .accessibilityLabel("Connect Codex")
          }
        }
      }
      HubClassicLine()
    }
  }

  private var tips: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(screen.tips, id: \.title) { t in
        VStack(alignment: .leading, spacing: 1) {
          Text(t.title).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
          Text(t.text).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if let q = screen.quiet, !screen.rows.isEmpty { quietLine(q) }
    }
  }

  private var buttonsOnly: some View { buttonRow(links: false) }
  private var buttons: some View { buttonRow(links: embedded) }

  private func buttonRow(links: Bool) -> some View {
    HStack(spacing: 12) {
      if let p = screen.primary {
        Button { perform(p.event) } label: { Text(p.label) }
          .moButton(.primary, arrow: embedded ? p.event == .continueSetup : nil)
          .disabled(!p.enabled)
          .getStartedKeys(.connect(p.event))
      }
      if let s = screen.secondary {
        Button { perform(s.event) } label: { Text(s.label) }
          .moButton(.secondary)
          .disabled(!s.enabled)
          .fullOutline()
          .getStartedKeys(.connect(s.event))
      }
      Spacer(minLength: 0)
      // W oknie Set Up odnośniki stoją w wierszu przycisków, po prawej — jak stopka `HubScreenView`.
      if links { ForEach(screen.links) { l in link(l) } }
    }
  }

  private func link(_ l: ConnectLink) -> some View {
    Button {
      if l.showsDiff { showDiff = true } else if let e = l.event { perform(e) }
    } label: { Text(l.label) }
      .moButton(.quiet, size: .small)
      .getStartedKeys(Self.press(l))
  }

  /// „Show changes” tylko pokazuje arkusz; reszta odnośników to zdarzenia automatu.
  static func press(_ l: ConnectLink) -> GetStartedPress { l.showsDiff ? .view : l.event.map { .connect($0) } ?? .view }

  private var links: some View {
    HStack(spacing: 18) {
      ForEach(screen.links) { l in link(l) }
      Spacer(minLength: 0)
    }
  }
}
