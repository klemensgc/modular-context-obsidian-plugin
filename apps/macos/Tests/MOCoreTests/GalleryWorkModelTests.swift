// Zakładka Work i „Delete everything…”: lista od najnowszych, data względna, projekt znika przy filtrze, wpis z samych
// faktów bez pól modelu, usuwanie w dwóch krokach (↵, spacja i powtórzenie nie usuwają; usuwa ⌘⌫ i klik; liczba w
// pytaniu = liczba w przycisku = liczba w prośbie), linie klawiszy w 332 pt bez ustępowania ⌘⌫; Learn: domyślnie
// notatki tak, historia pracy nie, słowa przycisku dla czterech kombinacji. Dane zmyślone (agent `Landing`, projekty
// `storefront`, `telemetry`).
import Foundation
import Testing
@testable import MOCore

private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
private let now = 1_900_000_000_000.0 // 2030-03-17 17:46 UTC

private func entry(_ id: String, _ title: String, project: String = "storefront", ago: Double, outcome: String = "done",
                   facts: String? = nil, extra: [String: Any] = [:]) -> [String: Any] {
  var e: [String: Any] = ["id": id, "project": project, "projectSlug": project, "title": title, "goal": "Cut the form to two steps.",
                          "done": ["Split the form"], "open": "", "outcome": outcome, "agent": "Landing", "model": "claude-sonnet-5-5",
                          "started": now - ago - 3_600_000, "ended": now - ago, "turns": 12, "files": 5, "commits": 2,
                          "session": "1f0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0", "path": "/Users/demo/.modular-context/autopilot/vault/work/\(project)/x-\(id).md"]
  if let facts { e["facts"] = facts }
  for (k, v) in extra { e[k] = v }
  return e
}

private func listed() -> GalleryWorkModel {
  var m = GalleryWorkModel()
  m.apply(list: ["entries": [
    entry("w_00000001", "Pricing page copy", ago: 9 * 86_400_000),
    entry("w_00000002", "Sign-up form in two steps", ago: 2 * 3_600_000),
    entry("w_00000003", "Scraper retry logic", project: "telemetry", ago: 86_400_000),
    entry("w_00000004", "October export", ago: 26 * 3_600_000, outcome: "partial"),
  ], "total": 4, "bytes": 9_000, "projects": [["slug": "storefront", "name": "storefront", "count": 3], ["slug": "telemetry", "name": "telemetry", "count": 1]]])
  return m
}

@Test func workListNewestFirstAndRows() {
  let m = listed()
  #expect(m.visible.map(\.id) == ["w_00000002", "w_00000003", "w_00000004", "w_00000001"])
  let r = m.row(m.visible[0], nowMs: now, calendar: utc)
  #expect(r.sign == "✓" && r.title == "Sign-up form in two steps" && r.project == "storefront" && r.date == "2h ago")
  #expect(m.row(m.visible[2], nowMs: now, calendar: utc).sign == "·")
  #expect(m.countLabel == "4 entries")
  #expect(m.filterWords().words.map(\.title) == ["all", "storefront", "telemetry"])
}

@Test func workRelativeDates() {
  let d = { (ago: Double) in GalleryWorkModel.relativeDate(now - ago, nowMs: now, calendar: utc) }
  #expect(d(5 * 60_000) == "5 min ago")
  #expect(d(3 * 3_600_000) == "3h ago")
  #expect(d(20 * 3_600_000) == "yesterday")
  #expect(d(4 * 86_400_000) == "4d ago")
  #expect(d(9 * 86_400_000) == "Mar 8")
  #expect(d(400 * 86_400_000) == "Feb 10, 2029")
}

@Test func workProjectFilterHidesProjectAndCycles() {
  var m = listed()
  m.cycleProject(1)
  #expect(m.filter == "storefront")
  #expect(m.visible.count == 3 && m.countLabel == "3 entries")
  #expect(m.row(m.visible[0], nowMs: now, calendar: utc).project == nil)
  m.cycleProject(1); #expect(m.filter == "telemetry")
  m.cycleProject(1); #expect(m.filter == nil)
  // Długi temat: projekt ustępuje pierwszy, poniżej 6 znaków znika.
  var long = GalleryWorkModel()
  long.apply(list: ["entries": [entry("w_00000009", "A very long topic that fills most of the row here", ago: 60_000)], "total": 1])
  let r = long.row(long.visible[0], nowMs: now, calendar: utc)
  #expect(r.project == nil)
  #expect(r.title.hasSuffix("…") || r.title.count <= 44)
}

