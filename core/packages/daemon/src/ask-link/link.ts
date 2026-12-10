/** `dockd ask-link install|uninstall|status`: the `/ask` command for Claude Code (etap 4), separate from the hooks
 *  installer and from `agent-link` (both stay as they are):
 *    - `skill`: `<claudeDir>/skills/ask/SKILL.md` (0644, `texts.ts`);
 *    - `hook`: one group in `hooks.PreSkillShellCommand` of `<claudeDir>/settings.json`, an http hook to the service's
 *      `/ask/typed` (the consent for a typed `/ask`). Added only when Claude Code is known to be
 *      `MIN_CLAUDE_ASK_HOOK` or newer; without it every `/ask` waits for "Send" in modularOS.
 *
 *  Rules:
 *    - idempotent: `install` twice = `unchanged`; `uninstall` without our files = `nothing-to-remove`;
 *    - reversible: before the first change of `settings.json` its bytes go to `<dir>/backups/`, and `uninstall`
 *      puts them back byte for byte while the file is exactly what we wrote; once someone else changed it, only our
 *      group is taken out (the rest stays, keys in place) and an emptied event or `hooks` key goes only if we created it;
 *    - a foreign file, a link or a non-file at `skills/ask` or `SKILL.md` refuses the whole install with no write;
 *      a skill with our marker but edited by the person stays on uninstall (warning `edited`);
 *    - `settings.json` that is not a JSON object, or whose `hooks` is not an object, refuses with no write;
 *    - state in `<dir>/ask-link-state.json`; writes under the shared `<dir>/hooks.lock`.
 *  Nothing here starts a process or changes the app's settings. */
import { createHash } from "node:crypto";
import { lstat, mkdir, readFile, rmdir, unlink } from "node:fs/promises";
import { atomicWrite, backupLabel, childPath, writeBackup } from "../hooks/install";
import { withHooksLock, type HooksLockDeps } from "../hooks/hooks-lock";
import { claudeVersionAtLeast } from "../core/claude-cli";
import { HOOK_EVENT, MIN_CLAUDE_ASK_HOOK, SKILL_TEXT, hookGroup, isKnownSkill, isOurHook, isOwnSkill } from "./texts";

export type AskLinkCommand = "install" | "uninstall" | "status";
export type AskLinkResult = "installed" | "unchanged" | "uninstalled" | "nothing-to-remove" | "ok" | "not-installed" | "partial";
/** `skill`: ours and current / ours, older / missing / edited by the person / foreign. `hook`: in settings / missing /
 *  not supported by this Claude Code (or its version is not known). */
export type SkillState = "installed" | "outdated" | "missing" | "edited" | "foreign";
export type HookState = "installed" | "missing" | "not-supported";

export const ASK_STATE_FILE = "ask-link-state.json";
const STATE_SCHEMA = 1;

export interface AskLinkOptions {
  command: AskLinkCommand;
  claudeDir: string;
  clientDir: string;
  port: number;
  /** Claude Code version (null = not known: no hook). */
  claudeVersion: string | null;
}

export interface AskLinkDeps { now?: () => number; lock?: HooksLockDeps }

export type AskLinkRefusalCode = "foreign-file" | "symlink" | "not-a-file" | "bad-settings";
export class AskLinkRefusal extends Error {
  readonly kind = "refusal" as const;
  constructor(readonly code: AskLinkRefusalCode, message: string, readonly path: string | null = null) { super(message); this.name = "AskLinkRefusal"; }
}

export interface AskLinkReport {
  command: AskLinkCommand;
  result: AskLinkResult;
  skill: SkillState;
  hook: HookState;
  paths: { skill: string; settings: string };
  backups: string[];
  warnings: { code: "edited" | "settings-changed"; message: string; path: string }[];
  summary: string;
}

interface StateDoc {
  schema: number;
  skillSha: string | null;
  createdSkillDirs: string[];
  /** settings.json: did not exist before us; its bytes before our first change (backup path); sha we wrote. */
  settingsCreated: boolean;
  settingsBackup: string | null;
  settingsSha: string | null;
  createdHooksKey: boolean;
  createdEvent: boolean;
}

