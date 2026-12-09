// Plik „What your superagent knows” (`SuperagentFile`, AgentGuideSkill.swift): szablon powstaje tylko, gdy pliku nie ma,
// i nigdy nie nadpisuje tekstu człowieka (także przy kolejnym „Start” przewodnika, czyli po aktualizacji aplikacji);
// dowiązanie zostaje nietknięte; stan to sam rodzaj, rozmiar i czas zmiany. Wszystko w katalogu tymczasowym.
import Foundation
import Testing
@testable import MOCore

@Suite struct SuperagentFileTests {
  static func tmp() -> String {
    let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-superagent-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return (d as NSString).resolvingSymlinksInPath
  }

  /// Źródło skilla przewodnika (jeden plik SKILL.md).
  static func skillSource(in root: String) -> String {
    let s = (root as NSString).appendingPathComponent("skill-src")
    try? FileManager.default.createDirectory(atPath: s, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: s + "/SKILL.md", contents: Data("---\nname: modularos-guide\n---\n".utf8))
    return s
  }

  @Test func szablonZJednymZdaniemICzesciami() {
    let t = SuperagentFile.text
    #expect(t.hasPrefix("# " + SuperagentFile.title + "\n\n" + SuperagentFile.instruction + "\n"))
    for h in ["## About me", "## How I work", "## My projects", "## Rules for prompts", "## Learned from your notes"] {
      #expect(t.contains("\n" + h + "\n"), "\(h)")
    }
    #expect(t.contains(SuperagentFile.learnedStart + "\n" + SuperagentFile.learnedEnd + "\n"))
    #expect(!SuperagentFile.hasNotes(t), "pusty szablon to nie notatki")
    #expect(SuperagentFile.hasNotes(t.replacingOccurrences(of: "## About me\n", with: "## About me\n\nI am Sam.\n")))
    // Zdanie mówi, kiedy plik idzie do modelu.
    #expect(SuperagentFile.instruction.contains("only when you tick “Add context from my other agents” and click Prepare"))
  }

  @Test func startPrzewodnikaZakladaSzablonINieNadpisujeTekstuCzlowieka() throws {
    let root = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let folder = (root as NSString).appendingPathComponent("modularOS-guide")
    let src = Self.skillSource(in: root)
    try AgentGuideSkill.install(source: src, folder: folder, notes: nil, home: root)
    let file = SuperagentFile.path(folder: folder)
    #expect(try String(contentsOfFile: file, encoding: .utf8) == SuperagentFile.text)
    let mode = (try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)?.intValue
    #expect(mode == 0o600)
    #expect(SuperagentFile.status(file: file).state == .empty)
    // Człowiek pisze swoje; kolejny „Start” (także po aktualizacji aplikacji) i `ensure` niczego nie zmieniają.
    let mine = SuperagentFile.text.replacingOccurrences(of: "## How I work\n", with: "## How I work\n\nTests first, then the code.\n")
    try mine.write(toFile: file, atomically: true, encoding: .utf8)
    try AgentGuideSkill.install(source: src, folder: folder, notes: nil, home: root)
    try SuperagentFile.ensure(folder: folder)
    #expect(try String(contentsOfFile: file, encoding: .utf8) == mine)
    let st = SuperagentFile.status(file: file)
    #expect(st.state == .notes && st.bytes == Data(mine.utf8).count && st.modified != nil)
  }

  @Test func dowiazanieZostajeNietknieteIJestPomijane() throws {
    let root = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let folder = (root as NSString).appendingPathComponent("modularOS-guide")
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let outside = (root as NSString).appendingPathComponent("outside.md")
    try "# Somewhere else\n\nNot for the superagent.\n".write(toFile: outside, atomically: true, encoding: .utf8)
    let file = SuperagentFile.path(folder: folder)
    try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: outside)
    try SuperagentFile.ensure(folder: folder)
    try AgentGuideSkill.install(source: Self.skillSource(in: root), folder: folder, notes: nil, home: root)
    #expect(try String(contentsOfFile: outside, encoding: .utf8) == "# Somewhere else\n\nNot for the superagent.\n")
    #expect(SuperagentFile.status(file: file).state == .skipped)
    // Plik binarny i za duży: pominięte; brak pliku i brak folderu: missing.
    try FileManager.default.removeItem(atPath: file)
    FileManager.default.createFile(atPath: file, contents: Data([0x23, 0x00, 0x0a]))
    #expect(SuperagentFile.status(file: file).state == .skipped)
    FileManager.default.createFile(atPath: file, contents: Data(repeating: 0x61, count: SuperagentFile.maxBytes + 1))
    #expect(SuperagentFile.status(file: file).state == .skipped)
    try FileManager.default.removeItem(atPath: file)
    #expect(SuperagentFile.status(file: file) == SuperagentFile.Status(state: .missing))
    #expect(SuperagentFile.status(file: (root as NSString).appendingPathComponent("none/superagent.md")).state == .missing)
    // Folder przewodnika jako dowiązanie: `ensure` odmawia i nic nie powstaje w celu dowiązania.
    let other = (root as NSString).appendingPathComponent("other")
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    let linked = (root as NSString).appendingPathComponent("linked-guide")
    try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: other)
    #expect(throws: NotesSkillError.self) { try SuperagentFile.ensure(folder: linked) }
    #expect(!FileManager.default.fileExists(atPath: (other as NSString).appendingPathComponent("superagent.md")))
    #expect(SuperagentFile.status(file: SuperagentFile.path(folder: linked)).state == .skipped)
  }

  @Test func zdaniaWierszaUstawien() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let notes = SuperagentFilePane.help(SuperagentFile.Status(state: .notes, bytes: 2_100, modified: now), now: now)
    #expect(notes == ["Has notes · 3 KB · changed today.", SuperagentFilePane.sends, SuperagentFilePane.shownPath])
    #expect(SuperagentFilePane.sends.contains("sends this file to the model") && SuperagentFilePane.sends.contains("only when you tick"))
    #expect(SuperagentFilePane.help(SuperagentFile.Status(state: .skipped), now: now).first == SuperagentFilePane.skipped)
    #expect(SuperagentFilePane.value(SuperagentFile.Status(state: .missing)) == "not created")
  }
}
