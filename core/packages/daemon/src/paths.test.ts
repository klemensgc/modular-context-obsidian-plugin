/** Krok 9: ścieżki demona z env. */
import test from "node:test";
import assert from "node:assert/strict";
import { resolveDockPaths, DockPathsError, DOCK_LABEL } from "./paths";

test("domyślne: ~/.modular-context/dock, wspólny rejestr sesji z embedded, log w ~/Library/Logs", () => {
  const p = resolveDockPaths({ env: {}, home: "/Users/x" });
  assert.equal(p.dir, "/Users/x/.modular-context/dock");
  assert.equal(p.custom, false);
  assert.equal(p.port, 47823);
  assert.equal(p.label, DOCK_LABEL);
  assert.equal(p.bundle, "/Users/x/.modular-context/dock/daemon/dockd.cjs");
  assert.equal(p.socket, "/Users/x/.modular-context/dock/host.sock");
  assert.equal(p.state, "/Users/x/.modular-context/dock/state.json", "ta sama migawka co embedded");
  assert.equal(p.judgeCache, "/Users/x/.modular-context/dock/judge.json");
  assert.equal(p.sessionsRegistry, "/Users/x/.claude/mc-dock-sessions.json");
  assert.equal(p.judgeCwd, "/Users/x/.claude/mc-dock-judge");
  assert.equal(p.log, "/Users/x/Library/Logs/modular-context/dockd.log");
  assert.equal(p.launchdErr, "/Users/x/Library/Logs/modular-context/dockd.stderr.log");
  assert.equal(p.plist, "/Users/x/Library/LaunchAgents/com.modular-context.dock.plist");
  assert.equal(resolveDockPaths({ env: { HOME: "/Users/y" } }).dir, "/Users/y/.modular-context/dock");
});

test("MC_DOCK_DIR przenosi wszystko: rejestr, cwd sędziego, log; MC_DOCK_PORT; --label", () => {
  const p = resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_PORT: "47898" }, home: "/Users/x", label: "com.modular-context.dock.test" });
  assert.equal(p.custom, true);
  assert.equal(p.port, 47898);
  assert.equal(p.sessionsRegistry, "/tmp/d/sessions.json");
  assert.equal(p.judgeCwd, "/tmp/d/judge-cwd");
  assert.equal(p.log, "/tmp/d/dockd.log");
  assert.equal(p.logDir, "/tmp/d");
  assert.equal(p.plist, "/Users/x/Library/LaunchAgents/com.modular-context.dock.test.plist");
});

test("zły port i za długie gniazdo → DockPathsError", () => {
  for (const port of ["0", "1024", "65536", "abc", "47898.5", "-1"]) {
    assert.throws(() => resolveDockPaths({ env: { MC_DOCK_PORT: port }, home: "/h" }), DockPathsError, port);
  }
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_DIR: "/" + "x".repeat(100) }, home: "/h" }), /sun_path/);
  assert.throws(() => resolveDockPaths({ env: {}, home: "/h", label: "../evil" }), DockPathsError);
});

test("regresja review: --label bez MC_DOCK_DIR albo z domyślnym portem → błąd konfiguracji", () => {
  assert.throws(() => resolveDockPaths({ env: {}, home: "/h", label: "com.mc.review.x" }), /--label wymaga MC_DOCK_DIR/);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d" }, home: "/h", label: "com.mc.review.x" }), DockPathsError);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_PORT: "47823" }, home: "/h", label: "com.mc.review.x" }), DockPathsError);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_PORT: "47898" }, home: "/h", label: "com.mc.review.x" }).label, "com.mc.review.x");
  assert.equal(resolveDockPaths({ env: {}, home: "/h", label: "com.modular-context.dock" }).dir, "/h/.modular-context/dock", "jawna etykieta domyślna dozwolona");
});

test("krok 10: pliki hooków — domyślne, MC_DOCK_CLAUDE_SETTINGS, MC_DOCK_CODEX_DIR przed CODEX_HOME, stary shim Pythona w <dir>", () => {
  const p = resolveDockPaths({ env: {}, home: "/Users/x" });
  assert.equal(p.claudeSettings, "/Users/x/.claude/settings.json");
  assert.equal(p.claudeLocalSettings, "/Users/x/.claude/settings.local.json");
  assert.equal(p.codexDir, "/Users/x/.codex");
  assert.equal(p.codexHooks, "/Users/x/.codex/hooks.json");
  assert.equal(p.codexConfig, "/Users/x/.codex/config.toml");
  assert.equal(p.legacyShimPy, "/Users/x/.modular-context/dock/dock-hook.py");
  assert.equal(p.legacyShimPySha, "/Users/x/.modular-context/dock/dock-hook.sha256");
  const q = resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_CLAUDE_SETTINGS: "/tmp/d/claude.json", CODEX_HOME: "/tmp/ch" }, home: "/Users/x" });
  assert.equal(q.claudeSettings, "/tmp/d/claude.json");
  assert.equal(q.claudeLocalSettings, "/tmp/d/settings.local.json");
  assert.equal(q.codexHooks, "/tmp/ch/hooks.json");
  assert.equal(q.legacyShimPy, "/tmp/d/dock-hook.py");
  const r = resolveDockPaths({ env: { MC_DOCK_CODEX_DIR: "/tmp/cx", CODEX_HOME: "/tmp/ch" }, home: "/Users/x" });
  assert.equal(r.codexConfig, "/tmp/cx/config.toml");
});

