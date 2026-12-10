/** Trasy `/api/agent/*` na prawdziwym serwerze tablicy (agent-routes.ts): werdykt na każdej trasie, także odczytu,
 *  jedna ramka `app.do` z całą paczką, wynik wyłącznie od aplikacji, pola z kontraktu, sekret i wartość osobista poza
 *  odpowiedzią, przełącznik, limit `show`, host o pid nadzorcy i liczniki wierszy `monitor=1`. Atrapy: tabela procesów
 *  z `ps`, lsof, host aplikacji. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import { AGENT_REFUSAL_TEXT } from "./agent-routes";
import { AGENT_CAUSES, isLateKey, TAILSCALE_APP_FRESH_MS, TAILSCALE_APP_WAIT_MS } from "../agent-ops/wire";
import { AgentTurns, ServiceTree } from "./agent-verdict";
import { identifyPeer, PeerGuard, type PeerInfo } from "./peer-guard";
import { ProcTable } from "../proc-table";
import { HostRegistry, RemoteHost, type AppHost, type AppOp, type AppReply } from "../hosts";
import { SessionStore } from "../session-store";
import type { DaemonCmdFrame, HostCmdArgs } from "@mc/shared";
import type { AgentAskBridge, AskReply } from "./agent-ask-routes";
import type { TakenAsk } from "../multiplayer/ask-typed";

const PKG = "/Applications/modularOS.app";
const NODE = `${PKG}/Contents/Helpers/node`;
const CLI = `${PKG}/Contents/Resources/daemon/modularos.cjs`;
const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const SELF = 900;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  100     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  101   100 ttys001  Ss   10:00 -zsh",
  `  200   101 ttys001  S+   09:00 claude --session-id ${SID}`,
  "  201   200 ttys001  S    00:01 /bin/zsh -c modularos",
  `  202   201 ttys001  S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  "  203   201 ttys001  S    00:01 curl -s -X POST http://127.0.0.1:47960/api/agent/change",
  `  110   101 ttys001  S    00:01 ${NODE} ${CLI} status`,
  `  900     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
  "  910   900 ??       Ss   00:10 codex exec --sandbox workspace-write",
  `  912   910 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
  `  920     1 ??       S    00:01 ${NODE} ${CLI} set notch.sound=on`,
].join("\n");
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [202, 201, 201], [203, 201, 201],
  [110, 101, 110], [SELF, 1, 800], [910, SELF, 910], [912, 910, 910], [920, 1, 910]];

type Client = number | "remote" | "lsof-fails";

/** Atrapa aplikacji: zapisuje ramki, odpowiada z kolejki (`replies[op]`), domyślnie `applied` dla paczki. */
class FakeApp implements AppHost {
  readonly hello = { hostId: "app-1", app: "moduleone" as const, pid: 4321, vaultPath: null };
  calls: { op: AppOp; args: unknown }[] = [];
  replies: Partial<Record<AppOp, AppReply[]>> = {};
  values: Record<string, string> = {};
  entries: Record<string, string>[] = [];
  async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
    this.calls.push({ op, args });
    const q = this.replies[op];
    if (q?.length) return q.shift() as AppReply<K>;
    if (op === "app.read") return { ok: true, value: { values: this.values } } as AppReply<K>;
    if (op === "app.log") return { ok: true, value: { entries: this.entries } } as unknown as AppReply<K>;
    if (op === "app.show") return { ok: true, value: { result: "shown" } } as AppReply<K>;
    const a = args as HostCmdArgs["app.do"];
    return { ok: true, value: { result: "applied", results: a.changes.map((c) => ({ key: c.key, result: "applied" })) } } as AppReply<K>;
  }
}

interface Srv {
  base: string;
  app: FakeApp;
  turns: AgentTurns;
  on: { switch: boolean; client: Client };
  get(path: string, headers?: Record<string, string>): Promise<{ status: number; body: any }>;
  post(path: string, body: unknown, headers?: Record<string, string>): Promise<{ status: number; body: any }>;
  settingsWrites: number;
}

async function serve(t: { after(fn: () => void): void }, o: { app?: FakeApp | null; switchDefault?: boolean; hooks?: Partial<DockServerHooks>;
  appFn?: () => AppHost | null; doWaitMs?: number; folder?: string; tailscaleWaitMs?: number; now?: () => number;
  askBridge?: () => AgentAskBridge | null; inputBusy?: (sid: string) => boolean } = {}): Promise<Srv> {
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const turns = new AgentTurns();
  const on = { switch: true, client: 202 as Client };
  const app = o.app === undefined ? new FakeApp() : o.app;
  const srv = { settingsWrites: 0 } as Srv;
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    setSettings: async () => { srv.settingsWrites++; throw new Error("no settings writes in this test"); },
    ...(o.hooks ?? {}),
  };
  const identify = async (): Promise<PeerInfo> => {
    const c = on.client;
    if (c === "remote") return { pid: null, kind: "human", remote: { device: "dev_0011223344556677" } };
    return identifyPeer({ remotePort: 50_000, localPort: 47_960 }, {
      lsof: async () => (c === "lsof-fails" ? { code: null, stdout: "", failed: "spawn" } : { code: 0, stdout: `p${c}\nn127.0.0.1:50000->127.0.0.1:47960\n` }),
      procTable: table, envOf: async () => "", selfPid: 4242,
    });
  };
  const server = await startDockServer(0, hooks, {
    peerGuard: PeerGuard.fixed("human"),
    agent: {
      identify, procs: () => table, ownPackage: async () => PKG, realpath: async (p) => p,
      tree: new ServiceTree({ selfPid: SELF, ps: async () => [[process.pid, 1, process.pid], ...ROWS].map((r) => r.join(" ")).join("\n") }),
      sessionForPid: (pid) => (pid === 200 ? SID : null), turns, folderOf: (sid) => (sid ? o.folder ?? "my-project" : ""),
      version: () => ({ version: "1.1.0-beta.4", build: "412" }), app: o.appFn ?? (() => app),
      ...(o.switchDefault ? {} : { switchOn: () => on.switch }),
      ...(o.doWaitMs ? { doWaitMs: o.doWaitMs } : {}),
      ...(o.tailscaleWaitMs ? { tailscaleWaitMs: o.tailscaleWaitMs } : {}),
      ...(o.now ? { now: o.now } : {}),
      ...(o.askBridge ? { askBridge: o.askBridge } : {}),
      ...(o.inputBusy ? { inputBusy: o.inputBusy } : {}),
    },
  });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const H = { "X-MC-Dock": "1" };
  Object.assign(srv, {
    base, app: app as FakeApp, turns, on,
    get: async (path: string, headers: Record<string, string> = H) => { const r = await fetch(base + path, { headers }); return { status: r.status, body: await r.json() }; },
    post: async (path: string, body: unknown, headers: Record<string, string> = { ...H, "Content-Type": "application/json" }) => {
      const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) });
      return { status: r.status, body: await r.json() };
    },
  });
  return srv;
}

const CHANGE = { changes: [{ key: "notch.sound", value: "off" }] };

