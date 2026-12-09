// Runda 3 karty Glauki: klik w postać = menu (nie nagranie), zwierzak perspektywy, brak ustawienia
// „Click starts listening”, ⌥↑ / ⌥↓, brak uproszczonego znaku sowy i wariantu rozszerzenia z prawej.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaRunda3Tests {
  private static var root: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
  private static func source(_ rel: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
  }
  private static func allSources() throws -> String {
    let dir = root.appendingPathComponent("Sources")
    var out = ""
    let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
    while let u = e?.nextObject() as? URL {
      if u.pathExtension == "swift" { out += (try? String(contentsOf: u, encoding: .utf8)) ?? "" }
    }
    return out
  }

  /// Test 16: stary klucz w pliku nic nie zmienia, zapis go gubi.
  @Test func clickStartsListeningIsGone() {
    let plain = WidgetSettings.decode(Data("{}".utf8))
    for v in ["true", "false"] {
      let s = WidgetSettings.decode(Data(#"{"clickStartsListening":\#(v)}"#.utf8))
      #expect(s == plain)
      #expect(!String(decoding: s.encoded(), as: UTF8.self).contains("clickStartsListening"))
    }
  }

  /// Testy 1 i 17: klik w postać woła wyłącznie menu perspektyw; „Speak” słucha, „Write” nie.
  @Test func clickOpensMenuNotRecording() throws {
    let view = try Self.source("Sources/moduleONE/Widget/GlaukaPetView.swift")
    #expect(view.contains(".onTapGesture { actions.togglePerspectiveMenu() }"))
    #expect(!view.contains("actions.tapOwl()"))
    let ctl = try Self.source("Sources/moduleONE/Widget/GlaukaPetController.swift")
    #expect(!ctl.contains("clickStartsListening"))
    #expect(!ctl.contains("loopTapOwl"), "klik w trakcie Look już nie wysyła")
    var c = GlaukaConversation()
    #expect(c.tapOwl(listen: true).contains(.startRecording), "Speak")
    var w = GlaukaConversation()
    #expect(!w.tapOwl(listen: false).contains(.startRecording), "Write")
    #expect(GlaukaFloatFlags.pill(look: true).map(\.word) == ["Write", "Speak"])
  }

  /// Test 4: doradca z arkuszem stoi przy widgecie; bez arkusza — Glauka; powrót przywraca Glaukę.
  @Test func perspectiveFigure() {
    let p = GlaukaPerspectiveFigure.pick(advisorId: "leverage", advisorSheet: "L", hostSheet: "G")
    #expect(p.id == "leverage" && p.sheet == "L")
    let none = GlaukaPerspectiveFigure.pick(advisorId: "x", advisorSheet: String?.none, hostSheet: "G")
    #expect(none.id == "glauka" && none.sheet == "G", "brak arkusza: zostaje Glauka")
    let back = GlaukaPerspectiveFigure.pick(advisorId: nil, advisorSheet: "L", hostSheet: "G")
    #expect(back.id == "glauka" && back.sheet == "G")
    #expect(GlaukaPerspectiveFigure.nameSeconds == 1.2)
  }

  /// Test 6: ⌥↑ / ⌥↓ zawijają przez Glaukę.
  @Test func optionArrowsWrapThroughGlauka() {
    var c = GlaukaCylinder(ids: [Advisor.hostId, "a", "b"])
    c.step(-1, now: 0)
    #expect(c.selectedId == "b")
    c.step(1, now: 0)
    #expect(c.selectedId == Advisor.hostId)
    #expect(GlaukaPerspectivePicker.stepKey(keyCode: 125, option: true, control: false) == 1)
  }

  /// Wielkość i dom postaci (K1): 52 × 56 pt, 8 pt od skorupy, 3 pt pod pasem.
  @Test func figureHome() {
    #expect(GlaukaFloatPlacement.owl == CGSize(width: 52, height: 56))
    let h = GlaukaFloatPlacement.home(shellMinX: 556, bandBottom: 912)
    #expect(h == CGPoint(x: 556 - 8 - 52, y: 912 - 3 - 56))
  }

  /// Test 21 i punkt 6: uproszczony znak sowy, rysunek archetypu i inicjały w kole nie wracają.
  @Test func noSimplifiedOwlMark() throws {
    let all = try Self.allSources()
    #expect(!all.contains("GlaukaMedallionMini"), "koło z dwiema kropkami")
    #expect(!all.contains("GlaukaArchetypeSketch"), "płaski rysunek archetypu")
    let head = try Self.source("Sources/moduleONE/Widget/GlaukaAdvisorHead.swift")
    #expect(!head.contains("advisor.initials"), "inicjały w kole")
    #expect(!head.contains("Circle()"))
  }

  /// Punkt 4: rozszerzenie nigdy po prawej.
  @Test func extensionNeverOnTheRight() throws {
    let all = try Self.allSources()
    #expect(!all.contains("GlaukaExtensionSide"))
    #expect(!all.contains("mirroredTrailingPad"))
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    for midX in stride(from: CGFloat(200), through: 1300, by: 50) {
      let shell = CGRect(x: midX - 200, y: 900, width: 400, height: 44)
      if let l = GlaukaExtensionLayout.make(shell: shell, cardScene: true, expandedWidth: 400, visible: screen) {
        #expect(l.extensionX + l.width <= l.listX, "rozszerzenie na lewo od listy")
        #expect(l.width <= GlaukaExtensionLayout.maxWidth)
      }
    }
  }

  /// Punkt 8: wbudowani doradcy mają prawdziwe arkusze i nazwy archetypów.
  @Test func builtinAdvisorsHaveRealSheets() throws {
    for id in ["first-principles", "understanding", "offer", "leverage"] {
      let dir = Self.root.appendingPathComponent("Resources/Advisors/\(id)")
      let look = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("look.json"))) as? [String: Any]
      #expect(look?["id"] as? String == id)
      let rows = look?["realRows"] as? [Int] ?? []
      #expect(rows.contains(0) && rows.contains(3) && rows.contains(6) && rows.contains(7))
      let size = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("sheet.webp").path)[.size] as? Int) ?? 0
      #expect(size > 1_000_000, "pełny arkusz, nie płaski rysunek")
    }
  }
}
