// Agent Gallery, pakiet 2A (projekt §4): zakładka Agents — Glauka pierwsza, limit 5, stany ochronne, Copy path,
// podsumowanie kontekstu, formularz „New agent”.
import Foundation
import Testing
@testable import MOCore

@Suite struct GalleryModelTests {
  static func listJSON(enabled: Int = 1, state: String = "ready") -> [String: Any] {
    var a: [[String: Any]] = [["id": "glauka", "name": "Glauka", "kind": "host", "enabled": true, "state": "ready"]]
    for i in 0..<6 {
      a.append(["id": "a\(i)", "name": "Agent \(i)", "perspective": "p\(i)", "color": "moss", "kind": "builtin",
                "enabled": i < enabled, "order": i < enabled ? i + 1 : NSNull(), "state": i == 5 ? state : "ready",
                "look": ["kind": "builtin", "ref": "first-principles"],
                "prompt": ["text": "x", "bytes": 1, "max": 8192, "path": "/Users/u/.modular-context/autopilot/characters/a\(i)/persona.md"],
                "sources": ["vault": true, "recent": false, "paths": [["path": "/Users/u/p", "kind": "dir", "confirmed": i != 2]]]])
    }
    return ["ok": true, "advisors": a, "active": "glauka", "dir": "/Users/u/.modular-context/autopilot", "limits": ["enabled": 5]]
  }

  @Test func decodesListAndPutsGlaukaFirst() throws {
    let l = try #require(AdvisorList.decode(Self.listJSON(enabled: 2)))
    var m = GalleryModel()
    m.apply(list: l)
    #expect(m.rows.first?.id == "glauka")
    #expect(m.rows[1].id == "a0" && m.rows[2].id == "a1")
    #expect(m.enabledCount == 2)
    #expect(m.rows[1].folder == "/Users/u/.modular-context/autopilot/characters/a0")
  }

  @Test func fiveEnabledBlocksTheSixth() throws {
    var m = GalleryModel()
    m.apply(list: try #require(AdvisorList.decode(Self.listJSON(enabled: 5))))
    let sixth = try #require(m.rows.first { $0.id == "a5" })
    #expect(m.toggleBlock(sixth) == GalleryFailure.enabledLimit.sentence)
    #expect(m.toggleBlock(m.rows[1]) == nil)              // wyłączyć zawsze można
    #expect(m.toggleBlock(m.rows[0]) == "Glauka is always on.")
  }

  @Test func pausedStatesHaveBadgeAndOneWayOut() throws {
    for (raw, what) in [("paused-changed", "prompt"), ("paused-unread", "read"), ("paused-paths", "paths")] {
      var m = GalleryModel()
      m.apply(list: try #require(AdvisorList.decode(Self.listJSON(enabled: 0, state: raw))))
      let a = try #require(m.rows.first { $0.id == "a5" })
      #expect(a.state.badge != nil)
      #expect(a.state.confirm?.what == what)
      #expect(m.toggleBlock(a)?.hasPrefix("Can't turn on") == true)
      #expect(GalleryModel.subtitle(a) == a.state.badge)
    }
  }

  @Test func waitingPathsAreThoseNotConfirmed() throws {
    let l = try #require(AdvisorList.decode(Self.listJSON()))
    let a2 = try #require(l.advisors.first { $0.id == "a2" })
    #expect(GalleryModel.waiting(a2).count == 1)
  }

  @Test func copyPathFlashesOnlyForThatPath() {
    var m = GalleryModel()
    m.copied("/a", at: 1000)
    #expect(m.copyLabel("/a", now: 1500) == "Copied")
    #expect(m.copyLabel("/b", now: 1500) == "Copy path")
    #expect(m.copyLabel("/a", now: 2300) == "Copy path")
  }

  @Test func contextSummaryAndClipWarning() {
    let r = ContextReport(files: [.init(path: "/a", chars: 18_000, clipped: false), .init(path: "/b", chars: 240, clipped: true)],
                          skipped: [.init(path: "/c", why: "too-large"), .init(path: "/d", why: "not-text")], chars: 18_240)
    #expect(r.summary == "2 files · 18,240 of 24,000 characters · 2 skipped (not text, too large)")
    var m = GalleryModel()
    m.reports["x"] = r
    #expect(m.clipWarning("x") != nil)
    m.reports["x"] = ContextReport(files: [.init(path: "/a", chars: 10, clipped: false)], chars: 10)
    #expect(m.clipWarning("x") == nil)
  }

  @Test func newAgentValidation() {
    var e = AdvisorEdit()
    #expect(e.problem == "Give the agent a name.")
    e.name = "Glauka"
    #expect(e.problem == "Glauka is taken.")
    e.name = "Reviewer"
    #expect(e.problem == nil)
    e.prompt = String(repeating: "x", count: 8193)
    #expect(e.problem == GlaukaDeskFailure.tooLarge.sentence)
    e.prompt = "ok"; e.paths = (0..<13).map { "/p\($0)" }
    #expect(e.problem == "Up to 12 paths.")
  }

  @Test func editOfHostIsImpossibleAndSaveValidates() throws {
    var m = GalleryModel()
    m.apply(list: try #require(AdvisorList.decode(Self.listJSON())))
    m.startEdit()
    #expect(m.edit == nil)                         // Glauka: warstwy edytuje się w Prompt
    m.select("a1"); m.startEdit()
    #expect(m.edit?.name == "Agent 1")
    m.change { $0.name = "" }
    #expect(m.beginSave() == nil)
    #expect(m.editProblem == "Give the agent a name.")
  }

  @Test func failureMapping() {
    #expect(GalleryFailure.from(status: 409, code: "enabled-limit") == .enabledLimit)
    #expect(GalleryFailure.from(status: 429, code: "calls-limit", text: "60 an hour") == .callsLimit("60 an hour"))
    #expect(GalleryFailure.from(status: 404, code: nil) == .oldService)
    #expect(GalleryFailure.from(status: 410, code: "gone") == .gone)
  }
}
