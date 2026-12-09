/** WP1-C4 (spec D5 v2 §6.3, §11.2; O-11, O-12; K0-15): shim Node `dock-hook.cjs` w trybie `--observe`.
 *  Pięć testów `--observe` przeniesionych z `hooks/test-dock-hook.py` (nazwy 1:1) plus odstępstwa
 *  i kontrakty. Shim uruchamiany jak w produkcji: `/bin/sh <dir>/dock-hook.sh …` (launcher z
 *  `launcherScript(process.execPath, <tmp>/dock-hook.cjs)`), serwer testowy w procesie. Plik shima
 *  buduje scripts/test.mjs obok `MC_DOCKD_BUNDLE` (ten sam tekst co osadzony `mc:dock-hook-shim`).
 *  Bez Pythona. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createServer, type IncomingMessage } from "node:http";
import { existsSync } from "node:fs";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import HOOK_SHIM from "../hooks/shim-text";
import { LAUNCHER_MODE, launcherScript } from "../hooks/launcher";
import { startDockServer, type DockServerHooks } from "../core/dock-server";
import { PeerGuard } from "../core/peer-guard";
import { SessionStore } from "../session-store";

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
const MAX_BYTES = 512 * 1024;
const ENV_KEYS = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM", "CLAUDE_CODE_ENTRYPOINT"];
const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const SHIM = BUNDLE ? join(dirname(BUNDLE), "dock-hook.cjs") : null;
const NO_SHIM = !SHIM || !existsSync(SHIM) ? "brak dock-hook.cjs obok MC_DOCKD_BUNDLE (uruchom przez scripts/test.mjs)" : false;

type T = { after(fn: () => unknown): void };

/** Launcher w katalogu tymczasowym: prawdziwy node testu + zbudowany shim. */
async function launcher(t: T): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "mc-shim-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const path = join(dir, "dock-hook.sh");
  await writeFile(path, launcherScript(process.execPath, SHIM!), { mode: LAUNCHER_MODE });
  return path;
}

interface Run { code: number | null; signal: NodeJS.Signals | null; stdout: Buffer; stderr: Buffer; ms: number; stdinError: string | null }
/** Jak `run_client` w Pythonie: env bez zmiennych terminala, payload na stdin, limit 5 s. */
function runHook(launcherPath: string, args: string[], payload: unknown, env: Record<string, string> = {}): Promise<Run> {
  const full: NodeJS.ProcessEnv = { ...process.env, MC_DOCK: "2" };
  for (const k of [...ENV_KEYS, "MC_HOOK_PPID"]) delete full[k];
  Object.assign(full, env);
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(typeof payload === "string" ? payload : JSON.stringify(payload), "utf8");
  return new Promise((resolve, reject) => {
    const started = process.hrtime.bigint();
    const child = spawn("/bin/sh", [launcherPath, ...args], { env: full, stdio: ["pipe", "pipe", "pipe"] });
    const out: Buffer[] = [];
    const err: Buffer[] = [];
    let stdinError: string | null = null;
    child.stdout.on("data", (c: Buffer) => out.push(c));
    child.stderr.on("data", (c: Buffer) => err.push(c));
    child.stdin.on("error", (e: NodeJS.ErrnoException) => { stdinError = e.code ?? String(e); });
    const timer = setTimeout(() => child.kill("SIGKILL"), 5000);
    child.on("error", reject);
    child.on("close", (code, signal) => {
      clearTimeout(timer);
      resolve({ code, signal, stdout: Buffer.concat(out), stderr: Buffer.concat(err), stdinError,
        ms: Number(process.hrtime.bigint() - started) / 1e6 });
    });
    child.stdin.end(data);
  });
}

interface Received { path: string; dock: string | undefined; type: string | undefined; raw: string; body: Record<string, any> }
/** Serwer jak `with_server` w Pythonie: zapisuje żądania, odpowiada `result` z kodem `status`. */
async function server(t: T, result: unknown = {}, status = 200): Promise<{ port: number; received: Received[] }> {
  const received: Received[] = [];
  const srv = createServer((req: IncomingMessage, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => {
      const raw = Buffer.concat(chunks).toString("utf8");
      received.push({ path: req.url ?? "", dock: req.headers["x-mc-dock"] as string | undefined,
        type: req.headers["content-type"], raw, body: JSON.parse(raw) });
      res.writeHead(status, { "Content-Type": "application/json" });
      res.end(JSON.stringify(result));
    });
  });
  await new Promise<void>((r) => srv.listen(0, "127.0.0.1", r));
  t.after(() => new Promise<void>((r) => srv.close(() => r())));
  return { port: (srv.address() as { port: number }).port, received };
}

