// WP-ONBOARDING2 §2 i §3.5: stan ikony paska (dwa stany, bez kropki; próg 10 s „starting”), plik `Resources/StatusIcon.pdf` (strona 12×18 pt, bez rastrów; test czyta plik z repo jak
// `LocalizableStringsTests`) oraz `MenuAgents.from` dla migawki z `mine`, bez `mine` (stary demon) i bez `tabs`.
import CoreGraphics
import Foundation
import MOCore
import Testing

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func ikona(_ d: StatusMenuDaemon = .running, starting: Int = 0) -> StatusIconState {
  StatusIconRule.state(daemon: d, startingForMs: starting)
}

private func migawka(_ json: String) throws -> AgentsSnapshot { try AgentsSnapshot.decode(Data(json.utf8)) }

private let zMine = """
{"now": 1, "agents": [
  {"id": "a1", "name": "Main", "group": "working"},
  {"id": "a2", "name": "Landing copy", "group": "needs", "question": {"text": "Which headline?", "options": [{"label": "Short"}]}},
  {"id": "a3", "name": "Release notes", "group": "needs", "permission": {"tool": "Bash", "command": "npm test"}},
  {"id": "a4", "name": "Docs", "group": "idle"},
  {"id": "o1", "name": "Old CLI", "group": "needs"},
  {"id": "o2", "name": "Spare", "group": "idle"},
  {"id": "z1", "name": "Closed", "group": "done", "closed": true}
 ],
 "mine": {"visible": ["a2", "a1", "a3", "a4"], "others": ["o1", "o2"], "othersWaiting": ["o1"],
          "pins": {"a1": {"pinned": true, "bell": true}, "a4": {"pinned": true, "bell": false}, "gone": {"bell": true}},
          "autoBell": ["a2"]},
 "tabs": [{"id": "t2", "name": "Backlog", "order": 2, "state": "idle", "open": 1},
          {"id": "t1", "name": "Main", "order": 1, "state": "working", "open": 2}],
 "focusMode": {"max": 3, "tabs": [{"tabId": "t1", "name": "Main", "at": 5}, {"tabId": "t9", "name": "Docs", "at": 6}]}
}
"""

@Suite struct MenuIconAndAgentsTests {
  // MARK: ikona §2.2

  /// Dwa stany (AKTUALIZACJE: bez białej kropki). Czekający agenci, prośby, hooki i aktualizacja
  /// są w menu (`StatusMenuLayoutTests.sygnalyDawnejKropkiSaWMenu`), nie na ikonie.
  @Test func dwaStanyIkonyBezKropki() {
    #expect(ikona() == .calm)
    #expect(ikona(.failed) == .down)
    #expect(ikona(.starting, starting: 10_000) == .calm, "dokładnie 10 s: jeszcze nie")
    #expect(ikona(.starting, starting: 10_001) == .down)
    #expect(ikona(.starting, starting: 0) == .calm)
  }

  /// Żadnej kropki w kodzie paska: `StatusMenu` nie rysuje już obrazu z kropką.
  @Test func pasekNieRysujeKropki() throws {
    let src = try String(contentsOf: ekranik.appendingPathComponent("Sources/moduleONE/App/StatusMenu.swift"), encoding: .utf8)
    #expect(!src.contains("withDot"))
    #expect(!src.contains("dotIcon"))
  }

  /// Plik ikony: wektorowy PDF, jedna strona 12×18 pt (pas kropki 3 pt + sygnet 9×18), bez obrazów rastrowych.
  @Test func plikIkonyStrona12x18() throws {
    let url = ekranik.appendingPathComponent("Resources/StatusIcon.pdf")
    let doc = try #require(CGPDFDocument(url as CFURL))
    #expect(doc.numberOfPages == 1)
    let box = try #require(doc.page(at: 1)).getBoxRect(.mediaBox)
    #expect(box.width == 12 && box.height == 18)
    let surowy = try Data(contentsOf: url)
    #expect(surowy.range(of: Data("/Subtype /Image".utf8)) == nil, "bez rastrów")
    // Źródło sygnetu i generator są w repo (budowa u testera nie uruchamia generatora).
    #expect(FileManager.default.fileExists(atPath: ekranik.appendingPathComponent("Resources/brand/rOS_sygnet_black.svg").path))
    #expect(FileManager.default.fileExists(atPath: ekranik.appendingPathComponent("scripts/sygnet-ikona.swift").path))
  }

