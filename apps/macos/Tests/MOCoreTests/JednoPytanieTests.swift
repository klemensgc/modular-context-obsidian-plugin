// Jedno pytanie o dawne prompty (logika bez okna): zgoda pada tylko w Learn, odmowa nie wraca jako to samo pytanie,
// a ekran po zgodzie nie ma przycisku zgody. Zdanie o limitach wywołań modelu bierze liczby z tych samych wartości co
// usługa (`glauka-files.ts`).
import Foundation
import Testing
@testable import MOCore

private func status(_ phase: LearnPhase, consented: Bool, prompts: Int? = nil, done: Int = 0, total: Int = 0) -> LearnStatus {
  var s = LearnStatus(phase: phase, consented: consented)
  if let prompts { s.collection = .init(prompts: prompts, projects: 3, from: nil, to: nil, skippedFiles: 0) }
  if phase == .reading { s.reading = (done, total) }
  return s
}

private func flow(_ s: LearnStatus?) -> LearnFlow {
  var f = LearnFlow()
  if let s { _ = f.handle(.status(s)) }
  return f
}

@Suite struct JednoPytanieTests {
  /// Odpowiedź „bez dawnych promptów” spoza ekranu Learn: pominięty bez przejścia dalej; ekran ze „Start now”, bez zgody.
  @Test func odmowaUPrzewodnikaToPominiecieLearn() {
    var f = LearnFlow()
    #expect(f.handle(.declined) == [.skip])
    #expect(f.skipped)
    let scr = LearnScreen.make(f)
    #expect(scr.primary?.action == .learnStart && scr.secondary.isEmpty && scr.links.isEmpty)
    #expect(!HubLines.lines(HubLines.parts(scr)).contains { if case .consent = $0.kind { return true }; return false })
    // Zmiana zdania: jedno kliknięcie „Start now” daje dopiero podgląd liczb (tabela), nie odczyt.
    #expect(f.handle(.startNow) == [.unskip, .preview])
    // Ponowna odmowa nic nie zapisuje; po odczycie odmowa w innym miejscu też nie.
    _ = f.handle(.notNow)
    #expect(f.handle(.declined) == [])
    var read = flow(status(.read, consented: true, prompts: 3))
    #expect(read.handle(.declined) == [] && !read.skipped)
  }

  /// Ekran Learn po zgodzie: stan z przeglądem i usuwaniem, bez przycisku zgody.
  @Test func learnPoZgodziePokazujeStanZPrzeglademIUsuwaniem() {
    for claude in [true, false] {
      var f = flow(status(.read, consented: true, prompts: 1_240))
      _ = f.handle(.claude(claude))
      let scr = LearnScreen.make(f)
      #expect(scr.title == HubCopy.readTitle)
      #expect(scr.lead?.hasPrefix("modularOS has read your past prompts: 1,240 from 3 projects") == true, "\(scr.lead ?? "")")
      let actions = ([scr.primary].compactMap { $0 } + scr.secondary + scr.links).map(\.action)
      #expect(actions.contains(.seePrompts) && actions.contains(.deleteAll), "\(actions)")
      #expect(!actions.contains(.allowRead))
    }
  }
}

