// HubTests (onboarding 2, pakiet A, plan.md §2 „Testy”): pasek kroków okna „Set Up” ze stanu z faktów, start aplikacji
// (Connect / What's new / nic), automat Learn (dwie zgody, `learn-preview` tylko po otwarciu kroku, Stop w każdej fazie,
// pauza, każdy kod błędu), linie „Here's what I learned”, dekoder złotych plików pakietu B, rozdzielony arkusz zgód
// Glauki, ekrany kroków i teksty z projekt.md §6. Dane zmyślone; żadnych prawdziwych sesji.
import Foundation
import MOCore
import Testing

private final class Mem: FlagStorage {
  var v: [String: Any] = [:]
  func object(forKey k: String) -> Any? { v[k] }
  func set(_ value: Any?, forKey k: String) { v[k] = value }
  func removeObject(forKey k: String) { v[k] = nil }
}

/// Złote pliki pakietu B (`core/packages/daemon/src/core/testdata/onboarding/`), czytane przez #filePath.
private func golden(_ name: String) throws -> [String: Any] {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "../../../../core/packages/daemon/src/core/testdata/onboarding/\(name).json").standardized
  let data = try Data(contentsOf: url)
  return try #require((try JSONSerialization.jsonObject(with: data)) as? [String: Any])
}

