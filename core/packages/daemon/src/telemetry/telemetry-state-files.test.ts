/** Plik stanu i identyfikator instalacji pod obcą postacią: potok nazwany, dowiązanie do `/dev/zero`, rzadki plik
 *  ponad limit, potok pod nazwą pliku tymczasowego zapisu. Odczyt i zapis nie wieszają procesu, a stan się nie włącza.
 *
 *  Każda próba idzie w osobnym procesie z limitem czasu: zawieszone otwarcie albo odczyt = proces zabity po limicie
 *  = porażka. Proces potomny to ten sam plik uruchomiony bez `--test` ze zmienną MO_TEL_STATE_CHILD; testy rejestruje
 *  wyłącznie proces rodzica. Usługa w procesie potomnym ma konfigurację budowy z pustym tokenem i odpowiada na trasę
 *  statusu z prawdziwego serwera tablicy; nic nie łączy się poza `127.0.0.1`. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile, execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, truncateSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import { startDockServer } from "../core/dock-server";
import { PeerGuard } from "../core/peer-guard";
import { buildTelemetryConfig } from "./config";
import { TelemetryControl } from "./control";
import { telemetryServerHooks } from "./routes";
import { SCHEMA } from "./schema";
import { serviceTelemetry } from "./service";
import { readFileState, readInstallId, STATE_FILE_MAX_BYTES, telemetryFiles } from "./state";

const TOKEN = ["ph", "c_", "atrapa", "Tokenu", "Projektu", "0123456789"].join("");
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

type Target = "state" | "install-id";
type Kind = "fifo" | "zero" | "sparse" | "tmp-fifo";
interface ChildOut {
  ms: number;
  route: { status: number; installId: unknown; errorsOpen: unknown; usageOpen: unknown };
  agentRoute: { status: number; installId: unknown };
  gate: { errorsOpen: boolean; reason: string };
  off: boolean;
  newId: string | null;
}

async function child(spec: { home: string; target: Target; kind: Kind }): Promise<void> {
  const files = telemetryFiles({ home: spec.home });
  // Plik tymczasowy zapisu atomowego nosi PID procesu, więc potok pod jego nazwą zakłada sam proces potomny.
  if (spec.kind === "tmp-fifo") {
    execFileSync("mkfifo", ["-m", "600", `${spec.target === "state" ? files.state : files.installId}.${process.pid}.tmp`]);
  }
  const t0 = performance.now();
  // 1. Usługa z konfiguracji budowy z pustym tokenem (jawnie, niezależnie od origin klonu) i trasa statusu przez
  //    prawdziwy serwer tablicy.
  const svc = serviceTelemetry({ home: spec.home, dockDir: null, env: {}, serviceVersion: "0.1.0", config: { ...buildTelemetryConfig(), token: "" }, channel: "stable" });
  const hooks = {
    listAgents: () => [], focusAgent: () => "gone" as const, master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
  };
  const ask = async (kind: "human" | "agent") => {
    const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(kind), telemetry: telemetryServerHooks(svc) });
    try {
      const res = await fetch(`http://127.0.0.1:${server.port}/api/telemetry/status`, { headers: { "X-MC-Dock": "1" } });
      return { status: res.status, body: (await res.json()) as Record<string, any> };
    } finally { await server.close(); }
  };
  const human = await ask("human");
  const agent = await ask("agent");
  // 2. Bramka z tokenem-atrapą bez ramki aplikacji: plik nie umie jej otworzyć.
  const closed = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false });
  const d = closed.decision();
  // 3. Zapisy: identyfikator przy otwartej bramce (ramka aplikacji), potem wyłączenie od usługi.
  const open = new TelemetryControl({ files, env: {}, token: TOKEN, channel: "stable", sandbox: false });
  open.acceptStateFrame({ t: "telemetry.state", v: 1, n: 1, enabled: true, noticeShown: true, noticeVersion: SCHEMA.notice_version });
  const newId = spec.target === "install-id" ? open.installId() : null;
  if (spec.target === "state") svc.switchOff();
  const off = readFileState(files).off;
  const ms = performance.now() - t0;
  await svc.shutdown();
  const out: ChildOut = {
    ms,
    route: { status: human.status, installId: human.body.installId, errorsOpen: human.body.errors?.open, usageOpen: human.body.usage?.open },
    agentRoute: { status: agent.status, installId: agent.body.installId },
    gate: { errorsOpen: d.errors.open, reason: d.errors.reason },
    off, newId,
  };
  process.stdout.write(JSON.stringify(out));
  process.exit(0);
}

function inChild(spec: { home: string; target: Target; kind: Kind }, limitMs = 8000): Promise<{ killed: boolean; out: ChildOut | null }> {
  const env: NodeJS.ProcessEnv = { ...process.env, MO_TEL_STATE_CHILD: JSON.stringify(spec) };
  delete env.NODE_TEST_CONTEXT;
  delete env.NODE_OPTIONS;
  return new Promise((ok) => {
    execFile(process.execPath, [__filename], { env, timeout: limitMs, killSignal: "SIGKILL", encoding: "utf8" }, (err, stdout) => {
      const killed = !!err && (err as { killed?: boolean }).killed === true;
      let out: ChildOut | null = null;
      try { out = JSON.parse(stdout); } catch {}
      ok({ killed, out });
    });
  });
}

/** Katalog telemetrii z obcą postacią pod plikiem `target`. */
function plant(target: Target, kind: Kind): { home: string; path: string } {
  const home = mkdtempSync(join(tmpdir(), "mo-tel-state-"));
  const files = telemetryFiles({ home });
  mkdirSync(files.dir, { recursive: true, mode: 0o700 });
  const path = target === "state" ? files.state : files.installId;
  if (kind === "fifo") execFileSync("mkfifo", ["-m", "600", path]);
  else if (kind === "zero") symlinkSync("/dev/zero", path);
  else if (kind === "sparse") {
    // Rzadki plik 1,5 GB: poprawny początek, reszta zera bez zajmowania dysku.
    writeFileSync(path, target === "state" ? '{"enabled":false}' : "11111111-1111-4111-8111-111111111111\n");
    truncateSync(path, 1_500_000_000);
  }
  return { home, path };
}

