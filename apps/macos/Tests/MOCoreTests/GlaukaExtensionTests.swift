// Projekt 2026-11-18: karta szkicu jako rozszerzenie (Z2) i pigułka perspektywy (Z3) — czysta logika z MOCore.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaExtensionTests {
  typealias L = GlaukaExtensionLayout

  @Test func listWidthFollowsExpandedWidgetOrWiderShell() {
    #expect(L.listWidth(expandedWidth: 400, shellWidth: 320) == 400)
    #expect(L.listWidth(expandedWidth: 400, shellWidth: 460) == 460)
    #expect(L.listWidth(expandedWidth: 400, shellWidth: nil) == 400)
  }

  /// Runda 3, test 9 i przypadki 13″ z 5.1 (forma wspólna: 300…360 pt): obok postaci, węższa, pod postacią.
  @Test func surfaceFitsBesideThenNarrowsThenDropsBelowFigure() {
    #expect(L.fit(room: 526) == (360, false), "1470 pt, skorupa 400")
    #expect(L.fit(room: 431) == (359, false), "1280 pt, skorupa 400")
    #expect(L.fit(room: 372) == (300, false), "najwęższa obok postaci")
    #expect(L.fit(room: 346) == (334, true), "1280 pt, skorupa 560: pod postacią")
    #expect(L.fit(room: 100).below && L.fit(room: 100).width == 300)
  }

  @Test func besideGeometry() {
    let l = L(listWidth: 400, width: 360, below: false)
    #expect(l.extensionX == 0 && l.listX == 360 + 12 + 60, "między powierzchnią a listą: 12 + postać 52 + 8")
    #expect(l.windowWidth == l.listX + 400)
    #expect(l.windowX(notchMidX: 756) + l.listX + l.listWidth / 2 == 756, "środek listy na środku wcięcia")
    #expect(l.extensionFrame(height: 500) == CGRect(x: 0, y: 0, width: 360, height: 320), "najwyżej 320 pt")
    #expect(l.dotX == l.listX + 14)
    let b = L(listWidth: 560, width: 334, below: true)
    #expect(b.listX == 346 && b.extensionTop == 62, "pod postacią: 56 + 6 pt niżej")
    #expect(b.windowHeight(list: 100, extension: 200) == 262)
  }

  @Test func layoutCentersListOnShell() {
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    let shell = CGRect(x: 535, y: 920, width: 400, height: 36)
    let l = L.make(shell: shell, cardScene: true, expandedWidth: nil, visible: screen)
    #expect(l != nil && l?.below == false && l?.width == 360)
    if let l { #expect(l.windowX(notchMidX: shell.midX) + l.listX + l.listWidth / 2 == shell.midX) }
    #expect(L.make(shell: shell, cardScene: false, expandedWidth: nil, visible: screen) == nil)
  }

  @Test func dimmedRowKeepsContrast() {
    let r = GlaukaContrast.ratio(GlaukaContrast.dimmedText, on: GlaukaContrast.cardBackground,
                                 alpha: GlaukaContrast.dimmedRowOpacity)
    #expect(r >= GlaukaContrast.minimum, "kontrast \(r)")
    // dawne krycie 0,55 nie spełniało progu
    #expect(GlaukaContrast.ratio(GlaukaContrast.dimmedText, on: 0x000000, alpha: 0.55) < 4.5)
    #expect(abs(GlaukaContrast.ratio(0xFFFFFF, on: 0x000000) - 21) < 0.01)
  }

  @Test func motionSlidesFromUnderTheFigure() {
    #expect(GlaukaExtensionMotion.offset(progress: 0, reduceMotion: false) == 12)
    #expect(GlaukaExtensionMotion.offset(progress: 1, reduceMotion: false) == 0)
    #expect(GlaukaExtensionMotion.offset(progress: 0, reduceMotion: true) == 0, "Reduce Motion: samo przenikanie")
    #expect(GlaukaExtensionMotion.opacity(progress: 0) == 0 && GlaukaExtensionMotion.opacity(progress: 2) == 1)
    #expect(GlaukaExtensionMotion.seconds == 0.18)
  }

  // MARK: perspektywa

  private func advisors() -> [String: Advisor] {
    var m: [String: Advisor] = [Advisor.hostId: .host]
    for (id, n) in [("a1", "First principles"), ("a2", "Skeptic"), ("a3", "A very long advisor name")] {
      m[id] = Advisor(id: id, name: n, perspective: "One sentence about \(n).", enabled: true)
    }
    return m
  }

  @Test func pickerFollowsCylinder() {
    var c = GlaukaCylinder(ids: [Advisor.hostId, "a1", "a2", "a3"])
    var p = GlaukaPerspectivePicker(cylinder: c, advisors: advisors())
    #expect(p.items.map(\.id) == [Advisor.hostId, "a1", "a2", "a3"])
    #expect(p.selectedId == Advisor.hostId && p.shortName == "Glauka")
    #expect(p.fieldWidth == 304 && p.fieldHint(base: "Ask Glauka") == "Ask Glauka")
    c.choose("a1", now: 0)
    p = GlaukaPerspectivePicker(cylinder: c, advisors: advisors())
    #expect(p.shortName == "First principles", "16 znaków — całe")
    #expect(p.fieldWidth == 360 && p.fieldHint(base: "Ask Glauka") == "Ask First principles")
    #expect(p.fieldHint(base: "Goal for api?") == "Goal for api?", "cel zostaje")
    c.choose("a3", now: 0)
    p = GlaukaPerspectivePicker(cylinder: c, advisors: advisors())
    #expect(p.selected.name == "A very long advisor name")
    #expect(p.shortName == "A very long advis…" && p.shortName.count == 18)
    #expect(GlaukaPerspectivePicker.menuName(p.selected.name) == "A very long advisor name", "24 znaki w menu — całe")
    #expect(GlaukaPerspectivePicker.menuName("An even longer advisor name here").count == 24)
    c.step(1, now: 0)
    #expect(GlaukaPerspectivePicker(cylinder: c, advisors: advisors()).selectedId == Advisor.hostId)
  }

  @Test func optionArrowsStepPerspective() {
    typealias P = GlaukaPerspectivePicker
    #expect(P.stepKey(keyCode: 126, option: true, control: false) == -1)
    #expect(P.stepKey(keyCode: 125, option: true, control: false) == 1)
    #expect(P.stepKey(keyCode: 126, option: false, control: true) == nil, "⌃↑ zostaje dla Mission Control")
    #expect(P.stepKey(keyCode: 125, option: false, control: false) == nil)
    #expect(P.stepKey(keyCode: 126, option: true, control: false, command: true) == nil)
    #expect(P.stepKey(keyCode: 48, option: true, control: false) == nil)
    #expect(P.stepKeysLabel == "⌥↑ ⌥↓")
  }

  /// Runda 3, test 3: menu spod postaci, prawa krawędź = prawa krawędź postaci; przy dole ekranu nad postacią.
  @Test func menuOpensUnderFigureRightAlignedAndStaysOnScreen() {
    typealias P = GlaukaPerspectivePicker
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let size = CGSize(width: 300, height: 200)
    let owl = CGRect(x: 600, y: 880, width: 52, height: 56)
    let shell = CGRect(x: 660, y: 700, width: 400, height: 244)
    let f = P.menuFrame(owl: owl, size: size, visible: screen)
    #expect(f.maxX == owl.maxX && f.maxY == owl.minY - 4, "4 pt pod postacią, do jej prawej krawędzi")
    #expect(!f.intersects(shell), "nie wchodzi na skorupę")
    let low = CGRect(x: 600, y: 40, width: 52, height: 56)
    #expect(P.menuFrame(owl: low, size: size, visible: screen).minY == 100, "nad postacią")
    let edge = CGRect(x: 100, y: 500, width: 52, height: 56)
    #expect(P.menuFrame(owl: edge, size: size, visible: screen).minX == 0, "w visibleFrame")
    #expect(P.menuWidth == 300 && P.menuRowMinHeight == 48 && P.menuDescriptionLines == 2 && P.figureWidth == 36)
  }

  @Test func pickerWithoutAdvisorsShowsHeadOnly() {
    let p = GlaukaPerspectivePicker(cylinder: GlaukaCylinder(), advisors: [Advisor.hostId: .host])
    #expect(!p.hasAdvisors && p.shortName == "Glauka")
    #expect(p.menuRows == [.perspective(p.items[0], checked: true), .separator, .gallery])
  }

  @Test func menuRowsAndKeyboard() {
    let c = GlaukaCylinder(ids: [Advisor.hostId, "a1", "a2"], selectedId: "a1")
    let p = GlaukaPerspectivePicker(cylinder: c, advisors: advisors())
    let rows = p.menuRows
    #expect(rows.count == 5)
    #expect(rows[1] == .perspective(p.items[1], checked: true))
    #expect(rows[3] == .separator && rows[4] == .gallery)
    #expect(p.initialHighlight == 1)
    #expect(p.moveHighlight(1, by: -1) == 0 && p.moveHighlight(0, by: -1) == 0)
    #expect(p.moveHighlight(2, by: 1) == 3 && p.moveHighlight(3, by: 1) == 3, "galeria na końcu, bez zawijania")
    #expect(p.activate(2) == "a2" && p.activate(3) == nil)
    #expect(p.accessibilityLabel == "Perspective: First principles")
  }

  @Test func pickerDropsUnknownAndCapsAtSix() {
    var m = advisors()
    for i in 4...8 { m["a\(i)"] = Advisor(id: "a\(i)", name: "N\(i)", enabled: true) }
    let p = GlaukaPerspectivePicker(ids: [Advisor.hostId, "zz", "a1", "a2", "a3", "a4", "a5", "a6"], selectedId: "zz", advisors: m)
    #expect(p.items.count == 6 && p.selectedId == Advisor.hostId)
  }
}