private func status(_ name: String) throws -> OnboardingStatus { try #require(OnboardingStatus.decode(try golden(name))) }

// MARK: - dekoder (złote pliki B)

struct OnboardingStatusTests {
  @Test func kazdaFazaZeZlotychPlikow() throws {
    let fazy: [(String, LearnPhase)] = [("status-idle", .idle), ("status-reading", .reading), ("status-read", .read),
                                        ("status-building", .building), ("status-paused", .paused),
                                        ("status-learned", .learned), ("status-stopped", .stopped), ("status-failed", .failed)]
    for (f, p) in fazy { #expect(try status(f).learn.phase == p, "\(f)") }
  }

  @Test func odczytanoPlanIGrupyBezTresci() throws {
    let s = try status("status-read")
    #expect(s.claudeAvailable && s.advisorsTotal == 4 && s.advisorsEnabled == 4)
    #expect(s.learn.collection?.prompts == 19 && s.learn.collection?.projects == 4)
    #expect(s.learn.plan30 == LearnPlanItem(prompts: 18, calls: 2, minutes: 1))
    #expect(s.learn.recent.count == 3 && s.learn.recent[1].src == "codex")
    // Czas z usługi w milisekundach → ISO (UTC).
    #expect(s.learn.collection?.from?.hasPrefix("2025-11-18") == true)
    // Learn w Terminalu: ścieżki skilla „modularos-notes” z usługi.
    #expect(s.learn.notes == NotesPaths(vault: "/Users/test/autopilot/vault", prompts: "/Users/test/autopilot/prompts"))
  }

  @Test func wynikZeSkillaWTerminalu() throws {
    let s = try status("status-learned-terminal")
    #expect(s.learn.phase == .learned && s.learn.vault?.builtAt == nil && s.learn.vault?.preferences == 1)
    #expect(s.learn.learned?.notes.first?.title == "Plan first")
    #expect(HubSteps.row(.learn, HubFacts(onboarding: s)).label == "Done")
  }

  @Test func wynikNotatkiIVault() throws {
    let s = try status("status-learned")
    let l = try #require(s.learn.learned)
    #expect(l.topProjects == ["landing", "api", "docs"] && !l.seen && l.notes.count == 4)
    #expect(l.notes[0].type == .decision && l.notes[0].date == "2026-11-18")
    #expect(s.learn.vault?.exists == true && s.learn.vault?.preferences == 6)
  }

  @Test func pauzaMaGodzineWznowienia() throws {
    let s = try status("status-paused")
    #expect(s.learn.building?.resumeAt != nil && s.learn.building?.callsPlanned == 4)
    #expect(LearnScreen.clock(s.learn.building?.resumeAt, timeZone: TimeZone(identifier: "UTC")!) == "01:00")
  }

  @Test func bladIBezClaude() throws {
    #expect(try status("status-failed").learn.error == .noAnswer)
    #expect(try status("status-no-claude").claudeAvailable == false)
  }

  @Test func podgladLiczbIProjektow() throws {
    let p = try #require(LearnPreview.decode(try golden("learn-preview")))
    #expect(p.files == 11 && p.bytes == 61_244 && !p.empty && p.historyLines == 13)
    #expect(p.defaultExcluded.contains("/Users/test/private-notes"))
  }

  @Test func bladUslugiTo200ZOkFalse() throws {
    let d = try JSONSerialization.data(withJSONObject: try golden("error-busy"))
    let r = OnboardingClient.interpret(.response(status: 200, body: d), decode: OnboardingStatus.decode)
    #expect(r == .failure(.bad("busy")))
    #expect(OnboardingClient.interpret(.response(status: 404, body: Data()), decode: OnboardingStatus.decode) == .failure(.oldService))
    #expect(OnboardingClient.interpret(.failed(timeout: true), decode: OnboardingStatus.decode) == .failure(.unreachable))
  }

  @Test func capabilitiesOnboarding() {
    #expect(OnboardingCapability.available(fromCapabilities: Data(#"{"onboarding":1}"#.utf8)))
    #expect(!OnboardingCapability.available(fromCapabilities: Data(#"{"commander":{}}"#.utf8)))
  }

  @Test func ksztaltZadan() throws {
    let b = try #require(OnboardingClient.body(["op": "learn-read", "excluded": ["/a"]]))
    #expect(String(decoding: b, as: UTF8.self) == #"{"excluded":["\/a"],"op":"learn-read"}"#)
  }

  @Test func recentNieNiesieTekstuPromptu() throws {
    // Nawet gdy usługa dołożyłaby pole z tekstem, dekoder go nie przenosi (nie ma gdzie).
    var o = try golden("status-read")
    var l = o["learn"] as! [String: Any]
    l["recent"] = [["project": "p", "agent": NSNull(), "src": "claude", "count": 2, "lastAt": 0, "text": "SEKRET-PROMPT"]]
    o["learn"] = l
    let s = try #require(OnboardingStatus.decode(o))
    let screen = LearnScreen.make(LearnFlow(status: s.learn))
    #expect(!screen.allText.joined().contains("SEKRET-PROMPT"))
  }
}

// MARK: - pasek kroków

struct HubStepsTests {
  func label(_ id: HubStepID, _ f: HubFacts) -> String? { HubSteps.row(id, f).label }
  func mark(_ id: HubStepID, _ f: HubFacts) -> HubMark { HubSteps.row(id, f).mark }

  @Test func connectZFaktowHookow() {
    #expect(mark(.connect, HubFacts(hooks: .current)) == .done)
    #expect(mark(.connect, HubFacts(hooks: .outdated)) == .attention && label(.connect, HubFacts(hooks: .outdated)) == "Needs you")
    #expect(mark(.connect, HubFacts(hooks: .skipped)) == .skipped)
    #expect(mark(.connect, HubFacts(hooks: .missing)) == .todo)
    #expect(mark(.connect, HubFacts(hooks: nil)) == .todo, "nieznany werdykt nie świeci")
  }

  @Test func glaukaIDoradcyPotrzebujaClaude() {
    let codex = HubFacts(claude: false, codexOnly: true, onboarding: OnboardingStatus(claudeAvailable: false))
    #expect(label(.glauka, codex) == "Needs Claude or Codex" && mark(.glauka, codex) == .off)
    #expect(label(.advisors, codex) == "Needs Claude or Codex")
    #expect(mark(.glauka, HubFacts(onboarding: OnboardingStatus(glaukaUsed: true))) == .done)
    #expect(label(.advisors, HubFacts(onboarding: OnboardingStatus(advisorsEnabled: 2))) == "2 on")
  }

  @Test func silnikCodexaZdejmujeNeedsClaude() throws {
    // Usługa mówi, czym myśli Glauka (`claude.engine`): z Codexem bez Claude Code kroki nie mówią „Needs Claude or Codex”.
    func status(_ engine: Any) throws -> OnboardingStatus {
      let json: [String: Any] = ["ok": true, "v": 1, "claude": ["available": false, "engine": engine], "glauka": ["used": false],
                                 "advisors": ["enabled": 0, "total": 4], "learn": ["phase": "idle", "consented": false]]
      return try #require(OnboardingStatus.decode(data: JSONSerialization.data(withJSONObject: json)))
    }
    let codex = HubFacts(claude: false, codexOnly: true, onboarding: try status("codex"))
    #expect(!codex.needsClaude)
    #expect(label(.glauka, codex) == nil && mark(.glauka, codex) == .todo)
    #expect(label(.advisors, codex) != "Needs Claude or Codex")
    let none = HubFacts(claude: false, codexOnly: false, onboarding: try status(NSNull()))
    #expect(none.needsClaude && label(.glauka, none) == "Needs Claude or Codex")
  }

  @Test func learnKazdaFaza() {
    func f(_ p: LearnPhase, coll: Bool = false) -> HubFacts {
      var l = LearnStatus(phase: p, consented: true)
      if coll { l.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0) }
      return HubFacts(onboarding: OnboardingStatus(learn: l))
    }
    #expect(label(.learn, f(.reading)) == "Reading" && mark(.learn, f(.reading)) == .progress)
    #expect(label(.learn, f(.read)) == "Read")
    #expect(label(.learn, f(.building)) == "Writing" && label(.learn, f(.paused)) == "Writing")
    #expect(label(.learn, f(.learned)) == "Done")
    #expect(label(.learn, f(.stopped)) == "Later" && mark(.learn, f(.stopped)) != .attention, "Later nigdy nie świeci")
    #expect(label(.learn, f(.failed)) == "Needs you")
    #expect(label(.learn, f(.idle, coll: true)) == "Read", "zbiór istnieje = fakt, nie klik")
    #expect(label(.learn, f(.stopped, coll: true)) == "Read")
    #expect(label(.learn, f(.failed, coll: true)) == "Read", "błąd automatu z wcześniejszej wersji nie świeci")
    #expect(mark(.learn, f(.idle)) == .todo)
  }

  @Test func pominieteINieDlaMnieNigdyNieSwieca() {
    var fl = HubFlagSet()
    fl.skipped = [.glauka, .learn, .advisors]
    fl.notForMe = [.phone, .secrets]
    let f = HubFacts(hooks: .skipped, flags: fl)
    for r in HubSteps.derive(f) { #expect(r.mark != .attention, "\(r.id)") }
    #expect(label(.phone, f) == "Not for me" && mark(.obsidian, f) == .todo)
    #expect(label(.thisMac, f) == "All good", "pominięte i wyłączone nie wchodzą do werdyktu")
  }

  @Test func opcjonalneWlaczone() {
    #expect(label(.phone, HubFacts(remoteOn: true)) == "On" && label(.secrets, HubFacts(secretsOn: true)) == "On")
  }

  @Test func werdyktThisMac() {
    #expect(HubSteps.thisMacProblems(HubFacts()) == 0)
    #expect(HubSteps.thisMacProblems(HubFacts(daemonRunning: false)) == 1)
    #expect(HubSteps.thisMacProblems(HubFacts(hooks: .outdated)) == 1)
    #expect(HubSteps.thisMacProblems(HubFacts(hooks: .outdated, serviceMismatch: true, updatesOK: false)) == 3)
    #expect(label(.thisMac, HubFacts(hooks: .failed)) == "1 to fix")
  }

  @Test func continueIdzieDoNastepnegoNiezrobionego() {
    var fl = HubFlagSet()
    fl.skipped = [.learn]
    let f = HubFacts(onboarding: OnboardingStatus(glaukaUsed: true), flags: fl)
    #expect(HubSteps.next(after: .connect, f) == .obsidian, "Learn pominięty, Review czeka na Learn")
    #expect(HubSteps.next(after: .obsidian, f) == .tailscale)
    #expect(HubSteps.next(after: .tailscale, f) == nil, "koniec listy")
  }

  @Test func ladowanieZMenu() {
    #expect(HubSteps.landing(HubFacts(hooks: .outdated)) == .connect)
    #expect(HubSteps.landing(HubFacts(hooks: .current)) == .learn, "Glauka schowana: lista zaczyna od Learn")
    var fl = HubFlagSet(); fl.skipped = [.learn, .obsidian, .tailscale]
    #expect(HubSteps.landing(HubFacts(hooks: .current, flags: fl)) == .thisMac)
  }

  @Test func whatsNewKropkaTylkoPrzyNowosciach() {
    #expect(mark(.whatsNew, HubFacts(whatsNewPending: true)) == .new)
    #expect(mark(.whatsNew, HubFacts()) == .off)
  }

  @Test func flagiZapisITylkoTrzyRodzaje() {
    let m = Mem()
    HubFlags.skip(.learn, m); HubFlags.notForMe(.phone, m); HubFlags.markTrySeen(m)
    let f = HubFlags.load(m)
    #expect(f.skipped == [.learn] && f.notForMe == [.phone] && f.trySeen)
    HubFlags.unskip(.learn, m)
    #expect(HubFlags.load(m).skipped.isEmpty)
    #expect(Set(m.v.keys).allSatisfy { $0.hasPrefix("hub.") })
  }
}

// MARK: - start aplikacji

struct HubStartTests {
  @Test func nowaInstalacjaConnectIBezWhatsNew() {
    let m = Mem()
    #expect(HubStart.decide(storage: m, hooks: .missing) == .connect)
    #expect(HubFlags.seenLevel(m) == WhatsNew.currentLevel, "nowa instalacja nie zobaczy What's new")
  }

  @Test func hookiAktualneBezOkna() {
    let m = Mem()
    #expect(HubStart.decide(storage: m, hooks: .current) == .none)
    #expect(FirstRun.connectDone(storage: m) && HubFlags.seenLevel(m) == WhatsNew.currentLevel)
  }

  @Test func poAktualizacjiRazWhatsNew() {
    let m = Mem()
    FirstRun.markConnectDone(storage: m)
    HubFlags.saveSeenLevel(2, m)
    #expect(HubStart.decide(storage: m, hooks: .current) == .whatsNew)
    WhatsNew.markSeen(m)
    #expect(HubStart.decide(storage: m, hooks: .current) == .none, "drugi start po Got it")
  }

  @Test func poV1BezPoziomuTeżWhatsNew() {
    let m = Mem()
    m.set(1, forKey: "onboarding.completedVersion")
    let d = HubStart.decide(storage: m, hooks: .current)
    #expect(d == .whatsNew || d == .none)
    #expect(FirstRun.connectDone(storage: m))
  }

  @Test func listaNowosci() {
    #expect(WhatsNew.currentLevel == 6)
    #expect(WhatsNew.pending(seenLevel: 6).isEmpty)
    #expect(WhatsNew.pending(seenLevel: 5).count == 2)
    #expect(WhatsNew.pending(seenLevel: 4).count == 6)
    #expect(WhatsNew.pending(seenLevel: 3).count == 9)
    #expect(WhatsNew.pending(seenLevel: 2).count == 13)
    #expect(Set(WhatsNew.all.map(\.id)).count == WhatsNew.all.count, "tytuł jest identyfikatorem wiersza")
    #expect(WhatsNew.pending(seenLevel: 0).map(\.title).contains("Advisors for Glauka"))
  }
}

// MARK: - automat Learn

private let preview = LearnPreview(sources: [.init(id: "claude", path: "/Users/test/.claude", files: 4_981, bytes: 23_100_000_000)],
                                   oldest: "2025-03-02T00:00:00Z", historyLines: 900,
                                   projects: [.init(name: "landing", path: "/u/landing", count: 300, privateHint: false),
                                              .init(name: "finance-notes", path: "/u/finance-notes", count: 20, privateHint: true)])

private func st(_ p: LearnPhase, _ mod: (inout LearnStatus) -> Void = { _ in }) -> LearnStatus {
  var s = LearnStatus(phase: p, consented: p != .idle)
  mod(&s)
  return s
}

struct LearnFlowTests {
  @Test func previewTylkoPoOtwarciuEkranu() {
    // Żadne zdarzenie poza `.opened` / `.checkAgain` / `.startNow` nie prosi o learn-preview.
    let inne: [LearnEvent] = [.status(st(.idle)), .claude(true), .allowRead, .openProjects, .toggleProject("/x"), .allProjectsOff,
                              .projectsDone, .chooseScope(.all), .build, .stop, .continueReading, .tryAgain, .resultShown,
                              .failure(.unreachable)]
    for e in inne {
      var f = LearnFlow()
      #expect(!f.handle(e).contains(.preview), "\(e)")
    }
    var f = LearnFlow()
    #expect(f.handle(.opened) == [.preview])
    #expect(f.handle(.opened).isEmpty, "drugie otwarcie nie pyta drugi raz")
    var skipped = LearnFlow(skipped: true)
    #expect(skipped.handle(.opened).isEmpty, "krok pominięty nie liczy plików, dopóki ktoś nie kliknie Start now")
    #expect(skipped.handle(.startNow) == [.unskip, .preview])
  }

  @Test func pelnaDroga() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(preview))
    var s = LearnScreen.make(f)
    #expect(s.title == "Let modularOS learn how you work" && s.primary?.label == "Allow and read")
    #expect(s.allText.contains("4,981 session files · 23.1 GB"))
    #expect(s.allText.contains("March 2025 to today · 2 projects"))
    #expect(s.allText.contains("1 of 2 projects that look private"))
    #expect(f.handle(.allowRead) == [.read(excluded: ["/u/finance-notes"])])
    _ = f.handle(.status(st(.reading) { $0.reading = (1_240, 4_981) }))
    s = LearnScreen.make(f)
    #expect(s.title == "Reading your sessions" && s.allText.contains("1,240 of 4,981 files"))
    _ = f.handle(.status(st(.read) {
      $0.collection = .init(prompts: 8_412, projects: 38, from: "2025-03-02T00:00:00Z", to: nil, skippedFiles: 0)
      $0.recent = [LearnRecentGroup(project: "landing", agent: "", src: "claude", count: 12, lastAt: nil)]
      $0.plan30 = LearnPlanItem(prompts: 1_204, calls: 11, minutes: 6)
      $0.planAll = LearnPlanItem(prompts: 8_412, calls: 37, minutes: 22)
    }))
    s = LearnScreen.make(f)
    #expect(s.title == "Read. This is your work right now.")
    // Learn w Terminalu: bez wyboru zakresu i bez „Build my vault”; pudełko notatek w Terminalu.
    #expect(s.allText.contains("Write your notes together, in Terminal"))
    #expect(s.allText.contains(HubCopy.terminalBoxText))
    #expect(!s.allText.contains("Last 30 days") && !s.allText.contains("Everything") && !s.allText.contains("Build my vault"))
    #expect(!s.allText.contains("model calls"))
    #expect(s.primary?.label == "Open in Terminal" && s.primary?.action == .openNotesTerminal)
    #expect(s.secondary.map(\.label) == ["Copy command"])
    #expect(s.links.map(\.label) == ["See your prompts", "Delete everything…"])
    #expect(f.handle(.build).isEmpty, "z okna Set Up automat nie rusza")
    _ = f.handle(.status(st(.building) { $0.building = .init(scope: .all, done: 3, total: 9, callsUsed: 3, callsPlanned: 37, resumeAt: nil) }))
    s = LearnScreen.make(f)
    #expect(s.allText.contains("Started in an earlier version. 3 of 37 model calls used."))
    #expect(!s.allText.contains("batch 4 of 9") && !s.allText.contains(HubCopy.writingTitle))
    #expect(s.primary?.action == .openNotesTerminal, "trwająca budowa nie blokuje Terminala")
    _ = f.handle(.status(st(.learned) {
      $0.learned = .init(prompts: 1_204, projects: 12, from: "2026-10-19", to: "2026-11-18", topProjects: ["a", "b", "c"], seen: false,
                         notes: [LearnNote(title: "Short answers first", type: .preference, confidence: "high")])
      $0.vault = .init(exists: true, topics: 9, preferences: 6, decisions: 4, builtAt: nil, pending: false)
    }))
    s = LearnScreen.make(f)
    #expect(s.title == "Here's what I learned")
    #expect(s.allText.contains("Most of your work is in a, b and c."))
    #expect(s.allText.contains("19 notes in your vault: 9 topics, 6 preferences, 4 decisions. They are plain files. Edit or delete any of them."))
    #expect(f.handle(.resultShown) == [.seen])
  }

  @Test func wyborProjektow() {
    var f = LearnFlow()
    _ = f.handle(.opened); _ = f.handle(.preview(preview))
    _ = f.handle(.openProjects)
    #expect(LearnScreen.make(f).title == "Which projects may be read?")
    _ = f.handle(.toggleProject("/u/finance-notes"))
    _ = f.handle(.toggleProject("/u/landing"))
    _ = f.handle(.projectsDone)
    #expect(f.handle(.allowRead) == [.read(excluded: ["/u/landing"])])
    _ = f.handle(.allProjectsOff)
    #expect(f.excludedPaths.count == 2)
  }

  @Test func stopWKazdejFazie() {
    for p in [LearnPhase.reading, .building, .paused] {
      var f = LearnFlow(status: st(p))
      #expect(f.handle(.stop) == [.stop], "\(p)")
      let s = LearnScreen.make(f)
      #expect(s.secondary.map(\.label).contains("Stop") || s.buttons.contains { $0.label == "Stop" && $0.action == .stop }, "\(p)")
    }
    let r = LearnScreen.make(LearnFlow(status: st(.stopped) { $0.reading = (1_240, 4_981) }))
    #expect(r.allText.contains("Stopped. 1,240 of 4,981 files read and saved. Continue any time."))
    #expect(r.primary?.label == "Continue reading")
    let b = LearnScreen.make(LearnFlow(status: st(.stopped) {
      $0.building = .init(scope: .days30, done: 4, total: 9, callsUsed: 4, callsPlanned: 11, resumeAt: nil)
      $0.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0)
    }))
    #expect(b.title == HubCopy.readTitle && b.primary?.label == "Open in Terminal", "zatrzymanej budowy nie wznawia się z tego okna")
  }

  @Test func zdanieONiczymPozaMacemTylkoGdyPrawdziwe() {
    let coll = LearnStatus.Collection(prompts: 8_412, projects: 38, from: nil, to: nil, skippedFiles: 0)
    let czysty = LearnScreen.make(LearnFlow(status: st(.read) { $0.collection = coll }))
    #expect(czysty.lead?.hasSuffix("Nothing has left this Mac.") == true)
    for p in [LearnPhase.building, .paused, .stopped] {
      let s = LearnScreen.make(LearnFlow(status: st(p) {
        $0.collection = coll
        $0.building = .init(scope: .days30, done: 2, total: 9, callsUsed: 2, callsPlanned: 11, resumeAt: nil)
      }))
      #expect(s.allText.joined(separator: " ").contains("Started in an earlier version.") || p == .stopped, "\(p)")
      #expect(!(s.lead ?? "").contains("Nothing has left") && !s.allText.joined(separator: " ").contains("Nothing has left"), "\(p)")
      #expect(s.lead?.hasSuffix("to today.") == true, "\(p)")
    }
    let czeka = LearnScreen.make(LearnFlow(status: st(.read) {
      $0.collection = coll
      $0.vault = .init(exists: true, topics: 1, preferences: 0, decisions: 0, builtAt: nil, pending: true)
    }))
    #expect(!(czeka.lead ?? "").contains("Nothing has left"), "wynik automatu czeka na Apply = model dostał prompty")
    #expect(HubCopy.readLead(8_412, 38, "March 2025", local: false) == "modularOS has read your past prompts: 8,412 from 38 projects, March 2025 to today.")
  }

  @Test func pauzaZGodzina() {
    let f = LearnFlow(status: st(.paused) { $0.building = .init(scope: .days30, done: 2, total: 9, callsUsed: 2, callsPlanned: 11, resumeAt: "2026-11-18T14:20:00Z") })
    let s = LearnScreen.make(f, timeZone: TimeZone(identifier: "UTC")!)
    #expect(s.allText.contains("Started in an earlier version. 2 of 11 model calls used."))
    #expect(s.buttons.contains { $0.action == .stop })
  }

  @Test func kazdyKodBledu() {
    let oczekiwane: [(LearnErrorCode, String)] = [
      (.notSignedIn, HubCopy.notSignedIn), (.noAnswer, HubCopy.noAnswer), (.noClaude, HubCopy.noClaudeNotes),
      (.readFailed, HubCopy.internalError), (.internalError, HubCopy.internalError),
    ]
    for (c, t) in oczekiwane {
      let s = LearnScreen.make(LearnFlow(status: st(.failed) { $0.error = c }))
      #expect(s.allText.contains(t), "\(c)")
      #expect(s.primary != nil, "każdy błąd ma wyjście: \(c)")
    }
    let lim = LearnScreen.make(LearnFlow(status: st(.failed) { $0.error = .limit }))
    #expect(lim.allText.joined(separator: "\n").contains("Started in an earlier version."))
    let poOdczycie = LearnScreen.make(LearnFlow(status: st(.failed) {
      $0.error = .noAnswer; $0.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0)
    }))
    #expect(poOdczycie.primary?.action == .openNotesTerminal, "błąd automatu z wcześniejszej wersji → dalej Terminal")
  }

  @Test func notNowPrzyZgodzieToPominiecie() {
    var f = LearnFlow()
    _ = f.handle(.opened); _ = f.handle(.preview(preview))
    #expect(f.handle(.notNow) == [.skip, .next])
    #expect(LearnScreen.make(f).allText.contains(HubCopy.learnSkipped))
    var g = LearnFlow(status: st(.read) { $0.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0) })
    #expect(g.handle(.notNow) == [.next], "Not now przy notatkach: zero wywołań modelu, krok zostaje „Read”")
  }

  @Test func bezClaudeNotatkiNieRuszaja() {
    let paths = NotesPaths(vault: "/v/vault", prompts: "/v/prompts")
    var f = LearnFlow(claude: false, status: st(.read) {
      $0.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0); $0.notes = paths
    })
    #expect(f.handle(.build).isEmpty)
    #expect(f.handle(.openNotes).isEmpty && f.handle(.copyNotes).isEmpty, "bez Claude Code nic się nie otwiera")
    // Bez Claude Code ekran po odczycie mówi o notatkach jednym zdaniem: główny „See your prompts”, obok instalacja.
    let s = LearnScreen.make(f)
    #expect(s.allText.contains(HubCopy.noClaudeNotes))
    #expect(!s.allText.contains(HubCopy.terminalBoxTitle))
    #expect(s.primary?.action == .seePrompts && s.secondary.map(\.action) == [.installClaude])
    _ = f.handle(.claude(true))
    #expect(f.handle(.openNotes) == [.notes(.open, paths)])
    #expect(f.handle(.copyNotes) == [.notes(.copy, paths)])
    _ = f.handle(.notesDone(.copied))
    #expect(LearnScreen.make(f).allText.contains(HubCopy.notesCopied))
    var stara = LearnFlow(status: st(.read) { $0.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0) })
    #expect(stara.handle(.openNotes).isEmpty, "usługa bez ścieżek skilla = stara wersja")
    #expect(LearnScreen.make(stara).allText.contains(HubCopy.mismatch))
  }

  @Test func pustoNicDoCzytania() {
    var f = LearnFlow()
    _ = f.handle(.opened); _ = f.handle(.preview(LearnPreview(empty: true)))
    let s = LearnScreen.make(f)
    #expect(s.allText.contains(HubCopy.nothingToRead) && s.secondary.map(\.label) == ["Check again"])
    #expect(f.handle(.allowRead).isEmpty)
    #expect(f.handle(.checkAgain) == [.preview])
  }

  @Test func uslugaNieDzialaAlboStara() {
    var f = LearnFlow()
    _ = f.handle(.failure(.unreachable))
    #expect(LearnScreen.make(f).allText.contains(HubCopy.serviceDown))
    _ = f.handle(.failure(.oldService))
    #expect(LearnScreen.make(f).allText.contains(HubCopy.mismatch))
  }

  @Test func usuniecieWracaDoPoczatku() {
    var f = LearnFlow()
    _ = f.handle(.opened); _ = f.handle(.preview(preview))
    #expect(f.handle(.deleteAll) == [.delete])
    _ = f.handle(.status(st(.idle)))
    #expect(f.handle(.opened) == [.preview])
  }

  @Test func czasTemu() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(LearnScreen.ago("1970-01-12T13:36:40Z", now: now) == "10 min ago")
    #expect(LearnScreen.ago(nil, now: now) == "recently")
  }
}