test("odmowy werdyktu na state, log, change i show: zdalny, nieustalony, curl, zadanie Codexa, osierocony potomek, obca tura", async (t) => {
  const s = await serve(t);
  const cases: [Client, string, (() => void)?][] = [
    ["remote", "remote"], ["lsof-fails", "unknown-caller"], [203, "use-command"], [912, "service-spawned"], [920, "service-spawned"],
    [202, "foreign-turn", () => s.turns.markInput(SID)],
    [202, "foreign-turn", () => s.turns.markAllow(SID)],
  ];
  for (const [client, error, setup] of cases) {
    s.on.client = client;
    const at = Date.now() + 600_000; // czysty start każdego przypadku: poręczony lokalny prompt
    s.turns.vouch(SID, at);
    s.turns.onPrompt(SID, at);
    setup?.();
    for (const [name, call] of [
      ["state", () => s.get("/api/agent/state")], ["log", () => s.get("/api/agent/log")],
      ["change", () => s.post("/api/agent/change", CHANGE)], ["show", () => s.post("/api/agent/show", { screen: "notch" })],
    ] as const) {
      const r = await call();
      assert.equal(r.status, 403, `${client} ${name}`);
      assert.deepEqual(r.body, { ok: false, error, ...AGENT_REFUSAL_TEXT[error as keyof typeof AGENT_REFUSAL_TEXT] }, `${client} ${name}`);
    }
  }
  assert.equal(s.app.calls.length, 0, "żadna ramka do aplikacji");
});

test("nagłówek X-MC-Dock i brak Origin są obowiązkowe; zła metoda i nieznana trasa = 404", async (t) => {
  const s = await serve(t);
  assert.equal((await s.get("/api/agent/state", {})).status, 403);
  assert.equal((await s.post("/api/agent/change", CHANGE, { "X-MC-Dock": "1", "Content-Type": "text/plain" })).status, 403);
  const withOrigin = await new Promise<number>((resolve, reject) => {
    const u = new URL(s.base + "/api/agent/state");
    const req = request({ host: u.hostname, port: u.port, path: u.pathname, headers: { "X-MC-Dock": "1", Origin: s.base } }, (res) => { res.resume(); resolve(res.statusCode ?? 0); });
    req.on("error", reject);
    req.end();
  });
  assert.equal(withOrigin, 403);
  assert.equal((await s.get("/api/agent/nope")).status, 404);
  assert.equal((await s.post("/api/agent/state", {})).status, 404);
  assert.equal(s.app.calls.length, 0);
});

test("change: jedna ramka app.do z całą paczką, wołający z sesji, wynik i undo tylko z pól kontraktu", async (t) => {
  const s = await serve(t);
  s.app.replies["app.do"] = [{ ok: true, value: { result: "applied", results: [
    { key: "notch.sound", result: "applied", undo: "modularos set notch.sound=on" },
    { key: "notch.dots", result: "applied", undo: "modularos set notch.dots=auto" },
    { key: "remote.access", result: "applied", undo: "modularos set remote.access=on" },
  ], extra: "x" } as never }];
  const r = await s.post("/api/agent/change", { changes: [{ key: "notch.sound", value: "off" }, { key: "notch.dots", value: "projects" }] });
  assert.equal(r.status, 200);
  assert.deepEqual(Object.keys(r.body).sort(), ["id", "result", "results"]);
  assert.equal(r.body.result, "applied");
  assert.deepEqual(r.body.results, [
    { key: "notch.sound", result: "applied", undo: "modularos set notch.sound=on" },
    { key: "notch.dots", result: "applied", undo: "modularos set notch.dots=auto" },
  ], "klucz spoza paczki odpada");
  assert.equal(s.app.calls.length, 1);
  const a = s.app.calls[0];
  assert.equal(a.op, "app.do");
  assert.deepEqual({ ...(a.args as HostCmdArgs["app.do"]), id: "?" }, { id: "?", changes: [{ key: "notch.sound", value: "off" }, { key: "notch.dots", value: "projects" }],
    ask: false, from: { sid8: "abcdef12", agent: "claude", folder: "my-project" }, origin: "local" });
  assert.equal((a.args as HostCmdArgs["app.do"]).id, r.body.id);
  // Człowiek w Terminalu: ten sam kanał, wołający `terminal`.
  s.on.client = 110;
  await s.post("/api/agent/change", CHANGE);
  assert.deepEqual((s.app.calls[1].args as HostCmdArgs["app.do"]).from, { sid8: "", agent: "terminal", folder: "" });
  assert.equal(s.settingsWrites, 0);
});

test("change: para otwierająca Maca idzie sama i z prośbą o pytanie; złe klucze i wartości bez ramki; do ACTION; agent tylko off", async (t) => {
  const s = await serve(t);
  await s.post("/api/agent/change", { changes: [{ key: "remote.access", value: "on" }] });
  assert.equal((s.app.calls[0].args as HostCmdArgs["app.do"]).ask, true);
  const bad = [
    [{ changes: [{ key: "notch.sound", value: "off" }, { key: "remote.access", value: "on" }] }, 400, "one-exposes"],
    [{ changes: [{ key: "no.such", value: "on" }] }, 400, "bad-key"],
    [{ changes: [{ key: "notch.sound", value: "loud" }] }, 400, "bad-value"],
    [{ changes: [{ key: "agents.may-change", value: "on" }] }, 400, "agent-value"],
    [{ changes: [{ key: "update.check", value: "now" }] }, 400, "bad-value"],
    [{ changes: [] }, 400, "bad-value"],
  ] as const;
  for (const [body, status, error] of bad) {
    const r = await s.post("/api/agent/change", body);
    assert.deepEqual([r.status, r.body.error], [status, error], JSON.stringify(body));
  }
  assert.equal(s.app.calls.length, 1, "odmowy bez ramki");
  await s.post("/api/agent/change", { changes: [{ key: "update.check", value: "" }] });
  assert.deepEqual((s.app.calls[1].args as HostCmdArgs["app.do"]).changes, [{ key: "update.check", value: "" }]);
  s.on.client = 110;
  await s.post("/api/agent/change", { changes: [{ key: "agents.may-change", value: "on" }] });
  assert.equal(s.app.calls.length, 3, "człowiek w Terminalu może włączyć");
});

test("do ACTION: wartość run (postać z polecenia) i pusta przechodzą walidację trasy; inne wartości nie", async (t) => {
  const { DO_VALUE } = await import("../agent-cli/main");
  assert.equal(DO_VALUE, "run", "postać wysyłana przez polecenie");
  const s = await serve(t);
  for (const value of [DO_VALUE, ""]) {
    const r = await s.post("/api/agent/change", { changes: [{ key: "update.check", value }] });
    assert.deepEqual([r.status, r.body.result], [200, "applied"], JSON.stringify(value));
    // Do aplikacji akcja idzie zawsze jako jedna para z pustą wartością.
    assert.deepEqual((s.app.calls.at(-1)!.args as HostCmdArgs["app.do"]).changes, [{ key: "update.check", value: "" }]);
  }
  for (const value of ["now", "Run", " run", 1, null]) {
    const r = await s.post("/api/agent/change", { changes: [{ key: "update.check", value }] });
    assert.deepEqual([r.status, r.body.error], [400, "bad-value"], JSON.stringify(value));
  }
  assert.equal(s.app.calls.length, 2);
});

