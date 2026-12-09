// DockPaths (WP2-03, D3 v2 §11.1): te same ścieżki co resolveDockPaths w core/packages/daemon/src/paths.ts
// (przypadki jak w paths.test.ts), plus ścieżki aplikacji. Czysta logika: nic nie czyta ani nie tworzy na dysku.
import Foundation
@testable import MOCore
import Testing

@Suite struct DockPathsTests {
  @Test func domyslneSciezkiJakWDemonie() throws {
    let p = try DockPaths.resolve(env: [:], home: "/Users/x")
    #expect(p.dir == "/Users/x/.modular-context/dock")
    #expect(!p.custom)
    #expect(p.port == 47823)
    #expect(p.port == DOCK_PORT_DEFAULT)
    #expect(p.settings == "/Users/x/.modular-context/dock/settings.json")
    #expect(p.state == "/Users/x/.modular-context/dock/state.json")
    #expect(p.lock == "/Users/x/.modular-context/dock/dockd.lock")
    #expect(p.socket == "/Users/x/.modular-context/dock/host.sock")
    #expect(p.token == "/Users/x/.modular-context/dock/host.token")
    #expect(p.launcher == "/Users/x/.modular-context/dock/dock-hook.sh")
    #expect(p.hooksLock == "/Users/x/.modular-context/dock/hooks.lock")
    #expect(p.installState == "/Users/x/.modular-context/dock/install-state.json")
    #expect(p.backups == "/Users/x/.modular-context/dock/backups")
    #expect(p.calibration == "/Users/x/.modular-context/dock/ekranik-kalibracja.json")
    #expect(p.captures == "/Users/x/.modular-context/dock/captures")
    #expect(p.history == "/Users/x/.modular-context/dock/history.jsonl")
    #expect(p.routines == "/Users/x/.modular-context/dock/routines.json")
    #expect(p.daemonDir == "/Users/x/.modular-context/dock/daemon")
    #expect(p.sessionsRegistry == "/Users/x/.claude/mc-dock-sessions.json")
    #expect(p.judgeCwd == "/Users/x/.claude/mc-dock-judge")
    #expect(p.logDir == "/Users/x/Library/Logs/modular-context")
    #expect(p.daemonLog == "/Users/x/Library/Logs/modular-context/dockd.log")
    #expect(p.daemonStdoutLog == "/Users/x/Library/Logs/modular-context/dockd.stdout.log")
    #expect(p.daemonStderrLog == "/Users/x/Library/Logs/modular-context/dockd.stderr.log")
    #expect(p.appLog == "/Users/x/Library/Logs/modular-context/moduleone-app.log")
    #expect(p.appLock == "/Users/x/Library/Application Support/moduleONE/app.lock")
    #expect(p.legacyDockPlist == "/Users/x/Library/LaunchAgents/com.modular-context.dock.plist")
    #expect(p.legacyEkranikPlist == "/Users/x/Library/LaunchAgents/com.modular-context.ekranik.plist")
    #expect(p.boardURL.absoluteString == "http://127.0.0.1:47823/")
    #expect(p == DockPaths(home: "/Users/x"))
  }

  @Test func homeZEnvGdyBrakParametru() throws {
    #expect(try DockPaths.resolve(env: ["HOME": "/Users/y"]).dir == "/Users/y/.modular-context/dock")
    #expect(try DockPaths.resolve(env: ["HOME": "/Users/y"], home: "/Users/x").dir == "/Users/x/.modular-context/dock")
  }

  @Test func mcDockDirPrzenosiWszystkoPozaBlokadaAplikacji() throws {
    let p = try DockPaths.resolve(env: ["MC_DOCK_DIR": " /tmp/d ", "MC_DOCK_PORT": "47898"], home: "/Users/x")
    #expect(p.custom)
    #expect(p.dir == "/tmp/d")
    #expect(p.port == 47898)
    #expect(p.sessionsRegistry == "/tmp/d/sessions.json")
    #expect(p.judgeCwd == "/tmp/d/judge-cwd")
    #expect(p.logDir == "/tmp/d")
    #expect(p.daemonLog == "/tmp/d/dockd.log")
    #expect(p.daemonStderrLog == "/tmp/d/dockd.stderr.log")
    #expect(p.appLog == "/tmp/d/moduleone-app.log")
    #expect(p.calibration == "/tmp/d/ekranik-kalibracja.json")
    #expect(p.history == "/tmp/d/history.jsonl")
    #expect(p.boardURL.absoluteString == "http://127.0.0.1:47898/")
    // Blokada jednej instancji i stare agenty launchd zostają przy katalogu domowym.
    #expect(p.appLock == "/Users/x/Library/Application Support/moduleONE/app.lock")
    #expect(p.legacyDockPlist == "/Users/x/Library/LaunchAgents/com.modular-context.dock.plist")
  }