test("WP1-D1 (spec D1 v2 §4.2, §5.1): tasks.json, projects.json i captures/ w <dir>; MC_DOCK_DIR je przenosi", () => {
  const p = resolveDockPaths({ env: {}, home: "/Users/x" });
  assert.equal(p.tasks, "/Users/x/.modular-context/dock/tasks.json");
  assert.equal(p.projects, "/Users/x/.modular-context/dock/projects.json");
  assert.equal(p.captures, "/Users/x/.modular-context/dock/captures");
  const q = resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d" }, home: "/Users/x" });
  assert.equal(q.tasks, "/tmp/d/tasks.json");
  assert.equal(q.projects, "/tmp/d/projects.json");
  assert.equal(q.captures, "/tmp/d/captures");
  for (const key of ["tasks", "projects", "captures"] as const) {
    assert.ok(!q[key].startsWith("/Users/x"), `${key} nie zostaje w prawdziwym HOME przy MC_DOCK_DIR`);
  }
});

test("WP1-E2 (spec D2 v2 §3.3, §5, R14): history.jsonl i routines.json w <dir>; MC_DOCK_DIR je przenosi", () => {
  const p = resolveDockPaths({ env: {}, home: "/Users/x" });
  assert.equal(p.history, "/Users/x/.modular-context/dock/history.jsonl");
  assert.equal(p.routines, "/Users/x/.modular-context/dock/routines.json");
  const q = resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d" }, home: "/Users/x" });
  assert.equal(q.history, "/tmp/d/history.jsonl");
  assert.equal(q.routines, "/tmp/d/routines.json");
  for (const key of ["history", "routines"] as const) {
    assert.ok(!q[key].startsWith("/Users/x"), `${key} nie zostaje w prawdziwym HOME przy MC_DOCK_DIR`);
    assert.equal(q[key].slice(0, q.dir.length + 1), q.dir + "/", `${key} leży bezpośrednio w <dir>`);
  }
  assert.notEqual(p.history, p.audit, "historia rutyn to inny plik niż dziennik wysyłek");
});

test("WP1-C4 (spec D5 v2 §6.5, K0-01): launcher, hooks.lock, backups/, install-state.json w <dir>; shim Pythona jako legacyShimPy", () => {
  const p = resolveDockPaths({ env: {}, home: "/Users/x" });
  assert.equal(p.hookLauncher, "/Users/x/.modular-context/dock/dock-hook.sh");
  assert.equal(p.hooksLock, "/Users/x/.modular-context/dock/hooks.lock");
  assert.equal(p.backups, "/Users/x/.modular-context/dock/backups");
  assert.equal(p.installState, "/Users/x/.modular-context/dock/install-state.json");
  assert.equal(p.legacyShimPy, "/Users/x/.modular-context/dock/dock-hook.py", "te same wartości co dawne shim/shimSha");
  assert.equal(p.legacyShimPySha, "/Users/x/.modular-context/dock/dock-hook.sha256");
  for (const old of ["shim", "shimSha"]) assert.equal(old in p, false, `${old} przemianowane na legacyShimPy*`);
  const q = resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_CLAUDE_SETTINGS: "/tmp/c/settings.json" }, home: "/Users/x" });
  for (const key of ["hookLauncher", "hooksLock", "backups", "installState", "legacyShimPy", "legacyShimPySha"] as const) {
    assert.ok(!q[key].startsWith("/Users/x"), `${key} nie zostaje w prawdziwym HOME przy MC_DOCK_DIR`);
    assert.equal(q[key].slice(0, q.dir.length + 1), q.dir + "/", `${key} leży bezpośrednio w <dir>, nie obok ustawień Claude`);
  }
  assert.equal(q.hookLauncher, "/tmp/d/dock-hook.sh");
  assert.equal(q.installState, "/tmp/d/install-state.json");
  const names = Object.entries(p).filter(([, v]) => typeof v === "string" && v.endsWith(".cjs"));
  assert.deepEqual(names.map(([k]) => k), ["bundle"], "w <dir> nie ma kopii dock-hook.cjs (shim czytany z bundla, K0-01)");
});

test("WP-REMOTE Z16: remotePort — 47824 domyślnie, z MC_DOCK_REMOTE_PORT, null przy MC_DOCK_DIR, równy port → błąd", () => {
  assert.equal(resolveDockPaths({ env: {}, home: "/Users/x" }).remotePort, 47824);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_REMOTE_PORT: "47961" }, home: "/Users/x" }).remotePort, 47961);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d" }, home: "/Users/x" }).remotePort, null);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_PORT: "47960", MC_DOCK_REMOTE_PORT: "47961" }, home: "/Users/x" }).remotePort, 47961);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/d", MC_DOCK_PORT: "47960", MC_DOCK_REMOTE_PORT: "47960" }, home: "/h" }), DockPathsError);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_REMOTE_PORT: "47823" }, home: "/h" }), DockPathsError);
  for (const bad of ["0", "1024", "65536", "x", "4796.1"]) {
    assert.throws(() => resolveDockPaths({ env: { MC_DOCK_REMOTE_PORT: bad }, home: "/h" }), DockPathsError, bad);
  }
  // Tablica na 47824 przy katalogu domyślnym: furtka bez portu, bez wyjątku.
  assert.equal(resolveDockPaths({ env: { MC_DOCK_PORT: "47824" }, home: "/h" }).remotePort, null);
});

test("Multiplayer: transcripts read for answers come from ~/.claude/projects, in a sandbox from <dir>/claude-projects", () => {
  assert.equal(resolveDockPaths({ env: {}, home: "/Users/x" }).multiplayerSessionsRoot, "/Users/x/.claude/projects");
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/mp-sandbox" }, home: "/Users/x" }).multiplayerSessionsRoot, "/tmp/mp-sandbox/claude-projects");
});
