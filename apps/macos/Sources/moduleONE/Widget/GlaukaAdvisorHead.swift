// Agent Gallery, pakiet 2A (projekt §4–§5, plan 2A krok 5): głowa doradcy w bębnie, plakietce, dymku i galerii.
// Źródło obrazu, kolejno: arkusz z `look.sheetPath` (folder autopilota, ścieżkę daje usługa) → arkusz w zasobach
// aplikacji `Resources/Advisors/<look.ref>/sheet.webp` (dostarcza pakiet 2C) → rysunek zastępczy z atrybutami
// archetypu (czapka z daszkiem / spokojna koszulka / okrągłe okulary i golf) → medalion z inicjałami w kolorze
// doradcy. Arkusz: ta sama walidacja co sowa (`GlaukaSheet.make`), limit 16 MB, pierwsza komórka (spoczynek).
import AppKit
import MOCore
import SwiftUI

enum GlaukaAdvisorLook {
  static let maxSheetBytes = 16 * 1024 * 1024
  private static var cache: [String: CGImage?] = [:]

  /// Plik z zasobów aplikacji dla wbudowanego wyglądu (nil = brak w bundlu).
  static func bundled(_ ref: String, file: String = "sheet", ext: String = "webp") -> String? {
    guard ref.range(of: #"^[a-z0-9][a-z0-9_-]{0,40}$"#, options: .regularExpression) != nil else { return nil }
    return Bundle.main.url(forResource: file, withExtension: ext, subdirectory: "Advisors/\(ref)")?.path
  }

  private static func readable(_ path: String) -> Data? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
          (attrs[.type] as? FileAttributeType) == .typeRegular,
          let size = attrs[.size] as? Int, size <= maxSheetBytes else { return nil }
    return FileManager.default.contents(atPath: path)
  }

  /// Runda 3: cała postać doradcy (klatka spoczynku arkusza, wiersz 0, kolumna 0), bez koła i bez kadrowania głowy.
  /// Najpierw arkusz, potem `card.png` obok niego. Brak obu = nil (widok nie rysuje wtedy nic).
  static func image(_ a: Advisor) -> CGImage? {
    let sheetPath = a.sheetPath ?? (a.lookKind == "builtin" ? a.lookRef.flatMap { bundled($0) } : nil)
    let cardPath = a.sheetPath.map { ($0 as NSString).deletingLastPathComponent + "/card.png" }
      ?? (a.lookKind == "builtin" ? a.lookRef.flatMap { bundled($0, file: "card", ext: "png") } : nil)
    let key = (cardPath ?? "") + "|" + (sheetPath ?? "")
    if key == "|" { return nil }
    if let c = cache[key] { return c }
    var img: CGImage?
    if let sheetPath, let data = readable(sheetPath), let sheet = GlaukaSheet.make(from: data, pixelWidth: 240),
       let cell = sheet.image(GlaukaFrame(0, 0, 0)) {
      img = cell
    } else if let cardPath, let data = readable(cardPath), let rep = NSBitmapImageRep(data: data), let cg = rep.cgImage {
      img = cg
    }
    cache[key] = img
    return img
  }

  /// Pełny arkusz doradcy (do postaci przy widgecie); nil = brak albo błąd walidacji (zostaje Glauka).
  static func sheet(_ a: Advisor, pixelWidth: Int) -> GlaukaSheet? {
    guard !a.isHost else { return nil }
    let sheetPath = a.sheetPath ?? (a.lookKind == "builtin" ? a.lookRef.flatMap { bundled($0) } : nil)
    guard let sheetPath, let data = readable(sheetPath) else { return nil }
    return GlaukaSheet.make(from: data, pixelWidth: pixelWidth)
  }

  /// Kwadrat z górnej części obrazu (wysokość `height` × h), wyśrodkowany w poziomie.
  static func headCrop(_ img: CGImage, top: CGFloat, height: CGFloat) -> CGImage? {
    let h = CGFloat(img.height) * height, w = min(CGFloat(img.width), h)
    let rect = CGRect(x: (CGFloat(img.width) - w) / 2, y: CGFloat(img.height) * top, width: w, height: h).integral
    return img.cropping(to: rect) ?? img
  }

  /// Szlif #7: sowa z arkusza Glauki (klatka spoczynku) do komory i wiersza Glauki; ustawia kontroler po wczytaniu
  /// arkusza. Brak = medalion jak dotąd.
  static var owl: CGImage?
  static func setOwl(_ sheet: GlaukaSheet?) {
    owl = sheet?.image(GlaukaFrame(0, 0, 0))
    // Widoki z sową (twarz w pasie) obserwują most: nowa klatka je przerysowuje.
    WidgetR3Bridge.shared.owlRevision &+= 1
  }

  static func forget() { cache.removeAll() }
}

extension AdvisorColor {
  var color: Color { Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1) }
}

/// Runda 3: cała postać perspektywy w polu `size` × `size` · 1,08 (komórka 192 × 208). Glauka z jej arkusza; doradca
/// z własnego arkusza albo karty. Bez obrazu nie rysuje nic — nigdy inicjałów, koła ani uproszczonego znaku sowy.
/// `ring` zostaje w podpisie dla zgodności wywołań i jest pomijany.
struct GlaukaAdvisorHead: View {
  let advisor: Advisor
  var size: CGFloat = 26
  var ring: CGFloat = 1
  var image: CGImage? = nil

  static func figure(_ a: Advisor) -> CGImage? { a.isHost ? GlaukaAdvisorLook.owl : GlaukaAdvisorLook.image(a) }

  var body: some View {
    Group {
      if let img = image ?? Self.figure(advisor) {
        Image(decorative: img, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
      } else {
        Color.clear
      }
    }
    .frame(width: size, height: size * 208 / 192)
    .accessibilityHidden(true)
  }
}
