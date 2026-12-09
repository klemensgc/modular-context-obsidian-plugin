// Ramki `app.*` po stronie aplikacji (`AppOpsWire`, `AgentChangeEntry`): sekret nigdy w ramce ani w dzienniku,
// wartość `personal` bez `undo` i bez wpisu w dzienniku, `origin` inny niż `local` odrzucony, pytanie aplikacji
// liczone z listy operacji. Każdy test ma kontrolę dodatnią obok, więc pada tylko po wyłączeniu swojej linii.
import Foundation
import Testing
@testable import MOCore

@Suite struct AppOpsWireTests {
  /// Atrapa klucza w kawałkach (żaden skaner nie bierze jej za prawdziwy klucz).
  static let fakeKey = ["sk", "test", "0000", "abcd"].joined(separator: "_")

  @Test func kluczGlosuWychodziJakoSetNigdyWartosc() {
    #expect(AppOpsWire.wireValue(.voiceKey, Self.fakeKey) == "set")
    #expect(AppOpsWire.wireValue(.voiceKey, nil) == "not set")
    #expect(AppOpsWire.wireValue(.voiceKey, "") == "not set")
    let read = AppOpsWire.readValue([.voiceKey: Self.fakeKey])
    #expect((read["values"] as? [String: String])?["voice.key"] == "set")
    // Kontrola: wartość zwykła wychodzi bez zmian.
    #expect(AppOpsWire.wireValue(.notchSound, "on") == "on")
  }

  @Test func adresZdalnegoDostepuWychodziJakoSet() {
    #expect(AgentOperations.spec(.remoteAddress).opClass == .personOnly)
    #expect(AppOpsWire.wireValue(.remoteAddress, "100.64.0.7") == "set")
    #expect(AppOpsWire.wireValue(.remoteAddress, nil) == "not set")
  }

  @Test func doValueBezUndoDlaWartosciOsobistej() {
    let v = AppOpsWire.doValue(.applied, results: [
      (key: .ownerName, result: .applied, undo: "modularos set owner.name=Nora"),
      (key: .notchSound, result: .applied, undo: "modularos set notch.sound=off"),
    ])
    let rs = v["results"] as? [[String: Any]] ?? []
    #expect(rs.count == 2)
    #expect(rs.first?["key"] as? String == "owner.name")
    #expect(rs.first?["undo"] == nil)
    // Kontrola: zwykła wartość zachowuje undo.
    #expect(rs.last?["undo"] as? String == "modularos set notch.sound=off")
  }

  @Test func wpisDziennikaBezWartosciOsobistej() {
    let at = Date(timeIntervalSince1970: 0)
    let name = AgentChangeEntry(at: at, agent: .claude, key: .ownerName, value: "Nora", result: .applied)
    #expect(name.value == "")
    #expect(name.wire["value"] as? String == "")
    #expect(name.key == "owner.name")
    // Kontrola: zwykła wartość trafia do wpisu.
    let sound = AgentChangeEntry(at: at, agent: .claude, key: .notchSound, value: "on", result: .applied)
    #expect(sound.value == "on")
  }

  static func doArgs(origin: Any?) -> [String: Any] {
    var a: [String: Any] = [
      "id": "c1", "changes": [["key": "notch.sound", "value": "on"]], "ask": false,
      "from": ["sid8": "ab12cd34", "agent": "claude", "folder": "notes"],
    ]
    if let origin { a["origin"] = origin }
    return a
  }

  @Test func parseDoOdrzucaOriginInnyNizLocal() {
    #expect(AppOpsWire.parseDo(args: Self.doArgs(origin: "remote")) == .failure(.origin))
    #expect(AppOpsWire.parseDo(args: Self.doArgs(origin: "peer")) == .failure(.origin))
    #expect(AppOpsWire.parseDo(args: Self.doArgs(origin: nil)) == .failure(.origin))
    // Kontrola: ta sama ramka z `local` przechodzi.
    guard case let .success(r) = AppOpsWire.parseDo(args: Self.doArgs(origin: "local")) else {
      Issue.record("local odrzucone"); return
    }
    #expect(r.changes == [AppOpsChange(key: .notchSound, value: "on")])
  }

