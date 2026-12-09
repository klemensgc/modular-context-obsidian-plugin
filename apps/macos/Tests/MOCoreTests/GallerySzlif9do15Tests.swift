// Agent Gallery, szlif 9, 10, 14, 15: liczba plików przy ścieżce, „Copy path” per ścieżka, lista Latest, liczby
// z separatorem w zgodzie, „Preview 20”, cztery liczby planu, drzewo vaultu z kropką pewności, podgląd State/Log. Dane zmyślone.
import Foundation
import Testing
@testable import MOCore

@Suite struct GallerySzlif9do15Tests {
  @Test func plikiPodSciezka() {
    let r = ContextReport(files: [.init(path: "/w/docs/a.md", chars: 1200, clipped: false), .init(path: "/w/docs/sub/b.md", chars: 800, clipped: false),
                                  .init(path: "/w/docs-old/c.md", chars: 5, clipped: false)], chars: 2005)
    let u = r.under("/w/docs")
    #expect(u?.files == 2 && u?.chars == 2000)
    #expect(r.under("/w/none") == nil)
    #expect(ContextReport.filesLine(files: 1, chars: 840) == "1 file · 840")
    #expect(ContextReport.filesLine(files: 12, chars: 18_400) == "12 files · 18,400")
  }

  @Test func copiedTylkoPrzySkopiowanejSciezce() {
    var m = GlaukaDeskModel()
    m.copiedAt = 1_000; m.copiedPath = "/a/persona.md"
    #expect(m.copyLabel(path: "/a/persona.md", now: 1_500) == "Copied")
    #expect(m.copyLabel(path: "/a/style.md", now: 1_500) == "Copy path")
    #expect(m.copyLabel(path: nil, now: 1_500) == "Copy path")
    m.copiedPath = nil
    #expect(m.copyLabel(path: nil, now: 1_500) == "Copied")
  }

  @Test func latestPiecNajnowszych() {
    let entries: [[String: Any]] = (0..<8).map { i in ["at": 1_000 + i * 10, "src": i % 2 == 0 ? "claude" : "codex", "project": "p\(i)", "text": "Prompt \(i)\nsecond line"] }
    let w = RecentWindowInfo.decode(["window": ["n": 10, "entries": entries, "groups": [], "sessions": 3], "fit": 8])
    #expect(w?.latest.count == 5)
    #expect(w?.latest.first?.project == "p7" && w?.latest.first?.firstLine == "Prompt 7" && w?.latest.first?.srcLabel == "Codex")
  }

  @Test func zgodaLiczbySeparator() {
    let st = PromptsStatus.decode(["sources": [["id": "claude", "path": "/h/.claude", "files": 3310, "bytes": 1_936_000_000, "lines": 12_400]], "projects": 1200])
    let much = st?.consentRows.first { $0.0 == "How much" }?.1 ?? ""
    #expect(much.contains("3,310 session files") && much.contains("12,400 lines"))
  }

  @Test func preview20() {
    let items = GalleryPromptsModel.decodePreview(["sample": [["text": "Fix the FAQ.", "at": 1, "src": "claude", "project": "docs", "h": "a"]]])
    #expect(items?.count == 1 && items?.first?.project == "docs")
    #expect(GalleryPromptsModel.decodePreview([:]) == nil)
  }

  @Test func planCzteryLiczby() {
    let p = VaultPlan.decode(["prompts": 3310, "batches": 28, "calls": 29, "minutes": 14])
    #expect(p?.numbers.map(\.0) == ["3,310", "28", "29", "~14"])
    #expect(VaultPlan.decode(["prompts": 5, "calls": 2, "minutes": 1])?.batches == 2)
  }

  @Test func drzewoIKropki() {
    let f = { (rel: String, type: String, c: String?) in VaultFileItem(path: "/v/" + rel, rel: rel, type: type, title: rel, confidence: c) }
    let g = VaultTree.groups([f("decisions/b.md", "decision", nil), f("preferences/x.md", "preference", "medium"), f("START.md", "start", nil),
                              f("topics/a.md", "topic", "high")])
    #expect(g.map(\.type) == ["start", "topic", "preference", "decision"])
    #expect(f("p.md", "preference", "high").dot == .high && f("p.md", "preference", "medium").dot == .medium && f("p.md", "preference", nil).dot == .low)
  }

  @Test func podgladStateLog() {
    let x = VaultTree.sections("---\ntype: topic\n---\n# Landing\n## State\nPricing page in three tiers.\n## Log\n- 2031-03-12 asked for tiers")
    #expect(x.state == "Pricing page in three tiers.")
    #expect(x.log == "- 2031-03-12 asked for tiers")
    #expect(VaultTree.sections("Just text.").state == "Just text.")
  }

  @Test func sentViaWOdbiorze() {
    let it = GlaukaSentItem(at: 0, to: "Docs", origin: "advice", outcome: "sent", edits: 0, text: "x", via: "Leverage", id: 0)
    #expect(it.viaLabel == "via Leverage")
  }
}
