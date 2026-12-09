// DaemonCLITests (D3 v2 §4.2, §4.8; D5 v2 §2.1, §3.2, §8.3; K0-01, K0-15, K0-15e; WP2-06): argv `dockd hooks …`
// i `dockd config …`, ten sam node/dockd/env/cwd co nadzorca, limity 15 s i 4 MiB, `exitCode` z JSON ↔ kod procesu,
// klasy błędów. Atrapa wykonawcy (bez procesów) i atrapa „node” = skrypt `/bin/sh` w katalogu testu (prawdziwy
// `BoundedProcess`); nigdy prawdziwy `node`, `dockd` ani `claude`. Katalogi testu w `NSTemporaryDirectory()`.
import Foundation
import Testing
@testable import MOCore

/// Wykonawca bez procesów: zapisuje wywołania, oddaje przygotowany wynik.
final class FakeCLIRunner: DaemonCLIRunner, @unchecked Sendable {
  struct Call: Equatable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var cwd: String
    var timeoutMs: Int
    var maxBytes: Int
  }

  private let lock = NSLock()
  private var _calls: [Call] = []
  private let reply: BoundedResult

  init(_ reply: BoundedResult = BoundedResult(exit: .code(0), stdout: Data(statusOKJSON.utf8))) { self.reply = reply }

  var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }

  func run(executable: String, arguments: [String], environment: [String: String], cwd: String,
           timeoutMs: Int, maxBytes: Int) -> BoundedResult {
    lock.lock()
    _calls.append(Call(executable: executable, arguments: arguments, environment: environment, cwd: cwd,
                       timeoutMs: timeoutMs, maxBytes: maxBytes))
    lock.unlock()
    return reply
  }
}

private let node = "/Applications/moduleONE.app/Contents/Helpers/node"
private let dockd = "/Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs"
private let sha = "ae1c50d0d40750cc4c01caa2f889fff40bc1df9b4e9c48ce29f544e82f9f1826"
private let env = ["HOME": "/Users/t", "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8", "MC_DOCK_SUPERVISOR": "stdin"]

private func cli(_ runner: FakeCLIRunner = FakeCLIRunner()) -> DaemonCLI {
  DaemonCLI(location: DaemonLocation(node: node, dockd: dockd), environment: env, cwd: "/Users/t", runner: runner)
}

private func reply(_ text: String, exit: ProcessExit? = .code(0)) -> FakeCLIRunner {
  FakeCLIRunner(BoundedResult(exit: exit, stdout: Data(text.utf8)))
}

/// Dokument `statusOKJSON` z podmienionymi polami najwyższego poziomu.
private func statusText(_ changes: [String: Any?]) throws -> String {
  var o = try jsonDict(statusOKJSON)
  for (k, v) in changes { if let v { o[k] = v } else { o[k] = NSNull() } }
  return String(decoding: try serialized(o), as: UTF8.self)
}

private func failure<D>(_ r: Result<DaemonCLIOutput<D>, DaemonCLIFailure>) -> DaemonCLIFailure? {
  if case let .failure(f) = r { return f }
  return nil
}

// Szeregowo: testy z prawdziwymi procesami nie biegną naraz (mniej współbieżnych `fork` obok obcych testów z progami
// czasu, np. `DaemonProcessTests`, `OsaExecutorTests`, `LoginShellParseTests`).
@Suite(.serialized) struct DaemonCLITests {
  // MARK: ten sam demon co nadzorca

