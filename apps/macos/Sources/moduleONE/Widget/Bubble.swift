// Medalion Glauki (WP-DESKTOP DT-13): twarz 28 pt w okręgu z cienkim obrysem; Glauka „żyje” w medalionie —
// oddychający pomarańczowy pierścień, gdy mówi, i wędrujący łuk, gdy myśli. Rysują go wiersz dyktowania i krok 4
// onboardingu; odpowiedź planu, cofnięcie i szkice stoją na lewej powierzchni przy postaci (`GlaukaReplySurface`).
import AppKit
import MOCore
import SwiftUI

/// Medalion Glauki. Obraz twarzy dostarcza DT-13 (dane w kodzie) przez
/// `GlaukaFace.image`; bez obrazu — puste miejsce (żadnej zastępczej twarzy).
struct GlaukaFace: View {
  enum Mood: Equatable { case calm, speaking, thinking }

  /// Twarz Glauki (spokój); ustawia integrator / DT-13. Wątek główny.
  static var image: NSImage?
  /// Twarz po porażce (DT-13).
  static var failureImage: NSImage?

  var mood: Mood = .calm
  var failed = false
  var size: CGFloat = 28

  @State private var breathe = false
  @State private var spin = false

  var body: some View {
    ZStack {
      face
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(GlosTokens.ring, lineWidth: 1))
      switch mood {
      case .calm:
        EmptyView()
      case .speaking:
        Circle()
          .stroke(GlosTokens.cu.opacity(breathe ? 0.15 : 0.55), lineWidth: 2)
          .frame(width: size + (breathe ? 10 : 6), height: size + (breathe ? 10 : 6))
          .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true } }
      case .thinking:
        Circle()
          .trim(from: 0, to: 0.28)
          .stroke(GlosTokens.cu, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .frame(width: size + 6, height: size + 6)
          .rotationEffect(.degrees(spin ? 360 : 0))
          .onAppear { withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { spin = true } }
      }
    }
    .frame(width: size + 10, height: size + 10)
    .accessibilityLabel("Glauka")
  }

  @ViewBuilder private var face: some View {
    if let img = (failed ? GlaukaFace.failureImage ?? GlaukaFace.image : GlaukaFace.image) {
      Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).scaleEffect(1.18).offset(y: size * 0.06)
    } else {
      // Bez obrazu prawdziwej postaci nie rysujemy zastępczej twarzy: puste miejsce.
      Color.clear
    }
  }
}