// MARK: - linie wyniku

struct LearnedLinesTests {
  @Test func zdanieOProjektach() {
    #expect(LearnedLines.projectsSentence(["A"]) == "All of this work is in A.")
    #expect(LearnedLines.projectsSentence(["A", "B"]) == "Most of your work is in A and B.")
    #expect(LearnedLines.projectsSentence(["A", "B", "C", "D"]) == "Most of your work is in A, B and C.")
    #expect(LearnedLines.projectsSentence([]) == nil)
  }

  @Test func znacznikiINajwyzejPiecLinii() throws {
    let l = try #require(try status("status-learned").learn.learned)
    let lines = LearnedLines.make(l)
    #expect(lines.count == 5)
    #expect(lines[1].tag == "decision · 18 Nov" && lines[2].tag == "topic" && lines[3].tag == "preference · low")
  }
}

// MARK: - Glauka: zgody per użycie

struct GlaukaConsentSplitTests {
  @Test func talkNiePytaOEkranLookNiePytaOMikrofon() {
    #expect(GlaukaConsent.items(for: .talk) == [.microphone, .speech])
    #expect(GlaukaConsent.items(for: .look) == [.screen])
    let talk = GlaukaConsentSheet.make(.talk, [:])
    #expect(talk.title == HubCopy.talkSheetTitle && talk.rows.map(\.item) == [.microphone, .speech])
    #expect(talk.secondary == "Not now" && talk.primary == "Done")
    #expect(talk.model.rows.map(\.title) == ["Microphone", "Speech Recognition"])
    let look = GlaukaConsentSheet.make(.look, [:])
    #expect(look.title == HubCopy.lookSheetTitle && look.rows.map(\.item) == [.screen])
    #expect(look.model.rows.map(\.title) == ["Screen Recording"])
  }

