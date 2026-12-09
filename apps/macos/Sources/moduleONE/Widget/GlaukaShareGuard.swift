// Widoczność okien Glauki na zrzutach ekranu, nagraniach i w udostępnianiu ekranu (projekt 2026-11-18, Z1).
// Domyślnie okna karty, sowy, narożników i biurka są widoczne (`.readOnly`); przełącznik w Ustawieniach › Glauka
// („Hide Glauka from screenshots and screen sharing”) przywraca `.none` od razu, bez restartu. Sejf haseł zostaje
// zawsze `.none` (VaultWindow, VaultAskPanel ustawiają to same i tu nie są rejestrowane). Własny zrzut Glauki (Look)
// nie łapie okien modularOS niezależnie od tego ustawienia: `GlaukaLookFront.pick` i `ScreenShot.ownFreeFilter`.
import AppKit
import MOCore

final class GlaukaShareGuard {
  static let shared = GlaukaShareGuard()

  private struct Entry {
    weak var window: NSWindow?
    var kind: GlaukaShareVisibility.Window
  }
  private var entries: [Entry] = []
  private var observer: UUID?
  private var hide = false

  static func sharing(_ v: GlaukaShareVisibility) -> NSWindow.SharingType { v == .visible ? .readOnly : .none }

  /// Rejestruje okno i od razu ustawia mu widoczność z bieżącego ustawienia.
  func register(_ w: NSWindow, as kind: GlaukaShareVisibility.Window) {
    start()
    entries.removeAll { $0.window == nil || $0.window === w }
    entries.append(Entry(window: w, kind: kind))
    w.sharingType = Self.sharing(GlaukaShareVisibility.of(kind, hideGlauka: hide))
  }

  private func start() {
    guard observer == nil else { return }
    let store = WidgetSettingsStore.app
    hide = store.value.hideGlaukaFromCapture
    observer = store.observe { [weak self] v in
      DispatchQueue.main.async { self?.apply(hide: v.hideGlaukaFromCapture) }
    }
  }

  func apply(hide: Bool) {
    self.hide = hide
    entries.removeAll { $0.window == nil }
    for e in entries {
      e.window?.sharingType = Self.sharing(GlaukaShareVisibility.of(e.kind, hideGlauka: hide))
    }
  }
}
