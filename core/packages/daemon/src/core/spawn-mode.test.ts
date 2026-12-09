/** Tryb uprawnień startu (spawn.ts `guideSpawnMode`, DockCore.spawnNow): `--permission-mode auto` dostaje wyłącznie
 *  sesja Claude Code w folderze przewodnika, przy wersji Claude Code z trybem auto i z hookiem strażnika w regułach
 *  folderu. Pole `permissionMode` żądania przyjmuje tylko `auto`; inny folder, Codex albo inna wartość = 400. Żądanie
 *  bez pola (aplikacja sprzed zmiany) startuje jak dotąd. Wyłącznie atrapy: host z caps, atrapa Terminal.app, ścieżki
 *  binarek nieuruchamiane, dom w katalogu tymczasowym. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { GUIDE_AUTO_MIN_CLAUDE, GUIDE_HOOK_MATCHER, SPAWN_PERMISSION_MODES, guideHookUrl, parseSpawnRequest } from "./spawn";
import { GUIDE_SHELL_TOOLS } from "./guide-bash-guard";
import { spawnCommand } from "../terminal-app";
import { CapsHost, spawnRig } from "../testing/caps-host";

const SID = "8c1e0000-1111-4222-8333-000000000001";

/** Reguły folderu przewodnika tak, jak pisze je aplikacja (AgentGuideSkill.settingsJSON z hookiem strażnika). */
function guideSettings(port: number | null, matcher = "Bash|Monitor"): string {
  const permissions = { defaultMode: "default", blockReadsOutsideWorkingDirectories: true, allow: ["Bash(modularos status)"], deny: ["Bash(curl:*)"] };
  if (port === null) return JSON.stringify({ permissions }, null, 2);
  return JSON.stringify({ permissions, hooks: { PreToolUse: [{ matcher, hooks: [{ type: "http", url: guideHookUrl(port), timeout: 10, headers: { "X-MC-Dock": "1" } }] }] } }, null, 2);
}

/** Rig spawn z folderem przewodnika w domu rigu i projektem na ten folder. */
async function guideRig(t: { after(fn: () => void): void }, o: { version?: string | null; port?: number | null; terminal?: boolean; host?: CapsHost; codex?: boolean; matcher?: string } = {}) {
  const version = o.version === undefined ? "2.1.332" : o.version;
  let home = "";
  const r = await spawnRig(t, { terminal: o.terminal ?? true, codex: o.codex ?? true, ...(o.host ? { host: o.host } : {}),
    deps: { guideClaudeVersion: () => version, guideHome: () => home } });
  home = r.H;
  const guide = join(r.H, "modularOS-guide");
  mkdirSync(join(guide, ".claude"), { recursive: true });
  writeFileSync(join(guide, ".claude", "settings.json"), guideSettings(o.port === undefined ? r.core.port : o.port, o.matcher));
  const g = await r.projects.group({ name: "Guide", cwd: guide }, () => []);
  return { ...r, guide, guideProject: g.id };
}

test("parseSpawnRequest: permissionMode tylko z zamkniętej listy {auto} i tylko dla claude; brak pola = jak dotąd", () => {
  assert.deepEqual([...SPAWN_PERMISSION_MODES], ["auto"]);
  const ok = { project: "g_0123abcd", confirm: true };
  const field = (o: Record<string, unknown>) => { const r = parseSpawnRequest(o); return r.ok ? null : "field" in r.body ? r.body.field : r.body.error; };
  for (const bad of ["bypassPermissions", "dontAsk", "acceptEdits", "plan", "default", "manual", "AUTO", " auto", "auto ", "", 1, true, {}, ["auto"]]) {
    assert.equal(field({ ...ok, permissionMode: bad }), "permissionMode", JSON.stringify(bad));
  }
  assert.equal(field({ ...ok, provider: "codex", permissionMode: "auto" }), "permissionMode", "Codex nigdy z trybem");
  const a = parseSpawnRequest({ ...ok, permissionMode: "auto" });
  assert.ok(a.ok && (a.req as { permissionMode?: string }).permissionMode === "auto");
  const none = parseSpawnRequest({ ...ok, permissionMode: null });
  assert.ok(none.ok && !("permissionMode" in none.req));
  const old = parseSpawnRequest(ok);
  assert.ok(old.ok && !("permissionMode" in old.req), "aplikacja sprzed zmiany: żądanie bez nowego klucza");
});

