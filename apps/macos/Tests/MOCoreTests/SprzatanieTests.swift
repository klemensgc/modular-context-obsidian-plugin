// SprzatanieTests (model sprzątania listy): dekoder pól `mine`
// (`rules`, `tidyable`, `stale`, `unseen`; stary demon → bez gestów), lista widgetu (szuflada „Recent”, wyszarzone stare
// pytania, „×” tylko u nieprzypiętego i niepracującego, schowane znikają od razu, „Clear finished” z licznikiem i zapasem
// wysokości) oraz akcje HTTP `POST /api/dismiss` i `POST /api/tidy` (ciała, kody demona → zdanie, identyfikatory z odpowiedzi).
import Foundation
import Testing
@testable import MOCore

private func agent(_ id: String, _ group: String, name: String? = nil, lastActive: Double = 900_000) -> WidgetAgent {
  WidgetAgent(id: id, name: name ?? id, group: group, elapsedMs: group == "working" ? 300_000 : nil, lastActive: lastActive,
              inPlugin: true)
}

/// Główna: pracuje, skończył (nieobejrzany), bezczynny, przypięty; Recent: stare pytanie, bezczynny w tle.
private func snap(tidy: Bool = true) -> AgentsSnapshot {
  let rows = [agent("work", "working"), agent("done", "done"), agent("idle", "idle"), agent("pin", "idle"),
              agent("oldq", "needs"), agent("bg", "idle")]
  var s = AgentsSnapshot(now: 1_000_000, watched: [], alarms: [], agents: rows)
  var m = WidgetMine(visible: ["done", "work", "idle", "pin"], others: ["oldq", "bg"], pins: ["pin": WidgetPin(pinned: true)])
  if tidy {
    m.tidy = true
    m.tidyable = 3
    m.stale = ["oldq"]
    m.unseen = ["done"]
  }
  s.mine = m
  return s
}

@Suite("Sprzątanie · kontrakt mine")
struct SprzatanieKontraktTests {
  @Test func dekodujePolaSprzatania() throws {
    let json = """
    {"now": 5, "agents": [{"id": "p:0:1", "name": "A", "group": "done"}, {"id": "c:x", "name": "Q", "group": "needs"}],
     "mine": {"visible": ["p:0:1"], "others": ["c:x"], "pins": {}, "othersWaiting": [],
              "rules": {"seenDoneMs": 300000, "unseenDoneMs": 7200000, "idleMs": 1800000, "recentWindowMs": 43200000,
                        "recentMax": 8, "staleQuestionMs": 43200000, "staleQuestionDropMs": 86400000, "workflowSeenKeepMs": 600000},
              "tidyable": 1, "stale": ["c:x", "obcy"], "unseen": ["p:0:1"], "nowePole": true}}
    """
    let m = try #require(try AgentsSnapshot.decode(Data(json.utf8)).mine)
    #expect(m.tidy && m.tidyable == 1 && m.stale == ["c:x"] && m.unseen == ["p:0:1"], "stale tylko z others")
  }

  @Test func staryDemonBezGestow() throws {
    let json = #"{"now": 5, "agents": [], "mine": {"visible": [], "others": [], "pins": {}}}"#
    let m = try #require(try AgentsSnapshot.decode(Data(json.utf8)).mine)
    #expect(!m.tidy && m.tidyable == 0 && m.stale.isEmpty && m.unseen.isEmpty)
    // Zły kształt pól = brak pola, `mine` zostaje.
    let zly = #"{"now": 5, "agents": [], "mine": {"visible": [], "others": [], "pins": {}, "rules": 3, "tidyable": "x", "stale": 7}}"#
    let z = try #require(try AgentsSnapshot.decode(Data(zly.utf8)).mine)
    #expect(!z.tidy && z.tidyable == 0 && z.stale.isEmpty)
  }
}

/// Widok „More” (MINIMAL-A §4.4): pełna lista wg pilności, Recent, „Clear finished”.
private func more(_ s: AgentsSnapshot, _ i: WidgetInteraction = WidgetInteraction()) -> WidgetMoreView? {
  WidgetLines.body(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(mode: .more, tabHover: nil).with(i),
                   link: .up, follow: nil, r3: WidgetR3Context(), keepOpen: false).moreView
}

private extension WidgetInteraction {
  func with(_ o: WidgetInteraction) -> WidgetInteraction {
    var x = self
    x.dismissed = o.dismissed
    return x
  }
}

