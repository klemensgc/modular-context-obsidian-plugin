// Kontrakt NDJSON v1 silnika `modularos-setup` (WP-ENABLER §2.2, §2.4, §7, Załącznik A): 20 identyfikatorów kroków
// w kolejności i z zależnościami z tabeli, 13 zgód, `state` → `level`, kody wyjścia, dekodowanie trzech wzorcowych
// strumieni (przypiętych sumą SHA-256), tolerancja nieznanych pól i `ev`, odrzucenie `v` ≠ 1, wrogie napisy,
// dzielnik wierszy z limitami 64 KiB / 8 MiB i reguła „kod procesu = `end.exit`”. Bez procesów.
import CryptoKit
import Foundation
@testable import MOCore
import Testing

private func sha256(_ s: String) -> String {
  SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

@Suite struct SetupContractTests {
  @Test func dwadziesciaKrokowWKolejnosciZTabeli() throws {
    let ids = SetupStepID.allCases.map(\.rawValue)
    #expect(ids == ["mac", "clt", "brew", "brew-path", "packages", "claude", "claude-login", "gh-login", "repo", "app",
                    "daemon", "hooks", "obsidian", "vault", "plugin", "plugin-on", "claude-perms", "fda", "gmail",
                    "calendar"])
    #expect(SetupStepID.allCases.map(\.spec.order) == Array(stride(from: 10, through: 200, by: 10)))
    #expect(SetupStepID.allCases.sorted() == SetupStepID.allCases)
    #expect(SetupStepID.allCases.filter { $0.spec.phase == .bootstrap }.count == 10)
  }

  @Test func zaleznosciJakWParagrafie22() throws {
    let deps = Dictionary(uniqueKeysWithValues: SetupStepID.allCases.map { ($0, Set($0.spec.deps)) })
    #expect(deps[.clt] == [.mac])
    #expect(deps[.claude] == [.mac])
    #expect(deps[.brew] == [.clt])
    for id in [SetupStepID.brewPath, .packages, .obsidian] { #expect(deps[id] == [.brew]) }
    #expect(deps[.claudeLogin] == [.claude])
    #expect(deps[.ghLogin] == [.packages])
    #expect(deps[.repo] == [.ghLogin])
    #expect(deps[.app] == [.repo, .packages, .clt])
    #expect(deps[.vault] == [.obsidian])
    #expect(deps[.plugin] == [.vault, .repo])
    #expect(deps[.pluginOn] == [.plugin, .daemon])
    #expect(deps[.claudePerms] == [.vault, .claude])
    #expect(deps[.hooks] == [.daemon])
    #expect(SetupStepID.hooks.spec.consents.isEmpty)
    #expect(deps[.gmail] == [.claudeLogin])
    #expect(deps[.calendar] == [.claudeLogin])
    // Każda zależność jest wcześniej w kolejności (lista da się przejść od góry).
    for id in SetupStepID.allCases { for d in id.spec.deps { #expect(d < id) } }
  }

  @Test func terminalITrzyRodzajeNaprawcy() throws {
    #expect(TerminalHandoff.terminalSteps == [.clt, .brew, .claudeLogin, .ghLogin])
    #expect(SetupStepID.appOwned == [.daemon, .hooks, .pluginOn, .fda])
    #expect(SetupStepID.allCases.filter { $0.spec.fixer == .app }.map(\.rawValue) == ["daemon", "hooks", "plugin-on", "fda"])
    #expect(SetupStepID.fda.visibleOnlyWith == .whatsapp)
    #expect(SetupStepID.gmail.visibleOnlyWith == .gmail)
    #expect(SetupStepID.calendar.visibleOnlyWith == .calendar)
  }

  @Test func kazdyStateMaSwojLevel() throws {
    let want: [SetupState: StatusLevel] = [.ok: .ok, .missing: .warn, .outdated: .warn, .waiting: .warn, .broken: .fail,
                                           .blocked: .info, .off: .info, .unknown: .info]
    #expect(Set(want.keys) == Set(SetupState.allCases))
    for (s, l) in want { #expect(s.level == l, "\(s.rawValue)") }
    #expect(SetupState(wire: "exploded") == .unknown)
  }

  @Test func zgodyIKodyWyjscia() throws {
    #expect(SetupConsentID.allCases.map(\.rawValue) == ["t.tools", "t.admin", "t.claude", "t.app", "t.obsidian", "d.files",
                                                        "d.gmail", "d.calendar", "d.whatsapp", "d.imessage", "d.notes",
                                                        "d.slack", "d.telegram"])
    #expect(SetupConsentID.allCases.filter { !$0.isAvailable } == [.imessage, .notes, .slack, .telegram])
    // Obsidian domyślnie wyłączony (silnik: CT_DEFAULT=false); dane wyłączone.
    #expect(SetupConsentID.allCases.filter { $0.defaultOn } == [.tools, .admin, .claude, .app])
    #expect(SetupConsentID.allCases.filter { $0.group == .data }.allSatisfy { !$0.defaultOn })
    #expect(SetupExitCode.allCases.map(\.rawValue) == [0, 1, 2, 3, 10, 11, 12, 13, 14, 20, 21, 22, 30, 40])
    #expect(SetupRun(wire: "elsewhere") == .terminal)
    #expect(SetupFixer(wire: "robot") == SetupFixer.none)
  }
}

@Suite struct SetupEventTests {
  @Test func wzorcePrzypieteBajtWBajt() throws {
    for (s, n, h) in SetupGolden.pins {
      #expect(s.utf8.count == n)
      #expect(s.hasSuffix("}\n") && !s.hasSuffix("\n\n"))
      #expect(sha256(s) == h)
    }
  }

  @Test func a1CheckNaCzystymMacu() throws {
    let t = SetupTranscript(output: SetupGolden.a1CheckBootstrap)
    #expect(t.errors.isEmpty)
    #expect(t.events.count == 5)
    #expect(t.start == SetupStartEvent(cmd: "check", engine: "1.1.0", dry: false, ts: "2026-11-15T12:00:00Z"))
    let rows = t.steps
    #expect(rows.map(\.id) == [.mac, .clt, .brew])
    #expect(rows.map(\.state) == [.ok, .missing, .blocked])
    #expect(rows.allSatisfy { $0.levelMatchesState })
    let clt = rows[1]
    #expect(clt.title == "Apple developer tools")
    #expect(clt.fixer == .engine && clt.run == .terminal)
    #expect(clt.needs == [.admin, .network] && clt.needsAdmin)
    #expect(clt.consent == [.tools, .admin] && clt.unknownConsents.isEmpty)
    #expect(clt.deps == [.mac])
    #expect(clt.minutes == 5...15)
    #expect(clt.undo == "sudo rm -rf /Library/Developer/CommandLineTools")
    #expect(rows[2].undo == #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh)""#)
    #expect(rows[0].detail == "Apple Silicon, macOS 26.1, administrator account.")
    let end = try #require(t.end)
    #expect(end.exit == 3 && end.ok == 1 && end.warn == 1 && end.fail == 0 && end.info == 1)
    #expect(t.verify(processExit: 3) == .success(end))
  }

  @Test func a2FixNaSucho() throws {
    let t = SetupTranscript(output: SetupGolden.a2FixBrewPathDry)
    #expect(t.errors.isEmpty)
    #expect(t.start?.dry == true)
    guard case let .cmd(c) = t.events[2] else { Issue.record("cmd"); return }
    #expect(c.id == "brew-path" && c.n == 1 && !c.sudo && c.dry)
    #expect(c.sh == #"printf '%s\n' '# modularOS setup' 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile"#)
    #expect(c.why == "Tell Terminal where Homebrew is.")
    guard case let .done(d) = t.events[3] else { Issue.record("done"); return }
    #expect(d == SetupDoneEvent(id: "brew-path", ok: true, state: .missing, code: 0, ms: 0, ledger: false, dry: true,
                                reason: nil))
    #expect(t.steps.first?.undo == "Remove the two lines marked '# modularOS setup' from ~/.zprofile")
    #expect(try #require(t.end).exit == 0)
  }

  @Test func a3FixBezTerminala() throws {
    let t = SetupTranscript(output: SetupGolden.a3FixClaudeLoginNoTTY)
    #expect(t.errors.isEmpty)
    #expect(t.events.count == 6)
    guard case let .wait(w) = t.events[3] else { Issue.record("wait"); return }
    #expect(w.waitFor == .browser)
    #expect(w.hint == "This step runs in Terminal and opens your browser to sign in to Claude.")
    guard case let .done(d) = t.events[4] else { Issue.record("done"); return }
    #expect(!d.ok && d.reason == .terminal && !d.dry)
    #expect(try #require(t.end).exit == 10)
    #expect(t.verify(processExit: 10).isSuccess)
    #expect(t.verify(processExit: 0) == .failure(.exitMismatch(json: 10, process: 0)))
  }

  @Test func tolerancjaNieznanychPolIEv() throws {
    let line = #"{"v":1,"ev":"step","id":"vault","title":"Your vault","state":"sparkly","future":{"x":[1,2]},"needs":["admin","teleport"],"consent":["t.obsidian","d.mind"],"deps":["obsidian","moon"],"items":["one",{"id":"python3","state":"ok","version":"3.13"},{"bad":1},7]}"#
    guard case let .success(.step(r)) = SetupEventDecoder.decode(line) else { Issue.record("step"); return }
    #expect(r.state == .unknown && r.level == .info)
    #expect(r.phase == .app && r.order == 140)                    // brak pól → z tabeli
    #expect(r.fixer == .engine && r.run == .direct)
    #expect(r.needs == [.admin])
    #expect(r.consent == [.obsidian] && r.unknownConsents == ["d.mind"])
    #expect(r.deps == [.obsidian])
    #expect(r.items == [SetupStepItem(name: "one"), SetupStepItem(name: "python3", state: .ok, version: "3.13")])
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"sparkle","x":1}"#) == .success(.unknown("sparkle")))
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"step","id":"teleport","title":"x","state":"ok"}"#)
            == .success(.unknown("step")))
  }

  @Test func zleWierszeSaBledamiTegoWiersza() throws {
    #expect(SetupEventDecoder.decode("not json") == .failure(.notJSON))
    #expect(SetupEventDecoder.decode("[1,2]") == .failure(.notObject))
    #expect(SetupEventDecoder.decode(#"{"ev":"start"}"#) == .failure(.version(nil)))
    #expect(SetupEventDecoder.decode(#"{"v":2,"ev":"start"}"#) == .failure(.version(2)))
    #expect(SetupEventDecoder.decode(#"{"v":true,"ev":"start"}"#) == .failure(.version(nil)))
    #expect(SetupEventDecoder.decode(#"{"v":1}"#) == .failure(.missingEv))
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"start","cmd":"check","engine":"1","dry":1,"ts":""}"#)
            == .failure(.badField(ev: "start", field: "dry")))
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"end","cmd":"check","exit":"3"}"#)
            == .failure(.badField(ev: "end", field: "exit")))
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"end","cmd":"check","exit":3.5}"#)
            == .failure(.badField(ev: "end", field: "exit")))
    // Jeden zły wiersz w środku nie psuje reszty.
    let t = SetupTranscript(output: SetupGolden.a2FixBrewPathDry.replacingOccurrences(of: #"{"v":1,"ev":"cmd""#,
                                                                                         with: #"{"v":1,"ev":"cmd"#))
    #expect(t.errors.count == 1 && t.errors[0].line == 3)
    #expect(t.end?.exit == 0)
  }

  @Test func wrogieNapisyPrzechodzaBezZmian() throws {
    let hostile = "cudzysłów \" ukośnik \\ tab \t ESC \u{1B}[31m zażółć gęślą jaźń 🙂"
    let enc = String(decoding: try! JSONSerialization.data(withJSONObject: ["v": 1, "ev": "out", "id": "packages",
                                                                             "stream": "stderr", "line": hostile]),
                     as: UTF8.self)
    guard case let .success(.out(o)) = SetupEventDecoder.decode(enc) else { Issue.record("out"); return }
    #expect(o.line == hostile && o.stream == .stderr && !o.cut)
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"out","id":"x","line":"a","cut":true}"#)
            == .success(.out(SetupOutEvent(id: "x", stream: .stdout, line: "a", cut: true))))
    // CRLF na końcu wiersza.
    #expect(SetupEventDecoder.decode(line: Data(#"{"v":1,"ev":"wait","id":"repo","for":"invite","hint":"h"}"#.utf8) + Data([0x0D]))
            == .success(.wait(SetupWaitEvent(id: "repo", waitFor: .invite, hint: "h"))))
  }

  @Test func zdarzeniaZgodIRejestru() throws {
    let c = SetupEventDecoder.decode(#"{"v":1,"ev":"consent","id":"d.files","group":"data","title":"Folders I choose","body":"b","unlocks":["d.files"],"on":true,"default":false,"available":true,"at":"2026-11-15T12:00:00Z","source":"app","scope":["/Users/jan/Projekty"]}"#)
    guard case let .success(.consent(e)) = c else { Issue.record("consent"); return }
    #expect(e.on && !e.defaultOn && e.available && e.scope == ["/Users/jan/Projekty"] && e.source == "app")
    let one = SetupEventDecoder.decode(#"{"v":1,"ev":"consent","id":"d.slack","title":"Slack","available":false,"scope":"x"}"#)
    guard case let .success(.consent(s)) = one else { Issue.record("consent2"); return }
    #expect(s.group == .data && !s.available && s.scope == ["x"])
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"ledger","ts":"t","id":"packages","what":"brew install jq","undo":"brew uninstall jq"}"#)
            == .success(.ledger(SetupLedgerEvent(ts: "t", id: "packages", what: "brew install jq", undo: "brew uninstall jq"))))
  }

  @Test func transkryptBezEndAlboStartLamieKontrakt() throws {
    let lines = SetupGolden.a1CheckBootstrap.split(separator: "\n").map(String.init)
    let bezEnd = SetupTranscript(output: lines.dropLast().joined(separator: "\n"))
    #expect(bezEnd.verify(processExit: 3) == .failure(.missingEnd))
    let bezStart = SetupTranscript(output: lines.dropFirst().joined(separator: "\n") + "\n")
    #expect(bezStart.verify(processExit: 3) == .failure(.missingStart))
    // Ostatni wiersz bez LF też jest czytany.
    let bezLF = SetupTranscript(output: String(SetupGolden.a1CheckBootstrap.dropLast()))
    #expect(bezLF.end?.exit == 3)
  }
}

