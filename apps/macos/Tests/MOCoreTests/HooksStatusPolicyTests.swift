// HooksStatusPolicyTests (D3 v2 §4.8, §14.2; D5 v2 §2.6, §3.4; K0-16, K0-15a; WP2-06): `aktualne` / `nieaktualne` /
// `brak` / `pominięte` / `błąd` — inny `launcher.node`, `nodeOk:false`, `shimOk:false`, `status:"change"`,
// `hooks.skipped`; kropka tylko przy „nieaktualne”; wartość do `--expect` = pole `expect` (nie
// `files[].before.sha256`); błąd kontraktu → „zaktualizuj moduleONE”. Cztery pliki `status-*.json` z `core` (pominięte
// z komunikatem, gdy katalogu brak) + dokumenty syntetyczne (zawsze).
import Foundation
import Testing
@testable import MOCore

/// `statusOKJSON` po zmianach (ścieżka pola → wartość; nil = usuń pole).
private func doc(_ changes: [([String], Any?)] = []) throws -> HooksDocument {
  var o = try jsonDict(statusOKJSON)
  for (path, value) in changes { setNested(&o, path, value) }
  return try HooksDocument.decode(serialized(o))
}

private func eval(_ d: HooksDocument, skipped: Bool = false, node: String? = fixtureNode) -> HooksVerdict {
  HooksStatusPolicy.evaluate(document: d, skipped: skipped, ownNode: node)
}

private let settingsPath = "/HOME/.claude/settings.json"