@Test func workFactsEntryHasNoModelFields() {
  var m = GalleryWorkModel()
  m.apply(list: ["entries": [entry("w_00000005", "session · 6 turns, 2 files", project: "ledger", ago: 60_000, facts: "private",
                                   extra: ["goal": "SECRET GOAL", "done": ["leak"], "open": "leak"])], "total": 1])
  let e = m.visible[0]
  #expect(e.factsOnly && e.goal.isEmpty && e.done.isEmpty && e.open.isEmpty && e.outcome == .unknown)
  #expect(GalleryWorkModel.entryRows(e).isEmpty)
  #expect(GalleryWorkModel.help(e).goal == "Private project. Glauka kept the facts only.")
  #expect(m.row(e, nowMs: now, calendar: utc).sign == "")
  #expect(GalleryWorkModel.facts(e, nowMs: now, calendar: utc).map(\.label) == ["project", "files", "commits", "turns", "agent"])
}

@Test func workEntryScreenKeys() {
  var m = listed()
  #expect(m.key(.enter, isRepeat: true) == nil)
  #expect(m.screen == .list, "powtórzenie ↵ nie otwiera")
  _ = m.key(.enter, isRepeat: false)
  #expect(m.screen == .entry("w_00000002"))
  #expect(m.key(.enter, isRepeat: false) == .openNote("/Users/demo/.modular-context/autopilot/vault/work/storefront/x-w_00000002.md"))
  #expect(m.key(.commandR, isRepeat: false) == .resume("1f0e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"))
  m.resumeBlocked["w_00000002"] = "no"
  #expect(m.key(.commandR, isRepeat: false) == nil)
  #expect(m.keys.left.first { $0.key == "⌘R" }?.tone == .muted)
  _ = m.key(.escape, isRepeat: false)
  #expect(m.screen == .list)
}

