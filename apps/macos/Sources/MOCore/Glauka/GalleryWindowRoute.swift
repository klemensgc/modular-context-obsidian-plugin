// Które okno otwiera odnośnik spoza galerii: lista doradców i Work żyją w oknie Agent Gallery (`GalleryWindow`),
// warstwy Glauki, Your prompts, Vault i Sent w oknie warstw (`GlaukaDeskWindow`) na konkretnej zakładce. Każde wejście
// nazwane „galeria” prowadzi do okna galerii, a wejście do okna warstw zawsze podaje zakładkę: domyślna zakładka okna
// warstw to warstwy Glauki, nie doradcy.
import Foundation

public enum GalleryWindowRoute: Equatable, Sendable {
  /// Okno Agent Gallery (lista: Glauka, doradcy, work, your prompts, vault, sent).
  case gallery
  /// Okno warstw na zakładce.
  case desk(GlaukaDeskTab)

  /// Okno dla akcji okna Set Up; nil = akcja nie otwiera okna galerii ani okna warstw.
  public static func of(_ a: HubAction) -> GalleryWindowRoute? {
    switch a {
    case .openGallery: return .gallery
    case .seePrompts: return .desk(.prompts)
    case .openVault: return .desk(.vault)
    default: return nil
    }
  }
}