@Suite struct HooksStatusPolicyTests {
  // MARK: pliki wzorcowe status-*

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func czteryPlikiStatusZCore() throws {
    let ok = eval(try fixtureDocument("status-ok"))
    #expect(ok == HooksVerdict(state: .current, result: .ok,
                               expect: "eb90a2550112c82574011a9cd7ae484ec16ad833c551ecb4459aa1d5d37d2bdc"))
    #expect(!ok.badge)

    let outdated = eval(try fixtureDocument("status-outdated"))
    #expect(outdated.state == .outdated && outdated.badge)
    #expect(outdated.outdatedReasons == [.reported, .file(target: "claude", path: settingsPath, status: .change)])
    #expect(outdated.expect == "6bdabee2f520e16e3479917d0f814167880108add90597d1ee90ac4d934f9a82")
    #expect(outdated.warnings.map(\.code) == ["legacy-python-shim"])      // ostrzeżenie nie zmienia stanu

    let missing = eval(try fixtureDocument("status-not-installed"))
    #expect(missing.state == .missing && !missing.badge && missing.failure == nil)
    let skipped = eval(try fixtureDocument("status-not-installed"), skipped: true)
    #expect(skipped.state == .skipped && !skipped.badge && skipped.failure == nil)

    let broken = eval(try fixtureDocument("status-broken"))
    #expect(broken.state == .failed && !broken.badge && broken.expect == nil)
    #expect(broken.failure?.errorInfo?.code == "duplicate-set")
    #expect(broken.failure?.errorInfo?.hint == DaemonJSONTests.duplicateHint)   // przycisk „Usuń wpisy z …”
    #expect(broken.failure?.updateApp == false)
    #expect(broken.warnings.map(\.code) == ["daemon-down"])
    guard case .broken = broken.failure else { Issue.record("oczekiwane .broken"); return }
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func dokumentyInnychPodkomendNieSaStatusem() throws {
    for n in hooksFixtureNames where !n.hasPrefix("status-") && n != "config-get" {
      let v = eval(try fixtureDocument(n))
      #expect(v.state == .failed && v.failure == .contract("command") && v.failure?.updateApp == true, "\(n)")
    }
  }

  // MARK: aktualne / nieaktualne (kontrola krzyżowa dokumentu `ok`)

  @Test func aktualneTylkoGdyNicDoZmiany() throws {
    let v = eval(try doc())
    #expect(v.state == .current && v.outdatedReasons.isEmpty && v.failure == nil && !v.badge)
    #expect(eval(try doc(), node: nil).state == .current)              // bez znanego node — bez porównania
    #expect(eval(try doc([(["files", "0", "status"], "absent")])).state == .current)   // brak pliku = nic do zapisu
  }

  @Test func innyLauncherNodeToNieaktualne() throws {
    // Aplikacja przeniesiona (M-05): node aplikacji ≠ node w launcherze.
    let moved = eval(try doc(), node: "/Applications/moduleONE.app/Contents/Helpers/node")
    #expect(moved.state == .outdated && moved.outdatedReasons == [.otherNode] && moved.badge)
    let none = eval(try doc([(["launcher", "node"], NSNull())]))
    #expect(none.state == .outdated && none.outdatedReasons == [.otherNode])
  }

  @Test func zmianaPlikuAlboLauncheraToNieaktualne() throws {
    for s in ["change", "new", "delete"] {
      let v = eval(try doc([(["files", "0", "status"], s)]))
      #expect(v.state == .outdated && v.badge, "\(s)")
      #expect(v.outdatedReasons == [.file(target: "claude", path: settingsPath, status: HooksFileStatus(rawValue: s)!)])
    }
    for s in ["change", "new"] {
      let v = eval(try doc([(["launcher", "status"], s)]))
      #expect(v.outdatedReasons == [.launcher(HooksLauncherStatus(rawValue: s)!)] && v.badge, "\(s)")
    }
    // Wynik `outdated` z CLI: zawsze `.reported` (nawet bez szczegółów w files).
    let reported = eval(try doc([(["result"], "outdated"), (["exitCode"], 1)]))
    #expect(reported.state == .outdated && reported.outdatedReasons == [.reported])
  }

  @Test func nodeOkAlboShimOkFalszToBlad() throws {
    let n = eval(try doc([(["launcher", "nodeOk"], false)]))
    #expect(n.state == .failed && n.failure == .launcher(nodeOk: false, shimOk: true) && !n.badge && n.expect == nil)
    let s = eval(try doc([(["launcher", "shimOk"], false)]))
    #expect(s.state == .failed && s.failure == .launcher(nodeOk: true, shimOk: false))
    #expect(s.failure?.updateApp == false)
    // Pierwszeństwo błędu przed różnicą: zapis nie naprawi launchera bez działającego node/shima.
    let both = eval(try doc([(["launcher", "shimOk"], false), (["files", "0", "status"], "change")]))
    #expect(both.state == .failed)
    // Przy `outdated` decyduje CLI (sprawdza zmiany przed launcherem).
    let out = eval(try doc([(["result"], "outdated"), (["exitCode"], 1), (["launcher", "shimOk"], false)]))
    #expect(out.state == .outdated)
  }

  // MARK: brak / pominięte (K0-16: świadomy wybór ≠ awaria)

  @Test func hooksSkippedRozrozniaBrakOdPominietych() throws {
    let notInstalled = try doc([(["result"], "not-installed"), (["exitCode"], 1)])
    #expect(eval(notInstalled).state == .missing)
    #expect(eval(notInstalled, skipped: true).state == .skipped)
    #expect(!eval(notInstalled).badge && !eval(notInstalled, skipped: true).badge)
    // `hooks.skipped` dotyczy tylko braku hooków: zainstalowane aktualne/nieaktualne/uszkodzone — bez zmian.
    #expect(eval(try doc(), skipped: true).state == .current)
    let outdated = try doc([(["result"], "outdated"), (["exitCode"], 1)])
    #expect(eval(outdated, skipped: true).state == .outdated && eval(outdated, skipped: true).badge)
    let broken = try doc([(["result"], "broken"), (["exitCode"], 1), (["launcher"], nil), (["expect"], nil)])
    #expect(eval(broken, skipped: true).state == .failed)
  }

  // MARK: błąd

  @Test func brokenIDokumentyBledu() throws {
    let broken = eval(try doc([(["result"], "broken"), (["exitCode"], 1), (["launcher"], nil), (["expect"], nil)]))
    #expect(broken.failure == .broken(nil) && broken.state == .failed)
    // `status` zakończony odmową przed planem (node aplikacji nie istnieje) i błędem użycia.
    let refusal = ["kind": "refusal", "code": "node-missing", "message": "node nie istnieje", "path": "/x", "hint": NSNull()] as [String: Any]
    let refused = eval(try doc([(["result"], "refused"), (["exitCode"], 2), (["launcher"], nil), (["expect"], nil),
                                (["error"], refusal)]))
    #expect(refused.state == .failed && refused.failure?.errorInfo?.code == "node-missing")
    guard case .refused = refused.failure else { Issue.record("oczekiwane .refused"); return }
    let usage = eval(try doc([(["result"], "error"), (["exitCode"], 2), (["error"], ["kind": "usage", "code": "usage"])]))
    #expect(usage.failure == .refused(DaemonCLIErrorInfo(kind: "usage", code: "usage")))
    #expect(!broken.badge && !refused.badge && !usage.badge)
  }

  @Test func sprzecznyDokumentToBladKontraktu() throws {
    let cases: [([([String], Any?)], String)] = [
      ([(["command"], "install")], "command"),
      ([(["command"], nil)], "command"),
      ([(["result"], "preview")], "result"),
      ([(["result"], "installed")], "result"),
      ([(["exitCode"], 1)], "exitCode"),                                   // ok z kodem 1
      ([(["result"], "outdated")], "exitCode"),                            // outdated z kodem 0
      ([(["result"], "refused"), (["exitCode"], 1)], "exitCode"),
      ([(["launcher"], nil)], "launcher"),
      ([(["result"], "outdated"), (["exitCode"], 1), (["launcher"], nil)], "launcher"),
    ]
    for (changes, field) in cases {
      let v = eval(try doc(changes))
      #expect(v.state == .failed && v.failure == .contract(field) && v.failure?.updateApp == true && v.expect == nil,
              "\(changes.map { $0.0.joined(separator: ".") }) → \(field)")
    }
    var d = try doc()
    d.schema = 2                                                            // dekoder by nie przepuścił; polityka też nie
    #expect(eval(d).failure == .contract("schema"))
  }

  @Test func bladWywolaniaCLI() {
    let cases: [(DaemonCLIFailure, Bool)] = [
      (.decode(.schema(2), exit: 0), true), (.decode(.notJSON, exit: 1), true), (.exitMismatch(json: 0, process: 1), true),
      (.timeout, false), (.tooBig, false), (.signal(9), false), (.noExit, false), (.launchFailed("NSPOSIXErrorDomain#2"), false),
    ]
    for (f, update) in cases {
      let v = HooksStatusPolicy.evaluate(.failure(f), skipped: false, ownNode: fixtureNode)
      #expect(v == HooksVerdict(state: .failed, failure: .cli(f)))
      #expect(v.failure?.updateApp == update && !v.badge && v.result == nil)
    }
    // Sukces wywołania idzie tą samą drogą co dokument.
    let d = try? doc()
    #expect(HooksStatusPolicy.evaluate(.success(d!), skipped: false, ownNode: fixtureNode) == eval(d!))
  }

  // MARK: expect (K0-15a) i ostrzeżenia

  @Test func expectZPolaExpectNieZBeforeSha256() throws {
    let base = eval(try doc([(["result"], "outdated"), (["exitCode"], 1)]))
    #expect(base.expect == "eb90a2550112c82574011a9cd7ae484ec16ad833c551ecb4459aa1d5d37d2bdc")
    let otherBefore = eval(try doc([(["result"], "outdated"), (["exitCode"], 1),
                                    (["files", "0", "before", "sha256"], String(repeating: "a", count: 64))]))
    #expect(otherBefore.expect == base.expect)                            // before.sha256 nie wpływa
    let otherExpect = eval(try doc([(["result"], "outdated"), (["exitCode"], 1),
                                    (["expect"], String(repeating: "b", count: 64))]))
    #expect(otherExpect.expect == String(repeating: "b", count: 64))
    #expect(eval(try doc([(["result"], "outdated"), (["exitCode"], 1), (["expect"], nil)])).expect == nil)
  }

  @Test func ostrzezeniaNieZmieniajaStanu() throws {
    let w: [[String: Any]] = [["code": "shim-silent", "message": "SessionStart z shima nie dociera"],
                              ["code": "claude-too-old", "message": "zaktualizuj"], ["code": "nowy-kod"]]
    let v = eval(try doc([(["warnings"], w)]))
    #expect(v.state == .current && !v.badge)
    #expect(v.warnings.map(\.code) == ["shim-silent", "claude-too-old", "nowy-kod"])
  }

  // MARK: nazwy, kropka, log

  @Test func nazwyStanowIKropkaTylkoPrzyNieaktualnych() {
    #expect(HooksState.allCases.map(\.label) == ["aktualne", "nieaktualne", "brak", "pominięte", "błąd"])
    for s in HooksState.allCases { #expect(HooksVerdict(state: s).badge == (s == .outdated)) }
  }

  @Test func logBezSciezekISummary() throws {
    var o = try jsonDict(statusOKJSON)
    o["result"] = "outdated"; o["exitCode"] = 1; o["summary"] = "Hooki TAJNE nieaktualne"
    setNested(&o, ["files", "0", "status"], "change")
    o["warnings"] = [["code": "claude-config-dir", "message": "CLAUDE_CONFIG_DIR=/Users/jan/.claude-praca"]]
    let v = eval(try HooksDocument.decode(serialized(o)), node: "/Applications/moduleONE.app/Contents/Helpers/node")
    let line = v.logDescription
    #expect(line.hasPrefix("nieaktualne result=outdated"))
    #expect(line.contains("powody=reported,file-claude-change,other-node") && line.contains("ostrzeżenia=claude-config-dir"))
    for bad in ["/HOME", "/Users/", "/Applications", "TAJNE", "settings.json"] { #expect(!line.contains(bad), "\(bad)") }
    let broken = eval(try doc([(["result"], "broken"), (["exitCode"], 1), (["launcher"], nil),
                               (["error"], ["kind": "refusal", "code": "duplicate-set", "message": "wpisy TAJNE w /HOME/x"])]))
    #expect(broken.logDescription == "błąd result=broken błąd=broken(duplicate-set)")
  }
}
