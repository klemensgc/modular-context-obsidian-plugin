// Aktualizacja w tle, część 2 (17.11): pytanie o restart (treść, agenci z prawdziwego stanu), menu paska w stanach
// preparing / ready / failed, Ustawienia › About, linia w widgecie po fakcie i jej warunki, okablowanie w aplikacji
// (strażniki źródeł: bez aktywowania aplikacji przy samoczynnym pytaniu, jedna metoda w WidgetController).
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func kod(_ p: String) throws -> String {
  try String(contentsOf: repo.appendingPathComponent(p), encoding: .utf8)
}
private let b40 = "bbbbbbbbbbbb1b2c3d4e5f60718293a4b5c6d7e8"
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let ready = BackgroundUpdateState.ready(target: b40, changes: 12, preparedAt: t0)
private let preparing = BackgroundUpdateState.preparing(target: b40, since: t0)
private let failed = BackgroundUpdateState.failed(target: b40, errorClass: "budowa", sentence: nil, at: t0, log: "/l")
private let avail = GitUpdateCheck(state: .available, installed: "aaaaaaa", target: b40, changes: 12)

@Suite struct BackgroundUpdateUITests {
  // MARK: pytanie

  @Test func pytanieZAgentami() {
    let i = RestartImpact.make(working: 3, waitingAgents: 1, busy: BusySnapshot(tasksRunning: 0, pending: 1, reachable: true))
    #expect(i == RestartImpact(working: 3, waiting: 1, tasks: 0), "czekający liczeni raz")
    let p = RestartPrompt.update(changes: 12, impact: i)
    #expect(p.title == "A new version of modularOS is ready")
    #expect(p.lead == "12 changes, built and checked. Restarting takes a few seconds.")
    #expect(p.agents.hasPrefix("3 agents are working and 1 is waiting for you"))
    #expect(p.confirm == "Restart now" && p.cancel == "Later")
    #expect(p.notificationBody.contains("keep running in their terminals"))
  }

  @Test func pytanieBezAgentow() {
    let p = RestartPrompt.update(changes: 1, impact: .make(working: 0, waitingAgents: 0, busy: nil))
    #expect(p.agents == RestartPrompt.noAgents)
    #expect(p.notificationBody == p.lead, "bez zdania o agentach w powiadomieniu")
    let z = RestartImpact.make(working: 0, waitingAgents: 0, busy: BusySnapshot(tasksRunning: 2, pending: 3, reachable: true))
    #expect(z == RestartImpact(working: 0, waiting: 3, tasks: 2))
  }

  @Test func pytanieOPowrot() {
    let c = RestoreCandidate(commit: "7e3a9c15d2b4", date: ISO8601DateFormatter().date(from: "2026-11-16T15:32:00Z"), path: "/k/a.app")
    let p = RestartPrompt.goBack(c, impact: .make(working: 1, waitingAgents: 0, busy: nil), timeZone: TimeZone(identifier: "UTC")!)
    #expect(p.kind == .goBack && p.lead.hasPrefix("Version 7e3a9c1 from Nov 16, 15:32."))
    #expect(p.lead.contains("checks its signature") && p.agents.hasPrefix("1 agent is working"))
  }

  // MARK: menu