const errCode = (e: unknown): string | undefined => (e as NodeJS.ErrnoException | null)?.code;
const sha = (b: Uint8Array): string => createHash("sha256").update(b).digest("hex");
const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

export function askLinkPaths(claudeDir: string): { dir: string; skill: string; settings: string } {
  const dir = childPath(childPath(claudeDir, "skills"), "ask");
  return { dir, skill: childPath(dir, "SKILL.md"), settings: childPath(claudeDir, "settings.json") };
}

async function readState(clientDir: string): Promise<StateDoc | null> {
  try {
    const raw = JSON.parse(await readFile(childPath(clientDir, ASK_STATE_FILE), "utf8")) as StateDoc;
    return raw && raw.schema === STATE_SCHEMA ? raw : null;
  } catch (e) {
    if (errCode(e) === "ENOENT" || e instanceof SyntaxError) return null;
    throw e;
  }
}

async function writeState(clientDir: string, s: StateDoc | null): Promise<void> {
  const p = childPath(clientDir, ASK_STATE_FILE);
  if (!s) { try { await unlink(p); } catch (e) { if (errCode(e) !== "ENOENT") throw e; } return; }
  await atomicWrite(p, Buffer.from(`${JSON.stringify(s, null, 2)}\n`, "utf8"), 0o600);
}

type Kind = "absent" | "file" | "link" | "dir" | "other";
async function kindOf(p: string): Promise<Kind> {
  try {
    const st = await lstat(p);
    return st.isSymbolicLink() ? "link" : st.isFile() ? "file" : st.isDirectory() ? "dir" : "other";
  } catch (e) {
    if (errCode(e) === "ENOENT") return "absent";
    if (errCode(e) === "ENOTDIR") return "other";
    throw e;
  }
}

async function skillState(path: string, state: StateDoc | null): Promise<{ state: SkillState; bytes: Buffer | null }> {
  const k = await kindOf(path);
  if (k === "absent") return { state: "missing", bytes: null };
  if (k !== "file") return { state: "foreign", bytes: null };
  const bytes = await readFile(path);
  if (!isOwnSkill(bytes)) return { state: "foreign", bytes };
  if (bytes.equals(Buffer.from(SKILL_TEXT, "utf8"))) return { state: "installed", bytes };
  // Ours from an earlier version (or the sum we wrote): replaced; anything else the person edited.
  if (isKnownSkill(bytes) || (state?.skillSha && sha(bytes) === state.skillSha)) return { state: "outdated", bytes };
  return { state: "edited", bytes };
}

interface Settings { bytes: Buffer | null; data: Record<string, unknown> | null }
async function readSettings(path: string): Promise<Settings> {
  const k = await kindOf(path);
  if (k === "absent") return { bytes: null, data: null };
  // A link (a dotfiles manager) would become a plain file after an atomic write: left alone.
  if (k === "link") throw new AskLinkRefusal("symlink", `${path} is a link, so modularOS left it alone.`, path);
  if (k !== "file") throw new AskLinkRefusal("not-a-file", `${path} is not a file, so modularOS left it alone.`, path);
  const bytes = await readFile(path);
  if (!bytes.toString("utf8").trim()) return { bytes, data: {} };
  let data: unknown;
  try { data = JSON.parse(bytes.toString("utf8")); } catch { throw new AskLinkRefusal("bad-settings", `${path} is not valid JSON, so modularOS left it alone.`, path); }
  if (!isObj(data)) throw new AskLinkRefusal("bad-settings", `${path} is not a JSON object, so modularOS left it alone.`, path);
  if (data.hooks !== undefined && !isObj(data.hooks)) throw new AskLinkRefusal("bad-settings", `"hooks" in ${path} is not an object, so modularOS left it alone.`, path);
  const ev = isObj(data.hooks) ? (data.hooks as Record<string, unknown>)[HOOK_EVENT] : undefined;
  if (ev !== undefined && !Array.isArray(ev)) throw new AskLinkRefusal("bad-settings", `"hooks.${HOOK_EVENT}" in ${path} is not a list, so modularOS left it alone.`, path);
  return { bytes, data };
}