test("nazwa folderu w ramce: bez znaków sterujących i kierunku pisma, do 24 znaków", async (t) => {
  const { safeFolder, FOLDER_MAX } = await import("./agent-routes");
  assert.equal(FOLDER_MAX, 24);
  assert.equal(safeFolder("my\u202eproject\u0007\n"), "myproject");
  assert.equal(safeFolder("\u2066a\u2069\u200e\u200fb\u061c\u0085c\u007f"), "abc");
  assert.equal(safeFolder("a\u2028b\u2029c\u200bd\u200ce\u200df\ufeffg"), "abcdefg", "separatory linii i znaki niewidoczne");
  assert.equal(safeFolder("x".repeat(40)), "x".repeat(24));
  assert.equal(safeFolder("😀".repeat(30)), "😀".repeat(24), "całe znaki, bez rozcinania par");
  assert.equal(safeFolder(null), "");
  // Prawdziwa trasa: nazwa folderu sesji z rdzenia trafia do ramek app.do i app.show już oczyszczona.
  const s = await serve(t, { folder: "\u202eevil\u0000-folder-with-a-very-long-name" });
  await s.post("/api/agent/change", CHANGE);
  await s.post("/api/agent/show", { screen: "notch" });
  for (const c of s.app.calls) assert.equal((c.args as HostCmdArgs["app.do"]).from.folder, "evil-folder-with-a-very-", c.op);
  assert.equal(s.app.calls.length, 2);
});

test("bez wyniku applied od aplikacji nic się nie zmienia: declined, timeout, busy, zły powód, rozłączenie", async (t) => {
  const s = await serve(t, { doWaitMs: 50 });
  const replies: [AppReply<"app.do">, number, Record<string, unknown>][] = [
    [{ ok: true, value: { result: "declined", results: [{ key: "notch.sound", result: "declined" }] } }, 200, { result: "declined" }],
    [{ ok: false, why: "timeout" }, 200, { result: "timeout" }],
    [{ ok: true, value: { result: "applied", results: [{ key: "notch.sound", result: "applied" }], reason: "made-up" as never } }, 200, { result: "failed" }],
    [{ ok: true, value: { result: "applied", results: [] } }, 200, { result: "failed" }],
    [{ ok: true, value: { result: "maybe" as never, results: [] } }, 200, { result: "failed" }],
    [{ ok: true, value: { result: "declined", results: [], reason: "cooling-down" } }, 409, { error: "cooling-down" }],
    [{ ok: true, value: { result: "declined", results: [], reason: "queue-full" } }, 409, { error: "busy" }],
    [{ ok: true, value: { result: "declined", results: [], reason: "switch-off" } }, 403, { error: "switch-off" }],
    [{ ok: false, why: "gone" }, 503, { error: "no-app" }],
    [{ ok: false, why: "unsupported" }, 503, { error: "old-app" }],
  ];
  for (const [reply, status, want] of replies) {
    s.app.replies["app.do"] = [reply];
    const r = await s.post("/api/agent/change", CHANGE);
    assert.equal(r.status, status, JSON.stringify(reply));
    for (const [k, v] of Object.entries(want)) assert.equal(r.body[k], v, JSON.stringify(reply));
    if (r.body.results) assert.ok(r.body.results.every((x: { result: string; undo?: string }) => x.result !== "applied" && x.undo === undefined));
  }
  assert.equal(s.settingsWrites, 0);
});

test("failed niesie przyczynę wyłącznie z zamkniętej listy: change i log; przyczyna spoza listy i tekst przepadają", async (t) => {
  const s = await serve(t, { doWaitMs: 50 });
  for (const cause of AGENT_CAUSES) {
    s.app.replies["app.do"] = [{ ok: true, value: { result: "failed", results: [], reason: "apply-failed", cause } }];
    const r = await s.post("/api/agent/change", CHANGE);
    assert.equal(r.status, 200);
    assert.deepEqual([r.body.result, r.body.cause], ["failed", cause]);
  }
  // Przyczyna spoza listy (np. ścieżka albo nazwa) nie wychodzi; zostaje przyczyna usługi.
  s.app.replies["app.do"] = [{ ok: true, value: { result: "failed", results: [], reason: "apply-failed", cause: "/Users/x/secret" as never } }];
  const odd = await s.post("/api/agent/change", CHANGE);
  assert.deepEqual([odd.body.result, odd.body.cause], ["failed", "apply-error"]);
  assert.ok(!JSON.stringify(odd.body).includes("/Users/x"));
  // Odpowiedź spoza kontraktu (paczka bez pełnego potwierdzenia) też ma przyczynę; przy innych wynikach jej nie ma.
  s.app.replies["app.do"] = [{ ok: true, value: { result: "applied", results: [] } }];
  assert.deepEqual((await s.post("/api/agent/change", CHANGE)).body.cause, "apply-error");
  s.app.replies["app.do"] = [{ ok: true, value: { result: "declined", results: [], cause: "deadline" as never } }];
  assert.equal((await s.post("/api/agent/change", CHANGE)).body.cause, undefined);
  s.app.entries = [
    { at: "2026-11-28T10:00:00Z", agent: "claude", key: "multiplayer.on", value: "on", result: "failed", cause: "keychain-waiting" },
    { at: "2026-11-28T10:01:00Z", agent: "claude", key: "notch.sound", value: "on", result: "failed", cause: "Nora's Mac" },
    { at: "2026-11-28T10:02:00Z", agent: "claude", key: "notch.sound", value: "on", result: "applied", cause: "deadline" },
  ];
  const log = await s.get("/api/agent/log");
  assert.deepEqual(log.body.entries.map((e: { cause?: string }) => e.cause ?? null), ["keychain-waiting", null, null]);
  assert.ok(!JSON.stringify(log.body).includes("Nora"));
});

test("usługa nie ma własnej drogi zapisu: trasy agenta nie wołają zapisu ustawień ani konfiguracji", async () => {
  const dir = join(process.env.MC_DAEMON_ROOT ?? process.cwd(), "src/core");
  for (const f of ["agent-routes.ts", "agent-verdict.ts"]) {
    const src = await readFile(join(dir, f), "utf8");
    for (const bad of ["setSettings", "setConfig", "setMaster", "applyDockSettingsPatch", "settings-store", "SettingsStore", "writeFile", "appendFile",
      "defaults write", "glaukaJournal", "terminalAppSend", "execFile(", "spawn("]) {
      assert.ok(!src.includes(bad), `${f}: ${bad}`);
    }
  }
});

test("przełącznik: przed pierwszą ramką agent.state change i show odmawiają, state działa i pokazuje switch:false", async (t) => {
  const s = await serve(t, { switchDefault: true });
  for (const r of [await s.post("/api/agent/change", CHANGE), await s.post("/api/agent/show", { screen: "notch" })]) {
    assert.deepEqual([r.status, r.body.error, r.body.sentence], [403, "switch-off", "agents may not change modularOS on this Mac right now."]);
  }
  const st = await s.get("/api/agent/state?keys=notch.sound");
  assert.equal(st.status, 200);
  assert.equal(st.body.switch, false);
  assert.equal(s.app.calls.length, 1, "tylko app.read");
  assert.equal(s.app.calls[0].op, "app.read");
});

