/** `modularos report` i `modularos mark` na prawdziwym serwerze tablicy (agent-routes.ts) z prawdziwą usługą telemetrii
 *  (service.ts, kolejka, nadawca) i atrapą odbiorcy na 127.0.0.1. Każda linia ochrony ma przypadek, który pada po jej
 *  wyłączeniu: (a) tylko sesja agenta na tym Macu, (b) przełącznik „Let agents change modularOS”, (c) raporty użycia
 *  włączone przez człowieka, (d) limit 3 na godzinę i 10 na dobę także po restarcie usługi, (e) tekst przez czyściciel
 *  z poszerzonym słownikiem, (f) aplikacja dostaje ramkę ze śladem, zanim cokolwiek wyjdzie, i może odmówić.
 *  Zdarzenia o przebiegu niosą wyłącznie wartości z list schematu i nie wychodzą przy wyłączonych raportach. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { AgentTurns, ServiceTree } from "./agent-verdict";
import { identifyPeer, PeerGuard, type PeerInfo } from "./peer-guard";
import { ProcTable } from "../proc-table";
import type { AppHost, AppOp, AppReply } from "../hosts";
import { SessionStore } from "../session-store";
import type { HostCmdArgs } from "@mc/shared";
import { TelemetryService } from "../telemetry/service";
import { telemetryFiles } from "../telemetry/state";
import { SCHEMA } from "../telemetry/schema";
import type { FetchFn } from "../telemetry/sender";
import { FakeCollector } from "../telemetry/testing/fake-collector";
import { AGENT_REPORTS_FILE } from "../telemetry/agent-report";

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
  `  202   201 ttys001  S    00:01 ${NODE} ${CLI} report`,
  "  203   201 ttys001  S    00:01 curl -s -X POST http://127.0.0.1:47960/api/agent/report",
  `  110   101 ttys001  S    00:01 ${NODE} ${CLI} report`,
  `  900     1 ??       S    10:00 ${NODE} ${PKG}/Contents/Resources/daemon/dockd.cjs`,
  "  910   900 ??       Ss   00:10 codex exec --sandbox workspace-write",
  `  912   910 ??       S    00:01 ${NODE} ${CLI} report`,
].join("\n");
const ROWS = [[1, 0, 1], [100, 1, 100], [101, 100, 101], [200, 101, 101], [201, 200, 201], [202, 201, 201], [203, 201, 201],
  [110, 101, 110], [SELF, 1, 800], [910, SELF, 910], [912, 910, 910]];
const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");

type Client = number | "remote" | "lsof-fails";

/** Atrapa aplikacji: zapisuje ramki; `app.do` z `about.report` odpowiada `applied` albo odmową z `refuse`. */
class FakeApp implements AppHost {
  readonly hello = { hostId: "app-1", app: "moduleone" as const, pid: 4321, vaultPath: null };
  calls: { op: AppOp; args: unknown; sentBefore: number }[] = [];
  refuse: string | null = null;
  /** Opóźnienie odpowiedzi na `app.do` (ms): aplikacja zapisuje ślad, zanim usługa zapisze limit. */
  delayMs = 0;
  constructor(private readonly sent: () => number) {}
  async app<K extends AppOp>(op: K, args: HostCmdArgs[K]): Promise<AppReply<K>> {
    this.calls.push({ op, args, sentBefore: this.sent() });
    if (op === "app.do") {
      if (this.delayMs) await new Promise((res) => setTimeout(res, this.delayMs));
      const a = args as HostCmdArgs["app.do"];
      if (this.refuse) return { ok: true, value: { result: "failed", results: [], reason: this.refuse } } as unknown as AppReply<K>;
      return { ok: true, value: { result: "applied", results: a.changes.map((c) => ({ key: c.key, result: "applied" })) } } as AppReply<K>;
    }
    if (op === "app.show") return { ok: true, value: { result: "shown" } } as AppReply<K>;
    if (op === "app.log") return { ok: true, value: { entries: [] } } as unknown as AppReply<K>;
    return { ok: true, value: { values: {} } } as AppReply<K>;
  }
}

