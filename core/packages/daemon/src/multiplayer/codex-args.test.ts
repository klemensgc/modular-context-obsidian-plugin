/** Multiplayer Codex task, its fixed arguments (no process): every feature Glauka's engine turns off is off here too,
 *  except the shell tools a task needs to read the project; no update check; the sandbox and project as given. Places a
 *  task never runs in, in any letter case the volume ignores. */
import test from "node:test";
import assert from "node:assert/strict";
import { CODEX_ENGINE_OFF } from "../core/codex-engine";
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { caseBlind, codexArgs, CODEX_TASK_OFF, forbiddenProject, projectReal } from "./codex-exec";

const SHELL_TOOLS = ["shell_tool", "unified_exec"];
const disabled = (a: string[]) => a.flatMap((x, i) => (x === "--disable" ? [a[i + 1]] : []));

test("codex task arguments: the engine's side channels off (apps, browser, computer use, image viewer, snapshots, updates), shell tools on", () => {
  for (const mode of ["read-only", "workspace-write"] as const) {
    const a = codexArgs("/Users/nobody/work/api", mode);
    const off = disabled(a);
    for (const f of CODEX_ENGINE_OFF.filter((x) => !SHELL_TOOLS.includes(x))) assert.ok(off.includes(f), `${mode}: --disable ${f}`);
    for (const f of ["apps", "browser_use", "computer_use", "view_image", "shell_snapshot", "in_app_updates", "skill_search", "tool_suggest"]) {
      assert.ok(off.includes(f), `${mode}: --disable ${f}`);
    }
    for (const f of SHELL_TOOLS) assert.ok(!off.includes(f), `${mode}: the task keeps ${f}`);
    assert.deepEqual(off, [...CODEX_TASK_OFF], "the list, in order, once each");
    assert.ok(a.join(" ").includes("-c check_for_update_on_startup=false"), "no update check");
    assert.ok(!a.includes("--enable"), "nothing turned on");
    assert.deepEqual(a.slice(a.indexOf("-s"), a.indexOf("-s") + 2), ["-s", mode]);
    assert.deepEqual(a.slice(a.indexOf("-C"), a.indexOf("-C") + 2), ["-C", "/Users/nobody/work/api"]);
    assert.equal(a[a.length - 1], "-", "the prompt is stdin");
  }
});

test("forbidden places stay forbidden in another letter case on a volume that ignores it: home/library, the home folder in small letters, .SSH", () => {
  const root = realpathSync.native(mkdtempSync(join(tmpdir(), "mp-case-")));
  try {
    const home = join(root, "Home");
    mkdirSync(join(home, "Library", "Keychains"), { recursive: true });
    mkdirSync(join(home, ".ssh"), { recursive: true });
    mkdirSync(join(home, "work", "api"), { recursive: true });
    mkdirSync(join(root, "dock"), { recursive: true });
    const where = { home, dockDir: join(root, "dock") };
    // Control: the exact spelling is refused, an ordinary project passes.
    assert.equal(projectReal(join(home, "Library"), where), null);
    assert.equal(projectReal(home, where), null);
    assert.equal(projectReal(join(home, "work", "api"), where), join(home, "work", "api"));
    if (!caseBlind(home)) return; // a volume that tells letter case apart: other spellings are other folders
    assert.deepEqual({
      library: projectReal(join(root, "home", "library"), where),
      homeItself: projectReal(join(root, "home"), where),
      ssh: projectReal(join(home, ".SSH"), where),
      keychains: projectReal(join(root, "HOME", "LIBRARY", "keychains"), where),
      dock: projectReal(join(root, "DOCK"), where),
    }, { library: null, homeItself: null, ssh: null, keychains: null, dock: null });
    // The home folder given in small letters to the check itself changes nothing.
    assert.equal(projectReal(join(home, "Library"), { home: join(root, "home"), dockDir: where.dockDir }), null);
    // The comparison itself ignores letter case there, also for paths it is handed as they are.
    assert.equal(forbiddenProject(join(root, "home", "library", "x"), { home, dockDir: where.dockDir, fold: true }), true);
    assert.equal(forbiddenProject(join(root, "dock", "y"), { home, dockDir: join(root, "DOCK"), fold: true }), true);
    // A project written in another case comes back as the volume stores it.
    assert.equal(projectReal(join(root, "home", "WORK", "api"), where), join(home, "work", "api"));
  } finally { rmSync(root, { recursive: true, force: true }); }
});
