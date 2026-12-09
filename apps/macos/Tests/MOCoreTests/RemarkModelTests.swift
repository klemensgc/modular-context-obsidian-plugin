// RemarkModelTests (WP-DESKTOP DT-13; K0-79): zdanie Glauki w widgecie — komentarz demona (`alarms[].remark`, DT-12)
// wygrywa z szablonem; przy kilku alarmach urgent zawsze nad ok (potem fail, potem najnowszy); wyłącznik
// (`settings.glauka = false`) chowa wiersz bez pustych elementów; stary demon (brak pola) = szablon lokalny;
// mina porażki przy tonie fail; plik wzorcowy demona `api-alarms-remark.json` (gałąź DT-12; brak → ręczna kopia).
import Foundation
import Testing
@testable import MOCore

private func alarm(_ id: String, _ kind: String, tone: WidgetTone, at: Double = 10, remark: String? = nil) -> WidgetAlarmItem {
  WidgetAlarmItem(agentId: id, kind: kind, at: at, tone: tone, name: id, remark: remark)
}

@Suite struct RemarkModelTests {
  @Test func urgentZawszeNadOk() {
    let ok = alarm("a", "done", tone: .ok, at: 50, remark: "Tests passed, 5 of 5.")
    let urgent = alarm("b", "needs", tone: .urgent, at: 1, remark: "Merge to master?")
    let fail = alarm("c", "needs", tone: .fail, at: 99, remark: "Build failed — check the log.")
    #expect(RemarkModel.pick([ok, urgent])?.agentId == "b")
    #expect(RemarkModel.pick([ok, fail, urgent])?.agentId == "b")
    #expect(RemarkModel.pick([ok, fail])?.agentId == "c")
    #expect(RemarkModel.pick([alarm("o1", "done", tone: .ok, at: 1), alarm("o2", "done", tone: .ok, at: 2)])?.agentId == "o2")
    var m = WidgetModel()
    m.glauka = true
    let line = RemarkModel.line(model: m, queue: [ok, urgent], link: .up)
    #expect(line?.text == "Merge to master?" && line?.tone == .urgent && line?.source == .daemon)
  }

  @Test func komentarzDemonaAlboSzablon() {
    let withRemark = RemarkModel.line(alarm: alarm("a", "done", tone: .ok, remark: "  Tests passed, 5 of 5. "))
    #expect(withRemark == GlaukaRemarkLine(text: "Tests passed, 5 of 5.", tone: .ok, face: .calm, source: .daemon))
    #expect(RemarkModel.line(alarm: alarm("Deck", "done", tone: .ok)).text == "Deck finished — take a look.")
    #expect(RemarkModel.line(alarm: alarm("Deck", "needs", tone: .urgent, remark: "")).text == "Deck needs you.")
    let fail = RemarkModel.line(alarm: alarm("Deck", "needs", tone: .fail))
    #expect(fail.text == "Deck hit an error." && fail.face == .failure && fail.source == .alarmTemplate)
    // Bez nazwy: szablony ogólne.
    #expect(RemarkModel.line(alarm: alarm("", "done", tone: .ok)).text == RemarkModel.Template.done)
    #expect(RemarkModel.line(alarm: alarm("", "needs", tone: .urgent)).text == RemarkModel.Template.answer)
    #expect(RemarkModel.line(alarm: alarm("", "needs", tone: .fail)).text == RemarkModel.Template.failed)
  }

