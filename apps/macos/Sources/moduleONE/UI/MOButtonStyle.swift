// Wspólny przycisk okien Maca (tor PRZYCISKI, 14.11): jedyny `ButtonStyle` przycisków z tekstem w onboardingu,
// Ustawieniach i dymku/widgecie Glauki. Kierunek „kość słoniowa” wybrany z trzech
// wariantów: koniec pełnych pomarańczowych przycisków na całą szerokość.
//   • `.primary`   — pigułka w kremie `--tx` z ciemnym tekstem, dopasowana do treści; w rozmiarze głównym „→”, które
//                    przy najechaniu przesuwa się o 2 pt; najechanie = jaśniej + delikatna poświata, wciśnięcie = ciemniej
//                    i 98%.
//   • `.secondary` — pigułka z obrysem `#3a3632`, tekst `--tx` (Open Settings, Copy, Change).
//   • `.quiet`     — sam tekst `--tx2` (Back, Not now, Cancel, odnośniki); `accent` = tekst w pomarańczu (Answer,
//                    Undo, Change ↗). Najechanie: podkreślenie.
// Wspólne: wygaszony = krycie 0,35 (`.disabled`), fokus klawiatury = pomarańczowy pierścień 2 pt z odstępem 3 pt (zamiast
// systemowego, `focusEffectDisabled`). Kolory i wymiary z `ButtonTokens` (MOCore, kontrast w `ButtonTokensTests`).
// Plik bez typów aplikacji — kompilują go też narzędzia zrzutów.
import AppKit
import MOCore
import SwiftUI

enum MOButtonRole: Equatable { case primary, secondary, quiet }
enum MOButtonSize: Equatable { case regular, small }

/// Faza wyglądu (dla zrzutów wymuszana, w aplikacji liczona z myszy, wciśnięcia, fokusu i `isEnabled`).
struct MOButtonPhase: Equatable {
  var hover = false
  var pressed = false
  var focused = false
  var enabled = true
}

struct MOButtonStyle: ButtonStyle {
  var role: MOButtonRole = .primary
  var size: MOButtonSize = .regular
  /// „→” po tekście; domyślnie tylko w głównym rozmiarze przycisku głównego.
  var arrow: Bool?
  /// Cichy tekst w pomarańczu (akcja w widgecie: Answer, Undo).
  var accent = false

  func makeBody(configuration: Configuration) -> some View {
    MOButtonBody(label: configuration.label, role: role, size: size,
                 arrow: arrow ?? (role == .primary && size == .regular), accent: accent, pressed: configuration.isPressed)
  }
}

extension View {
  /// Wspólny przycisk: styl + własny pierścień fokusu w miejsce systemowego.
  func moButton(_ role: MOButtonRole, size: MOButtonSize = .regular, arrow: Bool? = nil, accent: Bool = false) -> some View {
    buttonStyle(MOButtonStyle(role: role, size: size, arrow: arrow, accent: accent)).focusEffectDisabled()
  }
}

private struct MOButtonBody<L: View>: View {
  let label: L
  let role: MOButtonRole
  let size: MOButtonSize
  let arrow: Bool
  let accent: Bool
  let pressed: Bool

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.isFocused) private var isFocused
  @State private var hover = false

  var body: some View {
    MOButtonLook(label: label, role: role, size: size, arrow: arrow, accent: accent,
                 p: MOButtonPhase(hover: hover, pressed: pressed, focused: isFocused, enabled: isEnabled))
      .onHover { hover = $0 }
  }
}

/// Sam rysunek przycisku dla danej fazy (bez stanu; zrzuty rysują nim arkusz stanów).
struct MOButtonLook<L: View>: View {
  let label: L
  let role: MOButtonRole
  let size: MOButtonSize
  var arrow = false
  var accent = false
  var p = MOButtonPhase()

  private typealias T = ButtonTokens
  private var height: CGFloat { size == .regular ? T.heightRegular : T.heightSmall }
  private var fontSize: CGFloat { size == .regular ? 15 : 14 }
  private var padH: CGFloat { size == .regular ? 22 : 14 }
  private var live: Bool { p.enabled }

  var body: some View {
    Group {
      switch role {
      case .primary: primary
      case .secondary: secondary
      case .quiet: quiet
      }
    }
    .opacity(p.enabled ? 1 : T.disabledOpacity)
    .animation(.easeOut(duration: 0.12), value: p)
  }

  private func text(_ color: Color, weight: Font.Weight = .semibold) -> some View {
    HStack(spacing: 8) {
      label
      if arrow { Text("→").offset(x: p.hover && live ? 2 : 0) }
    }
    .font(MOButtonFont.ui(fontSize, weight))
    .foregroundStyle(color)
    .lineLimit(1)
    .fixedSize()
  }

  private var ring: some View {
    Capsule().strokeBorder(T.focus.buttonColor, lineWidth: T.focusWidth)
      .padding(-(T.focusGap + T.focusWidth))
      .opacity(p.focused ? 1 : 0)
  }

  private var primary: some View {
    let fill = p.pressed && live ? T.fillPressed : p.hover && live ? T.fillHover : T.fill
    return text(T.label.buttonColor)
      .padding(.horizontal, padH)
      .frame(height: height)
      .background(Capsule().fill(fill.buttonColor))
      .shadow(color: Color.white.opacity(p.hover && !p.pressed && live ? 0.12 : 0), radius: 12)
      .scaleEffect(p.pressed && live ? 0.98 : 1)
      .overlay(ring)
      .contentShape(Capsule())
  }

  private var secondary: some View {
    text(WidgetTokens.tx.buttonColor)
      .padding(.horizontal, padH - 2)
      .frame(height: height)
      .background(Capsule().fill(Color.white.opacity(p.pressed && live ? 0.02 : p.hover && live ? 0.05 : 0)))
      .overlay(Capsule().strokeBorder((p.hover && live ? T.borderHover : T.border).buttonColor, lineWidth: 1))
      .overlay(ring)
      .contentShape(Capsule())
  }

  private var quiet: some View {
    let c = accent ? T.quietAccent : p.hover && live ? T.quietHover : T.quiet
    return text(c.buttonColor, weight: accent ? .semibold : .medium)
      .overlay(alignment: .bottom) {
        Rectangle().fill(c.buttonColor).frame(height: 1).offset(y: 1).opacity(p.hover && live ? 0.7 : 0)
      }
      .padding(.vertical, T.quietPadding)
      .opacity(p.pressed && live ? 0.7 : 1)
      .overlay(
        RoundedRectangle(cornerRadius: 6).strokeBorder(T.focus.buttonColor, lineWidth: T.focusWidth)
          .padding(.horizontal, -6).padding(.vertical, 1)
          .opacity(p.focused ? 1 : 0)
      )
      .contentShape(Rectangle())
  }
}

/// Inter Tight (gdy jest w systemie; bundel go nie niesie) albo krój systemowy — jak `OnbFont` i `WidgetUI.sans`.
enum MOButtonFont {
  static let hasInterTight = NSFontManager.shared.availableFontFamilies.contains("Inter Tight")
  static func ui(_ size: CGFloat, _ weight: Font.Weight) -> Font {
    hasInterTight ? .custom("Inter Tight", size: size).weight(weight) : .system(size: size, weight: weight)
  }
}

extension WidgetRGB {
  var buttonColor: Color {
    let u = unit
    return Color(.sRGB, red: u.r, green: u.g, blue: u.b, opacity: 1)
  }
}
