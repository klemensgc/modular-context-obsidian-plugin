/** Zapis w tle z ponawianiem: łączenie zapisów, ponowienie po błędzie bez nowej zmiany, licznik błędów, flush. */
import test from "node:test";
import assert from "node:assert/strict";
import { RetryingWriter } from "./retrying-writer";

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

test("nieudany zapis wraca sam po opóźnieniu, bez nowej zmiany; licznik i stan oczekiwania", async () => {
  let fail = true, writes = 0, errors = 0;
  const w = new RetryingWriter({ write: async () => { writes++; if (fail) throw new Error("x"); }, onError: () => errors++, delaysMs: [20, 40] });
  w.request();
  await w.idle();
  assert.deepEqual(w.status(), { saveErrors: 1, pending: true });
  fail = false;
  await sleep(120);
  await w.idle();
  assert.equal(w.status().pending, false);
  assert.equal(errors, 1);
  assert.equal(writes, 2);
  w.stop();
});

test("zapisy łączone: kilka zmian w trakcie zapisu = jeden kolejny zapis; flush próbuje zaległy od razu", async () => {
  let writes = 0, fail = false;
  let release: () => void = () => undefined;
  const w = new RetryingWriter({ write: async () => { writes++; await new Promise<void>((r) => { release = r; }); if (fail) throw new Error("x"); }, delaysMs: [60_000] });
  w.request(); w.request(); w.request();
  await sleep(5); release();
  await sleep(5); release();
  await w.idle();
  assert.equal(writes, 2);
  fail = true;
  w.request();
  await sleep(5); release();
  await w.idle();
  assert.equal(w.status().pending, true);
  fail = false;
  const f = w.flush();
  await sleep(5); release();
  await f;
  assert.equal(w.status().pending, false);
  assert.equal(writes, 4);
  w.stop();
});

test("po stop() bez ponowień w tle; flush nadal próbuje", async () => {
  let writes = 0, fail = true;
  const w = new RetryingWriter({ write: async () => { writes++; if (fail) throw new Error("x"); }, delaysMs: [10] });
  w.request();
  await w.idle();
  w.stop();
  await sleep(40);
  assert.equal(writes, 1);
  w.request();
  assert.equal(writes, 1, "po stop() nowe zmiany nie startują zapisu");
  fail = false;
  await w.flush();
  assert.equal(writes, 2);
  assert.equal(w.status().pending, false);
});

test("trwała odmowa: jeden wpis onError, bez ponowień i bez licznika błędów; nowa zmiana próbuje raz, sukces znosi odmowę", async () => {
  class Refused extends Error {}
  let refuse = true, writes = 0, errors = 0;
  const w = new RetryingWriter({ write: async () => { writes++; if (refuse) throw new Refused("newer"); }, onError: () => errors++,
    permanent: (e) => e instanceof Refused, delaysMs: [10, 20] });
  w.request();
  await w.idle();
  await sleep(80);
  await w.idle();
  assert.equal(writes, 1, "bez ponowień w tle");
  assert.equal(errors, 1);
  assert.deepEqual(w.status(), { saveErrors: 0, pending: false });
  w.request();
  await w.idle();
  assert.equal(writes, 2);
  assert.equal(errors, 1, "drugi raz bez wpisu w logu");
  assert.equal(w.status().saveErrors, 0);
  refuse = false;
  w.request();
  await w.idle();
  assert.equal(writes, 3);
  w.stop();
});