test("spawnCommand: --permission-mode auto tylko dla claude i tylko z wartością auto; nigdy pomijanie uprawnień", () => {
  assert.equal(spawnCommand("/u/p", "/opt/c/claude", "claude", SID, "Hi", "Guide", "auto"),
    `cd '/u/p' && '/opt/c/claude' --session-id ${SID} --permission-mode auto -n 'Guide' 'Hi'`);
  assert.equal(spawnCommand("/u/p", "/opt/c/claude", "claude", SID, "Hi", "Guide"), `cd '/u/p' && '/opt/c/claude' --session-id ${SID} -n 'Guide' 'Hi'`);
  assert.equal(spawnCommand("/u/p", "/opt/c/codex", "codex", null, "Hi", null, "auto"), "cd '/u/p' && '/opt/c/codex' 'Hi'", "Codex bez flagi");
  for (const m of ["bypassPermissions", "dontAsk", "acceptEdits", "AUTO"]) {
    assert.equal(spawnCommand("/u/p", "/opt/c/claude", "claude", SID, "Hi", null, m as "auto"), null, m);
  }
});

test("próg wersji usługi = AgentGuideSkill.autoModeMinClaude aplikacji", () => {
  const root = process.env.MC_DAEMON_ROOT ?? resolve(__dirname, "..", "..");
  const swift = readFileSync(resolve(root, "../../../apps/macos/Sources/MOCore/Hub/AgentGuideSkill.swift"), "utf8");
  const m = /static let autoModeMinClaude = "([0-9.]+)"/.exec(swift);
  assert.ok(m, "stała w pliku aplikacji");
  assert.equal(m![1], GUIDE_AUTO_MIN_CLAUDE);
});

test("matcher hooka strażnika usługi = AgentGuideSkill.hookMatcher aplikacji (Bash i Monitor)", () => {
  const root = process.env.MC_DAEMON_ROOT ?? resolve(__dirname, "..", "..");
  const swift = readFileSync(resolve(root, "../../../apps/macos/Sources/MOCore/Hub/AgentGuideSkill.swift"), "utf8");
  const m = /static let hookMatcher = "([^"]+)"/.exec(swift);
  assert.ok(m, "stała w pliku aplikacji");
  assert.equal(m![1], GUIDE_HOOK_MATCHER);
  assert.deepEqual(GUIDE_HOOK_MATCHER.split("|"), [...GUIDE_SHELL_TOOLS]);
});

test("spawn przewodnika przez Terminal.app: Claude Code od progu = --permission-mode auto; starszy, nieznany = bez flagi", async (t) => {
  for (const [version, auto] of [["2.1.332", true], [GUIDE_AUTO_MIN_CLAUDE, true], ["2.1.328", false], ["2.1.300", false], [null, false], ["dev", false]] as const) {
    const r = await guideRig(t, { version });
    const out = await r.spawn({ project: r.guideProject, prompt: "/modularos-guide Hi! Help me set up modularOS.", name: "Guide" });
    assert.equal(out.target, "terminal", String(version));
    const cmd = r.term.opened[0]!;
    assert.equal(cmd.includes(" --permission-mode auto "), auto, `${version}: ${cmd}`);
    assert.doesNotMatch(cmd, /bypassPermissions|dontAsk|dangerously-skip-permissions|acceptEdits/);
    const start = r.logs.find(([e]) => e === "spawn.start")![1]!;
    assert.equal(start.mode, auto ? "auto" : undefined, "audyt: sama klasa trybu");
  }
});

test("spawn przewodnika: bez hooka strażnika w regułach folderu albo z hookiem na inny port = bez flagi", async (t) => {
  for (const port of [null, 47999]) {
    const r = await guideRig(t, { port });
    await r.spawn({ project: r.guideProject, name: "Guide" });
    assert.doesNotMatch(r.term.opened[0]!, /--permission-mode/, String(port));
  }
  // Hook tylko dla Bash (bez Monitor, który też uruchamia powłokę): strażnik nie widziałby Monitor, więc bez flagi.
  for (const matcher of ["Bash", "Monitor"]) {
    const m = await guideRig(t, { matcher });
    await m.spawn({ project: m.guideProject, name: "Guide" });
    assert.doesNotMatch(m.term.opened[0]!, /--permission-mode/, `matcher ${matcher}`);
  }
  const r = await guideRig(t);
  writeFileSync(join(r.guide, ".claude", "settings.json"), "{ nie json");
  await r.spawn({ project: r.guideProject });
  assert.doesNotMatch(r.term.opened[0]!, /--permission-mode/, "plik reguł nie do odczytania");
});

