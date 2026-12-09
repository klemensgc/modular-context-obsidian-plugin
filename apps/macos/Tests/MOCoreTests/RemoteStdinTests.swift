// Rura stdin dla ramek remote.* (WP-REMOTE, PLAN §5.2, §11): prawdziwe dziecko /bin/cat odbiera linię; po wyjściu
// dziecka zapis zwraca false bez SIGPIPE; DaemonSupervisor.sendToChild i onChildStarted na atrapach.
import Foundation
import Testing
@testable import MOCore

private func waitFor(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(timeout)
  while Date() < end { if cond() { return true }; usleep(10_000) }
  return cond()
}

@Suite(.serialized) struct RemoteStdinTests {
  @Test func catOdbieraLinieIPoWyjsciuFalse() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-stdin-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appendingPathComponent("out.txt").path
    let exited = NSLock()
    var exit: ProcessExit?
    let p = try FoundationProcessLauncher().launch(
      LaunchSpec(executable: "/bin/cat", arguments: [], environment: [:], cwd: dir.path, outputPath: out, holdStdin: true)
    ) { _, e in exited.lock(); exit = e; exited.unlock() }
    let frame = try RemoteFrames.deny(pendingId: "pend_0123456789abcdef")
    #expect(p.writeStdin(frame))
    #expect(p.writeStdin(Data()))
    #expect(waitFor { (try? Data(contentsOf: URL(fileURLWithPath: out))) == frame })
    // Dziecko kończy się sygnałem, rura zostaje otwarta po naszej stronie → zapis = false, bez awarii (SIGPIPE).
    p.signal(SIGTERM)
    #expect(waitFor { exited.lock(); defer { exited.unlock() }; return exit != nil })
    #expect(!p.writeStdin(frame))
    p.closeStdin()
    #expect(!p.writeStdin(frame))
  }

  @Test func epipeZanimPrzyjdzieWyjscieToFalse() throws {
    // /usr/bin/true kończy się od razu; zapis może trafić na EPIPE przed terminationHandler — nadal false, nie awaria.
    let p = try FoundationProcessLauncher().launch(
      LaunchSpec(executable: "/usr/bin/true", arguments: [], environment: [:], cwd: "/", outputPath: nil, holdStdin: true)
    ) { _, _ in }
    usleep(200_000)
    var results: [Bool] = []
    for _ in 0..<5 { results.append(p.writeStdin(Data(repeating: 0x41, count: 70_000))) }
    #expect(results.last == false)
  }

  @Test func bezRuryToFalse() throws {
    let p = try FoundationProcessLauncher().launch(
      LaunchSpec(executable: "/bin/sleep", arguments: ["5"], environment: [:], cwd: "/", outputPath: nil, holdStdin: false)
    ) { _, _ in }
    defer { p.signal(SIGKILL) }
    #expect(!p.writeStdin(Data("x\n".utf8)))
  }

  @Test func sendToChildIOnChildStarted() throws {
    let h = Harness()
    var started: [Int32] = []
    h.sup.onChildStarted = { pid in
      started.append(pid)
      h.sup.sendToChild(try! RemoteFrames.hello(supKey: remoteSupKey))
      h.sup.sendToChild(try! RemoteFrames.state(n: 1, state: nil))
    }
    var noChild: Bool?
    h.sup.sendToChild(Data("x\n".utf8)) { noChild = $0 }
    h.tick()
    #expect(noChild == false)
    h.startRunning()
    #expect(started == [h.launcher.last.pid])
    let lines = h.launcher.last.lines
    #expect(lines.count == 2)
    #expect(lines.first?.contains("\"remote.hello\"") == true && lines.last?.contains("\"remote.state\"") == true)
    var ok: Bool?
    h.sup.sendToChild(try RemoteFrames.deny(pendingId: "pend_1")) { ok = $0 }
    h.tick()
    #expect(ok == true && h.launcher.last.lines.count == 3)
    h.launcher.last.exited = true
    h.sup.sendToChild(Data("y\n".utf8)) { ok = $0 }
    h.tick()
    #expect(ok == false)
  }
}