  @Test func arkuszRazPerUzycie() {
    #expect(GlaukaConsent.needsSheet(.talk, [:], shownBefore: false))
    #expect(!GlaukaConsent.needsSheet(.talk, [:], shownBefore: true))
    #expect(!GlaukaConsent.needsSheet(.talk, [.microphone: .allowed, .speech: .allowed], shownBefore: false))
    #expect(GlaukaConsent.needsSheet(.look, [.microphone: .allowed, .speech: .allowed], shownBefore: false),
            "mikrofon nadany nie zwalnia z arkusza Look")
    #expect(!GlaukaConsent.needsSheet(.look, [.screen: .needsRelaunch], shownBefore: false))
  }

  @Test func restartPoNagrywaniu() {
    // Zgoda nadana, działa po ponownym otwarciu: mówi to wiersz i ma przycisk, który to robi.
    let s = GlaukaConsentSheet.make(.look, [.screen: .needsRelaunch])
    let r = s.model.rows[0]
    #expect(r.state == .needsReopen && r.action == .reopen && r.actionTitle == "Reopen modularOS")
    #expect(r.stateLine?.contains("reopen modularOS") == true)
    #expect(s.primary == "Done" && s.secondary == "Not now")
    let denied = GlaukaConsentSheet.make(.talk, [.microphone: .denied])
    #expect(denied.note == HubCopy.talkTypeStillWorks)
    #expect(denied.model.rows[0].state == .denied && denied.model.rows[0].action == .openSettings)
  }

  @Test func ekranGlaukiBezPrzyciskuZgody() {
    let s = GlaukaStep.make(GlaukaStepInput())
    #expect(s.title == "Meet Glauka" && s.primary?.label == "Show me Glauka")
    #expect(!s.buttons.map(\.label).contains("Allow"), "ekran niczego sam nie prosi")
    #expect(s.allText.contains("No permission needed"))
    let met = GlaukaStep.make(GlaukaStepInput(used: true, consent: [.microphone: .allowed, .speech: .allowed, .screen: .needsRelaunch]))
    #expect(met.title == "You've met Glauka" && met.allText.contains(HubCopy.glaukaLimits))
    #expect(GlaukaStep.make(GlaukaStepInput(needsClaude: true)).allText.contains(HubCopy.glaukaNeedsClaude))
  }
}

// MARK: - pozostałe ekrany i teksty

struct HubScreensTests {
  private func adv(_ id: String, _ on: Bool) -> Advisor { Advisor(id: id, name: id, perspective: "p", kind: "builtin", enabled: on) }

  @Test func doradcyContinueCzekaNaPierwszy() {
    let off = AdvisorsStep.make(AdvisorsStepInput(advisors: [.host, adv("First principles", false), adv("Leverage", false)]))
    #expect(off.primary?.enabled == false && off.secondary.map(\.label) == ["Skip"])
    #expect(!off.allText.contains("Glauka"), "gospodyni nie jest doradcą do włączenia")
    let on = AdvisorsStep.make(AdvisorsStepInput(advisors: [adv("First principles", true)], contextPath: "~/notes", contextChars: 30_000,
                                                 contextSkipped: 2))
    #expect(on.primary?.enabled == true)
    #expect(on.allText.contains("~/notes · 24,000 of 24,000 characters"))
    #expect(on.allText.contains("Only the first 24,000 characters are read. 2 files were left out."))
  }

