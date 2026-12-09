// „Cancel Update” przez prawdziwy `GitUpdater`: akcja okna `.cancel` → `cancelUpdate` → `GitUpdateRunControl`.
// Przygotowanie przebiegu (env powłoki) wstrzyknięte i wstrzymane, start procesu podmieniony na licznik, zamknięcie
// aplikacji na licznik, katalogi domu i stanu w mktemp -d. Żaden skrypt aktualizacji nie rusza, /Applications i katalogi
// właściciela nietknięte.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private func tmpDir() -> String {
  var t = Array("/private/tmp/mo-gitupdater-cancel.XXXXXX".utf8CString)
  return t.withUnsafeMutableBufferPointer { String(cString: mkdtemp($0.baseAddress!)!) }
}

/// Atrapy jednego przebiegu: wstrzymane przygotowanie, licznik startów i zamknięć.
@MainActor private final class Harness {
  let dir = tmpDir()
  var pendingEnv: (([String: String]) -> Void)?
  var spawns: [[String]] = []
  var quits = 0
  let saved = GitUpdater.sources
  var state: String { (dir as NSString).appendingPathComponent("state") }

  init() {
    let script = (dir as NSString).appendingPathComponent("aktualizuj.sh")
    FileManager.default.createFile(atPath: script, contents: Data("exit 99\n".utf8))
    var s = GitUpdater.Sources()
    s.paths = (home: dir, state: state, sandbox: true)
    s.script = script
    s.showWindow = { _ in }
    s.prepareEnv = { [unowned self] done in self.pendingEnv = done }
    s.spawn = { [unowned self] argv, _ in self.spawns.append(argv); return (pid_t(Int32.max), 0) }
    s.quit = { [unowned self] in self.quits += 1 }
    GitUpdater.sources = s
  }

  func finish() {
    GitUpdater.sources = saved
    try? FileManager.default.removeItem(atPath: dir)
  }

  /// Identyfikator przebiegu z argumentów startu (`--przebieg <id>`).
  func runId(_ argv: [String]) -> String? {
    guard let i = argv.firstIndex(of: "--przebieg"), i + 1 < argv.count else { return nil }
    return argv[i + 1]
  }

  func appendLog(_ line: String) throws {
    let logs = (dir as NSString).appendingPathComponent("Library/Logs/modular-context")
    let file = try #require(try FileManager.default.contentsOfDirectory(atPath: logs).first { $0.hasPrefix("aktualizacja-") })
    let h = try #require(FileHandle(forWritingAtPath: (logs as NSString).appendingPathComponent(file)))
    h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try h.close()
  }
}

@MainActor @Suite(.serialized) struct GitUpdaterCancelTests {
  init() { _ = NSApplication.shared }

  /// Cancel w czasie przygotowania: ekran „Update cancelled”, a gdy przygotowanie dobiegnie końca — zero startów.
  @Test func cancelWCzasiePrzygotowaniaNieStartujeInstalatora() throws {
    let h = Harness(); defer { h.finish() }
    let u = GitUpdater()
    u.perform(.update)
    #expect(u.running)
    let ready = try #require(h.pendingEnv)
    u.perform(.cancel)
    #expect(u.currentScreen == .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.sentence(errorClass: "anulowano")))
    #expect(GitUpdateCopy.sentence(errorClass: "anulowano").hasPrefix("Update cancelled"))
    #expect(!u.running)
    ready(["PATH": "/usr/bin:/bin"])                      // przygotowanie kończy się po kliknięciu
    #expect(h.spawns.isEmpty)
    #expect(u.currentScreen == .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.sentence(errorClass: "anulowano")))
    #expect(!FileManager.default.fileExists(atPath: GitUpdatePaths.scriptCopy(h.state)))
  }

  /// Cancel po starcie: „Cancelling…”, znacznik z identyfikatorem tego przebiegu, „@@ zamknij” nie zamyka aplikacji.
  @Test func cancelPoStarcieZapisujeZnacznikIBlokujeZamkniecie() throws {
    let h = Harness(); defer { h.finish() }
    let u = GitUpdater()
    u.perform(.update)
    let ready = try #require(h.pendingEnv)
    ready(["PATH": "/usr/bin:/bin"])
    #expect(h.spawns.count == 1)
    let id = try #require(h.runId(h.spawns[0]))
    #expect(!id.isEmpty)
    u.perform(.cancel)
    #expect(u.currentScreen == .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.cancelling))
    #expect(try String(contentsOfFile: GitUpdatePaths.cancel(h.state), encoding: .utf8) == id + "\n")
    u.perform(.cancel)                                     // drugi klik: dalej ten sam znacznik, bez drugiego startu
    #expect(h.spawns.count == 1)
    try h.appendLog("@@ zamknij")
    u.readTail()
    #expect(h.quits == 0)
    #expect(!u.quittingForUpdate)
  }

  /// Kontrola atrapy: bez Cancel „@@ zamknij” zamyka aplikację (licznik), więc zero w teście wyżej coś znaczy.
  @Test func bezCancelZamknijZamykaAplikacje() throws {
    let h = Harness(); defer { h.finish() }
    let u = GitUpdater()
    u.perform(.update)
    let ready = try #require(h.pendingEnv)
    ready(["PATH": "/usr/bin:/bin"])
    #expect(h.spawns.count == 1)
    try h.appendLog("@@ zamknij")
    u.readTail()
    #expect(h.quits == 1)
    u.readTail()
    #expect(h.quits == 1)                                  // jedno zamknięcie na przebieg
  }
}
