// Pierwsze uruchomienie gotowej aplikacji z obrazu .dmg: tryb z paczki (`InstallMode`), decyzja startu
// (`ReadyAppStart`), wykrycie instalacji ze źródeł (`SourceInstallCollision`) na prawdziwych plikach w katalogu
// tymczasowym, przepięcie z kopią i powrotem bajt w bajt (`SourceSwitchExecutor`), automat gestu (`SourceChoiceFlow`),
// plan odinstalowania. Scenariusz prawdziwej drogi: gest „use this app” → „Switch” przez automat, prawdziwy wykonawca
// i prawdziwy `DaemonCLI` z atrapą node (skrypt `/bin/sh`) w HOME z katalogu tymczasowego: hooki w tymczasowym
// `settings.json`, launcher na ten bundel, bez drugiej usługi. Nigdy prawdziwy node, dockd, claude ani launchctl.
import Foundation
import Testing
@testable import MOCore

private final class Pamiec: FlagStorage {
  var v: [String: Any] = [:]
  func object(forKey k: String) -> Any? { v[k] }
  func set(_ value: Any?, forKey k: String) { v[k] = value }
  func removeObject(forKey k: String) { v[k] = nil }
}

/// HOME testu: `~/.claude/settings.json`, opcjonalnie `~/.codex/hooks.json`, launcher instalacji ze źródeł.
private struct Mac {
  let home: String
  let paths: DockPaths
  /// Ten bundel (gotowa aplikacja) i bundel budowy ze źródeł.
  let app: String
  let source: String

  init(_ tag: String) throws {
    home = try makeTempDir("readyapp-\(tag)").resolvingSymlinksInPath().path
    paths = DockPaths(home: home)
    app = home + "/Applications/moduleONE.app"
    source = home + "/modularos/apps/macos/build/moduleONE.app"
    try FileManager.default.createDirectory(atPath: app + "/Contents/Resources/daemon", withIntermediateDirectories: true)
  }