function guardedFetch(base: string): FetchFn {
  return async (url, init) => {
    if (!url.startsWith(`${base}/`) || !/^http:\/\/127\.0\.0\.1:\d+\//.test(url)) throw new Error("network outside the fake collector");
    const r = await fetch(url, init);
    return { status: r.status, headers: r.headers, json: () => r.json() };
  };
}

/** Słownik nazw, jaki daemon.ts składa z magazynów usługi: tytuł sesji, projekt, folder, osoba i Mac z Multiplayera,
 *  imię właściciela. */
const NAMES = ["Naprawa Kwitow", "Projekt Orzel", "kwity-wiosna", "Samanta", "Studio Sama", "Nora"];

interface Rig {
  svc: TelemetryService; fake: FakeCollector; app: FakeApp; on: { switch: boolean; client: Client };
  turns: AgentTurns; now: { t: number }; dir: string; folder: { name: string };
  post(path: string, body: unknown): Promise<{ status: number; body: any }>;
}
type Ctx = { after(fn: () => unknown): void };

async function rig(t: Ctx, o: { reports?: boolean; dir?: string; noReportsDeps?: boolean; frame?: Record<string, unknown> | null } = {}): Promise<Rig> {
  const fake = await new FakeCollector().listen();
  const dir = o.dir ?? mkdtempSync(join(tmpdir(), "mo-agrep-"));
  const files = telemetryFiles({ home: dir });
  const now = { t: Date.UTC(2026, 10, 30, 12, 0, 0) };
  const svc = new TelemetryService({
    files, env: {}, channel: "stable", sandbox: false, allowLoopback: true, random: () => 0, now: () => now.t,
    scrub: { home: "/Users/nobody", userNames: ["nobody"], hostNames: [] },
    config: { host: fake.url, token: TOKEN, controlFlag: "telemetry-control", exceptionTransport: "batch" },
    serviceVersion: "0.1.0", common: () => ({ service_version: "0.1.0", channel: "stable", arch: "arm64" }),
    fetch: guardedFetch(fake.url), names: () => NAMES, uptimeMs: () => 60_000, submitWaitMs: 2000,
  });
  if (o.frame === undefined) {
    svc.acceptStateFrame({ t: "telemetry.state", v: 1, n: 1, enabled: o.reports !== false, noticeShown: true, noticeVersion: SCHEMA.notice_version });
  } else if (o.frame) {
    svc.acceptStateFrame({ t: "telemetry.state", v: 1, n: 1, noticeVersion: o.frame.noticeShown ? SCHEMA.notice_version : 0, ...o.frame });
  }
  svc.acceptKeyFrame({ t: "telemetry.key", v: 1, key: randomBytes(32).toString("base64url") });
  const table = new ProcTable({ run: async () => PS });
  await table.refresh();
  const turns = new AgentTurns();
  const on = { switch: true, client: 202 as Client };
  const folder = { name: "modularOS-guide" };
  const app = new FakeApp(() => fake.events().length);
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    setSettings: async () => { throw new Error("no settings writes in this test"); },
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
      sessionForPid: (pid) => (pid === 200 ? SID : null), turns, folderOf: (sid) => (sid ? folder.name : ""),
      version: () => ({ version: "1.1.0-beta.4", build: "15" }), app: () => app, switchOn: () => on.switch,
      ...(o.noReportsDeps ? {} : { reports: {
        prepare: (i) => svc.agentReportPrepare(i), commit: (x) => svc.agentReportCommit(x),
        flow: (e, p) => svc.emitFlow(e, p), modes: svc.guideModes,
      } }),
    },
  });
  t.after(async () => { server.close(); await svc.shutdown(); await fake.close(); });
  const base = `http://127.0.0.1:${server.port}`;
  const at = Date.now() + 600_000;
  turns.vouch(SID, at);
  turns.onPrompt(SID, at);
  return {
    svc, fake, app, on, turns, now, dir, folder,
    post: async (path, body) => {
      const r = await fetch(base + path, { method: "POST", headers: { "X-MC-Dock": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });
      return { status: r.status, body: await r.json() };
    },
  };
}

