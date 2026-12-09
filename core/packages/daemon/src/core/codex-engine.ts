/** Glauka's model on Codex: when this Mac has no Claude Code but has Codex, the talk, drafts, notes, advisors and agent
 *  cards think through one `codex exec` call each, in place of `claude -p`.
 *
 *  - No shell: the binary, a fixed list of arguments, a fresh empty folder after `-C`; the input goes to stdin only.
 *  - Read-only sandbox, approvals never asked, and nothing of the person's Codex setup rides along: no user config,
 *    rules, hooks (so the call never reports itself to the service as a session), memories, plugins, apps, shell or
 *    exec tools, image viewer, browser, web search, login shell, update check or app server. `--ephemeral` keeps the
 *    call off the session files. Login still comes from Codex's own home (`--ignore-user-config` keeps auth).
 *  - The environment is built from nothing out of a short list (`codexEngineEnv`): no keys, tokens or loader variables;
 *    `CODEX_HOME` passes, so a Codex kept in its own home finds its login there.
 *  - The answer shape comes from `--output-schema`. Codex asks for strict output, so the schema is made strict here
 *    (every field required, optional ones nullable, no string length keywords) and the answer is fitted back to the
 *    original (nulls of optional fields dropped, strings and lists cut to their limits).
 *  - The JSONL stream is read under limits (one line, the whole stream). Success needs `thread.started`,
 *    `turn.completed` and an agent message; anything else is a failure, whatever the exit code says.
 *  - Timeout, too much output, a client that left and `stop()` end the whole process tree (`proc-tree.ts`).
 *  - The call's folder (schema, image, empty work folder) is removed when the call ends. Nothing is logged here. */
import { spawn, type ChildProcess } from "node:child_process";
import { mkdtemp, mkdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CodexStream, codexEnv } from "../multiplayer/codex-exec";
import { CODEX_LINE_MAX, CODEX_OUTPUT_MAX, CODEX_STOP_GRACE_MS, CODEX_STOP_VERIFY_MS } from "../multiplayer/constants";
import { stopTree, type PsRun } from "../multiplayer/proc-tree";

/** Codex features turned off in every engine call (each is a tool, a side channel or a background job). */
export const CODEX_ENGINE_OFF: readonly string[] = Object.freeze([
  "hooks", "memories", "plugins", "apps", "daemon_auto_start", "shell_tool", "unified_exec", "shell_snapshot", "view_image",
  "browser_use", "computer_use", "in_app_updates", "skill_search", "tool_suggest",
]);

/** A TOML basic string (the `-c key=value` form): JSON string escapes are valid TOML. */
function toml(s: string): string { return JSON.stringify(s); }

/** The arguments of one engine call, in order. `work` is an empty folder; the input is stdin (`-`). */
export function codexEngineArgs(o: { work: string; schemaFile: string; system: string; image?: string | null }): string[] {
  return [
    "exec", "--json", "-s", "read-only", "-C", o.work, "--skip-git-repo-check", "--ephemeral",
    "--ignore-user-config", "--ignore-rules",
    ...CODEX_ENGINE_OFF.flatMap((f) => ["--disable", f]),
    "-c", "check_for_update_on_startup=false", "-c", "approval_policy=\"never\"", "-c", "allow_login_shell=false",
    "-c", "shell_environment_policy.inherit=\"core\"", "-c", "web_search=\"disabled\"", "-c", "model_reasoning_effort=\"low\"",
    "-c", `developer_instructions=${toml(o.system)}`,
    "--output-schema", o.schemaFile,
    ...(o.image ? ["-i", o.image] : []),
    "--color", "never", "-",
  ];
}

/** The environment of a call: the Multiplayer task list (`codexEnv`) plus `CODEX_HOME`, where Codex keeps its login. */
export function codexEngineEnv(src: NodeJS.ProcessEnv, bin: string): Record<string, string> {
  const env = codexEnv(src, bin);
  if (typeof src.CODEX_HOME === "string" && src.CODEX_HOME.startsWith("/")) env.CODEX_HOME = src.CODEX_HOME;
  return env;
}