  @Test func doradcyPoInstalacjiWlaczeniKrokZrobionyIOsiagalny() {
    let names = ["The Builder", "The Physicist", "The Closer", "The Strategist"]
    let f = HubFacts(hooks: .current, onboarding: OnboardingStatus(glaukaUsed: true, advisorsEnabled: 4))
    #expect(HubSteps.row(.advisors, f).mark == .done && HubSteps.row(.advisors, f).label == "4 on")
    #expect(HubSteps.next(after: .learn, f) == .obsidian, "zrobiony krok nie jest wymuszany")
    let s = AdvisorsStep.make(AdvisorsStepInput(advisors: [.host] + names.map { adv($0, true) }))
    #expect(s.primary?.enabled == true && s.secondary.isEmpty)
    #expect(s.allText.contains(HubCopy.advisorsPick) && !s.allText.contains("Pick one"))
    guard case .items(_, let items)? = s.blocks.first else { Issue.record("brak listy doradców"); return }
    #expect(items.map(\.title) == names)
    #expect(items.map(\.toggleAction) == names.map { HubAction.toggleAdvisor($0, false) }, "każdego da się wyłączyć")
  }

  @Test func opcjonalneEksperymentalneIWylaczone() {
    #expect(OptionalSteps.phone(on: false).badge == "Experimental · off")
    #expect(OptionalSteps.secrets(on: false).badge == "Experimental · off")
    // Szlif 9: bez kremowego przycisku głównego, plakietka bursztynowa.
    #expect(OptionalSteps.phone(on: false).primary == nil)
    #expect(OptionalSteps.phone(on: false).secondary.first == HubButton("Open Remote access", .openRemote))
    #expect(OptionalSteps.secrets(on: false).primary == nil && OptionalSteps.secrets(on: false).badgeAmber)
    #expect(OptionalSteps.phone(on: false).allText.contains(HubCopy.phoneWarning))
    #expect(!OptionalSteps.secrets(on: false, roughEdges: false).allText.contains(HubCopy.secretsRough))
    #expect(OptionalSteps.obsidian(found: true, vault: nil, on: false).primary?.enabled == false)
  }

  @Test func thisMac() {
    let ok = ThisMac.make(ThisMacInput(facts: HubFacts(), lastEventAgo: "2 min ago"))
    #expect(ok.title == "Everything works" && ok.allText.contains("Connected. Last event 2 min ago."))
    let down = ThisMac.make(ThisMacInput(facts: HubFacts(daemonRunning: false)))
    #expect(down.title == "1 thing needs you" && down.lead == HubCopy.thisMacDownLead)
    #expect(down.allText.contains(HubCopy.widgetWaiting) && down.allText.contains(HubCopy.supportNote))
  }

  @Test func tryNowWyszarzaBezGlaukiIDoradcow() {
    let s = TryNow.make(glaukaReady: false, advisorsReady: false)
    guard case let .items(_, items) = s.blocks[0] else { Issue.record("brak listy"); return }
    #expect(items.filter(\.dimmed).count == 3)
    #expect(s.allText.contains("Get started stays in the menu bar under modularOS › Get started…"))
  }

  @Test func whatsNew() {
    let s = WhatsNewScreen.make(WhatsNew.pending(seenLevel: 2, current: 5))
    #expect(s.title == "What's new in modularOS" && s.primary?.label == "Got it")
    #expect(s.allText.contains("One thing changed without asking. ⌥G now shows or hides Glauka."))
    #expect(s.lead == "This update added eleven things. None of them is required. Your widget works as before.")
  }

  @Test func whatsNewPoBeta3() {
    // Ekran wersji beta.4 (poziom 4) widziany z beta.3; aktualizacja z beta.3 wprost do beta.5 pokazuje siedem.
    #expect(WhatsNew.pending(seenLevel: 3, current: 5).count == 7)
    let items = WhatsNew.pending(seenLevel: 3, current: 4)
    #expect(items.map(\.title) == ["Notes in Terminal", "Glauka's card", "Phone: Hide and Close"])
    let s = WhatsNewScreen.make(items)
    #expect(s.lead == "This update added three things. None of them is required. Your widget works as before.")
    #expect(!s.allText.contains("⌥G now shows or hides Glauka"), "⌥G to nowość beta.3, nie beta.4")
    #expect(WhatsNew.pending(seenLevel: 4, current: 4).isEmpty)
    // Beta.3 ukrywała Glaukę przed zrzutami; beta.4 domyślnie nie — osoba po aktualizacji musi się o tym dowiedzieć.
    let karta = items.first { $0.title == "Glauka's card" }?.text ?? ""
    #expect(karta.contains("screenshots") && karta.contains(GlaukaShareVisibility.settingTitle))
  }

  @Test func whatsNewPoBeta4() {
    let items = WhatsNew.pending(seenLevel: 4, current: 5)
    #expect(items.map(\.title) == ["Four advisors", "Click Glauka to pick who answers", "Glauka's card on her left",
                                    "Your list of agents"])
    let s = WhatsNewScreen.make(items)
    #expect(s.lead == "This update added four things. None of them is required. Your widget works as before.")
    #expect(!s.allText.contains("⌥G now shows or hides Glauka"), "⌥G to nowość beta.3, nie beta.5")
    #expect(items.first?.action == HubButton("Pick advisors", .goTo(.advisors)))
    // Skrót Write z ustawień domyślnych, nie wpisany na sztywno.
    #expect(items[1].text.contains(GlaukaHotkey.writeDefault.display))
    // Tylko to, co jest w tej wersji: bez stanów „Needs Claude” na pulpicie, bez Multiplayera (ukryty za flagą).
    let all = s.allText.joined(separator: "\n")
    for nie in ["Needs Claude", "Multiplayer", "bubble"] { #expect(!all.contains(nie), "\(nie)") }
  }

  @Test func glaukaKlikWybieraKtoOdpowiadaWriteISpeak() {
    // Klik w postać otwiera wybór perspektywy; pisanie i mówienie są pod Write i Speak obok niej.
    let all = [HubCopy.glaukaTypeText, HubCopy.glaukaTalkText, HubCopy.glaukaTry, HubCopy.talkSheetLead, HubCopy.try3,
               HubCopy.drumAnswer].joined(separator: "\n")
    for stare in ["Click her", "click her", "click the owl", "Click the owl", "bubble"] {
      #expect(!all.contains(stare), "\(stare)")
    }
    #expect(GlaukaFloatFlags.pill(look: true).map(\.word) == ["Write", "Speak"])
  }

  @Test func bezStarychNazwINazwOsob() {
    let screens: [HubScreen] = [
      GlaukaStep.make(GlaukaStepInput()), AdvisorsStep.make(AdvisorsStepInput()), OptionalSteps.phone(on: false),
      OptionalSteps.secrets(on: false), OptionalSteps.obsidian(found: false, vault: nil, on: false),
      ThisMac.make(ThisMacInput(facts: HubFacts())), TryNow.make(glaukaReady: true, advisorsReady: true),
      LearnScreen.make(LearnFlow()),
    ]
    let all = screens.flatMap(\.allText).joined(separator: "\n")
    for stare in ["Set Up This Mac", "Health Check", "Show Guide", "daemon", "tailnet"] {
      #expect(!all.contains(stare), "\(stare)")
    }
  }

  @Test func teksty() {
    #expect(HubCopy.windowTitle == "Get started" && HubCopy.menuItem == "Get started…")
    // Wydanie beta.3: po „Allow and read” szkice Glauki niosą 50 ostatnich promptów bez drugiej zgody, ustawialne na 0;
    // notatki domyślnie z 30 dni, „Everything” drugim wyborem.
    #expect(HubCopy.sendsValue == "Nothing. This step reads on this Mac only. Later, Glauka's drafts include your latest 50 prompts. You can set that to 0. Notes you approve go to your file “What your superagent knows”, which the superagent sends with the prompts it prepares.")
    #expect(HubCopy.nextIfValue.contains("in Terminal, in your own Claude Code session"))
    #expect(!HubCopy.nextIfValue.contains("uses Claude and asks you first"))
    #expect(HubCopy.last30 == "Last 30 days" && HubCopy.everything == "Everything")
    #expect(LearnFlow().scope == .days30)
    #expect(HubCopy.connectNext == "Next: meet Glauka, 1 minute. Every step can be skipped, and Get started keeps your place.")
    #expect(HubCopy.menuNotesReady == "Your notes are ready · See what Glauka learned")
    #expect(HubCopy.menuLearning(42) == "Learning how you work · 42%")
    #expect(HubCopy.fmt(4981) == "4,981" && HubCopy.size(23_100_000_000) == "23.1 GB")
    #expect(HubCopy.monthYear("2025-03-14T00:00:00Z") == "March 2025" && HubCopy.dayMonth("2026-11-12") == "12 Nov")
  }
}

