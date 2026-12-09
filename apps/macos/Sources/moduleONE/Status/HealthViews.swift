// Okno „modularOS Health” w wyglądzie okien klasycznych (Ustawienia, Get started, Repair modularOS): krój systemowy,
// kolory z `WindowTokens.Classic`, wiersze `ClassicRow` ze znakiem stanu, przyciski `moButton`, bez legendy klawiszy
// i bez paska akcentu. Od góry: karta hooków (gdy otwarta; podgląd zmian w pudełku przed zapisem), werdykt z „Checked
// HH:mm” i „Refresh”, „Is it working”, „Your setup” (z „Change”), zwijane „Details for support” (te same grupy
// i naprawy co dotąd oraz pudełko z tekstem dla wsparcia i „Copy”) i pasek dolny (pełne sprawdzenie, „Report”,
// restart usługi, gdy nie działa). Model strony (`HealthClassic`) składa każdy przycisk z jego akcją; widok tylko
// rysuje i na klik woła `HealthClassic.press`. Przycisk, który coś na Macu zmienia albo uruchamia, nie ma skrótu,
// roli domyślnej ani fokusu klawiatury: rusza go wyłącznie kliknięcie. Widoki bez stanu poza rozwinięciem szczegółów.
import AppKit
import MOCore
import SwiftUI

// MARK: - model strony

/// Akcja przycisku okna Health.
enum HealthAction: Hashable {
  /// Naprawa z wiersza (id wiersza i naprawa).
  case fix(row: String, StatusFix)
  /// „Change”: sekcja Ustawień.
  case change(SettingsSection)
  case refresh
  case deepCheck
  /// „Report”: menu pod przyciskiem (każda pozycja menu to osobne kliknięcie).
  case report
  case restartService
  /// Karta hooków: zapis po podglądzie (z wartością `--expect` podglądu), nowy podgląd, zamknięcie.
  case hooksWrite
  case hooksPreview
  case hooksClose
  /// „Copy” przy szczegółach dla wsparcia: tekst z pudełka do schowka.
  case copy(String)
}

enum HealthRole: Equatable { case primary, secondary, quiet }

/// Przycisk okna Health.
struct HealthButton: Equatable, Identifiable {
  var label: String
  var action: HealthAction
  var role: HealthRole = .secondary
  var enabled = true
  var help: String?

  var id: String { label + "|" + String(describing: action) }

  /// Zmienia coś na Macu albo coś uruchamia: tylko świadome kliknięcie (bez skrótu, roli domyślnej i fokusu klawiatury).
  var changesMac: Bool { HealthClassic.changesMac(action) }
}

/// Wiersz strony: znak, nazwa, zdanie, przyciski.
struct HealthLineVM: Equatable, Identifiable {
  var id: String
  var mark: ClassicMark?
  var title: String
  var lines: [ClassicLine]
  var buttons: [HealthButton] = []
  var stateLabel: String?
}

/// Grupa „Details for support”.
struct HealthGroupVM: Equatable, Identifiable {
  var id: String
  var title: String
  var rows: [HealthLineVM]
}

/// Karta hooków: tytuł, zdania, podgląd zmian (pudełko) i przyciski.
struct HealthHooksVM: Equatable {
  var title: String
  var lines: [ClassicLine]
  /// Podgląd zmian w plikach ustawień (pismo maszynowe tylko w pudełku); nil = bez pudełka.
  var diff: String?
  var buttons: [HealthButton]
  var close: HealthButton
}

/// Cała strona okna.
struct HealthPageVM: Equatable {
  var verdict: HealthVerdict
  var mark: ClassicMark
  var checked: String?
  var refresh: HealthButton
  var health: [HealthLineVM]
  var setup: [HealthLineVM]
  var details: [HealthGroupVM]
  /// Tekst pudełka „Details for support” (te same wiersze, po redakcji: bez katalogu domowego i nazwy konta).
  var supportText: String
  var footer: [HealthButton]
  /// Po prawej w pasku dolnym: restart usługi, gdy nie działa.
  var footerTrailing: [HealthButton]
}

/// Grupa szczegółów (wejście do `HealthClassic.make`).
struct HealthDetail: Identifiable {
  var id: String
  var title: String
  var rows: [StatusRow]
}

enum HealthClassic {
  /// Klik w przycisk (ta sama funkcja, którą woła każdy przycisk widoku). Nieaktywny: nic.
  static func press(_ b: HealthButton, perform: (HealthAction) -> Void) {
    guard b.enabled else { return }
    perform(b.action)
  }

