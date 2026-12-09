// DaemonJSONTests (D3 v2 §14.2, D5 v2 §2.5, §8.3; K0-15, K0-15a, K0-15d, K0-14c; WP2-06): dekodowanie 12 plików
// wzorcowych `core/packages/daemon/src/hooks/fixtures/*.json` (generuje je `render.test.ts` w `core`) — pola
// `result`, `exitCode`, `expect`, `files[].status`, `launcher`, `server`, `claude`, `error.hint`, `warnings[].code`;
// nieznane pola ignorowane, `null` jako brak; ścisłe typy i słowniki. Katalog: `MO_CORE` (korzeń repo `core`)
// albo `core/` szukane w górę od tego pliku (workspace moduleone, także worktree `ekranik/.wt/<pakiet>`); brak →
// testy plików **pominięte z komunikatem** (nie zaliczone). Przypadki syntetyczne (dokument wpisany w test) idą
// zawsze, bez `core`. Od WP2-16 (K0-16b): pliki tras HTTP `api-*.json` (WP1-A5) dekodują dekodery tras
// (`APIHealth`, `APICapabilities`, `APIAgents`) — w tym pliku pętla po nadmiarowych plikach, a pola i sondy doctor
// w `DaemonAPITests` (ten sam plik, niżej); bez plików `api-*` testy tras pominięte z komunikatem.
import Foundation
import Testing
@testable import MOCore

// MARK: - pliki wzorcowe

/// Katalog plików wzorcowych demona albo nil (wtedy testy plików są pominięte).
let hooksFixturesDir: URL? = {
  let rel = "packages/daemon/src/hooks/fixtures"
  let fm = FileManager.default
  if let core = ProcessInfo.processInfo.environment["MO_CORE"], !core.isEmpty {
    let u = URL(fileURLWithPath: core).appendingPathComponent(rel)
    return fm.fileExists(atPath: u.appendingPathComponent("status-ok.json").path) ? u : nil
  }
  var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  for _ in 0..<8 {
    let u = dir.appendingPathComponent("core").appendingPathComponent(rel)
    if fm.fileExists(atPath: u.appendingPathComponent("status-ok.json").path) { return u }
    dir.deleteLastPathComponent()
  }
  return nil
}()

let fixturesMissing: Comment = "brak katalogu core/packages/daemon/src/hooks/fixtures (MO_CORE albo workspace moduleone) — test pominięty"

/// 12 plików kontraktu (D5 v2 §2.5 „Pliki wzorcowe”, D3 v2 §14.2).
let hooksFixtureNames = [
  "install-preview", "install-installed", "install-unchanged", "install-refused", "install-error-bad-json",
  "uninstall-uninstalled", "uninstall-nothing-to-remove",
  "status-ok", "status-outdated", "status-not-installed", "status-broken",
  "config-get",
]

func fixtureData(_ name: String) throws -> Data {
  let dir = try #require(hooksFixturesDir)
  return try Data(contentsOf: dir.appendingPathComponent("\(name).json"))
}

func fixtureDocument(_ name: String) throws -> HooksDocument { try HooksDocument.decode(fixtureData(name)) }

// MARK: - dokument syntetyczny (bez core)

/// Kształt `status-ok.json` (wartości z pliku wzorcowego, `/HOME` jak w `core`) — przypadki działają bez `core`.
let statusOKJSON = #"""
{"schema":1,"command":"status","dryRun":false,"result":"ok","exitCode":0,
 "expect":"eb90a2550112c82574011a9cd7ae484ec16ad833c551ecb4459aa1d5d37d2bdc",
 "files":[{"target":"claude","path":"/HOME/.claude/settings.json","status":"unchanged","diff":null,
   "before":{"exists":true,"sha256":"e4d267f5132d270ccc6a6316cebc658e8dbbbedc91f8cd0f4e293c97e25270b6","ours":13,"legacy":0},
   "after":{"exists":true,"sha256":"e4d267f5132d270ccc6a6316cebc658e8dbbbedc91f8cd0f4e293c97e25270b6","ours":13},
   "changes":{"added":[],"removed":[],"replaced":[],"legacyRemoved":0,"foreignKept":1},"reformat":false}],
 "launcher":{"path":"/HOME/.modular-context/dock/dock-hook.sh","status":"unchanged",
   "node":"/HOME/Applications/moduleONE.app/Contents/Helpers/node","nodeOk":true,
   "shim":"/HOME/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs","shimOk":true},
 "server":{"ok":true,"url":"http://127.0.0.1:47823","state":"ok"},
 "claude":{"path":"/HOME/.local/bin/claude","version":"2.1.310","minOk":true},
 "summary":"Hooki tablicy aktualne (Claude: 13).","backups":[],"warnings":[],
 "restartSessions":false,"codexTrustInvalidated":false,
 "health":{"shim":{"observed":3,"lastAt":1761400000000},"http":{"observed":41,"lastAt":1761400090000,"unknownSids":0}},
 "legacyPythonShim":{"present":false,"referenced":false}}
