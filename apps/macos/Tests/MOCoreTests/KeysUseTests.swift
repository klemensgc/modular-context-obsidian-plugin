// `keys.use` (GLOS): argumenty ramki, kolejność odmów (domyślnie `not-allowed`), parsowanie w `HostWire` i obsługa
// w `HostLinkClient` na atrapie gniazda — odpowiedź z tym samym `reqId`, bez klucza w ramce; bez wykonawcy =
// `unsupported`, złe argumenty = `bad-args:<powód>` bez wywołania wykonawcy.
import Foundation
import Testing
@testable import MOCore

private let key = "sk_" + String(repeating: "f00d", count: 12)

private func ctx(_ a: KeyAccess = .allowed(key), cloud: Bool = true, speech: Bool = true, rec: Bool = false) -> KeysUseContext {
  KeysUseContext(access: a, cloudVoice: cloud, speechEnabled: speech, recording: rec)
}

final class FakeKeysHandler: KeysUseHandling, @unchecked Sendable {
  private let lock = NSLock()
  private var _calls: [KeysUseRequest] = []
  var calls: [KeysUseRequest] { lock.lock(); defer { lock.unlock() }; return _calls }
  var answer: [String: Any] = ["ok": true]

  func handle(_ request: KeysUseRequest, reply: @escaping ([String: Any]) -> Void) {
    lock.lock(); _calls.append(request); lock.unlock()
    DispatchQueue.global().async { reply(self.answer) }
  }
}

struct KeysUseTests {
  @Test func argumenty() {
    let ok = KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak", "text": "  Gotowe. ", "language": "pl"])
    #expect(ok == .success(KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Gotowe.", language: "pl")))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak", "text": "x", "language": NSNull()])
      == .success(KeysUseRequest(provider: .elevenlabs, op: .speak, text: "x")))
    #expect(KeysUse.parse(args: nil) == .failure(.shape))
    #expect(KeysUse.parse(args: ["provider": "acme", "op": "speak", "text": "x"]) == .failure(.provider))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "read-key", "text": "x"]) == .failure(.op))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak", "text": "   "]) == .failure(.text))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak",
                                 "text": String(repeating: "a", count: 1001)]) == .failure(.text))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak", "text": "a\u{0}b"]) == .failure(.text))
    #expect(KeysUse.parse(args: ["provider": "elevenlabs", "op": "speak", "text": "x", "language": "de"]) == .failure(.language))
  }

  @Test func kolejnoscOdmow() {
    let r = KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Hej")
    #expect(KeysUse.check(r, ctx(.denied(.noKey), cloud: false)) == .noKey)
    #expect(KeysUse.check(r, ctx(.denied(.unreadable))) == .unreadable)
    #expect(KeysUse.check(r, ctx(.denied(.notAllowed), speech: false)) == .notAllowed)   // przełącznik pierwszy
    #expect(KeysUse.check(r, ctx(cloud: false)) == .cloudVoiceOff)
    #expect(KeysUse.check(r, ctx(speech: false)) == .speechOff)
    #expect(KeysUse.check(r, ctx(rec: true)) == .recording)
    #expect(KeysUse.check(r, ctx()) == nil)
  }

  @Test func wartosciWynikuBezKlucza() throws {
    let r = KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Hej")
    let done = KeysUse.doneValue(r, chars: 3)
    let denied = KeysUse.deniedValue(.notAllowed)
    for v in [done, denied] {
      let s = String(decoding: try JSONSerialization.data(withJSONObject: v), as: UTF8.self)
      #expect(!s.contains(key) && !s.contains("sk_"))
    }
    #expect(denied["error"] as? String == "not-allowed" && denied["ok"] as? Bool == false)
    #expect(done["chars"] as? Int == 3 && done["provider"] as? String == "elevenlabs")
  }

  @Test func hostWireParsuje() {
    let line = #"{"t":"cmd","reqId":"9","op":"keys.use","args":{"provider":"elevenlabs","op":"speak","text":"Hi"}}"#
    #expect(HostWire.parseDaemonFrame(line)
      == .cmd(reqId: "9", command: .keysUse(KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Hi"))))
    let bad = #"{"t":"cmd","reqId":"9","op":"keys.use","args":{"provider":"elevenlabs","op":"export"}}"#
    #expect(HostWire.parseDaemonFrame(bad) == .cmd(reqId: "9", command: .badKeys(.op)))
    #expect(HostWire.immediateReply(reqId: "9", command: .keysUse(KeysUseRequest(provider: .elevenlabs, op: .speak,
                                                                                text: "x"))) == nil)
    let rep = HostWire.immediateReply(reqId: "9", command: .badKeys(.provider)).map { String(decoding: $0, as: UTF8.self) }
    #expect(rep == #"{"error":"bad-args:provider","ok":false,"reqId":"9","t":"result"}"# + "\n")
  }
}

@Suite(.serialized) struct KeysUseHostLinkTests {
  private func cmd(_ id: String, _ args: [String: Any]) -> String {
    jsonLine(["t": "cmd", "reqId": id, "op": "keys.use", "args": args])
  }

  @Test func wykonawcaDostajeProsbeIOdpowiedzWraca() throws {
    let rig = try HostLinkRig("keys")
    defer { rig.cleanup() }
    let h = FakeKeysHandler()
    h.answer = KeysUse.deniedValue(.notAllowed)
    rig.client.keysHandler = h
    let c = try rig.connectReady()
    c.send(cmd("1", ["provider": "elevenlabs", "op": "speak", "text": "Gotowe."]))
    c.send(cmd("2", ["provider": "elevenlabs", "op": "dump"]))
    #expect(waitUntil(10_000) { c.result("1") != nil && c.result("2") != nil } != nil)
    let v = try #require(c.result("1")?["value"] as? [String: Any])
    #expect(v["error"] as? String == "not-allowed")
    #expect(c.result("2")?["error"] as? String == "bad-args:op")
    #expect(h.calls == [KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Gotowe.")])
    #expect(rig.osa.calls.isEmpty)
  }

  @Test func bezWykonawcyUnsupported() throws {
    let rig = try HostLinkRig("keysnone")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    c.send(cmd("1", ["provider": "elevenlabs", "op": "speak", "text": "Hej"]))
    #expect(waitUntil(10_000) { c.result("1") != nil } != nil)
    #expect(c.result("1")?["error"] as? String == "unsupported")
    #expect(rig.client.state.isReady)
  }
}