type Json = Record<string, unknown>;
const isObj = (v: unknown): v is Json => !!v && typeof v === "object" && !Array.isArray(v);
/** Keywords strict output does not take; the fit below enforces the length ones. */
const DROP = new Set(["maxLength", "minLength"]);

/** The schema Codex gets: every object closed and with all its fields required; a field that was optional takes null. */
export function strictSchema(schema: unknown): unknown {
  if (Array.isArray(schema)) return schema.map(strictSchema);
  if (!isObj(schema)) return schema;
  const out: Json = {};
  for (const [k, v] of Object.entries(schema)) {
    if (DROP.has(k)) continue;
    if (k === "properties" && isObj(v)) {
      const props: Json = {};
      for (const [pk, pv] of Object.entries(v)) props[pk] = strictSchema(pv);
      out.properties = props;
    } else out[k] = k === "enum" || k === "required" ? v : strictSchema(v);
  }
  if (schema.type === "object" && isObj(out.properties)) {
    const props = out.properties as Json;
    const req = new Set(Array.isArray(schema.required) ? schema.required as string[] : []);
    for (const k of Object.keys(props)) if (!req.has(k)) props[k] = { anyOf: [props[k], { type: "null" }] };
    out.required = Object.keys(props);
    out.additionalProperties = false;
  }
  return out;
}

/** The answer fitted back to the original schema: null of an optional field dropped, strings and lists cut to their
 *  limits, unknown fields of a closed object dropped. Values of a wrong type stay for the caller's own checks. */
export function fitToSchema(value: unknown, schema: unknown): unknown {
  if (!isObj(schema)) return value;
  if (typeof value === "string" && typeof schema.maxLength === "number") return [...value].slice(0, schema.maxLength).join("");
  if (Array.isArray(value)) {
    const items = value.slice(0, typeof schema.maxItems === "number" ? schema.maxItems : value.length);
    return items.map((x) => fitToSchema(x, schema.items));
  }
  if (isObj(value) && isObj(schema.properties)) {
    const props = schema.properties as Json;
    const req = new Set(Array.isArray(schema.required) ? schema.required as string[] : []);
    const out: Json = {};
    for (const [k, v] of Object.entries(value)) {
      if (!(k in props)) { if (schema.additionalProperties === false) continue; out[k] = v; continue; }
      if (v === null && !req.has(k)) continue;
      out[k] = fitToSchema(v, props[k]);
    }
    return out;
  }
  return value;
}

/** Why a call failed, as a class (never text from the process). */
export type CodexEngineFail = "no-codex" | "timeout" | "client-gone" | "stopped" | "too-much-output" | "bad-output" | "codex-error";
export class CodexEngineError extends Error {
  constructor(readonly cls: CodexEngineFail) { super(`codex engine: ${cls}`); }
}

export interface CodexEngineCall {
  bin: string;
  /** The original schema (as for `claude --json-schema`); made strict for Codex, the answer fitted back to it. */
  schema: object;
  system: string;
  /** Text on stdin (the caller's JSON input). */
  input: string;
  timeoutMs: number;
  signal?: AbortSignal;
  /** An image for the prompt (base64), written into the call's folder and attached with `-i`. */
  image?: { mediaType: string; data: string } | null;
}

export interface CodexEngineOptions {
  /** Where the environment is taken from (the service's own by default). */
  env?: NodeJS.ProcessEnv;
  /** Parent folder of call folders (tests); the system temp folder by default. */
  tmp?: string;
  ps?: PsRun;
  graceMs?: number;
  verifyMs?: number;
  lineMax?: number;
  outputMax?: number;
}

interface Live { pid: number; stopping: Promise<boolean> | null; why: CodexEngineFail | null; end: (why: CodexEngineFail) => void }

const EXT: Record<string, string> = { "image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/gif": "gif" };

/** Runs engine calls and ends every one of them on `stop()`. One instance per service. */
export class CodexEngine {
  private readonly live = new Set<Live>();
  private stopped = false;
  /** Processes started (tests count starts without relying on the stand-in binary). */
  spawned = 0;

  constructor(private readonly o: CodexEngineOptions = {}) {}

  /** Calls with a live process (tests). */
  get running(): number { return this.live.size; }

