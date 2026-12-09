// Tryb aplikacji (UX1 P2): domyślnie sam widget przy wcięciu; tryb z urządzeniem moduleONE i tryb testowy do włączenia
// w Ustawieniach:
//   · `notchOnly` (DOMYŚLNY, także po aktualizacji: brak pola w `widget-settings.json` = ten tryb) — sam widget przy
//     wcięciu; nie startuje sterownik modułu, ekran 720×720, dotyk, Evict ani okno tablicy, a Stan i menu paska nie
//     pokazują błędów sterownika;
//   · `device` — jak przed UX1: moduł na USB (sterownik, ekran 720×720, dotyk), okno tablicy się NIE otwiera;
//   · `testBoard` — widget + okno tablicy ekranika na Macu (testy bez urządzenia), „Open board” w przypiętym widgecie.
// Klik „Answer” / „Show log” w każdym trybie prowadzi do terminala agenta (P1, `AgentFocus`), nie do tablicy.
//
// Przełączenie: `notchOnly` ↔ `testBoard` działa od razu (okno tablicy i „Open board” czytają tryb przy każdym użyciu);
// wejście w `device` albo wyjście z niego wymaga restartu (sterownik i ekran modułu startują tylko przy starcie
// aplikacji) — Ustawienia i menu paska pokazują wtedy „Restart to apply”.
import Foundation

public enum AppMode: String, CaseIterable, Equatable, Sendable, Identifiable {
  case notchOnly = "notch"
  case device = "device"
  case testBoard = "board"

  public static let `default` = AppMode.notchOnly

  public var id: String { rawValue }

  /// Nazwa w Ustawieniach i w menu paska.
  public var title: String {
    switch self {
    case .notchOnly: return "Notch only"
    case .device: return "Notch + moduleONE device"
    case .testBoard: return "Notch + test board"
    }
  }

  /// Krótka etykieta przełącznika segmentowego w Ustawieniach.
  public var short: String {
    switch self {
    case .notchOnly: return "Notch only"
    case .device: return "moduleONE"
    case .testBoard: return "Test board"
    }
  }

  /// Jedno zdanie pod przełącznikiem.
  public var subtitle: String {
    switch self {
    case .notchOnly: return "Just the widget next to the camera. No device, no board window."
    case .device: return "The desk device on USB: driver, 720×720 screen and touch."
    case .testBoard: return "The board in a window on this Mac, for testing without the device."
    }
  }

  /// Sterownik USB, ekran modułu, dotyk i Evict startują przy starcie aplikacji.
  public var runsDevice: Bool { self == .device }

  /// Okno tablicy ekranika (i „Open board” w widgecie) — wyłącznie tryb testowy.
  public var showsBoardWindow: Bool { self == .testBoard }

  /// Zmiana z `launched` (tryb, w którym aplikacja wystartowała) na `now` działa dopiero po restarcie.
  public static func needsRestart(launched: AppMode, now: AppMode) -> Bool { launched.runsDevice != now.runsDevice }
}