function hasOurHook(data: Record<string, unknown> | null): boolean {
  const ev = data && isObj(data.hooks) ? (data.hooks as Record<string, unknown>)[HOOK_EVENT] : undefined;
  return Array.isArray(ev) && ev.some((g) => isObj(g) && Array.isArray(g.hooks) && g.hooks.some(isOurHook));
}

/** Our hook groups taken out; an emptied event / `hooks` key goes only when we created it. Input not modified. */
function withoutOurHook(data: Record<string, unknown>, s: StateDoc | null): Record<string, unknown> {
  const out = structuredClone(data);
  if (!isObj(out.hooks)) return out;
  const hooks = out.hooks as Record<string, unknown>;
  const ev = hooks[HOOK_EVENT];
  if (!Array.isArray(ev)) return out;
  const kept: unknown[] = [];
  for (const g of ev) {
    if (!isObj(g) || !Array.isArray(g.hooks)) { kept.push(g); continue; }
    const rest = g.hooks.filter((h) => !isOurHook(h));
    if (rest.length === g.hooks.length) kept.push(g);
    else if (rest.length) kept.push({ ...g, hooks: rest });
  }
  if (kept.length || !(s?.createdEvent ?? true)) hooks[HOOK_EVENT] = kept;
  else delete hooks[HOOK_EVENT];
  if (!Object.keys(hooks).length && (s?.createdHooksKey ?? false)) delete out.hooks;
  return out;
}

const serialize = (d: Record<string, unknown>): Buffer => Buffer.from(`${JSON.stringify(d, null, 2)}\n`, "utf8");