const SECRET = ["sk-ant-api03-", "Q".repeat(40), "AA"].join("");
/** Tekst z każdą kategorią nazw i danych: tytuł sesji, projekt, folder, osoba (z odmianą), Mac, e-mail, ścieżka domowa,
 *  sekret. */
const LEAKY = [
  "In session Naprawa Kwitow for Projekt Orzel (folder kwity-wiosna) I worked with Samantą.",
  "His Mac Studio-Sama did not show up. Nora wrote from nora@example.com.",
  `The log is in /Users/nobody/Library/Logs/x.log and the key was ${SECRET}.`,
].join(" ");
const MARKERS = ["Naprawa", "Kwitow", "Orzel", "kwity-wiosna", "Samant", "Studio-Sama", "Nora", "nora@example.com", "/Users/nobody", "nobody", SECRET.slice(0, 20)];

async function flushed(r: Rig): Promise<any[]> {
  await r.svc.sender?.flush();
  return r.fake.events();
}

test("report z sesji przewodnika: numer, wejście guide, każda kategoria nazw zamaskowana na prawdziwej drodze wysyłki", async (t) => {
  const r = await rig(t);
  const res = await r.post("/api/agent/report", { kind: "problem", text: LEAKY });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  assert.ok(res.body.result === "sent" || res.body.result === "queued");
  assert.match(res.body.code, /^MO-[2-9A-HJ-NP-Z]{6}$/);
  assert.ok(res.body.masked >= 8, `masked ${res.body.masked}`);
  assert.ok(!JSON.stringify(res.body).includes("Naprawa"), "odpowiedź nie niesie tekstu");
  // (f) Aplikacja dostała ramkę ze śladem (sam numer, bez tekstu), zanim cokolwiek wyszło.
  const doFrames = r.app.calls.filter((c) => c.op === "app.do");
  assert.equal(doFrames.length, 1);
  assert.deepEqual((doFrames[0].args as HostCmdArgs["app.do"]).changes, [{ key: "about.report", value: res.body.code }]);
  assert.equal(doFrames[0].sentBefore, 0);
  assert.ok(!JSON.stringify(doFrames[0].args).includes("Naprawa"));
  const ev = (await flushed(r)).find((e) => e.event === "feedback_submitted");
  assert.ok(ev, "zgłoszenie doszło do atrapy odbiorcy");
  assert.equal(ev.properties.entry, "guide");
  assert.equal(ev.properties.kind, "problem");
  assert.equal(ev.properties.feedback_code, res.body.code);
  assert.equal(ev.properties.has_diagnostics, true);
  assert.equal(ev.properties.linked_install, false);
  const sent = JSON.stringify(ev);
  for (const m of MARKERS) assert.ok(!sent.includes(m), `wyszło: ${m} w ${ev.properties.message}`);
  // Człowiek może zobaczyć, co wyszło: tekst po masce w pliku zgłoszeń agentów.
  const book = JSON.parse(readFileSync(join(r.dir, ".modular-context", "telemetry", AGENT_REPORTS_FILE), "utf8"));
  assert.equal(book.recent.at(-1).code, res.body.code);
  assert.equal(book.recent.at(-1).message, ev.properties.message);
});

test("report z sesji spoza folderu przewodnika: wejście agent; rodzaj setup-note jako setup_note", async (t) => {
  const r = await rig(t);
  r.folder.name = "some-project";
  const res = await r.post("/api/agent/report", { kind: "setup-note", text: "Setup worked. The Multiplayer step was unclear." });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  const ev = (await flushed(r)).find((e) => e.event === "feedback_submitted");
  assert.equal(ev.properties.entry, "agent");
  assert.equal(ev.properties.kind, "setup_note");
});

