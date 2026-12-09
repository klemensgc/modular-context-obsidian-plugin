// Runda 3, poprawki po kontroli: rozmowa na jednej czarnej powierzchni po lewej (bez kapsuły i dymku przy sowie),
// linia klawiszy osobno dla każdego stanu, skrót Write (⌃⌥G) z wierszem w Ustawieniach i prawdziwą podpowiedzią,
// ⌘D w powierzchni, ⌥↑ / ⌥↓ przy fokusie na postaci, siatka 6 kolumn w Agent Gallery, klik w postać nie nagrywa
// (sprawdzane na treści funkcji w sterowniku, nie tylko na widoku).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaRunda3PoprawkiTests {
  private static var root: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
  private static func source(_ rel: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
  }
  /// Treść funkcji `name` (od nagłówka do zamykającej klamry na wcięciu 2 spacji).
  private static func body(of name: String, in src: String) -> String? {
    guard let r = src.range(of: "func \(name)(") else { return nil }
    let rest = src[r.upperBound...]
    guard let end = rest.range(of: "\n  }\n") else { return nil }
    return String(rest[..<end.lowerBound])
  }

  /// Klik w postać: sterownik woła wyłącznie menu perspektyw — żadnego mikrofonu, rozmowy ani wysyłki.
  @Test func perspectiveMenuBodyNeverRecords() throws {
    let ctl = try Self.source("Sources/moduleONE/Widget/GlaukaPetController.swift")
    let b = try #require(Self.body(of: "togglePerspectiveMenu", in: ctl))
    for bad in ["speak(", "openOwl(", "wave(", "startRecording", "tapOwl", "talk(", "lookPressed(", "lookSubmit(",
                "typeToGlauka(", "submit("] {
      #expect(!b.contains(bad), "klik w postać nie może wołać \(bad)")
    }
    #expect(b.contains("GlaukaOwlAnchor.toggleMenu"))
  }

  /// Rozmowa nie stoi w kapsule ani w dymku pod sową — jedna powierzchnia po lewej.
  @Test func conversationLivesInLeftSurface() throws {
    let view = try Self.source("Sources/moduleONE/Widget/GlaukaPetView.swift")
    #expect(view.contains("GlaukaConversationSurface("))
    #expect(!view.contains("GlaukaCapsuleView("), "stara kapsuła przy sowie")
    #expect(!view.contains("GlaukaReplyBubble("), "dymek odpowiedzi pod sową")
    #expect(!view.contains("GlaukaPerspectiveToken("), "żeton po prawej od postaci")
    let cap = try Self.source("Sources/moduleONE/Widget/GlaukaCapsuleView.swift")
    #expect(!cap.contains("struct GlaukaCapsuleView"))
    let surf = try Self.source("Sources/moduleONE/Widget/GlaukaConversationSurface.swift")
    #expect(!surf.contains("strokeBorder"), "bez obrysu i ramek w środku")
    #expect(surf.contains("embedded: true"))
    let advice = try Self.source("Sources/moduleONE/Widget/GlaukaAdviceBubble.swift")
    #expect(!advice.contains("strokeBorder(Color.white.opacity(GlaukaReplyStyle.strokeAlpha)"))
  }

  /// Powierzchnia zawsze na lewo od postaci; przy ciasnym ekranie pod postacią; szerokość zawsze 300…360.
  @Test func surfaceFitAndSide() {
    let wide = GlaukaSurface.fit(room: 900)
    #expect(wide.width == 360 && !wide.below)
    let mid = GlaukaSurface.fit(room: 330)
    #expect(!mid.below && mid.width >= 300 && mid.width <= 360)
    let tight = GlaukaSurface.fit(room: 200)
    #expect(tight.below && tight.width >= 300)
    let tiny = GlaukaSurface.fit(room: 20)
    #expect(tiny.below && tiny.width == 300)
    let owlLeft: CGFloat = 400
    for room in stride(from: CGFloat(0), through: 1000, by: 37) {
      let f = GlaukaSurface.fit(room: room)
      let x = GlaukaSurface.x(owlLeft: owlLeft, width: f.width, below: f.below)
      #expect(x + f.width <= owlLeft + GlaukaFloatPlacement.owl.width, "nigdy po prawej stronie postaci")
      #expect(f.width <= GlaukaSurface.maxWidth && f.width >= GlaukaSurface.minWidth)
    }
  }

  /// Linia klawiszy zmienia się ze stanem (specyfikacja §5.3).
  @Test func keyLinePerState() {
    func line(_ s: GlaukaSurface.State) -> String {
      let k = GlaukaSurface.keys(s)
      return (k.left + k.right).map { "\($0.key) \($0.word)" }.joined(separator: "|")
    }
    #expect(GlaukaSurface.state(phase: .typing, hasExchanges: false, advisor: false) == .empty)
    #expect(GlaukaSurface.state(phase: .reply, hasExchanges: true, advisor: false) == .conversation)
    #expect(GlaukaSurface.state(phase: .recording, hasExchanges: true, advisor: false) == .recording)
    #expect(GlaukaSurface.state(phase: .thinking, hasExchanges: true, advisor: true) == .waiting)
    #expect(GlaukaSurface.state(phase: .typing, hasExchanges: false, advisor: true) == .advisor)
    #expect(line(.empty).contains("⌘D speak"))
    #expect(line(.conversation).contains("⌘N new chat"))
    #expect(line(.recording).contains("esc cancel"))
    #expect(line(.waiting) == "esc stop")
    let all = [GlaukaSurface.State.empty, .conversation, .recording, .waiting, .advisor].map(line)
    #expect(Set(all).count >= 4)
    #expect(GlaukaSurface.showsRightKeys(width: 360) && !GlaukaSurface.showsRightKeys(width: 280))
    #expect(GlaukaSurface.keys(.empty).right.map(\.key) == ["⌘D"])
  }

  /// Skrót Write: domyślnie ⌃⌥G, ustępuje Look i Show/Hide, zapis „off”; podpowiedź nie kłamie.
  @Test func writeShortcut() throws {
    let plain = WidgetSettings.decode(Data("{}".utf8))
    #expect(plain.writeHotkey == .controlOptionG)
    let clash = WidgetSettings.decode(Data(#"{"lookHotkey":"ctrl+opt+g"}"#.utf8))
    #expect(clash.lookHotkey == .controlOptionG && clash.writeHotkey == nil, "Look wygrywa")
    var off = plain
    off.writeHotkey = nil
    let back = WidgetSettings.decode(off.encoded())
    #expect(back.writeHotkey == nil)
    #expect(!String(decoding: plain.encoded(), as: UTF8.self).contains("writeHotkey"))
    #expect(GlaukaHotkey.writeHelp(nil) == "Write")
    #expect(GlaukaHotkey.writeHelp("⌃⌥G") == "Write ⌃⌥G")
    #expect(GlaukaHotkey.conflictWithWrite(.controlOptionG, write: .controlOptionG) == GlaukaHotkey.sameAsWrite)
    #expect(GlaukaHotkey.writeId != GlaukaHotkey.lookId && GlaukaHotkey.writeId != GlaukaHotkey.toggleId)
    let view = try Self.source("Sources/moduleONE/Widget/GlaukaPetView.swift")
    #expect(!view.contains("\"Write ⌃⌥G\""), "podpowiedź na sztywno")
    #expect(view.contains("GlaukaHotkey.writeHelp(writeKey)"))
    let settings = try Self.source("Sources/moduleONE/Settings/SettingsView.swift")
    #expect(settings.contains("\"Write shortcut\""))
    let ctl = try Self.source("Sources/moduleONE/Widget/GlaukaPetController.swift")
    #expect(ctl.contains("GlaukaHotkeyRegistrar(id: GlaukaHotkey.writeId)"))
  }

  /// ⌘D w powierzchni mówi (także z pisania), ⌥↑ / ⌥↓ działa przy fokusie na samej postaci.
  @Test func speakAndFigureKeys() throws {
    let surf = try Self.source("Sources/moduleONE/Widget/GlaukaConversationSurface.swift")
    #expect(surf.contains(#"keyboardShortcut("d", modifiers: .command)"#))
    let ctl = try Self.source("Sources/moduleONE/Widget/GlaukaPetController.swift")
    let speak = try #require(Self.body(of: "speak", in: ctl))
    #expect(speak.contains("case .typing, .choose, .reply"), "Speak w pisaniu przechodzi w nagranie")
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: false)
    _ = c.pencil()
    #expect(c.wave().contains(.startRecording))
    let view = try Self.source("Sources/moduleONE/Widget/GlaukaPetView.swift")
    #expect(view.contains(".onKeyPress(keys: [.upArrow, .downArrow]"))
    #expect(view.contains(".focusable()"))
  }

  /// K6: siatka 6 kolumn, sekcje, podpisy przełącznika.
  @Test func galleryGrid() throws {
    #expect(GalleryGrid.columns == 6)
    #expect(GalleryGrid.figure.width == 96 && GalleryGrid.figure.height == 104)
    #expect(GalleryGrid.toggleLabel(.host) == "always on")
    let s = GalleryGrid.sections(GalleryModel())
    #expect(s.first?.title == "HOST" && s.first?.ids == [Advisor.hostId])
    #expect(s.contains { $0.title.hasPrefix("ADVISORS · ") && $0.title.hasSuffix(" IN THE MENU") })
    let view = try Self.source("Sources/moduleONE/Glauka/GalleryAgentsView.swift")
    #expect(view.contains("LazyVGrid(columns: cols"))
    #expect(view.contains("‹ All agents"))
  }
}