// MARK: - menu paska

struct HubMenuTests {
  @Test func setUpZamiastHelp() {
    let e = StatusMenuLayout.entries(StatusMenuInput())
    #expect(e.contains(.setUp))
    #expect(StatusMenuLayout.flat(e).contains(.showGuide) && !StatusMenuLayout.flat(e).contains(.setupMac)
            && !StatusMenuLayout.flat(e).contains(.healthCheck))
    #expect(!e.contains { if case .help = $0 { return true }; return false })
  }

  @Test func checkForUpdatesWGrupieApp() {
    let e = StatusMenuLayout.entries(StatusMenuInput(update: .check))
    #expect(Array(e.suffix(5)) == [.settings, .setUp, .showGuide, .checkUpdates, .quit])
  }

  @Test func wierszNotatek() {
    var i = StatusMenuInput()
    i.learnProgress = 40
    #expect(StatusMenuLayout.entries(i).contains(.learning(percent: 40)))
    i.notesReady = true
    let e = StatusMenuLayout.entries(i)
    #expect(e.contains(.notesReady) && !e.contains(.learning(percent: 40)))
    #expect(StatusMenuEntry.notesReady.isAction && !StatusMenuEntry.learning(percent: 1).isAction)
  }

  @Test func connectPoPodlaczeniuMaContinue() {
    // Stopka po podłączeniu: Continue (następny krok Set Up), Done for now; bez „More you can add in Setup”.
    #expect(ConnectCopy.continueSetup == "Continue" && ConnectCopy.doneForNow == "Done for now")
  }
}

@Suite struct HubSzlifTests {
  @Test func connectPoAktualizacji() {
    var f = ConnectFlow(hasNotch: true, codexFound: false)
    _ = f.handle(.start); _ = f.handle(.daemon(running: true)); _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    let file = HooksFile(target: "claude", path: "/x/.claude/settings.json", status: .change, diff: "+",
                         changes: HooksFileChanges(added: ["a"], replaced: ["b", "c"]))
    _ = f.handle(.previewOutput(.success(HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0,
                                                       expect: String(repeating: "a", count: 64), files: [file], summary: ""))))
    let s = ConnectScreen.make(f, hooks: .outdated)
    #expect(s.lead == HubCopy.hooksOutdatedLead)
    #expect(s.primary?.label == "Update" && s.primary?.event == .connect)
    #expect(s.note == "Replaces 3 entries in /x/.claude/settings.json. Your own hooks stay as they are.")
    #expect(!s.links.contains { $0.event == .notNow })
    #expect(s.rows.first?.subtitle == HubCopy.hooksOutdatedRow)
    #expect(ConnectScreen.make(f).primary?.label == "Connect")
  }

  @Test func thisMacNaprawaGlowna() {
    let down = ThisMac.make(ThisMacInput(facts: HubFacts(daemonRunning: false)))
    #expect(down.primary == nil)
    #expect(down.secondary.first?.label == HubCopy.checkThisMacAgain)
    #expect(down.buttons.contains { $0.label == HubCopy.restart && $0.role == .primary })
    #expect(!down.allText.contains(HubCopy.changedOnMac))
    #expect(down.allText.contains(HubCopy.supportNote))
    let ok = ThisMac.make(ThisMacInput(facts: HubFacts()))
    #expect(ok.primary == nil && ok.links.contains { $0.label == HubCopy.checkThisMacAgain })
  }

  @Test func doradcyPortretyBebenSkip() {
    let a = Advisor(id: "x", name: "X", perspective: "p", kind: "builtin", enabled: true)
    let s = AdvisorsStep.make(AdvisorsStepInput(advisors: [Advisor.host, a]))
    #expect(s.secondary.isEmpty)
    #expect(s.blocks.contains { if case let .drum(l, _) = $0 { return l.map(\.id) == ["x"] }; return false })
    #expect(s.allText.contains { $0.contains(HubCopy.drumAnswer) })
    var off = a; off.enabled = false
    #expect(AdvisorsStep.make(AdvisorsStepInput(advisors: [off])).secondary.first?.label == HubCopy.skip)
  }

  @Test func glaukaSowaINazwy() {
    let s = GlaukaStep.make(GlaukaStepInput(used: true, consent: [.screen: .needsRelaunch]))
    #expect(s.owl)
    guard case let .items(_, items)? = s.blocks.first else { Issue.record("brak wierszy"); return }
    #expect(items.map(\.title) == ["Type", "Talk", "Look ⌥V"])
    #expect(s.links.first?.action == .changeShortcuts)
    #expect(GlaukaStep.make(GlaukaStepInput()).owl)
  }

  @Test func paskiNewLaterINumeryIStrzalki() {
    var f = HubFacts(onboarding: OnboardingStatus(claudeAvailable: true, glaukaUsed: true, advisorsEnabled: 0, learn: LearnStatus()))
    f.whatsNewPending = true
    #expect(HubSteps.row(.learn, f).label == HubCopy.new)
    #expect(HubSteps.row(.advisors, f).label == HubCopy.new)
    f.learnEmpty = true
    #expect(HubSteps.row(.learn, f).label == HubCopy.later)
    let t = TryNow.make(glaukaReady: true, advisorsReady: true)
    guard case let .items(_, items)? = t.blocks.first else { Issue.record("brak"); return }
    #expect(items.compactMap(\.number) == [1, 2, 3, 4, 5])
    #expect(t.primary?.arrow == false)
    #expect(HubButton(HubCopy.continue, .next).arrow)
  }

  @Test func komunikatyIBlad() {
    var lf = LearnFlow(); _ = lf.handle(.opened); _ = lf.handle(.preview(LearnPreview(empty: true)))
    #expect(LearnScreen.make(lf).blocks.first == .notice(HubCopy.nothingToRead, .empty))
    var st = LearnStatus(phase: .failed, consented: true)
    st.collection = .init(prompts: 1, projects: 1, from: nil, to: nil, skippedFiles: 0)
    st.error = .readFailed
    #expect(LearnScreen.make(LearnFlow(status: st)).lead == HubCopy.readSavedNoNotes)
    st.error = .notSignedIn
    #expect(LearnScreen.make(LearnFlow(status: st)).primary?.action == .openNotesTerminal, "błąd automatu → notatki w Terminalu")
    #expect(SetupCopy.windowTitle(fromObsidian: true) == "Obsidian add-on")
  }
}


// MARK: - Learn w Terminalu: skill „modularos-notes” (instalacja w katalogu notatek, polecenie, plik .command)