/** Wolny port bez nasłuchu (odmowa połączenia). */
async function closedPort(): Promise<number> {
  const srv = createServer();
  await new Promise<void>((r) => srv.listen(0, "127.0.0.1", r));
  const port = (srv.address() as { port: number }).port;
  await new Promise<void>((r) => srv.close(() => r()));
  return port;
}

const silent = (r: Run, label = "") => {
  assert.equal(r.code, 0, `${label} kod ${r.code} (sygnał ${r.signal})`);
  assert.equal(r.stdout.length, 0, `${label} stdout: ${r.stdout}`);
  assert.equal(r.stderr.length, 0, `${label} stderr: ${r.stderr}`);
};

test("observe without server is silent and fast", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const port = await closedPort();
  const times: number[] = [];
  for (let i = 0; i < 10; i++) {
    const r = await runHook(sh, ["--observe", "--port", String(port)], { session_id: SID, hook_event_name: "Stop" });
    silent(r, `przebieg ${i}`);
    assert.ok(r.ms < 1000, `przebieg ${i}: ${r.ms.toFixed(0)} ms (próg 1 s jak w Pythonie)`);
    times.push(r.ms);
  }
  times.sort((a, b) => a - b);
  // H-5 (spec D5 §12.2): zimny start shima ≤ 150 ms p95 — pomiar do dziennika, asercja tylko na progu 1 s.
  t.diagnostic(`H-5: launcher + node + shim bez serwera, 10 przebiegów: mediana ${times[4].toFixed(0)} ms, p95 ${times[9].toFixed(0)} ms`);
});

test("observe trims payload and adds agent and env", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t, { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "allow" } });
  const prompt = "TAJNY prompt 🙂 z emoji 👩‍💻";
  const message = "🙂".repeat(200) + "KONIEC";
  const payload = { session_id: SID, hook_event_name: "UserPromptSubmit", cwd: "/w", transcript_path: "/t.jsonl",
    turn_id: "turn-1", prompt, tool_input: { command: "cat .env" }, tool_response: { stdout: "sekret" },
    last_assistant_message: message, nieznane: 1, error: { type: "rate_limit", details: "treść odpowiedzi" }, model: "claude-opus" };
  const r = await runHook(sh, ["--observe", "--agent", "codex", "--port", String(port)], payload,
    { MC_TERMINAL_ID: "mc-3", TERM_SESSION_ID: "w0t1p0:X", TERM_PROGRAM: "" });
  silent(r);
  assert.equal(received.length, 1);
  const req = received[0];
  assert.deepEqual([req.path, req.dock, req.type], ["/hook/observe", "1", "application/json"]);
  const body = req.body;
  for (const secret of ["prompt", "tool_input", "tool_response", "last_assistant_message", "nieznane"]) assert.equal(secret in body, false, secret);
  assert.equal(req.raw.includes("TAJNY"), false);
  assert.equal(req.raw.includes("treść odpowiedzi"), false);
  assert.equal(req.raw.includes("sekret"), false);
  assert.equal(body.prompt_chars, [...prompt].length, "punkty kodowe jak len() w Pythonie, nie jednostki UTF-16");
  assert.notEqual(body.prompt_chars, prompt.length);
  assert.equal(body.last_assistant_head, "🙂".repeat(160), "160 punktów kodowych, bez rozcinania par surogatów");
  assert.deepEqual(body.error, { type: "rate_limit" });
  assert.equal(body.mc_agent, "codex");
  assert.deepEqual(body.mc_env, { MC_TERMINAL_ID: "mc-3", TERM_SESSION_ID: "w0t1p0:X" }, "puste zmienne pominięte, brak entrypointu");
  assert.ok(Number.isInteger(body.mc_pid) && body.mc_pid > 0);
  assert.ok(Number.isInteger(body.mc_ppid) && body.mc_ppid > 0);
  assert.equal("mc_tty" in body, false, "O-11: mc_tty pomijane");
  for (const key of ["session_id", "hook_event_name", "cwd", "transcript_path", "turn_id", "model"]) assert.equal(body[key], (payload as any)[key], key);
  // Kolejność kluczy jak słownik w DH: OBSERVE_FIELDS, potem prompt_chars, last_assistant_head, mc_*.
  assert.deepEqual(Object.keys(body), ["session_id", "hook_event_name", "cwd", "transcript_path", "model", "error", "turn_id",
    "prompt_chars", "last_assistant_head", "mc_agent", "mc_pid", "mc_ppid", "mc_env"]);
});