@Suite("Sprzątanie · widok More")
struct SprzatanieListaTests {
  @Test func recentStareIClose() throws {
    let b = try #require(more(snap()))
    #expect(b.rows.map(\.id) == ["done", "work", "pin", "idle"], "pilność; remis: śledzony (przypięty) pierwszy")
    #expect(b.recent.map(\.id) == ["oldq", "bg"])
    let all = Dictionary(uniqueKeysWithValues: (b.rows + b.recent).map { ($0.id, $0) })
    #expect(all["oldq"]?.faded == true && all["bg"]?.faded == false)
    #expect(all["pin"]?.row?.canDismiss == false, "przypiętego nie da się schować")
    #expect(all["work"]?.row?.canDismiss == false, "pracujący zostaje")
    #expect(all["done"]?.row?.canDismiss == true && all["idle"]?.row?.canDismiss == true && all["bg"]?.row?.canDismiss == true)
    #expect(b.tidyable == 3)
  }

  @Test func schowaneZnikajaOdRazuIClearFinishedMaleje() throws {
    var i = WidgetInteraction()
    i.dismissed = ["done", "bg", "pin"]
    let b = try #require(more(snap(), i))
    #expect(b.rows.map(\.id) == ["work", "pin", "idle"], "przypięty nie znika nawet przy lokalnym schowaniu")
    #expect(b.recent.map(\.id) == ["oldq"])
    #expect(b.tidyable == 1, "dwa schowane lokalnie już się nie liczą")
  }

  @Test func staryDemonBezGestowIBezAkcji() throws {
    let b = try #require(more(snap(tidy: false)))
    #expect((b.rows + b.recent).allSatisfy { $0.row?.canDismiss == false && !$0.faded })
    #expect(b.tidyable == 0)
  }

  @Test func liniaKlawiszyDokladaWiersz() throws {
    let z = WidgetLineLayout.moreHeight(visible: 4, recent: 2, keys: true, bodyMax: 999)
    let bez = WidgetLineLayout.moreHeight(visible: 4, recent: 2, keys: false, bodyMax: 999)
    #expect(z.height == bez.height + WidgetLineLayout.keysBlock)
    #expect(WidgetLines.listKeys(tidyable: 2).left == [WidgetLines.clearFinished])
    #expect(WidgetLines.listKeys(tidyable: 0).left.isEmpty && WidgetLines.listKeys(tidyable: 0).right == [WidgetLines.backKey])
    _ = try #require(more(snap()))
  }
}

@Suite("Sprzątanie · akcje HTTP")
struct SprzatanieAkcjeTests {
  @Test func cialaIKody() {
    #expect(String(decoding: WidgetCommands.dismissBody(agentId: "p:0:2"), as: UTF8.self) == #"{"id":"p:0:2"}"#)
    #expect(String(decoding: WidgetCommands.tidyBody(), as: UTF8.self) == #"{"scope":"finished"}"#)
    let d = WidgetCommands.dismissPath
    func o(_ st: Int?, _ body: String) -> WidgetCommandOutcome { WidgetCommands.outcome(status: st, body: Data(body.utf8), path: d) }
    #expect(o(200, #"{"ok":true,"id":"p:0:2","sessionId":"s"}"#) == .ok)
    #expect(o(409, #"{"ok":false,"error":"pinned"}"#) == .refused(WidgetCommands.pinnedStaysText))
    #expect(o(409, #"{"ok":false,"error":"working"}"#) == .refused(WidgetCommands.stillWorkingText))
    #expect(o(404, #"{"ok":false,"error":"unknown"}"#) == .ok, "wiersza już nie ma na liście = cel osiągnięty")
    #expect(o(404, "Not found") == .unsupported, "stary demon bez trasy")
    #expect(o(501, #"{"ok":false,"error":"dismiss unavailable"}"#) == .unsupported)
    #expect(o(nil, "") == .unreachable)
    #expect(WidgetCommands.tidyIds(Data(#"{"ok":true,"hidden":2,"ids":["p:0:1","c:x",3]}"#.utf8)) == ["p:0:1", "c:x"])
    #expect(WidgetCommands.tidyIds(Data("zły".utf8)).isEmpty)
  }

  @Test func klientWysylaIZwracaIdentyfikatory() {
    var sent: [(String, String)] = []
    let c = WidgetCommandClient { path, body, done in
      sent.append((path, String(decoding: body, as: UTF8.self)))
      if path == WidgetCommands.tidyPath { done(200, Data(#"{"ok":true,"hidden":1,"ids":["p:0:1"],"workflows":0}"#.utf8)) }
      else { done(409, Data(#"{"ok":false,"error":"pinned"}"#.utf8)) }
    }
    var tidy: (WidgetCommandOutcome, [String])?
    c.tidy { tidy = ($0, $1) }
    var dismiss: WidgetCommandOutcome?
    c.dismiss(agentId: "p:0:5") { dismiss = $0 }
    #expect(tidy?.0 == .ok && tidy?.1 == ["p:0:1"])
    #expect(dismiss == .refused(WidgetCommands.pinnedStaysText))
    #expect(sent.map(\.0) == ["/api/tidy", "/api/dismiss"])
  }
}
