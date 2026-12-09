// Agent Gallery, pakiet 2A (projekt §5): bęben rewolweru — zatrzaski co 60°, bezwładność ≤ 6, puste komory,
// powrót do Glauki, Reduce Motion, sprężyna z przeskokiem.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaCylinderTests {
  let ids = ["glauka", "first-principles", "leverage", "subtraction"]

  @Test func glaukaAlwaysFirstAndAtMostSix() {
    let c = GlaukaCylinder(ids: ["a", "glauka", "b", "c", "d", "e", "f", "g"])
    #expect(c.count == 6)
    #expect(c.slot(0) == "glauka")
    #expect(c.slot(6) == nil)
  }

  @Test func thirtyPointsIsOneDetent() {
    var c = GlaukaCylinder(ids: ids)
    let a = c.scroll(dy: 29, momentum: false, now: 0)
    #expect(a == 0)
    #expect(c.selectedId == "glauka")
    let b = c.scroll(dy: 2, momentum: false, now: 0.01)
    #expect(b == 1)
    #expect(c.selectedId == "first-principles")
    c.release(now: 0.02)
    _ = c.tick(now: 0.02 + GlaukaCylinder.springDuration)
    #expect(c.angle == 60)
    #expect(c.position(1) == 0)
  }

  @Test func wrapsAroundOccupiedChambersOnly() {
    var c = GlaukaCylinder(ids: ids)
    c.scroll(dy: -30, momentum: false, now: 0)
    #expect(c.selectedId == "subtraction")
    c.release(now: 0)
    _ = c.tick(now: 1)
    #expect(abs(c.angle - (-60)) < 0.001)  // krótsza droga, nie 180°
  }

  @Test func momentumCappedAtSixDetents() {
    var c = GlaukaCylinder(ids: ["glauka", "a", "b", "c", "d", "e"])
    let clicks = c.scroll(dy: 30 * 20, momentum: true, now: 0)
    #expect(clicks == 6)
  }

  @Test func singleChamberDoesNotTurn() {
    var c = GlaukaCylinder(ids: ["glauka"])
    let n = c.scroll(dy: 300, momentum: false, now: 0)
    #expect(n == 0)
    #expect(c.selectedId == "glauka")
  }

  @Test func tabStepsAndBackToGlauka() {
    var c = GlaukaCylinder(ids: ids)
    c.step(1, now: 0); c.step(1, now: 0)
    #expect(c.selectedId == "leverage")
    c.step(-1, now: 0)
    #expect(c.selectedId == "first-principles")
    c.backToGlauka(now: 0)
    #expect(c.selectedId == "glauka")
  }

  @Test func removedAdvisorFallsBackToGlauka() {
    var c = GlaukaCylinder(ids: ids, selectedId: "leverage")
    #expect(c.selectedId == "leverage")
    c.setIds(["glauka", "first-principles"])
    #expect(c.selectedId == "glauka")
  }

  @Test func selectionSurvivesHide() {
    var c = GlaukaCylinder(ids: ids)
    c.choose("subtraction", now: 0)
    c.hide()
    #expect(!c.visible)
    #expect(c.selectedId == "subtraction")
  }

  @Test func hidesAfterIdle() {
    var c = GlaukaCylinder(ids: ids)
    c.scroll(dy: 30, momentum: false, now: 0)
    c.release(now: 0)
    _ = c.tick(now: 0.5)
    #expect(c.visible)
    _ = c.tick(now: 1.3)
    #expect(!c.visible)
  }

  @Test func reduceMotionJumpsWithoutSpring() {
    var c = GlaukaCylinder(ids: ids)
    c.reduceMotion = true
    c.scroll(dy: 15, momentum: false, now: 0)
    #expect(c.angle == 0)        // bez częściowego obrotu
    c.step(1, now: 0)
    #expect(!c.settling)
    #expect(c.angle == 60)
  }

  @Test func springOvershootsAboutFiveDegrees() {
    var peak = 0.0
    for i in 0...220 { peak = max(peak, GlaukaCylinder.springCurve(Double(i) / 220)) }
    let over = (peak - 1) * GlaukaCylinder.step
    #expect(over > 2 && over < 8, "przeskok \(over)°")
    #expect(GlaukaCylinder.springCurve(1) == 1)
    #expect(GlaukaCylinder.springCurve(0) == 0)
  }
}
