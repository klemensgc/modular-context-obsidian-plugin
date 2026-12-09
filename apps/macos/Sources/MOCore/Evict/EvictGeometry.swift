// Geometria Evict (WP2-03, wydzielona z main.swift bez zmiany obliczeń): przeliczenie prostokątów Cocoa → CG/AX,
// „czy okno realnie zahacza o moduł” i cel przestawienia okna na ekran główny. Czysta logika (CoreGraphics),
// test: Tests/MOCoreTests/EvictGeometryTests.swift. Wołają ją Evict (main.swift) i Pulpit.swift.
import CoreGraphics

/// Prostokąt Cocoa (początek w lewym dolnym rogu ekranu głównego, y w górę) → CG/AX (lewy górny róg, y w dół).
public func cgRect(_ r: CGRect, primaryHeight h: CGFloat) -> CGRect {   // NSRect = CGRect
  CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}
/// Czy okno r realnie zahacza o moduł (stykanie się krawędzią się nie liczy).
public func onModule(_ r: CGRect, _ module: CGRect) -> Bool {
  let i = r.intersection(module)
  return !i.isNull && i.width >= 2 && i.height >= 2
}
/// Nowy lewy górny róg okna r (CG), żeby całe stało w obszarze vis ekranu głównego: okno stojące głównie
/// na module → na środek; zahaczające o moduł tylko brzegiem → najmniejsze przesunięcie. Rozmiar bez zmian.
public func evictTarget(for r: CGRect, onto vis: CGRect, module: CGRect) -> CGPoint {
  let i = r.intersection(module)
  let mostly = !i.isNull && i.width * i.height >= 0.5 * r.width * r.height
  var x = mostly ? vis.midX - r.width / 2 : r.minX
  var y = mostly ? vis.midY - r.height / 2 : r.minY
  x = min(max(x, vis.minX), max(vis.minX, vis.maxX - r.width))
  y = min(max(y, vis.minY), max(vis.minY, vis.maxY - r.height))
  return CGPoint(x: x.rounded(), y: y.rounded())
}
