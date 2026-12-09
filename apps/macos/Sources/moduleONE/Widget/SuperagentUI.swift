// Niebieski „tu działa auto” (R3 W2, A1) — jedyny błękit widgetu. Kierunek A (WP-MINIMAL-A §7): przełącznik auto
// (i jego znak) zniknął z wiersza — „Auto” (✓ gdy włączone) jest w menu prawego kliku linii agenta.
import AppKit
import MOCore
import SwiftUI

enum SuperagentUI {
  /// Niebieski „tu działa auto” (kontrakt §9.2: `#5B89FF`) — jedyny błękit widgetu.
  static let blue = Color(.sRGB, red: 0x5B / 255, green: 0x89 / 255, blue: 0xFF / 255, opacity: 1)
}