test("state i log: imię i klucz z fikstury nie wychodzą bez jawnego klucza; sekret tylko set / not set; pola z kontraktu", async (t) => {
  const s = await serve(t);
  const NAME = "Nora", KEY = ["sk", "abcdefghijklmnop0123456789"].join("_");
  s.app.values = { "owner.name": NAME, "voice.key": KEY, "notch.sound": "on", "notch.dots": "rainbow", "remote.access": "off", "extra.key": "x" };
  const all = await s.get("/api/agent/state");
  assert.equal(all.status, 200);
  assert.deepEqual(Object.keys(all.body).sort(), ["build", "problems", "schema", "switch", "values", "version"]);
  assert.deepEqual([all.body.schema, all.body.version, all.body.build, all.body.switch], [1, "1.1.0-beta.4", "412", true]);
  const text = JSON.stringify(all.body);
  assert.ok(!text.includes(NAME) && !text.includes(KEY), "bez imienia i klucza");
  assert.equal(all.body.values["notch.sound"], "on");
  assert.equal(all.body.values["notch.dots"], undefined, "wartość spoza listy odpada");
  assert.equal(all.body.values["extra.key"], undefined);
  assert.ok(!(s.app.calls[0].args as { keys: string[] }).keys.includes("owner.name"), "aplikacja nie dostaje prośby o imię");
  const named = await s.get("/api/agent/state?keys=owner.name");
  assert.equal(named.body.values["owner.name"], NAME, "jawne get KEY");
  const key = await s.get("/api/agent/state?keys=voice.key");
  assert.equal(key.body.values["voice.key"], undefined, "sekret inny niż set / not set odpada");
  s.app.values["voice.key"] = "set";
  assert.equal((await s.get("/api/agent/state?keys=voice.key")).body.values["voice.key"], "set");
  assert.equal((await s.get("/api/agent/state?keys=update.check")).body.error, "bad-key");
  assert.equal((await s.get("/api/agent/state?keys=no.such")).body.error, "bad-key");
  s.app.entries = [
    { at: "2026-11-28T10:00:00Z", agent: "claude", key: "owner.name", value: NAME, result: "applied" },
    { at: "2026-11-28T10:01:00Z", agent: "claude", key: "voice.key", value: KEY, result: "applied" },
    { at: "2026-11-28T10:02:00Z", agent: "codex", key: "notch.sound", value: "off", result: "applied", folder: "/Users/x/secret" },
    { at: "2026-11-28T10:03:00Z", agent: "robot", key: "notch.sound", value: "off", result: "applied" },
  ];
  const log = await s.get("/api/agent/log");
  assert.equal(log.status, 200);
  const lt = JSON.stringify(log.body);
  assert.ok(!lt.includes(NAME) && !lt.includes(KEY) && !lt.includes("/Users/x"), "dziennik bez imienia, klucza i ścieżki");
  assert.deepEqual(log.body.entries.map((e: { key: string; value: string }) => `${e.key}=${e.value}`), ["owner.name=", "voice.key=", "notch.sound=off"]);
  assert.deepEqual(Object.keys(log.body.entries[2]).sort(), ["agent", "at", "key", "result", "value"]);
});

test("show: ekran z listy, wynik tylko z listy, powód spoza listy = failed, limit 3 na minutę", async (t) => {
  const s = await serve(t);
  assert.equal((await s.post("/api/agent/show", { screen: "nope" })).body.error, "bad-value");
  s.app.replies["app.show"] = [{ ok: true, value: { result: "shown", reason: "invented" as never } }, { ok: true, value: { result: "weird" as never } }];
  assert.deepEqual((await s.post("/api/agent/show", { screen: "notch" })).body, { result: "failed" });
  assert.deepEqual((await s.post("/api/agent/show", { screen: "notch" })).body, { result: "failed" });
  assert.deepEqual((await s.post("/api/agent/show", { screen: "agents" })).body, { result: "shown" });
  const fourth = await s.post("/api/agent/show", { screen: "agents" });
  assert.deepEqual([fourth.status, fourth.body.error, fourth.body.limit], [409, "cooling-down", "per-minute"], "limit usługi ma znacznik");
  assert.equal(s.app.calls.filter((c) => c.op === "app.show").length, 3);
  // Odmowa z aplikacji (okno otwarte przed chwilą) jest bez znacznika limitu usługi.
  const s2 = await serve(t);
  s2.app.replies["app.show"] = [{ ok: true, value: { result: "declined", reason: "cooling-down" } }];
  const app = await s2.post("/api/agent/show", { screen: "past-prompts" });
  assert.deepEqual([app.status, app.body.error, "limit" in app.body], [409, "cooling-down", false]);
  assert.deepEqual(s.app.calls[0].args, { screen: "notch", from: { sid8: "abcdef12", agent: "claude", folder: "my-project" } });
});

test("bez aplikacji no-app; aplikacja bez app.* old-app", async (t) => {
  const s = await serve(t, { app: null });
  assert.deepEqual([(await s.get("/api/agent/state")).status, (await s.get("/api/agent/state")).body.error], [503, "no-app"]);
  assert.equal((await s.post("/api/agent/change", CHANGE)).body.error, "no-app");
});

/** RemoteHost aplikacji z odpowiedzią na każdą ramkę `app.*`. */
function appRemote(pid: number, answer: (f: DaemonCmdFrame) => { ok: true; value: unknown } | { ok: false; error: string }, frames: DaemonCmdFrame[]): RemoteHost {
  const h: RemoteHost = new RemoteHost({
    hello: { hostId: `app-${pid}`, app: "moduleone", pid, vaultPath: null, instanceId: `i-${pid}` },
    send: (f) => { frames.push(f); queueMicrotask(() => h.handleResult({ t: "result", reqId: f.reqId, ...answer(f) } as never)); return true; },
  });
  return h;
}