export async function runAskLink(o: AskLinkOptions, deps: AskLinkDeps = {}): Promise<AskLinkReport> {
  const p = askLinkPaths(o.claudeDir);
  const supported = claudeVersionAtLeast(o.claudeVersion, MIN_CLAUDE_ASK_HOOK) === true;
  const base = { command: o.command, paths: { skill: p.skill, settings: p.settings }, backups: [] as string[], warnings: [] as AskLinkReport["warnings"] };

  if (o.command === "status") {
    const state = await readState(o.clientDir);
    const sk = await skillState(p.skill, state);
    let hook: HookState = supported ? "missing" : "not-supported";
    try { if (hasOurHook((await readSettings(p.settings)).data)) hook = "installed"; } catch { /* unreadable settings: missing */ }
    const result: AskLinkResult = sk.state === "installed" && (hook === "installed" || hook === "not-supported") ? "ok"
      : sk.state === "missing" && hook !== "installed" ? "not-installed" : "partial";
    return { ...base, result, skill: sk.state, hook, summary: result === "ok" ? "/ask is installed." : result === "not-installed" ? "/ask is not installed." : "/ask is partly installed." };
  }

  return withHooksLock(childPath(o.clientDir, "hooks.lock"), async () => {
    const state = await readState(o.clientDir);
    const now = deps.now ?? Date.now;
    if (o.command === "install") {
      // Checks first: nothing is written when any of them refuses.
      const dirKind = await kindOf(p.dir);
      if (dirKind === "link") throw new AskLinkRefusal("symlink", `${p.dir} is a link, so modularOS left it alone.`, p.dir);
      if (dirKind !== "absent" && dirKind !== "dir") throw new AskLinkRefusal("not-a-file", `${p.dir} is not a folder, so modularOS left it alone.`, p.dir);
      const sk = await skillState(p.skill, state);
      if (sk.state === "foreign") {
        const k = await kindOf(p.skill);
        throw new AskLinkRefusal(k === "link" ? "symlink" : k === "file" ? "foreign-file" : "not-a-file", `${p.skill} is not from modularOS, so modularOS left it alone.`, p.skill);
      }
      const set = await readSettings(p.settings);
      const next: StateDoc = state ?? { schema: STATE_SCHEMA, skillSha: null, createdSkillDirs: [], settingsCreated: false, settingsBackup: null, settingsSha: null, createdHooksKey: false, createdEvent: false };
      let changed = false;
      // Skill.
      if (sk.state === "missing" || sk.state === "outdated") {
        const created: string[] = [];
        for (const d of [childPath(o.claudeDir, "skills"), p.dir]) {
          if (await kindOf(d) === "absent") { await mkdir(d, { mode: 0o755 }).catch((e) => { if (errCode(e) !== "EEXIST") throw e; }); created.push(d); }
        }
        if (sk.bytes) base.backups.push((await writeBackup(childPath(o.clientDir, "backups"), backupLabel(p.skill), sk.bytes, p.skill, now)).path);
        const bytes = Buffer.from(SKILL_TEXT, "utf8");
        await atomicWrite(p.skill, bytes, 0o644);
        next.skillSha = sha(bytes);
        next.createdSkillDirs = [...new Set([...next.createdSkillDirs, ...created])];
        changed = true;
      } else if (sk.state === "edited") {
        base.warnings.push({ code: "edited", message: "The /ask skill was changed by hand, so modularOS kept it.", path: p.skill });
      } else if (!next.skillSha) {
        next.skillSha = sha(sk.bytes!);
      }
      // Hook.
      let hook: HookState = supported ? "missing" : "not-supported";
      if (hasOurHook(set.data)) hook = "installed";
      else if (supported) {
        const data = structuredClone(set.data ?? {});
        if (!isObj(data.hooks)) { data.hooks = {}; if (!next.settingsSha) next.createdHooksKey = true; }
        const hooks = data.hooks as Record<string, unknown>;
        if (!Array.isArray(hooks[HOOK_EVENT])) { hooks[HOOK_EVENT] = []; if (!next.settingsSha) next.createdEvent = true; }
        (hooks[HOOK_EVENT] as unknown[]).push(hookGroup(o.port));
        const bytes = serialize(data);
        if (!next.settingsSha) {
          next.settingsCreated = set.bytes === null;
          if (set.bytes) next.settingsBackup = (await writeBackup(childPath(o.clientDir, "backups"), backupLabel(p.settings), set.bytes, p.settings, now)).path;
          if (next.settingsBackup) base.backups.push(next.settingsBackup);
        }
        await atomicWrite(p.settings, bytes, 0o644);
        next.settingsSha = sha(bytes);
        hook = "installed";
        changed = true;
      }
      await writeState(o.clientDir, next);
      const skillNow = (await skillState(p.skill, next)).state;
      return { ...base, result: changed ? "installed" : "unchanged", skill: skillNow, hook,
        summary: changed ? "/ask is installed." : "/ask was already installed." };
    }

    // uninstall
    let removed = false;
    const sk = await skillState(p.skill, state);
    if (sk.state === "installed" || sk.state === "outdated") {
      await unlink(p.skill);
      removed = true;
      for (const d of [...(state?.createdSkillDirs ?? [p.dir])].reverse()) {
        try { await rmdir(d); } catch (e) { if (errCode(e) !== "ENOENT" && errCode(e) !== "ENOTEMPTY" && errCode(e) !== "EEXIST") throw e; }
      }
    } else if (sk.state === "edited") {
      base.warnings.push({ code: "edited", message: "The /ask skill was changed by hand, so modularOS kept it.", path: p.skill });
    }
    let set: Settings | null = null;
    try { set = await readSettings(p.settings); } catch (e) { if (!(e instanceof AskLinkRefusal)) throw e; }
    if (set && set.bytes && hasOurHook(set.data)) {
      if (state?.settingsSha && sha(set.bytes) === state.settingsSha) {
        // The file is exactly what we wrote: back to the bytes from before (or gone, if we created it).
        if (state.settingsCreated) await unlink(p.settings);
        else if (state.settingsBackup) await atomicWrite(p.settings, await readFile(state.settingsBackup), 0o644);
        else await atomicWrite(p.settings, serialize(withoutOurHook(set.data!, state)), 0o644);
      } else {
        await atomicWrite(p.settings, serialize(withoutOurHook(set.data!, state)), 0o644);
        base.warnings.push({ code: "settings-changed", message: "settings.json changed after /ask was installed, so only the /ask hook was taken out.", path: p.settings });
      }
      removed = true;
    }
    await writeState(o.clientDir, null);
    return { ...base, result: removed ? "uninstalled" : "nothing-to-remove", skill: (await skillState(p.skill, null)).state, hook: "missing",
      summary: removed ? "/ask is removed." : "/ask was not installed." };
  }, deps.lock);
}