  /** One call: the fitted answer, or `CodexEngineError` with the class of the failure. */
  async run(c: CodexEngineCall): Promise<unknown> {
    if (this.stopped) throw new CodexEngineError("stopped");
    if (c.signal?.aborted) throw new CodexEngineError("client-gone");
    const dir = await mkdtemp(join(this.o.tmp ?? tmpdir(), "mc-glauka-codex-"));
    try {
      const work = join(dir, "work");
      await mkdir(work, { mode: 0o700 });
      const schemaFile = join(dir, "schema.json");
      await writeFile(schemaFile, JSON.stringify(strictSchema(c.schema)), { mode: 0o600 });
      let image: string | null = null;
      if (c.image) {
        image = join(dir, `image.${EXT[c.image.mediaType] ?? "png"}`);
        await writeFile(image, Buffer.from(c.image.data, "base64"), { mode: 0o600 });
      }
      if (this.stopped) throw new CodexEngineError("stopped");
      if (c.signal?.aborted) throw new CodexEngineError("client-gone");
      const text = await this.spawnOnce(c, codexEngineArgs({ work, schemaFile, system: c.system, image }), work);
      let parsed: unknown;
      try { parsed = JSON.parse(text); } catch { throw new CodexEngineError("bad-output"); }
      return fitToSchema(parsed, c.schema);
    } finally {
      await rm(dir, { recursive: true, force: true }).catch(() => undefined);
    }
  }

  private spawnOnce(c: CodexEngineCall, args: string[], cwd: string): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      let child: ChildProcess;
      try {
        this.spawned++;
        child = spawn(c.bin, args, { cwd, env: codexEngineEnv(this.o.env ?? process.env, c.bin), stdio: ["pipe", "pipe", "ignore"], detached: true, shell: false });
      } catch { reject(new CodexEngineError("no-codex")); return; }
      const pid = child.pid;
      if (!pid) {
        child.once("error", () => reject(new CodexEngineError("no-codex")));
        return;
      }
      const run: Live = { pid, stopping: null, why: null, end: (why) => {
        if (run.stopping) return;
        run.why = why;
        run.stopping = stopTree(pid, { graceMs: this.o.graceMs ?? CODEX_STOP_GRACE_MS, verifyMs: this.o.verifyMs ?? CODEX_STOP_VERIFY_MS, ps: this.o.ps });
      } };
      const end = run.end;
      this.live.add(run);
      const stream = new CodexStream(this.o.lineMax ?? CODEX_LINE_MAX, this.o.outputMax ?? CODEX_OUTPUT_MAX);
      child.stdout?.on("data", (b: Buffer) => { if (!stream.feed(b)) { child.stdout?.removeAllListeners("data"); child.stdout?.resume(); end("too-much-output"); } });
      const timer = setTimeout(() => end("timeout"), c.timeoutMs);
      timer.unref?.();
      const onAbort = (): void => end("client-gone");
      c.signal?.addEventListener("abort", onAbort, { once: true });
      child.once("error", () => { /* `close` follows */ });
      child.stdin?.on("error", () => undefined);
      child.stdin?.end(c.input);
      child.once("close", () => {
        clearTimeout(timer);
        c.signal?.removeEventListener("abort", onAbort);
        const finish = (): void => {
          this.live.delete(run);
          if (run.why) return reject(new CodexEngineError(run.why));
          if (this.stopped) return reject(new CodexEngineError("stopped"));
          const r = stream.close();
          if (r.overflow) return reject(new CodexEngineError("too-much-output"));
          if (!r.threadStarted || r.end !== "completed" || r.lastMessage === null) return reject(new CodexEngineError("codex-error"));
          resolve(r.lastMessage);
        };
        // A stop under way finishes first: the call ends only when its whole tree was signalled.
        if (run.stopping) void run.stopping.then(finish, finish); else finish();
      });
    });
  }

  /** Ends every running call (the whole tree of each); later calls fail `stopped`. */
  async stop(): Promise<void> {
    this.stopped = true;
    const all = [...this.live];
    for (const r of all) r.end("stopped");
    await Promise.all(all.map((r) => r.stopping ?? Promise.resolve(true)));
  }
}