test("(a) tylko sesja agenta na tym Macu: zdalny klient, nieustalony, curl, zadanie usługi, człowiek w Terminalu, obca tura", async (t) => {
  const r = await rig(t);
  const cases: [Client, string, (() => void)?][] = [
    ["remote", "remote"], ["lsof-fails", "unknown-caller"], [203, "use-command"], [912, "service-spawned"], [110, "no-session"],
    [202, "foreign-turn", () => r.turns.markInput(SID)],
  ];
  for (const [client, error, setup] of cases) {
    r.on.client = client;
    setup?.();
    for (const [path, body] of [["/api/agent/report", { kind: "problem", text: "x y z" }], ["/api/agent/mark", { step: "scan-asked" }]] as const) {
      const res = await r.post(path, body);
      assert.equal(res.body.error, error, `${client} ${path}`);
    }
  }
  assert.equal(r.app.calls.length, 0, "aplikacja nie dostała żadnej ramki");
  assert.equal((await flushed(r)).length, 0, "nic nie wyszło");
});

test("(b) przełącznik „Let agents change modularOS” wyłączony: odmowa ze zdaniem, gdzie go włączyć", async (t) => {
  const r = await rig(t);
  r.on.switch = false;
  const res = await r.post("/api/agent/report", { kind: "problem", text: "x y z" });
  assert.equal(res.body.error, "switch-off");
  assert.match(res.body.next, /Let agents change modularOS/);
  assert.equal(r.app.calls.length, 0);
  assert.equal((await flushed(r)).length, 0);
});

test("(c) raporty użycia wyłączone przez człowieka: odmowa, człowiek wysyła sam przez Report a problem…; nic nie wychodzi", async (t) => {
  const r = await rig(t, { reports: false });
  const res = await r.post("/api/agent/report", { kind: "problem", text: "x y z" });
  assert.equal(res.body.error, "reports-off");
  assert.match(res.body.next, /Report a problem…/);
  assert.equal(r.app.calls.length, 0);
  const mark = await r.post("/api/agent/mark", { step: "scan-asked" });
  assert.equal(mark.status, 200);
  assert.equal((await flushed(r)).length, 0, "przy wyłączonych raportach nic nie wychodzi");
  // Bez telemetrii w usłudze (budowa bez trasy zgłoszeń): odmowa „ta budowa nic nie wysyła”, nie „wyłączone”.
  const r2 = await rig(t, { noReportsDeps: true });
  const inactive = await r2.post("/api/agent/report", { kind: "problem", text: "x y z" });
  assert.equal(inactive.body.error, "reports-inactive");
  assert.match(inactive.body.sentence, /sends nothing/);
});

test("(c2) informacja jeszcze nie stanęła na ekranie albo aplikacja nie przysłała stanu: `reports-not-ready`, bez słowa „off”; nic nie wychodzi", async (t) => {
  for (const frame of [{ enabled: true, noticeShown: false }, { enabled: false, noticeShown: false }, null]) {
    const r = await rig(t, { frame });
    const res = await r.post("/api/agent/report", { kind: "problem", text: "x y z" });
    assert.equal(res.body.error, "reports-not-ready", JSON.stringify(frame));
    assert.doesNotMatch(res.body.sentence, /\boff\b/, JSON.stringify(frame));
    assert.match(res.body.next, /try again in a moment/);
    assert.equal(r.app.calls.length, 0);
    assert.equal((await flushed(r)).length, 0);
  }
  // Wyłączenie człowieka w aplikacji (ramka z identyfikatorem trafia do pliku stanu) zostaje `reports-off`.
  const off = await rig(t, { frame: { enabled: false, noticeShown: false, offId: "d4".repeat(16) } });
  assert.equal((await off.post("/api/agent/report", { kind: "problem", text: "x y z" })).body.error, "reports-off");
});

