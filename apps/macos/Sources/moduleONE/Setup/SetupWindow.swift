// Okno „Repair modularOS” (dawne „Set Up This Mac”): zwykłe okno macOS jak Ustawienia (`SettingsPanelWindow.classic`:
// pasek tytułu z czerwonym zamknięciem, stała szerokość 760 pt, wysokość zmienna, treść przewija się w środku). Przy
// wyborze wobec budowy ze źródeł tytuł „Choose which modularOS runs”. Okno nie ma trasy klawiszy: Enter, spacja i Tab
// niczego na Macu nie uruchamiają, ⌘W i czerwony przycisk zamykają. Pierwszy klik w nieaktywne okno tylko je
// aktywuje (nie trafia w przycisk). Jedno okno na aplikację (`WindowKind.setup`); ponowne `show` przywołuje je na
// wskazanej stronie. W gotowej aplikacji nie ma osobnej strony zgód: prośba o nią otwiera „Your vault”, gdzie stoją
// przełączniki (`SetupPage.shown`).
// Zamknięcie robi to co dotąd (`SetupController.windowClosed`: zatrzymanie Terminala, przy wyborze wobec źródeł
// wyjście tej kopii; zdjęcie znaczników próśb agenta o strony okna). Strona otwarta przez `modularos show installed`,
// `sources` albo `this-mac` ma pod tytułem zdanie o wołającym (`AgentShowRequest`). Otwarcie i zamknięcie zgłasza `onOpenChange` (kolejność okien pierwszego uruchomienia:
// `FirstRunWindows`). Tylko wątek główny.
import AppKit
import Combine
import MOCore
import SwiftUI

final class SetupWindow: NSObject, NSWindowDelegate {
  private static var current: SetupWindow?
  /// Nazwa autozapisu ramki okna klasycznego (ramka dawnej kolumny, `moduleONE.setup.column`, zostaje nieużywana).
  static let autosave = "moduleONE.setup.classic"
  let window: SettingsPanelWindow
  let controller = SetupController.shared
  /// Tytuł podany przy otwarciu (np. „Obsidian add-on” z Get started); wybór wobec źródeł ma własny.
  private var baseTitle = SetupCopy.Classic.windowTitle
  private var titleWatch: AnyCancellable?

  /// Pokazuje okno na stronie `page` (w gotowej aplikacji strona zgód → „Your vault”).
  @discardableResult
  static func show(page: SetupPage, firstRun: Bool = false, onTour: (() -> Void)? = nil,
                   title: String = SetupCopy.Classic.windowTitle) -> SetupWindow {
    if let onTour { SetupController.shared.onContinueToTour = onTour }
    let p = startPage(page, mode: ReadyAppWiring.mode)
    if let w = current {
      w.baseTitle = title
      w.controller.windowOpened(page: p, firstRun: firstRun)
      w.controller.noteShowRequest(requested: page)
      w.updateTitle()
      WindowRegistry.shared.show(w.window, kind: .setup)
      return w
    }
    let w = SetupWindow()
    w.baseTitle = title
    current = w
    onOpenChange?(true)
    place(w.window)
    w.controller.windowOpened(page: p, firstRun: firstRun)
    w.controller.noteShowRequest(requested: page)
    w.updateTitle()
    WindowRegistry.shared.show(w.window, kind: .setup)
    return w
  }

  /// Strona startowa: ta, którą okno pokazuje dla `p` (`SetupPage.shown`; w gotowej aplikacji strona zgód to „Your vault”).
  static func startPage(_ p: SetupPage, mode: InstallMode) -> SetupPage {
    SetupPage.shown(p, readyApp: mode == .readyApp)
  }

  /// Zapisana ramka tego okna, jeśli leży na ekranie; inaczej środek ekranu.
  static func place(_ w: NSWindow) {
    let restored = w.setFrameUsingName(autosave)
    if !restored || !SettingsWindow.onScreen(w.frame, screens: NSScreen.screens.map(\.visibleFrame)) { w.center() }
  }

  static var isOpen: Bool { current != nil }

  /// Okno otwarte (`true`) albo zamknięte (`false`).
  static var onOpenChange: ((Bool) -> Void)?

  /// Zamyka okno (jak ⌘W); zamknięcie wraca przez `onOpenChange(false)`.
  static func close() { current?.window.close() }

  /// Wysuwa otwarte okno na wierzch bez zmiany strony (niczego nie uruchamia).
  static func bringToFront() {
    guard let w = current else { return }
    WindowRegistry.shared.show(w.window, kind: .setup)
  }

  private override init() {
    window = SettingsPanelWindow.classic(size: NSSize(width: WindowTokens.Classic.size.width,
                                                      height: WindowTokens.Classic.size.height),
                                         title: SetupCopy.Classic.windowTitle)
    super.init()
    window.setFrameAutosaveName(SetupWindow.autosave)
    window.delegate = self
    let c = controller
    window.contentView = SetupClassicHost(rootView: AnyView(SetupRoot(controller: c)))
    controller.closeWindow = { [weak self] in self?.window.close() }
    titleWatch = controller.$view.sink { [weak self] v in
      DispatchQueue.main.async { self?.updateTitle(v) }
    }
  }

  private func updateTitle(_ v: SetupViewState? = nil) {
    window.title = SetupClassic.windowTitle(v ?? controller.view, base: baseTitle)
  }

  func windowWillClose(_ notification: Notification) {
    let wasCurrent = SetupWindow.current === self
    if wasCurrent { SetupWindow.current = nil }
    titleWatch = nil
    controller.windowClosed()
    if wasCurrent { SetupWindow.onOpenChange?(false) }
  }
}

/// Gospodarz widoku okna: rozmiar daje okno (treść przewija się w środku). Pierwszy klik w nieaktywne okno tylko je
/// aktywuje: nie trafia w przycisk.
final class SetupClassicHost: NSHostingView<AnyView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

private struct SetupRoot: View {
  @ObservedObject var controller: SetupController
  var body: some View {
    SetupView(state: controller.view, perform: controller.perform)
      .environment(\.setupAgentShown, controller.agentShown)
  }
}