test("spawn poza folderem przewodnika: bez flagi; żądany tryb = 400 i nic nie startuje; Codex w folderze przewodnika bez flagi", async (t) => {
  const r = await guideRig(t);
  await r.spawn();
  assert.doesNotMatch(r.term.opened[0]!, /--permission-mode/, "zwykły folder");
  r.tick(61_000);
  await r.fail(r.spawn({ permissionMode: "auto" } as never), 400, "bad-request");
  await r.fail(r.spawn({ project: r.guideProject, provider: "codex", permissionMode: "auto" } as never), 400, "bad-request");
  assert.equal(r.term.opened.length, 1, "odmowa niczego nie otwiera");
  await r.spawn({ project: r.guideProject, provider: "codex" });
  assert.equal(r.term.opened[1], `cd '${r.guide}' && '/opt/fake/codex' 'Fix the README'`);
  // Żądany tryb w folderze przewodnika: ten sam wynik co bez pola.
  r.tick(61_000);
  await r.spawn({ project: r.guideProject, permissionMode: "auto" } as never);
  assert.match(r.term.opened[2]!, / --permission-mode auto /);
  // Podkatalog folderu przewodnika nie jest folderem przewodnika.
  const sub = join(r.guide, "sub");
  mkdirSync(sub);
  const s = await r.projects.group({ name: "Sub", cwd: sub }, () => []);
  r.tick(61_000);
  await r.spawn({ project: s.id });
  assert.doesNotMatch(r.term.opened[3]!, /--permission-mode/);
  // Folder o tej samej nazwie w innym miejscu nie jest folderem przewodnika.
  const other = join(r.H, "proj", "modularOS-guide");
  mkdirSync(join(other, ".claude"), { recursive: true });
  writeFileSync(join(other, ".claude", "settings.json"), guideSettings(r.core.port));
  const o = await r.projects.group({ name: "Other", cwd: other }, () => []);
  r.tick(61_000);
  await r.spawn({ project: o.id });
  assert.doesNotMatch(r.term.opened[4]!, /--permission-mode/);
});

test("spawn przewodnika przez host wtyczki: pole permissionMode tylko przy auto; stary host i tak dostaje znane pola", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["spawn"]);
  const r = await guideRig(t, { host, terminal: false });
  await r.spawn({ project: r.guideProject, name: "Guide" });
  assert.equal(host.spawns[0]!.permissionMode, "auto");
  const { permissionMode: _m, ...known } = host.spawns[0]!;
  assert.deepEqual(Object.keys(known).sort(), ["cwd", "name", "projectId", "prompt", "provider", "sessionId", "spawnId"]);
  r.tick(61_000);
  await r.spawn();
  assert.ok(!("permissionMode" in host.spawns[1]!), "zwykły folder: bez nowego klucza");
  // Codex w folderze przewodnika: host nie dostaje trybu, a dziennik startu go nie zapisuje.
  r.tick(61_000);
  await r.spawn({ project: r.guideProject, provider: "codex" });
  assert.equal(host.spawns[2]!.provider, "codex");
  assert.ok(!("permissionMode" in host.spawns[2]!), "Codex w folderze przewodnika: bez klucza trybu");
  const starts = r.logs.filter(([e]) => e === "spawn.start").map(([, f]) => f!);
  assert.equal(starts.length, 3);
  assert.equal(starts[0]!.mode, "auto", "Claude Code w folderze przewodnika: tryb w dzienniku");
  assert.ok(!("mode" in starts[2]!), "Codex: dziennik startu bez trybu");
  const oldHost = new CapsHost("obsidian:1:bbb", ["spawn"]);
  const old = await guideRig(t, { host: oldHost, terminal: false, version: "2.1.300" });
  await old.spawn({ project: old.guideProject });
  assert.ok(!("permissionMode" in oldHost.spawns[0]!), "starsza wersja: bez klucza");
});