test("(d) limit: 3 na godzinę i 10 na dobę, także po restarcie usługi", async (t) => {
  const r = await rig(t);
  for (let i = 0; i < 3; i++) assert.equal((await r.post("/api/agent/report", { kind: "idea", text: `idea ${i}` })).status, 200);
  const fourth = await r.post("/api/agent/report", { kind: "idea", text: "idea 4" });
  assert.equal(fourth.body.error, "report-limit");
  // Restart: nowa usługa na tym samym katalogu pamięta limit.
  const again = await rig(t, { dir: r.dir });
  again.now.t = r.now.t;
  assert.equal((await again.post("/api/agent/report", { kind: "idea", text: "idea 5" })).body.error, "report-limit");
  // Doba: po godzinie znów wolno, aż do 10 w 24 h.
  let sent = 3;
  for (let h = 1; sent < 10; h++) {
    again.now.t = r.now.t + h * 61 * 60 * 1000;
    for (let i = 0; i < 3 && sent < 10; i++, sent++) assert.equal((await again.post("/api/agent/report", { kind: "idea", text: `idea ${sent}` })).status, 200);
  }
  again.now.t += 61 * 60 * 1000;
  assert.equal((await again.post("/api/agent/report", { kind: "idea", text: "one more" })).body.error, "report-limit");
});

test("(d) limit przy równoległych wywołaniach: z pięciu naraz przechodzą najwyżej trzy", async (t) => {
  const r = await rig(t);
  // Aplikacja odpowiada z opóźnieniem: wszystkie pięć sprawdza limit, zanim pierwsze go zapisze.
  r.app.delayMs = 150;
  const all = await Promise.all([0, 1, 2, 3, 4].map((i) => r.post("/api/agent/report", { kind: "idea", text: `idea ${i}` })));
  const ok = all.filter((x) => x.status === 200 && (x.body.result === "sent" || x.body.result === "queued"));
  assert.equal(ok.length, 3, JSON.stringify(all.map((x) => x.body.error ?? x.body.result)));
  assert.equal(all.filter((x) => x.body.error === "report-limit").length, 2);
  assert.equal((await flushed(r)).filter((e) => e.event === "feedback_submitted").length, 3);
});

test("(d) limit przy błędzie zapisu pliku zgłoszeń: liczy się w pamięci usługi", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mo-agrep-"));
  // W miejscu pliku zgłoszeń stoi katalog z plikiem: odczyt daje pusto, zapis (rename) się nie udaje.
  const book = join(dir, ".modular-context", "telemetry", AGENT_REPORTS_FILE);
  mkdirSync(book, { recursive: true });
  writeFileSync(join(book, "x"), "x");
  const r = await rig(t, { dir });
  for (let i = 0; i < 3; i++) assert.equal((await r.post("/api/agent/report", { kind: "idea", text: `idea ${i}` })).status, 200);
  assert.equal((await r.post("/api/agent/report", { kind: "idea", text: "idea 4" })).body.error, "report-limit");
});

test("(f) aplikacja odmawia (jej przełącznik albo raporty): nic nie wychodzi i limit się nie zmienia", async (t) => {
  const r = await rig(t);
  r.app.refuse = "switch-off";
  assert.equal((await r.post("/api/agent/report", { kind: "problem", text: "x y z" })).body.error, "switch-off");
  r.app.refuse = "apply-failed";
  const res = await r.post("/api/agent/report", { kind: "problem", text: "x y z" });
  assert.equal(res.body.result, "failed");
  // Aplikacja sprzed zgłoszeń agenta odrzuca klucz jako bad-key.
  r.app.refuse = "bad-key";
  assert.equal((await r.post("/api/agent/report", { kind: "problem", text: "x y z" })).body.error, "old-app");
  assert.equal((await flushed(r)).filter((e) => e.event === "feedback_submitted").length, 0);
});

test("report: rodzaj spoza listy, pusty tekst, tekst ponad 2000 znaków, obce pola = bad-value bez ramki", async (t) => {
  const r = await rig(t);
  for (const body of [{ kind: "bug", text: "x" }, { kind: "problem", text: "   " }, { kind: "problem", text: "x".repeat(2001) },
    { kind: "problem", text: "x", entry: "settings" }, { kind: "problem" }]) {
    assert.equal((await r.post("/api/agent/report", body)).body.error, "bad-value", JSON.stringify(body).slice(0, 60));
  }
  assert.equal(r.app.calls.length, 0);
});

