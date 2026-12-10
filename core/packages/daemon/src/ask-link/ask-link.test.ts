/** Etap 4: `dockd ask-link` writes the `/ask` skill and the `PreSkillShellCommand` hook into a temporary Claude folder
 *  only: idempotent, reversible byte for byte, refuses foreign files with no write, keeps what the person changed,
 *  adds the hook only for a Claude Code that knows the event. Never the real ~/.claude. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { askLinkPaths, AskLinkRefusal, runAskLink, type AskLinkOptions } from "./link";
import { askLinkMain } from "./cli";
import { HOOK_EVENT, SKILL_TEXT, isOurHook } from "./texts";

function sandbox() {
  const root = mkdtempSync(join(tmpdir(), "ask-link-"));
  const home = join(root, "home");
  const claudeDir = join(home, ".claude");
  const clientDir = join(home, ".modular-context", "dock");
  mkdirSync(claudeDir, { recursive: true });
  mkdirSync(clientDir, { recursive: true });
  const o = (command: AskLinkOptions["command"], claudeVersion: string | null = "2.1.341"): AskLinkOptions => ({ command, claudeDir, clientDir, port: 47999, claudeVersion });
  return { root, home, claudeDir, clientDir, o, p: askLinkPaths(claudeDir), done: () => rmSync(root, { recursive: true, force: true }) };
}

const SETTINGS = `{\n    "model": "opus",\n    "hooks": {\n        "Stop": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ]\n    }\n}\n`;

test("install writes the skill and the hook, twice is unchanged, uninstall puts settings.json back byte for byte", async () => {
  const s = sandbox();
  try {
    writeFileSync(s.p.settings, SETTINGS);
    const a = await runAskLink(s.o("install"));
    assert.deepEqual([a.result, a.skill, a.hook], ["installed", "installed", "installed"]);
    assert.equal(readFileSync(s.p.skill, "utf8"), SKILL_TEXT);
    assert.equal(lstatSync(s.p.skill).mode & 0o777, 0o644);
    const set = JSON.parse(readFileSync(s.p.settings, "utf8"));
    assert.equal(set.model, "opus");
    assert.equal(set.hooks.Stop[0].hooks[0].command, "say done", "other hooks stay");
    const ours = set.hooks[HOOK_EVENT][0];
    assert.equal(ours.matcher, "Bash");
    assert.ok(isOurHook(ours.hooks[0]));
    assert.equal(ours.hooks[0].url, "http://127.0.0.1:47999/ask/typed");
    const b = await runAskLink(s.o("install"));
    assert.equal(b.result, "unchanged");
    assert.equal(JSON.parse(readFileSync(s.p.settings, "utf8")).hooks[HOOK_EVENT].length, 1, "one group");
    assert.equal((await runAskLink(s.o("status"))).result, "ok");
    const u = await runAskLink(s.o("uninstall"));
    assert.equal(u.result, "uninstalled");
    assert.equal(readFileSync(s.p.settings, "utf8"), SETTINGS, "the same bytes as before");
    assert.equal(existsSync(s.p.skill), false);
    assert.equal(existsSync(s.p.dir), false, "the folder we created is gone");
    assert.equal(existsSync(join(s.claudeDir, "skills")), false);
    assert.equal((await runAskLink(s.o("uninstall"))).result, "nothing-to-remove");
    assert.equal((await runAskLink(s.o("status"))).result, "not-installed");
  } finally { s.done(); }
});

test("settings.json we created goes away; one changed after install keeps the change and loses only our group", async () => {
  const s = sandbox();
  try {
    await runAskLink(s.o("install"));
    assert.ok(existsSync(s.p.settings));
    await runAskLink(s.o("uninstall"));
    assert.equal(existsSync(s.p.settings), false);
    writeFileSync(s.p.settings, SETTINGS);
    await runAskLink(s.o("install"));
    const d = JSON.parse(readFileSync(s.p.settings, "utf8"));
    d.theme = "dark";
    writeFileSync(s.p.settings, JSON.stringify(d, null, 2));
    const u = await runAskLink(s.o("uninstall"));
    assert.equal(u.warnings[0]?.code, "settings-changed");
    const after = JSON.parse(readFileSync(s.p.settings, "utf8"));
    assert.equal(after.theme, "dark");
    assert.equal(after.hooks[HOOK_EVENT], undefined, "the event we created is gone");
    assert.equal(after.hooks.Stop.length, 1);
  } finally { s.done(); }
});

test("older Claude Code or an unknown version: the skill without the hook (every /ask waits for Send)", async () => {
  const s = sandbox();
  try {
    writeFileSync(s.p.settings, SETTINGS);
    for (const v of ["2.1.331", null]) {
      const r = await runAskLink(s.o("install", v));
      assert.equal(r.hook, "not-supported");
      assert.equal(readFileSync(s.p.settings, "utf8"), SETTINGS, "settings.json untouched");
      assert.equal((await runAskLink(s.o("status", v))).result, "ok");
    }
    // Claude Code updated: install again adds the hook.
    assert.equal((await runAskLink(s.o("install", "2.1.332"))).hook, "installed");
  } finally { s.done(); }
});

test("refusals write nothing: a foreign SKILL.md, a linked skills/ask, a linked or broken settings.json", async () => {
  const s = sandbox();
  try {
    mkdirSync(s.p.dir, { recursive: true });
    writeFileSync(s.p.skill, "---\nname: ask\n---\nmine\n");
    await assert.rejects(runAskLink(s.o("install")), (e: unknown) => e instanceof AskLinkRefusal && e.code === "foreign-file");
    assert.equal(readFileSync(s.p.skill, "utf8"), "---\nname: ask\n---\nmine\n");
    assert.equal(existsSync(s.p.settings), false);
    rmSync(s.p.dir, { recursive: true });
    const elsewhere = join(s.root, "elsewhere");
    mkdirSync(elsewhere);
    symlinkSync(elsewhere, s.p.dir);
    await assert.rejects(runAskLink(s.o("install")), (e: unknown) => e instanceof AskLinkRefusal && e.code === "symlink");
    rmSync(s.p.dir);
    writeFileSync(s.p.settings, "{ not json");
    await assert.rejects(runAskLink(s.o("install")), (e: unknown) => e instanceof AskLinkRefusal && e.code === "bad-settings");
    assert.equal(existsSync(s.p.skill), false, "no skill either");
    rmSync(s.p.settings);
    const real = join(s.root, "real-settings.json");
    writeFileSync(real, SETTINGS);
    symlinkSync(real, s.p.settings);
    await assert.rejects(runAskLink(s.o("install")), (e: unknown) => e instanceof AskLinkRefusal && e.code === "symlink");
    assert.equal(readFileSync(real, "utf8"), SETTINGS);
  } finally { s.done(); }
});

test("a skill the person edited stays on uninstall, with a warning", async () => {
  const s = sandbox();
  try {
    await runAskLink(s.o("install"));
    writeFileSync(s.p.skill, `${SKILL_TEXT}\nMy own line.\n`);
    assert.equal((await runAskLink(s.o("status"))).skill, "edited");
    const u = await runAskLink(s.o("uninstall"));
    assert.equal(u.warnings[0]?.code, "edited");
    assert.ok(readFileSync(s.p.skill, "utf8").includes("My own line."));
  } finally { s.done(); }
});

test("dockd ask-link --json: shape for the app, exit codes, the HOME of the test only", async () => {
  const s = sandbox();
  try {
    let out = "";
    const io = { stdout: (t: string) => { out += t; }, stderr: () => {}, env: { HOME: s.home }, cwd: s.root, script: "" };
    const code = await askLinkMain(["install", "--json", "--claude-version", "2.1.341", "--port", "47999"], io);
    assert.equal(code, 0);
    const doc = JSON.parse(out);
    assert.deepEqual([doc.schema, doc.command, doc.result, doc.skill, doc.hook], [1, "install", "installed", "installed", "installed"]);
    assert.equal(doc.paths.skill, s.p.skill);
    out = "";
    assert.equal(await askLinkMain(["status", "--json", "--claude-version", "2.1.341"], io), 0);
    assert.equal(JSON.parse(out).result, "ok");
    out = "";
    assert.equal(await askLinkMain(["install", "--bogus", "--json"], io), 2);
    assert.equal(JSON.parse(out).error.kind, "usage");
    out = "";
    assert.equal(await askLinkMain(["uninstall", "--json"], io), 0);
    assert.equal(JSON.parse(out).result, "uninstalled");
  } finally { s.done(); }
});

test("odinstaluj.sh reads the same skill text from texts.ts (uninstall without the service)", async () => {
  const daemonRoot = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
  const script = readFileSync(join(daemonRoot, "../../../scripts/odinstaluj.sh"), "utf8");
  const m = /^szablon_ask\(\) \{[\s\S]*?^\}$/m.exec(script);
  assert.ok(m, "odinstaluj.sh: no szablon_ask");
  const out = await new Promise<string>((ok, fail) => execFile("/bin/bash", ["-c", `${m![0]}\nszablon_ask`], {
    env: { PATH: "/usr/bin:/bin", TEKSTY_ASK: join(daemonRoot, "src/ask-link/texts.ts") },
  }, (e, stdout) => (e ? fail(e) : ok(stdout))));
  assert.equal(out, SKILL_TEXT);
});