test("observe SessionStart claude carries terminal env and entrypoint", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const payload = { session_id: SID, hook_event_name: "SessionStart", cwd: "/w", transcript_path: "/t.jsonl",
    source: "resume", model: "claude-opus", prompt: "TAJNE" };
  const r = await runHook(sh, ["--observe", "--agent", "claude", "--port-ignored", "--port", String(port)], payload,
    { MC_TERMINAL_ID: "obsidian:abc:0:3", TERM_SESSION_ID: "w1t0p0:Y", TERM_PROGRAM: "Apple_Terminal", CLAUDE_CODE_ENTRYPOINT: "cli" });
  silent(r);
  assert.equal(received.length, 1);
  const body = received[0].body;
  assert.equal(received[0].path, "/hook/observe");
  assert.equal(body.mc_agent, "claude");
  assert.equal(body.source, "resume");
  assert.deepEqual(body.mc_env, { MC_TERMINAL_ID: "obsidian:abc:0:3", TERM_SESSION_ID: "w1t0p0:Y",
    TERM_PROGRAM: "Apple_Terminal", CLAUDE_CODE_ENTRYPOINT: "cli" }, "O-12: ENV_KEYS = 4 klucze");
  assert.deepEqual(Object.keys(body.mc_env), ENV_KEYS);
  assert.equal("prompt" in body, false);
  assert.equal(received[0].raw.includes("TAJNE"), false);
  assert.equal(body.prompt_chars, 5);
});

test("observe oversized payload keeps only top-level ids", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const payload = { session_id: SID, hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "exec-1",
    tool_response: { stdout: "z".repeat(700 * 1024), tool_name: "podróbka" }, model: "claude-opus" };
  const r = await runHook(sh, ["--observe", "--agent", "codex", "--port", String(port)], payload);
  silent(r);
  assert.equal(r.stdinError, null, "nadmiar stdin wyczytany do końca (bez EPIPE u agenta)");
  assert.equal(received.length, 1);
  const body = received[0].body;
  assert.deepEqual([body.session_id, body.hook_event_name, body.tool_name, body.tool_use_id], [SID, "PostToolUse", "Bash", "exec-1"]);
  assert.equal("tool_response" in body, false);
  assert.equal("model" in body, false, "spoza RESCUE_FIELDS przepada");
  assert.equal(body.mc_agent, "codex");
});

test("observe garbage and unknown args exit zero", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const P = String(port);
  const ok = { session_id: SID, hook_event_name: "Stop" };
  const cases: Array<[string, string[], unknown]> = [
    ["zły JSON", ["--observe", "--port", P], "{nie json"],
    ["nieznana flaga + tablica", ["--observe", "--nowa-flaga", "--port", P], "[]"],
    ["--port x (Python)", ["--port", "x", "--port", P], "{}"],
    ["--observe --port x", ["--observe", "--port", "x", "--port", P], ok],
    ["port 70000", ["--observe", "--port", "70000"], ok],
    ["port 0", ["--observe", "--port", "0"], ok],
    ["port ujemny", ["--observe", "--port", "-5"], ok],
    ["--agent spoza listy", ["--observe", "--agent", "gemini", "--port", P], ok],
    ["--agent bez wartości", ["--observe", "--port", P, "--agent"], ok],
    ["--port bez wartości (następna flaga)", ["--observe", "--port", "--agent", "claude"], ok],
    ["--observe i --decide naraz", ["--observe", "--decide", "--port", P], ok],
    ["--observe=1", ["--observe=1", "--port", P], ok],
    ["session_id nie napis", ["--observe", "--port", P], { session_id: 5, hook_event_name: "Stop" }],
    ["bez session_id", ["--observe", "--port", P], { hook_event_name: "Stop" }],
    ["pusty stdin", ["--observe", "--port", P], ""],
    ["zły UTF-8 (UnicodeDecodeError w Pythonie)", ["--observe", "--port", P],
      Buffer.concat([Buffer.from(`{"session_id":"${SID}","cwd":"`), Buffer.from([0xff, 0xfe]), Buffer.from(`"}`)])],
    // Świadoma różnica: json.loads w Pythonie przyjmuje NaN (i wysłałby), JSON.parse nie; Claude Code ani Codex
    // nie wysyłają NaN (JSON.stringify/serde dają null), a skutek to brak zdarzenia, nie błąd agenta.
    ["NaN (JS go nie zna)", ["--observe", "--port", P], `{"session_id":"${SID}","x":NaN}`],
  ];
  for (const [label, args, data] of cases) silent(await runHook(sh, args, data), label);
  assert.deepEqual(received.map((r) => r.body), [], "żaden przypadek nie wysłał żądania");
  // Kontrola czułości: ten sam serwer przyjmuje poprawne wywołanie.
  silent(await runHook(sh, ["--observe", "--port", P], ok), "kontrola");
  assert.equal(received.length, 1);
});

