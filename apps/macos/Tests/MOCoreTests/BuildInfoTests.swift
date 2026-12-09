// BuildInfoTests (D3 v2 §14.2, §2.5; K0-08, K0-08a; D4 v2 §5.6; WP2-16): `BUILDINFO.json` z kluczami K0-08
// (+ `daemonVersion` K0-08a), nieznane klucze ignorowane, brak pliku → „nieznany build” bez awarii, złe typy →
// błąd z nazwą klucza; wiersz Stanu „wersja demona = wersja w bundlu” (`DaemonBundleMatch`, pkt 14 „Do poprawy”).
import Foundation
import Testing
@testable import MOCore

private let sha = "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78"

/// Plik w kształcie D4 v2 §5.6 + `daemonVersion` (K0-08a).
private let buildInfoJSON = """
{"moduleONECommit":"1a2b3c4d5e6f-dirty","daemonCommit":"9f8e7d6c5b4a","dockdSHA256":"\(sha)","nodeVersion":"24.22.1",
 "sparkleVersion":"2.10.1","buildNumber":42,"daemonVersion":"0.1.0"}
"""

private func tempDir() throws -> URL {
  let u = FileManager.default.temporaryDirectory.appendingPathComponent("mo-wp2-16-buildinfo-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
  return u
}

@Suite struct BuildInfoTests {
  @Test func kluczeK0_08IDaemonVersion() throws {
    let b = try BuildInfo.decode(Data(buildInfoJSON.utf8))
    #expect(b == BuildInfo(moduleONECommit: "1a2b3c4d5e6f-dirty", daemonCommit: "9f8e7d6c5b4a", dockdSHA256: sha,
                           nodeVersion: "24.22.1", sparkleVersion: "2.10.1", buildNumber: 42, daemonVersion: "0.1.0"))
    #expect(b.missingKeys.isEmpty)
    #expect(BuildInfo.keys == ["moduleONECommit", "daemonCommit", "dockdSHA256", "nodeVersion", "sparkleVersion", "buildNumber"])
    #expect(b.summary == "build 42 · moduleONE 1a2b3c4d5e6f-dirty · demon 0.1.0 (9f8e7d6c5b4a) · dockd ce38b4e3 · node 24.22.1 · Sparkle 2.10.1")
  }

  @Test func przykladD4BezDaemonVersionINieznaneKlucze() throws {
    // D4 v2 §5.6 (sześć kluczy) + klucze spoza listy — ignorowane; brak `daemonVersion` widoczny w `missingKeys`.
    let text = #"{"moduleONECommit":"abc","daemonCommit":"def","dockdSHA256":"\#(sha.uppercased())","nodeVersion":"24.22.1","sparkleVersion":"2.10.1","buildNumber":1,"MOCommit":"x","przyszly":{"a":1}}"#
    let b = try BuildInfo.decode(Data(text.utf8))
    #expect(b.buildNumber == 1 && b.dockdSHA256 == sha)          // suma po odczycie małymi literami
    #expect(b.missingKeys == ["daemonVersion"])
    let empty = try BuildInfo.decode(Data("{}".utf8))
    #expect(empty == BuildInfo() && empty.missingKeys.count == 7)
    #expect(empty.summary == "build ? · moduleONE ? · demon ? (?) · dockd ? · node ? · Sparkle ?")
    // Pusty napis i null = brak.
    #expect(try BuildInfo.decode(Data(#"{"nodeVersion":"  ","daemonVersion":null}"#.utf8)) == BuildInfo())
  }

  @Test func usbDisplayPkgWPakiecie() throws {
    // WP-PAKIET P-5 (zmiana K0-08c): ósmy klucz; brak nie trafia do missingKeys (starsze buildy).
    let z = String(buildInfoJSON.dropLast(1)) + #", "usbDisplayPkg":"1.2.0"}"#
    let b = try BuildInfo.decode(Data(z.utf8))
    #expect(b.usbDisplayPkg == "1.2.0" && !b.driverNotBundled && b.missingKeys.isEmpty)
    #expect(b.summary.hasSuffix(" · Sparkle 2.10.1 · UsbDisplay 1.2.0"))
    let bez = try BuildInfo.decode(Data(#"{"buildNumber":7,"usbDisplayPkg":"none"}"#.utf8))
    #expect(bez.usbDisplayPkg == BuildInfo.noDriver && bez.driverNotBundled && BuildInfo.noDriver == "none")
    #expect(bez.summary.hasSuffix(" · UsbDisplay none"))
    #expect(BuildInfo.usbDisplayPkgKey == "usbDisplayPkg")
    let stary = try BuildInfo.decode(Data(buildInfoJSON.utf8))
    #expect(stary.usbDisplayPkg == nil && !stary.driverNotBundled && !stary.summary.contains("UsbDisplay"))
    #expect(throws: BuildInfoError.badValue("usbDisplayPkg")) { try BuildInfo.decode(Data(#"{"usbDisplayPkg":false}"#.utf8)) }
  }

  @Test func zleTypyToBladZNazwaKlucza() {
    let cases: [(String, BuildInfoError)] = [
      (#"{"buildNumber":"42"}"#, .badValue("buildNumber")),
      (#"{"buildNumber":true}"#, .badValue("buildNumber")),
      (#"{"buildNumber":-1}"#, .badValue("buildNumber")),
      (#"{"buildNumber":1.5}"#, .badValue("buildNumber")),
      (#"{"dockdSHA256":"abc"}"#, .badValue("dockdSHA256")),
      (#"{"dockdSHA256":"\#(String(repeating: "g", count: 64))"}"#, .badValue("dockdSHA256")),
      (#"{"nodeVersion":24}"#, .badValue("nodeVersion")),
      (#"{"daemonVersion":["0.1.0"]}"#, .badValue("daemonVersion")),
      ("[1]", .notJSON),
      ("", .notJSON),
      ("BUILD 42", .notJSON),
    ]
    for (text, want) in cases {
      #expect(throws: want, "\(text)") { try BuildInfo.decode(Data(text.utf8)) }
    }
  }

  @Test func brakPlikuToNieznanyBuildBezAwarii() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let none = BuildInfoLoad.load(resourcesDirectory: dir)
    #expect(none == .missing && none.info == nil)
    #expect(none.summary == "nieznany build" && none.stateName == "missing")
    #expect(BuildInfoLoad.load(resourcesDirectory: nil) == .missing)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir.appendingPathComponent("nie-ma")) == .missing)

    let file = dir.appendingPathComponent(BUILDINFO_FILE)
    try Data("nie json".utf8).write(to: file)
    let bad = BuildInfoLoad.load(resourcesDirectory: dir)
    #expect(bad == .unreadable("not-json"))
    #expect(bad.summary == "nieznany build (BUILDINFO.json: not-json)")
    try Data(#"{"buildNumber":"x"}"#.utf8).write(to: file)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("bad-value(buildNumber)"))
    try Data(repeating: 0x20, count: BuildInfoLoad.maxBytes + 1).write(to: file)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("too-big"))

    try Data(buildInfoJSON.utf8).write(to: file)
    let ok = BuildInfoLoad.load(resourcesDirectory: dir)
    #expect(ok.info?.buildNumber == 42 && ok.stateName == "loaded" && ok.summary.hasPrefix("build 42 · "))

    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("not-a-file"))
  }

  // MARK: K0-08a — demon kontra bundel

  @Test func wersjaDemonaZgodnaZBundlem() {
    let b = BuildInfo(dockdSHA256: sha, daemonVersion: "0.1.0")
    let d = DaemonHealth(pid: 4242, version: "0.1.0", dockdSHA256: sha.uppercased())
    #expect(DaemonBundleMatch.evaluate(buildInfo: b, daemon: d, reachable: true, childPID: 4242) == .match)
    #expect(DaemonBundleMatch.match.level == .ok)
    // Tryb deweloperski bez nadzorcy: bez kontroli pid.
    #expect(DaemonBundleMatch.evaluate(buildInfo: b, daemon: d, reachable: true, childPID: nil) == .match)
    // Tylko suma po obu stronach (stary BUILDINFO bez daemonVersion) — porównana wystarcza.
    #expect(DaemonBundleMatch.evaluate(buildInfo: BuildInfo(dockdSHA256: sha), daemon: d, reachable: true, childPID: 4242) == .match)
  }

  @Test func rozjazdInnyProcesIBrakDanych() {
    let b = BuildInfo(dockdSHA256: sha, daemonVersion: "0.1.0")
    let other = String(repeating: "0", count: 64)
    #expect(DaemonBundleMatch.evaluate(buildInfo: b, daemon: DaemonHealth(pid: 1, version: "0.2.0", dockdSHA256: sha),
                                       reachable: true, childPID: 1) == .mismatch(["version"]))
    let both = DaemonBundleMatch.evaluate(buildInfo: b, daemon: DaemonHealth(pid: 1, version: "0.2.0", dockdSHA256: other),
                                          reachable: true, childPID: 1)
    #expect(both == .mismatch(["version", "dockdSHA256"]) && both.level == .fail && both.logName == "mismatch(version,dockdSHA256)")
    // D3 §6.1: FAIL, gdy odpowiada inny proces niż dziecko nadzorcy (pierwszeństwo przed porównaniem wersji).
    let foreign = DaemonBundleMatch.evaluate(buildInfo: b, daemon: DaemonHealth(pid: 999, version: "0.1.0", dockdSHA256: sha),
                                             reachable: true, childPID: 4242)
    #expect(foreign == .otherProcess && foreign.level == .fail)
    #expect(DaemonBundleMatch.evaluate(buildInfo: b, daemon: nil, reachable: true, childPID: 4242) == .otherProcess)
    // Bundel bez BUILDINFO / bez pól demona → porównanie tylko po pid (założenie robocze pkt 14), INFO.
    let dev = DaemonBundleMatch.evaluate(buildInfo: nil, daemon: DaemonHealth(pid: 7), reachable: true, childPID: 7)
    #expect(dev == .noBuildInfo && dev.level == .info)
    #expect(DaemonBundleMatch.evaluate(buildInfo: BuildInfo(buildNumber: 3), daemon: DaemonHealth(pid: 7), reachable: true,
                                       childPID: 7) == .noBuildInfo)
    // Demon starszy niż K0-08a (bez version i dockdSHA256) → WARN.
    let silent = DaemonBundleMatch.evaluate(buildInfo: b, daemon: DaemonHealth(pid: 7), reachable: true, childPID: 7)
    #expect(silent == .daemonSilent && silent.level == .warn)
    let down = DaemonBundleMatch.evaluate(buildInfo: b, daemon: nil, reachable: false, childPID: 7)
    #expect(down == .unreachable && down.level == .info)
  }

  @Test(.enabled(if: apiFixturesDir != nil, apiFixturesMissing))
  func plikWzorcowyApiHealthNiesiePolaK0_08a() throws {
    // `/api/health.daemon` += `version`, `dockdSHA256` (K0-08a, WP1) — w pliku wzorcowym znormalizowane do `<…>`.
    let h = try APIHealth.decode(apiFixture("api-health"))
    let d = try #require(h.daemon)
    #expect(d.version == "<version>" && d.dockdSHA256 == "<sha256>" && d.pid == 4242)
    #expect(DaemonBundleMatch.evaluate(buildInfo: BuildInfo(dockdSHA256: sha, daemonVersion: "<version>"), daemon: d,
                                       reachable: true, childPID: 4242) == .mismatch(["dockdSHA256"]))
  }
}
