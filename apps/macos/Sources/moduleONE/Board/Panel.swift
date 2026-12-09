// Panele AppKit tablicy na module (WP2-03, przeniesione z main.swift bez zmian): Panel — nieaktywujący panel
// tablicy, który bierze klucz tylko na czas pisania w polu na module; KeyDrop — niewidoczny panel do oddania klucza.
import AppKit

final class Panel: NSPanel {
  /// Klucz (klawiatura) tylko na czas pisania w polu tekstowym tablicy; poza tym klawiatura zostaje
  /// w aplikacji na głównym ekranie. Panel jest „nieaktywujący”, więc wzięcie klucza nie aktywuje Ekranika.
  static var allowKey = false
  override var canBecomeKey: Bool { Panel.allowKey }
  override var canBecomeMain: Bool { false }
}
/// Niewidoczny panel 1×1, który na mgnienie przejmuje klucz od tablicy i znika — wtedy AppKit oddaje
/// klawiaturę aplikacji z przodu, a tablica zostaje na ekranie (bez zdejmowania i mignięcia).
final class KeyDrop: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}
