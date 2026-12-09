/** WP1-C7 (D5-24, K0-03): strażnik `MC_DOCK_SUPERVISOR=stdin` w izolacji — wybór trybu z env
 *  i reakcja na koniec strumienia (PassThrough zamiast prawdziwej rury). Pełny przebieg na
 *  bundlu (rura, EOF, wyjście ≤ 1 s) jest w dockd.integration.test.ts. */
import test from "node:test";
import assert from "node:assert/strict";
import { PassThrough } from "node:stream";
import { SUPERVISOR_HARD_MS, STOP_HARD_MS, stopStoresThenTelemetry, supervisorMode, watchSupervisorStdin, type SupervisorGone } from "./daemon";

const tick = () => new Promise<void>((r) => setImmediate(r));

function watched() {
  const s = new PassThrough();
  const calls: SupervisorGone[] = [];
  const off = watchSupervisorStdin(s, (why) => calls.push(why));
  return { s, calls, off };
}

test("supervisorMode: tylko dokładne MC_DOCK_SUPERVISOR=stdin; brak i inne wartości = jak dziś", () => {
  assert.equal(supervisorMode({ MC_DOCK_SUPERVISOR: "stdin" }), "stdin");
  assert.equal(supervisorMode({}), null);
  for (const v of ["", "1", "STDIN", " stdin", "stdin ", "pipe"]) assert.equal(supervisorMode({ MC_DOCK_SUPERVISOR: v }), null, JSON.stringify(v));
});

test("limity: stop po zniknięciu nadzorcy 1 s, łagodny stop jak dziś 5 s", () => {
  assert.equal(SUPERVISOR_HARD_MS, 1000);
  assert.equal(STOP_HARD_MS, 5000);
});

test("watchSupervisorStdin: dane są odrzucane bez buforowania, EOF → onGone(end) dokładnie raz", async () => {
  const { s, calls } = watched();
  assert.equal(s.readableFlowing, true, "strumień w trybie płynącym");
  s.write("ping\n");
  s.write(Buffer.alloc(64 * 1024, 1));
  await tick();
  assert.deepEqual(calls, [], "dane od nadzorcy nie kończą demona");
  assert.equal(s.readableLength, 0, "nic nie zostaje w buforze");
  s.end();
  await tick();
  await tick();
  assert.deepEqual(calls, ["end"], "EOF, a potem close — jedno wywołanie");
});

test("watchSupervisorStdin: błąd strumienia → onGone(error) raz (bez wyjątku nieobsłużonego)", async () => {
  const { s, calls } = watched();
  s.destroy(Object.assign(new Error("boom"), { code: "EPIPE" }));
  await tick();
  await tick();
  assert.deepEqual(calls, ["error"]);
});

test("watchSupervisorStdin: zamknięcie bez EOF → onGone(close)", async () => {
  const { s, calls } = watched();
  s.destroy();
  await tick();
  assert.deepEqual(calls, ["close"]);
});

test("watchSupervisorStdin: strumień skończony przed podpięciem → onGone od razu", async () => {
  const s = new PassThrough();
  s.resume();
  s.end();
  await new Promise<void>((r) => s.once("end", () => r()));
  const calls: SupervisorGone[] = [];
  watchSupervisorStdin(s, (why) => calls.push(why));
  await tick();
  assert.equal(calls.length, 1);
  assert.ok(calls[0] === "end" || calls[0] === "close", calls[0]);
});

test("watchSupervisorStdin: po wyłączeniu ani EOF, ani późny błąd nie wołają onGone i nie rzucają", async () => {
  const { s, calls, off } = watched();
  off();
  s.end();
  await tick();
  const late = new PassThrough();
  const lateCalls: SupervisorGone[] = [];
  watchSupervisorStdin(late, (why) => lateCalls.push(why))();
  late.destroy(new Error("late"));
  await tick();
  await tick();
  assert.deepEqual(calls, []);
  assert.deepEqual(lateCalls, []);
});

test("stop po zniknięciu nadzorcy: magazyny zamykane przed telemetrią, zawieszona sieć mieści się w limicie", async () => {
  const order: string[] = [];
  const core = { shutdown: async () => { order.push("core-start"); await new Promise((r) => setTimeout(r, 50)); order.push("core-done"); } };
  // Wysyłka bez odpowiedzi serwera: obietnica nigdy się nie rozstrzyga.
  const tel = { shutdown: () => { order.push("tel-start"); return new Promise<void>(() => undefined); } };
  const t0 = Date.now();
  await stopStoresThenTelemetry(core, tel, t0 + SUPERVISOR_HARD_MS);
  const ms = Date.now() - t0;
  assert.deepEqual(order, ["core-start", "core-done", "tel-start"]);
  assert.ok(ms < SUPERVISOR_HARD_MS, `stop trwał ${ms} ms`);
});

test("stop: błąd zamykania magazynów nie blokuje telemetrii; brak rdzenia = sama telemetria", async () => {
  let telCalls = 0;
  const tel = { shutdown: async () => { telCalls++; } };
  await stopStoresThenTelemetry({ shutdown: async () => { throw new Error("x"); } }, tel, Date.now() + 1000);
  await stopStoresThenTelemetry(null, tel, Date.now() + 1000);
  assert.equal(telCalls, 2);
});
