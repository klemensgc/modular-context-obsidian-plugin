// WidgetTokensTests (WP-DESKTOP DT-6; K0-77, UI-UX §5): kolory widgetu = zmienne CSS tablicy (`--bg`, `--stage`,
// `--line`, `--tx`, `--tx2`, `--dim`, `--cu`, `--amber`, `--green`, `--red` w `core/.../dock-page.ts`; brak pliku →
// test pominięty z komunikatem) oraz dwa kolory wyłącznie z makiet `Notch-*` (skorupa `#000`, tor mini pierścienia
// `#3a3530`). Jeden pomarańcz, zero błękitów.
import Foundation
import Testing
@testable import MOCore

/// `core/packages/daemon/src/core/dock-page.ts` obok plików wzorcowych demona (MO_CORE albo workspace moduleone).
let dockPageFile: URL? = {
  guard let fx = hooksFixturesDir else { return nil }
  let u = fx.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("core/dock-page.ts")
  return FileManager.default.fileExists(atPath: u.path) ? u : nil
}()

let dockPageMissing: Comment = "brak core/packages/daemon/src/core/dock-page.ts (MO_CORE albo workspace moduleone) — test pominięty"

/// Pierwsza definicja `--name:#rrggbb` w CSS strony.
func cssVar(_ css: String, _ name: String) -> WidgetRGB? {
  guard let r = css.range(of: "--\(name):#") else { return nil }
  let hex = css[r.upperBound...].prefix(6)
  return WidgetRGB(hex: "#" + hex)
}

@Suite struct WidgetTokensTests {
  @Test(.enabled(if: dockPageFile != nil, dockPageMissing))
  func tokenyRowneZmiennymTablicy() throws {
    let css = try String(contentsOf: try #require(dockPageFile), encoding: .utf8)
    for (name, rgb) in WidgetTokens.dockPage {
      let v = try #require(cssVar(css, name), "brak --\(name) w dock-page.ts")
      #expect(v == rgb, "--\(name): strona \(v.hex), widget \(rgb.hex)")
    }
  }

  @Test func kolorySkorupyZMakiet() {
    #expect(WidgetTokens.shell.hex == "#000000")
    #expect(WidgetTokens.restTrack.hex == "#3a3530")
    #expect(WidgetTokens.cu.hex == "#eb670f" && WidgetTokens.amber.hex == "#f3bb52")
    #expect(WidgetTokens.green.hex == "#78c985" && WidgetTokens.red.hex == "#f26b5e")
  }

  @Test func jedenPomaranczZeroBlekitow() {
    let all = WidgetTokens.dockPage.map(\.rgb) + [WidgetTokens.shell, WidgetTokens.restTrack]
    // Błękit: kanał niebieski wyraźnie ponad czerwonym i zielonym.
    #expect(!all.contains { Int($0.b) > Int($0.r) + 24 && Int($0.b) > Int($0.g) + 24 })
    #expect(WidgetHue.allCases.filter { $0.rgb == WidgetTokens.cu }.count == 1)
  }

  @Test func barwyStanow() {
    #expect(WidgetDotKind.working.hue == .cu && WidgetDotKind.waiting.hue == .amber)
    #expect(WidgetDotKind.failed.hue == .red && WidgetDotKind.done.hue == .green)
    #expect(WidgetTone.ok.hue == .green && WidgetTone.urgent.hue == .amber && WidgetTone.fail.hue == .red)
  }

  @Test func zapisSzesnastkowy() {
    #expect(WidgetRGB(hex: "#EB670F") == WidgetTokens.cu)
    #expect(WidgetRGB(hex: "eb670f") == nil && WidgetRGB(hex: "#eb67") == nil && WidgetRGB(hex: "#zzzzzz") == nil)
    #expect(cssVar(":root{--cu:#eb670f;--cu2:#ff9d6b}", "cu2") == WidgetRGB(0xFF9D6B))
  }
}