@Suite struct NDJSONLineSplitterTests {
  @Test func wierszePociętePoKawalku() throws {
    var s = NDJSONLineSplitter()
    var got: [String] = []
    for b in SetupGolden.a3FixClaudeLoginNoTTY.utf8 { got += s.feed(Data([b])).map { String(decoding: $0, as: UTF8.self) } }
    got += s.finish().map { String(decoding: $0, as: UTF8.self) }
    #expect(got == SetupGolden.a3FixClaudeLoginNoTTY.split(separator: "\n").map(String.init))
    #expect(s.overlong == 0 && !s.overflow)
  }

  @Test func zaDlugiWierszPominietyWCalosci() throws {
    var s = NDJSONLineSplitter(maxLine: 10, maxTotal: 1000)
    var out = s.feed(Data("abc\n0123456789ABC".utf8))
    out += s.feed(Data("DEFGH\nok\n".utf8))
    out += s.feed(Data("01234567890123".utf8))
    out += s.finish()
    #expect(out.map { String(decoding: $0, as: UTF8.self) } == ["abc", "ok"])
    #expect(s.overlong == 2)
  }

  @Test func domyslneLimity64KiBI8MiB() throws {
    #expect(NDJSONLineSplitter.defaultMaxLine == 65536)
    #expect(NDJSONLineSplitter.defaultMaxTotal == 8 * 1024 * 1024)
    var s = NDJSONLineSplitter()
    let big = Data(repeating: 0x61, count: 65537) + Data([0x0A]) + Data("x\n".utf8)
    #expect(s.feed(big).map { String(decoding: $0, as: UTF8.self) } == ["x"])
    #expect(s.overlong == 1)
  }

  @Test func przepelnienieStrumieniaOdcina() throws {
    var s = NDJSONLineSplitter(maxLine: 100, maxTotal: 8)
    let a = s.feed(Data("1234\n5678\n9".utf8))
    #expect(a.map { String(decoding: $0, as: UTF8.self) } == ["1234"])
    #expect(s.overflow && s.total == 8)
    #expect(s.feed(Data("more\n".utf8)).isEmpty)
    #expect(s.finish().isEmpty)
    var t = SetupTranscript(output: Data(SetupGolden.a1CheckBootstrap.utf8), maxTotal: 100)
    #expect(t.overflow)
    #expect(t.verify(processExit: 3) == .failure(.tooBig))
    t = SetupTranscript(output: SetupGolden.a1CheckBootstrap)
    #expect(!t.overflow)
  }
}

extension Result {
  var isSuccess: Bool { if case .success = self { return true } else { return false } }
}