  // MARK: MenuAgents §3.5

  /// Model sprzątania (16.11): stare pytanie (`mine.stale`) nie liczy się do czekających w menu, nawet gdy stary
  /// albo niespójny demon zostawi je w `othersWaiting`.
  @Test func starePytanieNieCzeka() throws {
    let j = zMine.replacingOccurrences(of: #""othersWaiting": ["o1"],"#, with: #""othersWaiting": ["o1"], "stale": ["o1"],"#)
    let a = MenuAgents.from(try migawka(j))
    #expect(a.waitingOthers == 0 && a.others == 2)
    #expect(!a.waiting.contains { $0.id == "o1" })
    #expect(MenuAgents.from(try migawka(zMine)).waitingOthers == 1)
  }

  @Test func zMineLiczyMoichNieSesje() throws {
    let a = MenuAgents.from(try migawka(zMine))
    #expect(a.mine == 4 && a.others == 2)
    #expect(a.waitingMine == 2 && a.workingMine == 1 && a.waitingOthers == 1)
    #expect(a.waiting == [MenuWaitingAgent(id: "a2", name: "Landing copy", ask: .question),
                          MenuWaitingAgent(id: "a3", name: "Release notes", ask: .permission),
                          MenuWaitingAgent(id: "o1", name: "Old CLI", ask: .waiting)])
    #expect(a.moreWaiting == 0)
    #expect(a.bells == 2, "a1 (dzwonek) + a2 (autoBell); wpis bez wiersza nie liczy się")
    #expect(a.pluginConnected)
    #expect(a.tabs == [MenuTab(id: "t1", name: "Main", focused: true), MenuTab(id: "t2", name: "Backlog", focused: false),
                       MenuTab(id: "t9", name: "Docs", focused: true)], "kolejność `order`, skupiony bez taba na końcu")
    #expect(a.focusNames == ["Main", "Docs"])
    #expect(a.focusedTabs.map(\.id) == ["t1", "t9"])
    let n = StatusMenuLayout.header(StatusMenuInput(agents: a))
    #expect(n == "4 agents · 2 need you")
  }

  @Test func najwyzejTrzyCzekajacychReszta() throws {
    let rows = (1...5).map { #"{"id": "n\#($0)", "name": "N\#($0)", "group": "needs"}"# }.joined(separator: ",")
    let a = MenuAgents.from(try migawka(#"{"agents": [\#(rows)], "mine": {"visible": ["n1","n2","n3","n4","n5"], "others": []}}"#))
    #expect(a.waiting.map(\.id) == ["n1", "n2", "n3"])
    #expect(a.moreWaiting == 2)
  }

  /// Stary demon bez `mine`: wszyscy żywi agenci są „moi”, zamknięci się nie liczą; bez `tabs` = bez pluginu.
  @Test func staryDemonBezMineIBezTabs() throws {
    let a = MenuAgents.from(try migawka("""
    {"agents": [{"id": "a", "name": "A", "group": "needs"}, {"id": "b", "name": "B", "group": "working"},
                {"id": "c", "name": "C", "group": "done", "closed": true}, {"id": "d", "name": "", "group": "idle", "empty": true}]}
    """))
    #expect(a.mine == 2 && a.others == 0)
    #expect(a.waitingMine == 1 && a.workingMine == 1)
    #expect(a.waiting.map(\.id) == ["a"])
    #expect(!a.pluginConnected && a.tabs.isEmpty && a.focusNames.isEmpty)
    #expect(a.bells == 0)
  }

  @Test func pustaMigawka() throws {
    #expect(MenuAgents.from(try migawka("{}")) == .empty)
    #expect(StatusMenuLayout.header(StatusMenuInput(agents: .empty)) == "No agents running")
  }
}
