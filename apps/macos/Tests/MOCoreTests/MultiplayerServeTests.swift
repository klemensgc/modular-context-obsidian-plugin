// The Multiplayer entrance command: the same words as the command shown for copying, from a fixed list of places (no
// shell PATH, no sudo), within a time limit. When it runs is the entrance guardian's decision
// (`MultiplayerServeGuardTests`); the model itself never runs anything when it is made. Only stand-ins: a recording
// runner and a stand-in binary in a temporary directory; the real tailscale is never called.
import Foundation
import Testing
@testable import MOCore

private final class Recorder: TailscaleRunner, @unchecked Sendable {
  var calls: [(path: String, args: [String], env: [String: String], timeout: TimeInterval)] = []
  var result: (status: Int32, out: Data)?
  init(_ r: (status: Int32, out: Data)?) { result = r }
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    calls.append((path, args, env, timeout))
    return result
  }
}

private final class Flags: FlagStorage {
  var items: [String: Any] = [:]
  func object(forKey k: String) -> Any? { items[k] }
  func set(_ v: Any?, forKey k: String) { items[k] = v }
  func removeObject(forKey k: String) { items[k] = nil }
}

private func model(_ r: Recorder, present: Set<String> = [MultiplayerServe.candidates[0]]) -> MultiplayerServeModel {
  MultiplayerServeModel(runner: r, isExecutable: { present.contains($0) }, background: { $0() }, main: { $0() })
}

@Suite struct MultiplayerServeTests {
  @Test func samePolecenieCoDoSkopiowania() {
    #expect(MultiplayerPane.command("tailscale") == (["tailscale"] + MultiplayerServe.onArguments).joined(separator: " "))
    #expect(MultiplayerServe.onArguments == ["serve", "--bg", "--https=8443", "http://127.0.0.1:47825"])
    #expect(MultiplayerServe.offArguments == ["serve", "--https=8443", "off"])
    #expect(MultiplayerServe.candidates == ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale",
                                            "/opt/homebrew/bin/tailscale"])
  }

  @Test func samoPowstanieNicNieUruchamia() {
    let r = Recorder((0, Data()))
    let m = model(r)
    var changes = 0
    m.onChange = { changes += 1 }
    #expect(m.state == .idle)
    #expect(r.calls.isEmpty, "making the model runs nothing")
    m.turnOn()
    #expect(r.calls.count == 1)
    #expect(m.state == .on)
    #expect(changes == 2)
  }

  /// The app setting only says that the entrance was opened here (so turning Multiplayer off closes it). It never shows
  /// „on” after a restart: the state starts idle and the truth about the entrance comes from the guardian's reading
  /// (the 9 Dec incident: the setting was there, the entrance was not). A successful turn-off forgets it.
  @Test func zapamietaneUstawienieNigdyNieDajeOn() {
    let store = Flags()
    let r = Recorder((0, Data()))
    let m = MultiplayerServeModel(runner: r, isExecutable: { _ in true }, background: { $0() }, main: { $0() }, store: store)
    #expect(m.state == .idle)
    m.turnOn()
    #expect(store.items[MultiplayerServeModel.serveOnKey] as? Bool == true)

    let again = Recorder((0, Data()))
    let restarted = MultiplayerServeModel(runner: again, isExecutable: { _ in true }, background: { $0() }, main: { $0() }, store: store)
    #expect(restarted.state == .idle, "a stored flag is not a reading")
    #expect(again.calls.isEmpty, "a restart runs nothing by itself")
    restarted.turnOff()
    #expect(store.items[MultiplayerServeModel.serveOnKey] == nil)

    let failed = Recorder((1, Data()))
    let f = MultiplayerServeModel(runner: failed, isExecutable: { _ in true }, background: { $0() }, main: { $0() }, store: store)
    f.turnOn()
    #expect(store.items[MultiplayerServeModel.serveOnKey] == nil, "a refused turn-on is not remembered")
  }

  @Test func klikUruchamiaTeSameArgumentyBezPowlokiISudo() throws {
    let r = Recorder((0, Data()))
    let m = model(r, present: ["/opt/homebrew/bin/tailscale"])
    m.turnOn()
    let c = try #require(r.calls.first)
    #expect(c.path == "/opt/homebrew/bin/tailscale")
    #expect(c.args == MultiplayerServe.onArguments)
    #expect(!c.args.contains("sudo") && !c.path.contains("sudo") && !c.path.hasSuffix("/sh") && !c.path.hasSuffix("/bash"))
    #expect(c.env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin", "never the user's shell PATH")
    #expect(c.timeout == MultiplayerServe.timeout && c.timeout > 0)
    m.turnOff()
    #expect(r.calls.last?.args == MultiplayerServe.offArguments)
    #expect(m.state == .off)
  }

  @Test func kolejnoscMiejsc() {
    #expect(MultiplayerServe.binary(isExecutable: { _ in true }) == "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    #expect(MultiplayerServe.binary(isExecutable: { $0.hasPrefix("/usr/local") || $0.hasPrefix("/opt") }) == "/usr/local/bin/tailscale")
    #expect(MultiplayerServe.binary(isExecutable: { _ in false }) == nil)
  }

  @Test func brakBinarkiBladILimitDajaPolecenieDoSkopiowania() {
    let none = Recorder((0, Data()))
    let a = model(none, present: [])
    a.turnOn()
    #expect(none.calls.isEmpty)
    #expect(a.state == .failed(MultiplayerServeModel.noBinary))

    let refused = Recorder((1, Data()))
    let b = model(refused)
    b.turnOn()
    #expect(b.state == .failed(MultiplayerServeModel.refused))

    let slow = Recorder(nil)
    let c = model(slow)
    c.turnOn()
    #expect(c.state == .failed(MultiplayerServeModel.tooSlow))
    #expect(MultiplayerServeModel.offCommand("tailscale") == "tailscale serve --https=8443 off")
  }

  /// A stand-in binary in its own temporary directory, run by the real process runner: it records its arguments and
  /// PATH. The real tailscale is never touched.
  @Test func atrapaBinarkiDostajeDokladnieArgumenty() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mp-serve-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let bin = dir.appendingPathComponent("tailscale").path
    let out = dir.appendingPathComponent("args.txt").path
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(out)'\nprintf 'PATH=%s\\n' \"$PATH\" >> '\(out)'\nexit 0\n"
      .write(toFile: bin, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin)
    let m = MultiplayerServeModel(runner: ProcessTailscaleRunner(), candidates: [bin], background: { $0() }, main: { $0() })
    m.turnOn()
    #expect(m.state == .on)
    let lines = try String(contentsOfFile: out, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(Array(lines.dropLast()) == MultiplayerServe.onArguments)
    #expect(lines.last == "PATH=/usr/bin:/bin:/usr/sbin:/sbin")
  }
}