"""#

/// Node aplikacji z dokumentów wzorcowych.
let fixtureNode = "/HOME/Applications/moduleONE.app/Contents/Helpers/node"

func jsonDict(_ text: String) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

func jsonDict(_ data: Data) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func serialized(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: o) }

/// Dokument z podmienionym polem `files[i].<k>` albo `launcher.<k>` itp.
func setNested(_ o: inout [String: Any], _ path: [String], _ value: Any?) {
  guard let head = path.first else { return }
  if path.count == 1 {
    if let value { o[head] = value } else { o.removeValue(forKey: head) }
    return
  }
  if let idx = Int(path[1]), var arr = o[head] as? [[String: Any]] {
    var el = arr[idx]
    setNested(&el, Array(path.dropFirst(2)), value)
    arr[idx] = el
    o[head] = arr
  } else {
    var inner = o[head] as? [String: Any] ?? [:]
    setNested(&inner, Array(path.dropFirst()), value)
    o[head] = inner
  }
}

/// Pliki wzorcowe tras HTTP demona (WP1-A5, K0-16a/b): `api-health`, `api-health-probe`, `api-capabilities`,
/// `api-agents`. Dekodowane dekoderami tras (WP2-16); w `core` przed scaleniem `wp1/A5` ich nie ma → testy plików tras
/// **pominięte z komunikatem** (12 plików CLI testowane dalej).
let apiFixtureNames = ["api-health", "api-health-probe", "api-capabilities", "api-agents"]

let apiFixturesDir: URL? = {
  guard let dir = hooksFixturesDir,
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("api-health.json").path) else { return nil }
  return dir
}()

let apiFixturesMissing: Comment = "brak plików api-*.json w core/packages/daemon/src/hooks/fixtures (WP1-A5 niescalone; MO_CORE na kopię z wp1/A5) — test pominięty"

/// Plik `api-*.json` → dekoder trasy; false = nieznana trasa (brak dekodera).
func decodeAPIFixture(_ file: String, _ data: Data) throws -> Bool {
  switch (file as NSString).deletingPathExtension {
  case "api-health": _ = try APIHealth.decode(data)
  case "api-health-probe": _ = try #require(try APIHealth.decode(data).probe)
  case "api-capabilities": _ = try APICapabilities.decode(data)
  case "api-agents": _ = try APIAgents.decode(data)
  default: return false
  }
  return true
}

func decodeError(_ data: Data) -> DaemonJSONError? {
  do { _ = try HooksDocument.decode(data); return nil } catch { return error as? DaemonJSONError }
}

@Suite struct DaemonJSONTests {
  // MARK: 12 plików wzorcowych

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func dwanascieplikowWzorcowychDekodujeSie() throws {
    let dir = try #require(hooksFixturesDir)
    let present = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") })
    for n in hooksFixtureNames { #expect(present.contains("\(n).json"), "brak pliku wzorcowego \(n).json") }
    var decoded = 0
    for n in hooksFixtureNames where present.contains("\(n).json") {
      let data = try fixtureData(n)
      if n == "config-get" {
        let c = try ConfigDocument.decode(data)
        #expect(c.schema == 1)
        #expect(c.result.allowedExitCodes.contains(c.exitCode), "\(n): exitCode \(c.exitCode) ≠ wynikowi \(c.result)")
      } else {
        let d = try HooksDocument.decode(data)
        #expect(d.schema == 1)
        #expect(d.result.allowedExitCodes.contains(d.exitCode), "\(n): exitCode \(d.exitCode) ≠ wynikowi \(d.result)")
        #expect(d.command?.rawValue == n.split(separator: "-").first.map(String.init), "\(n): command")
      }
      decoded += 1
    }
    #expect(decoded == 12)
    // Nowe pliki w core (spoza 12) też muszą się dekodować — dekoder nie może odstawać od generatora. Odpowiedzi tras
    // HTTP (`api-*`, WP1-A5, K0-16b) nie są dokumentami CLI (bez `schema`) — dekodują je dekodery tras (WP2-16).
    for f in present.subtracting(hooksFixtureNames.map { "\($0).json" }).sorted() {
      let data = try Data(contentsOf: dir.appendingPathComponent(f))
      if f.hasPrefix("api-") {
        #expect(try decodeAPIFixture(f, data), "\(f): plik trasy bez dekodera w DaemonJSON (WP2-16)")
      } else if f.hasPrefix("config-") {
        _ = try ConfigDocument.decode(data)
      } else {
        _ = try HooksDocument.decode(data)
      }
    }
  }

  /// Oczekiwania per plik (wartości z `core/packages/daemon/src/hooks/fixtures`, 26.10).
  struct Row {
    var name: String
    var command: HooksCommand
    var dryRun: Bool
    var result: HooksResult
    var exitCode: Int
    var expect: String?
    var files: [HooksFileStatus]
    var targets: [String]
    var launcher: HooksLauncherStatus?
    var serverState: String?
    var claudeVersion: String?
    var errorCode: String?
    var hint: [String]?
    var warnings: [String]
    var backups: Int
    var restartSessions: Bool
  }

  static let duplicateHint = ["hooks", "uninstall", "--only", "claude", "--claude-settings", "/HOME/.claude/settings.local.json"]

  static let rows: [Row] = [
    Row(name: "install-preview", command: .install, dryRun: true, result: .preview, exitCode: 0,
        expect: "ae1c50d0d40750cc4c01caa2f889fff40bc1df9b4e9c48ce29f544e82f9f1826", files: [.new, .change],
        targets: ["codex", "claude"], launcher: .new, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil,
        hint: nil, warnings: [], backups: 0, restartSessions: true),
    Row(name: "install-installed", command: .install, dryRun: false, result: .installed, exitCode: 0,
        expect: "ae1c50d0d40750cc4c01caa2f889fff40bc1df9b4e9c48ce29f544e82f9f1826", files: [.new, .change],
        targets: ["codex", "claude"], launcher: .new, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil,
        hint: nil, warnings: [], backups: 1, restartSessions: true),
    Row(name: "install-unchanged", command: .install, dryRun: false, result: .unchanged, exitCode: 0,
        expect: "ececabea6fb52a5db044a1fed67274aca10a7a73e3afad96e06d9e2b0f7bc98c", files: [.unchanged, .unchanged],
        targets: ["codex", "claude"], launcher: .unchanged, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil,
        hint: nil, warnings: [], backups: 0, restartSessions: false),
    Row(name: "install-refused", command: .install, dryRun: true, result: .refused, exitCode: 2, expect: nil, files: [],
        targets: [], launcher: nil, serverState: nil, claudeVersion: nil, errorCode: "duplicate-set", hint: duplicateHint,
        warnings: [], backups: 0, restartSessions: false),
    Row(name: "install-error-bad-json", command: .install, dryRun: true, result: .error, exitCode: 3, expect: nil,
        files: [], targets: [], launcher: nil, serverState: nil, claudeVersion: nil, errorCode: "syntax", hint: nil,
        warnings: [], backups: 0, restartSessions: false),
    Row(name: "uninstall-uninstalled", command: .uninstall, dryRun: false, result: .uninstalled, exitCode: 0,
        expect: "a2659cf1c7db67f21626d9d17a57339b77d3bdcebd5eb41ae8599d655a1fd210", files: [.delete, .change],
        targets: ["codex", "claude"], launcher: .unchanged, serverState: nil, claudeVersion: nil, errorCode: nil,
        hint: nil, warnings: [], backups: 2, restartSessions: true),
    Row(name: "uninstall-nothing-to-remove", command: .uninstall, dryRun: false, result: .nothingToRemove, exitCode: 0,
        expect: "922cadd5a0a85481c6a13de7370857f24f87d52dcecfd2d4c5d0cd38989a9c1c", files: [.unchanged],
        targets: ["claude"], launcher: .unchanged, serverState: nil, claudeVersion: nil, errorCode: nil, hint: nil,
        warnings: [], backups: 0, restartSessions: false),
    Row(name: "status-ok", command: .status, dryRun: false, result: .ok, exitCode: 0,
        expect: "eb90a2550112c82574011a9cd7ae484ec16ad833c551ecb4459aa1d5d37d2bdc", files: [.unchanged],
        targets: ["claude"], launcher: .unchanged, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil,
        hint: nil, warnings: [], backups: 0, restartSessions: false),
    Row(name: "status-outdated", command: .status, dryRun: false, result: .outdated, exitCode: 1,
        expect: "6bdabee2f520e16e3479917d0f814167880108add90597d1ee90ac4d934f9a82", files: [.change],
        targets: ["claude"], launcher: .unchanged, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil,
        hint: nil, warnings: ["legacy-python-shim"], backups: 0, restartSessions: false),
    Row(name: "status-not-installed", command: .status, dryRun: false, result: .notInstalled, exitCode: 1,
        expect: "9aafb88ed157d7ea8ea398f386c430b0dcaf99485e5260a190d557cd64f96e44", files: [.change],
        targets: ["claude"], launcher: .new, serverState: "ok", claudeVersion: "2.1.310", errorCode: nil, hint: nil,
        warnings: [], backups: 0, restartSessions: false),
    Row(name: "status-broken", command: .status, dryRun: false, result: .broken, exitCode: 1, expect: nil, files: [],
        targets: [], launcher: nil, serverState: "none", claudeVersion: nil, errorCode: "duplicate-set",
        hint: duplicateHint, warnings: ["daemon-down"], backups: 0, restartSessions: false),
  ]

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func polaKontraktuK0_15ZKazdegoPlikuHooks() throws {
    #expect(DaemonJSONTests.rows.count == 11)                     // + config-get = 12
    for row in DaemonJSONTests.rows {
      let d = try fixtureDocument(row.name)
      let n = row.name
      #expect(d.command == row.command, "\(n): command")
      #expect(d.dryRun == row.dryRun, "\(n): dryRun")
      #expect(d.result == row.result, "\(n): result")
      #expect(d.exitCode == row.exitCode, "\(n): exitCode")
      #expect(d.expect == row.expect, "\(n): expect")
      #expect(d.files.map(\.status) == row.files, "\(n): files[].status")
      #expect(d.files.map { $0.target ?? "-" } == row.targets, "\(n): files[].target")
      #expect(d.files.allSatisfy { $0.path.hasPrefix("/HOME/") }, "\(n): files[].path")
      #expect(d.launcher?.status == row.launcher, "\(n): launcher.status")
      if let l = d.launcher {
        #expect(l.node == fixtureNode && l.nodeOk, "\(n): launcher.node/nodeOk")
        #expect(l.shim == "/HOME/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs" && l.shimOk, "\(n): launcher.shim/shimOk")
        #expect(l.path == "/HOME/.modular-context/dock/dock-hook.sh", "\(n): launcher.path")
      }
      #expect(d.server?.state == row.serverState, "\(n): server.state")
      if let s = d.server {
        #expect(s.url == "http://127.0.0.1:47823", "\(n): server.url")
        #expect(s.ok == (s.state == "ok"), "\(n): server.ok ↔ state")
      }
      #expect(d.claude?.version == row.claudeVersion, "\(n): claude.version")
      if let c = d.claude { #expect(c.path == "/HOME/.local/bin/claude" && c.minOk == true, "\(n): claude") }
      #expect(d.error?.code == row.errorCode, "\(n): error.code")
      #expect(d.error?.hint == row.hint, "\(n): error.hint")
      #expect(d.warningCodes == row.warnings, "\(n): warnings[].code")
      #expect(d.warnings.allSatisfy { ($0.message ?? "").isEmpty == false }, "\(n): warnings[].message")
      #expect(d.backups.count == row.backups, "\(n): backups")
      #expect(d.restartSessions == row.restartSessions, "\(n): restartSessions")
      #expect(d.codexTrustInvalidated == false, "\(n): codexTrustInvalidated")
      #expect(!d.summary.isEmpty, "\(n): summary")
      // K0-15d: w dokumencie bez planu launcher, claude i expect = null → nil (pola opcjonalne).
      if d.result == .refused || d.result == .error || d.result == .broken {
        #expect(d.expect == nil && d.launcher == nil && d.claude == nil && d.files.isEmpty, "\(n): dokument bez planu")
        #expect(d.error != nil, "\(n): error")
      } else {
        #expect(d.error == nil, "\(n): error tylko przy błędzie")
      }
      // diff tylko w podglądzie (§2.5: string przy --dry-run i status ≠ unchanged/absent).
      #expect(d.files.allSatisfy { ($0.diff != nil) == (d.result == .preview) }, "\(n): files[].diff")
    }
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func szczegolyPlikowWzorcowych() throws {
    let preview = try fixtureDocument("install-preview")
    // Wartość do --expect = pole expect z podglądu (K0-15a): zapis tego samego planu ma tę samą sumę.
    #expect(preview.expect == (try fixtureDocument("install-installed")).expect)
    #expect(preview.files.allSatisfy { $0.diff?.contains("· hooks (teraz)") == true })
    #expect(preview.files[1].changes?.added.count == 13 && preview.files[1].changes?.foreignKept == 1)
    #expect(preview.files[0].before == HooksFileSide(exists: false, sha256: nil, ours: 0, legacy: 0))
    #expect(preview.files[0].after?.ours == 6)

    let outdated = try fixtureDocument("status-outdated")
    #expect(outdated.files[0].changes?.replaced == ["SessionStart"])
    #expect(outdated.legacyPythonShim == LegacyPythonShim(present: true, referenced: true))
    #expect(outdated.health == HooksHealth(shimObserved: 3, shimLastAt: 1761400000000, httpObserved: 41,
                                           httpLastAt: 1761400090000, unknownSids: 0))
    // expect (suma planu) ≠ jakiekolwiek before.sha256 — to nie ta sama wartość (K0-15a).
    #expect(!outdated.files.contains { $0.before?.sha256 == outdated.expect })

    let broken = try fixtureDocument("status-broken")
    #expect(broken.error?.kind == "refusal" && broken.error?.path == "/HOME/.claude/settings.local.json")
    #expect(broken.server == HooksServer(ok: false, url: "http://127.0.0.1:47823", state: "none"))
    #expect(broken.health == nil && broken.legacyPythonShim == LegacyPythonShim(present: false, referenced: false))

    let bad = try fixtureDocument("install-error-bad-json")
    #expect(bad.error == DaemonCLIErrorInfo(kind: "bad-json", code: "syntax",
                                            message: "uszkodzony JSON w /HOME/.claude/settings.json: SyntaxError",
                                            path: "/HOME/.claude/settings.json", hint: nil))
    #expect(bad.server == nil)

    let un = try fixtureDocument("uninstall-uninstalled")
    #expect(un.backups.allSatisfy { $0.hasPrefix("/HOME/.modular-context/dock/backups/") && $0.hasSuffix(".bak") })
    #expect(un.files[0].after == HooksFileSide(exists: false, sha256: nil, ours: 0, legacy: nil))
    #expect(un.health == nil && un.legacyPythonShim == nil)          // pola tylko `status`
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func configGetZPlikuWzorcowego() throws {
    let c = try ConfigDocument.decode(fixtureData("config-get"))
    #expect(c.action == "get" && c.result == .ok && c.exitCode == 0)
    #expect(c.restartRequired == false && c.via == "file" && c.keys.isEmpty && c.warnings.isEmpty && c.error == nil)
    let v = try #require(c.config)
    #expect(v.ownerName == "Tadeusz" && v.language == "pl")
    #expect(v.voiceBackend == "auto" && v.appleServerConsent == false && v.daemonTranscription == false)
    #expect(v.routinesEnabled == true)
    #expect(v.bins.keys.sorted() == ["claude", "codex", "ffmpeg", "whisper"])
    #expect(v.bins["claude"] == ConfigBin(path: "/HOME/.local/bin/claude", ok: true, source: "settings"))
    #expect(v.bins["codex"] == ConfigBin(path: "/HOME/bin/codex", ok: false, source: "settings"))
    #expect(v.nodePath == "/opt/homebrew/bin/node")
    #expect(v.tasks == ConfigTasks(version: 1, maxConcurrent: 2, perHour: 12, maxMinutes: 60, decisionTimeoutMin: 30))
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func nieznanePolaWPlikachWzorcowychIgnorowane() throws {
    for n in hooksFixtureNames where n != "config-get" {
      var o = try jsonDict(try fixtureData(n))
      let before = try HooksDocument.decode(object: o)
      o["przyszlePole"] = ["a": [1, 2, 3]]
      if o["launcher"] is [String: Any] { setNested(&o, ["launcher", "nowe"], true) }
      if (o["files"] as? [Any])?.isEmpty == false { setNested(&o, ["files", "0", "nowe"], "x") }
      if o["error"] is [String: Any] { setNested(&o, ["error", "nowe"], 1) }
      #expect(try HooksDocument.decode(serialized(o)) == before, "\(n)")
    }
  }

  // MARK: przypadki syntetyczne (bez core)

  @Test func statusOKSyntetycznyDekodujeSie() throws {
    let d = try HooksDocument.decode(Data(statusOKJSON.utf8))
    #expect(d.command == .status && d.result == .ok && d.exitCode == 0 && d.dryRun == false)
    #expect(d.expect == "eb90a2550112c82574011a9cd7ae484ec16ad833c551ecb4459aa1d5d37d2bdc")
    #expect(d.launcher == HooksLauncher(path: "/HOME/.modular-context/dock/dock-hook.sh", status: .unchanged,
                                        node: fixtureNode, nodeOk: true,
                                        shim: "/HOME/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs",
                                        shimOk: true))
    #expect(d.server == HooksServer(ok: true, url: "http://127.0.0.1:47823", state: "ok"))
    #expect(d.claude == HooksClaude(path: "/HOME/.local/bin/claude", version: "2.1.310", minOk: true))
    #expect(d.files.count == 1 && d.files[0].status == .unchanged && d.files[0].diff == nil && d.files[0].reformat == false)
    // Końcowe `\n` (jeden dokument na stdout, §2.5).
    #expect(try HooksDocument.decode(Data((statusOKJSON + "\n").utf8)) == d)
  }

  @Test func nullIBrakWPolachOpcjonalnych() throws {
    var o = try jsonDict(statusOKJSON)
    for k in ["expect", "launcher", "server", "claude", "health", "legacyPythonShim", "restartSessions", "dryRun"] { o[k] = NSNull() }
    var d = try HooksDocument.decode(serialized(o))
    #expect(d.expect == nil && d.launcher == nil && d.server == nil && d.claude == nil && d.health == nil)
    #expect(d.legacyPythonShim == nil && d.restartSessions == nil && d.dryRun == nil)
    for k in ["expect", "launcher", "server", "claude", "health", "legacyPythonShim", "restartSessions", "dryRun",
              "warnings", "codexTrustInvalidated", "command"] { o.removeValue(forKey: k) }
    d = try HooksDocument.decode(serialized(o))
    #expect(d.warnings.isEmpty && d.command == nil && d.codexTrustInvalidated == nil)
    // Pola opcjonalne wewnątrz obiektów: launcher.node/shim, claude.* (TS: string | null).
    o = try jsonDict(statusOKJSON)
    setNested(&o, ["launcher", "node"], NSNull())
    setNested(&o, ["launcher", "status"], nil)
    setNested(&o, ["claude", "version"], NSNull())
    setNested(&o, ["claude", "minOk"], NSNull())
    setNested(&o, ["files", "0", "changes"], nil)
    d = try HooksDocument.decode(serialized(o))
    #expect(d.launcher?.node == nil && d.launcher?.status == nil && d.claude?.version == nil && d.claude?.minOk == nil)
    #expect(d.files[0].changes == nil)
  }

  /// `warnings[].path` (agent-link `edited`): plik ostrzeżenia bez wnioskowania z komunikatu; brak pola = nil.
  @Test func ostrzezenieNiesieSciezkePliku() throws {
    var o = try jsonDict(statusOKJSON)
    o["warnings"] = [["code": "edited", "message": "kept", "path": "/HOME/.local/bin/modularos"], ["code": "edited", "message": "kept"]]
    let d = try HooksDocument.decode(serialized(o))
    #expect(d.warnings.map(\.path) == ["/HOME/.local/bin/modularos", nil])
  }

  @Test func schemaInnaNiz1ToOsobnyBlad() throws {
    var o = try jsonDict(statusOKJSON)
    o["schema"] = 2
    o["result"] = "coś-nowego"                                      // dokument innej wersji ma prawo mieć inne pola
    #expect(decodeError(try serialized(o)) == .schema(2))
    o.removeValue(forKey: "schema")
    #expect(decodeError(try serialized(o)) == .schema(nil))
    o["schema"] = "1"
    #expect(decodeError(try serialized(o)) == .schema(nil))
    o["schema"] = true
    #expect(decodeError(try serialized(o)) == .schema(nil))
  }

  @Test func niePrzyjmujeCzegosCoNieJestObiektemJSON() {
    for s in ["", "BŁĄD: nieoczekiwany błąd\n", "[1,2]", "null", "42", "{\"schema\":1", "ostrzeżenie\n{\"schema\":1}"] {
      #expect(decodeError(Data(s.utf8)) == .notJSON, "\(s)")
    }
  }

  @Test func scisleTypyISlowniki() throws {
    let cases: [([String], Any?, DaemonJSONError)] = [
      (["result"], "installed-ish", .badValue("result")),
      (["result"], nil, .missing("result")),
      (["result"], NSNull(), .missing("result")),
      (["exitCode"], "0", .badValue("exitCode")),
      (["exitCode"], 0.5, .badValue("exitCode")),
      (["exitCode"], true, .badValue("exitCode")),
      (["exitCode"], nil, .missing("exitCode")),
      (["command"], "doctor", .badValue("command")),
      (["dryRun"], 0, .badValue("dryRun")),
      (["expect"], "ABC", .badValue("expect")),
      (["expect"], String(repeating: "A", count: 64), .badValue("expect")),
      (["expect"], 12, .badValue("expect")),
      (["files"], nil, .missing("files")),
      (["files"], ["x"], .badValue("files[0]")),
      (["files", "0", "status"], "moved", .badValue("files[0].status")),
      (["files", "0", "status"], nil, .missing("files[0].status")),
      (["files", "0", "path"], 7, .badValue("files[0].path")),
      (["files", "0", "diff"], ["-a"], .badValue("files[0].diff")),
      (["files", "0", "before", "exists"], 1, .badValue("files[0].before.exists")),
      (["files", "0", "changes", "added"], [1], .badValue("files[0].changes.added[0]")),
      (["launcher", "nodeOk"], 1, .badValue("launcher.nodeOk")),
      (["launcher", "shimOk"], nil, .missing("launcher.shimOk")),
      (["launcher", "status"], "edited", .badValue("launcher.status")),
      (["launcher"], "x", .badValue("launcher")),
      (["server", "ok"], "true", .badValue("server.ok")),
      (["server", "url"], nil, .missing("server.url")),
      (["claude", "minOk"], "tak", .badValue("claude.minOk")),
      (["summary"], nil, .missing("summary")),
      (["backups"], nil, .missing("backups")),
      (["backups"], [1], .badValue("backups[0]")),
      (["warnings"], [["message": "bez kodu"]], .missing("warnings[0].code")),
      (["health", "shim", "observed"], "3", .badValue("health.shim.observed")),
      (["error"], ["kind": "refusal"], .missing("error.code")),
      (["error"], ["kind": "refusal", "code": "duplicate-set", "hint": "hooks uninstall"], .badValue("error.hint")),
      (["error"], ["kind": "refusal", "code": "duplicate-set", "hint": ["hooks", 1]], .badValue("error.hint[1]")),
    ]
    for (path, value, want) in cases {
      var o = try jsonDict(statusOKJSON)
      setNested(&o, path, value)
      #expect(decodeError(try serialized(o)) == want, "\(path.joined(separator: ".")) = \(String(describing: value))")
    }
  }

  @Test func wszystkieWartosciSlownikowPrzechodza() throws {
    for r in HooksResult.allCases {
      var o = try jsonDict(statusOKJSON)
      o["result"] = r.rawValue
      #expect(try HooksDocument.decode(serialized(o)).result == r)
    }
    for s in HooksFileStatus.allCases {
      var o = try jsonDict(statusOKJSON)
      setNested(&o, ["files", "0", "status"], s.rawValue)
      #expect(try HooksDocument.decode(serialized(o)).files[0].status == s)
    }
    for s in HooksLauncherStatus.allCases {
      var o = try jsonDict(statusOKJSON)
      setNested(&o, ["launcher", "status"], s.rawValue)
      #expect(try HooksDocument.decode(serialized(o)).launcher?.status == s)
    }
    // Kody wyjścia przypisane wynikom (§2.2, §2.6; błąd użycia = `error` z kodem 2, `render.ts`).
    #expect(HooksResult.ok.allowedExitCodes == [0] && HooksResult.outdated.allowedExitCodes == [1])
    #expect(HooksResult.refused.allowedExitCodes == [2] && HooksResult.error.allowedExitCodes == [1, 2, 3])
  }

  @Test func dokumentBleduUzyciaZCommandNull() throws {
    let text = #"{"schema":1,"command":null,"dryRun":false,"result":"error","exitCode":2,"expect":null,"files":[],"launcher":null,"server":null,"claude":null,"error":{"kind":"usage","code":"usage","message":"nieznana flaga","path":null,"hint":null},"summary":"nieznana flaga","backups":[],"warnings":[],"restartSessions":false,"codexTrustInvalidated":false}"#
    let d = try HooksDocument.decode(Data(text.utf8))
    #expect(d.command == nil && d.result == .error && d.exitCode == 2)
    #expect(d.error == DaemonCLIErrorInfo(kind: "usage", code: "usage", message: "nieznana flaga"))
  }

  // MARK: config (bez core)

  @Test func configBladZConfigIViaNull() throws {
    let text = #"{"schema":1,"command":"config","action":"set","result":"refused","exitCode":2,"config":null,"restartRequired":false,"via":null,"keys":["bins.claude"],"warnings":[],"error":{"kind":"refusal","code":"daemon-running","message":"zatrzymaj demona","key":null}}"#
    let c = try ConfigDocument.decode(Data(text.utf8))
    #expect(c.action == "set" && c.result == .refused && c.exitCode == 2 && c.config == nil && c.via == nil)
    #expect(c.keys == ["bins.claude"])
    #expect(c.error == DaemonCLIErrorInfo(kind: "refusal", code: "daemon-running", message: "zatrzymaj demona"))
    #expect(ConfigResult.refused.allowedExitCodes.contains(c.exitCode))
  }

  @Test func configWidokOdpornyNaBrakiINowePola() throws {
    // GET /api/config (D5 v2 §8.4): owner null, bins bez części kluczy, bez tasks, nowe pola.
    let body = #"{"owner":null,"language":"en","voice":{"backend":"whisper","appleServerConsent":true,"daemonTranscription":true,"nowe":1},"routines":{"enabled":false},"bins":{"claude":{"path":null,"ok":false,"source":"settings"}},"nodePath":null,"przyszle":{"x":1}}"#
    let v = try DaemonConfigView.decode(Data(body.utf8))
    #expect(v == DaemonConfigView(ownerName: nil, language: "en", voiceBackend: "whisper", appleServerConsent: true,
                                  daemonTranscription: true, routinesEnabled: false,
                                  bins: ["claude": ConfigBin(path: nil, ok: false, source: "settings")]))
    #expect(try DaemonConfigView.decode(Data(#"{"owner":{"name":null}}"#.utf8)).ownerName == nil)
    // Typy nadal ściśle.
    #expect(throws: DaemonJSONError.badValue("routines.enabled")) {
      try DaemonConfigView.decode(Data(#"{"routines":{"enabled":"tak"}}"#.utf8))
    }
    #expect(throws: DaemonJSONError.missing("bins.claude.ok")) {
      try DaemonConfigView.decode(Data(#"{"bins":{"claude":{"path":"/x"}}}"#.utf8))
    }
    #expect(throws: DaemonJSONError.badValue("command")) {
      try ConfigDocument.decode(Data(#"{"schema":1,"command":"hooks","result":"ok","exitCode":0}"#.utf8))
    }
    #expect(throws: DaemonJSONError.schema(2)) {
      try ConfigDocument.decode(Data(#"{"schema":2,"command":"config","result":"ok","exitCode":0}"#.utf8))
    }
    // Minimalny dokument: brak opcjonalnych → wartości domyślne.
    let m = try ConfigDocument.decode(Data(#"{"schema":1,"result":"ok","exitCode":0}"#.utf8))
    #expect(m == ConfigDocument(result: .ok, exitCode: 0))
  }

  @Test func bladDekodowaniaNieNiesieTresci() throws {
    var o = try jsonDict(statusOKJSON)
    setNested(&o, ["files", "0", "status"], "TAJNE /Users/jan/.claude/settings.json")
    let e = try #require(decodeError(try serialized(o)))
    #expect(!e.description.contains("TAJNE") && !e.description.contains("/Users/"))
    #expect(e.description == "bad-value(files[0].status)")
  }
}

// MARK: - trasy HTTP demona (K0-16a/b, WP1-A5, WP2-16)

func apiFixture(_ name: String) throws -> Data {
  let dir = try #require(apiFixturesDir)
  return try Data(contentsOf: dir.appendingPathComponent("\(name).json"))
}

/// Minimalne `/api/health` (kształt `api-health.json`, wartości syntetyczne) — przypadki bez `core`.
let healthJSON = #"""
{"ok":true,"serverInstanceId":"s1","build":"b1","viewers":{"legacyActive":false,"explicit":1},"pending":2,"uptimeMs":5000,
 "hooks":{"observed":7,"decided":1,"lastAt":1767225600000,"rejected":0,"passthrough":0,"hosted":0,
   "shim":{"observed":5,"lastAt":1767225600000},"http":{"observed":2,"lastAt":null,"unknownSids":0}},
 "sessions":{"count":3,"rev":9},"mode":"daemon",
 "routines":{"enabled":true,"due":2,"open":1,"history":4,"routines":5,
   "detector":{"state":"idle","runs24h":1,"lastOkAt":1767225600000,"lastError":null},"skipped":{"interval":2}},
 "daemon":{"pid":4242,"instanceId":"i1","version":"0.1.0","dockdSHA256":"<sha256>","startedAt":1767225600000},
 "hosts":2,"hostList":[{"hostId":"h1","app":"obsidian","pid":100,"slot":0,"terminals":3},
   {"hostId":"h2","app":"moduleone","pid":200,"slot":0,"terminals":0}],
 "tcc":{"terminal":"ok"},"claude":{"path":"/HOME/bin/claude","version":"2.1.310","minOk":true}}
