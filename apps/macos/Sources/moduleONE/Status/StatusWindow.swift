// Okno „modularOS Health”: zwykłe okno macOS jak Ustawienia i Repair modularOS (`SettingsPanelWindow.classic`: pasek
// tytułu z czerwonym zamknięciem, stała szerokość 760 pt, wysokość zmienna, treść przewija się w środku) na ekranie
// głównym (`WindowRegistry`, rodzaj `.status`). Treść rysuje `HealthPage` z modelu `HealthClassic.make` (te same
// wiersze i sprawdzenia `StatusModel`). Akcje przycisków idą przez `StatusView.run` do tych samych metod modelu co
// dotąd: karta hooków pokazuje podgląd zmian i zapisuje dopiero po kliknięciu „Update” / „Install” (`writeHooks`,
// wartość `--expect` z podglądu), „Report” otwiera menu (Copy Report, Save Report…, Email Support gdy
// `AppConfig.supportEmail`, Show Logs), z którego każda pozycja to osobne kliknięcie. Okno nie ma trasy klawiszy ani
// przycisku domyślnego: Enter i spacja niczego nie uruchamiają, ⌘W i czerwony przycisk zamykają. Pierwszy klik
// w nieaktywne okno tylko je aktywuje. Tylko wątek główny.
import AppKit
import MOCore
import SwiftUI

final class StatusWindow: NSObject, NSWindowDelegate {
  private static var current: StatusWindow?
  /// Nazwa autozapisu ramki okna klasycznego (ramka dawnego okna, `moduleONE.status`, zostaje nieużywana).
  static let autosave = "moduleONE.status.classic"
  let window: SettingsPanelWindow

  /// Pokazuje (albo przywołuje) okno Health Check i zaczyna odświeżanie.
  static func show() {
    let w = current ?? StatusWindow()
    current = w
    StatusModel.shared.isVisible = { [weak w] in
      guard let win = w?.window else { return false }
      return win.isVisible && win.occlusionState.contains(.visible)
    }
    StatusModel.shared.start()
    WindowRegistry.shared.show(w.window, kind: .status)
  }

  /// Okno bez treści (to samo dla aplikacji i testów).
  static func makeWindow() -> SettingsPanelWindow {
    let w = SettingsPanelWindow.classic(size: NSSize(width: StatusWindowSize.width, height: StatusWindowSize.height),
                                        title: HealthSummary.title, minHeight: StatusWindowSize.minHeight)
    w.setFrameAutosaveName(autosave)
    let restored = w.setFrameUsingName(autosave)
    if !restored || !SettingsWindow.onScreen(w.frame, screens: NSScreen.screens.map(\.visibleFrame)) { w.center() }
    return w
  }

  private override init() {
    window = StatusWindow.makeWindow()
    super.init()
    window.delegate = self
    window.contentView = StatusHost(rootView: AnyView(StatusView(model: .shared, window: { [weak self] in self?.window })))
  }

  func windowWillClose(_ notification: Notification) {
    StatusModel.shared.stop()
    StatusModel.shared.closeHooksCard()
    if StatusWindow.current === self { StatusWindow.current = nil }
  }
}

/// Gospodarz widoku okna: pierwszy klik w nieaktywne okno tylko je aktywuje (nie trafia w przycisk).
final class StatusHost: NSHostingView<AnyView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

// MARK: - widok

private struct StatusView: View {
  let model: StatusModel
  let window: () -> NSWindow?

  var body: some View {
    HealthPage(page: StatusView.page(model), hooks: model.hooksCard.map(HealthClassic.hooks),
               perform: { StatusView.run($0, model: model, window: window()) })
  }

  static func page(_ model: StatusModel) -> HealthPageVM {
    HealthClassic.make(
      verdict: model.verdict, checked: model.checkedAt.map { HealthSummary.checked(clock($0)) },
      refreshing: model.refreshing, health: model.healthRows, setup: model.setup,
      details: StatusGroup.details.compactMap { g in
        let rows = model.rows.filter { $0.group == g }
        return rows.isEmpty ? nil : HealthDetail(id: g.rawValue, title: title(g), rows: rows)
      },
      healthFix: { RowView.healthFix($0, canPerform: model.canPerform) },
      detailFix: { RowView.detailFix($0, canPerform: model.canPerform) },
      deepRunning: model.deepRunning, canRestart: model.canPerform(.retryDaemon),
      redaction: Redaction(home: NSHomeDirectory(), userName: NSUserName(), ownerName: model.ownerNameForRedaction))
  }

