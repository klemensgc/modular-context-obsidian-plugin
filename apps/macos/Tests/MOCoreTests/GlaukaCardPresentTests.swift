// Szlif Z13–Z15 (GLAUKA-AUTOPILOT): wygląd karty szkicu jako czyste funkcje — status i powód wiersza, kolor kropki
// z grupy, notka pod listą bez powtórzeń, miniatura i zdanie o podkreśleniach, łamana linii i punkt na niej,
// szara linia do poprzedniego adresata przez 1,2 s. Dane zmyślone.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let rows = [
  GlaukaDraft.Row(agentId: "a", name: "Docs"),
  GlaukaDraft.Row(agentId: "b", name: "Deck", group: "working", reach: "working"),
  GlaukaDraft.Row(agentId: "c", name: "Forms", reach: "other-terminal", reachText: "Forms runs in iTerm. Copy and paste there."),
  GlaukaDraft.Row(agentId: "d", name: "Shell", reach: "terminal-app",
                  reachText: "Shell runs in Terminal. Sending to Terminal is off: turn on Settings › Agents › \"Type into Terminal.app windows\" or copy and paste there."),
  GlaukaDraft.Row(agentId: "e", name: "Cx", reach: "codex", reachText: "Cx runs in Codex."),
]

private func draft(to: String = "a", origin: String = "talk", marks: [GlaukaTextRange] = []) -> GlaukaDraft {
  GlaukaDraft(id: "d_1", origin: origin, prompt: "Run npm test.", to: .init(agentId: to, name: to), rows: rows, marks: marks)
}

@Suite struct GlaukaCardPresentTests {
  @Test func statusText() {
    #expect(GlaukaRowPresent.status(rows[0]) == "idle")
    #expect(GlaukaRowPresent.status(rows[1]) == "working")
    #expect(GlaukaRowPresent.status(rows[1], minutes: 4) == "working 4m")
    #expect(GlaukaRowPresent.status(rows[2]) == "iTerm")
  }

  @Test func dotHueFromWidgetGroup() {
    #expect(GlaukaRowPresent.hue(rows[1], light: .waiting) == WidgetViewState.groupHue("working"))
    #expect(GlaukaRowPresent.hue(rows[0], light: .ready) == .green)
    #expect(GlaukaRowPresent.hue(rows[2], light: .unreachable) == .dim)
    #expect(WidgetViewState.groupHue("needs") == .amber)
  }

  @Test func shortReasons() {
    #expect(GlaukaRowPresent.shortReason(rows[2]) == "iTerm · copy only")
    #expect(GlaukaRowPresent.shortReason(rows[3]) == "Terminal · off in Settings › Agents")
    #expect(GlaukaRowPresent.shortReason(rows[4]) == "Codex · copy only")
  }

  @Test func noteOnceForUnreachable() {
    var c = GlaukaDraftCard()
    _ = c.received(draft(to: "c"), now: 0)
    #expect(GlaukaRowPresent.note(card: c) == "Forms runs in iTerm. Copy and paste there.")
    _ = c.received(draft(to: "a"), now: 1)
    #expect(GlaukaRowPresent.note(card: c) == nil)
  }

  @Test func thumbAndMarksHint() {
    #expect(GlaukaRowPresent.showsThumb(draft(origin: "look")))
    #expect(!GlaukaRowPresent.showsThumb(draft()))
    #expect(GlaukaRowPresent.marksHint(draft()) == nil)
    #expect(GlaukaRowPresent.marksHint(draft(marks: [GlaukaTextRange(4, 12)])) != nil)
  }

  @Test func elbowGeometry() {
    let a = CGPoint(x: 306, y: 120), b = CGPoint(x: 338, y: 51)
    let mx = GlaukaElbow.midX(plugX: a.x, sideX: 326)
    #expect(mx == 316)
    let pts = GlaukaElbow.polyline(from: a, to: b, midX: mx)
    #expect(pts.first == a && pts.last == b)
    // Środkowy odcinek pionowy leży na midX; łamana nigdy nie wychodzi poza prostokąt końców.
    #expect(pts.contains { abs($0.x - mx) < 0.001 && abs($0.y - 114) < 0.001 })
    #expect(pts.allSatisfy { $0.x >= a.x - 0.001 && $0.x <= b.x + 0.001 && $0.y <= a.y + 0.001 && $0.y >= b.y - 0.001 })
    // Długość ≈ 10 + 69 + 22 minus skróty narożników (2 × r(2 − π/2)).
    let expected: CGFloat = 10 + 69 + 22 - 2 * 6 * (2 - .pi / 2)
    #expect(abs(GlaukaElbow.length(pts) - expected) < 0.05)
    #expect(GlaukaElbow.point(on: pts, t: 0) == a)
    #expect(GlaukaElbow.point(on: pts, t: 1) == b)
    let mid = GlaukaElbow.point(on: pts, t: 0.5)
    #expect(abs(mid.x - mx) < 0.001)
    // Ta sama wysokość: prosta.
    #expect(GlaukaElbow.polyline(from: a, to: CGPoint(x: 338, y: 120), midX: mx).count == 2)
    // Krótki pion: promień przycięty, bez pętli.
    let short = GlaukaElbow.polyline(from: a, to: CGPoint(x: 338, y: 116), midX: mx)
    #expect(short.allSatisfy { $0.y <= 120.001 && $0.y >= 115.999 })
  }

  @Test func ghostToPreviousFor1200ms() {
    var c = GlaukaDraftCard()
    _ = c.received(draft(to: "a"), now: 0)
    #expect(c.ghostTarget(now: 10) == nil)
    _ = c.pick("b", now: 1_000)
    #expect(c.ghostTarget(now: 1_500) == "a")
    #expect(c.ghostTarget(now: 2_300) == nil)
  }
}
