// Agent Gallery, integracja (korekta bramki 2): dekodery tras 2B i teksty zakładek Your prompts / Vault.
import Foundation
import Testing
@testable import MOCore

@Suite struct GalleryPromptsModelTests {
  @Test func formatowanieRozmiaruILiczb() {
    #expect(GalleryPromptsModel.size(Int(1846.3 * 1_048_576)) == "1.8 GB")
    #expect(GalleryPromptsModel.size(5 * 1_048_576) == "5.0 MB")
    #expect(GalleryPromptsModel.count(3310) == "3,310")
    #expect(GalleryPromptsModel.count(999) == "999")
    #expect(GalleryPromptsModel.count(1_234_567) == "1,234,567")
  }

  @Test func statusBeforeConsentHasFiveRowsWithCounts() {
    let o: [String: Any] = ["consent": NSNull(), "projects": [["project": "a"], ["project": "b"]],
      "sources": [["id": "claude", "path": "/Users/x/.claude", "files": 3, "bytes": 2_097_152, "lines": 40],
                  ["id": "codex", "path": "/Users/x/.codex", "files": 2, "bytes": 0]],
      "collection": NSNull(), "job": ["state": "idle", "done": 0, "total": 0]]
    let s = PromptsStatus.decode(o)!
    #expect(!s.consented && s.collection == nil && s.projects == 2)
    let rows = s.consentRows
    #expect(rows.count == 5)
    #expect(rows[1].1.contains("5 session files") && rows[1].1.contains("2.0 MB") && rows[1].1.contains("40 lines"))
    #expect(rows[3].1.hasPrefix("Nothing while collecting"))
  }

  @Test func projectsDecodeWithPrivateOffByDefault() {
    let o: [String: Any] = ["consent": NSNull(), "sources": [], "job": ["state": "idle"],
      "projects": [["project": "docs", "path": "/w/docs", "count": 12, "privateHint": false],
                   ["project": "x", "path": "/w/prywatne/x", "count": 3, "privateHint": true],
                   ["project": "bad"]]]
    let s = PromptsStatus.decode(o)!
    #expect(s.projects == 3 && s.projectList.count == 2)
    #expect(s.projectList[1] == PromptProjectInfo(name: "x", path: "/w/prywatne/x", count: 3, privateHint: true))
    #expect(s.defaultExcluded == ["/w/prywatne/x"])
  }

  @Test func statusAfterConsentAndRunningJob() {
    let o: [String: Any] = ["consent": ["at": 1, "sources": ["claude": true, "codex": true], "excluded": []], "sources": [],
      "collection": ["prompts": 21, "commands": 2, "projects": 3, "from": 1, "to": 2, "dir": "/p", "bytes": 4096],
      "job": ["state": "running", "done": 2, "total": 5]]
    let s = PromptsStatus.decode(o)!
    #expect(s.consented && s.collection?.prompts == 21 && s.job.running)
  }

  @Test func recentWindowFitLine() {
    let o: [String: Any] = ["fit": 42, "window": ["n": 50, "sessions": 6, "entries": Array(repeating: [:], count: 50),
      "groups": [["project": "landing", "agent": "Landing", "src": "claude", "count": 9, "lastAt": 1000, "last": "fix the hero"],
                 ["project": "docs", "src": "codex", "count": 3, "lastAt": 900, "last": "x"]]]]
    let w = RecentWindowInfo.decode(o)!
    #expect(w.fitLine == "42 of 50 fit in Glauka's draft · 6 sessions")
    #expect(w.groups[0].title == "landing · Landing · Claude Code" && w.groups[1].title == "docs · Codex")
    #expect(RecentWindowInfo(n: 0, found: 0, fit: 0, sessions: 0, groups: []).fitLine == "Off")
    #expect(GalleryPromptsModel.recentSizes == [0, 10, 50, 100])
  }

  @Test func vaultStatusPlanAndFiles() {
    let v = VaultInfo.decode(["exists": true, "dir": "/v", "counts": ["topics": 4, "preferences": 5, "decisions": 4],
                              "newSince": 7, "job": ["state": "idle"], "pending": ["n": 1]])!
    #expect(v.exists && v.topics == 4 && v.newSince == 7 && v.pending)
    #expect(VaultPlan.decode(["prompts": 1300, "calls": 11, "minutes": 9])!.sentence.contains("about 11 model calls"))
    let f = GalleryPromptsModel.decodeFiles(["files": [["path": "/v/topics/a.md", "rel": "topics/a.md", "type": "topic", "title": "A"]]])!
    #expect(f.count == 1 && f[0].type == "topic")
  }

  @Test func searchAndCopyLabelAndTilde() {
    let (items, total) = GalleryPromptsModel.decodeSearch(["entries": [["at": 1, "src": "codex", "project": "p", "text": "t", "h": "h1", "count": 2]], "total": 9])!
    #expect(items.count == 1 && total == 9 && items[0].srcLabel == "Codex" && items[0].count == 2)
    var m = GalleryPromptsModel(); m.copiedPath = "/a"; m.copiedAt = 1000
    #expect(m.copyLabel("/a", now: 1500) == "Copied" && m.copyLabel("/a", now: 3000) == "Copy path" && m.copyLabel("/b", now: 1500) == "Copy path")
    #expect(GlaukaCopyPath.tilde("/Users/x/.claude", home: "/Users/x") == "~/.claude")
    #expect(GalleryPromptsModel.ago(0, now: 52 * 60_000) == "52 min ago")
  }
}
