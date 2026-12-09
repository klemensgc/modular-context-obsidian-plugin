// Widok bębna rewolweru wokół sowy i plakietka wybranego doradcy. Tarcza 144 pt (#1B1A18, bez obrysu) pod torem
// o promieniu 46 pt, komory 26 pt co 60°, górna 34 pt ze znacznikiem lufy, nad nią nazwa (mono 12, 600) i perspektywa
// (mono 12, kolor wartości) na podkładce w barwie tarczy, bez obrysu. Puste komory to przerywane pierścienie. Ruch: `TimelineView(.animation)`
// = klatka ekranu (60/120 kl./s), bez zegarów co 40 ms; przy „Reduce Motion” głowy przenikają bez obrotu.
import MOCore
import SwiftUI

enum GlaukaCylinderLayout {
  static let radius: CGFloat = 46
  static let chamber: CGFloat = 26
  static let top: CGFloat = 34
  /// Tarcza 144 pt pod bębnem — #1B1A18 bez obrysu, cień czerni 55 % (28, y 12).
  static let dial: CGFloat = 144
  /// Odległość środka bębna od dolnej krawędzi ramki (tarcza mieści się w ramce).
  static let centerFromBottom: CGFloat = dial / 2 + 2
  /// Ramka bębna z tarczą i etykietą.
  static let size = CGSize(width: 150, height: 216)
  static let dialFill = Color(.sRGB, red: 0x1B / 255, green: 0x1A / 255, blue: 0x18 / 255, opacity: 1)
  static let badge: CGFloat = 22

  /// Ramka bębna w panelu postaci (y w dół); koło z etykietą nigdy nie wychodzi poza panel. Środek tarczy na środku
  /// postaci, gdy tak się mieści. Inaczej przy postaci u góry panelu (zwykle: panel rośnie w dół od postaci) cały bęben
  /// stoi pod postacią z etykietą pod tarczą, a przy postaci u dołu panelu (dolna krawędź ekranu) — nad nią.
  static func frame(owlLeft: CGFloat, owlTop: CGFloat,
                    panelHeight: CGFloat = GlaukaPetLayout.panelHeight) -> (rect: CGRect, labelBelow: Bool) {
    let owl = GlaukaPetLayout.owl
    let x = owlLeft + owl.width / 2 - size.width / 2
    let at = { (y: CGFloat) in CGRect(origin: CGPoint(x: x, y: y), size: size) }
    let centered = owlTop + owl.height / 2 - (size.height - centerFromBottom)
    if centered >= 0, centered + size.height <= panelHeight { return (at(centered), false) }
    let below = owlTop + owl.height + GlaukaSurface.gap - 2
    if below + size.height <= panelHeight { return (at(below), true) }
    return (at(max(0, owlTop - GlaukaSurface.gap + 2 - size.height)), false)
  }
}

struct GlaukaCylinderView: View {
  let cylinder: GlaukaCylinder
  /// id → doradca (Glauka i włączeni).
  let advisors: [String: Advisor]
  var choose: (String) -> Void = { _ in }
  var openGallery: () -> Void = {}
  /// Bęben pod postacią (`GlaukaCylinderLayout.frame`): tarcza u góry ramki, nazwa pod nią.
  var labelBelow = false

