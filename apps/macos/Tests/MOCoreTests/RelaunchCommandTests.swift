// Polecenie ponownego uruchomienia (K0-30, D3 v2 §3.1, §14.2; WP2-07): argv `/bin/sh` z pid i ścieżką jako
// argumentami (spacje, cudzysłowy, `$(…)` i średniki w ścieżce nigdy nie trafiają do treści skryptu), a na prawdziwym
// `/bin/sh`: czekanie na wyjście procesu, potem dokładnie jedno uruchomienie z nietkniętą ścieżką; limit czekania
// kończy się kodem 75 bez uruchomienia. Zamiast `/usr/bin/open` atrapa w katalogu tymczasowym (nic się nie otwiera);
// sygnały i procesy wyłącznie własne (uruchomione przez test).
import Foundation
import MOCore
import Testing

/// Ścieżka z każdym znakiem, który powłoka zinterpretowałaby w treści skryptu.
private let trudnaSciezka = #"/Users/jan/Aplikacje testowe/mo "dev" 'x' $(touch PWNED); echo ;/moduleONE.app"#

private final class Tmp {
  let dir: URL
  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-relaunch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: dir) }

  /// Atrapa programu: każdy argument w osobnej linii do `out.txt` (bez interpretacji).
  func fakeProgram(named name: String = "fake-open") throws -> (program: String, out: URL) {
    let out = dir.appendingPathComponent("out.txt")
    let prog = dir.appendingPathComponent(name)
    let body = "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done > '\(out.path)'\n"
    try body.write(to: prog, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: prog.path)
    return (prog.path, out)
  }
}

private func startSleep(_ seconds: String) throws -> Process {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/sleep")
  p.arguments = [seconds]
  try p.run()
  return p
}

/// Uruchamia argv (pierwszy element = program) w `cwd`; czeka na wyjście ≤ `timeout` s. nil = nie skończył.
private func run(_ argv: [String], cwd: URL, timeout: Double = 10) throws -> Int32? {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: argv[0])
  p.arguments = Array(argv.dropFirst())
  p.currentDirectoryURL = cwd
  p.standardInput = FileHandle.nullDevice
  p.standardOutput = FileHandle.nullDevice
  p.standardError = FileHandle.nullDevice
  let done = DispatchSemaphore(value: 0)
  p.terminationHandler = { _ in done.signal() }
  try p.run()
  guard done.wait(timeout: .now() + timeout) == .success else { p.terminate(); return nil }
  return p.terminationStatus
}

@Suite struct RelaunchCommandTests {
  @Test func argvZPidISciezkaJakoArgumentami() {
    let argv = RelaunchCommand.argv(waitingFor: 4242, target: .bundle(trudnaSciezka))
    #expect(argv == ["/bin/sh", "-c", RelaunchCommand.script, "sh", "4242", "300", "/usr/bin/open", trudnaSciezka])
    // Ścieżka (ze spacjami) to jeden element argv, a skrypt jest stałą bez danych.
    #expect(argv.filter { $0 == trudnaSciezka }.count == 1)
    #expect(!RelaunchCommand.script.contains("Aplikacje"))
    #expect(!RelaunchCommand.script.contains("4242"))
    #expect(!RelaunchCommand.script.contains("moduleONE"))
  }

  @Test func wariantBinarkiIlimitu() {
    let a = RelaunchCommand.argv(waitingFor: 7, target: .executable("/Users/jan/ekranik/.build/debug/moduleONE", ["http://127.0.0.1:47900/"]),
                                 maxWaitTicks: 0)
    #expect(a == ["/bin/sh", "-c", RelaunchCommand.script, "sh", "7", "1",
                  "/Users/jan/ekranik/.build/debug/moduleONE", "http://127.0.0.1:47900/"])
    #expect(RelaunchCommand.defaultMaxWaitTicks == 300)                      // 300 × 0,2 s = 60 s
    #expect(RelaunchCommand.script.contains("/bin/sleep \(RelaunchCommand.pollInterval);"))
    #expect(RelaunchCommand.script.contains("exit \(RelaunchCommand.waitTimeoutExit);"))
    #expect(RelaunchCommand.script.hasSuffix(#"exec "$@""#))
  }

  @Test func czekaNaWyjscieIUruchamiaRazZNietknietaSciezka() throws {
    let tmp = try Tmp()
    let (fake, out) = try tmp.fakeProgram()
    let sleeper = try startSleep("0.6")
    let argv = RelaunchCommand.argv(waitingFor: sleeper.processIdentifier, target: .bundle(trudnaSciezka), opener: fake)
    let t0 = Date()
    let code = try run(argv, cwd: tmp.dir)
    #expect(code == 0)
    #expect(!sleeper.isRunning)                                              // uruchomienie dopiero po wyjściu
    #expect(Date().timeIntervalSince(t0) >= 0.5)
    #expect(try String(contentsOf: out, encoding: .utf8) == trudnaSciezka + "\n")
    // `$(touch PWNED)` ze ścieżki nie wykonało się ani w katalogu testu, ani w bieżącym.
    #expect(!FileManager.default.fileExists(atPath: tmp.dir.appendingPathComponent("PWNED").path))
    #expect(!FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath + "/PWNED"))
  }

  @Test func binarkaZArgumentami() throws {
    let tmp = try Tmp()
    let (fake, out) = try tmp.fakeProgram(named: "moduleONE dev")
    let sleeper = try startSleep("0.1")
    sleeper.waitUntilExit()                                                  // pid już nie żyje: start od razu
    let argv = RelaunchCommand.argv(waitingFor: sleeper.processIdentifier, target: .executable(fake, ["a b", "$HOME"]))
    #expect(try run(argv, cwd: tmp.dir) == 0)
    #expect(try String(contentsOf: out, encoding: .utf8) == "a b\n$HOME\n")
  }

  @Test func limitCzekaniaKonczySieBezUruchomienia() throws {
    let tmp = try Tmp()
    let (fake, out) = try tmp.fakeProgram()
    let sleeper = try startSleep("30")
    defer { if sleeper.isRunning { sleeper.terminate() } }
    let argv = RelaunchCommand.argv(waitingFor: sleeper.processIdentifier, target: .bundle(trudnaSciezka),
                                    maxWaitTicks: 2, opener: fake)
    let code = try run(argv, cwd: tmp.dir, timeout: 10)
    #expect(code == RelaunchCommand.waitTimeoutExit)
    #expect(sleeper.isRunning)
    #expect(!FileManager.default.fileExists(atPath: out.path))               // druga kopia obok żywej nie rusza
  }
}
