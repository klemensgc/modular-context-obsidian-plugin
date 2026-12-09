// Glauka-pet — panel (R3 W2, G1; kontrakt R3 §11.1–11.2; autopilot etap 1 F2-APP, projekt §3): osobny
// panel nieaktywujący, który PŁYWA po pulpicie — nie jest już przyszyty do wcięcia i nie zależy od widgetu. Nad
// zwykłymi oknami, na wszystkich biurkach i obok programów na pełnym ekranie; poziom o jeden niższy niż
// `NotchPanel.level` (skorupa widgetu zawsze nad sową, a miejsce sowy i tak omija skorupę). Przesuwa go sterownik
// (przeciąganie sowy), nie system. Może być kluczowy (pole „mów albo pisz”) bez aktywowania aplikacji. Poza treścią
// przepuszcza kliknięcia (`ignoresMouseEvents` przestawia sterownik monitorem ruchu, jak `NotchPanel`).
import AppKit
import Combine
import MOCore
import SwiftUI

final class GlaukaPetHostingView: NSHostingView<GlaukaPetRootHost> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  /// Galeria 2A (projekt §5): przewinięcie nad sową obraca bęben perspektyw (bez skrótu globalnego).
  var onScroll: ((NSEvent) -> Bool)?
  override func scrollWheel(with event: NSEvent) {
    if onScroll?(event) == true { return }
    super.scrollWheel(with: event)
  }
}

struct GlaukaPetRootHost: View {
  @ObservedObject var store: GlaukaPetStore
  var actions: GlaukaPetActions
  var body: some View {
    GlaukaPetRoot(store: store, actions: actions).coordinateSpace(name: "petRoot")
  }
}

final class GlaukaPetPanel: NSPanel {
  static let level = NSWindow.Level(rawValue: NotchPanel.level.rawValue - 1)

  init(root: GlaukaPetRootHost) {
    super.init(contentRect: NSRect(x: 0, y: 0, width: GlaukaPetLayout.panelWidth, height: GlaukaPetLayout.panelHeight),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    becomesKeyOnlyIfNeeded = true
    // Z1 (2026-11-18): sowa, pole i dymek widoczne na zrzutach; ustawienie prywatności — `GlaukaShareGuard`.
    sharingType = .readOnly
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    animationBehavior = .none
    contentView = GlaukaPetHostingView(rootView: root)
    // Na końcu i bez `isFloatingPanel = true` (setter przestawia poziom na `.floating`; NOTCH-pozycja 14.11).
    level = GlaukaPetPanel.level
    GlaukaShareGuard.shared.register(self, as: .owl)
  }

  /// Kluczowy tylko po to, by pole tekstowe kapsuły dostało klawiaturę (panel dalej nie aktywuje aplikacji).
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  /// Oddaje klawiaturę (schowanie i ponowne pokazanie zdejmuje status kluczowego okna).
  func releaseKey() {
    guard isKeyWindow else { return }
    orderOut(nil)
    stageFrontRegardless()
  }
}

// MARK: - położenie (F2-APP: sowa pływa; czysta logika miejsca w `GlaukaFloatPlacement`, MOCore)

/// Panel wokół pływającej sowy: sowa stoi na środku szerokości panelu, pigułka / pole po stronie z miejscem, dymek pod
/// sową albo nad nią (`GlaukaFloatOpening`). Panel bywa szerszy niż miejsce na ekranie — poza treścią przepuszcza
/// kliknięcia, a treść zawsze leży po stronie z miejscem.
struct GlaukaFloatPanelGeometry: Equatable {
  /// Runda 3: po lewej mieści się cała powierzchnia rozmowy (360 + 6 pt), także gdy `sideNeed` jest mniejsze.
  static var side: CGFloat { max(GlaukaFloatPlacement.sideNeed, GlaukaSurface.maxWidth + GlaukaSurface.gap) }
  static var width: CGFloat { 2 * side + GlaukaPetLayout.owl.width + 2 * GlaukaPetLayout.panelMargin }
  static var height: CGFloat { GlaukaPetLayout.panelHeight }
  static var owlLeft: CGFloat { (width - GlaukaPetLayout.owl.width) / 2 }

  var panel: CGRect
  /// Górna krawędź sowy w układzie panelu (y w dół).
  var owlTop: CGFloat

  /// `origin` = lewy dolny róg sowy w punktach ekranu.
  static func compute(origin: CGPoint, opening: GlaukaFloatOpening) -> GlaukaFloatPanelGeometry {
    let m = GlaukaPetLayout.panelMargin, oh = GlaukaPetLayout.owl.height
    let top = opening.bubbleAbove ? height - oh - m : m
    let px = round(origin.x - owlLeft), py = round(origin.y - (height - top - oh))
    return GlaukaFloatPanelGeometry(panel: CGRect(x: px, y: py, width: width, height: height), owlTop: top)
  }

  /// Lewy dolny róg sowy (punkty ekranu) z ramki panelu.
  func owlOrigin() -> CGPoint {
    CGPoint(x: panel.minX + GlaukaFloatPanelGeometry.owlLeft,
            y: panel.minY + GlaukaFloatPanelGeometry.height - owlTop - GlaukaPetLayout.owl.height)
  }
}