  func write(_ rel: String, _ text: String, mode: Int = 0o644) throws {
    let p = home + "/" + rel
    try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: p))
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: p)
  }

  /// Instalacja ze źródeł: hooki w ustawieniach Claude Code (i Codexa) i launcher na bundel ze źródeł.
  func sourceInstall(codex: Bool = false, claude: Bool = true) throws {
    if claude {
      try write(".claude/settings.json", #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"MC_DOCK=2 /bin/sh "# + paths.launcher + #" --observe"}]}]}}"# + "\n")
    }
    if codex { try write(".codex/hooks.json", #"{"hooks":{"Stop":[{"command":"/bin/sh "# + paths.launcher + #""}]}}"# + "\n") }
    try write(".modular-context/dock/dock-hook.sh",
              HookLauncher.script(node: source + "/Contents/Helpers/node", shim: source + "/Contents/Resources/daemon/dock-hook.cjs"),
              mode: 0o600)
    try FileManager.default.createDirectory(atPath: home + "/modularos/.git", withIntermediateDirectories: true)
  }

  func probe(service: ServiceSeen = .none) -> SourceInstallProbe {
    SourceInstallProbe.gather(home: home, thisBundle: app, paths: paths, service: service, applications: [home + "/Applications"])
  }

  /// Bajty plików ustawień i launchera (nil = pliku nie ma).
  func snapshot() -> [String: Data?] {
    var out: [String: Data?] = [:]
    for rel in [".claude/settings.json", ".claude/settings.local.json", ".codex/hooks.json", ".modular-context/dock/dock-hook.sh",
                "Library/LaunchAgents/com.modular-context.dock.plist"] {
      out[rel] = FileManager.default.contents(atPath: home + "/" + rel)
    }
    return out
  }

  func modes() -> [String: Int] {
    var out: [String: Int] = [:]
    for rel in [".claude/settings.json", ".codex/hooks.json", ".modular-context/dock/dock-hook.sh"] {
      if let m = (try? FileManager.default.attributesOfItem(atPath: home + "/" + rel))?[.posixPermissions] as? Int { out[rel] = m }
    }
    return out
  }
}

/// Atrapa `dockd hooks install` po stronie wykonawcy: przepisuje launcher na ten bundel i dopisuje hook do ustawień.
private func fakeInstall(_ mac: Mac, fail: Bool = false) -> () -> String? {
  {
    if fail { return "refused" }
    let fm = FileManager.default
    let s = mac.home + "/.claude/settings.json"
    let old = fm.contents(atPath: s).map { String(decoding: $0, as: UTF8.self) } ?? "{}\n"
    try? Data((old.replacingOccurrences(of: "--observe", with: "--observe --agent claude")).utf8).write(to: URL(fileURLWithPath: s))
    try? Data(HookLauncher.script(node: mac.app + "/Contents/Helpers/node", shim: mac.app + "/Contents/Resources/daemon/dock-hook.cjs").utf8)
      .write(to: URL(fileURLWithPath: mac.paths.launcher))
    return nil
  }
}

private final class Launchctl: @unchecked Sendable {
  var calls: [[String]] = []
  var bootoutCode: Int32 = 0
  func run(_ a: [String]) -> Int32 { calls.append(a); return a.first == "bootout" ? bootoutCode : 0 }
}

private func executor(_ mac: Mac, install: @escaping () -> String?, lc: Launchctl = Launchctl(), root: String? = nil) -> SourceSwitchExecutor {
  SourceSwitchExecutor(root: root ?? mac.home + "/Library/Application Support/moduleONE/source-switch",
                       launchctl: lc.run, installHooks: install, uid: 501, stamp: { "20261122-120000" })
}

private func plan(_ mac: Mac, _ probe: SourceInstallProbe, codex: Bool = false) -> SourceSwitchPlan {
  SourceSwitchPlan.make(probe: probe, launcherPath: mac.paths.launcher,
                        previewFiles: [mac.home + "/.claude/settings.json"] + (codex ? [mac.home + "/.codex/hooks.json"] : []))
}

@Suite(.serialized) struct ReadyAppFirstRunTests {
  // MARK: BUILDINFO i tryb

  @Test func buildInfoZnacznikIOdcisk() throws {
    let tree = String(repeating: "ab", count: 20)
    let ok = try BuildInfo.decode(Data(#"{"exportTree":"\#(tree)","firstRunReady":true}"#.utf8))
    #expect(ok.exportTree == tree && ok.firstRunReady == true)
    #expect(try BuildInfo.decode(Data(#"{"firstRunReady":false}"#.utf8)).firstRunReady == false)
    #expect(try BuildInfo.decode(Data(#"{"moduleONECommit":"1a2b3c4d5e6f"}"#.utf8)).exportTree == nil)
    for (bad, key) in [(#"{"firstRunReady":"true"}"#, "firstRunReady"), (#"{"firstRunReady":1}"#, "firstRunReady"),
                       (#"{"exportTree":"1a2b"}"#, "exportTree"), (#"{"exportTree":"\#(tree.uppercased())"}"#, "exportTree")] {
      #expect(throws: BuildInfoError.badValue(key)) { try BuildInfo.decode(Data(bad.utf8)) }
    }
  }

  @Test func buildInfoZDyskuTylkoZwyklyPlik() throws {
    let dir = try makeTempDir("readyapp-bi")
    let f = dir.appendingPathComponent(BUILDINFO_FILE)
    let tree = String(repeating: "cd", count: 20)
    let good = try makeTempDir("readyapp-bi-cel").appendingPathComponent(BUILDINFO_FILE)
    try Data(#"{"exportTree":"\#(tree)","firstRunReady":true}"#.utf8).write(to: good)
    // dowiązanie do poprawnego pliku
    try FileManager.default.createSymbolicLink(atPath: f.path, withDestinationPath: good.path)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("not-a-file"))
    try FileManager.default.removeItem(at: f)
    // potok nazwany: odczyt nie wisi
    #expect(mkfifo(f.path, 0o600) == 0)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("not-a-file"))
    try FileManager.default.removeItem(at: f)
    // ponad limit
    try Data(repeating: 0x20, count: BuildInfoLoad.maxBytes + 1).write(to: f)
    #expect(BuildInfoLoad.load(resourcesDirectory: dir) == .unreadable("too-big"))
    try FileManager.default.removeItem(at: f)
    try FileManager.default.copyItem(at: good, to: f)
    let load = BuildInfoLoad.load(resourcesDirectory: dir)
    #expect(InstallMode.detect(isAppBundle: true, buildInfo: load) == .readyApp)
  }

  @Test func trybZPaczkiNieZDysku() {
    let tree = String(repeating: "ef", count: 20)
    let ready = BuildInfoLoad.loaded(BuildInfo(moduleONECommit: String(tree.prefix(12))).with(exportTree: tree))
    let source = BuildInfoLoad.loaded(BuildInfo(moduleONECommit: "1a2b3c4d5e6f-dirty"))
    let cases: [(Bool, BuildInfoLoad, InstallMode)] = [
      (true, ready, .readyApp), (false, ready, .sourceBuild), (true, source, .sourceBuild),
      (true, .missing, .sourceBuild), (true, .unreadable("not-json"), .sourceBuild),
    ]
    for (app, bi, want) in cases { #expect(InstallMode.detect(isAppBundle: app, buildInfo: bi) == want) }
    #expect(InstallMode.readyApp.engineMode == "app" && InstallMode.sourceBuild.engineMode == nil)
    #expect(SetupEngineLocator.environment(from: ["HOME": "/h", "MO_SETUP_MODE": "app"])["MO_SETUP_MODE"] == nil)
    #expect(SetupEngineLocator.environment(from: ["HOME": "/h"], mode: .readyApp)["MO_SETUP_MODE"] == "app")
    #expect(!GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: String(tree.prefix(12)),
                                   inApplications: true, installMode: .readyApp))
    #expect(GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: "1a2b3c4d5e6f", inApplications: true))
  }

  @Test func decyzjaStartu() {
    let kol = SourceInstallCollision.present([.hooksPointElsewhere("/x/node")])
    let cases: [(InstallMode, Bool, SourceInstallCollision, SourceInstallChoice?, ReadyAppStart)] = [
      (.sourceBuild, false, kol, nil, .normal),
      (.readyApp, false, .none, nil, .waitForSetUp),
      (.readyApp, true, .none, nil, .normal),
      (.readyApp, false, kol, nil, .chooseFirst),
      (.readyApp, true, kol, nil, .chooseFirst),
      (.readyApp, false, kol, .keepSource, .keepSource),
      (.readyApp, true, kol, .useThisApp, .normal),
      (.readyApp, false, kol, .useThisApp, .waitForSetUp),
    ]
    for (m, acc, c, ch, want) in cases {
      #expect(ReadyAppStart.decide(mode: m, accepted: acc, collision: c, choice: ch) == want)
    }
    #expect(!ReadyAppStart.waitForSetUp.startsService && !ReadyAppStart.chooseFirst.startsService)
    #expect(ReadyAppStart.chooseFirst.quitsWithWindow && ReadyAppStart.keepSource.quitsWithWindow)
    #expect(!ReadyAppStart.waitForSetUp.quitsWithWindow)
  }

  @Test func startUslugiZeZrodlaGestu() {
    // Gestem zgody jest wyłącznie „Start modularOS” w oknie „Get started” albo „Start” (albo „Fix everything”)
    // w oknie Set Up — ta sama droga; menu paska, Settings i menu główne przed gestem otwierają „Get started” zamiast
    // uruchamiać usługę (i nigdy samo okno Set Up).
    let cases: [(ReadyAppStart, ServiceStartSource, ServiceStartAction)] = [
      (.normal, .setUpWindow, .start), (.normal, .elsewhere, .start), (.normal, .getStartedWindow, .start),
      (.waitForSetUp, .setUpWindow, .allowByGesture), (.waitForSetUp, .getStartedWindow, .allowByGesture),
      (.waitForSetUp, .elsewhere, .openGetStarted),
      (.chooseFirst, .setUpWindow, .ignore), (.chooseFirst, .elsewhere, .ignore), (.chooseFirst, .getStartedWindow, .ignore),
      (.keepSource, .setUpWindow, .ignore), (.keepSource, .elsewhere, .ignore), (.keepSource, .getStartedWindow, .ignore),
    ]
    for (st, src, want) in cases { #expect(st.onStartRequest(from: src) == want, "\(st) × \(src)") }
    // Przed gestem sam Enter nie uruchamia usługi: główny przycisk okna Set Up nie jest domyślny.
    #expect(!ReadyAppStart.waitForSetUp.mainButtonTakesEnter)
    #expect(ReadyAppStart.normal.mainButtonTakesEnter && ReadyAppStart.chooseFirst.mainButtonTakesEnter)
  }

  @Test func poOdinstalowaniuStartCzekaNaGest() throws {
    // Klucze, które scripts/odinstaluj.sh usuwa z ustawień gotowej aplikacji (`$DEFAULTS delete <domena> <klucz>`).
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("scripts/odinstaluj.sh")
    let text = try String(contentsOf: script, encoding: .utf8)
    let keys = text.split(separator: "\n").compactMap { line -> String? in
      guard line.contains("\"$DEFAULTS\" delete"), let k = line.split(separator: " ").last(where: { $0.hasPrefix("readyApp.") })
      else { return nil }
      return String(k.prefix { !$0.isWhitespace && $0 != ";" && $0 != "\"" })
    }
    let kol = SourceInstallCollision.present([.hooksPointElsewhere("/x/node")])
    for (c, want) in [(SourceInstallCollision.none, ReadyAppStart.waitForSetUp), (kol, .chooseFirst)] {
      let s = Pamiec()
      ReadyAppGate.markAccepted(storage: s)
      SourceInstallChoice.save(.useThisApp, storage: s)
      for k in keys { s.removeObject(forKey: k) }
      // ponowna instalacja z obrazu: bez gestu usługa nie startuje, przy instalacji ze źródeł najpierw wybór
      let d = ReadyAppStart.decide(mode: .readyApp, accepted: ReadyAppGate.accepted(storage: s), collision: c,
                                   choice: SourceInstallChoice.load(storage: s))
      #expect(d == want && !d.startsService, "\(c): \(d), klucze ze skryptu: \(keys)")
    }
  }

  // MARK: launcher

  @Test func launcherBajtWBajt() throws {
    for (n, s) in [("/Applications/moduleONE.app/Contents/Helpers/node", "/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs"),
                   ("/Users/demo/Nora's Mac/A B/node", "/Users/demo/Nora's Mac/A B/dock-hook.cjs")] {
      let t = HookLauncher.script(node: n, shim: s)
      let p = try #require(HookLauncher.parse(t))
      #expect(p.node == n && p.shim == s)
      #expect(HookLauncher.parse(t + "# dopisek\n") == nil)
      #expect(HookLauncher.parse(t.replacingOccurrences(of: "exit 0\n", with: "exit 1\n")) == nil)
    }
    let mac = try Mac("launcher")
    try mac.write(".modular-context/dock/dock-hook.sh", "#!/bin/sh\nexec /usr/local/bin/node /tmp/hook.cjs\n")
    #expect(HookLauncher.read(path: mac.paths.launcher) == .edited)
    try FileManager.default.removeItem(atPath: mac.paths.launcher)
    #expect(HookLauncher.read(path: mac.paths.launcher) == .absent)
    try FileManager.default.createSymbolicLink(atPath: mac.paths.launcher, withDestinationPath: "/etc/hosts")
    #expect(HookLauncher.read(path: mac.paths.launcher) == .unreadable)
    try FileManager.default.removeItem(atPath: mac.paths.launcher)
    #expect(mkfifo(mac.paths.launcher, 0o600) == 0)
    #expect(HookLauncher.read(path: mac.paths.launcher) == .unreadable)
    try FileManager.default.removeItem(atPath: mac.paths.launcher)
    try mac.write(".modular-context/dock/dock-hook.sh", String(repeating: "#", count: HookLauncher.maxBytes + 1))
    #expect(HookLauncher.read(path: mac.paths.launcher) == .unreadable)
  }

  // MARK: wykrycie kolizji (tabela)

  @Test func kolizjaTabela() throws {
    // czysty Mac
    let czysty = try Mac("czysty")
    #expect(SourceInstallCollision.detect(czysty.probe()) == .none)
    // brak Claude Code (bez ~/.claude) i bez niczego innego
    #expect(!FileManager.default.fileExists(atPath: czysty.home + "/.claude"))
    // ze źródeł, zatrzymana: hooki na bundel ze źródeł
    let stop = try Mac("zatrzymana")
    try stop.sourceInstall()
    let ps = stop.probe()
    let cs = SourceInstallCollision.detect(ps)
    #expect(cs.evidence.first == .hooksPointElsewhere(stop.source + "/Contents/Helpers/node"))
    #expect(cs.evidence.contains(.sourceCode(stop.home + "/modularos")))
    #expect(cs.evidence.contains(.dataFolder(stop.paths.dir)))
    // ze źródeł, działająca (usługa z innego dockd.cjs) i dawny agent launchd
    let run = try Mac("dzialajaca")
    try run.sourceInstall()
    try run.write("Library/LaunchAgents/com.modular-context.dock.plist", "<plist/>\n")
    let pr = run.probe(service: ServiceSeen.from(lockPresent: true, alive: true,
                                                 args: "/opt/node " + run.source + "/Contents/Resources/daemon/dockd.cjs run",
                                                 thisBundle: run.app))
    #expect(pr.service == .other)
    #expect(Array(SourceInstallCollision.detect(pr).evidence.prefix(3)) == [
      .serviceRunning, .launchAgent(run.paths.legacyDockPlist), .hooksPointElsewhere(run.source + "/Contents/Helpers/node")])
    // hooki zmienione ręcznie
    let reka = try Mac("reka")
    try reka.write(".modular-context/dock/dock-hook.sh", "#!/bin/sh\n/usr/local/bin/node ~/hook.cjs\n")
    #expect(SourceInstallCollision.detect(reka.probe()).evidence == [.hooksEditedByHand, .dataFolder(reka.paths.dir)])
    // sam Codex (bez Claude Code): launcher ten sam, kolizja tak samo
    let codex = try Mac("codex")
    try codex.sourceInstall(codex: true, claude: false)
    #expect(SourceInstallCollision.detect(codex.probe()).evidence.first == .hooksPointElsewhere(codex.source + "/Contents/Helpers/node"))
    // hooki już na ten bundel (kopia z obrazu zastąpiła aplikację w tym samym miejscu), sam klon i dane: brak kolizji
    let ta = try Mac("ten-bundel")
    try ta.write(".modular-context/dock/dock-hook.sh",
                 HookLauncher.script(node: ta.app + "/Contents/Helpers/node", shim: ta.app + "/Contents/Resources/daemon/dock-hook.cjs"))
    try FileManager.default.createDirectory(atPath: ta.home + "/modularos/.git", withIntermediateDirectories: true)
    #expect(SourceInstallCollision.detect(ta.probe(service: .thisBundle)) == .none)
    // usługa tego bundla albo martwy posiadacz locka: nie ślad
    #expect(ServiceSeen.from(lockPresent: true, alive: false, args: nil, thisBundle: ta.app) == .none)
    #expect(ServiceSeen.from(lockPresent: true, alive: true, args: "n " + ta.app + "/Contents/Resources/daemon/dockd.cjs run",
                             thisBundle: ta.app) == .thisBundle)
  }

  // MARK: przepięcie i powrót

  @Test func przepieciePowrotBajtWBajt() throws {
    for codex in [false, true] {
      let mac = try Mac("bajt-\(codex)")
      try mac.sourceInstall(codex: codex)
      try mac.write("Library/LaunchAgents/com.modular-context.dock.plist", "<plist>dawny</plist>\n")
      let before = mac.snapshot()
      let modes = mac.modes()
      let lc = Launchctl()
      let ex = executor(mac, install: fakeInstall(mac), lc: lc)
      let p = plan(mac, mac.probe(), codex: codex)
      #expect(p.blocked == nil)
      let rec = try ex.perform(p).get()
      #expect(HookLauncher.read(path: mac.paths.launcher) == .points(node: mac.app + "/Contents/Helpers/node",
                                                                     shim: mac.app + "/Contents/Resources/daemon/dock-hook.cjs"))
      #expect(!FileManager.default.fileExists(atPath: mac.paths.legacyDockPlist))
      #expect(lc.calls == [["bootout", "gui/501", mac.paths.legacyDockPlist]])
      #expect(SourceSwitchRecord.latest(root: ex.root) == rec)
      #expect(SourceInstallCollision.detect(mac.probe()) == .none)
      // powrót
      #expect(ex.revert(rec) == nil)
      #expect(mac.snapshot() == before)
      #expect(mac.modes() == modes)
      #expect(lc.calls.last == ["bootstrap", "gui/501", mac.paths.legacyDockPlist])
      #expect(SourceSwitchRecord.latest(root: ex.root) == nil)
      // dane nietknięte
      #expect(FileManager.default.fileExists(atPath: mac.home + "/modularos/.git"))
    }
  }

  @Test func powrotOdmawiaPoRecznejZmianie() throws {
    let mac = try Mac("po-zmianie")
    try mac.sourceInstall()
    let ex = executor(mac, install: fakeInstall(mac))
    let rec = try ex.perform(plan(mac, mac.probe())).get()
    try mac.write(".claude/settings.json", #"{"model":"sonnet"}"# + "\n")
    let now = mac.snapshot()
    #expect(ex.revert(rec) == .changedSince([mac.home + "/.claude/settings.json"]))
    #expect(mac.snapshot() == now)
    #expect(SourceSwitchRecord.latest(root: ex.root) == rec)
  }

  @Test func przepiecieBledyNicNieZmieniaja() throws {
    // hooki zawiodły: wszystko wraca, plik launchd też
    let mac = try Mac("blad-hookow")
    try mac.sourceInstall()
    try mac.write("Library/LaunchAgents/com.modular-context.dock.plist", "<plist/>\n")
    let before = mac.snapshot()
    let r = executor(mac, install: fakeInstall(mac, fail: true)).perform(plan(mac, mac.probe()))
    #expect(r == .failure(.switchFailed(step: "hooks", restored: true)))
    #expect(mac.snapshot() == before)
    // launchctl bootout zawiódł (kod 5): dawny agent dalej trzyma port, więc nic się nie zmienia, hooki nie wołane
    let lb = try Mac("blad-bootout")
    try lb.sourceInstall()
    try lb.write("Library/LaunchAgents/com.modular-context.dock.plist", "<plist/>\n")
    let lb0 = lb.snapshot()
    let lc5 = Launchctl(); lc5.bootoutCode = 5
    var calledB = false
    let rb = executor(lb, install: { calledB = true; return nil }, lc: lc5).perform(plan(lb, lb.probe()))
    #expect(rb == .failure(.switchFailed(step: "launchd", restored: true)))
    #expect(!calledB && lb.snapshot() == lb0)
    // „not loaded” (3, 113): wpis nie był załadowany, przepięcie idzie dalej
    for code: Int32 in [3, 113] {
      let nl = try Mac("bootout-\(code)")
      try nl.sourceInstall()
      try nl.write("Library/LaunchAgents/com.modular-context.dock.plist", "<plist/>\n")
      let lcn = Launchctl(); lcn.bootoutCode = code
      #expect((try? executor(nl, install: fakeInstall(nl), lc: lcn).perform(plan(nl, nl.probe())).get()) != nil)
    }
    // kopii nie da się zapisać: nic nie zmieniono, hooki nie wołane
    let ro = try Mac("blad-kopii")
    try ro.sourceInstall()
    let blocked = ro.home + "/ro"
    try FileManager.default.createDirectory(atPath: blocked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked) }
    var called = false
    let b0 = ro.snapshot()
    let r2 = executor(ro, install: { called = true; return nil }, root: blocked + "/source-switch").perform(plan(ro, ro.probe()))
    #expect(r2 == .failure(.backupFailed))
    #expect(!called && ro.snapshot() == b0)
    // plik ustawień jako dowiązanie: odmowa przed czymkolwiek
    let ln = try Mac("dowiazanie")
    try ln.sourceInstall()
    try ln.write("dotfiles/settings.json", "{}\n")
    try FileManager.default.removeItem(atPath: ln.home + "/.claude/settings.json")
    try FileManager.default.createSymbolicLink(atPath: ln.home + "/.claude/settings.json", withDestinationPath: ln.home + "/dotfiles/settings.json")
    var called3 = false
    let r3 = executor(ln, install: { called3 = true; return nil }).perform(plan(ln, ln.probe()))
    #expect(r3 == .failure(.blocked(.notAFile(ln.home + "/.claude/settings.json"))))
    #expect(!called3)
    #expect(SourceSwitchRecord.latest(root: ln.home + "/Library/Application Support/moduleONE/source-switch") == nil)
    // usługa działa z innej kopii i nie ma agenta do zatrzymania: plan zablokowany
    let run = try Mac("usluga")
    try run.sourceInstall()
    let p4 = plan(run, run.probe(service: .other))
    #expect(p4.blocked == .serviceRunningElsewhere)
    #expect(executor(run, install: { Issue.record("hooki przy zablokowanym planie"); return nil }).perform(p4)
              == .failure(.blocked(.serviceRunningElsewhere)))
  }

  @Test func przerwanePrzepiecieINaraz() throws {
    let mac = try Mac("restart")
    try mac.sourceInstall()
    let root = mac.home + "/Library/Application Support/moduleONE/source-switch"
    // restart w połowie zapisu kopii: katalog .part bez zmiany nazwy nie jest kopią do powrotu
    try mac.write("Library/Application Support/moduleONE/source-switch/20261122-115900.part/manifest.tsv", SourceSwitchRecord.header + "\n")
    #expect(SourceSwitchRecord.latest(root: root) == nil)
    // restart po kopii, przed sumami „po”: powrót odmawia (nie wiemy, co jest nasze), pliki zostają
    let ex = executor(mac, install: { nil })
    let rec = try ex.backup(plan(mac, mac.probe())).get()
    let now = mac.snapshot()
    #expect(rec.entries.allSatisfy { $0.after == "?" })
    #expect(ex.revert(rec) == .changedSince(rec.entries.filter { $0.kind == .file }.map(\.path)))
    #expect(mac.snapshot() == now)
    // dwa gesty naraz: druga kopia dostaje własną nazwę, pierwsza zostaje nietknięta
    let second = try ex.backup(plan(mac, mac.probe())).get()
    #expect(second.dir != rec.dir && SourceSwitchRecord.load(dir: rec.dir) == rec)
    // manifest zmieniony na dysku (dowiązanie, za duży, zły wiersz): nieczytany
    try mac.write("x/manifest.tsv", SourceSwitchRecord.header + "\nfile\trelative\t1\t644\ta\tb\tc\n")
    #expect(SourceSwitchRecord.load(dir: mac.home + "/x") == nil)
    try mac.write("y/manifest.tsv", String(repeating: "#", count: SourceSwitchRecord.maxBytes + 1))
    #expect(SourceSwitchRecord.load(dir: mac.home + "/y") == nil)
  }

  // MARK: automat gestu

  @Test func gestTabela() {
    let p = SourceSwitchPlan(files: ["/h/.claude/settings.json"], launchAgents: [])
    var f = SourceChoiceFlow(choice: nil)
    #expect(f.phase == .ask)
    // nic bez gestu: potwierdzenie i powrót bez fazy nie robią niczego
    #expect(f.handle(.confirm) == [] && f.handle(.revert) == [] && f.phase == .ask)
    #expect(f.handle(.useThisApp) == [.preview] && f.phase == .previewing)
    #expect(f.handle(.useThisApp) == [])                                      // drugi klik w trakcie podglądu
    #expect(f.handle(.previewed(.success(p))) == [] && f.phase == .confirm(p))
    #expect(f.handle(.cancel) == [] && f.phase == .ask)                       // „Cancel” niczego nie zapisuje
    _ = f.handle(.useThisApp)
    _ = f.handle(.previewed(.success(p)))
    #expect(f.handle(.confirm) == [.perform(p)] && f.phase == .switching)
    #expect(f.handle(.confirm) == [])                                         // dwa kliknięcia: jedno przepięcie
    #expect(f.handle(.performed(.failure(.switchFailed(step: "hooks", restored: true)))) == [])
    #expect(f.phase == .failed(.switchFailed(step: "hooks", restored: true)))
    // zablokowany plan: bez przepięcia i bez usługi
    var g = SourceChoiceFlow(choice: nil)
    _ = g.handle(.useThisApp)
    #expect(g.handle(.previewed(.success(SourceSwitchPlan(files: [], launchAgents: [], blocked: .serviceRunningElsewhere)))) == [])
    #expect(g.phase == .failed(.blocked(.serviceRunningElsewhere)))
    #expect(g.handle(.confirm) == [])
    // „keep the source build”
    var k = SourceChoiceFlow(choice: nil)
    #expect(k.handle(.keepSource) == [.saveChoice(.keepSource)] && k.phase == .kept)
    // po przepięciu: zapis wyboru i usługa, potem powrót
    var s = SourceChoiceFlow(choice: nil)
    _ = s.handle(.useThisApp); _ = s.handle(.previewed(.success(p))); _ = s.handle(.confirm)
    let rec = SourceSwitchRecord(dir: "/h/s", entries: [])
    #expect(s.handle(.performed(.success(rec))) == [.saveChoice(.useThisApp), .startService])
    #expect(s.handle(.revert) == [.revert])
    #expect(s.handle(.reverted(nil)) == [.saveChoice(.keepSource)] && s.phase == .kept)
    // wybór zapisany wcześniej
    #expect(SourceChoiceFlow(choice: .keepSource).phase == .kept && SourceChoiceFlow(choice: .useThisApp).phase == .switched)
    let mem = Pamiec()
    SourceInstallChoice.save(.keepSource, storage: mem)
    #expect(SourceInstallChoice.load(storage: mem) == .keepSource)
    mem.set("cokolwiek", forKey: SourceInstallChoice.key)
    #expect(SourceInstallChoice.load(storage: mem) == nil)
  }

  // MARK: odinstalowanie

  @Test func planOdinstalowania() throws {
    let solo = try Mac("solo")
    try solo.write(".modular-context/dock/dock-hook.sh",
                   HookLauncher.script(node: solo.app + "/Contents/Helpers/node", shim: solo.app + "/Contents/Resources/daemon/dock-hook.cjs"))
    #expect(ReadyAppUninstallPlan.make(mode: .readyApp, probe: solo.probe(), switchRecord: false)
              == ReadyAppUninstallPlan(hooks: .remove, removeSharedState: true))
    #expect(ReadyAppUninstallPlan.make(mode: .readyApp, probe: solo.probe(), switchRecord: true)
              == ReadyAppUninstallPlan(hooks: .giveBack, removeSharedState: false))
    let both = try Mac("obie")
    try both.sourceInstall()
    #expect(ReadyAppUninstallPlan.make(mode: .readyApp, probe: both.probe(), switchRecord: false)
              == ReadyAppUninstallPlan(hooks: .leave, removeSharedState: false))
    #expect(ReadyAppUninstallPlan.make(mode: .sourceBuild, probe: both.probe(), switchRecord: false).removeSharedState)
  }

  // MARK: scenariusz prawdziwej drogi

  /// Gest w oknie Set Up („Use this app” → „Switch”) przez automat, prawdziwy podgląd i zapis `dockd hooks install`
  /// przez `DaemonCLI` (atrapa node = skrypt `/bin/sh`, który pisze jak demon), prawdziwy wykonawca. Hooki lądują
  /// w tymczasowym `settings.json`, launcher wskazuje ten bundel; demon nigdy nie dostaje `run`, a usługa startuje raz,
  /// dopiero po przepięciu. Ten sam gest przy działającej usłudze innej kopii: nic się nie zmienia, usługa nie startuje.
  @Test func gestWSetUpZapisujeHookiBezDrugiejUslugi() throws {
    for running in [false, true] {
      let mac = try Mac("droga-\(running)")
      try mac.sourceInstall()
      let calls = mac.home + "/dockd-calls.log"
      let node = mac.app + "/Contents/Helpers/node"
      let shim = mac.app + "/Contents/Resources/daemon/dock-hook.cjs"
      let launcherText = HookLauncher.script(node: node, shim: shim)
      try mac.write("Applications/moduleONE.app/Contents/Resources/daemon/launcher.txt", launcherText)
      // Atrapa „node”: argv[0] = dockd.cjs, potem `hooks install --json [--dry-run] --node <node> --codex`.
      let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(calls)"
        case " $* " in *" run "*) echo "druga usługa" >&2; exit 9;; esac
        S="$HOME/.claude/settings.json"
        files='[{"target":"claude","path":"'"$S"'","status":"change","before":{"exists":true,"sha256":null,"ours":1,"legacy":0},"after":{"exists":true,"sha256":null,"ours":1},"changes":{"added":[],"removed":[],"replaced":[],"legacyRemoved":0,"foreignKept":0},"reformat":false}]'
        case " $* " in
          *" --dry-run "*) r=preview; d=true ;;
          *) r=installed; d=false
             printf '{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"MC_DOCK=2 /bin/sh %s --observe --agent claude --port 47823"}]}]}}\\n' "$HOME/.modular-context/dock/dock-hook.sh" > "$S"
             cat "\(mac.app)/Contents/Resources/daemon/launcher.txt" > "$HOME/.modular-context/dock/dock-hook.sh" ;;
        esac
        printf '{"schema":1,"command":"install","dryRun":%s,"result":"%s","exitCode":0,"expect":"%s","files":%s,"launcher":null,"server":null,"claude":null,"error":null,"summary":"","backups":[],"warnings":[]}\\n' "$d" "$r" "ae1c50d0d40750cc4c01caa2f889fff40bc1df9b4e9c48ce29f544e82f9f1826" "$files"
        exit 0
        """
      try mac.write("Applications/moduleONE.app/Contents/Helpers/node", script, mode: 0o755)
      let cli = DaemonCLI(location: DaemonLocation(node: node, dockd: mac.app + "/Contents/Resources/daemon/dockd.cjs"),
                          environment: ["HOME": mac.home, "PATH": "/usr/bin:/bin"], cwd: mac.home)
      let ex = SourceSwitchExecutor(root: mac.home + "/Library/Application Support/moduleONE/source-switch",
                                    launchctl: { _ in Issue.record("launchctl bez wpisu launchd"); return 1 },
                                    installHooks: {
                                      switch cli.hooks(.install(dryRun: false, expect: nil, codex: true)) {
                                      case let .success(o) where o.document.error == nil: return nil
                                      default: return "install"
                                      }
                                    }, uid: 501)
      let probe = mac.probe(service: running ? .other : .none)
      let before = mac.snapshot()
      var flow = SourceChoiceFlow(choice: nil)
      var effects: [SourceChoiceFlow.Effect] = []
      func feed(_ i: SourceChoiceFlow.Input) {
        let fx = flow.handle(i)
        effects += fx
        for e in fx {
          switch e {
          case .preview:
            let doc = try? cli.hooks(.install(dryRun: true, expect: nil, codex: true)).get().document
            feed(.previewed(.success(SourceSwitchPlan.make(probe: probe, launcherPath: mac.paths.launcher,
                                                            previewFiles: doc?.files.map(\.path) ?? []))))
          case let .perform(p): feed(.performed(ex.perform(p)))
          case .revert, .saveChoice, .startService: break
          }
        }
      }
      feed(.useThisApp)                                    // klik „Use this app”
      if case let .confirm(p) = flow.phase {
        #expect(p.shownPaths == [mac.paths.launcher, mac.home + "/.claude/settings.json"])
      }
      feed(.confirm)                                       // klik „Switch”
      let log = (try? String(contentsOfFile: calls, encoding: .utf8)) ?? ""
      #expect(!log.contains(" run"))
      if running {
        #expect(flow.phase == .failed(.blocked(.serviceRunningElsewhere)))
        #expect(!effects.contains(.startService))
        #expect(mac.snapshot() == before)
        #expect(!log.contains("hooks install --json --node"))       // zapisu nie było, tylko podgląd
      } else {
        #expect(flow.phase == .switched)
        #expect(effects.filter { $0 == .startService }.count == 1)
        let settings = try String(contentsOfFile: mac.home + "/.claude/settings.json", encoding: .utf8)
        #expect(settings.contains("--agent claude --port 47823") && settings.hasPrefix(#"{"model":"opus""#))
        #expect(HookLauncher.read(path: mac.paths.launcher) == .points(node: node, shim: shim))
        #expect(log.components(separatedBy: "\n").filter { $0.contains("hooks install --json --node") }.count == 1)
        // powrót tym samym automatem: stan początkowy bajt w bajt
        #expect(flow.handle(.revert) == [.revert])
        let rec = try #require(SourceSwitchRecord.latest(root: ex.root))
        #expect(flow.handle(.reverted(ex.revert(rec))) == [.saveChoice(.keepSource)])
        #expect(mac.snapshot() == before)
      }
    }
  }
}

private extension BuildInfo {
  func with(exportTree t: String) -> BuildInfo { var b = self; b.exportTree = t; return b }
}
