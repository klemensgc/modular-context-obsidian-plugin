// Trzy wzorcowe strumienie z WP-ENABLER, Załącznik A (`MO_SETUP_NOW=2026-11-15T12:00:00Z`, silnik `1.1.0` od scalenia torów, D-14),
// wklejone bajt w bajt jako stałe (§9 E2: zero zmian w `Package.swift`, więc nie jako zasoby). Każdy kończy się LF,
// jak wyjście silnika. Plus wspólne pomocniki testów kreatora: katalog w `/private/tmp/mo-enabler-e2-<pid>/` i
// skrypt-atrapa silnika, który drukuje podany strumień — testy nigdy nie uruchamiają prawdziwego `modularos-setup`.
import Foundation
@testable import MOCore

enum SetupGolden {
  /// A1 · `check --json --phase bootstrap --only mac,clt,brew` na czystym Macu (kod 3).
  static let a1CheckBootstrap = #"""
{"v":1,"ev":"start","cmd":"check","engine":"1.1.0","dry":false,"ts":"2026-11-15T12:00:00Z"}
{"v":1,"ev":"step","id":"mac","phase":"bootstrap","order":10,"title":"This Mac","state":"ok","level":"ok","detail":"Apple Silicon, macOS 26.1, administrator account.","fixer":"none","run":"direct","needs":[],"consent":[],"deps":[],"minutes":[0,0],"undo":"","items":[]}
{"v":1,"ev":"step","id":"clt","phase":"bootstrap","order":20,"title":"Apple developer tools","state":"missing","level":"warn","detail":"Not installed.","fixer":"engine","run":"terminal","needs":["admin","network"],"consent":["t.tools","t.admin"],"deps":["mac"],"minutes":[5,15],"undo":"sudo rm -rf /Library/Developer/CommandLineTools","items":[]}
{"v":1,"ev":"step","id":"brew","phase":"bootstrap","order":30,"title":"Homebrew","state":"blocked","level":"info","detail":"Waits for Apple developer tools.","fixer":"engine","run":"terminal","needs":["admin","network"],"consent":["t.tools","t.admin"],"deps":["clt"],"minutes":[2,5],"undo":"/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh)\"","items":[]}
{"v":1,"ev":"end","cmd":"check","exit":3,"counts":{"ok":1,"warn":1,"fail":0,"info":1},"ts":"2026-11-15T12:00:00Z"}

"""#

  /// A2 · `fix brew-path --json --dry-run` (kod 0).
  static let a2FixBrewPathDry = #"""
{"v":1,"ev":"start","cmd":"fix","engine":"1.1.0","dry":true,"ts":"2026-11-15T12:00:00Z"}
{"v":1,"ev":"step","id":"brew-path","phase":"bootstrap","order":40,"title":"Homebrew in Terminal","state":"missing","level":"warn","detail":"Terminal does not know where Homebrew is yet.","fixer":"engine","run":"direct","needs":[],"consent":["t.tools"],"deps":["brew"],"minutes":[0,0],"undo":"Remove the two lines marked '# modularOS setup' from ~/.zprofile","items":[]}
{"v":1,"ev":"cmd","id":"brew-path","n":1,"sh":"printf '%s\\n' '# modularOS setup' 'eval \"$(/opt/homebrew/bin/brew shellenv)\"' >> ~/.zprofile","sudo":false,"why":"Tell Terminal where Homebrew is.","dry":true}
{"v":1,"ev":"done","id":"brew-path","ok":true,"state":"missing","code":0,"ms":0,"ledger":false,"dry":true}
{"v":1,"ev":"end","cmd":"fix","exit":0,"counts":{"ok":0,"warn":1,"fail":0,"info":0},"ts":"2026-11-15T12:00:00Z"}

"""#

  /// A3 · `fix claude-login --json` bez terminala na wejściu (kod 10).
  static let a3FixClaudeLoginNoTTY = #"""
{"v":1,"ev":"start","cmd":"fix","engine":"1.1.0","dry":false,"ts":"2026-11-15T12:00:00Z"}
{"v":1,"ev":"step","id":"claude-login","phase":"bootstrap","order":70,"title":"Signed in to Claude","state":"missing","level":"warn","detail":"Not signed in.","fixer":"engine","run":"terminal","needs":["browser","network"],"consent":["t.claude"],"deps":["claude"],"minutes":[1,2],"undo":"claude auth logout","items":[]}
{"v":1,"ev":"cmd","id":"claude-login","n":1,"sh":"claude auth login","sudo":false,"why":"Open the Claude sign-in page.","dry":true}
{"v":1,"ev":"wait","id":"claude-login","for":"browser","hint":"This step runs in Terminal and opens your browser to sign in to Claude."}
{"v":1,"ev":"done","id":"claude-login","ok":false,"state":"missing","code":0,"ms":0,"ledger":false,"reason":"terminal"}
{"v":1,"ev":"end","cmd":"fix","exit":10,"counts":{"ok":0,"warn":1,"fail":0,"info":0},"ts":"2026-11-15T12:00:00Z"}

"""#
}

extension SetupGolden {
  /// Długość w bajtach i SHA-256 bloków z Załącznika A (policzone 15.11 z pliku specyfikacji: treść bloku kodu
  /// razem z końcowym LF ostatniego wiersza). Pilnują, że nikt nie „poprawił” wzorca po cichu.
  static let pins: [(String, Int, String)] = [
    (a1CheckBootstrap, 1227, "e8eeef83aaa7d2c56d26c43f34eb47ef045e334b05c960aa4fe2d2ddb0f8038c"),
    (a2FixBrewPathDry, 890, "11ddf6063e8dae8477fdb4a61b8c6ec5682d681c3c770c5b7f02afebd0f3d84d"),
    (a3FixClaudeLoginNoTTY, 913, "7b9d8900640b53095efd7261a41a596ea4c9ca28942c19dd2d19ed060b868ff3"),
  ]
}

/// Katalog testu w `/private/tmp/mo-enabler-e2-<pid>/<tag>-<losowe>` (WP-ENABLER §0: wszystko w /private/tmp).
func setupTempDir(_ tag: String) -> URL {
  let d = URL(fileURLWithPath: "/private/tmp/mo-enabler-e2-\(getpid())")
    .appendingPathComponent("\(tag)-\(UUID().uuidString.prefix(8))")
  try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

func removeTempDir(_ d: URL) {
  guard d.path.hasPrefix("/private/tmp/mo-enabler-e2-") else { return }
  try? FileManager.default.removeItem(at: d)
}

/// Skrypt-atrapa silnika: zapisuje swoje argv (po jednym w wierszu) do `<dir>/argv`, drukuje `stream` i kończy się
/// kodem `exit`. Zwraca ścieżkę skryptu.
@discardableResult
func writeFakeEngine(in dir: URL, stream: String, exit code: Int32, name: String = "modularos-setup") throws -> String {
  let data = dir.appendingPathComponent("stream.ndjson")
  try Data(stream.utf8).write(to: data)
  let script = dir.appendingPathComponent(name)
  let body = """
  #!/bin/bash
  printf '%s\\n' "$@" > '\(dir.path)/argv'
  env > '\(dir.path)/env'
  cat '\(data.path)'
  exit \(code)

  """
  try Data(body.utf8).write(to: script)
  chmod(script.path, 0o700)
  return script.path
}

/// Wynik `SetupEngineClient.start` zebrany synchronicznie (testy; limit 10 s).
final class EngineCall: @unchecked Sendable {
  private let lock = NSLock()
  private var _events: [SetupEvent] = []
  private var _outcome: SetupEngineOutcome?
  private var _transcript = SetupTranscript()
  private let sem = DispatchSemaphore(value: 0)

  var events: [SetupEvent] { lock.lock(); defer { lock.unlock() }; return _events }
  var outcome: SetupEngineOutcome? { lock.lock(); defer { lock.unlock() }; return _outcome }
  var transcript: SetupTranscript { lock.lock(); defer { lock.unlock() }; return _transcript }

  func onEvent(_ e: SetupEvent) { lock.lock(); _events.append(e); lock.unlock() }
  func finish(_ o: SetupEngineOutcome, _ t: SetupTranscript) {
    lock.lock(); _outcome = o; _transcript = t; lock.unlock()
    sem.signal()
  }
  func wait(seconds: Double = 10) -> Bool { sem.wait(timeout: .now() + seconds) == .success }
}
