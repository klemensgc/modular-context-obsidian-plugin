// Wywołania silnika z aplikacji i ich otoczenie (WP-ENABLER §2.3, §2.6, §5.2, §6, §7, §8 zagrożenie 5): zamknięta
// lista argv (bez `run`, bez powłoki), walidacja `config set` i ścieżki vaulta, lokalizacja silnika bez `PATH`,
// zmienne środowiska (nigdy `MO_SETUP_ASSUME_TTY`), plik `.command` dla wrogich ścieżek (sprawdzony przez
// `bash -n` i przez wypisanie argv w bash — nic poza `printf` nie biegnie), czytnik pliku zdarzeń od przesunięcia,
// rejestr „What was installed”, sonda pełnego dostępu do dysku i budowniczy vaulta (plan, decyzje, ciała spawn).
import Foundation
@testable import MOCore
import Testing

private let reguła = SetupFolderRule(home: "/Users/jan", resolve: { $0 })

@Suite struct SetupInvocationTests {
  @Test func argvZamknietejListy() throws {
    #expect(try SetupInvocation.check(.all, only: []).arguments() == ["check", "--json", "--phase", "all"])
    #expect(try SetupInvocation.check(.bootstrap, only: [.mac, .clt, .brew, .mac]).arguments()
            == ["check", "--json", "--phase", "bootstrap", "--only", "mac,clt,brew"])
    #expect(try SetupInvocation.plan(.app).arguments() == ["plan", "--json", "--phase", "app"])
    #expect(try SetupInvocation.fix([.brewPath], dryRun: true).arguments() == ["fix", "brew-path", "--json", "--dry-run"])
    #expect(try SetupInvocation.fix([.claudeLogin], dryRun: false).arguments() == ["fix", "claude-login", "--json"])
    #expect(try SetupInvocation.undo(.packages, dryRun: true).arguments() == ["undo", "packages", "--json", "--dry-run"])
    #expect(try SetupInvocation.ledger.arguments() == ["ledger", "--json"])
    #expect(try SetupInvocation.consentCatalog.arguments() == ["consent", "catalog", "--json"])
    #expect(try SetupInvocation.consentList.arguments() == ["consent", "list", "--json"])
    #expect(try SetupInvocation.consentSet(.gmail, on: false, paths: [], source: .app).arguments()
            == ["consent", "set", "d.gmail", "off", "--source", "app"])
    #expect(try SetupInvocation.configGet(.vaultPath).arguments() == ["config", "get", "vault.path"])
    #expect(try SetupInvocation.version.arguments() == ["version"])
    #expect(SetupInvocation.fix([.app], dryRun: false).changesSystem)
    #expect(!SetupInvocation.fix([.app], dryRun: true).changesSystem && !SetupInvocation.ledger.changesSystem)
    #expect(SetupInvocation.check(.all, only: []).isJSON && !SetupInvocation.version.isJSON)
  }

  @Test func zleWejscieNicNieUruchamia() throws {
    #expect(throws: SetupInvocationError.noSteps) { try SetupInvocation.fix([], dryRun: false).arguments() }
    #expect(throws: SetupInvocationError.unavailableConsent("d.slack")) {
      try SetupInvocation.consentSet(.slack, on: true, paths: [], source: .app).arguments()
    }
    #expect(throws: SetupInvocationError.foldersNotAllowed) {
      try SetupInvocation.consentSet(.gmail, on: true, paths: ["/Users/jan"], source: .app).arguments()
    }
    #expect(throws: SetupInvocationError.badValue) {
      try SetupInvocation.consentSet(.files, on: true, paths: [], source: .app).arguments()
    }
    #expect(throws: SetupInvocationError.badValue) {
      try SetupInvocation.consentSet(.files, on: true, paths: ["/Users/jan/a\nb"], source: .app).arguments()
    }
    for v in ["", "-x", "relative/path", "/Users/jan/a\tb"] {
      #expect(throws: SetupInvocationError.badValue) { try SetupInvocation.configSet(.vaultPath, value: v).arguments() }
    }
    #expect(throws: SetupInvocationError.badValue) { try SetupInvocation.configSet(.repo, value: "a/b/c").arguments() }
  }

  @Test func configSetPoWalidacji() throws {
    #expect(try SetupInvocation.configSet(.repo, value: "wlasciciel/modularos", rule: reguła).arguments()
            == ["config", "set", "repo", "wlasciciel/modularos"])
    for bad in ["modularos", "-x/y", "a/..", "a/b c", "a/b;rm", "ą/b", "a/b/c", "/b"] {
      #expect(throws: SetupPathError.badRepo, "\(bad)") { try SetupInvocation.configSet(.repo, value: bad, rule: reguła) }
    }
    #expect(try SetupInvocation.configSet(.repoDir, value: "~/modularos", rule: reguła)
            == .configSet(.repoDir, value: "/Users/jan/modularos"))
    #expect(throws: SetupPathError.forbidden("~/Library")) {
      try SetupInvocation.configSet(.repoDir, value: "~/Library/x", rule: reguła)
    }
    #expect(try SetupInvocation.configSet(.vaultPath, value: "~/Vaults/Alex", rule: reguła)
            == .configSet(.vaultPath, value: "/Users/jan/Vaults/Alex"))
  }

  @Test func sciezkaVaulta() throws {
    #expect(try SetupVaultPath.check("~/Vaults/Alex", rule: reguła) == SetupVaultPath(path: "/Users/jan/Vaults/Alex", warnings: []))
    #expect(try SetupVaultPath.check("/Users/jan/Desktop/V", rule: reguła).warnings == [.desktop])
    #expect(try SetupVaultPath.check("/Users/jan/Documents/V", rule: reguła).warnings == [.documents])
    #expect(try SetupVaultPath.check("/Users/jan/Library/Mobile Documents/iCloud~md~obsidian/V", rule: reguła)
            == SetupVaultPath(path: "/Users/jan/Library/Mobile Documents/iCloud~md~obsidian/V", warnings: [.iCloud]))
    let bad: [(String, SetupPathError)] = [
      ("/Users/jan", .isHome), ("/Users/jan/Library/Mobile Documents", .forbidden("~/Library")),
      ("/Users/jan/Library/Application Support/obsidian", .forbidden("~/Library")), ("/tmp/v", .outsideHome),
      ("~/.claude/v", .forbidden("~/.claude")), ("/Users/jan/V\u{0}", .badCharacters), ("V", .notAbsolute),
    ]
    for (p, e) in bad { #expect(throws: e, "\(p)") { try SetupVaultPath.check(p, rule: reguła) } }
    #expect(SetupVaultPath.suggested(home: "/Users/jan", name: "Alex's vault") == "/Users/jan/Vaults/Alex's vault")
    #expect(SetupVaultPath.suggested(home: "/Users/jan", name: "../../etc") == "/Users/jan/Vaults/etc")
    #expect(SetupVaultPath.suggested(home: "/Users/jan", name: "\n") == "/Users/jan/Vaults/My vault")
  }

  @Test func lokalizacjaSilnikaBezPATH() throws {
    let res = URL(fileURLWithPath: "/Applications/moduleONE.app/Contents/Resources")
    // Układ K-1: silnik w Resources/enabler/bin/, nie w samym Resources/.
    let inBundle = "/Applications/moduleONE.app/Contents/Resources/enabler/bin/modularos-setup"
    #expect(SetupEngineLocator.locate(resourcesDirectory: res, developerPath: nil,
                                      isExecutable: { $0 == "/Applications/moduleONE.app/Contents/Resources/modularos-setup" })
            == .failure(.notInBundle))
    #expect(SetupEngineLocator.locate(resourcesDirectory: res, developerPath: nil, isExecutable: { $0 == inBundle })
            == .success(inBundle))
    #expect(SetupEngineLocator.locate(resourcesDirectory: res, developerPath: nil, isExecutable: { _ in false })
            == .failure(.notInBundle))
    #expect(SetupEngineLocator.locate(resourcesDirectory: nil, developerPath: "", isExecutable: { _ in true })
            == .failure(.notInBundle))
    #expect(SetupEngineLocator.locate(resourcesDirectory: res, developerPath: "/dev/enabler/bin/modularos-setup",
                                      isExecutable: { _ in true }) == .success("/dev/enabler/bin/modularos-setup"))
    #expect(SetupEngineLocator.locate(resourcesDirectory: res, developerPath: "modularos-setup", isExecutable: { _ in true })
            == .failure(.badDeveloperPath))
  }

  @Test func srodowiskoZListyDozwolonej() throws {
    let env = SetupEngineLocator.environment(from: ["HOME": "/Users/jan", "MO_SETUP_ASSUME_TTY": "1", "SSH_AUTH_SOCK": "/x",
                                                    "GITHUB_TOKEN": "ghp_x", "MO_SETUP_ROOT": "/private/tmp/r",
                                                    "PATH": "/evil:/usr/bin", "LANG": "pl_PL.UTF-8"])
    #expect(env == ["HOME": "/Users/jan", "MO_SETUP_ROOT": "/private/tmp/r", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                    "LANG": "pl_PL.UTF-8"])
    #expect(!SetupEngineLocator.passedVariables.contains("MO_SETUP_ASSUME_TTY"))
  }
}