/// Ekran Learn otwarty na prośbę agenta (`modularos show past-prompts`): zdanie o wołającym tylko przy znaczniku; sam
/// znacznik niczego nie zgadza (te same przyciski, zgoda nadal wyłącznie „Allow and read”).
@Suite struct LearnNaProsbeAgentaTests {
  @Test func zdanieTylkoPrzyZnaczniku() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(LearnPreview(sources: [.init(id: "claude", path: "/Users/demo/.claude", files: 10, bytes: 1_000)],
                                       oldest: "2025-03-02T00:00:00Z", historyLines: 10,
                                       projects: [.init(name: "landing", path: "/u/landing", count: 3, privateHint: false)])))
    let plain = LearnScreen.make(f)
    #expect(!plain.allText.contains { $0.contains("asked to show this") }, "\(plain.allText)")
    let r = AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude)
    let shown = LearnScreen.make(f, shown: r)
    #expect(shown.blocks.first == .notice("Claude asked to show this. Only you decide here.", .none))
    // Poza zdaniem o prośbie ten sam ekran co przy żywej rozmowie przewodnika (bez obietnicy o promptach w tej rozmowie).
    #expect(shown.blocks.dropFirst().elementsEqual(LearnScreen.make(f, guideRunning: true).blocks))
    #expect(shown.primary == plain.primary && shown.primary?.action == .allowRead && shown.secondary == plain.secondary)
    #expect(LearnScreen.make(f, shown: AgentShowRequest(screen: LearnScreen.agentScreen, caller: .codex)).blocks.first
            == .notice("Codex asked to show this. Only you decide here.", .none))
    // Ten sam klucz co lista ekranów polecenia.
    #expect(AgentOperations.screens.contains(LearnScreen.agentScreen))
  }

  /// Słowa zgody: ekran Learn z Claude Code mówi, że po zgodzie przewodnik może pokazać zamaskowane prompty Claude
  /// w swojej rozmowie, i tylko po „tak” w tej rozmowie. Przycisk zgody bez zmian; bez Claude Code tego zdania nie ma.
  @Test func zgodaMowiOPromptachWRozmowiePrzewodnika() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(LearnPreview(sources: [.init(id: "claude", path: "/Users/demo/.claude", files: 10, bytes: 1_000)],
                                       oldest: "2025-03-02T00:00:00Z", historyLines: 10,
                                       projects: [.init(name: "landing", path: "/u/landing", count: 3, privateHint: false)])))
    func next(_ s: HubScreen) -> String? {
      for case let .table(rows) in s.blocks { if let r = rows.first(where: { $0.label == HubCopy.nextIf }) { return r.value } }
      return nil
    }
    let words = "When you ask the modularOS guide to set up the superagent, it can show your masked prompts to Claude in that chat, only after you say yes there."
    _ = f.handle(.claude(true))
    let on = LearnScreen.make(f)
    #expect(next(on)?.hasSuffix(" " + words) == true, "\(next(on) ?? "")")
    #expect(on.primary == HubButton(HubCopy.allowAndRead, .allowRead) && on.secondary == [HubButton(HubCopy.notNow, .notNow)])
    _ = f.handle(.claude(false))
    #expect(!LearnScreen.make(f).allText.contains { $0.contains("masked prompts to Claude") })
  }
}

/// Zdanie o limitach wywołań modelu = wartości usługi (`CALLS_HARD_HOUR`, `CALLS_HARD_DAY`).
@Suite struct HubLimitTests {
  /// Plik repozytorium po ścieżce od korzenia (szukany w górę od tego pliku).
  static func find(_ rel: String) -> URL? {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0..<8 {
      let u = dir.appendingPathComponent(rel)
      if FileManager.default.fileExists(atPath: u.path) { return u }
      dir.deleteLastPathComponent()
    }
    return nil
  }

  static func repoFile(_ rel: String) throws -> String {
    try String(contentsOf: try #require(find(rel), "brak \(rel) w repo"), encoding: .utf8)
  }

  static func serviceConstant(_ name: String) throws -> Int {
    let text = try repoFile("core/packages/daemon/src/core/glauka-files.ts")
    let r = try #require(text.range(of: "export const \(name) = "), "brak \(name)")
    let digits = text[r.upperBound...].prefix { $0.isNumber }
    return try #require(Int(digits), "\(name) nie jest liczbą")
  }

  @Test func zdanieOLimitachZgodneZUsluga() throws {
    let hour = try Self.serviceConstant("CALLS_HARD_HOUR"), day = try Self.serviceConstant("CALLS_HARD_DAY")
    #expect(HubCopy.callsPerHour == hour && HubCopy.callsPerDay == day, "usługa: \(hour)/h, \(day)/dzień")
    #expect(HubCopy.glaukaLimits.contains("\(hour) model calls an hour and \(HubCopy.fmt(day)) a day"), "\(HubCopy.glaukaLimits)")
  }

  /// Publiczny przewodnik testera i pomoc w Settings › Models mówią te same liczby co usługa.
  @Test func dokumentyIUstawieniaZgodneZUsluga() throws {
    let hour = try Self.serviceConstant("CALLS_HARD_HOUR"), day = try Self.serviceConstant("CALLS_HARD_DAY")
    // Przewodnik testera leży w nakładce eksportu; w drzewie publicznym ta sama nakładka jest w korzeniu, więc test
    // działa w obu drzewach.
    let doc = ["TESTING", "md"].joined(separator: ".")
    let overlay = ["scripts", "publikacja", "publiczne", doc].joined(separator: "/")
    let testing = try Self.repoFile(Self.find(overlay) != nil ? overlay : doc).replacingOccurrences(of: "\n", with: " ")
    let sentence = "stops at \(hour) model calls an hour and \(HubCopy.fmt(day)) a day."
    let ok = testing.contains(sentence)
    #expect(ok, "TESTING.md nie mówi: \(sentence)")
    let f = NumberFormatter()
    f.locale = Locale(identifier: "en_US")
    f.numberStyle = .spellOut
    let word = try #require(f.string(from: NSNumber(value: hour)))
    #expect(ModelsPane.hourHelp.hasPrefix(word.prefix(1).uppercased() + word.dropFirst() + " calls an hour"), "\(ModelsPane.hourHelp)")
  }
}