  @Test func mcDockDirNormalizowanyJakPathResolve() throws {
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "/tmp/a/../b/./c/"], home: "/h").dir == "/tmp/b/c")
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "rel/d"], home: "/h", cwd: "/work").dir == "/work/rel/d")
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "~/d"], home: "/h", cwd: "/work").dir == "/work/~/d")   // bez rozwijania ~
    // Same spacje = brak zmiennej.
    let p = try DockPaths.resolve(env: ["MC_DOCK_DIR": "   ", "MC_DOCK_PORT": " "], home: "/h")
    #expect(!p.custom)
    #expect(p.dir == "/h/.modular-context/dock")
    #expect(p.port == 47823)
  }

  @Test(arguments: ["0", "1024", "65536", "abc", "47898.5", "-1", "+5000", "4 7898", "99999999999999999999999"])
  func zlyPortToBlad(_ port: String) {
    #expect(throws: DockPathsError.badPort(String(port.prefix(20)))) {
      try DockPaths.resolve(env: ["MC_DOCK_PORT": port], home: "/h")
    }
  }

  @Test func graniceZakresuPortu() throws {
    #expect(try DockPaths.resolve(env: ["MC_DOCK_PORT": "1025"], home: "/h").port == 1025)
    #expect(try DockPaths.resolve(env: ["MC_DOCK_PORT": "65535"], home: "/h").port == 65535)
    #expect(try DockPaths.resolve(env: ["MC_DOCK_PORT": "01025"], home: "/h").port == 1025)   // jak Number("01025")
  }

  @Test func zaDlugieGniazdoToBlad() {
    let dir = "/" + String(repeating: "x", count: 100)
    #expect(throws: DockPathsError.socketPathTooLong((dir + "/host.sock").utf8.count)) {
      try DockPaths.resolve(env: ["MC_DOCK_DIR": dir], home: "/h")
    }
    #expect(DockPathsError.socketPathTooLong(110).description.contains("sun_path"))
  }

  // ── WP-REMOTE: port furtki (PLAN §4 „Port”, Z16) ──
  @Test func remotePortDomyslnyIZEnv() throws {
    #expect(try DockPaths.resolve(env: [:], home: "/h").remotePort == 47824)
    #expect(DockPaths(home: "/h").remotePort == DOCK_REMOTE_PORT_DEFAULT)
    #expect(try DockPaths.resolve(env: ["MC_DOCK_REMOTE_PORT": "47961"], home: "/h").remotePort == 47961)
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "/tmp/x", "MC_DOCK_REMOTE_PORT": "47962"], home: "/h").remotePort == 47962)
  }

  @Test func remotePortNilPrzyMcDockDir() throws {
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "/tmp/x"], home: "/h").remotePort == nil)
    #expect(try DockPaths.resolve(env: ["MC_DOCK_DIR": "/tmp/x", "MC_DOCK_PORT": "47960"], home: "/h").remotePort == nil)
  }

  @Test func remotePortRownyPortToBlad() {
    #expect(throws: DockPathsError.remotePortEqualsPort(47960)) {
      try DockPaths.resolve(env: ["MC_DOCK_PORT": "47960", "MC_DOCK_REMOTE_PORT": "47960"], home: "/h")
    }
    #expect(throws: DockPathsError.remotePortEqualsPort(47823)) {
      try DockPaths.resolve(env: ["MC_DOCK_REMOTE_PORT": "47823"], home: "/h")
    }
  }

  @Test func domyslnyRemoteKolidujacyZPortemToNil() throws {
    #expect(try DockPaths.resolve(env: ["MC_DOCK_PORT": "47824"], home: "/h").remotePort == nil)
  }

  @Test(arguments: ["0", "1024", "65536", "abc", "-1", "+5000", "4 7"])
  func zlyRemotePortToBlad(_ port: String) {
    #expect(throws: DockPathsError.badRemotePort(port)) {
      try DockPaths.resolve(env: ["MC_DOCK_REMOTE_PORT": port], home: "/h")
    }
  }
}