  /// Fokus klawiatury tylko dla przycisków, które niczego na Macu nie zmieniają ani nie uruchamiają.
  static func takesKeyboardFocus(_ b: HealthButton) -> Bool { !b.changesMac }

  /// Akcje, które coś zmieniają albo uruchamiają (usługa, sterownik, aktualizacja, model mowy, ustawienie widżetu,
  /// zapis hooków, pełne sprawdzenie z wywołaniem modelu, kalibracja i połączenie z urządzeniem).
  static func changesMac(_ a: HealthAction) -> Bool {
    switch a {
    case .restartService, .hooksWrite, .deepCheck: return true
    case let .fix(_, f): return changesMac(f)
    case .change, .refresh, .report, .hooksPreview, .hooksClose, .copy: return false
    }
  }

  static func changesMac(_ f: StatusFix) -> Bool {
    switch f {
    case .retryDaemon, .installDriver, .installUpdate, .downloadSpeechModel, .enableWidget, .calibrate, .retryTransport,
         .retryDirect, .confirmImage:
      return true
    case .updateHooks, .installHooks, .recheckHooks, .openPrivacySettings, .openLoginItems, .openInputMonitoring,
         .copyClaudeInstall, .openSetup:
      return false
    }
  }

  static func mark(_ l: StatusLevel) -> ClassicMark {
    switch l {
    case .ok: return .done
    case .warn: return .attention
    case .fail: return .error
    case .info: return .off
    }
  }

  static func tone(_ l: StatusLevel) -> ClassicLine.Tone {
    switch l {
    case .warn: return .amber
    case .fail: return .red
    case .ok, .info: return .muted
    }
  }

  /// Wiersz z `StatusRow`: naprawa jako przycisk, gdy ma tytuł (nil = akcja niedostępna w tej kopii).
  static func line(_ r: StatusRow, fixTitle: String?) -> HealthLineVM {
    var buttons: [HealthButton] = []
    if let f = r.fix, let t = fixTitle { buttons.append(HealthButton(label: t, action: .fix(row: r.id, f))) }
    return HealthLineVM(id: r.id, mark: mark(r.level), title: r.label,
                        lines: r.detail.isEmpty ? [] : [ClassicLine(r.detail, tone(r.level))], buttons: buttons,
                        stateLabel: r.level.rawValue)
  }

  /// Tekst dla wsparcia: wiersze szczegółów po redakcji, jeden w linii.
  static func supportText(_ details: [HealthDetail], redaction: Redaction) -> String {
    details.flatMap { g in
      g.rows.map { r -> String in
        var s = "[\(r.group.rawValue)] \(r.level.rawValue.uppercased()) \(redaction.line(r.label))"
        if !r.detail.isEmpty { s += " — " + redaction.text(r.detail).replacingOccurrences(of: "\n", with: " ") }
        return s
      }
    }.joined(separator: "\n")
  }

  static func make(verdict: HealthVerdict, checked: String?, refreshing: Bool, health: [StatusRow],
                   setup: [HealthSetupLine], details: [HealthDetail], healthFix: (StatusRow) -> String?,
                   detailFix: (StatusRow) -> String?, deepRunning: Bool, canRestart: Bool,
                   redaction: Redaction) -> HealthPageVM {
    let service = health.first { $0.id == "health.service" }
    var trailing: [HealthButton] = []
    // Tylko gdy usługa nie działa (przy działającej dublowałby „Restart” z wiersza).
    if service?.level != .ok {
      trailing.append(HealthButton(label: HealthSummary.restartService, action: .restartService, enabled: canRestart))
    }
    return HealthPageVM(
      verdict: verdict, mark: mark(verdict.level), checked: checked,
      refresh: HealthButton(label: HealthSummary.refresh, action: .refresh, enabled: !refreshing),
      health: health.map { line($0, fixTitle: healthFix($0)) },
      setup: setup.map { l in
        HealthLineVM(id: l.id, mark: nil, title: l.title, lines: [ClassicLine(l.text, .muted)],
                     buttons: l.change.map { [HealthButton(label: HealthCopy.change, action: .change($0), role: .quiet)] } ?? [])
      },
      details: details.map { d in HealthGroupVM(id: d.id, title: d.title, rows: d.rows.map { line($0, fixTitle: detailFix($0)) }) },
      supportText: supportText(details, redaction: redaction),
      footer: [HealthButton(label: HealthSummary.deepCheck, action: .deepCheck, enabled: !deepRunning,
                            help: HealthSummary.deepCheckHint),
               HealthButton(label: HealthSummary.report + " ▾", action: .report)],
      footerTrailing: trailing)
  }