  @Test func wylacznikChowaWiersz() {
    var m = WidgetModel()
    m.glauka = false
    #expect(RemarkModel.line(model: m, queue: [alarm("a", "done", tone: .ok, remark: "x")], link: .up) == nil)
    // W widoku: bez medalionu i zdania, mikrofon zostaje sam po prawej (zero pustych elementów).
    let s = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up)
    #expect(s.body?.glauka == nil && s.body?.trailing.mic == true && s.body?.hasGlaukaRow == true)
    // Bez mikrofonu i bez Glauki: wiersza nie ma wcale.
    m.plannerAvailable = false
    let bare = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up)
    #expect(bare.body?.hasGlaukaRow == false)
    #expect(RemarkModel.visible(nil) && RemarkModel.visible(true) && !RemarkModel.visible(false))
  }

  @Test func staryDemonSzablonLokalny() {
    let m = WidgetModel()                                            // glauka == nil
    #expect(RemarkModel.line(model: m, queue: [], link: .up)?.text == RemarkModel.Template.quiet)
  }

  @Test func szablonyZeStanu() {
    func line(_ m: WidgetModel, _ link: AgentsLink = .up) -> String? { RemarkModel.line(model: m, queue: [], link: link)?.text }
    let f = WidgetFocus(agentId: "w", name: "Tests", group: "working", ring: .measured(done: 3, total: 5), status: "",
                        elapsedMs: 1, watchedCount: 1)
    #expect(line(WidgetModel(focus: f)) == "Tests running, 3 of 5.")            // makieta: „Tests are running, 3 of 5.”
    var g = f
    g.ring = .unmeasured
    #expect(line(WidgetModel(focus: g)) == "Tests is working.")
    g.group = "needs"
    #expect(line(WidgetModel(focus: g)) == "Tests needs you.")
    g.failed = true
    let failLine = RemarkModel.line(model: WidgetModel(focus: g), queue: [], link: .up)
    #expect(failLine?.text == "Tests hit an error." && failLine?.face == .failure)
    g.group = "done"
    g.failed = false
    #expect(line(WidgetModel(focus: g)) == "Tests finished — take a look.")
    var three = WidgetModel()
    three.openDots = (0..<3).map { WidgetDot(agentId: "w\($0)", kind: .working) }
    #expect(line(three) == "3 agents working.")
    var one = WidgetModel()
    one.openDots = [WidgetDot(agentId: "w", kind: .working)]
    #expect(line(one) == "1 agent working.")
    let waiting = WidgetModel(waiting: WidgetWaitingLine(agentId: "n", name: "Quarterly deck", text: "?", tone: .urgent, more: 1))
    #expect(line(waiting) == "Quarterly deck needs you.")
    #expect(line(three, .down(failures: 2)) == RemarkModel.Template.down)
    #expect(line(three, .connecting) == RemarkModel.Template.connecting)
    #expect(line(WidgetModel()) == "All quiet.")
  }

  @Test func szablonyZTabow() {
    func line(_ tabs: [WidgetTab]) -> String? {
      var m = WidgetModel()
      m.tabs = tabs
      return RemarkModel.line(model: m, queue: [], link: .up)?.text
    }
    func t(_ n: String, _ s: WidgetTabState) -> WidgetTab { WidgetTab(id: n, name: n, order: 0, state: s, open: 1) }
    #expect(line([t("Main", .working), t("Deck", .needs)]) == "Deck needs you.")
    #expect(line([t("Main", .working), t("Docs", .stuck)]) == "Docs is stuck.")
    #expect(line([t("Main", .working), t("Docs", .working)]) == "2 tabs working.")
    #expect(line([t("Main", .working), t("x", .idle)]) == "Main is working.")
    #expect(line([t("Main", .done), t("x", .idle)]) == "Main finished — take a look.")
    #expect(line([t("Main", .idle)]) == "All quiet.")
    #expect(line([]) == "All quiet.")
  }

  /// WIDGET2: wiersz Glauki pokazywał surową wiadomość agenta (polecenie w backtickach ze ścieżką). Komentarz demona
  /// przechodzi tylko jako krótkie zdanie; inaczej szablon z nazwą.
  @Test func nigdySurowaWiadomoscAgenta() {
    let raw = "Run the setup yourself: `! ./scripts/setup.sh --check /Applications/Example.app`"
    let l = RemarkModel.line(alarm: alarm("modularOS", "needs", tone: .urgent, remark: raw))
    #expect(l.text == "modularOS needs you." && l.source == .alarmTemplate)
    let long = "The import did not finish because the password manager asked for confirmation twice."
    #expect(RemarkModel.line(alarm: alarm("", "done", tone: .ok, remark: long)).text == RemarkModel.Template.done)
    #expect(!RemarkModel.acceptable("Read https://example.com now"))
    #expect(!RemarkModel.acceptable("Two\nlines"))
    #expect(!RemarkModel.acceptable("Run `make`"))
    #expect(RemarkModel.acceptable("Build failed — check the log."))
    #expect(RemarkModel.acceptable("Tests passed, 5 of 5."))
    // Nazwa z kodem nie trafia do zdania; długa nazwa do 3 słów.
    #expect(RemarkModel.shortName("/private/tmp/x") == "")
    #expect(RemarkModel.shortName("Landing page copy for spring") == "Landing page copy")
    #expect(RemarkModel.clamp("one two three four five six seven eight nine") == "one two three four five six seven…")
    #expect(RemarkModel.clamp("Finished — take a look.") == "Finished — take a look.")
  }

  @Test func szablonyKrotkie() {
    let n = "Three word name"
    let all = [RemarkModel.Template.done, RemarkModel.Template.answer, RemarkModel.Template.failed,
               RemarkModel.Template.working, RemarkModel.Template.idle, RemarkModel.Template.down,
               RemarkModel.Template.connecting, RemarkModel.Template.quiet,
               RemarkModel.Template.progress(done: 12, total: 40), RemarkModel.Template.progress(done: 1, total: 2, name: n),
               RemarkModel.Template.unwatched(working: 12, waiting: 0), RemarkModel.Template.unwatched(working: 0, waiting: 3),
               RemarkModel.Template.working(n), RemarkModel.Template.needs(n), RemarkModel.Template.failed(n),
               RemarkModel.Template.stuck(n), RemarkModel.Template.done(n), RemarkModel.Template.tabsWorking(4)]
    #expect(all.allSatisfy { RemarkModel.words($0).count <= RemarkModel.maxWords && !$0.contains("\n") })
  }

  @Test func plikWzorcowyKomentarzy() throws {
    // Kształt z `core/packages/daemon/src/core/fixtures/api-alarms-remark.json` (DT-12): z pliku, gdy gałąź jest
    // scalona; inaczej ręczna kopia trzech alarmów (ok / fail / urgent) i alarmu bez `remark`.
    let fixture: Data
    if let fx = hooksFixturesDir?.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("core/fixtures/api-alarms-remark.json"), let d = try? Data(contentsOf: fx) {
      fixture = d
    } else {
      fixture = Data("""
      {"settings":{"glauka":true},"alarms":[
       {"id":"c:1","kind":"done","at":1767225601000,"remark":{"tone":"ok","text":"Tests passed, 5 of 5."}},
       {"id":"c:2","kind":"needs","at":1767225601000,"remark":{"tone":"fail","text":"Build failed — check the log."}},
       {"id":"c:3","kind":"needs","at":1767225601000,"remark":{"tone":"urgent","text":"Merge to master?"}}],
       "alarmWithoutRemark":{"id":"c:1","kind":"done","at":1767225601000}}
      """.utf8)
    }
    let s = try AgentsSnapshot.decode(fixture)
    #expect(s.glauka == true && s.alarms.count == 3)
    #expect(s.alarms.map { $0.remark?.tone } == ["ok", "fail", "urgent"])
    let m = WidgetModel(snapshot: s)
    #expect(m.alarms.map(\.tone).sorted { $0.rank > $1.rank } == [.urgent, .fail, .ok])
    let line = try #require(RemarkModel.line(model: m, queue: m.alarms, link: .up))
    #expect(line.tone == .urgent && line.source == .daemon && !line.text.isEmpty)
  }
}