// MARK: - Terminal

@Suite struct TerminalHandoffTests {
  @Test func plikCommandZJednaLinia() throws {
    let p = try TerminalHandoff.plan(step: .brew, engine: "/Applications/moduleONE.app/Contents/Resources/modularos-setup",
                                     eventsPath: "/private/var/folders/x/T/mo/brew.ndjson", environment: [:])
    #expect(p.commandFile == "#!/bin/bash\n'/Applications/moduleONE.app/Contents/Resources/modularos-setup' fix brew --events '/private/var/folders/x/T/mo/brew.ndjson'\n")
    #expect(p.commandLine.contains(" fix brew --events "))
    #expect(throws: TerminalHandoffError.notTerminalStep) {
      try TerminalHandoff.plan(step: .packages, engine: "/x", eventsPath: "/y", environment: [:])
    }
    for bad in ["relative", "/a\nb", "/a\rb", "/a\u{0}b", "/a\u{202E}b"] {
      #expect(throws: TerminalHandoffError.badPath, "\(bad)") {
        try TerminalHandoff.plan(step: .clt, engine: bad, eventsPath: "/y", environment: [:])
      }
      #expect(throws: TerminalHandoffError.badPath) { try TerminalHandoff.plan(step: .clt, engine: "/x", eventsPath: bad, environment: [:]) }
    }
  }

  /// Wrogie ścieżki: bash czyta linię `.command` jako dokładnie te argumenty (podmieniamy silnik na `printf`).
  @Test func wrogieSciezkiToJedenArgument() throws {
    let dir = setupTempDir("cmd")
    defer { removeTempDir(dir) }
    let hostile = #"/Users/jan/Aplikacje 'dev' "x" $(touch PWNED) `id` ; echo \ & | > * ~ ! zażółć/modularos-setup"#
    let events = #"/private/tmp/ev 'a' $HOME "b"/x.ndjson"#
    let p = try TerminalHandoff.plan(step: .ghLogin, engine: hostile, eventsPath: events, environment: [:])
    let file = dir.appendingPathComponent("krok.command")
    try Data(p.commandFile.utf8).write(to: file)
    // Składnia poprawna.
    let syntax = try runBash(["-n", file.path], cwd: dir.path)
    #expect(syntax.code == 0)
    // Ta sama linia z `printf` zamiast silnika: argumenty 1:1, nic nie wykonane.
    let echo = p.commandLine.replacingOccurrences(of: TerminalHandoff.quote(hostile), with: "printf '%s\\n' " + TerminalHandoff.quote(hostile))
    let r = try runBash(["-c", echo], cwd: dir.path)
    #expect(r.code == 0)
    #expect(r.out == [hostile, "fix", "gh-login", "--events", events].joined(separator: "\n") + "\n")
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("PWNED").path))
  }

  @Test func czytnikZdarzenOdPrzesuniecia() throws {
    var r = TerminalEventsReader()
    let all = Data(SetupGolden.a3FixClaudeLoginNoTTY.utf8)
    let cut = 150                                                    // w połowie drugiego wiersza
    let first = r.consume(all.prefix(cut))
    #expect(first.count == 1)
    let firstLen = SetupGolden.a3FixClaudeLoginNoTTY.split(separator: "\n")[0].utf8.count + 1
    #expect(r.offset == UInt64(firstLen))
    let rest = r.consume(all.suffix(from: Int(r.offset)))
    #expect(rest.count == 5)
    #expect(r.offset == UInt64(all.count))
    #expect(r.consume(Data()).isEmpty)
  }

  @Test func czytnikZPlikuIZaDlugiWiersz() throws {
    let dir = setupTempDir("ev")
    defer { removeTempDir(dir) }
    let f = dir.appendingPathComponent("brew.ndjson")
    var r = TerminalEventsReader()
    #expect(r.read(path: f.path).isEmpty)                            // brak pliku = nic nowego
    try Data(SetupGolden.a2FixBrewPathDry.utf8).write(to: f)
    #expect(r.read(path: f.path).count == 5)
    let h = try FileHandle(forWritingTo: f)
    try h.seekToEnd()
    try h.write(contentsOf: Data(repeating: 0x7B, count: 70_000) + Data("\n".utf8)
                + Data(#"{"v":1,"ev":"end","cmd":"fix","exit":0,"counts":{},"ts":""}"#.utf8) + Data("\nnie json\n".utf8))
    try h.close()
    let more = r.read(path: f.path)
    #expect(more.count == 1)
    #expect(r.overlong == 1 && r.errors == 1)
    if case let .end(e) = more.first { #expect(e.exit == 0) } else { Issue.record("end") }
  }
}

/// `/bin/bash` z argumentami, wyjście i kod (tylko nieszkodliwe polecenia w katalogu testu).
func runBash(_ args: [String], cwd: String) throws -> (code: Int32, out: String) {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/bash")
  p.arguments = args
  p.currentDirectoryURL = URL(fileURLWithPath: cwd)
  p.environment = ["PATH": "/usr/bin:/bin", "HOME": cwd]
  let out = Pipe()
  p.standardOutput = out
  p.standardError = FileHandle.nullDevice
  p.standardInput = FileHandle.nullDevice
  try p.run()
  let d = out.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

// MARK: - rejestr

@Suite struct SetupLedgerTests {
  @Test func wierszeICofniecie() throws {
    let t = SetupTranscript(output: """
    {"v":1,"ev":"start","cmd":"ledger","engine":"1.0.0","dry":false,"ts":"2026-11-15T12:00:00Z"}
    {"v":1,"ev":"ledger","ts":"2026-11-15T12:01:00Z","id":"brew","what":"Installed Homebrew.","undo":"/bin/bash uninstall.sh"}
    {"v":1,"ev":"ledger","ts":"2026-11-15T12:05:00Z","id":"packages","what":"brew install jq uv","undo":"brew uninstall jq uv"}
    {"v":1,"ev":"ledger","ts":"2026-11-15T12:06:00Z","id":"teleport","what":"x","undo":"y"}
    {"v":1,"ev":"ledger","ts":"2026-11-15T12:07:00Z","id":"vault","what":"Registered the vault.","undo":""}
    {"v":1,"ev":"end","cmd":"ledger","exit":0,"counts":{"ok":0,"warn":0,"fail":0,"info":0},"ts":"2026-11-15T12:00:00Z"}

    """)
    let rows = SetupLedger.rows(t)
    #expect(rows.map(\.rawID) == ["vault", "teleport", "packages", "brew"])     // najnowsze na górze
    #expect(rows.map(\.canUndo) == [false, false, true, true])
    #expect(rows[2].undoPreview == .undo(.packages, dryRun: true))
    #expect(rows[2].undoInvocation == .undo(.packages, dryRun: false))
    #expect(try rows[2].undoInvocation?.arguments() == ["undo", "packages", "--json"])
    #expect(rows[1].undoPreview == nil && rows[1].copyText == "y")
    #expect(SetupLedger.undoableSteps(rows) == [.brew, .packages])
    #expect(SetupCopy.neverDeleted == "Your vault and your notes are never deleted by modularOS.")
  }
}

// MARK: - pełny dostęp do dysku

@Suite struct FullDiskAccessProbeTests {
  private func probe(_ wa: FileOpenOutcome, _ tcc: FileOpenOutcome, consents: Set<SetupConsentID> = [.whatsapp])
    -> FullDiskAccessResult {
    var tried: [String] = []
    let r = FullDiskAccessProbe.probe(home: "/Users/jan/", consents: consents) { p in
      tried.append(p)
      return p.hasSuffix("ChatStorage.sqlite") ? wa : tcc
    }
    #expect(tried.allSatisfy { $0.hasPrefix("/Users/jan/Library/") && !$0.contains("//") })
    return r
  }

  @Test func odwzorowanieWynikuProby() throws {
    #expect(probe(.opened, .opened).probe.state == .ok)
    #expect(probe(.opened, .opened).whatsAppPresent == true)
    #expect(probe(.failed(errno: EPERM), .opened).probe.state == .missing)
    #expect(probe(.failed(errno: EACCES), .opened).probe.state == .missing)
    let noWA = probe(.failed(errno: ENOENT), .opened)
    #expect(noWA.probe.state == .ok && noWA.whatsAppPresent == false)
    #expect(probe(.failed(errno: ENOENT), .failed(errno: EPERM)).probe.state == .missing)
    #expect(probe(.failed(errno: ENOENT), .failed(errno: ENOENT)).probe.state == .unknown)
    #expect(probe(.opened, .opened, consents: []).probe.state == .off)          // bez d.whatsapp nic nie otwieramy
  }

  @Test func bezZgodyNicNieJestOtwierane() throws {
    var n = 0
    _ = FullDiskAccessProbe.probe(home: "/Users/jan", consents: [.files, .gmail]) { _ in n += 1; return .opened }
    #expect(n == 0)
  }
}

// MARK: - budowniczy vaulta

private let planJSON = """
{"stages":[
 {"id":"01-interview","agent":"Vault · Interview","consents":[],"prompt":"Read _claude/budowniczy/01-interview.md and follow it exactly.","done":"_claude/budowniczy/stan/01-interview.done"},
 {"id":"02-files","agent":"Vault · Files","consents":["d.files"],"prompt":"Read _claude/budowniczy/02-files.md and follow it exactly.","done":"_claude/budowniczy/stan/02-files.done"},
 {"id":"03-mail","agent":"Vault · Mail & calendar","consents":["d.gmail","d.calendar"],"prompt":"Read _claude/budowniczy/03-mail.md and follow it exactly.","done":"_claude/budowniczy/stan/03-mail.done"},
 {"id":"04-whatsapp","agent":"Vault · WhatsApp","consents":["d.whatsapp"],"prompt":"Read _claude/budowniczy/04-whatsapp.md and follow it exactly.","done":"_claude/budowniczy/stan/04-whatsapp.done"},
 {"id":"05-weave","agent":"Vault · Weave","consents":[],"prompt":"Read _claude/budowniczy/05-weave.md and follow it exactly.","done":"_claude/budowniczy/stan/05-weave.done"}
]}
"""

@Suite struct VaultBuilderPlanTests {
  private func plan() throws -> VaultBuilderPlan { try VaultBuilderPlan.decode(Data(planJSON.utf8)) }

  @Test func planDekodowanyIDecyzje() throws {
    let p = try plan()
    #expect(p.stages.map(\.agent) == ["Vault · Interview", "Vault · Files", "Vault · Mail & calendar", "Vault · WhatsApp",
                                      "Vault · Weave"])
    func ds(_ c: Set<SetupConsentID>, fda: Bool = false, done: Set<String> = []) -> [VaultBuilderDecision] {
      p.decisions(consents: c, fullDiskAccessOK: fda, isDone: { done.contains($0.id) }).map(\.1)
    }
    #expect(ds([]) == [.run, .skipNoConsent, .skipNoConsent, .skipNoConsent, .skipNothingToWeave])
    #expect(ds([.calendar]) == [.run, .skipNoConsent, .run, .skipNoConsent, .run])
    #expect(ds([.whatsapp]) == [.run, .skipNoConsent, .skipNoConsent, .skipNeedsFullDiskAccess, .skipNothingToWeave])
    #expect(ds([.whatsapp], fda: true) == [.run, .skipNoConsent, .skipNoConsent, .run, .run])
    #expect(ds([.files], done: ["01-interview", "02-files"]) == [.alreadyDone, .alreadyDone, .skipNoConsent,
                                                                 .skipNoConsent, .run])
    #expect(p.nextStage(consents: [.files], fullDiskAccessOK: false, isDone: { $0.id == "01-interview" })?.id == "02-files")
    #expect(p.nextStage(consents: [], fullDiskAccessOK: false, isDone: { $0.id == "01-interview" }) == nil)
    // Tablica na wierzchu też jest planem.
    let arr = try JSONSerialization.jsonObject(with: Data(planJSON.utf8)) as! [String: Any]
    let top = try JSONSerialization.data(withJSONObject: arr["stages"]!)
    #expect(try VaultBuilderPlan.decode(top) == p)
  }

  @Test func zlyPlanOdrzucony() throws {
    func stage(_ f: [String: Any]) -> Data {
      var s: [String: Any] = ["id": "x", "agent": "A", "consents": [], "prompt": "Read it.", "done": "_claude/budowniczy/stan/x.done"]
      for (k, v) in f { s[k] = v }
      return try! JSONSerialization.data(withJSONObject: ["stages": [s]])
    }
    #expect(throws: VaultBuilderPlanError.notJSON) { try VaultBuilderPlan.decode(Data("{".utf8)) }
    #expect(throws: VaultBuilderPlanError.noStages) { try VaultBuilderPlan.decode(Data(#"{"stages":[]}"#.utf8)) }
    let bad: [([String: Any], String)] = [
      (["prompt": String(repeating: "a", count: 301)], "prompt"),
      (["prompt": "Read\nthis."], "prompt"),
      (["prompt": "-p evil"], "prompt"),
      (["prompt": "tab\there"], "prompt"),
      (["agent": String(repeating: "a", count: 49)], "agent"),
      (["agent": "-x"], "agent"),
      (["consents": ["t.tools"]], "consents"),
      (["consents": ["d.mind"]], "consents"),
      (["done": "../../etc/passwd"], "done"),
      (["done": "/abs.done"], "done"),
      (["done": "stan/x.done"], "done"),
    ]
    for (f, field) in bad {
      #expect(throws: VaultBuilderPlanError.badStage(index: 0, field: field), "\(f)") { try VaultBuilderPlan.decode(stage(f)) }
    }
    #expect(throws: VaultBuilderPlanError.badStage(index: 0, field: "prompt")) {
      try VaultBuilderPlan.decode(stage(["prompt": 7]))
    }
  }

  @Test func cialoSpawnZgodneZWalidacjaDemona() throws {
    let p = try plan()
    let body = try VaultBuilderPlan.spawnBody(stage: p.stages[1], project: "p_1a2b3c4d")
    #expect(String(decoding: body, as: UTF8.self)
            == #"{"confirm":true,"name":"Vault · Files","project":"p_1a2b3c4d","prompt":"Read _claude/budowniczy/02-files.md and follow it exactly.","provider":"claude","target":"auto"}"#)
    #expect(try VaultBuilderPlan.spawnBody(project: "g_9e8d7c6b", prompt: "  ok  ", name: " n ", target: "obsidian").count > 0)
    let longest = String(repeating: "ż", count: 2000)
    #expect(try VaultBuilderPlan.normalizePrompt(longest) == longest)
    let bad: [(String, String, String, String)] = [   // project, prompt, name, pole błędu
      ("p_1a2b3c4d", String(repeating: "a", count: 2001), "n", "prompt"),
      ("p_1a2b3c4d", String(repeating: "ż", count: 2001), "n", "prompt"),
      ("p_1a2b3c4d", "line one\nline two", "n", "prompt"),
      ("p_1a2b3c4d", "line one\r\nline two", "n", "prompt"),
      ("p_1a2b3c4d", "-dangerously-skip-permissions", "n", "prompt"),
      ("p_1a2b3c4d", "  -x", "n", "prompt"),
      ("p_1a2b3c4d", "   ", "n", "prompt"),
      ("p_1a2b3c4d", "esc \u{1B}[2J", "n", "prompt"),
      ("p_1a2b3c4d", "rtl \u{202E}", "n", "prompt"),
      ("p_1a2b3c4d", "ok", String(repeating: "n", count: 49), "name"),
      ("p_1a2b3c4d", "ok", "-n", "name"),
      ("p_1A2B3C4D", "ok", "n", "project"),
      ("x_1a2b3c4d", "ok", "n", "project"),
      ("p_1a2b3c4", "ok", "n", "project"),
    ]
    for (proj, prompt, name, field) in bad {
      #expect(throws: VaultSpawnError.badField(field), "\(field) \(prompt.prefix(20))") {
        try VaultBuilderPlan.spawnBody(project: proj, prompt: prompt, name: name)
      }
    }
    #expect(throws: VaultSpawnError.badField("target")) {
      try VaultBuilderPlan.spawnBody(project: "p_1a2b3c4d", prompt: "ok", name: "n", target: "anywhere")
    }
    #expect(String(decoding: try VaultBuilderPlan.projectsAddBody(vault: "/Users/jan/Vaults/Alex"), as: UTF8.self)
            == #"{"cwd":"/Users/jan/Vaults/Alex"}"#)
    #expect(String(decoding: try VaultBuilderPlan.interruptBody(rowID: "p:0:7"), as: UTF8.self) == #"{"id":"p:0:7"}"#)
  }

  @Test func znacznikiDone() throws {
    #expect(VaultBuilderMarker.parse("12 3 1\n") == VaultBuilderMarker(created: 12, skipped: 3, pending: 1))
    #expect(VaultBuilderMarker.parse("created=4\tskipped=0\tpending=2") == VaultBuilderMarker(created: 4, skipped: 0, pending: 2))
    #expect(VaultBuilderMarker.parse("5 6") == nil)
    #expect(VaultBuilderMarker.parse("") == nil)
    let p = try plan()
    let m = VaultBuilderPlan.marker(vault: "/Users/jan/Vaults/Alex/", stage: p.stages[0]) { path in
      path == "/Users/jan/Vaults/Alex/_claude/budowniczy/stan/01-interview.done" ? "3 0 0" : nil
    }
    #expect(m == VaultBuilderMarker(created: 3, skipped: 0, pending: 0))
    #expect(VaultBuilderPlan.stopFile == "_claude/budowniczy/stan/STOP")
  }
}