  /// Karta hooków w danej fazie. Zapis jest tylko w fazie podglądu (po pokazaniu zmian), jako osobny przycisk.
  static func hooks(_ card: HooksCard) -> HealthHooksVM {
    let update = card.mode == .update
    let title = update ? L10n.t("status.card.updateTitle", "Update hooks") : L10n.t("status.card.installTitle", "Install hooks")
    let close = HealthButton(label: L10n.t("status.card.close", "Close"), action: .hooksClose, role: .quiet)
    switch card.phase {
    case .idle, .previewing:
      return HealthHooksVM(title: title, lines: [ClassicLine(L10n.t("status.card.previewing", "Preparing a preview of the changes…"))],
                           diff: nil, buttons: [], close: close)
    case let .preview(summary, diff, _):
      return HealthHooksVM(
        title: title, lines: [ClassicLine(summary, .text)], diff: diff.isEmpty ? nil : diff,
        buttons: [HealthButton(label: update ? L10n.t("status.card.update", "Update") : L10n.t("status.card.install", "Install"),
                               action: .hooksWrite, role: .primary),
                  HealthButton(label: L10n.t("status.card.refreshPreview", "Refresh preview"), action: .hooksPreview)],
        close: close)
    case .writing:
      return HealthHooksVM(title: title, lines: [ClassicLine(L10n.t("status.card.writing", "Saving…"))], diff: nil, buttons: [],
                           close: close)
    case let .done(summary):
      return HealthHooksVM(
        title: title,
        lines: [ClassicLine(summary, .text),
                ClassicLine(L10n.t("status.card.restartSessions", "Restart open Claude Code sessions so they pick up the new hooks."))],
        diff: nil, buttons: [], close: close)
    case let .failed(message):
      return HealthHooksVM(title: title, lines: [ClassicLine(message, .red)], diff: nil,
                           buttons: [HealthButton(label: L10n.t("status.card.retry", "Try again"), action: .hooksPreview)],
                           close: close)
    }
  }

  /// Wszystkie przyciski strony i karty (testy).
  static func allButtons(_ p: HealthPageVM, hooks: HealthHooksVM? = nil) -> [HealthButton] {
    var out = [p.refresh]
    out += (p.health + p.setup + p.details.flatMap(\.rows)).flatMap(\.buttons)
    out += p.footer + p.footerTrailing
    if let h = hooks { out += h.buttons + [h.close] }
    return out
  }
}

/// Teksty okna, których nie ma w `HealthSummary`.
enum HealthCopy {
  static let change = "Change"
  static let copy = "Copy"
  static let supportLead = "Copy this text when someone helps you with modularOS."
}

// MARK: - widoki

/// Przycisk okna: `moButton` w roli z modelu. Przycisk, który coś zmienia albo uruchamia, nie bierze fokusu klawiatury
/// (Tab do niego nie prowadzi, więc spacja go nie naciśnie); czytnik ekranu naciska go jak zwykły przycisk.
struct HealthButtonView: View {
  let button: HealthButton
  let perform: (HealthAction) -> Void

  private var role: MOButtonRole {
    switch button.role {
    case .primary: return .primary
    case .secondary: return .secondary
    case .quiet: return .quiet
    }
  }

  var body: some View {
    Button { HealthClassic.press(button, perform: perform) } label: { Text(verbatim: button.label) }
      .moButton(role, size: .small, arrow: false)
      .fixedSize()
      .fullOutline(button.role == .secondary)
      .disabled(!button.enabled)
      .focusable(HealthClassic.takesKeyboardFocus(button))
      .help(button.help ?? "")
      .accessibilityLabel(button.label)
  }
}

struct HealthButtonsView: View {
  let buttons: [HealthButton]
  let perform: (HealthAction) -> Void

  var body: some View {
    HStack(spacing: 10) {
      ForEach(buttons) { b in HealthButtonView(button: b, perform: perform) }
    }
  }
}

