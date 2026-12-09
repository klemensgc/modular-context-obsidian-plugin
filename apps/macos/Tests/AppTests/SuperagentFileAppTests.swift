// Plik „What your superagent knows” w aplikacji: wiersz Settings › Agents (klik „open” otwiera plik, „copy path” kopiuje
// ścieżkę), otwieranie (`SuperagentFileOpener`: szablon przy braku, dowiązanie tylko w Finderze) oraz polecenie
// `modularos`: `app.read` oddaje sam stan (rodzaj, KB, dni), nigdy treść pliku; polecenie nie ma ekranu, który otwiera
// plik w edytorze (to uruchomienie innej aplikacji: tylko klik człowieka w Settings › Agents), więc `show superagent-file`
// nic nie otwiera i nie zakłada pliku. Klasa: żaden ekran `show` nie otwiera niczego poza aplikacją wprost.
// Katalog tymczasowy, atrapy otwierania; nic się nie otwiera naprawdę.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Flags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Opener: AppScreenOpening {
  var opened: [AppScreen] = []
  func open(_ screen: AppScreen, request: AgentShowRequest) { opened.append(screen) }
}

private final class Log: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

private func tmpHome() -> String {
  let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-superagent-app-\(UUID().uuidString.prefix(8))")
  try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
  return (d as NSString).resolvingSymlinksInPath
}

private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return await MainActor.run(body: ok)
}

@Suite(.serialized) struct SuperagentFileAppTests {
  @Test @MainActor func wierszUstawienOtwieraPlikIKopiujeSciezke() {
    var opened = 0
    var copied: [String] = []
    let st = SuperagentFile.Status(state: .notes, bytes: 1_000, modified: Date())
    let it = SettingsRows.superagentFileRow(st, home: "/tmp/home-sam", open: { opened += 1 }, copyPath: { copied.append($0) })
    #expect(it.id == "superagentFile" && it.label == SuperagentFile.title && it.help.first?.text.hasPrefix("Has notes") == true)
    #expect(it.help.map(\.text).contains(SuperagentFilePane.sends) && it.help.map(\.text).contains(SuperagentFilePane.shownPath))
    // Enter albo klik w „open” (ta sama akcja wiersza) i „copy path”.
    it.enter(SettingsActions())
    #expect(opened == 1)
    it.copy?.run()
    #expect(copied == ["/tmp/home-sam/modularOS-guide/superagent.md"])
    // Wiersz stoi na stronie Agents.
    let model = SettingsRows.claude(SettingsState(), SettingsActions())
    #expect(model.items.contains { $0.id == "superagentFile" })
  }