test("app.* trafia tylko do hosta moduleone o pid nadzorcy; drugi host moduleone albo inny pid = no-app; unsupported = old-app", async (t) => {
  const frames: DaemonCmdFrame[] = [];
  const reg = new HostRegistry();
  const values = { ok: true as const, value: { values: { "notch.sound": "off" } } };
  const main = appRemote(4321, () => values, frames);
  reg.add(main);
  assert.equal(reg.appHost(null), null, "bez nadzorcy");
  assert.equal(reg.appHost(1), null);
  assert.equal(reg.appHost(999), null, "inny pid");
  assert.equal(reg.appHost(4321), main);
  let supervisor = 4321;
  const s = await serve(t, { appFn: () => reg.appHost(supervisor) });
  const ok = await s.get("/api/agent/state?keys=notch.sound");
  assert.deepEqual([ok.status, ok.body.values], [200, { "notch.sound": "off" }]);
  assert.deepEqual(frames.map((f) => [f.op, (f as { args: unknown }).args]), [["app.read", { keys: ["notch.sound"] }]]);
  const second = appRemote(5555, () => values, frames);
  reg.add(second);
  assert.equal(reg.appHost(4321), null, "dwa hosty moduleone");
  assert.equal((await s.get("/api/agent/state?keys=notch.sound")).body.error, "no-app");
  reg.remove(second);
  supervisor = 7777;
  assert.equal((await s.get("/api/agent/state?keys=notch.sound")).body.error, "no-app");
  assert.equal(frames.length, 1, "nic do hosta o innym pidzie");
  supervisor = 4321;
  reg.remove(main);
  const old = appRemote(4321, () => ({ ok: false, error: "unsupported" }), frames);
  reg.add(old);
  assert.deepEqual([(await s.get("/api/agent/state")).status, (await s.get("/api/agent/log")).body.error], [503, "old-app"]);
  const bad = appRemote(4321, () => ({ ok: true, value: { values: { "notch.sound": 7 } } }), frames);
  reg.remove(old);
  reg.add(bad);
  assert.equal((await s.get("/api/agent/state?keys=notch.sound")).body.error, "no-app", "zły kształt = brak odpowiedzi, nie pusty stan");
  // Host innego rodzaju nigdy nie dostaje ramki app.*.
  const obs = new RemoteHost({ hello: { hostId: "obs", app: "obsidian", pid: 4321, vaultPath: null, instanceId: "o" }, send: () => { throw new Error("frame"); } });
  assert.deepEqual(await obs.app("app.read", { keys: [] }), { ok: false, why: "unsupported" });
});

test("wiersze monitor=1: usedModularos po wywołaniu trasy agenta i turnsDone z liczby zakończonych tur", async (t) => {
  const row = { id: `c:${SID}`, sessionId: SID, name: "a", glyphSvg: "", group: "idle", kind: "interactive", detail: { kind: "decide", text: "" }, meta: "",
    certainty: null, ageMs: 1, elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "", verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null } as unknown as DockAgent;
  const s = await serve(t, { hooks: { listAgents: () => [row] } });
  const first = (await (await fetch(`${s.base}/api/agents?monitor=1`)).json()) as { agents: DockAgent[] };
  assert.deepEqual([first.agents[0].usedModularos, first.agents[0].turnsDone], [false, 0]);
  await s.get("/api/agent/state?keys=notch.sound");
  s.turns.onStop(SID);
  s.turns.onStop(SID);
  const after = (await (await fetch(`${s.base}/api/agents?monitor=1`)).json()) as { agents: DockAgent[] };
  assert.deepEqual([after.agents[0].usedModularos, after.agents[0].turnsDone], [true, 2]);
  const plain = (await (await fetch(`${s.base}/api/agents`)).json()) as { agents: DockAgent[] };
  assert.equal(plain.agents[0].usedModularos, undefined, "tylko monitor=1");
});

// ── session.*: wyłącznie sesja, która woła polecenie ─────────────────────────────────────────────────────────────

const OTHER = "ffffffff-0000-4000-8000-000000000001";
const WITH_SID = { sid8: "abcdef12", agent: "claude", folder: "my-project", sid: SID };

test("session.*: cel to sesja z werdyktu; podrobiony identyfikator w ciele nie trafia do ramki", async (t) => {
  const s = await serve(t);
  const r = await s.post("/api/agent/change", {
    changes: [{ key: "session.pinned", value: "on", sid: OTHER, target: `agent:${OTHER}`, from: { sid: OTHER } }],
    sid: OTHER, target: `agent:${OTHER}`, from: { sid8: "ffffffff", agent: "claude", folder: "x", sid: OTHER },
  }, { "X-MC-Dock": "1", "Content-Type": "application/json", "X-MC-Session": OTHER });
  assert.deepEqual([r.status, r.body.result], [200, "applied"]);
  assert.equal(s.app.calls.length, 1);
  const a = s.app.calls[0].args as HostCmdArgs["app.do"];
  assert.deepEqual(a.changes, [{ key: "session.pinned", value: "on" }], "z pary tylko klucz i wartość");
  assert.deepEqual(a.from, WITH_SID, "sesja z werdyktu, nie z ciała ani nagłówka");
  assert.ok(!JSON.stringify(a).includes(OTHER));
  // Zwykła zmiana i akcja zbiorcza: ramka bez pełnej sesji (kształt sprzed `session.*`).
  await s.post("/api/agent/change", CHANGE);
  assert.deepEqual((s.app.calls[1].args as HostCmdArgs["app.do"]).from, { sid8: "abcdef12", agent: "claude", folder: "my-project" });
  await s.post("/api/agent/change", { changes: [{ key: "list.clear-finished", value: "run" }], sid: OTHER });
  assert.deepEqual((s.app.calls[2].args as HostCmdArgs["app.do"]).from, { sid8: "abcdef12", agent: "claude", folder: "my-project" });
  assert.deepEqual((s.app.calls[2].args as HostCmdArgs["app.do"]).changes, [{ key: "list.clear-finished", value: "" }]);
  // Paczka z kluczem sesji i zwykłym: jedna ramka z sesją wołającego.
  await s.post("/api/agent/change", { changes: [{ key: "notch.sound", value: "off" }, { key: "session.pinned", value: "off" }] });
  assert.deepEqual((s.app.calls[3].args as HostCmdArgs["app.do"]).from, WITH_SID);
});

test("session.*: wołający bez sesji (człowiek w Terminalu) dostaje no-session bez ramki; list.* działa", async (t) => {
  const s = await serve(t);
  s.on.client = 110;
  for (const body of [{ changes: [{ key: "session.pinned", value: "on" }] }, { changes: [{ key: "session.hidden", value: "off" }] },
    { changes: [{ key: "notch.sound", value: "off" }, { key: "session.pinned", value: "on" }], sid: SID }]) {
    const r = await s.post("/api/agent/change", body);
    assert.deepEqual(r.body, { ok: false, error: "no-session", ...AGENT_REFUSAL_TEXT["no-session"] }, JSON.stringify(body));
    assert.equal(r.status, 403);
  }
  const only = await s.get("/api/agent/state?keys=session.place");
  assert.deepEqual([only.status, only.body.error], [403, "no-session"]);
  assert.equal(s.app.calls.length, 0, "odmowy bez ramki");
  s.app.values = { "notch.sound": "on", "session.place": "on-list" };
  const mixed = await s.get("/api/agent/state?keys=notch.sound,session.place");
  assert.equal(mixed.status, 200);
  assert.deepEqual(mixed.body.values, { "notch.sound": "on" }, "klucz sesji odpada, reszta zostaje");
  assert.deepEqual(s.app.calls.map((c) => c.args), [{ keys: ["notch.sound"] }]);
  const tidy = await s.post("/api/agent/change", { changes: [{ key: "list.show-hidden", value: "run" }] });
  assert.equal(tidy.body.result, "applied");
  assert.deepEqual((s.app.calls[1].args as HostCmdArgs["app.do"]).from, { sid8: "", agent: "terminal", folder: "" });
});