  /// Akcja przycisku: te same metody modelu co dotąd.
  static func run(_ a: HealthAction, model: StatusModel, window: NSWindow?) {
    switch a {
    case let .fix(row, f): model.perform(f, row: row)
    case let .change(s): SettingsWindow.show(section: s)
    case .refresh: model.refresh(probe: true)
    case .deepCheck: model.deepProbe()
    case .report: ReportMenu.shared.pop(model: model, window: window)
    case .restartService: model.perform(.retryDaemon, row: "daemon.state")
    case .hooksWrite: model.writeHooks()
    case .hooksPreview: model.previewHooks()
    case .hooksClose: model.closeHooksCard()
    case let .copy(text):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
  }

  static func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: d)
  }

  static func title(_ g: StatusGroup) -> String {
    switch g {
    case .health: return HealthSummary.isItWorking
    case .app: return L10n.t("status.group.app", "App")
    case .daemon: return L10n.t("status.group.daemon", "Agents service")
    case .hooks: return L10n.t("status.group.hooks", "Hooks")
    case .claude: return L10n.t("status.group.claude", "Claude Code")
    case .permissions: return L10n.t("status.group.permissions", "Permissions")
    case .module: return L10n.t("status.group.module", "moduleONE device")
    case .settings: return L10n.t("status.group.settings", "Settings")
    case .routines: return L10n.t("status.group.routines", "Routines")
    }
  }
}

/// „Report”: menu AppKit pod kursorem (Copy Report, Save Report…, Email Support, Show Logs); każda pozycja to osobne
/// kliknięcie, samo otwarcie menu niczego nie kopiuje ani nie wysyła.
private final class ReportMenu: NSObject {
  static let shared = ReportMenu()
  private var model: StatusModel?
  private weak var window: NSWindow?

  func pop(model: StatusModel, window: NSWindow?) {
    self.model = model
    self.window = window
    let m = NSMenu()
    func add(_ t: String, _ s: Selector) {
      let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
      i.target = self
      m.addItem(i)
    }
    add(L10n.t("status.action.copyReport", "Copy Report"), #selector(copyReport))
    add(L10n.t("status.action.saveReport", "Save Report…"), #selector(saveReport))
    if AppConfig.supportEmail != nil { add(L10n.t("status.action.mail", "Email Support"), #selector(mail)) }
    add(L10n.t("status.action.logs", "Show Logs"), #selector(logs))
    guard let view = window?.contentView, let e = NSApp.currentEvent else { return }
    m.popUp(positioning: nil, at: view.convert(e.locationInWindow, from: nil), in: view)
  }

  @objc private func copyReport() { if let m = model { ReportExporter.copy(m) } }
  @objc private func saveReport() { if let m = model { ReportExporter.save(m, from: window) } }
  @objc private func mail() { if let m = model { ReportExporter.mailSupport(m) } }
  @objc private func logs() { ReportExporter.showLogs() }
}

/// Tytuły napraw: „Is it working” (`healthTitle`) i „Details for support” (`title`, przez `L10n`). Przycisk, który
/// otwiera okno Repair, nosi jego dzisiejszą nazwę (`SetupCopy.Classic.openRepair`).
enum RowView {
  /// Przycisk przy wierszu „Is it working” (nil = bez przycisku, gdy ta kopia nie umie wykonać naprawy). Tę samą funkcję
  /// woła okno i test, więc test sprawdza prawdziwą drogę od wiersza do etykiety.
  static func healthFix(_ r: StatusRow, canPerform: (StatusFix) -> Bool) -> String? {
    r.fix.flatMap { canPerform($0) ? healthTitle($0, row: r.id) : nil }
  }

  /// Przycisk przy wierszu „Details for support”.
  static func detailFix(_ r: StatusRow, canPerform: (StatusFix) -> Bool) -> String? {
    r.fix.flatMap { canPerform($0) ? title($0) : nil }
  }

  static func healthTitle(_ f: StatusFix, row: String) -> String { HealthSummary.fixTitle(f, row: row) }

  static func title(_ f: StatusFix) -> String {
    switch f {
    case .retryDaemon: return L10n.t("status.fix.retryDaemon", "Restart")
    case .updateHooks: return L10n.t("status.fix.updateHooks", "Update hooks…")
    case .installHooks: return L10n.t("status.fix.installHooks", "Install hooks…")
    case .recheckHooks: return L10n.t("status.fix.recheckHooks", "Check again")
    case .confirmImage: return L10n.t("status.fix.confirmImage", "I see the board")
    case .retryTransport: return L10n.t("status.fix.retryTransport", "Try again")
    case .retryDirect: return L10n.t("status.fix.retryDirect", "Try DirectUSB again")
    case .installDriver: return L10n.t("status.fix.installDriver", "Install")
    case .calibrate: return L10n.t("status.fix.calibrate", "Calibrate again")
    case .openPrivacySettings, .openLoginItems, .openInputMonitoring: return L10n.t("status.fix.openSettings", "Open Settings")
    case .installUpdate: return L10n.t("status.fix.installUpdate", "Install now")
    case .downloadSpeechModel: return L10n.t("status.fix.downloadSpeechModel", "Download speech model")
    case .openSetup: return SetupCopy.Classic.openRepair
    case .copyClaudeInstall, .enableWidget: return HealthSummary.fixTitle(f, row: "")
    }
  }
}