  var body: some View {
    let L = GlaukaCylinderLayout.self
    let center = CGPoint(x: L.size.width / 2, y: labelBelow ? L.dial / 2 + 2 : L.size.height - L.centerFromBottom)
    let sel = cylinder.slot(cylinder.selected).flatMap { advisors[$0] }
    ZStack(alignment: .topLeading) {
      Circle().fill(L.dialFill)
        .shadow(color: .black.opacity(0.55), radius: 28, y: 12)
        .frame(width: L.dial, height: L.dial)
        .position(center)
      Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        .frame(width: 2 * L.radius, height: 2 * L.radius)
        .position(center)
      ForEach(0..<GlaukaCylinder.chambers, id: \.self) { k in
        chamber(k, center: center)
      }
      // znacznik lufy nad górną komorą
      Triangle().fill(WidgetUI.tx2).frame(width: 6, height: 4)
        .position(x: center.x, y: center.y - L.radius - L.top / 2 - 4)
      if let sel {
        VStack(spacing: 1) {
          SurfaceName(text: sel.name)
          if !sel.perspective.isEmpty {
            Text(verbatim: sel.perspective).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1)
              .truncationMode(.tail)
          }
        }
        // Nazwa i perspektywa na podkładce w barwie tarczy, bez obrysu (czytelne na jasnej tapecie i bieli).
        .padding(.horizontal, SurfaceTokens.padSide).padding(.vertical, SurfaceTokens.titleGap)
        .background(RoundedRectangle(cornerRadius: SurfaceTokens.radius).fill(L.dialFill))
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
        .frame(maxWidth: 200)
        .fixedSize()
        .position(x: center.x, y: labelBelow ? L.size.height - 24 : 24)
      }
    }
    .frame(width: L.size.width, height: L.size.height)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Perspective: \(sel?.name ?? "Glauka")")
  }

  @ViewBuilder private func chamber(_ k: Int, center: CGPoint) -> some View {
    let L = GlaukaCylinderLayout.self
    let deg = cylinder.position(k)
    let rad = deg * .pi / 180
    let p = CGPoint(x: center.x + L.radius * sin(rad), y: center.y - L.radius * cos(rad))
    // Bliżej góry = większa (płynnie między 26 a 34 pt).
    let near = max(0, 1 - min(deg, 360 - deg) / 60)
    let d = L.chamber + (L.top - L.chamber) * near
    if let id = cylinder.slot(k), let a = advisors[id] {
      GlaukaAdvisorHead(advisor: a, size: d, ring: near > 0.5 ? 1.5 : 1)
        .opacity(cylinder.reduceMotion ? (k == cylinder.selected ? 1 : 0.55) : 0.55 + 0.45 * near)
        .position(p)
        .onTapGesture { choose(id) }
        .help(a.name)
    } else {
      Circle().strokeBorder(Color.white.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .frame(width: d * 0.8, height: d * 0.8)
        .contentShape(Circle())
        .position(p)
        .onTapGesture { openGallery() }
        .help("Add an agent in Agent Gallery")
    }
  }
}

/// Plakietka przy prawym górnym rogu sowy: zawsze widać, kto odpowie. Klik wraca do Glauki.
struct GlaukaPerspectiveBadge: View {
  let advisor: Advisor
  var back: () -> Void = {}
  var body: some View {
    Button(action: back) {
      GlaukaAdvisorHead(advisor: advisor, size: GlaukaCylinderLayout.badge, ring: 1.5)
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
    }
    .buttonStyle(.plain)
    .help("\(advisor.name) answers · click to go back to Glauka")
    .accessibilityLabel("Perspective: \(advisor.name). Back to Glauka")
  }
}

/// Żeton w polu „First principles ×” — × wraca do Glauki.
struct GlaukaPerspectiveToken: View {
  let advisor: Advisor
  var back: () -> Void = {}
  var body: some View {
    HStack(spacing: 4) {
      GlaukaAdvisorHead(advisor: advisor, size: 16, ring: 1)
      Text(verbatim: advisor.name).font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx).lineLimit(1)
      Button(action: back) { Text("×").font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.dim) }
        .buttonStyle(.plain).accessibilityLabel("Back to Glauka")
    }
    .padding(.leading, 3).padding(.trailing, 7).frame(height: 22)
    .background(Capsule().fill(advisor.color.color.opacity(0.18)))
    .overlay(Capsule().strokeBorder(advisor.color.color.opacity(0.7), lineWidth: 1))
  }
}

private struct Triangle: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
    p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath()
    return p
  }
}
