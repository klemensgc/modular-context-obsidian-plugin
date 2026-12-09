// Stan ikony paska menu (WP-ONBOARDING2 §2.2, D1–D2; zmiana 16.11 — AKTUALIZACJE): sygnet receptionOS jako
// obraz-szablon 12×18 pt w DWÓCH stanach. Czysta funkcja: `StatusMenu` (cel aplikacji) tylko ustawia `appearsDisabled`.
//   · `down` — usługa agentów nie działa (`failed` albo `starting` dłużej niż 10 s): ikona przygaszona przez system,
//   · `calm` — reszta.
// Kropki na ikonie już nie ma. Zapalała ją dawna `needsYou`: mój agent czeka,
// decyzje na tablicy (`pending` z `/api/health`), hooki nieaktualne / brak / błąd albo przypomnienie Sparkle. Te sygnały
// zostają w menu (pozycje z bursztynową kropką: agenci czekający, „Update Claude Code Hooks…”, „Install Update…”,
// nowy wiersz „N decisions waiting”) i w Health Check — `StatusMenuLayout`.
// Wyciszenie dźwięku NIE ma stanu na ikonie (D2).
import Foundation

public enum StatusIconState: Equatable, Sendable { case calm, down }

public enum StatusIconRule {
  /// Po tylu ms w `starting` ikona uznaje usługę za niedziałającą.
  public static let startingGraceMs = 10_000

  public static func state(daemon: StatusMenuDaemon, startingForMs: Int) -> StatusIconState {
    switch daemon {
    case .failed: return .down
    case .starting where startingForMs > startingGraceMs: return .down
    default: return .calm
    }
  }
}