"""#

func apiDecodeError<T>(_ f: () throws -> T) -> DaemonJSONError? {
  do { _ = try f(); return nil } catch { return error as? DaemonJSONError }
}

@Suite struct DaemonAPITests {
  // MARK: 4 pliki wzorcowe tras (z MO_CORE na kopię wp1/A5: 12 + 4)

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func czteryPlikiTrasDekodujaSie() throws {
    let dir = try #require(apiFixturesDir)
    let present = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("api-") && $0.hasSuffix(".json") })
    #expect(present == Set(apiFixtureNames.map { "\($0).json" }), "pliki tras: \(present.sorted())")
    for n in apiFixtureNames { #expect(try decodeAPIFixture("\(n).json", apiFixture(n)), "\(n)") }
  }

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func apiHealthZPlikuWzorcowego() throws {
    let h = try APIHealth.decode(apiFixture("api-health"))
    #expect(h.ok && h.mode == "daemon" && h.pending == 0 && h.uptimeMs == 1000 && h.probe == nil)
    #expect(h.serverInstanceId == "<serverInstanceId>" && h.build == "<build>")
    #expect(h.viewersExplicit == 0 && h.viewersLegacyActive == false && h.sessionsCount == 0)
    #expect(h.sessionsCliOnly == 0)
    #expect(h.daemon == DaemonHealth(pid: 4242, instanceId: "<instanceId>", version: "<version>", dockdSHA256: "<sha256>",
                                     startedAt: 1767225600000))
    #expect(h.hooks == APIHooksStats(observed: 0, decided: 0, rejected: 0, passthrough: 0, hosted: 0, lastAt: nil,
                                     shim: APIChannelCounter(observed: 0), http: APIChannelCounter(observed: 0, unknownSids: 0)))
    // W12 (WP1-E11): liczby rutyn; puste w piaskownicy: hostList, lastOkAt/lastError.
    #expect(h.routines == APIRoutinesHealth(enabled: true, due: 1, open: 1, history: 0, routines: 3,
                                            detector: APIRoutineDetector(state: "idle", runs24h: 0), skipped: [:]))
    #expect(h.hosts == 0 && h.hostList.isEmpty && h.terminalHosts.isEmpty)
    #expect(h.tccTerminal == "not-checked")
    #expect(h.claude == HooksClaude(path: "/HOME/bin/claude", version: "2.1.310", minOk: true))
    // Ten sam kształt co `HealthInfo` nadzorcy (WP2-05).
    let info = try #require(HealthInfo.decode(apiFixture("api-health")))
    #expect(info.daemon == h.daemon && info.pending == h.pending && info.mode == h.mode)
  }

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func apiHealthProbeZPlikuWzorcowegoISondyDoctor() throws {
    let h = try APIHealth.decode(apiFixture("api-health-probe"))
    var base = h
    base.probe = nil
    #expect(base == (try APIHealth.decode(apiFixture("api-health"))), "?probe=1 = /api/health + probe")
    let p = try #require(h.probe)
    #expect(p.bins["claude"] == APIProbeBin(path: "/HOME/bin/claude", ok: true, source: "settings"))
    #expect(p.bins["codex"] == APIProbeBin(path: "/HOME/bin/brak-codex", ok: false))
    #expect(p.bins.keys.sorted() == ["claude", "codex", "ffmpeg", "whisper"])
    #expect(p.claudeAgentsOk == true && p.claudeAgentsLastSuccessAgeMs == 1000 && p.claudeAgentsCheck == nil)
    #expect(p.lockOk == true && p.lockPid == 4242)
    #expect(p.socketOk == true && p.socketIsSocket == true && p.socketMode == "0600")
    #expect(p.hostsCount == 0 && p.hostsList.isEmpty)
    #expect(p.portListening == true && p.port == 47900 && p.deep == nil)
    #expect(p.hooksClaude?.level == .warn && p.hooksCodex?.level == .info && p.launcher?.level == .warn)
    #expect(p.launcherNodeOk == false && p.launcherShimOk == false)
    #expect(p.legacyShimPy == APIProbe.LegacyShim(path: "/HOME/.modular-context/dock/dock-hook.py", present: false, referenced: false))
    #expect(p.voice == APIProbe.Voice(wav: true, page: false, modelPath: "/HOME/.cache/whisper/ggml-large-v3-turbo.bin",
                                      modelOk: true, backend: "auto", language: "pl"))
    #expect(p.claudeState == "found" && p.claudeVersion == "2.1.310" && p.claudeMin == "2.1.303" && p.claudeLoggedIn == true)
    #expect(p.claudeFlagsPresent && p.claudeFlagsMissing == [] && p.claudeFlagsRequired?.count == 5)
    #expect(p.config == APIProbe.Profile(ownerNameSet: true, language: "pl", voiceBackend: "auto", routinesEnabled: true))
    #expect(p.nodePath == APIProbe.NodePath(path: "/HOME/bin/node", source: "settings", bundle: false))
    // Linie `dockd doctor` 1:1 (doctor.ts `doctorLines`), z odstępstwem D3 §6.1 dla „hosty terminali” (INFO).
    let lines = p.doctorLines()
    #expect(lines.map(\.label) == ["bin claude", "bin codex", "bin whisper", "bin ffmpeg", "voice.wav", "claude.version",
                                   "claude.auth", "claude.flags", "claude agents --json", "lock", "host.sock",
                                   "hosty terminali", "port", "hooks.claude", "hooks.codex", "launcher", "nodePath",
                                   "tcc.terminal", "profil"])
    #expect(lines.map(\.level) == [.ok, .warn, .ok, .warn, .ok, .ok, .ok, .ok, .ok, .ok, .ok, .info, .ok, .warn, .info,
                                   .warn, .info, .info, .info])
    let byLabel = Dictionary(uniqueKeysWithValues: lines.map { ($0.label, $0.detail) })
    #expect(byLabel["bin codex"] == "/HOME/bin/brak-codex (brak albo niewykonywalny)")
    #expect(byLabel["claude.version"] == "2.1.310 (≥ 2.1.303)")
    #expect(byLabel["lock"] == "pid 4242" && byLabel["host.sock"] == "tryb 0600" && byLabel["port"] == "47900 nasłuchuje")
    #expect(byLabel["hosty terminali"] == "żaden host nie jest podłączony")
    #expect(byLabel["claude agents --json"] == "odpowiada (ostatni sukces 1 s temu)")
    #expect(byLabel["profil"] == "imię właściciela: ustawione; język: pl; voice.backend: auto; rutyny: włączone")
    #expect(byLabel["launcher"]?.hasPrefix("brak /HOME/.modular-context/dock/dock-hook.sh") == true)
  }

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func apiCapabilitiesIAgentsZPlikowWzorcowych() throws {
    let c = try APICapabilities.decode(apiFixture("api-capabilities"))
    #expect(c.ok && c.protocolVersion == 1 && c.mode == "daemon" && c.serverInstanceId == "<serverInstanceId>")
    #expect(c.leaseMs == 20000 && c.terminalDialogs == true)
    // K0-22d: commander ma `voice` i `transcriptionWav` także bez planera.
    #expect(c.commander == APICommander(name: "Glauka", plannerAvailable: true, directAvailable: true, transcription: false,
                                        transcriptionWav: true, voiceBackend: "auto", voiceLanguage: "pl"))
    #expect(c.routinesAvailable == true && c.routinesVersion == 1 && c.routinesImport == false)
    #expect(c.inputTerminalSend == true && c.inputPeerGuard == true)
    #expect(c.tasks == nil)                                          // sekcja zadań D1 dochodzi w WP1-D7/D8
    // `busySnapshot` (WP2-05) na tych samych plikach: bez `tasks` = 0 zadań.
    let busy = BusySnapshot.from(capabilities: try apiFixture("api-capabilities"), health: try apiFixture("api-health"))
    #expect(busy == BusySnapshot(tasksRunning: 0, pending: 0, reachable: true))

    let a = try APIAgents.decode(apiFixture("api-agents"))
    #expect(a.now == 1767225601000 && a.build == "<build>" && a.agentCount == 0 && a.settledCount == 0 && a.hidden == 0)
    #expect(a.netOnline == nil && a.netTarget == "api.anthropic.com" && a.netCheckedAt == 1767225600000)
    #expect(a.netOutages == 0 && !a.netOutageOpen && a.netStalled == 0 && a.ownerIdleMs == nil)
    #expect(a.judgeQueued == 0 && a.judgeRunning == 0 && a.judgeCallsLastHour == 0 && a.judgeCapPerHour == 60)
    #expect(a.commander == c.commander, "/api/agents.commander = /api/capabilities.commander")
    #expect(a.routinesEnabled == true && a.routinesOpen == 1 && a.routinesDue == 1 && a.routinesRunning == 0)
    #expect(a.monitorOnly == true && a.tasks == nil)
    // W12: te same liczby w /api/health i znaczniku /api/agents.
    let h = try APIHealth.decode(apiFixture("api-health"))
    #expect(h.routines?.due == a.routinesDue && h.routines?.open == a.routinesOpen)
  }

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func nieznanePolaWPlikachTrasIgnorowane() throws {
    for n in apiFixtureNames {
      var o = try jsonDict(try apiFixture(n))
      o["przyszlePole"] = ["x": [1, "a"]]
      if o["daemon"] is [String: Any] { setNested(&o, ["daemon", "nowe"], true) }
      if o["probe"] is [String: Any] { setNested(&o, ["probe", "nowaSonda"], ["level": "ok"]) }
      if o["net"] is [String: Any] { setNested(&o, ["net", "nowe"], 1) }
      let data = try serialized(o)
      switch n {
      case "api-capabilities": #expect(try APICapabilities.decode(data) == APICapabilities.decode(apiFixture(n)), "\(n)")
      case "api-agents": #expect(try APIAgents.decode(data) == APIAgents.decode(apiFixture(n)), "\(n)")
      default: #expect(try APIHealth.decode(data) == APIHealth.decode(apiFixture(n)), "\(n)")
      }
    }
  }

  // MARK: przypadki syntetyczne (bez core)

  @Test func healthSyntetycznyHostyIRutyny() throws {
    let h = try APIHealth.decode(Data(healthJSON.utf8))
    #expect(h.pending == 2 && h.hooks?.observed == 7 && h.hooks?.shim?.observed == 5 && h.hooks?.http?.lastAt == nil)
    #expect(h.routines?.skipped == ["interval": 2] && h.routines?.detector?.lastOkAt == 1767225600000)
    #expect(h.hostList.count == 2 && h.terminalHosts.map(\.app) == ["obsidian"])   // host moduleONE poza listą terminali
    #expect(h.hostList[1].isModuleONE && h.hostList[0].terminals == 3)
    // Demon bez W12 (przed WP1-E11) i bez `claude` (przed pierwszym wyszukiwaniem, K0-15e): pola opcjonalne.
    var o = try jsonDict(healthJSON)
    o.removeValue(forKey: "routines")
    o["claude"] = NSNull()
    o["hostList"] = NSNull()
    let old = try APIHealth.decode(serialized(o))
    #expect(old.routines == nil && old.claude == nil && old.hostList.isEmpty)
    #expect(try APIHealth.decode(Data(#"{"ok":false}"#.utf8)) == APIHealth(ok: false))
  }

  @Test func healthScisleTypy() throws {
    let cases: [([String], Any?, DaemonJSONError)] = [
      (["ok"], nil, .missing("ok")),
      (["ok"], 1, .badValue("ok")),
      (["pending"], "0", .badValue("pending")),
      (["daemon", "pid"], 0, .badValue("daemon.pid")),
      (["daemon", "pid"], true, .badValue("daemon.pid")),
      (["daemon", "version"], 1, .badValue("daemon.version")),
      (["routines", "due"], true, .badValue("routines.due")),
      (["routines", "skipped"], ["interval": "x"], .badValue("routines.skipped.interval")),
      (["routines", "detector", "state"], nil, .missing("routines.detector.state")),
      (["hooks", "shim", "observed"], "5", .badValue("hooks.shim.observed")),
      (["hostList"], [1], .badValue("hostList[0]")),
      (["hostList"], "x", .badValue("hostList")),
      (["probe"], ["hooksClaude": ["level": "bad", "detail": "x"]], .badValue("probe.hooksClaude.level")),
      (["probe"], ["claudeFlags": ["required": [], "missing": [1]]], .badValue("probe.claudeFlags.missing[0]")),
      (["probe"], ["lock": ["pid": 1]], .missing("probe.lock.ok")),
    ]
    for (path, value, want) in cases {
      var o = try jsonDict(healthJSON)
      setNested(&o, path, value)
      #expect(apiDecodeError { try APIHealth.decode(serialized(o)) } == want, "\(path.joined(separator: "."))")
    }
    #expect(apiDecodeError { try APIHealth.decode(Data("[1]".utf8)) } == .notJSON)
  }

  @Test func sondyDoctorSyntetyczne() throws {
    var p = APIProbe()
    p.bins["claude"] = APIProbeBin(path: nil, ok: false, source: "default")
    p.claudeState = "found"
    p.claudeVersion = "2.1.200"
    p.claudeMinOk = false
    p.claudeMin = "2.1.303"
    p.claudeLoggedIn = false
    p.claudeFlagsPresent = true
    p.claudeFlagsMissing = nil
    p.claudeAgentsOk = false
    p.claudeAgentsCheck = APIProbe.Check(ok: false, error: "ETIMEDOUT")
    p.hostsCount = 1
    p.hostsList = [APIHostSummary(app: "moduleone", pid: 1, slot: 0, terminals: 0)]
    p.deep = APIProbe.Deep(ok: true, ms: 812)
    p.tccTerminal = "denied"
    p.legacyShimPy = APIProbe.LegacyShim(path: "/HOME/x/dock-hook.py", present: false, referenced: true)
    let l = p.doctorLines()
    let d = Dictionary(uniqueKeysWithValues: l.map { ($0.label, $0) })
    #expect(d["bin claude"] == DoctorLine(level: .fail, label: "bin claude", detail: "nie znaleziono (wyszukana — brak bins.claude w settings.json)"))
    #expect(d["claude.version"]?.level == .warn && d["claude.version"]?.detail == "2.1.200 < 2.1.303 — zaktualizuj Claude Code (claude update)")
    #expect(d["claude.auth"]?.level == .fail)
    #expect(d["claude.flags"]?.level == .info)                         // missing: null = nie da się ustalić
    #expect(d["claude agents --json"]?.detail == "błąd: ETIMEDOUT")
    #expect(d["hosty terminali"]?.level == .info)                      // sam host moduleONE nie liczy się (D3 §6.1)
    #expect(d["claude -p (deep)"]?.detail == "812 ms")
    #expect(d["tcc.terminal"]?.level == .warn)
    #expect(d["stary shim Pythona"]?.detail.contains("(brak pliku) — wskazywany przez hooki") == true)
    #expect(d["lock"] == nil && d["port"] == nil && d["profil"] == nil)  // sekcji nie ma w JSON — bez linii
    // Host terminali obok hosta moduleONE.
    p.hostsList.append(APIHostSummary(app: "obsidian", pid: 77, slot: 0, terminals: 2))
    #expect(p.doctorLines().first { $0.label == "hosty terminali" } == DoctorLine(level: .ok, label: "hosty terminali", detail: "obsidian pid 77 (2 term.)"))
    // `claudeFlags.missing: null` z JSON (piaskownica A5 przed `--help`) = nie da się ustalić, nie „komplet flag”.
    let flagsJSON = #"{"ok":true,"probe":{"claude":{"state":"found","version":"2.1.310","minOk":true,"min":"2.1.303","loggedIn":true},"claudeFlags":{"required":["--name"],"missing":null}}}"#
    let decoded = try #require(try APIHealth.decode(Data(flagsJSON.utf8)).probe)
    #expect(decoded.claudeFlagsPresent && decoded.claudeFlagsMissing == nil)
    #expect(decoded.doctorLines().first { $0.label == "claude.flags" }?.level == .info)
    // Głos: backend bez demona.
    p.voice = APIProbe.Voice(wav: false, backend: "speech-device")
    #expect(p.doctorLines().first { $0.label == "voice.wav" }?.detail == "nieużywany: voice.backend=speech-device (demon nie transkrybuje)")
  }

  @Test func capabilitiesZadaniaD1IAliasBridge() throws {
    let text = #"{"ok":true,"bridge":{"leaseMs":15000,"terminalDialogs":false},"tasks":{"available":false,"reason":"not-logged-in","claude":{"found":true,"version":"2.1.310","loggedIn":false,"belowVerified":true},"running":1,"maxConcurrent":3,"capturesDir":"/HOME/x"}}"#
    let c = try APICapabilities.decode(Data(text.utf8))
    #expect(c.leaseMs == 15000 && c.terminalDialogs == false && c.commander == nil)
    #expect(c.tasks == APITasks(available: false, reason: "not-logged-in", running: 1, maxConcurrent: 3, claudeFound: true,
                                claudeVersion: "2.1.310", claudeLoggedIn: false, claudeBelowVerified: true))
    #expect(apiDecodeError { try APICapabilities.decode(Data(#"{"ok":true,"tasks":{"reason":null}}"#.utf8)) } == .missing("tasks.available"))
    #expect(apiDecodeError { try APICapabilities.decode(Data(#"{"protocol":1}"#.utf8)) } == .missing("ok"))
  }

  @Test func agentsTylkoLiczbyBezTytulow() throws {
    let text = #"{"now":1,"agents":[{"id":"c:1","name":"Tajny tytuł zadania Kowalski","where":"zadanie · projekt-x"}],"net":{"online":false,"target":"api.anthropic.com","checkedAt":5,"outages":[{"from":1,"to":2},{"from":3,"to":null}],"stalled":["c:1"]},"owner":{"idleMs":1234},"settled":[{"id":"x","title":"Pytanie o umowę"}],"routines":{"rev":1,"enabled":false,"open":0,"due":["rt_aaaaaaaaaaaa:2026-01-01","rt_bbbbbbbbbbbb:2026-01-01"],"running":["rt_aaaaaaaaaaaa"]},"tasks":{"available":true,"reason":null,"running":1,"max":3}}"#
    let a = try APIAgents.decode(Data(text.utf8))
    #expect(a.agentCount == 1 && a.settledCount == 1 && a.netOnline == false && a.netOutages == 2 && a.netOutageOpen)
    #expect(a.netStalled == 1 && a.ownerIdleMs == 1234 && a.routinesDue == 2 && a.routinesRunning == 1 && a.routinesEnabled == false)
    #expect(a.tasks == APITasks(available: true, running: 1, maxConcurrent: 3))
    let dump = String(describing: a)
    for w in ["Tajny", "Kowalski", "projekt-x", "umowę", "rt_aaaa"] { #expect(!dump.contains(w), "\(w)") }
    #expect(apiDecodeError { try APIAgents.decode(Data(#"{"agents":{}}"#.utf8)) } == .badValue("agents"))
    #expect(apiDecodeError { try APIAgents.decode(Data(#"{"net":{"online":"tak"}}"#.utf8)) } == .badValue("net.online"))
    #expect(try APIAgents.decode(Data("{}".utf8)) == APIAgents())
  }
}
