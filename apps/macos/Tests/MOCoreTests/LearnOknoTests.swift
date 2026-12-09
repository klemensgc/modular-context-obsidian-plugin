// Ekran „Let modularOS learn how you work”: liczba pojedyncza i mnoga w każdym zdaniu z liczbą, ekran bez zgody przy
// pustej historii (jedyną rozmową jest przewodnik), potwierdzenie po „Not now” z prośby agenta, wiersz „Next, if you
// want” jednym zdaniem i wstęp bez Glauki przy wyłączonym dodatku.
import Foundation
import Testing
@testable import MOCore

@Suite struct LearnOknoTests {
  private func preview(files: Int, projects: Int) -> LearnPreview {
    LearnPreview(sources: [.init(id: "claude", path: "/Users/demo/.claude", files: files, bytes: 2_048)],
                 oldest: "2026-10-02T00:00:00Z", historyLines: 4,
                 projects: (0..<projects).map { .init(name: "p\($0)", path: "/u/p\($0)", count: 1, privateHint: false) })
  }

  private func consent(files: Int, projects: Int) -> HubScreen {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(preview(files: files, projects: projects)))
    return LearnScreen.make(f)
  }

  @Test func liczbaPojedynczaIMnogaWKazdymMiejscu() {
    #expect(HubCopy.count(1, "project") == "1 project" && HubCopy.count(2, "project") == "2 projects")
    #expect(HubCopy.count(0, "project") == "0 projects" && HubCopy.count(1_240, "project") == "1,240 projects")
    // Ekran zgody: „How much” i „Leaves out”.
    let one = consent(files: 1, projects: 1).allText, two = consent(files: 2, projects: 2).allText
    #expect(one.contains { $0.hasPrefix("1 session file · ") } && one.contains { $0.hasSuffix("to today · 1 project") }, "\(one)")
    #expect(two.contains { $0.hasPrefix("2 session files · ") } && two.contains { $0.hasSuffix("to today · 2 projects") }, "\(two)")
    #expect(HubCopy.leavesOutValue(0, 1) == "0 of 1 project that looks private")
    #expect(HubCopy.leavesOutValue(1, 2) == "1 of 2 projects that look private")
    #expect(HubCopy.moreProjects(1).hasPrefix("1 more project is included."))
    #expect(HubCopy.moreProjects(3).hasPrefix("3 more projects are included."))
    #expect(HubCopy.readLead(1, 1, "October 2026") == "modularOS has read your past prompts: 1 from 1 project, October 2026 to today. Nothing has left this Mac.")
    #expect(HubCopy.readLead(5, 2, "October 2026", local: false) == "modularOS has read your past prompts: 5 from 2 projects, October 2026 to today.")
    #expect(HubCopy.learnedLead(1, 1, "2 Oct", "3 Oct") == "From 1 prompt in 1 project, 2 Oct to 3 Oct.")
    #expect(HubCopy.learnedLead(3, 2, "2 Oct", "3 Oct") == "From 3 prompts in 2 projects, 2 Oct to 3 Oct.")
    #expect(HubCopy.filesProgress(0, 1) == "0 of 1 file" && HubCopy.filesProgress(1, 3) == "1 of 3 files")
    #expect(HubCopy.filesLeftOut(1).hasPrefix("1 file could not be read and was left out."))
    #expect(HubCopy.filesLeftOut(2).hasPrefix("2 files could not be read and were left out."))
    #expect(HubCopy.readStopped(1, 1).hasPrefix("Stopped. 1 of 1 file read and saved."))
    #expect(HubCopy.learnRead(1).hasPrefix("Read 1 past prompt on this Mac.") && HubCopy.learnRead(2).hasPrefix("Read 2 past prompts "))
    #expect(HubCopy.learnDone(1).hasPrefix("Read 1 past prompt on this Mac."))
    #expect(HubCopy.notesCount(1, 1, 0, 0).hasPrefix("1 note in your vault: 1 topic, 0 preferences, 0 decisions."))
    // Wybór projektów: licznik linii przy projekcie.
    var f = LearnFlow()
    _ = f.handle(.preview(preview(files: 1, projects: 1)))
    _ = f.handle(.openProjects)
    #expect(LearnScreen.make(f).allText.contains("1 line"))
  }

  /// Usługa liczy zero plików (sama rozmowa przewodnika): jedno zdanie, bez zgody, bez liczb, bez zdania o prośbie agenta.
  @Test func pustaHistoriaBezZgody() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(LearnPreview(empty: true, sources: [.init(id: "claude", path: "/Users/demo/.claude", files: 0, bytes: 0)])))
    let s = LearnScreen.make(f, shown: AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude))
    #expect(s.blocks == [.notice(HubCopy.nothingToRead, .empty)], "\(s.allText)")
    #expect(!([s.primary].compactMap { $0 } + s.secondary + s.links).contains { $0.action == .allowRead })
    #expect(_allowsOneSentence(HubCopy.nothingToRead))
    #expect(_allowsOneSentence(HubCopy.learnSkippedConfirm))
    #expect(_allowsOneSentence(HubCopy.nextIfValue))
    #expect(f.handle(.allowRead).isEmpty, "zgoda nie pada przy pustym podglądzie")
  }

  /// „Not now” z prośby agenta: pominięcie bez przejścia dalej, potwierdzenie z „Done”; zwykłe „Not now” jak dotąd.
  @Test func notNowZProsbyAgentaZostajeNaEkranie() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(preview(files: 2, projects: 1)))
    #expect(f.handle(.notNowAsked) == [.skip])
    let s = LearnScreen.make(f, shown: AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude))
    #expect(s.blocks == [.notice(HubCopy.learnSkippedConfirm, .empty)] && s.primary == HubButton(HubCopy.done, .next))
    #expect(s.secondary.isEmpty && s.links.isEmpty)
    // Następne wejście w krok: zwykły stan pominięty z „Start now”.
    _ = f.handle(.opened)
    #expect(LearnScreen.make(f).primary?.action == .learnStart)
    var g = LearnFlow()
    _ = g.handle(.preview(preview(files: 2, projects: 1)))
    #expect(g.handle(.notNow) == [.skip, .next])
  }

  @Test func wstepBezGlaukiINextJednymZdaniem() {
    var f = LearnFlow()
    _ = f.handle(.preview(preview(files: 2, projects: 1)))
    let off = LearnScreen.make(f, glauka: false)
    #expect(off.lead == HubCopy.learnLeadNoGlauka && !off.allText.contains { $0.contains("Glauka") }, "\(off.allText)")
    #expect(LearnScreen.make(f, glauka: true).lead == HubCopy.learnLead)
    // „Next, if you want”: jedno zdanie, gdy okno otworzyła trwająca rozmowa (prośba agenta) albo przewodnik żyje; obietnica
    // o promptach w rozmowie przewodnika tylko wtedy, gdy przewodnik ruszy dopiero po zgodzie (wtedy jest prawdziwa).
    func next(_ s: HubScreen) -> String? {
      for case let .table(rows) in s.blocks { if let r = rows.first(where: { $0.label == HubCopy.nextIf }) { return r.value } }
      return nil
    }
    let asked = AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude)
    #expect(next(LearnScreen.make(f, glauka: false, shown: asked)) == HubCopy.nextIfValue)
    #expect(next(LearnScreen.make(f, glauka: false, guideRunning: true)) == HubCopy.nextIfValue)
    #expect(next(LearnScreen.make(f, glauka: false)) == HubCopy.nextIfValue + " " + HubCopy.nextIfGuide)
    #expect(!HubCopy.nextIfValue.contains("chat") && !HubCopy.nextIfValue.contains("set up with Claude"))
    #expect(!HubCopy.learnSkipped.contains("Glauka"))
  }
}

/// Jedno zdanie: jedna kropka na końcu i żadnej w środku.
private func _allowsOneSentence(_ s: String) -> Bool {
  s.hasSuffix(".") && !s.dropLast().contains(". ")
}