// MARK: - poprawka weryfikatora 3: piaskownica przechodzi do Terminala

extension TerminalHandoffTests {
  /// `.command` niesie zmienne piaskownicy i repo z listy (przedrostek przypisań), pomija resztę i odrzuca wartości
  /// ze znakami sterującymi. Bez tego „Open Terminal” w piaskownicy uruchomiłby prawdziwy krok bez bezpiecznika.
  @Test func zmiennePiaskownicyIdaDoTerminala() throws {
    let raw = ["HOME": "/Users/jan", "PATH": "/evil", "GITHUB_TOKEN": "ghp_x", "MO_SETUP_ASSUME_TTY": "1",
               "MO_SETUP_ROOT": "/private/tmp/r 'x' $(touch PWNED)", "MO_SETUP_HOME": "/private/tmp/r/stan",
               "MO_SETUP_SANDBOX_ONLY": "1", "MO_REPO": "jan/modularos", "MO_REPO_DIR": ""]
    let env = SetupEngineLocator.environment(from: raw)
    let p = try TerminalHandoff.plan(step: .clt, engine: "/x/modularos-setup", eventsPath: "/y/clt.ndjson",
                                     environment: env)
    #expect(p.commandLine == #"MO_SETUP_ROOT='/private/tmp/r '\''x'\'' $(touch PWNED)' MO_SETUP_HOME='/private/tmp/r/stan' "#
      + #"MO_SETUP_SANDBOX_ONLY='1' MO_REPO='jan/modularos' MO_REPO_DIR='' '/x/modularos-setup' fix clt --events '/y/clt.ndjson'"#)
    #expect(p.commandFile == "#!/bin/bash\n" + p.commandLine + "\n")
    // Lista sama filtruje, nawet gdy dostanie surowe środowisko aplikacji.
    let surowe = try TerminalHandoff.plan(step: .clt, engine: "/x/modularos-setup", eventsPath: "/y/clt.ndjson",
                                          environment: raw)
    #expect(surowe.commandLine == p.commandLine)
    for k in [" HOME=", " PATH=", "GITHUB_TOKEN", "ghp_x", "MO_SETUP_ASSUME_TTY", "/Users/jan", "/evil"] {
      #expect(!(" " + p.commandLine).contains(k), "\(k)")
    }
    #expect(Set(TerminalHandoff.passedVariables).isSubset(of: Set(SetupEngineLocator.passedVariables)))
    #expect(!TerminalHandoff.passedVariables.contains("MO_SETUP_ASSUME_TTY"))
    // Bez zmiennych linia jest taka jak dotąd.
    #expect(try TerminalHandoff.plan(step: .clt, engine: "/x", eventsPath: "/y", environment: ["HOME": "/h"]).commandLine
      == "'/x' fix clt --events '/y'")
    for bad in ["/a\nb", "/a\rb", "/a\u{0}b", "/a\u{202E}b", "/a\tb"] {
      #expect(throws: TerminalHandoffError.badEnvironment, "\(bad)") {
        try TerminalHandoff.plan(step: .brew, engine: "/x", eventsPath: "/y", environment: ["MO_SETUP_ROOT": bad])
      }
    }
  }

  /// Wykonanie `.command` przez bash (silnik zastąpiony atrapą w katalogu z `=` i apostrofem w nazwie): atrapa widzi
  /// dokładnie zmienne piaskownicy i argumenty 1:1, nic z wartości się nie wykonuje.
  @Test func plikCommandUruchamiaSilnikWPiaskownicy() throws {
    let dir = setupTempDir("cmd-env")
    defer { removeTempDir(dir) }
    let sub = dir.appendingPathComponent("a=b 'q'")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let engine = sub.appendingPathComponent("modularos-setup")
    let body = """
    #!/bin/bash
    printf '%s\\n' "$@"
    printf 'ROOT=%s\\n' "${MO_SETUP_ROOT-<brak>}"
    printf 'HOME_STANU=%s\\n' "${MO_SETUP_HOME-<brak>}"
    printf 'ONLY=%s\\n' "${MO_SETUP_SANDBOX_ONLY-<brak>}"
    printf 'REPO_DIR=%s\\n' "${MO_REPO_DIR-<brak>}"
    printf 'TTY=%s\\n' "${MO_SETUP_ASSUME_TTY-<brak>}"

    """
    try Data(body.utf8).write(to: engine)
    chmod(engine.path, 0o700)
    let root = dir.path + "/root 'x' $(touch PWNED) `touch PWNED2`"
    let events = dir.path + "/ev \"1\".ndjson"
    let p = try TerminalHandoff.plan(step: .brew, engine: engine.path, eventsPath: events,
                                     environment: ["MO_SETUP_ROOT": root, "MO_SETUP_HOME": dir.path + "/stan",
                                                   "MO_SETUP_SANDBOX_ONLY": "1", "MO_REPO_DIR": "",
                                                   "MO_SETUP_ASSUME_TTY": "1"])
    let file = dir.appendingPathComponent("brew.command")
    try Data(p.commandFile.utf8).write(to: file)
    #expect(try runBash(["-n", file.path], cwd: dir.path).code == 0)
    let r = try runBash([file.path], cwd: dir.path)
    #expect(r.code == 0)
    #expect(r.out == ["fix", "brew", "--events", events, "ROOT=" + root, "HOME_STANU=" + dir.path + "/stan", "ONLY=1",
                      "REPO_DIR=", "TTY=<brak>"].joined(separator: "\n") + "\n")
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("PWNED").path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("PWNED2").path))
  }
}