/// Wiersze z linią między nimi.
struct HealthLinesView: View {
  let rows: [HealthLineVM]
  let perform: (HealthAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
        if i > 0 { ClassicDivider() }
        ClassicRow(mark: r.mark, title: r.title, lines: r.lines, stateLabel: r.stateLabel) {
          if !r.buttons.isEmpty { HealthButtonsView(buttons: r.buttons, perform: perform) }
        }
      }
    }
  }
}

/// Nagłówek sekcji jak w Ustawieniach (13 półgruby, przygaszony).
struct HealthSectionTitle: View {
  let text: String
  var body: some View {
    Text(verbatim: text).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.muted)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
  }
}

/// Ramka karty hooków (obrys linii okna, bez paska akcentu).
struct HealthHooksCardView: View {
  let card: HealthHooksVM
  let perform: (HealthAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 10) {
        Text(verbatim: card.title).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        HealthButtonView(button: card.close, perform: perform)
      }
      ClassicLines(lines: card.lines, font: ClassicUI.body())
      // Cały podgląd, zawijany (strona przewija się w całości; nic nie jest ucięte).
      if let diff = card.diff { ClassicCommandBox(text: diff) }
      if !card.buttons.isEmpty { HealthButtonsView(buttons: card.buttons, perform: perform).padding(.top, 2) }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ClassicUI.line, lineWidth: 1))
  }
}

/// Cała strona okna (bez okna i modelu usług). Ten sam widok rysuje okno (`StatusWindow`) i uprząż kadrów.
struct HealthPage: View {
  let page: HealthPageVM
  var hooks: HealthHooksVM?
  let perform: (HealthAction) -> Void
  /// „Details for support” rozwinięte od razu (uprząż kadrów).
  var detailsOpen = false
  @State private var open: Bool?

  private var isOpen: Bool { open ?? detailsOpen }

  var body: some View {
    VStack(spacing: 0) {
      ClassicDivider()
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          if let hooks { HealthHooksCardView(card: hooks, perform: perform).padding(.bottom, 18) }
          verdict
          HealthSectionTitle(text: HealthSummary.isItWorking).padding(.top, 20).padding(.bottom, 2)
          HealthLinesView(rows: page.health, perform: perform)
          HealthSectionTitle(text: HealthSummary.yourSetup).padding(.top, 20).padding(.bottom, 2)
          HealthLinesView(rows: page.setup, perform: perform)
          details.padding(.top, 18)
        }
        .padding(.top, WindowTokens.Classic.pageTop)
        .padding(.horizontal, WindowTokens.Classic.pageSide)
        .padding(.bottom, WindowTokens.Classic.pageTop)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      ClassicDivider()
      HStack(spacing: 10) {
        HealthButtonsView(buttons: page.footer, perform: perform)
        Spacer(minLength: 8)
        HealthButtonsView(buttons: page.footerTrailing, perform: perform)
      }
      .padding(.horizontal, WindowTokens.Classic.pageSide)
      .padding(.vertical, 10)
    }
    .frame(minWidth: StatusWindowSize.width, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    .background(ClassicUI.fill)
    .environment(\.surfaceKeyHints, false)
  }

  private var verdict: some View {
    HStack(alignment: .center, spacing: 10) {
      ClassicMarkView(mark: page.mark)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: page.verdict.text).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
        if let c = page.checked { Text(verbatim: c).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HealthButtonView(button: page.refresh, perform: perform)
    }
  }

  @ViewBuilder private var details: some View {
    VStack(alignment: .leading, spacing: 8) {
      ClassicDetailsToggle(open: isOpen, showLabel: HealthSummary.details, hideLabel: HealthSummary.details) {
        withAnimation(.easeOut(duration: 0.15)) { open = !isOpen }
      }
      if isOpen {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(page.details) { g in
            HealthSectionTitle(text: g.title).padding(.top, 12).padding(.bottom, 2)
            HealthLinesView(rows: g.rows, perform: perform)
          }
          if !page.supportText.isEmpty {
            Text(verbatim: HealthCopy.supportLead).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.top, 16).padding(.bottom, 6)
            ClassicCommandBox(text: page.supportText, copyLabel: HealthCopy.copy) { perform(.copy($0)) }
          }
        }
      }
    }
  }
}

/// Wymiary okna (szerokość stała jak w innych oknach klasycznych, wysokość zmienna).
enum StatusWindowSize {
  static let width: CGFloat = WindowTokens.Classic.size.width
  static let height: CGFloat = 640
  static let minHeight: CGFloat = 460
}