test("session.* w odczycie: osobna ramka app.read z sesją wołającego; zwykły odczyt bez sesji; status bez kluczy sesji", async (t) => {
  const s = await serve(t);
  s.app.values = { "notch.sound": "on", "session.place": "under-others/list-full", "session.pinned": "off" };
  const r = await s.get("/api/agent/state?keys=notch.sound,session.place,session.pinned");
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.values, { "notch.sound": "on", "session.place": "under-others/list-full", "session.pinned": "off" });
  assert.deepEqual(s.app.calls.map((c) => c.args), [
    { keys: ["notch.sound"] },
    { keys: ["session.place", "session.pinned"], from: WITH_SID },
  ]);
  // Odczyt bez jawnych kluczy (`status`): bez kluczy sesji; ramka jak dotąd i osobna ramka nowszych kluczy (`isLateKey`).
  await s.get("/api/agent/state");
  const implicit = s.app.calls[2].args as { keys: string[]; from?: unknown };
  assert.ok(!implicit.keys.some((k) => k.startsWith("session.") || isLateKey(k)) && implicit.from === undefined);
  const late = s.app.calls[3].args as { keys: string[]; from?: unknown };
  assert.ok(late.keys.length > 0 && late.keys.every((k) => isLateKey(k)) && late.from === undefined);
  assert.equal(s.app.calls.length, 4);
  // Klucz spoza prośby albo wartość spoza listy (np. nazwa) z odpowiedzi sesji odpada.
  s.app.replies["app.read"] = [{ ok: true, value: { values: { "notch.sound": "on" } } },
    { ok: true, value: { values: { "session.place": "Nora's project", "notch.sound": "off", "owner.name": "Nora" } } }];
  const named = await s.get("/api/agent/state?keys=notch.sound,session.place");
  assert.deepEqual(named.body.values, { "notch.sound": "on" });
  assert.ok(!JSON.stringify(named.body).includes("Nora"));
});

test("session.hidden: agent tylko off (ukrywa człowiek); limit przypięć i brak sesji z aplikacji to czytelne odmowy", async (t) => {
  const s = await serve(t);
  const on = await s.post("/api/agent/change", { changes: [{ key: "session.hidden", value: "on" }] });
  assert.deepEqual([on.status, on.body.error], [400, "agent-value"]);
  assert.equal(s.app.calls.length, 0);
  const off = await s.post("/api/agent/change", { changes: [{ key: "session.hidden", value: "off" }] });
  assert.equal(off.body.result, "applied");
  assert.equal((await s.post("/api/agent/change", { changes: [{ key: "session.place", value: "on-list" }] })).body.error, "bad-key");
  s.app.replies["app.do"] = [{ ok: true, value: { result: "failed", results: [], reason: "pin-limit" } },
    { ok: true, value: { result: "failed", results: [], reason: "no-session" } }];
  const full = await s.post("/api/agent/change", { changes: [{ key: "session.pinned", value: "on" }] });
  assert.deepEqual([full.status, full.body.error, full.body.sentence], [409, "pin-limit", AGENT_REFUSAL_TEXT["pin-limit"].sentence]);
  const none = await s.post("/api/agent/change", { changes: [{ key: "session.pinned", value: "on" }] });
  assert.deepEqual([none.status, none.body.error], [403, "no-session"]);
});

test("zgodność: aplikacja bez session.* (błąd argumentów) nie psuje reszty polecenia", async (t) => {
  const s = await serve(t);
  s.app.values = { "notch.sound": "on" };
  const bad = { ok: false as const, why: "error" as const };
  s.app.replies["app.read"] = [bad];
  const only = await s.get("/api/agent/state?keys=session.place");
  assert.deepEqual([only.status, only.body.error], [503, "old-app"]);
  s.app.replies["app.read"] = [{ ok: true, value: { values: { "notch.sound": "on" } } }, bad];
  const mixed = await s.get("/api/agent/state?keys=notch.sound,session.place");
  assert.deepEqual([mixed.status, mixed.body.values], [200, { "notch.sound": "on" }]);
  s.app.replies["app.do"] = [bad];
  const pin = await s.post("/api/agent/change", { changes: [{ key: "session.pinned", value: "on" }] });
  assert.deepEqual([pin.status, pin.body.error], [503, "old-app"]);
  // Pozostałe operacje bez zmian: zwykła zmiana i akcja.
  assert.equal((await s.post("/api/agent/change", CHANGE)).body.result, "applied");
  assert.equal((await s.post("/api/agent/change", { changes: [{ key: "update.check", value: "run" }] })).body.result, "applied");
  assert.equal((await s.get("/api/agent/state")).status, 200);
});

test("problems: usługa liczy hooks, notch-widget i switch z odczytanych wartości; bez problemów pusta lista", async (t) => {
  const s = await serve(t);
  s.app.values = { "agents.hooks": "outdated", "notch.widget": "off" };
  const bad = await s.get("/api/agent/state");
  assert.deepEqual(bad.body.problems.map((p: { id: string }) => p.id), ["hooks", "notch-widget"]);
  // Usługa wysyła same id: zdanie naprawy ma polecenie.
  assert.ok(bad.body.problems.every((p: { fix: string }) => p.fix === ""));
  s.app.values = { "agents.hooks": "not installed", "notch.widget": "on" };
  s.on.switch = false;
  assert.deepEqual((await s.get("/api/agent/state")).body.problems.map((p: { id: string }) => p.id), ["hooks", "switch"]);
  s.on.switch = true;
  s.app.values = { "agents.hooks": "connected", "notch.widget": "on" };
  assert.deepEqual((await s.get("/api/agent/state")).body.problems, []);
  // Wartość nieodczytana (aplikacja nie podała hooków) nie jest problemem.
  s.app.values = {};
  assert.deepEqual((await s.get("/api/agent/state")).body.problems, []);
});

test("środowisko: wartości z nazwami, ścieżkami i wersjami z aplikacji odpadają; zostaje zamknięta lista i liczby", async (t) => {
  const s = await serve(t);
  s.app.values = {
    "mac.claude-code": "installed", "mac.cursor": "/Applications/Cursor.app", "mac.iterm": "iTerm 3.5.4",
    "mac.sessions.terminal": "3", "mac.sessions.obsidian": "Nora's vault", "mac.terminal-control": "not asked",
    "multiplayer.tailscale": "connected as nora@example", "multiplayer.listening": "listening",
    "plus.add-context": "on", "plus.add-folder": "/Users/x/acme",
  };
  const r = await s.get("/api/agent/state?keys=mac.claude-code,mac.cursor,mac.iterm,mac.sessions.terminal,mac.sessions.obsidian,mac.terminal-control,multiplayer.tailscale,multiplayer.listening,plus.add-context,plus.add-folder");
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.values, { "mac.claude-code": "installed", "mac.sessions.terminal": "3", "mac.terminal-control": "not asked",
    "multiplayer.listening": "listening", "plus.add-context": "on" });
  const text = JSON.stringify(r.body);
  for (const n of ["/", "Nora", "nora", "3.5", "acme"]) assert.ok(!text.includes(n), n);
  // Nowsze klucze jadą jedną osobną ramką.
  assert.deepEqual(s.app.calls.map((c) => (c.args as { keys: string[] }).keys.every((k) => isLateKey(k))), [true]);
});