  @Test func wierszMenu() {
    #expect(GitMenuUpdate.make(enabled: false, background: true, state: ready, check: avail) == .none)
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: ready, check: avail) == .ready(changes: 12))
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: preparing, check: avail) == .preparing(changes: 12))
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: failed, check: avail) == .prepareFailed)
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: .idle, check: avail) == .available(changes: 12))
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: .idle, check: nil) == .check)
    // przełącznik wyłączony: zachowanie sprzed 17.11 (budowa i porażka w tle się nie liczą; gotowa — tak)
    #expect(GitMenuUpdate.make(enabled: true, background: false, state: preparing, check: avail) == .available(changes: 12))
    #expect(GitMenuUpdate.make(enabled: true, background: false, state: failed, check: avail) == .available(changes: 12))
    #expect(GitMenuUpdate.make(enabled: true, background: false, state: ready, check: avail) == .ready(changes: 12))
  }

  @Test func ukladMenuWTrzechStanach() {
    let r = StatusMenuLayout.entries(StatusMenuInput(update: .ready(changes: 12), version: "Version 2026-11-17 · c4f81d6"))
    #expect(r[1] == .restartToUpdate(changes: 12) && r[2] == .hint("Version 2026-11-17 · c4f81d6"))
    #expect(r[1].isAction && !r[1].dot && r[1].symbol == "arrow.clockwise.circle")
    #expect(!StatusMenuLayout.flat(r).contains(.checkUpdates), "gotowa wersja — bez Check for Updates")
    #expect(StatusMenuLayout.restartToUpdateTitle(12) == "Restart to update · 12 changes")
    let p = StatusMenuLayout.entries(StatusMenuInput(update: .preparing(changes: 12)))
    #expect(p[1] == .preparingUpdate(changes: 12) && !p[1].isAction && p[1].symbol == nil)
    #expect(StatusMenuLayout.preparingTitle(12) == "Preparing update… · 12 changes")
    #expect(StatusMenuLayout.flat(p).contains(.checkUpdates), "w trakcie budowy sprawdzanie zostaje")
    let f = StatusMenuLayout.entries(StatusMenuInput(update: .prepareFailed))
    #expect(f[1] == .prepareFailed && f[1].isAction && f[1].symbol == "exclamationmark.circle")
    #expect(StatusMenuLayout.prepareFailedTitle == "Couldn't prepare the update · Details")
    #expect(StatusMenuUpdate.from(.none) == nil && StatusMenuUpdate.from(.check) == .check)
  }

  // MARK: About

  @Test func aboutCzteryStany() {
    let utc = TimeZone(identifier: "UTC")!
    func a(_ s: BackgroundUpdateState, check: GitUpdateCheck? = nil, restore: RestoreCandidate? = nil, bg: Bool = true) -> AboutUpdatePane {
      AboutUpdatePane.make(enabled: true, background: bg, state: s, check: check, checking: false,
                           lastCheck: t0.addingTimeInterval(-14 * 60), restore: restore, now: t0, timeZone: utc)
    }
    let idle = a(.idle)
    #expect(idle.title == "Up to date" && idle.detail == "Checked 14 minutes ago." && idle.button == .checkNow)
    #expect(idle.showsToggle && idle.toggleOn && !idle.goBackEnabled && idle.goBackDetail == "No earlier version saved yet")
    let pr = a(preparing, check: avail)
    #expect(pr.title == "Preparing update · 12 changes" && pr.button == nil)
    let rd = a(ready)
    #expect(rd.title == "Update ready · 12 changes" && rd.button == .restartNow && rd.buttonTitle == "Restart now")
    let fl = a(failed)
    #expect(fl.title == "Couldn't prepare the update" && fl.button == .details)
    #expect(fl.detail == GitUpdateCopy.sentence(errorClass: "budowa"))
    let k = RestoreCandidate(commit: "7e3a9c15d2b4", date: ISO8601DateFormatter().date(from: "2026-11-16T15:32:00Z"), path: "/k")
    let z = a(.idle, restore: k)
    #expect(z.goBackEnabled && z.goBackDetail == "Version 7e3a9c1 from Nov 16, 15:32")
    #expect(a(.idle, check: avail, bg: false).button == .update)
    let off = AboutUpdatePane.make(enabled: false, background: true, state: .idle, check: nil, checking: false, lastCheck: nil,
                                   restore: k, now: t0)
    #expect(!off.showsToggle && !off.goBackEnabled && off.button == nil)
    #expect(AboutUpdatePane.checked(nil, now: t0) == "Not checked yet.")
    #expect(AboutUpdatePane.checked(t0.addingTimeInterval(-30), now: t0) == "Checked just now.")
    #expect(AboutUpdatePane.checked(t0.addingTimeInterval(-3 * 3600), now: t0) == "Checked 3 hours ago.")
  }

  // MARK: linia w widgecie

  @Test func liniaPoFakcie() {
    #expect(UpdatedLine.text(GitUpdateOutcome(ok: true, to: "abc", changes: 12)) == "modularOS updated · 12 changes")
    #expect(UpdatedLine.text(GitUpdateOutcome(ok: true, restore: true)) == "modularOS went back to the previous version")
    #expect(UpdatedLine.text(GitUpdateOutcome(ok: false, errorClass: "start")) == nil, "porażka: nigdy linia")
    #expect(UpdatedLine.allowed(resting: true, lineActive: false))
    #expect(!UpdatedLine.allowed(resting: false, lineActive: false), "rozwinięta lista albo rozłożone pytanie")
    #expect(!UpdatedLine.allowed(resting: true, lineActive: true), "stoi inna linia samoczynna")
    #expect(!UpdatedLine.allowed(resting: true, lineActive: false, glaukaCard: true),
            "n1: karta Glauki — notka poszłaby od razu na listę i przepadła; czeka")
    let o = GitUpdateOutcome.decode(Data(#"{"status":"ok","to":"abc","restore":true}"#.utf8))
    #expect(o?.restore == true)
  }

  // MARK: okablowanie (strażniki źródeł)

  @Test func okablowanie() throws {
    let g = try kod("Sources/moduleONE/Updates/GitUpdater.swift")
    // samoczynne pytanie: powiadomienie albo okno bez aktywowania (orderFrontRegardless), nigdy NSApp.activate
    let auto = try #require(g.range(of: "func askRestartIfDue()").flatMap { r in
      g.range(of: "\n  }\n", range: r.upperBound..<g.endIndex).map { String(g[r.lowerBound..<$0.lowerBound]) } })
    #expect(!auto.contains("activate") && !auto.contains("showWindow()") && auto.contains("showWindowQuietly()"))
    #expect(g.contains("RestartPromptPolicy.shouldAsk(readyTarget: t, later: loadLater(), launchedAt: launchedAt"))
    #expect(g.contains("case .restartNow:") && g.contains("restartToUpdate(busyAsked: true)"))
    let w = try kod("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(w.components(separatedBy: "func offerUpdateLine").count == 2)
    #expect(w.contains("offerLine(.note(text: text, agentId: nil))"), "istniejący mechanizm linii samoczynnych")
    #expect(w.contains("glaukaCard: glaukaCardUp)"), "n1: offerUpdateLine sprawdza kartę Glauki")
    let m = try kod("Sources/moduleONE/App/StatusMenuItems.swift")
    #expect(m.contains("case let .restartToUpdate(n):") && m.contains("case .prepareFailed:"))
  }

  /// m7: linia po aktualizacji to zwykła notka — postać `.line` (bez rozkładania, nie liczy się do zignorowań), 4 s,
  /// w kolejce za ważniejszymi; przy rozwiniętej liście `offer` jej nie pokazuje.
  @Test func liniaJakoNotkaWidgetu() {
    let k = WidgetAutoKind.note(text: BackgroundUpdateCopy.updatedLine(changes: 12), agentId: nil)
    #expect(WidgetAutoOpen.form(k, agent: nil, mine: true, linkUp: true, sending: false, memory: WidgetAutoOpenMemory()) == .line)
    var q = WidgetAutoLines()
    let r = q.offer(k, now: 1_000, expanded: false)
    #expect(r.show == k && k.deadline(shownAt: 1_000) == 1_000 + WidgetLineTiming.autoMs)
    var lista = WidgetAutoLines()
    #expect(lista.offer(k, now: 0, expanded: true, listShown: true).show == nil, "lista rozwinięta: bez linii")
    var alarm = WidgetAutoLines()
    _ = alarm.offer(.alarm(agentId: "a"), now: 0, expanded: false)
    #expect(alarm.offer(k, now: 10, expanded: false).show == nil && alarm.pending == [k], "za alarmem agenta, w kolejce")
  }
}
