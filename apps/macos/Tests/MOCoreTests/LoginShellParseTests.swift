// LoginShellParseTests (D3 v2 §3.1 pkt 5, §14.2, D29; K0-03, K0-03a, K0-03b): wyjście sondy powłoki logowania ze
// śmieciami przed znacznikiem, brak znacznika / limit czasu → zapas D29, pusty wynik `env -0` → zapas z ostrzeżeniem
// (K0-03b), pusty `LANG` → wartość wg `language`, lista dozwolona K0-03b. Przebieg na procesie: atrapa powłoki
// (`/bin/sh` bez profilu, nigdy prawdziwe `/bin/zsh -l` właściciela) wykonuje dokładnie skrypt sondy przez
// `BoundedProcess`.
import Foundation
import Testing
@testable import MOCore

private let TOKEN = "0123456789abcdef"
private let M = LoginShellParse.markers(token: TOKEN)

private func output(_ before: String, _ env: [(String, String)], _ after: String = "") -> Data {
  var d = Data(before.utf8)
  d.append(Data(M.start.utf8))
  for (k, v) in env { d.append(Data("\(k)=\(v)".utf8)); d.append(0) }
  d.append(Data(M.end.utf8))
  d.append(Data(after.utf8))
  return d
}

/// Plik wykonywalny w katalogu tymczasowym testu.
func writeScript(_ dir: URL, _ name: String, _ body: String) throws -> String {
  let url = dir.appendingPathComponent(name)
  try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
  _ = chmod(url.path, 0o755)
  return url.path
}