test("mark: krok z listy daje guide_step_marked z wartościami z list schematu; nieznany krok = bad-value", async (t) => {
  const r = await rig(t);
  assert.equal((await r.post("/api/agent/mark", { step: "first-setup-started" })).body.result, "marked");
  assert.equal((await r.post("/api/agent/mark", { step: "scan-yes" })).body.result, "marked");
  assert.equal((await r.post("/api/agent/mark", { step: "ZNACZNIK" })).body.error, "bad-value");
  assert.equal((await r.post("/api/agent/mark", { step: "scan-yes", note: "x" })).body.error, "bad-value");
  const evs = (await flushed(r)).filter((e) => e.event === "guide_step_marked");
  assert.deepEqual(evs.map((e) => [e.properties.step, e.properties.caller, e.properties.guide_mode]),
    [["first-setup-started", "guide", "setup"], ["scan-yes", "guide", "setup"]]);
  assert.ok(!JSON.stringify(evs).includes("ZNACZNIK"));
});

test("zdarzenie operacji: klucz z listy, wynik, powód, kto wołał i tryb przewodnika; bez wartości", async (t) => {
  const r = await rig(t);
  await r.post("/api/agent/mark", { step: "menu-started" });
  assert.equal((await r.post("/api/agent/change", { changes: [{ key: "notch.sound", value: "off" }] })).body.result, "applied");
  assert.equal((await r.post("/api/agent/change", { changes: [{ key: "nie.ma", value: "ZNACZNIK" }] })).body.error, "bad-key");
  r.on.switch = false;
  assert.equal((await r.post("/api/agent/show", { screen: "notch" })).body.error, "switch-off");
  const ops = (await flushed(r)).filter((e) => e.event === "agent_op_finished").map((e) => e.properties);
  assert.deepEqual(ops.map((p) => [p.op, p.result, p.reason, p.caller, p.guide_mode]), [
    ["notch.sound", "applied", "none", "guide", "menu"],
    ["other", "refused", "bad-key", "guide", "menu"],
    ["show.notch", "refused", "switch-off", "guide", "menu"],
  ]);
  assert.ok(!JSON.stringify(ops).includes("ZNACZNIK") && !JSON.stringify(ops).includes("\"off\""));
});

test("słownik czyściciela: każde źródło nazw z usługi trafia do słownika, a tekst z nimi wychodzi zamaskowany", async (t) => {
  const { collectReportNames } = await import("../telemetry/agent-report");
  const names = collectReportNames({
    owner: () => "ZnacznikWlasciciel",
    groups: () => [{ name: "ZnacznikGrupa" }],
    projects: () => [{ label: "ZnacznikProjekt" }],
    agents: () => [{ name: "ZnacznikSesja tytul", cwd: "/Users/nobody/code/znacznik-folder" }],
    multiplayer: () => ({ displayName: "ZnacznikMacTen", selfLogin: "znacznik-login@github", peers: [{ displayName: "ZnacznikOsoba", login: "znacznik-peer" }] }),
  });
  for (const n of ["ZnacznikWlasciciel", "ZnacznikGrupa", "ZnacznikProjekt", "ZnacznikSesja tytul", "znacznik-folder", "ZnacznikMacTen",
    "znacznik-login@github", "ZnacznikOsoba", "znacznik-peer"]) assert.ok(names.includes(n), n);
  // Źródło, które rzuca, nie psuje reszty.
  assert.deepEqual(collectReportNames({ owner: () => { throw new Error("x"); }, groups: () => [{ name: "ZnacznikGrupa" }] }), ["ZnacznikGrupa"]);
  const r = await rig(t);
  const svc = r.svc as unknown as { opts: { names: () => string[] } };
  svc.opts.names = () => names;
  const text = "ZnacznikWlasciciel in ZnacznikGrupa, ZnacznikProjekt, session ZnacznikSesja tytul in znacznik-folder; "
    + "Mac ZnacznikMacTen (znacznik-login@github) paired with ZnacznikOsoba and znacznik-peer.";
  const res = await r.post("/api/agent/report", { kind: "problem", text });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  const ev = (await flushed(r)).find((e) => e.event === "feedback_submitted");
  assert.ok(!/znacznik/i.test(ev.properties.message), ev.properties.message);
});