  @Test func limityIUruchomienieJakNadzorca() throws {
    #expect(DaemonCLI.timeoutMs == 15_000)
    #expect(DaemonCLI.maxBytes == 4 * 1024 * 1024)
    let home = "/private/tmp/mo-wp206-home"
    let sup = try DaemonSupervisor(
      location: .bundle("/Applications/moduleONE.app"),
      loginEnv: ["HOME": home, "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LANG": "pl_PL.UTF-8",
                 "NODE_OPTIONS": "--require /tmp/zle.js", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib", "SECRET": "nie"],
      extraEnv: ["HOME": home, "MC_DOCK_DIR": home + "/dock", "MC_DOCK_PORT": "48111", "MC_DOCK_NOTIFY": "0"],
      launcher: FoundationProcessLauncher(), health: URLSessionHealthClient(), inspector: SystemProcessInspector(),
      clock: DispatchSupervisorClock(label: "test.daemoncli"), timing: .standard, log: { _ in })
    let c = DaemonCLI(supervisor: sup)
    #expect(c.location == sup.location)
    #expect(c.location.node == node && c.location.dockd == dockd)
    #expect(c.environment == sup.environment)
    #expect(c.cwd == sup.cwd && c.cwd == home)
    #expect(c.environment["MC_DOCK_DIR"] == home + "/dock" && c.environment["MC_DOCK_PORT"] == "48111")
    #expect(c.environment["NODE_OPTIONS"] == nil && c.environment["DYLD_INSERT_LIBRARIES"] == nil && c.environment["SECRET"] == nil)
    #expect(c.timeoutMs == DaemonCLI.timeoutMs && c.maxBytes == DaemonCLI.maxBytes)
    #expect(c.runner is BoundedProcessRunner)
  }

  @Test func wykonawcaDostajeNodeDockdEnvCwdILimity() {
    let r = FakeCLIRunner()
    _ = cli(r).hooks(.status(codex: false))
    #expect(r.calls == [FakeCLIRunner.Call(executable: node, arguments: [dockd, "hooks", "status", "--json", "--node", node],
                                           environment: env, cwd: "/Users/t", timeoutMs: 15_000, maxBytes: 4 * 1024 * 1024)])
  }

  // MARK: argv (K0-15, D5 v2 §2.1)

  @Test func argvHooks() throws {
    let c = cli()
    #expect(try c.arguments(HooksCall.status(codex: false)) == ["hooks", "status", "--json", "--node", node])
    #expect(try c.arguments(HooksCall.status(codex: true)) == ["hooks", "status", "--json", "--node", node, "--codex"])
    #expect(try c.arguments(HooksCall.install(dryRun: true, expect: nil, codex: false))
            == ["hooks", "install", "--json", "--dry-run", "--node", node])
    #expect(try c.arguments(HooksCall.install(dryRun: false, expect: sha, codex: true))
            == ["hooks", "install", "--json", "--expect", sha, "--node", node, "--codex"])
    #expect(try c.arguments(HooksCall.uninstall(dryRun: true, expect: nil)) == ["hooks", "uninstall", "--json", "--dry-run"])
    #expect(try c.arguments(HooksCall.uninstall(dryRun: false, expect: sha)) == ["hooks", "uninstall", "--json", "--expect", sha])
    // install i status zawsze z --node = własny node (K0-01); uninstall bez --node (D5 v2 §2.1).
    for call in [HooksCall.status(codex: false), .install(dryRun: true, expect: nil, codex: false),
                 .install(dryRun: false, expect: sha, codex: false)] {
      let a = try c.arguments(call)
      #expect(a.firstIndex(of: "--node").map { a[$0 + 1] } == node)
    }
    #expect(!(try c.arguments(HooksCall.uninstall(dryRun: false, expect: nil))).contains("--node"))
  }

  @Test func argvHintZDokumentu() throws {
    let c = cli()
    let hint = DaemonJSONTests.duplicateHint
    #expect(try c.arguments(HooksCall.hint(hint, dryRun: true, expect: nil)) == hint + ["--json", "--dry-run"])
    #expect(try c.arguments(HooksCall.hint(hint, dryRun: false, expect: sha)) == hint + ["--json", "--expect", sha])
    #expect(try c.arguments(HooksCall.hint(["hooks", "install", "--codex"], dryRun: true, expect: nil))
            == ["hooks", "install", "--codex", "--json", "--dry-run", "--node", node])
    let zle: [[String]] = [
      [], ["hooks"], ["config", "set", "bins.claude=/x"], ["hooks", "status"], ["dockd", "hooks", "uninstall"],
      ["config", "uninstall"], ["install", "install"], ["--hooks", "uninstall", "--only", "claude"],
      ["hooks", "uninstall", "--json"], ["hooks", "uninstall", "--dry-run"], ["hooks", "uninstall", "--expect", sha],
      ["hooks", "uninstall", "--expect=\(sha)"], ["hooks", "uninstall", ""], ["hooks", "uninstall", "a\u{0}b"],
      ["hooks", "uninstall"] + Array(repeating: "--only", count: 15), ["hooks", "uninstall", String(repeating: "x", count: 4097)],
    ]
    for h in zle {
      let r = FakeCLIRunner()
      #expect(throws: DaemonCLIFailure.badInput("hint")) { try cli(r).arguments(HooksCall.hint(h, dryRun: true, expect: nil)) }
      #expect(failure(cli(r).hooks(.hint(h, dryRun: true, expect: nil))) == .badInput("hint"))
      #expect(r.calls.isEmpty, "\(h): nic nie uruchomiono")
    }
  }

  @Test func zlyExpectNiczegoNieUruchamia() {
    for e in ["abc", String(repeating: "A", count: 64), String(repeating: "g", count: 64), sha + "0", " " + sha.dropFirst()] {
      let r = FakeCLIRunner()
      #expect(failure(cli(r).hooks(.install(dryRun: false, expect: e, codex: false))) == .badInput("expect"))
      #expect(failure(cli(r).hooks(.uninstall(dryRun: false, expect: e))) == .badInput("expect"))
      #expect(r.calls.isEmpty)
    }
  }

  @Test func argvConfig() throws {
    let c = cli()
    #expect(try c.arguments(ConfigCall.get) == ["config", "get", "--json"])
    #expect(try c.arguments(ConfigCall.set([ConfigAssignment("owner.name", "Jan Kowalski"), ConfigAssignment("routines.enabled", "true")]))
            == ["config", "set", "owner.name=Jan Kowalski", "routines.enabled=true", "--json"])
    #expect(try c.arguments(ConfigCall.set([ConfigAssignment("owner.name", "")])) == ["config", "set", "owner.name=", "--json"])
    #expect(try c.arguments(ConfigCall.set([ConfigAssignment("bins.claude", "/Users/t/.nvm/versions/node/v22/bin/claude")]))
            == ["config", "set", "bins.claude=/Users/t/.nvm/versions/node/v22/bin/claude", "--json"])
    #expect(throws: DaemonCLIFailure.badInput("config-set-empty")) { try c.arguments(ConfigCall.set([])) }
    for (k, v) in [("", "x"), ("--json", "x"), ("a=b", "c"), ("owner name", "x"), ("owner.name", "a\u{0}b"),
                   (String(repeating: "k", count: 65), "x")] {
      #expect(throws: DaemonCLIFailure.badInput("config-key")) { try c.arguments(ConfigCall.set([ConfigAssignment(k, v)])) }
    }
  }

  // MARK: wynik ↔ kod procesu (D5 v2 §3.2)

  @Test func sukcesZKodemProcesuRownymExitCode() throws {
    let ok = try #require(try? cli().hooks(.status(codex: false)).get())
    #expect(ok.exitCode == 0 && ok.document.result == .ok && ok.document.exitCode == 0)
    // `status` z wynikiem ≠ ok kończy się kodem 1 — to nadal dokument, nie błąd wywołania.
    let outdated = try statusText(["result": "outdated", "exitCode": 1])
    let o = try #require(try? cli(reply(outdated, exit: .code(1))).hooks(.status(codex: false)).get())
    #expect(o.exitCode == 1 && o.document.result == .outdated)
    // Odmowa install (exit 2) i zły JSON w pliku (exit 3) też są dokumentami.
    let refused = try statusText(["command": "install", "result": "refused", "exitCode": 2, "launcher": nil, "expect": nil])
    #expect(try cli(reply(refused, exit: .code(2))).hooks(.install(dryRun: true, expect: nil, codex: false)).get().exitCode == 2)
    // Błąd użycia z `command: null` (D5 v2 §2.2: exit 2, `result: error`).
    let usage = try statusText(["command": nil, "result": "error", "exitCode": 2])
    #expect(try cli(reply(usage, exit: .code(2))).hooks(.status(codex: false)).get().document.command == nil)
  }

  @Test func exitCodeZJSONRoznyOdKoduProcesuToBladKontraktu() throws {
    let f = failure(cli(reply(statusOKJSON, exit: .code(1))).hooks(.status(codex: false)))
    #expect(f == .exitMismatch(json: 0, process: 1))
    #expect(f?.isContract == true)
    let outdated = try statusText(["result": "outdated", "exitCode": 1])
    #expect(failure(cli(reply(outdated, exit: .code(0))).hooks(.status(codex: false))) == .exitMismatch(json: 1, process: 0))
  }

  @Test func klasyBledowUruchomienia() {
    let cases: [(BoundedResult, DaemonCLIFailure)] = [
      (BoundedResult(error: "NSCocoaErrorDomain#4"), .launchFailed("NSCocoaErrorDomain#4")),
      (BoundedResult(exit: .signal(9), stdout: Data(statusOKJSON.utf8), timedOut: true), .timeout),
      (BoundedResult(exit: .signal(9), stdout: Data(statusOKJSON.utf8), truncated: true), .tooBig),
      (BoundedResult(exit: .signal(6), stdout: Data(statusOKJSON.utf8)), .signal(6)),
      (BoundedResult(exit: nil, stdout: Data(statusOKJSON.utf8)), .noExit),
      (BoundedResult(exit: .code(1), stdout: Data("BŁĄD: nieoczekiwany błąd\n".utf8)), .decode(.notJSON, exit: 1)),
      (BoundedResult(exit: .code(0), stdout: Data()), .decode(.notJSON, exit: 0)),
    ]
    for (r, want) in cases {
      let f = failure(cli(FakeCLIRunner(r)).hooks(.status(codex: false)))
      #expect(f == want)
      #expect(f?.isContract == (want == .decode(.notJSON, exit: 1) || want == .decode(.notJSON, exit: 0)))
    }
  }

  @Test func dokumentInnejPodkomendyLubWersjiToBladKontraktu() throws {
    let install = try statusText(["command": "install", "result": "preview"])
    #expect(failure(cli(reply(install)).hooks(.status(codex: false))) == .decode(.badValue("command"), exit: 0))
    let noCommand = try statusText(["command": nil])
    #expect(failure(cli(reply(noCommand)).hooks(.status(codex: false))) == .decode(.missing("command"), exit: 0))
    let v2 = try statusText(["schema": 2])
    let f = failure(cli(reply(v2)).hooks(.status(codex: false)))
    #expect(f == .decode(.schema(2), exit: 0) && f?.isContract == true)
    // `config` z dokumentem `hooks` — zły `command`.
    #expect(failure(cli(reply(statusOKJSON)).config(.get)) == .decode(.badValue("command"), exit: 0))
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func configGetZPlikuWzorcowegoPrzezCLI() throws {
    let r = FakeCLIRunner(BoundedResult(exit: .code(0), stdout: try fixtureData("config-get")))
    let out = try cli(r).config(.get).get()
    #expect(out.document.config?.ownerName == "Tadeusz" && out.exitCode == 0)
    #expect(r.calls.first?.arguments == [dockd, "config", "get", "--json"])
  }

  @Test func logNieNiesieTresciWyjscia() {
    let secret = "TAJNE /Users/jan/.claude/settings.json"
    let fs: [DaemonCLIFailure] = [
      failure(cli(reply(secret, exit: .code(1))).hooks(.status(codex: false)))!,
      .launchFailed("NSPOSIXErrorDomain#2"), .timeout, .tooBig, .signal(9), .noExit,
      .exitMismatch(json: 0, process: 1), .badInput("hint"), .decode(.badValue("files[0].status"), exit: 1),
    ]
    for f in fs { #expect(!f.logDescription.contains("TAJNE") && !f.logDescription.contains("/Users/")) }
    #expect(fs.filter(\.isContract).count == 3)
  }

  // MARK: prawdziwe procesy (atrapa „node” = skrypt /bin/sh)

  /// Atrapa node: zapisuje argv, cwd i env do katalogu testu, wypisuje dokument z pliku i kończy się kodem.
  private func fakeNode(_ dir: URL, doc: String, exit code: Int32 = 0, extra: String = "") throws -> String {
    let docPath = dir.appendingPathComponent("doc.json").path
    try doc.write(toFile: docPath, atomically: true, encoding: .utf8)
    let d = dir.path
    return try writeScript(dir, "node", """
      for a in "$@"; do printf '%s\\n' "$a"; done > '\(d)/argv.txt'
      /bin/pwd -P > '\(d)/cwd.txt'
      /usr/bin/env > '\(d)/env.txt'
      \(extra)
      /bin/cat '\(docPath)'
      exit \(code)
      """)
  }

  @Test func prawdziwyProcesArgvEnvCwd() throws {
    let dir = try makeTempDir("wp206-cli")
    defer { try? FileManager.default.removeItem(at: dir) }
    let script = try fakeNode(dir, doc: statusOKJSON + "\n")
    let e = ["HOME": dir.path, "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8", "MC_DOCK_DIR": dir.path,
             "MC_DOCK_SUPERVISOR": "stdin", "CLAUDE_CONFIG_DIR": "/Users/t/.claude-inny"]
    let c = DaemonCLI(location: DaemonLocation(node: script, dockd: "/opt/mo/dockd.cjs"), environment: e, cwd: dir.path)
    let out = try c.hooks(.status(codex: true)).get()
    #expect(out.exitCode == 0 && out.document.result == .ok)
    let argv = try String(contentsOf: dir.appendingPathComponent("argv.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(argv == ["/opt/mo/dockd.cjs", "hooks", "status", "--json", "--node", script, "--codex"])
    let cwd = try String(contentsOf: dir.appendingPathComponent("cwd.txt"), encoding: .utf8).trimmingCharacters(in: .newlines)
    // `pwd -P` = ścieżka fizyczna; `URL.resolvingSymlinksInPath` zdejmuje `/private`, więc porównanie z realpath(3).
    let real = try #require(realpath(dir.path, nil))
    defer { free(real) }
    #expect(cwd == String(cString: real))
    // Env dziecka = dokładnie podany (powłoka dokłada tylko własne zmienne), nic z procesu testów.
    var child: [String: String] = [:]
    for line in try String(contentsOf: dir.appendingPathComponent("env.txt"), encoding: .utf8).split(separator: "\n") {
      guard let eq = line.firstIndex(of: "=") else { continue }
      child[String(line[..<eq])] = String(line[line.index(after: eq)...])
    }
    for k in ["PWD", "SHLVL", "_", "OLDPWD", "__CF_USER_TEXT_ENCODING"] { child.removeValue(forKey: k) }
    #expect(child == e)
  }

  @Test func prawdziwyProcesKodyWyjsciaISygnaly() throws {
    let dir = try makeTempDir("wp206-exit")
    defer { try? FileManager.default.removeItem(at: dir) }
    let loc = { (s: String) in DaemonLocation(node: s, dockd: "/opt/mo/dockd.cjs") }
    let e = ["HOME": dir.path, "PATH": "/usr/bin:/bin"]
    // outdated → kod 1 = dokument.
    let outdated = try statusText(["result": "outdated", "exitCode": 1])
    var c = DaemonCLI(location: loc(try fakeNode(dir, doc: outdated, exit: 1)), environment: e, cwd: dir.path)
    #expect(try c.hooks(.status(codex: false)).get().exitCode == 1)
    // JSON mówi 0, proces 3 → błąd kontraktu.
    c = DaemonCLI(location: loc(try fakeNode(dir, doc: statusOKJSON, exit: 3)), environment: e, cwd: dir.path)
    #expect(failure(c.hooks(.status(codex: false))) == .exitMismatch(json: 0, process: 3))
    // Sygnał.
    c = DaemonCLI(location: loc(try fakeNode(dir, doc: statusOKJSON, extra: "kill -9 $$")), environment: e, cwd: dir.path)
    #expect(failure(c.hooks(.status(codex: false))) == .signal(9))
    // Brak pliku node (np. bundel bez Contents/Helpers/node).
    c = DaemonCLI(location: loc(dir.appendingPathComponent("brak-node").path), environment: e, cwd: dir.path)
    guard case .launchFailed = failure(c.hooks(.status(codex: false))) else { Issue.record("oczekiwane launchFailed"); return }
  }

  @Test func prawdziwyProcesLimitCzasuIRozmiaru() throws {
    let dir = try makeTempDir("wp206-limit")
    defer { try? FileManager.default.removeItem(at: dir) }
    let e = ["HOME": dir.path, "PATH": "/usr/bin:/bin"]
    let sleeper = try writeScript(dir, "sleeper", "exec /bin/sleep 30\n")
    let t0 = Date()
    let slow = DaemonCLI(location: DaemonLocation(node: sleeper, dockd: "/opt/mo/dockd.cjs"), environment: e, cwd: dir.path,
                         timeoutMs: 300)
    #expect(failure(slow.hooks(.status(codex: false))) == .timeout)
    // Nie czeka na atrapę (30 s). Próg luźny jak w K0-40c: pod obciążeniem sam start `/bin/sh` trwa sekundy.
    #expect(Date().timeIntervalSince(t0) < 20)
    // 2000 B na stdout, potem wiszenie: wynik po przekroczeniu limitu, bez czekania na koniec procesu i bez `yes`.
    let chatty = try writeScript(dir, "chatty", "/usr/bin/head -c 2000 /dev/zero\nexec /bin/sleep 30\n")
    let big = DaemonCLI(location: DaemonLocation(node: chatty, dockd: "/opt/mo/dockd.cjs"), environment: e, cwd: dir.path,
                        maxBytes: 1000)
    #expect(failure(big.hooks(.status(codex: false))) == .tooBig)
  }
}