  @Test func otwarcieZakladaSzablonAPlikPominietyTylkoPokazuje() throws {
    let home = tmpHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    var opened: [URL] = []
    var revealed: [URL] = []
    let file = SuperagentFile.path(home: home)
    let r1 = SuperagentFileOpener.open(home: home, openFile: { opened.append($0); return true }, reveal: { revealed.append($0) })
    #expect(r1 == .opened && opened.map(\.path) == [file] && revealed.isEmpty)
    #expect(try String(contentsOfFile: file, encoding: .utf8) == SuperagentFile.text)
    // Tekst człowieka: kolejne otwarcie go nie zmienia; edytor, który nie otworzy, = pokazanie w Finderze.
    try "# Mine\n\nOnly my words.\n".write(toFile: file, atomically: true, encoding: .utf8)
    let r2 = SuperagentFileOpener.open(home: home, openFile: { _ in false }, reveal: { revealed.append($0) })
    #expect(r2 == .revealed && revealed.map(\.path) == [file])
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "# Mine\n\nOnly my words.\n")
    // Dowiązanie poza folder: nie otwieramy jego celu.
    try FileManager.default.removeItem(atPath: file)
    let outside = (home as NSString).appendingPathComponent("outside.md")
    try "x\n".write(toFile: outside, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: outside)
    var openedLink = false
    let r3 = SuperagentFileOpener.open(home: home, openFile: { _ in openedLink = true; return true }, reveal: { _ in })
    #expect(r3 == .revealed && !openedLink)
  }

  @Test @MainActor func polecenieOddajeSamStanNigdyTresci() async throws {
    let home = tmpHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    let backend = AppOpsSettingsBackend()
    let file = SuperagentFile.path(home: home)
    let now = Date()
    backend.superagentFile = { AppOpsSuperagentFile(SuperagentFile.status(file: file), now: now) }
    let opener = Opener()
    let ex = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { nil }, trail: { _ in }, changes: Log(),
                            show: AppShow(opener: opener, storage: Flags(), hubFlags: Flags(), now: { now }),
                            now: { now })
    ex.scheduleDeadline = { _, _ in }
    var replies: [[String: Any]] = []
    func read() async -> [String: String] {
      let n = replies.count
      ex.run("app.read", args: ["keys": ["agents.superagent-file", "agents.superagent-file-kb", "agents.superagent-file-days"]]) { r in
        if case let .value(v) = r { replies.append(v) } else { replies.append([:]) }
      }
      _ = await waitFor { replies.count > n }
      return (replies.last?["values"] as? [String: String]) ?? [:]
    }
    let v0 = await read()
    #expect(v0 == ["agents.superagent-file": "missing", "agents.superagent-file-kb": "0", "agents.superagent-file-days": "unknown"], "\(v0) \(replies)")
    try SuperagentFile.ensure(folder: AgentGuideSkill.folder(home: home))
    #expect(await read() == ["agents.superagent-file": "empty", "agents.superagent-file-kb": "1", "agents.superagent-file-days": "0"])
    let secret = "Nora's acme-secret-project FAKE-KEY-not-a-real-key-0000"
    try (SuperagentFile.text + "\n" + secret + "\n" + String(repeating: "x", count: 3_000) + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    let v = await read()
    #expect(v == ["agents.superagent-file": "has notes", "agents.superagent-file-kb": "4", "agents.superagent-file-days": "0"])
    let all = replies.map { "\($0)" }.joined()
    #expect(!all.contains("acme-secret-project") && !all.contains("Nora") && !all.contains("FAKE-KEY"), "treść nie wychodzi")
    // Polecenie nie zmienia pliku (status, person-only).
    let n = replies.count
    ex.run("app.do", args: ["id": "r1", "changes": [["key": "agents.superagent-file", "value": "empty"]], "ask": false,
                            "from": ["sid8": "abcd1234", "agent": "claude", "folder": "repo"], "origin": "local"]) { r in
      if case let .value(v) = r { replies.append(v) } else { replies.append([:]) }
    }
    _ = await waitFor { replies.count > n }
    #expect((replies.last?["result"] as? String) != "applied")
    #expect(try String(contentsOfFile: file, encoding: .utf8).contains("acme-secret-project"))
    // Ekranu `superagent-file` nie ma: odmowa bez otwarcia; ekran osoby dla stanu pliku to strona Agents.
    let m = replies.count
    ex.run("app.show", args: ["screen": "superagent-file", "from": ["sid8": "abcd1234", "agent": "claude", "folder": "repo"]]) { r in
      if case let .value(v) = r { replies.append(v) } else { replies.append(["refused": true]) }
    }
    _ = await waitFor { replies.count > m }
    // Ekran spoza listy: ramka odrzucona jako zły argument, zanim cokolwiek się otworzy.
    #expect(replies.last?["refused"] as? Bool == true, "\(replies.last ?? [:])")
    #expect(opener.opened.isEmpty)
    #expect(AppScreen(id: "superagent-file") == nil && !AgentOperations.screens.contains("superagent-file"))
    #expect(AgentOperations.spec(.agentsSuperagentFile).show == "agents")
  }

  /// Klasa: ekrany `modularos show` to okna i karty tej aplikacji. Nic w `AppOps/` nie otwiera pliku, adresu ani innej
  /// aplikacji przez `NSWorkspace`; otwarcie na zewnątrz wymaga karty z kliknięciem człowieka (jak `add-folder`).
  @Test func zadenEkranShowNieOtwieraNiczegoPozaAplikacja() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/moduleONE/AppOps")
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }
    #expect(files.contains("AppShow.swift"))
    for f in files {
      let t = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
      for word in ["NSWorkspace", "activateFileViewerSelecting", "SuperagentFileOpener", "openApplication"] {
        #expect(!t.contains(word), "\(f): \(word)")
      }
    }
  }
}