@Suite struct NotesSkillTests {
  func tmp() -> String {
    let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-notes-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return (d as NSString).resolvingSymlinksInPath
  }
  func source(_ root: String) -> String {
    let s = (root as NSString).appendingPathComponent("src/modularos-notes")
    let fm = FileManager.default
    try? fm.createDirectory(atPath: s + "/scripts", withIntermediateDirectories: true)
    fm.createFile(atPath: s + "/SKILL.md", contents: Data("---\nname: modularos-notes\n---\nv1\n".utf8))
    fm.createFile(atPath: s + "/scripts/notes", contents: Data("#!/bin/bash\n".utf8), attributes: [.posixPermissions: 0o755])
    fm.createFile(atPath: s + "/scripts/notes.mjs", contents: Data("// v1\n".utf8))
    return s
  }
  func mode(_ p: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: p))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }

  @Test func polecenieIPlikCommand() {
    #expect(NotesSkill.command(vault: "/Users/a/.modular-context/autopilot/vault")
            == "cd '/Users/a/.modular-context/autopilot/vault' && claude '/modularos-notes'")
    #expect(NotesSkill.command(vault: "/x/it's") == "cd '/x/it'\\''s' && claude '/modularos-notes'")
    let t = NotesSkill.commandFileText(vault: "/x/v")
    #expect(t.hasPrefix("#!/bin/bash\n"))
    #expect(t.contains("cd '/x/v' || {"))
    #expect(t.contains("exec \"${SHELL:-/bin/zsh}\" -lic 'claude '\\''/modularos-notes'\\'''"))
  }

  @Test func instalacjaTylkoWKataloguNotatekINadpisujeTylkoSkill() throws {
    let root = tmp(); defer { try? FileManager.default.removeItem(atPath: root) }
    let src = source(root)
    let vault = root + "/autopilot/vault", prompts = root + "/autopilot/prompts"
    try FileManager.default.createDirectory(atPath: root + "/autopilot", withIntermediateDirectories: true)
    let paths = NotesPaths(vault: vault, prompts: prompts)
    let r = try NotesSkill.install(source: src, paths: paths, node: "/Applications/modularOS.app/Contents/Helpers/node")
    let dir = vault + "/.claude/skills/modularos-notes"
    #expect(r.skillDir == dir && r.commandFile == vault + "/.claude/modularos-notes.command")
    #expect(r.command == NotesSkill.command(vault: vault))
    #expect(FileManager.default.fileExists(atPath: dir + "/SKILL.md") && FileManager.default.fileExists(atPath: dir + "/scripts/notes.mjs"))
    #expect(mode(dir + "/paths.json") == 0o600 && mode(r.commandFile) == 0o700 && mode(dir + "/scripts/notes") == 0o700)
    let pj = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/paths.json"))) as? [String: Any]
    #expect(pj?["vault"] as? String == vault && pj?["prompts"] as? String == prompts)
    #expect(pj?["node"] as? String == "/Applications/modularOS.app/Contents/Helpers/node")
    #expect(FileManager.default.fileExists(atPath: vault + "/.claude/settings.json"))
    // Notatka i własne ustawienia użytkownika przeżywają aktualizację skilla; plik skilla się zmienia.
    try FileManager.default.createDirectory(atPath: vault + "/topics", withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: vault + "/topics/a.md", contents: Data("mine".utf8))
    try Data("{\"mine\":1}".utf8).write(to: URL(fileURLWithPath: vault + "/.claude/settings.json"))
    try Data("---\nname: modularos-notes\n---\nv2\n".utf8).write(to: URL(fileURLWithPath: src + "/SKILL.md"))
    try NotesSkill.install(source: src, paths: paths, node: nil)
    #expect(try String(contentsOfFile: dir + "/SKILL.md", encoding: .utf8).contains("v2"))
    #expect(try String(contentsOfFile: vault + "/topics/a.md", encoding: .utf8) == "mine")
    #expect(try String(contentsOfFile: vault + "/.claude/settings.json", encoding: .utf8) == "{\"mine\":1}")
  }

  @Test func odmowy() throws {
    let root = tmp(); defer { try? FileManager.default.removeItem(atPath: root) }
    let src = source(root)
    #expect(throws: NotesSkillError.badPaths) { try NotesSkill.install(source: src, paths: NotesPaths(vault: "rel", prompts: "/p"), node: nil) }
    #expect(throws: NotesSkillError.noSource) { try NotesSkill.install(source: root + "/nope", paths: NotesPaths(vault: root + "/v", prompts: "/p"), node: nil) }
    // `.claude` jako dowiązanie poza katalog notatek → odmowa, nic nie trafia na zewnątrz.
    try FileManager.default.createDirectory(atPath: root + "/v", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: root + "/outside", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: root + "/v/.claude", withDestinationPath: root + "/outside")
    #expect(throws: NotesSkillError.badPaths) { try NotesSkill.install(source: src, paths: NotesPaths(vault: root + "/v", prompts: "/p"), node: nil) }
    #expect((try? FileManager.default.contentsOfDirectory(atPath: root + "/outside"))?.isEmpty == true)
  }
}

@Suite struct GaleriaNotatkiWTerminaluTests {
  @Test func sciezkiZeStatusuGalerii() {
    var m = GalleryPromptsModel()
    #expect(m.notesPaths == nil)
    m.vault = VaultInfo.decode(["dir": "/a/autopilot/vault", "exists": false, "counts": [String: Any]()])
    m.status = PromptsStatus.decode(["sources": [[String: Any]](), "consent": [String: Any](), "collection": ["prompts": 3, "dir": "/a/autopilot/prompts"]])
    #expect(m.notesPaths == NotesPaths(vault: "/a/autopilot/vault", prompts: "/a/autopilot/prompts"))
    #expect(GalleryPromptsModel.writeNotesInTerminal == "Write notes in Terminal")
    #expect(GalleryPromptsModel.buildAutomaticallyLine(12) == "Build automatically (12 model calls)")
  }
}

/// Zatrzymany odczyt: „Continue reading” wznawia czytanie sesji, więc to gest zgody — goły Enter na fokusie
/// domyślnym nic nie wysyła, wznawia ⌘↵ (albo klik w wiersz z fokusem), linia klawiszy pokazuje ⌘↵.
@Suite struct HubZatrzymanyOdczytTests {
  @Test func enterNieWznawiaOdczytu() {
    let s = HubScreen(title: HubCopy.readingTitle, blocks: [.message(HubCopy.readStopped(3, 10))],
                      primary: HubButton(HubCopy.continueReading, .continueReading),
                      secondary: [HubButton(HubCopy.deleteWhatWasRead, .deleteRead)])
    let lines = HubLines.lines(HubLines.parts(s))
    var nav = HubNav()
    nav.openStep(focus: nil)
    let fb = HubLines.primaryID(s)
    #expect(nav.focused(in: lines, fallback: fb)?.id == "a:\(HubCopy.continueReading)")
    #expect(HubKeys.route(.enter, isRepeat: false, nav: &nav, lines: lines, fallback: fb) == nil,
            "goły Enter nie wznawia czytania sesji")
    #expect(HubKeys.route(.commandEnter, isRepeat: true, nav: &nav, lines: lines, fallback: fb) == nil)
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: fb) == .perform(.continueReading))
    #expect(HubKeys.line(nav: nav, lines: lines, fallback: fb).left.contains { $0.key == "⌘↵" })
  }
}

/// Krok Connect (K6H): ⌘↵ przy fokusie na innym wierszu robi wyłącznie zapis hooków (`.connect`, który niesie stała
/// stopka); Enter, spacja i powtórzenie na wierszu zapisu nic nie robią; wyłączona główna zmiana i akcja z Terminalem
/// bez fokusu na jej wierszu nie dają skutku.
@Suite struct HubConnectKlawiszeTests {
  private func screen(_ primary: ConnectButton, note: String? = "Adds 9 entries to ~/.claude/settings.json.") -> ConnectScreen {
    var s = ConnectScreen(title: ConnectCopy.title, lead: ConnectCopy.lead)
    s.rows = [OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: "Found.")]
    s.note = note
    s.primary = primary
    s.links = [ConnectLink(ConnectCopy.notNow, .notNow)]
    return s
  }

  @Test func zapisTylkoSwiadomymGestem() {
    let lay = HubConnectLines.layout(screen(ConnectButton(ConnectCopy.connect, .connect)))
    let lines = HubLines.lines(lay.parts)
    #expect(lay.mainWrite?.id == "a:\(ConnectCopy.connect)")
    #expect(lay.footer.first?.contains("~/.claude/settings.json") == true)
    var nav = HubNav()
    nav.openStep(focus: nil)
    let fb = lay.primaryID
    #expect(nav.focused(in: lines, fallback: fb)?.kind == .connectWrite(.connect))
    let mw = lay.mainWrite
    #expect(HubKeys.route(.enter, isRepeat: false, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == nil)
    #expect(HubKeys.route(.space, isRepeat: false, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == nil)
    #expect(HubKeys.route(.commandEnter, isRepeat: true, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == nil)
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == .connect(.connect))
    // Fokus na innym wierszu (Claude Code): ⌘↵ dalej zapisuje hooki, linia klawiszy to pokazuje.
    nav.focus = "r:claude"
    #expect(HubKeys.route(.enter, isRepeat: false, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == nil)
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: fb, mainWrite: mw) == .connect(.connect))
    #expect(HubKeys.line(nav: nav, lines: lines, fallback: fb, mainWrite: mw).left.contains { $0.key == "⌘↵" })
  }

  @Test func wylaczonaGlownaZmianaNic() {
    let lay = HubConnectLines.layout(screen(ConnectButton(ConnectCopy.connect, enabled: false, .connect)))
    let lines = HubLines.lines(lay.parts)
    var nav = HubNav()
    nav.openStep(focus: nil)
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite) == nil)
    nav.focus = "r:claude"
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite) == nil)
    #expect(!HubKeys.line(nav: nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite).left.contains { $0.key == "⌘↵" })
  }

  @Test func terminalTylkoZFokusemNaSwoimWierszu() {
    let lay = HubConnectLines.layout(screen(ConnectButton(ConnectCopy.startSession, .startSession), note: nil))
    let lines = HubLines.lines(lay.parts)
    #expect(lay.mainWrite == nil)
    var nav = HubNav()
    nav.openStep(focus: nil)
    nav.focus = "r:claude"
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite) == nil)
    #expect(!HubKeys.line(nav: nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite).left.contains { $0.key == "⌘↵" })
    nav.focus = "a:\(ConnectCopy.startSession)"
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &nav, lines: lines, fallback: lay.primaryID, mainWrite: lay.mainWrite) == .connect(.startSession))
  }

}