function register(): void {
  for (const target of ["state", "install-id"] as const) {
    for (const kind of ["fifo", "zero", "sparse", "tmp-fifo"] as const) {
      test(`${target} jako ${kind}: proces nie wisi, trasa statusu odpowiada, stan się nie włącza`, async (t) => {
        const { home } = plant(target, kind);
        t.after(() => rmSync(home, { recursive: true, force: true }));
        const r = await inChild({ home, target, kind });
        assert.equal(r.killed, false, "proces potomny zabity po limicie czasu (zawieszony odczyt albo zapis)");
        assert.ok(r.out, "proces potomny niczego nie wypisał");
        const o = r.out!;
        assert.ok(o.ms < 1000, `operacje trwały ${Math.round(o.ms)} ms`);
        assert.equal(o.route.status, 200);
        assert.deepEqual([o.route.errorsOpen, o.route.usageOpen], [false, false], "pusty token: nic nie jest otwarte");
        assert.equal(o.route.installId, null, "obcy plik nie jest identyfikatorem");
        assert.deepEqual(o.agentRoute, { status: 200, installId: null });
        assert.deepEqual(o.gate, { errorsOpen: false, reason: "no-app-frame" }, "plik nie otwiera bramki");
        if (target === "state") assert.equal(o.off, true, "wyłączenie zapisane mimo obcego pliku pod nazwą stanu");
        else assert.match(String(o.newId), UUID_V4, "nowy identyfikator zapisany w miejsce obcego pliku");
      });
    }
  }

  // W tym procesie tylko zwykłe pliki: obce postacie (potok, `/dev/zero`) sprawdza wyłącznie proces potomny z limitem.
  test("plik stanu i identyfikator ponad limit nie są wczytywane; brak pliku stanu = brak ograniczenia, zły = `bad`", (t) => {
    const files = () => {
      const home = mkdtempSync(join(tmpdir(), "mo-tel-state-"));
      t.after(() => rmSync(home, { recursive: true, force: true }));
      const f = telemetryFiles({ home });
      mkdirSync(f.dir, { recursive: true, mode: 0o700 });
      return f;
    };
    const none = { off: false, noticeShown: null, noticeVersion: null, offId: null };
    const big = files();
    writeFileSync(big.state, JSON.stringify({ enabled: false, pad: "x".repeat(STATE_FILE_MAX_BYTES) }));
    writeFileSync(big.installId, `11111111-1111-4111-8111-111111111111${" ".repeat(STATE_FILE_MAX_BYTES)}\n`);
    assert.deepEqual(readFileState(big), { ...none, bad: true }, "stan ponad limit nie jest wczytywany");
    assert.equal(readInstallId(big), null, "identyfikator ponad limit nie jest wczytywany");
    const small = files();
    writeFileSync(small.state, JSON.stringify({ enabled: false }));
    writeFileSync(small.installId, "11111111-1111-4111-8111-111111111111\n");
    assert.deepEqual(readFileState(small), { ...none, off: true, bad: false }, "kontrola: ten sam plik w limicie wyłącza");
    assert.equal(readInstallId(small), "11111111-1111-4111-8111-111111111111");
    assert.deepEqual(readFileState(files()), { ...none, bad: false });
  });
}

if (process.env.MO_TEL_STATE_CHILD) void child(JSON.parse(process.env.MO_TEL_STATE_CHILD));
else register();
