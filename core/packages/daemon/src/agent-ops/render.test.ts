// Wydruki polecenia: `guide` bez linii wersji i równy AGENTS.md, a `status`, `list`, `log` i `undo:` bez wartości
// `secret` i `personal`, linia zaufania Z2. Fikstura: imię i klucz głosu.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { OPS } from "./ops";
import { renderApplied, renderGet, renderGuide, renderList, renderLog, renderStatus, shownValue } from "./render";
import type { AgentStateResponse } from "./wire";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");
const facts = readFileSync(join(repo, "core/packages/shared/agent/facts.md"), "utf8");

// Atrapy: imię i klucz (rozcięte, żeby skanery sekretów nie brały ich za prawdziwe).
const NAME = "Nora";
const KEY = "sk_" + "a1b2c3d4e5f6" + "a7b8c9d0e1f2";
const values: Record<string, string> = {
  "owner.name": NAME, "voice.key": KEY, "notch.sound": "on", "notch.dots": "auto", "remote.address": "https://" + "nora-mac.example",
  "multiplayer.invite-link": "modularos://invite/" + "abcdef0123456789",
};

test("facts.md ma najwyżej 25 zdań i nie nazywa kroków pierwszego uruchomienia", () => {
  const sentences = facts.split(/(?<=[.!?])\s+/).map((s) => s.trim()).filter(Boolean);
  assert.ok(sentences.length <= 25, String(sentences.length));
  for (const w of ["Your guide", "Get started", "Meet your guide", "Step 1", "Step 2", "Step 3"]) assert.ok(!facts.includes(w), w);
});

test("guide nie ma linii wersji ani budowy i jest stały", () => {
  const g = renderGuide(OPS, facts);
  assert.equal(g, renderGuide(OPS, facts));
  assert.doesNotMatch(g, /modularOS \d|\bbuild \d|\b\d+\.\d+\.\d+/);
  for (const o of OPS.operations) assert.ok(g.includes(`- ${o.key} `), o.key);
  assert.ok(g.endsWith("\n"));
});

test("node modularos.cjs guide = AGENTS.md bajt w bajt", () => {
  const dir = mkdtempSync(join(tmpdir(), "agent-guide-"));
  try {
    const file = join(dir, "modularos.cjs");
    const script = `import { build } from "esbuild"; import { MODULAROS_BUILD } from ${JSON.stringify(join(root, "esbuild.config.mjs"))};`
      + ` await build({ ...MODULAROS_BUILD, outfile: ${JSON.stringify(file)} });`;
    const b = spawnSync(process.execPath, ["--input-type=module", "-e", script], { cwd: root, encoding: "utf8", timeout: 60_000 });
    assert.equal(b.status, 0, b.stderr);
    const r = spawnSync(process.execPath, [file, "guide"], { encoding: "utf8", timeout: 60_000 });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout, readFileSync(join(repo, "apps/macos/Resources/agent/AGENTS.md"), "utf8"));
    // Zły klucz: polecenie odmawia przed odnalezieniem usługi, więc ten test nie łączy się z żadną usługą.
    const bad = spawnSync(process.execPath, [file, "set", "notch.nope=on"], { encoding: "utf8", timeout: 60_000 });
    assert.equal(bad.status, 2);
    assert.match(bad.stderr, /^modularos: .*\nnext: .*\n$/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

function clean(text: string, what: string) {
  for (const v of [NAME, KEY, values["remote.address"], values["multiplayer.invite-link"]]) assert.ok(!text.includes(v), `${what}: ${v}`);
}

test("Z2: status, list i log nie wypisują imienia, klucza, adresu ani linku", () => {
  const state: AgentStateResponse = { schema: 1, version: "1.1.0-beta.4", build: "7", switch: true, values, problems: [{ id: "hooks", fix: "Open Connect." }] };
  const s = renderStatus(state);
  assert.match(s, /^modularOS 1\.1\.0-beta\.4 \(build 7\)\nagents may change: on\n/);
  clean(s, "status");
  const l = renderList(OPS, values);
  clean(l, "list");
  assert.match(l, /^owner\.name: set$/m);
  assert.match(l, /^voice\.key: set$/m);
  assert.match(l, /^notch\.sound: on$/m);
  clean(renderList(OPS, values, "general"), "list general");
  const log = renderLog(OPS, [
    { at: "2026-01-02T03:04:05Z", agent: "claude", key: "owner.name", value: NAME, result: "applied" },
    { at: "2026-01-02T03:04:06Z", agent: "codex", key: "voice.key", value: KEY, result: "applied" },
    { at: "2026-01-02T03:04:07Z", agent: "terminal", key: "notch.sound", value: "off", result: "applied" },
  ]);
  clean(log, "log");
  assert.match(log, /claude owner\.name=set applied/);
  assert.match(log, /terminal notch\.sound=off applied/);
});

test("Z2: applied i undo: bez wartości personal; undo z poprzednimi wartościami", () => {
  const out = renderApplied(OPS, [{ key: "owner.name", value: "Sam" }, { key: "notch.sound", value: "off" }, { key: "notch.dots", value: "projects" }], values);
  clean(out, "applied");
  assert.ok(!out.includes("Sam"));
  assert.equal(out, "applied: owner.name\napplied: notch.sound=off\napplied: notch.dots=projects\nundo: modularos set notch.sound=on notch.dots=auto\n");
});

test("get wypisuje personal tylko jawnie, secret nigdy", () => {
  const g = renderGet(OPS, values, ["owner.name", "voice.key", "notch.sound"]);
  assert.equal(g, `owner.name: ${NAME}\nvoice.key: set\nnotch.sound: on\n`);
  assert.equal(shownValue(OPS.operations.find((o) => o.key === "voice.key"), KEY, true), "set");
  assert.equal(shownValue(OPS.operations.find((o) => o.key === "remote.address"), values["remote.address"], true), "set");
});