func makeTempDir(_ tag: String) throws -> URL {
  let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mo-\(tag)-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

@Suite struct LoginShellParseTests {
  @Test func smieciPrzedZnacznikiemIPoNimSaPomijane() {
    let out = output("Witaj z .zprofile\n\u{1E}MO\u{1E}nie-ten\u{1E}PATH=/zly\n",
                     [("HOME", "/Users/t"), ("PATH", "/opt/homebrew/bin:/usr/bin"), ("LANG", "pl_PL.UTF-8")],
                     "do widzenia z .zlogout\n")
    let env = LoginShellParse.parse(out, start: M.start, end: M.end)
    #expect(env == ["HOME": "/Users/t", "PATH": "/opt/homebrew/bin:/usr/bin", "LANG": "pl_PL.UTF-8"])
    let r = LoginShellParse.resolve(parsed: env, reason: nil, home: "/Users/zapas", language: "pl")
    #expect(r.source == .loginShell)
    #expect(!r.isWarning)
    #expect(r.filled.isEmpty)
    #expect(r.env["HOME"] == "/Users/t")
    #expect(!r.logDescription.contains("ostrzeżenie"))
  }

  @Test func wartosciZNowaLiniaIZnakiemRownosciZostaja() {
    let out = output("", [("HOME", "/Users/t"), ("ANTHROPIC_CUSTOM_HEADERS", "X-A: 1\nX-B: a=b"), ("PATH", "/bin"),
                          ("bez-rownosci", ""), ("ZLA NAZWA", "x")])
    let env = LoginShellParse.parse(out, start: M.start, end: M.end)
    #expect(env?["ANTHROPIC_CUSTOM_HEADERS"] == "X-A: 1\nX-B: a=b")
    #expect(env?["ZLA NAZWA"] == nil)
    #expect(env?.count == 3)
  }

  @Test func wylacznikiTelemetriiZPowlokiLogowania() {
    let raw = ["HOME": "/Users/t", "PATH": "/bin", "LANG": "en_US.UTF-8",
               "MO_TELEMETRY": "0", "MODULAROS_TELEMETRY_DISABLED": "1", "DO_NOT_TRACK": "1", "MO_TELEMETRY_X": "1"]
    let r = LoginShellParse.resolve(parsed: raw, reason: nil, home: "/Users/t", language: "pl")
    #expect(r.env["MO_TELEMETRY"] == "0" && r.env["MODULAROS_TELEMETRY_DISABLED"] == "1" && r.env["DO_NOT_TRACK"] == "1")
    #expect(r.env["MO_TELEMETRY_X"] == nil)
  }

  @Test func listaDozwolonaK0_03b() {
    let raw = [
      "HOME": "/Users/t", "PATH": "/bin", "LANG": "en_US.UTF-8", "CLAUDE_CONFIG_DIR": "/c",
      "HTTP_PROXY": "a", "HTTPS_PROXY": "b", "NO_PROXY": "c", "http_proxy": "d", "https_proxy": "e", "no_proxy": "f",
      "ANTHROPIC_API_KEY": "k", "CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": "eu-central-1",
      "USER": "t", "TMPDIR": "/var/folders/t/T/", "SHELL": "/bin/zsh",
      "NODE_OPTIONS": "--inspect", "NODE_PATH": "/n", "DYLD_INSERT_LIBRARIES": "/d", "DYLD_LIBRARY_PATH": "/d",
      "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDECODE": "1", "TERM_PROGRAM": "iTerm.app", "LOGNAME": "t",
      "MC_DOCK_DIR": "/x", "MC_DOCK_NOTIFY": "1", "ANTHROPIC_": "pusty-przedrostek", "AWS_": "x",
    ]
    let f = LoginEnvPolicy.filter(raw)
    // K0-03b = K0-03a + USER TMPDIR SHELL.
    #expect(Set(f.keys) == ["HOME", "PATH", "LANG", "CLAUDE_CONFIG_DIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY",
                            "http_proxy", "https_proxy", "no_proxy", "ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK",
                            "AWS_REGION", "USER", "TMPDIR", "SHELL"])
    // Minus CLAUDE_CODE_ENTRYPOINT (pasuje do CLAUDE_CODE_*, a i tak odpada) i CLAUDECODE — z zewnętrznej sesji Claude.
    #expect(LoginEnvPolicy.drop == ["CLAUDE_CODE_ENTRYPOINT", "CLAUDECODE"])
    for k in ["CLAUDE_CODE_ENTRYPOINT", "CLAUDECODE", "LOGNAME", "NODE_OPTIONS", "NODE_PATH", "DYLD_LIBRARY_PATH"] {
      #expect(!LoginEnvPolicy.allows(k), "\(k)")
    }
    #expect(LoginEnvPolicy.allows("CLAUDE_CODE_USE_VERTEX") && LoginEnvPolicy.allows("CLAUDE_CODE_MAX_OUTPUT_TOKENS"))
    // Powłoka sondy: lista + tożsamość (z LOGNAME), bez śmieci terminala.
    let base = LoginEnvPolicy.probeBaseEnv(raw)
    #expect(base["USER"] == "t" && base["LOGNAME"] == "t" && base["SHELL"] == "/bin/zsh"
            && base["TMPDIR"] == "/var/folders/t/T/")
    #expect(base["CLAUDECODE"] == nil && base["CLAUDE_CODE_ENTRYPOINT"] == nil && base["NODE_OPTIONS"] == nil
            && base["TERM_PROGRAM"] == nil)
    // Wynik sondy też przechodzi przez listę: USER/TMPDIR/SHELL trafiają do demona, LOGNAME i CLAUDECODE nie.
    let r = LoginShellParse.resolve(parsed: raw, reason: nil, home: "/Users/t", language: "pl")
    #expect(r.env["USER"] == "t" && r.env["TMPDIR"] == "/var/folders/t/T/" && r.env["SHELL"] == "/bin/zsh")
    #expect(r.env["LOGNAME"] == nil && r.env["CLAUDECODE"] == nil && r.env["CLAUDE_CODE_ENTRYPOINT"] == nil)
    #expect(r.env == f)
  }

  @Test func brakZnacznikaToZapasD29() {
    for out in [Data("tylko śmieci z profilu\n".utf8), Data(), Data("\(M.start)HOME=/x\0".utf8)] {
      let run = BoundedResult(exit: .code(0), stdout: out)
      let r = LoginShellParse.result(of: run, start: M.start, end: M.end, home: "/Users/t", language: "pl")
      #expect(r.source == .fallback(.noMarker))
      #expect(r.isWarning)
      #expect(r.env == ["HOME": "/Users/t", "LANG": "pl_PL.UTF-8",
                        "PATH": "/Users/t/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"])
      #expect(r.filled == ["HOME", "PATH", "LANG"])
    }
  }

  // K0-03b: znaczniki są, ale `env -0` nic nie dało (np. `env` bez `-0` na starszym macOS) — zapas HOME PATH LANG
  // z ostrzeżeniem, nigdy sukces „powłoka logowania” z samymi wartościami zapasowymi.
  @Test func pustyWynikEnv0ToZapasZOstrzezeniem() {
    let fallback = ["HOME": "/Users/t", "LANG": "en_US.UTF-8",
                    "PATH": "/Users/t/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
    let cases: [(String, Data)] = [
      ("nic między znacznikami", output("Witaj z .zprofile\n", [])),
      ("komunikat env zamiast wpisów", Data("\(M.start)env: illegal option -- 0\nusage: env [-iv] [name=value ...]\n\(M.end)".utf8)),
      ("wpisy bez NUL (env bez -0)", Data("\(M.start)HOME=/Users/x\nPATH=/zly\nLANG=C\n\(M.end)".utf8)),
      ("same niepoprawne nazwy", output("", [("bez-rownosci", "1"), ("ZLA NAZWA", "x")])),
      ("same bajty NUL", Data("\(M.start)\0\0\(M.end)".utf8)),
    ]
    for (opis, out) in cases {
      #expect(LoginShellParse.parse(out, start: M.start, end: M.end) == [:], "\(opis)")
      let r = LoginShellParse.result(of: BoundedResult(exit: .code(0), stdout: out, matched: true), start: M.start,
                                     end: M.end, home: "/Users/t", language: "en")
      #expect(r.source == .fallback(.empty), "\(opis)")
      #expect(r.isWarning, "\(opis)")
      #expect(r.env == fallback, "\(opis)")
      #expect(r.filled == ["HOME", "PATH", "LANG"], "\(opis)")
      #expect(r.logDescription.hasPrefix("ostrzeżenie: zapas (empty)"), "\(opis): \(r.logDescription)")
      #expect(!r.logDescription.contains("/Users"), "log bez wartości")
    }
    // Ostatni wpis bez NUL nie jest wpisem env -0 (nie skleja się z resztą).
    let tail = Data("\(M.start)PATH=/a\0HOME=/b\(M.end)".utf8)
    #expect(LoginShellParse.parse(tail, start: M.start, end: M.end) == ["PATH": "/a"])
    // Jeden poprawny wpis wystarcza: to wynik sondy, brakujące HOME/LANG z zapasu (bez ostrzeżenia).
    let one = LoginShellParse.result(of: BoundedResult(exit: .code(0), stdout: output("", [("PATH", "/a")])),
                                     start: M.start, end: M.end, home: "/Users/t", language: "pl")
    #expect(one.source == .loginShell && !one.isWarning && one.filled == ["HOME", "LANG"])
  }

  @Test func przekroczonyCzasIBladUruchomieniaToZapas() {
    let t = LoginShellParse.result(of: BoundedResult(stdout: Data("Witaj".utf8), timedOut: true), start: M.start,
                                   end: M.end, home: "/Users/t", language: "en")
    #expect(t.source == .fallback(.timeout))
    #expect(t.env["LANG"] == "en_US.UTF-8")
    let e = LoginShellParse.result(of: BoundedResult(error: "NSCocoaErrorDomain#4"), start: M.start, end: M.end,
                                   home: "/Users/t", language: "pl")
    #expect(e.source == .fallback(.spawnFailed))
    let big = LoginShellParse.result(of: BoundedResult(stdout: Data(), truncated: true), start: M.start, end: M.end,
                                     home: "/Users/t", language: "pl")
    #expect(big.source == .fallback(.tooBig))
    // Znaczniki przyszły przed limitem czasu: wynik z sondy.
    let late = LoginShellParse.result(of: BoundedResult(stdout: output("", [("PATH", "/a")]), timedOut: true, matched: true),
                                      start: M.start, end: M.end, home: "/Users/t", language: "pl")
    #expect(late.source == .loginShell)
    #expect(late.env["PATH"] == "/a")
  }

  @Test func pustyLangWgJezyka() {
    let out = output("", [("HOME", "/Users/t"), ("PATH", "/bin"), ("LANG", "")])
    let pl = LoginShellParse.result(of: BoundedResult(exit: .code(0), stdout: out), start: M.start, end: M.end,
                                    home: "/Users/t", language: "pl")
    #expect(pl.env["LANG"] == "pl_PL.UTF-8")
    #expect(pl.filled == ["LANG"])
    #expect(pl.source == .loginShell)
    #expect(!pl.isWarning, "pusty LANG z udanej sondy to nie ostrzeżenie")
    let en = LoginShellParse.resolve(parsed: ["HOME": "/Users/t", "PATH": "/bin"], reason: nil, home: "/Users/t",
                                     language: "en")
    #expect(en.env["LANG"] == "en_US.UTF-8")
    #expect(LoginShellParse.lang(for: "de") == "pl_PL.UTF-8")
    // Pusty PATH z sondy też dostaje zapas, liczony od HOME z sondy.
    let p = LoginShellParse.resolve(parsed: ["HOME": "/Users/s", "PATH": ""], reason: nil, home: "/Users/t", language: "pl")
    #expect(p.env["PATH"] == "/Users/s/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
  }

  @Test func poleceniaSondyIZnaczniki() {
    let (s, e) = LoginShellParse.markers(token: TOKEN)
    #expect(s == "\u{1E}MO\u{1E}0123456789abcdef\u{1E}")
    #expect(e == "\u{1E}OM\u{1E}0123456789abcdef\u{1E}")
    #expect(LoginShellParse.arguments(start: s, end: e) == ["-lc", LoginShellParse.script, "zsh", s, e])
    #expect(LoginShellParse.shell == "/bin/zsh" && LoginShellParse.timeoutMs == 5000)
    let t = LoginShellParse.token()
    #expect(t.count == 16 && t.allSatisfy { $0.isHexDigit })
    #expect(LoginShellParse.token() != t)
  }

  // Na procesie: skrypt sondy wykonany przez /bin/sh (bez -l, bez profilu właściciela).
  @Test func sondaNaAtrapiePowloki() throws {
    let dir = try makeTempDir("powloka")
    defer { try? FileManager.default.removeItem(at: dir) }
    // argv atrapy: -lc <skrypt> zsh <początek> <koniec> — śmieci jak z .zprofile, potem prawdziwy skrypt sondy.
    let fake = try writeScript(dir, "fake-zsh", """
      printf 'Ostatnie logowanie: wczoraj\\n'
      S="$2"; shift 2
      exec /bin/sh -c "$S" "$@"
      """)
    let (s, e) = LoginShellParse.markers(token: LoginShellParse.token())
    let env = ["HOME": dir.path, "PATH": "/usr/bin:/bin", "LANG": "", "ANTHROPIC_CUSTOM_HEADERS": "X-A: 1\nX-B: 2",
               "NODE_OPTIONS": "--inspect", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_USE_BEDROCK": "1",
               "CLAUDECODE": "1", "USER": "t", "TMPDIR": dir.path, "SHELL": "/bin/zsh", "LOGNAME": "t"]
    let run = BoundedProcess.run(executable: fake, arguments: LoginShellParse.arguments(start: s, end: e),
                                 environment: env, cwd: dir.path, timeoutMs: 5000, until: Data(e.utf8))
    #expect(run.error == nil && !run.timedOut && run.matched)
    let r = LoginShellParse.result(of: run, start: s, end: e, home: "/Users/zapas", language: "pl")
    #expect(r.source == .loginShell)
    #expect(r.env["HOME"] == dir.path)
    #expect(r.env["PATH"] == "/usr/bin:/bin")
    #expect(r.env["LANG"] == "pl_PL.UTF-8", "pusty LANG z powłoki → wg języka")
    #expect(r.env["ANTHROPIC_CUSTOM_HEADERS"] == "X-A: 1\nX-B: 2")
    #expect(r.env["CLAUDE_CODE_USE_BEDROCK"] == "1")
    #expect(r.env["NODE_OPTIONS"] == nil && r.env["CLAUDE_CODE_ENTRYPOINT"] == nil && r.env["CLAUDECODE"] == nil)
    #expect(r.env["USER"] == "t" && r.env["TMPDIR"] == dir.path && r.env["SHELL"] == "/bin/zsh", "K0-03b")
    #expect(r.env["LOGNAME"] == nil)
    #expect(r.env["PWD"] == nil && r.env["SHLVL"] == nil, "zmienne samej powłoki odpadają")
    #expect(!r.isWarning)
  }

  // Na procesie, K0-03b: dokładnie skrypt sondy, ale `env` z nieobsługiwaną opcją (jak `env` bez `-0`) — błąd idzie
  // na stderr (odrzucany), znaczniki przychodzą, między nimi nic → zapas z ostrzeżeniem, nie cichy sukces.
  @Test func sondaZEnvBezOpcji0ToZapasZOstrzezeniem() throws {
    let dir = try makeTempDir("powloka-env")
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = try writeScript(dir, "fake-zsh", """
      S=$(printf %s "$2" | /usr/bin/sed 's/env -0/env -Z/'); shift 2
      exec /bin/sh -c "$S" "$@"
      """)
    #expect(LoginShellParse.script.contains("/usr/bin/env -0"), "atrapa podmienia dokładnie to wywołanie")
    let (s, e) = LoginShellParse.markers(token: LoginShellParse.token())
    let run = BoundedProcess.run(executable: fake, arguments: LoginShellParse.arguments(start: s, end: e),
                                 environment: ["HOME": dir.path, "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8"],
                                 cwd: dir.path, timeoutMs: 5000, until: Data(e.utf8))
    #expect(run.error == nil && !run.timedOut && run.matched)
    let r = LoginShellParse.result(of: run, start: s, end: e, home: "/Users/zapas", language: "pl")
    #expect(r.source == .fallback(.empty))
    #expect(r.isWarning)
    #expect(r.env == ["HOME": "/Users/zapas", "LANG": "pl_PL.UTF-8",
                      "PATH": "/Users/zapas/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"])
  }

  @Test func zawieszonaPowlokaToZapasPoLimicie() throws {
    let dir = try makeTempDir("powloka-wisi")
    defer { try? FileManager.default.removeItem(at: dir) }
    let fake = try writeScript(dir, "fake-zsh", "printf 'Witaj'\nexec /bin/sleep 30\n")
    let (s, e) = LoginShellParse.markers(token: LoginShellParse.token())
    let t0 = Date()
    let run = BoundedProcess.run(executable: fake, arguments: LoginShellParse.arguments(start: s, end: e),
                                 environment: ["HOME": dir.path, "PATH": "/usr/bin:/bin"], timeoutMs: 300,
                                 until: Data(e.utf8))
    let ms = Date().timeIntervalSince(t0) * 1000
    #expect(run.timedOut)
    #expect(run.exit == .signal(SIGKILL), "po limicie SIGKILL")
    #expect(ms < 2000)
    let r = LoginShellParse.result(of: run, start: s, end: e, home: dir.path, language: "en")
    #expect(r.source == .fallback(.timeout))
    #expect(r.isWarning)
    #expect(r.env["LANG"] == "en_US.UTF-8")
  }
}