// MARK: - lista „Get started”

@Suite struct HubChecklistTests {
  private func learned(seen: Bool) -> OnboardingStatus {
    var l = LearnStatus(phase: .learned, consented: true)
    l.learned = .init(prompts: 1284, projects: 3, from: nil, to: nil, topProjects: [], seen: seen, notes: [])
    return OnboardingStatus(learn: l)
  }
  private func mark(_ id: HubStepID, _ f: HubFacts) -> HubMark { HubSteps.row(id, f).mark }

  @Test func piecPozycjiILadowanieNigdyWUkrytyKrok() {
    #expect(HubStepID.core == [.connect, .learn, .review, .obsidian, .tailscale])
    #expect(HubChecklist.make(HubFacts()).rows.map(\.id) == HubStepID.core)
    #expect(HubStepID.hidden.isDisjoint(with: HubStepID.core))
    // Każda kombinacja faktów: landing i „Continue” nie trafiają w krok schowany (Glauka, doradcy, Try this now…).
    for hooks in [HooksState.current, .missing, .outdated, .skipped] {
      for claude in [true, false] {
        let f = HubFacts(hooks: hooks, claude: claude, codexOnly: !claude,
                         onboarding: OnboardingStatus(claudeAvailable: claude, glaukaUsed: false, advisorsEnabled: 0))
        #expect(!HubStepID.hidden.contains(HubSteps.landing(f)), "\(hooks) \(claude)")
        for s in HubStepID.allCases { if let n = HubSteps.next(after: s, f) { #expect(HubStepID.core.contains(n)) } }
      }
    }
  }

  @Test func reviewZFazyLearn() {
    #expect(mark(.review, HubFacts()) == .off, "przed notatkami Review czeka na Learn")
    var reading = LearnStatus(phase: .read, consented: true)
    reading.collection = .init(prompts: 10, projects: 1, from: nil, to: nil, skippedFiles: 0)
    #expect(mark(.review, HubFacts(onboarding: OnboardingStatus(learn: reading))) == .off, "sam odczyt to jeszcze nie notatki")
    #expect(mark(.review, HubFacts(onboarding: learned(seen: false))) == .todo)
    #expect(mark(.review, HubFacts(onboarding: learned(seen: true))) == .done, "zrobione dopiero po obejrzeniu")
    let c = HubChecklist.make(HubFacts(hooks: .current, onboarding: learned(seen: false)))
    let r = c.rows.first { $0.id == .review }
    #expect(r?.next == true && r?.button?.action == .goTo(.review) && r?.button?.role == .primary)
  }

  @Test func tailscaleZFaktow() {
    func m(_ s: TailscaleState?) -> HubMark { mark(.tailscale, HubFacts(tailscale: s)) }
    #expect(m(nil) == .todo && m(TailscaleState.none) == .todo && m(.installed) == .todo && m(.needsLogin) == .todo)
    #expect(m(.connected) == .done, "zrobione tylko po połączeniu")
    func row(_ s: TailscaleState?) -> HubChecklistRow? { HubChecklist.make(HubFacts(tailscale: s)).rows.first { $0.id == .tailscale } }
    #expect(row(TailscaleState.none)?.button?.action == .installTailscale)
    #expect(row(.installed)?.button?.action == .openTailscale && row(.needsLogin)?.button?.action == .openTailscale)
    #expect(row(.connected)?.button == nil && row(.connected)?.links.isEmpty == true)
    #expect(row(TailscaleState.none)?.text.contains("sign in once in your browser") == true, "logowanie zapowiedziane z góry")
  }

  @Test func obsidianPoWykryciuAplikacji() {
    #expect(mark(.obsidian, HubFacts()) == .todo)
    #expect(mark(.obsidian, HubFacts(obsidianFound: false)) == .todo)
    #expect(mark(.obsidian, HubFacts(obsidianFound: true)) == .done)
    let r = HubChecklist.make(HubFacts(obsidianFound: false)).rows.first { $0.id == .obsidian }
    #expect(r?.button?.action == .installObsidian && r?.links.map(\.action) == [.skipItem(.obsidian)])
  }

  @Test func skipNieOznaczaZrobionej() {
    let fl = HubFlagSet(skipped: [.obsidian, .tailscale, .review, .learn])
    let f = HubFacts(hooks: .current, flags: fl, tailscale: TailscaleState.none, obsidianFound: false)
    let c = HubChecklist.make(f)
    for id in [HubStepID.obsidian, .tailscale, .learn] {
      let r = c.rows.first { $0.id == id }
      #expect(r?.mark == .skipped, "\(id)")
      #expect(r?.button != nil, "pominięta pozycja nadal ma przycisk: \(id)")
      #expect(r?.links.contains { $0.action == .skipItem(id) } != true, "bez drugiego Skip: \(id)")
    }
    #expect(c.done == 1, "Connect zrobiony, pominięte nie liczą się jako zrobione")
    #expect(c.sub == "1 of 5 done. Take them in any order.")
    #expect(HubSteps.nextUp(f) == nil && HubSteps.landing(f) == .thisMac)
  }

  @Test func nastepnyKrokPomaranczowyJedenNaLiscie() {
    let c = HubChecklist.make(HubFacts(hooks: .current, onboarding: learned(seen: true), obsidianFound: false))
    #expect(c.rows.filter(\.next).map(\.id) == [.obsidian])
    #expect(c.rows.first { $0.id == .obsidian }?.button?.role == .primary)
    #expect(c.rows.first { $0.id == .tailscale }?.button?.role == nil, "pozostałe przyciski z obrysem")
    #expect(c.done == 3 && c.footer == "You can reopen this list from the menu bar at any time.")
  }

  @Test func instalacjaZPaskiemICancel() {
    func row(_ st: AppInstallState) -> HubChecklistRow? {
      HubChecklist.make(HubFacts(obsidianFound: false), installing: HubInstallProgress.of(st).map { [.obsidian: $0] } ?? [:])
        .rows.first { $0.id == .obsidian }
    }
    let d = row(.downloading(percent: 62))
    #expect(d?.progress?.fraction == 0.62 && d?.text == "Downloading… 62%")
    #expect(d?.links.map(\.action) == [.cancelInstall(.obsidian)] && d?.button == nil)
    // Sprawdzanie i kopiowanie: osobne zdanie, pasek bez wartości (pełny pasek pobierania to jeszcze nie koniec).
    for st in [AppInstallState.verifying, .installing, .done(.installed("/Applications/Obsidian.app"))] {
      let r = row(st)
      #expect(r?.progress?.fraction == nil && r?.progress?.active == true && r?.text != d?.text)
      #expect(r?.mark != .done, "zrobione dopiero po wykryciu programu")
    }
    #expect(row(.done(.handedToInstaller))?.links.isEmpty == true)
    // Błąd instalatora: zapasem strona pobierania i ponowna próba.
    let f = row(.failed(.network))
    #expect(f?.button?.action == .downloadPage(.obsidian) && f?.links.map(\.action) == [.installObsidian])
    #expect(row(.idle)?.button?.action == .installObsidian && row(.idle)?.button?.label == "Install")
  }

  @Test func obsidianZaleznyOdDodatku() {
    var f = HubFacts(hooks: .current, obsidianFound: false)
    f.obsidianPlugin = false
    let off = HubChecklist.make(f).rows.first { $0.id == .obsidian }
    #expect(off?.mark == .off && off?.button?.action == .openPlugins && off?.links.isEmpty == true)
    #expect(HubSteps.nextUp(f) != .obsidian && HubSteps.next(after: .review, f) != .obsidian)
    f.obsidianPlugin = true
    #expect(HubChecklist.make(f).rows.first { $0.id == .obsidian }?.button?.action == .installObsidian)
  }

  @Test func whatsNewPoBeta9() {
    let items = WhatsNew.pending(seenLevel: 5)
    #expect(WhatsNew.currentLevel == 6 && items.map(\.title) == ["Get started", "Who to ask"])
    #expect(items.first?.action?.action == .showList && items.last?.action?.action == .goTo(.learn))
    #expect(items.last?.text.contains("Nothing is written until you say yes") == true)
  }

  @Test func ekranyReviewITailscale() {
    #expect(ReviewStep.make(LearnFlow()).primary?.action == .goTo(.learn))
    #expect(OptionalSteps.tailscale(.needsLogin).primary?.action == .openTailscale)
    #expect(OptionalSteps.tailscale(.connected).primary == nil)
  }
}
