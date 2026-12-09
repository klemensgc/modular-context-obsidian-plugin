// Ramka stdin `agent.state` (`AgentFrames`, `AgentStateSender`): kształt przyjmowany przez usługę
// (`remote/supervisor-frames.ts`), `n` rośnie ściśle, ramka po `remote.hello` (start i restart usługi), po zmianie
// wiersza „Let agents change modularOS” i po zmianie znacznika gestu (Connect, Undo) na atrapie ujścia.
import Foundation
import Testing
@testable import MOCore

private final class MemFlags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class FrameSink: RemoteFrameSink {
  var lines: [[String: Any]] = []
  func send(_ line: Data) {
    if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { lines.append(o) }
  }
  var agent: [[String: Any]] { lines.filter { $0["t"] as? String == "agent.state" } }
}

@Suite(.serialized) struct AgentFramesTests {
  @Test func ramkaMaKsztaltUslugi() throws {
    let d = AgentFrames.state(n: 3, enabled: true)
    #expect(d.last == 0x0A)
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    #expect(Set(o.keys) == ["t", "v", "n", "enabled"])
    #expect(o["t"] as? String == "agent.state" && o["n"] as? Int == 3 && o["enabled"] as? Bool == true && o["v"] as? Int == 1)
  }

  @MainActor @Test func nRosnieScisle() {
    let sink = FrameSink()
    let s = AgentStateSender(enabled: { false }, listen: false)
    s.sink = sink
    s.send(); s.send(); s.send()
    #expect(sink.agent.compactMap { $0["n"] as? Int } == [1, 2, 3])
  }

  @MainActor @Test func zmianaPrzelacznikaIUndoWConnectWysylajaRamke() {
    let sink = FrameSink()
    let flags = MemFlags()
    let sw = AgentSwitch(storage: flags)
    let s = AgentStateSender(enabled: { sw.enabled })
    s.sink = sink
    // Connect: znacznik gestu (wiersz domyślnie włączony) → enabled.
    sw.installedByGesture = true
    #expect(sink.agent.last?["enabled"] as? Bool == true)
    // Wiersz „Let agents change modularOS” wyłączony → ramka z enabled false.
    sw.row = false
    #expect(sink.agent.last?["enabled"] as? Bool == false)
    sw.row = true
    // Undo w Connect zdejmuje znacznik bez ramki od siebie: ramkę wysyła nasłuch zmian przełącznika.
    sw.installedByGesture = false
    #expect(sink.agent.last?["enabled"] as? Bool == false)
    #expect(sink.agent.count >= 4)
    let ns = sink.agent.compactMap { $0["n"] as? Int }
    #expect(ns == ns.sorted() && Set(ns).count == ns.count)
  }

  @MainActor @Test func ramkaPoKazdymHelloStartuIRestartuUslugi() {
    let rh = ControllerHarness()
    let sink = FrameSink()
    let s = AgentStateSender(enabled: { true }, listen: false)
    s.sink = sink
    rh.c.onHelloAgent = { s.send() }
    rh.c.childStarted()
    #expect(sink.agent.count == 1)
    #expect(rh.sink.types.first == "remote.hello")
    // Restart usługi: nowe dziecko, nowe hello, kolejna ramka z większym `n`.
    rh.c.childStarted()
    #expect(sink.agent.compactMap { $0["n"] as? Int } == [1, 2])
  }

  @MainActor @Test func bezHelloNieMaRamkiPoStarcie() {
    let rh = ControllerHarness()
    rh.http.caps = (200, Data(#"{"ok":true}"#.utf8))
    var called = false
    rh.c.onHelloAgent = { called = true }
    rh.c.childStarted()
    #expect(!called)
  }
}