test("zgodność: aplikacja sprzed kluczy środowiska — status i list działają, sam nowy odczyt, zmiana i ekran to old-app", async (t) => {
  // Aplikacja sprzed nowszych kluczy odrzuca każdą ramkę z nieznanym kluczem albo ekranem (błąd argumentów).
  const old = new (class extends FakeApp {
    override async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
      const keys = op === "app.read" ? (args as HostCmdArgs["app.read"]).keys : op === "app.do" ? (args as HostCmdArgs["app.do"]).changes.map((c) => c.key) : [];
      if (keys.some((k) => isLateKey(k)) || (op === "app.show" && ["tailscale", "add-folder"].includes((args as HostCmdArgs["app.show"]).screen))) {
        this.calls.push({ op, args });
        return { ok: false, why: "error" } as AppReply<K>;
      }
      return super.app(op, args);
    }
  })();
  old.values = { "notch.sound": "on", "agents.hooks": "connected", "notch.widget": "on" };
  const s2 = await serve(t, { app: old });
  const status = await s2.get("/api/agent/state");
  assert.equal(status.status, 200);
  assert.equal(status.body.values["notch.sound"], "on");
  assert.ok(!Object.keys(status.body.values).some((k) => isLateKey(k)));
  assert.deepEqual(status.body.problems, []);
  const mixed = await s2.get("/api/agent/state?keys=notch.sound,mac.claude-code");
  assert.deepEqual([mixed.status, mixed.body.values], [200, { "notch.sound": "on" }]);
  const only = await s2.get("/api/agent/state?keys=mac.claude-code,multiplayer.tailscale");
  assert.deepEqual([only.status, only.body.error], [503, "old-app"]);
  const set = await s2.post("/api/agent/change", { changes: [{ key: "plus.add-context", value: "on" }] });
  assert.deepEqual([set.status, set.body.error], [503, "old-app"]);
  for (const screen of ["tailscale", "add-folder"]) {
    const shown = await s2.post("/api/agent/show", { screen });
    assert.deepEqual([shown.status, shown.body.error], [503, "old-app"], screen);
  }
  assert.equal((await s2.post("/api/agent/show", { screen: "notch" })).body.result, "shown");
  assert.equal((await s2.post("/api/agent/change", CHANGE)).body.result, "applied");
});

test("show add-folder: ścieżka w ciele żądania nie trafia do ramki; nowy klucz plus.add-context jest local i bez pytania", async (t) => {
  const s = await serve(t);
  const r = await s.post("/api/agent/show", { screen: "add-folder", path: "/Users/x/acme", cwd: "/tmp/x", folder: "acme" });
  assert.equal(r.body.result, "shown");
  const frame = s.app.calls.find((c) => c.op === "app.show")!.args as Record<string, unknown>;
  assert.deepEqual(Object.keys(frame).sort(), ["from", "screen"]);
  assert.ok(!JSON.stringify(frame).includes("/Users/x") && !JSON.stringify(frame).includes("/tmp/x"));
  const on = await s.post("/api/agent/change", { changes: [{ key: "plus.add-context", value: "on" }] });
  assert.equal(on.body.result, "applied");
  const doFrame = s.app.calls.find((c) => c.op === "app.do")!.args as HostCmdArgs["app.do"];
  assert.equal(doFrame.ask, false);
  // Odczyty środowiska i wynik okna wyboru są tylko do odczytu.
  for (const key of ["mac.cursor", "mac.sessions.terminal", "multiplayer.tailscale", "multiplayer.listening", "plus.add-folder", "mac.terminal-control"]) {
    const x = await s.post("/api/agent/change", { changes: [{ key, value: "installed" }] });
    assert.equal(x.body.error, "bad-key", key);
  }
});

test("Tailscale: odczyt mówi, kiedy aplikacja sprawdziła stan; do limitu czekania albo tuż po show tailscale = earlier", async (t) => {
  // Atrapa sondy: odczyt Tailscale trwa `delay` ms (aplikacja czeka na sprawdzenie najwyżej do limitu, potem oddaje pamięć).
  const app = new (class extends FakeApp {
    delay = 0;
    override async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
      if (op === "app.read" && (args as HostCmdArgs["app.read"]).keys.includes("multiplayer.tailscale") && this.delay) {
        await new Promise((r) => setTimeout(r, this.delay));
      }
      return super.app(op, args);
    }
  })();
  app.values = { "multiplayer.tailscale": "not installed", "notch.sound": "on" };
  let clock = 1_000_000;
  const s = await serve(t, { app, tailscaleWaitMs: 200, now: () => clock });
  const q = "/api/agent/state?keys=multiplayer.tailscale";
  assert.deepEqual((await s.get(q)).body.checked, { "multiplayer.tailscale": "now" }, "szybki odczyt: sprawdzone przed chwilą");
  assert.ok(!("checked" in (await s.get("/api/agent/state?keys=notch.sound")).body), "bez Tailscale bez znacznika");
  app.delay = 250;
  const slow = await s.get(q);
  assert.deepEqual([slow.body.values["multiplayer.tailscale"], slow.body.checked], ["not installed", { "multiplayer.tailscale": "earlier" }],
    "odczyt do limitu: ta sama wartość, ale z wcześniejszego sprawdzenia");
  app.delay = 0;
  // Po show tailscale szybki odczyt może jeszcze oddać pamięć sprzed okna; po czasie świeżości pamięci już nie.
  assert.equal((await s.post("/api/agent/show", { screen: "tailscale" })).body.result, "shown");
  clock += 5_000;
  assert.deepEqual((await s.get(q)).body.checked, { "multiplayer.tailscale": "earlier" }, "zaraz po show tailscale");
  clock += TAILSCALE_APP_FRESH_MS;
  assert.deepEqual((await s.get(q)).body.checked, { "multiplayer.tailscale": "now" }, "po czasie świeżości pamięci");
  // Bez wartości (aplikacja nie wie) nie ma czego datować.
  app.values = {};
  assert.ok(!("checked" in (await s.get(q)).body));
});