@Test func workDeleteNeedsCommandDeleteOrClick() {
  var m = listed()
  #expect(m.key(.commandDelete, isRepeat: true) == nil && m.screen == .list, "powtórzenie ⌘⌫ nie otwiera usuwania")
  _ = m.key(.commandDelete, isRepeat: false)
  #expect(m.screen == .scope && m.scopeFocus == 0)
  #expect(m.key(.commandDelete, isRepeat: false) == nil && m.screen == .scope, "⌘⌫ na kroku zakresu nie usuwa")
  _ = m.key(.down, isRepeat: false)
  #expect(m.key(.enter, isRepeat: true) == nil && m.screen == .scope, "powtórzenie ↵ nie wybiera")
  _ = m.key(.enter, isRepeat: false)
  #expect(m.screen == .confirm(.project))
  for k in [WorkKey.enter, .space, .up, .down, .commandR, .other] { #expect(m.key(k, isRepeat: false) == nil, "\(k) nie usuwa") }
  #expect(m.key(.commandDelete, isRepeat: true) == nil, "powtórzenie ⌘⌫ nie usuwa")
  #expect(m.screen == .confirm(.project) && !m.deleting)
  let t = m.confirmText(.project)!
  #expect(t.question == "Delete 3 entries from storefront?")
  #expect(t.button == "delete 3 entries")
  #expect(m.keys.left.first?.word == "delete 3 entries" && m.keys.left.first?.tone == .failed)
  let fx = m.key(.commandDelete, isRepeat: false)
  #expect(fx == .delete(WorkDeleteRequest(scope: .project, id: nil, project: "storefront", expect: 3)))
  #expect(m.key(.commandDelete, isRepeat: false) == nil, "drugie ⌘⌫ w trakcie usuwania nie wysyła drugi raz")
  // Klik w czerwone słowa: ten sam efekt.
  var c = listed()
  c.askDelete(from: "w_00000003")
  _ = c.key(.enter, isRepeat: false)
  #expect(c.confirmClick() == .delete(WorkDeleteRequest(scope: .entry, id: "w_00000003", project: nil, expect: 1)))
  var a = listed()
  a.askDelete(from: a.focused?.id)
  a.scopeFocus = 2
  _ = a.key(.enter, isRepeat: false)
  #expect(a.confirmText(.all)?.question == "Delete all 4 entries of your work history?")
  // Usługa usuwa same wpisy, nie katalogi: ekran nie obiecuje zniknięcia folderu, mówi, że pliki człowieka zostają.
  for s in [WorkDeleteScope.project, .all] {
    let t = a.confirmText(s)!
    #expect(!t.sentence.contains("folder") && t.sentence.contains("Files you added"), "\(s)")
  }
  for r in a.scopeRows() { #expect(!r.help.contains("folder") && !r.help.contains("every note"), "\(r.label)") }
  #expect(a.scopeRows().dropFirst().allSatisfy { $0.help.contains("Files you added") })
  #expect(a.confirmClick() == .delete(WorkDeleteRequest(scope: .all, id: nil, project: nil, expect: 4)))
  #expect(WorkDeleteRequest(scope: .all, id: nil, project: nil, expect: 4).body == ["op": "delete", "confirm": true, "expect": 4, "scope": "all"])
}

@Test func workDeleteEscapeAndAfterDelete() {
  var m = listed()
  _ = m.key(.enter, isRepeat: false)
  _ = m.key(.commandDelete, isRepeat: false)
  _ = m.key(.enter, isRepeat: false)
  _ = m.key(.escape, isRepeat: false)
  #expect(m.screen == .scope)
  _ = m.key(.escape, isRepeat: false)
  #expect(m.screen == .entry("w_00000002"), "esc z zakresu wraca do wpisu")
  m.select(filter: "telemetry")
  m.askDelete(from: "w_00000003")
  #expect(m.scopeFocus == 1, "przy filtrze projektu fokus startuje na projekcie")
  let req = WorkDeleteRequest(scope: .project, id: nil, project: "telemetry", expect: 1)
  m.deleted(req, list: ["entries": [entry("w_00000002", "Sign-up form in two steps", ago: 60_000)], "total": 1, "deleted": 1,
                        "projects": [["slug": "storefront", "name": "storefront", "count": 1]]])
  #expect(m.screen == .list && m.filter == nil, "pusty filtr wraca na all")
  #expect(m.deleted == "1 entry deleted · telemetry")
  m.move(1)
  #expect(m.deleted == nil, "wiersz znika przy ruchu fokusu")
}

@Test func workKeyLinesFitAndDeleteNeverYields() {
  var m = listed()
  var lines = [m.keys]
  _ = m.key(.enter, isRepeat: false); lines.append(m.keys)
  _ = m.key(.commandDelete, isRepeat: false); lines.append(m.keys)
  _ = m.key(.down, isRepeat: false); _ = m.key(.down, isRepeat: false); _ = m.key(.enter, isRepeat: false); lines.append(m.keys)
  for l in lines {
    let total = SurfaceYield.keysWidth(l.left) + (l.right.isEmpty ? 0 : SurfaceTokens.keySpacing + SurfaceYield.keysWidth(l.right))
    #expect(total <= SurfaceTokens.width - 2 * SurfaceTokens.padSide, "\(l.text)")
    let kept = SurfaceYield.keyLine(l)
    if l.text.contains("⌘⌫") { #expect(kept.text.contains("⌘⌫"), "\(l.text)") }
  }
  var empty = GalleryWorkModel()
  empty.apply(list: ["entries": [], "total": 0])
  #expect(empty.isEmpty && empty.keys.text == "esc")
}

@Test func learnDeleteDefaultsAndButtons() {
  var d = LearnDelete(notesCount: 29, workCount: 8)
  #expect(d.rows.map(\.value) == ["delete", "keep"])
  #expect(d.button == "delete notes")
  #expect(d.help == "29 notes Glauka wrote (topics, preferences, decisions) and your saved prompts.", "usunięcie notatek zabiera też zebrane prompty")
  _ = d.key(.down, isRepeat: false)
  #expect(d.help == "8 entries: what your finished agents did, by project. Kept for 180 days.")
  _ = d.key(.space, isRepeat: true)
  #expect(!d.work, "powtórzenie spacji nie przełącza")
  _ = d.key(.space, isRepeat: false)
  #expect(d.button == "delete both")
  d.toggle(0)
  #expect(d.button == "delete work history")
  d.toggle(1)
  #expect(d.button == nil && d.keys.right.isEmpty)
  #expect(d.key(.commandDelete, isRepeat: false) == .none, "bez wyboru nic się nie usuwa")
  d.toggle(1)
  #expect(d.key(.enter, isRepeat: false) == .none, "↵ nie usuwa")
  #expect(d.key(.commandDelete, isRepeat: true) == .none, "powtórzenie ⌘⌫ nie usuwa")
  #expect(d.key(.commandDelete, isRepeat: false) == .delete(notes: false, work: true))
  #expect(d.key(.escape, isRepeat: false) == .cancel)
}

@Test func learnDeleteChosenEffects() {
  var f = LearnFlow()
  #expect(f.handle(.deleteChosen(notes: true, work: false)) == [.deleteScoped(notes: true, work: false)])
  #expect(f.handle(.deleteChosen(notes: false, work: true)) == [.deleteScoped(notes: false, work: true)])
  #expect(f.handle(.deleteChosen(notes: false, work: false)) == [])
}
