// Autopilot Glauki, etap 1, szlif Z16a (projekt §2 stan 1b, makieta 03·1): cztery narożniki wokół okna zrzutu
// w fazie „patrzy i słucha”. Przezroczysty panel przepuszczający kliknięcia, widoczny na zrzutach albo nie według
// ustawienia prywatności (`GlaukaShareGuard`), bez aktywacji i bez klawiatury. Geometria i warunki widoczności: `GlaukaCorners` (MOCore).
import AppKit
import MOCore

final class GlaukaCornersView: NSView {
  override var isFlipped: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.setStrokeColor(NSColor(WidgetUI.tx).withAlphaComponent(GlaukaCorners.opacity).cgColor)
    ctx.setLineWidth(GlaukaCorners.thickness)
    ctx.setLineCap(.square)
    ctx.setLineJoin(.miter)
    for seg in GlaukaCorners.segments(size: bounds.size) {
      guard let first = seg.first else { continue }
      ctx.move(to: first)
      for p in seg.dropFirst() { ctx.addLine(to: p) }
    }
    ctx.strokePath()
  }
}

final class GlaukaCornersPanel: NSPanel {
  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    ignoresMouseEvents = true
    sharingType = .readOnly   // Z1 (2026-11-18): `GlaukaShareGuard` przełącza na `.none` z ustawienia
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    contentView = GlaukaCornersView()
    level = GlaukaPetPanel.level
    GlaukaShareGuard.shared.register(self, as: .corners)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  /// nil = schowaj. `rect` w punktach ekranu (y w górę), tak jak `GlaukaLookShot.rect`.
  func show(around rect: CGRect?) {
    guard let rect else { if isVisible { orderOut(nil) }; return }
    let screen = NSScreen.screens.first { $0.frame.intersects(rect) }?.frame
    let f = GlaukaCorners.frame(shotRect: rect, screen: screen)
    if frame != f { setFrame(f, display: true) }
    contentView?.needsDisplay = true
    if !isVisible { stageFrontRegardless() }
  }
}