test("--decide and no mode exit 0 without request", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const allow = { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } };
  const { port, received } = await server(t, allow);
  const payload = { hook_event_name: "PermissionRequest", session_id: SID, tool_name: "Bash", tool_input: { command: "npm test" } };
  const P = String(port);
  for (const args of [["--decide", "--port", P], ["--port", P], ["--agent", "claude", "--port", P], ["--port", P, "--", "--observe"]]) {
    silent(await runHook(sh, args, payload), JSON.stringify(args));
  }
  assert.deepEqual(received, [], "O-11: shim Node nie obsługuje --decide ani starego trybu — bez żądania i bez decyzji na stdout");
});

test("observe: formy argparse --agent=codex i --port=N, ostatnia wartość wygrywa", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  silent(await runHook(sh, ["--observe", "--agent", "claude", "--agent=codex", "--port=1", `--port=${port}`], { session_id: SID, hook_event_name: "Stop" }));
  assert.equal(received.length, 1);
  assert.equal(received[0].body.mc_agent, "codex");
  silent(await runHook(sh, ["--observe", "--port", String(port)], { session_id: SID, hook_event_name: "Stop" }));
  assert.equal(received[1].body.mc_agent, "claude", "domyślny agent");
});

test("observe: pole error — obiekt → {type,name} z napisów, napis i null bez zmian, inne typy usunięte", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const cases: Array<[unknown, unknown]> = [
    [{ type: "overloaded", name: "APIError", message: "treść", status: 529 }, { type: "overloaded", name: "APIError" }],
    [{ type: 5, name: ["x"] }, {}],
    ["rate_limit", "rate_limit"],
    [null, null],
    [[1, 2], undefined],
    [7, undefined],
    [true, undefined],
  ];
  for (const [error] of cases) silent(await runHook(sh, ["--observe", "--port", String(port)], { session_id: SID, hook_event_name: "StopFailure", error }));
  assert.equal(received.length, cases.length);
  cases.forEach(([input, want], i) => {
    const body = received[i].body;
    if (want === undefined) assert.equal("error" in body, false, JSON.stringify(input));
    else assert.deepEqual(body.error, want, JSON.stringify(input));
  });
  assert.equal(received.some((r) => r.raw.includes("treść")), false);
});

test("observe: granica 512 KiB — dokładnie limit parsowany w całości, bajt więcej → tylko ratowane pola", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const frame = (pad: number) => `{"session_id":"${SID}","hook_event_name":"PostToolUse","model":"m","tool_response":"${"z".repeat(pad)}"}`;
  const base = Buffer.byteLength(frame(0));
  const exact = frame(MAX_BYTES - base);
  assert.equal(Buffer.byteLength(exact), MAX_BYTES);
  silent(await runHook(sh, ["--observe", "--port", String(port)], exact));
  silent(await runHook(sh, ["--observe", "--port", String(port)], frame(MAX_BYTES - base + 1)));
  assert.equal(received.length, 2);
  assert.equal(received[0].body.model, "m", "≤ 512 KiB: pełny JSON");
  assert.equal("model" in received[1].body, false, "> 512 KiB: ratowanie pól z początku");
  assert.equal(received[1].body.session_id, SID);
});