test("Tailscale: limit czekania i czas świeżości usługi = te same liczby co w aplikacji", () => {
  const root = process.env.MC_DAEMON_ROOT ?? resolve(__dirname, "..", "..");
  const exec = readFileSync(resolve(root, "../../../apps/macos/Sources/moduleONE/AppOps/AppOpsExecutor.swift"), "utf8");
  const read = readFileSync(resolve(root, "../../../apps/macos/Sources/MOCore/Multiplayer/MultiplayerRead.swift"), "utf8");
  const wait = /static let tailscaleWaitMs = ([0-9_]+)/.exec(exec);
  const fresh = /init\(freshFor: TimeInterval = ([0-9]+)/.exec(read);
  assert.ok(wait && fresh, "stałe w plikach aplikacji");
  assert.equal(Number(wait![1]!.replace(/_/g, "")), TAILSCALE_APP_WAIT_MS);
  assert.equal(Number(fresh![1]) * 1000, TAILSCALE_APP_FRESH_MS);
});

// ── Etap 4: /ask z terminala ────────────────────────────────────────────────────────────────

/** Atrapa strony Multiplayer: zapisuje sesję i tekst, odpowiada kodami. */
function fakeBridge() {
  const seen: { how: string; sid: string; taken?: TakenAsk; person?: string; text?: string }[] = [];
  const b: AgentAskBridge = {
    people: async () => [{ name: "Sam", state: "connected" }],
    typed: async (sid, taken): Promise<AskReply> => { seen.push({ how: "typed", sid, taken }); return taken.consent ? { result: "sent", name: "Sam", masked: 0 } : { result: "waiting", name: "Sam" }; },
    propose: async (sid, person, text): Promise<AskReply> => { seen.push({ how: "agent", sid, person, text }); return { result: "waiting", name: "Sam" }; },
    position: async () => ({ stage: "sent", name: "Sam", outId: "mpo_x" }),
    answer: async () => null,
    detach: async () => "none",
  };
  return { b, seen };
}

const SKILL_HOOK = { session_id: SID, hook_event_name: "PreSkillShellCommand", prompt_id: "p-1", tool_name: "Bash",
  tool_input: { command: "~/.local/bin/modularos ask --typed" }, invoked_by: "user", command_name: "ask", command_source: "userSettings" };
const PROMPT = { session_id: SID, hook_event_name: "UserPromptSubmit", prompt_id: "p-1", prompt: "/ask Sam which port?", cwd: "/w", transcript_path: "/t.jsonl" };
const HOOK_H = { "X-MC-Dock": "1", "Content-Type": "application/json" };
const ASK_H = { ...HOOK_H, "X-MC-Ask": "1" };

test("/ask: tekst z UserPromptSubmit i zgoda z PreSkillShellCommand tylko z procesu Claude'a tej sesji; polecenie pod Claude'em ich nie podrobi", async (t) => {
  const f = fakeBridge();
  const s = await serve(t, { askBridge: () => f.b });
  const at = Date.now() + 600_000;
  s.turns.vouch(SID, at);
  s.turns.onPrompt(SID, at);
  // Hook /ask/typed: bez X-MC-Ask 403; z nim zawsze 200 {} (nigdy nie blokuje polecenia).
  s.on.client = 200;
  assert.equal((await fetch(`${s.base}/ask/typed`, { method: "POST", headers: HOOK_H, body: JSON.stringify(SKILL_HOOK) })).status, 403);
  // T1 i T2 z procesu Claude'a (pid 200), T3 z polecenia pod nim (pid 202, sesja z werdyktu).
  await s.post("/hook/observe", PROMPT, HOOK_H);
  const g = await s.post("/ask/typed", SKILL_HOOK, ASK_H);
  assert.deepEqual([g.status, g.body], [200, {}]);
  s.on.client = 202;
  const r = await s.post("/api/agent/ask", { typed: true });
  assert.deepEqual([r.status, r.body], [200, { result: "sent", name: "Sam", masked: 0 }]);
  assert.deepEqual(f.seen.at(-1), { how: "typed", sid: SID, taken: { text: "Sam which port?", consent: true } });
  assert.deepEqual((await s.post("/api/agent/ask", { typed: true })).body, { result: "none" }, "zgoda i tekst zużyte");
  // Ten sam ciąg zdarzeń wysłany przez polecenie spod Claude'a (pid 202): tekst bez zgody (czeka na Send).
  await s.post("/hook/observe", PROMPT, HOOK_H);
  await s.post("/ask/typed", SKILL_HOOK, ASK_H);
  assert.deepEqual((await s.post("/api/agent/ask", { typed: true })).body, { result: "waiting", name: "Sam" }, "podrobiony prompt: najwyżej prośba czekająca na Send");
  assert.equal(f.seen.at(-1)?.taken?.consent, false);
  s.on.client = 200;
  await s.post("/hook/observe", PROMPT, HOOK_H);
  s.on.client = 202;
  await s.post("/ask/typed", SKILL_HOOK, ASK_H);
  const forged = await s.post("/api/agent/ask", { typed: true });
  assert.deepEqual(forged.body, { result: "waiting", name: "Sam" });
  assert.equal(f.seen.at(-1)?.taken?.consent, false, "zgoda z procesu spoza Claude'a się nie liczy");
  assert.equal(s.app.calls.length, 0, "żadnej ramki do aplikacji");
});

test("/ask: werdykt R1–R5 na trasach ask; przełącznik zmian (R6) ich nie dotyczy; człowiek w Terminalu tylko people", async (t) => {
  const f = fakeBridge();
  const s = await serve(t, { askBridge: () => f.b });
  s.on.switch = false;
  const at = Date.now() + 600_000;
  s.turns.vouch(SID, at);
  s.turns.onPrompt(SID, at);
  s.on.client = 202;
  assert.deepEqual((await s.get("/api/agent/people")).body, { result: "people", people: [{ name: "Sam", state: "connected" }] });
  const a = await s.post("/api/agent/ask", { to: "Sam", text: "Which port?" });
  assert.deepEqual(a.body, { result: "waiting", name: "Sam" });
  assert.deepEqual(f.seen.at(-1), { how: "agent", sid: SID, person: "Sam", text: "Which port?" });
  assert.equal((await s.post("/api/agent/ask", { to: "Sam", text: "x", sid: "other" })).status, 400, "sesji nie podaje ciało");
  for (const [client, error] of [["remote", "remote"], ["lsof-fails", "unknown-caller"], [203, "use-command"], [912, "service-spawned"]] as const) {
    s.on.client = client;
    for (const call of [() => s.get("/api/agent/people"), () => s.post("/api/agent/ask", { typed: true }), () => s.get("/api/agent/ask/wait")]) {
      const r = await call();
      assert.deepEqual([r.status, r.body.error], [403, error], `${client}`);
    }
  }
  s.on.client = 202;
  s.turns.markInput(SID);
  assert.equal((await s.post("/api/agent/ask", { typed: true })).body.error, "foreign-turn");
  s.on.client = 110;
  assert.equal((await s.get("/api/agent/people")).status, 200);
  const human = await s.post("/api/agent/ask", { typed: true });
  assert.deepEqual([human.status, human.body.error], [403, "no-session"]);
});

test("/ask: wysyłka z zewnątrz do sesji w toku (telefon, inny Mac) = bez zgody", async (t) => {
  const f = fakeBridge();
  let busy = false;
  const s = await serve(t, { askBridge: () => f.b, inputBusy: () => busy });
  const at = Date.now() + 600_000;
  s.turns.vouch(SID, at);
  s.turns.onPrompt(SID, at);
  for (const when of ["T1", "T2", "T3"] as const) {
    s.on.client = 200;
    busy = when === "T1";
    await s.post("/hook/observe", PROMPT, HOOK_H);
    busy = when === "T2";
    await s.post("/ask/typed", SKILL_HOOK, ASK_H);
    busy = when === "T3";
    s.on.client = 202;
    await s.post("/api/agent/ask", { typed: true });
    assert.equal(f.seen.at(-1)?.taken?.consent, false, when);
  }
  busy = false;
});

test("/ask bez Multiplayer: people i ask mówią off", async (t) => {
  const s = await serve(t);
  const at = Date.now() + 600_000;
  s.turns.vouch(SID, at);
  s.turns.onPrompt(SID, at);
  s.on.client = 202;
  assert.deepEqual((await s.get("/api/agent/people")).body, { result: "off" });
  assert.deepEqual((await s.post("/api/agent/ask", { typed: true })).body, { result: "refused", code: "off" });
});
