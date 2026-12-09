// Runda 3 (K3): kto stoi przy widgecie. Zwierzak aktywnej perspektywy, gdy doradca ma prawdziwy arkusz; inaczej
// Glauka (nigdy inicjały, koło ani uproszczony znak). Logika bez widoku, żeby dało się ją sprawdzić testem.
import Foundation

public enum GlaukaPerspectiveFigure {
  /// Nazwa perspektywy przy postaci po ⌥↑ / ⌥↓ (s).
  public static let nameSeconds = 1.2
  public static let hostId = "glauka"

  /// `advisorId` nil = Glauka. Zwraca id postaci (do przejścia) i arkusz do narysowania.
  public static func pick<S>(advisorId: String?, advisorSheet: S?, hostSheet: S?) -> (id: String, sheet: S?) {
    if let a = advisorId, a != hostId, let s = advisorSheet { return (a, s) }
    return (hostId, hostSheet)
  }

  /// Mała postać doradcy przy prawym górnym rogu dużej: tylko gdy przy widgecie stoi ktoś inny niż wybrany doradca
  /// (doradca bez własnego arkusza — stoi Glauka). Gdy stoi sam doradca, druga postać powtarzałaby tę samą.
  public static func showsBadge(perspectiveId: String?, figureId: String) -> Bool {
    guard let p = perspectiveId, p != hostId else { return false }
    return figureId != p
  }
}