test("observe: ciało ponad 512 KiB po przycięciu nie jest wysyłane; BOM UTF-8 przyjęty jak json.loads(bytes)", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const { port, received } = await server(t);
  const head = `{"session_id":"${SID}","cwd":"`;
  const tail = `"}`;
  // Payload ≤ limit, a ciało po dołożeniu mc_agent/mc_pid/mc_ppid > limit → bez wysyłki (DH:153-154).
  const payload = head + "c".repeat(MAX_BYTES - Buffer.byteLength(head + tail) - 10) + tail;
  assert.ok(Buffer.byteLength(payload) <= MAX_BYTES);
  silent(await runHook(sh, ["--observe", "--port", String(port)], payload));
  assert.equal(received.length, 0);
  silent(await runHook(sh, ["--observe", "--port", String(port)], Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(JSON.stringify({ session_id: SID, hook_event_name: "Stop" }))])));
  assert.equal(received.length, 1, "BOM zdjęty (utf-8-sig), jak Python");
  assert.equal(received[0].body.hook_event_name, "Stop");
});

test("observe: serwer, który nie odpowiada, nie zatrzymuje shima dłużej niż limit odczytu 2 s", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const srv = createServer(() => { /* bez odpowiedzi */ });
  await new Promise<void>((r) => srv.listen(0, "127.0.0.1", r));
  t.after(() => { srv.closeAllConnections(); return new Promise<void>((r) => srv.close(() => r())); });
  const r = await runHook(sh, ["--observe", "--port", String((srv.address() as { port: number }).port)], { session_id: SID, hook_event_name: "Stop" });
  silent(r);
  assert.ok(r.ms >= 1500 && r.ms < 4000, `${r.ms.toFixed(0)} ms (limit bezczynności 2 s)`);
});

test("observe przez launcher dochodzi do serwera tablicy: SessionStart wiąże terminal z mc_env", { skip: NO_SHIM }, async (t) => {
  const sh = await launcher(t);
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore() };
  const dock = await startDockServer(0, hooks, { viewerTimeoutMs: 5000, peerGuard: PeerGuard.fixed("human") });
  t.after(() => dock.close());
  const payload = { session_id: SID, hook_event_name: "SessionStart", source: "startup", cwd: "/w", transcript_path: "/t.jsonl" };
  silent(await runHook(sh, ["--observe", "--agent", "claude", "--port", String(dock.port)], payload,
    { MC_TERMINAL_ID: "obsidian:abc:0:3", TERM_SESSION_ID: "w1t0p0:Y", TERM_PROGRAM: "Apple_Terminal", CLAUDE_CODE_ENTRYPOINT: "cli" }));
  const base = `http://127.0.0.1:${dock.port}`;
  let rec: any;
  for (let i = 0; i < 200 && !rec; i++) {
    rec = ((await (await fetch(base + "/api/sessions")).json()) as any).sessions.find((s: any) => s.sid === SID);
    if (!rec) await new Promise((r) => setTimeout(r, 10));
  }
  assert.ok(rec, "sesja z SessionStart przez shim Node");
  assert.equal(rec.agent, "claude");
  assert.deepEqual(rec.terminal, { mcTerminalId: "obsidian:abc:0:3", termSessionId: "w1t0p0:Y", termProgram: "Apple_Terminal", tty: null });
  const health = (await (await fetch(base + "/api/health")).json()) as any;
  assert.equal(health.hooks.observed, 1);
  assert.equal(health.hooks.rejected, 0);
});

test("embedded shim equals dist file", { skip: NO_SHIM }, async () => {
  const file = await readFile(SHIM!);
  assert.ok(typeof HOOK_SHIM === "string" && HOOK_SHIM.length > 1000);
  assert.ok(file.equals(Buffer.from(HOOK_SHIM, "utf8")), "bajty dock-hook.cjs obok MC_DOCKD_BUNDLE == tekst mc:dock-hook-shim");
  const sha = (b: Buffer | string) => createHash("sha256").update(b).digest("hex");
  assert.equal(sha(file), sha(HOOK_SHIM));
  assert.ok(HOOK_SHIM.includes("/hook/observe"));
  assert.ok(HOOK_SHIM.includes("CLAUDE_CODE_ENTRYPOINT"));
  // Samodzielny bundel: wyłącznie moduły node:* (D5 §6.3), żadnych zasobów demona.
  const requires = [...HOOK_SHIM.matchAll(/\brequire\(\s*["']([^"']+)["']\s*\)/g)].map((m) => m[1]);
  assert.ok(requires.length > 0);
  assert.deepEqual(requires.filter((r) => !r.startsWith("node:")), []);
  assert.ok(HOOK_SHIM.length < 64 * 1024, `mały bundel (${HOOK_SHIM.length} B)`);
});