  @Test func ukrycieGlaukiPytaTylkoPrzyWylaczeniu() {
    let s = AgentOperations.spec(.glaukaHideFromSharing)
    #expect(s.opClass == .exposes)
    #expect(s.needsAsk("off"))
    #expect(!s.needsAsk("on"))
  }

  @Test func folderyNieSaZmianaOtherMacsJest() {
    #expect(AgentOperations.spec(.sourcesFiles).kind == .status)
    #expect(AgentOperations.spec(.sourcesFiles).opClass == .personOnly)
    #expect(AgentOperations.spec(.sourcesFiles).show == "sources")
    // Other Macs to zwykły przełącznik bez pytania aplikacji: niczego nie otwiera na zewnątrz.
    #expect(AgentOperations.spec(.pluginsOtherMacs).kind == .set)
    #expect(AgentOperations.spec(.pluginsOtherMacs).opClass == .local)
  }

  @Test func zdaniePrzyShowWedlugWolajacego() {
    #expect(AgentShowRequest(screen: "phone", caller: .claude).sentence.hasPrefix("Claude asked to show this."))
    #expect(AgentShowRequest(screen: "phone", caller: .codex).sentence.hasPrefix("Codex asked to show this."))
    #expect(AgentShowRequest(screen: "phone", caller: .terminal).sentence
      .hasPrefix("A command on this Mac asked to show this."))
  }

  // MARK: ramki host.sock

  @Test func ramkiAppIdaDoWykonawcyZArgumentami() throws {
    let line = #"{"t":"cmd","reqId":"7","op":"app.do","args":{"id":"x","changes":[{"key":"notch.sound","value":"on"}],"ask":false,"from":{"sid8":"abcd1234","agent":"claude","folder":"p"},"origin":"local"}}"#
    guard case let .cmd(reqId, cmd)? = HostWire.parseDaemonFrame(line), case let .app(f) = cmd else {
      Issue.record("app.do nie dotarło do wykonawcy"); return
    }
    #expect(reqId == "7" && f.op == "app.do")
    let args = try #require(f.argsObject as? [String: Any])
    #expect(args["origin"] as? String == "local")
    // Wykonawca, nie natychmiastowa odpowiedź hosta.
    #expect(HostWire.immediateReply(reqId: "7", command: cmd) == nil)
    for op in AppOpsWire.ops {
      guard case .app? = { () -> HostCommand? in
        if case let .cmd(_, c)? = HostWire.parseDaemonFrame(#"{"t":"cmd","reqId":"1","op":"\#(op)","args":{}}"#) { return c }
        return nil
      }() else { Issue.record("\(op) bez wykonawcy"); continue }
    }
    // Kontrola: inne `op` dalej `unsupported`.
    if case let .cmd(_, c)? = HostWire.parseDaemonFrame(#"{"t":"cmd","reqId":"1","op":"app.nope","args":{}}"#) {
      #expect(c == .unsupported)
    }
  }

  /// Przyczyna porażki: tylko przy `failed`, tylko id z listy; dziennik zapisany przed przyczynami czyta się dalej.
  @Test func przyczynaTylkoPrzyFailedIZListy() throws {
    let f = AppOpsWire.doValue(.failed, results: [], reason: .applyFailed, cause: .notConfirmed)
    #expect(f["cause"] as? String == "not-confirmed")
    #expect(AppOpsWire.doValue(.applied, results: [], cause: .notConfirmed)["cause"] == nil)
    let old = Data(#"[{"at":"2026-11-28T10:00:00Z","agent":"claude","key":"notch.sound","value":"on","result":"failed"}]"#.utf8)
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    let entries = try d.decode([AgentChangeEntry].self, from: old)
    #expect(entries.count == 1 && entries[0].knownCause == nil && entries[0].wire["cause"] == nil)
    var e = AgentChangeEntry(at: Date(), agent: .claude, key: .multiplayerOn, value: "on", result: .failed, cause: .keychainWaiting)
    #expect(e.wire["cause"] as? String == "keychain-waiting")
    e.cause = "/Users/x/secret"
    #expect(e.wire["cause"] == nil, "tekst spoza listy nie wychodzi")
    #expect(AgentChangeEntry(at: Date(), agent: .claude, key: .notchSound, value: "on", result: .applied, cause: .deadline).cause == nil)
  }
}
