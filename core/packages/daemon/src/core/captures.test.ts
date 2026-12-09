/** WP1-D1 (spec D1 v2 §4.2–4.4, §9.1; K0-21, K0-21a): zrzuty ekranu zadań — nazwa bez rozszerzenia,
 *  sprawdzenie pliku przed użyciem (`validateShot`/`readShot`) i sprzątanie `captures/` (24 h, limity). */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readdir, rename, rm, stat, symlink, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { CAPTURE_NAME_RE } from "@mc/shared/src/dock/text-rules";
import {
  CAPTURE_EXT, CAPTURE_MAX_AGE_MS, CAPTURE_MAX_BYTES, CAPTURE_MEDIA_TYPE, CAPTURE_RETENTION_MS, CAPTURE_SWEEP_INTERVAL_MS,
  CAPTURE_SWEEP_MAX_BYTES, CAPTURE_SWEEP_MAX_FILES, CAPTURE_TASK_DIR_GRACE_MS, SHOT_REJECT_REASONS,
  captureFile, readShot, sweepCaptures, validateShot,
} from "./captures";

const SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const PNG = Buffer.concat([SIG, Buffer.from("IHDR atrapa zrzutu")]);
const NAME = "20261025-213512-k3f9qz";
/** Stały punkt odniesienia; mtime plików ustawiany względem niego (utimes), `now` wstrzykiwane. */
const T = Date.UTC(2026, 9, 25, 20, 0, 0);
const MIN = 60_000;
const HOUR = 3_600_000;

async function tempDir(t: { after: (fn: () => Promise<void>) => void }): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "mc-captures-"));
  t.after(async () => {
    await chmod(dir, 0o700).catch(() => undefined);
    await rm(dir, { recursive: true, force: true });
  });
  return dir;
}

async function put(dir: string, file: string, data: Buffer | string, mtimeMs = T): Promise<string> {
  const path = join(dir, file);
  await writeFile(path, data, { mode: 0o600 });
  await utimes(path, mtimeMs / 1000, mtimeMs / 1000);
  return path;
}

async function listing(dir: string): Promise<string[]> {
  return (await readdir(dir)).sort();
}

test("CAPTURE_NAME_RE (K0-21a): nazwa bez rozszerzenia; .png/.jpg, wielkie litery, długości i ścieżki → odrzucone", () => {
  assert.equal(CAPTURE_NAME_RE.test(NAME), true);
  assert.equal(CAPTURE_NAME_RE.test("20261025-213512-000000"), true);
  for (const bad of [`${NAME}.png`, `${NAME}.jpg`, "20261025-213512-K3F9QZ", "2026102-213512-k3f9qz", "20261025-21351-k3f9qz",
    "20261025-213512-k3f9q", "20261025-213512-k3f9qzz", "20261025_213512_k3f9qz", `../${NAME}`, `${NAME}/x`, ` ${NAME}`, `${NAME}\n`, ""]) {
    assert.equal(CAPTURE_NAME_RE.test(bad), false, JSON.stringify(bad));
  }
  assert.equal(captureFile("/d/captures", NAME), `/d/captures/${NAME}.png`);
  assert.equal(CAPTURE_EXT, ".png");
  assert.equal(captureFile("/d/captures", `${NAME}.png`), null);
  assert.equal(captureFile("/d/captures", 42), null);
});

test("stałe zgodne ze spec D1 v2 §4: 3,5 MiB, 15 min, 24 h, co godzinę, 50 plików / 200 MiB", () => {
  assert.equal(CAPTURE_MAX_BYTES, 3_670_016);
  assert.ok(Math.ceil(CAPTURE_MAX_BYTES / 3) * 4 < 5_000_000, "base64 mieści się w 5 MB");
  assert.equal(CAPTURE_MAX_AGE_MS, 15 * MIN);
  assert.equal(CAPTURE_RETENTION_MS, 24 * HOUR);
  assert.equal(CAPTURE_SWEEP_INTERVAL_MS, HOUR);
  assert.equal(CAPTURE_SWEEP_MAX_FILES, 50);
  assert.equal(CAPTURE_SWEEP_MAX_BYTES, 200 * 1024 * 1024);
  assert.equal(CAPTURE_MEDIA_TYPE, "image/png");
  assert.deepEqual([...SHOT_REJECT_REASONS], ["name", "missing", "not-file", "outside", "too-big", "stale", "format"]);
});

test("validateShot/readShot: poprawny PNG → ok (rozmiar, mtime), base64 = bajty pliku; katalog pod dowiązaniem (/var → /private/var) nie przeszkadza", async (t) => {
  const dir = await tempDir(t);
  await put(dir, `${NAME}.png`, PNG);
  const opts = { dir, now: () => T + 5 * MIN };
  const v = await validateShot(NAME, opts);
  assert.equal(v.ok, true);
  if (!v.ok) return;
  assert.equal(v.shot.name, NAME);
  assert.equal(v.shot.bytes, PNG.length);
  assert.equal(v.shot.path, join(dir, `${NAME}.png`));
  assert.ok(Math.abs(v.shot.mtimeMs - T) < 1000);
  const r = await readShot(NAME, opts);
  assert.equal(r.ok, true);
  if (!r.ok) return;
  assert.equal(r.mediaType, "image/png");
  assert.deepEqual(Buffer.from(r.data, "base64"), PNG);
  assert.equal(r.shot.bytes, PNG.length);
});

test("name: nazwa z .png, .jpg, ścieżka, nie-string → reason name (bez dotykania dysku)", async (t) => {
  const dir = await tempDir(t);
  await put(dir, `${NAME}.png`, PNG);
  const opts = { dir, now: () => T, realpath: async () => { throw new Error("nie powinno sięgać do dysku"); } };
  for (const bad of [`${NAME}.png`, `${NAME}.jpg`, `../${NAME}`, "", null, undefined, 7, { name: NAME }]) {
    assert.deepEqual(await validateShot(bad, opts), { ok: false, reason: "name" }, String(bad));
    assert.deepEqual(await readShot(bad, opts), { ok: false, reason: "name" }, String(bad));
  }
});

test("missing: brak pliku, brak katalogu, plik .jpg o tej nazwie → missing", async (t) => {
  const dir = await tempDir(t);
  const opts = { dir, now: () => T };
  assert.deepEqual(await validateShot(NAME, opts), { ok: false, reason: "missing" });
  await put(dir, `${NAME}.jpg`, PNG);
  assert.deepEqual(await validateShot(NAME, opts), { ok: false, reason: "missing" }, "tylko .png");
  assert.deepEqual(await readShot(NAME, { dir: join(dir, "nie-ma"), now: () => T }), { ok: false, reason: "missing" });
});

test("not-file: dowiązanie do poprawnego PNG (także spoza katalogu) i katalog o nazwie zrzutu → not-file", async (t) => {
  const dir = await tempDir(t);
  const outside = await tempDir(t);
  const target = await put(outside, "obcy.png", PNG);
  await symlink(target, join(dir, `${NAME}.png`));
  const opts = { dir, now: () => T };
  assert.deepEqual(await validateShot(NAME, opts), { ok: false, reason: "not-file" });
  assert.deepEqual(await readShot(NAME, opts), { ok: false, reason: "not-file" });
  const other = "20261025-213512-aaaaaa";
  await put(dir, "inny.png", PNG);
  await symlink("inny.png", join(dir, `${other}.png`));
  assert.deepEqual(await validateShot(other, opts), { ok: false, reason: "not-file" }, "dowiązanie względne w tym samym katalogu też");
  const asDir = "20261025-213512-bbbbbb";
  await mkdir(join(dir, `${asDir}.png`));
  assert.deepEqual(await validateShot(asDir, opts), { ok: false, reason: "not-file" });
});

test("outside: realpath pliku poza katalogiem zrzutów (wyścig po lstat) → outside", async (t) => {
  const dir = await tempDir(t);
  await put(dir, `${NAME}.png`, PNG);
  const realpath = async (p: string) => (p.endsWith(CAPTURE_EXT) ? join("/elsewhere", basename(p)) : p);
  assert.deepEqual(await validateShot(NAME, { dir, now: () => T, realpath }), { ok: false, reason: "outside" });
  assert.deepEqual(await readShot(NAME, { dir, now: () => T, realpath }), { ok: false, reason: "outside" });
  const nested = async (p: string) => (p.endsWith(CAPTURE_EXT) ? join(p.slice(0, -basename(p).length), "sub", basename(p)) : p);
  assert.deepEqual(await validateShot(NAME, { dir, now: () => T, realpath: nested }), { ok: false, reason: "outside" }, "podkatalog też jest poza");
});

test("not-file: plik podmieniony między lstat a open (inny i-węzeł) → not-file, bajty podmiany nie trafiają do zadania", async (t) => {
  const dir = await tempDir(t);
  const file = await put(dir, `${NAME}.png`, PNG);
  const swap = await put(dir, "podmiana.tmp", Buffer.concat([SIG, Buffer.from("cudza treść")]));
  let swapped = false;
  const realpath = async (p: string) => {
    if (!swapped && p === file) { swapped = true; await rename(swap, file); }
    return p;
  };
  assert.deepEqual(await readShot(NAME, { dir, now: () => T, realpath }), { ok: false, reason: "not-file" });
  assert.equal(swapped, true);
});

test("too-big: CAPTURE_MAX_BYTES + 1 → too-big; dokładnie CAPTURE_MAX_BYTES → ok", async (t) => {
  const dir = await tempDir(t);
  const big = Buffer.alloc(CAPTURE_MAX_BYTES + 1);
  SIG.copy(big);
  await put(dir, `${NAME}.png`, big);
  const opts = { dir, now: () => T };
  assert.deepEqual(await validateShot(NAME, opts), { ok: false, reason: "too-big" });
  assert.deepEqual(await readShot(NAME, opts), { ok: false, reason: "too-big" });
  const edge = "20261025-213512-cccccc";
  await put(dir, `${edge}.png`, big.subarray(0, CAPTURE_MAX_BYTES));
  const r = await readShot(edge, opts);
  assert.equal(r.ok, true);
  if (r.ok) assert.equal(Buffer.from(r.data, "base64").length, CAPTURE_MAX_BYTES);
});

test("stale: mtime starszy niż 15 min → stale; 14 min → ok", async (t) => {
  const dir = await tempDir(t);
  await put(dir, `${NAME}.png`, PNG);
  assert.deepEqual(await validateShot(NAME, { dir, now: () => T + CAPTURE_MAX_AGE_MS + 1000 }), { ok: false, reason: "stale" });
  assert.deepEqual(await readShot(NAME, { dir, now: () => T + CAPTURE_MAX_AGE_MS + 1000 }), { ok: false, reason: "stale" });
  assert.equal((await validateShot(NAME, { dir, now: () => T + 14 * MIN })).ok, true);
});

test("format: zła sygnatura (GIF, JPEG), plik krótszy niż 8 B, pusty → format", async (t) => {
  const dir = await tempDir(t);
  const opts = { dir, now: () => T };
  const cases: Array<[string, Buffer]> = [
    ["20261025-213512-gif000", Buffer.from("GIF89a................")],
    ["20261025-213512-jpg000", Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46])],
    ["20261025-213512-short0", SIG.subarray(0, 4)],
    ["20261025-213512-empty0", Buffer.alloc(0)],
  ];
  for (const [name, data] of cases) {
    await put(dir, `${name}.png`, data);
    assert.deepEqual(await validateShot(name, opts), { ok: false, reason: "format" }, name);
    assert.deepEqual(await readShot(name, opts), { ok: false, reason: "format" }, name);
  }
});

test("sweepCaptures: retencja 24 h poza zrzutami zadań w toku, mtime z przyszłości, pliki .tmp, dowiązania; cudze pliki zostają", async (t) => {
  const dir = await tempDir(t);
  const outside = await tempDir(t);
  const target = await put(outside, "cel.png", PNG);
  const n = (s: string) => `20261025-213512-${s}`;
  await put(dir, `${n("old000")}.png`, PNG, T - 25 * HOUR);
  await put(dir, `${n("fresh0")}.png`, PNG, T - HOUR);
  await put(dir, `${n("keep00")}.png`, PNG, T - 30 * HOUR);
  await put(dir, `${n("futur0")}.png`, PNG, T + 25 * HOUR);
  await put(dir, `.${n("tmp000")}.tmp`, PNG, T - 25 * HOUR);
  await put(dir, `.${n("tmp001")}.png.tmp`, PNG, T - 25 * HOUR);
  await put(dir, `.${n("tmp002")}.tmp`, PNG, T - MIN);
  await put(dir, "notatki.txt", "cudze", T - 48 * HOUR);
  await put(dir, `${n("jpg000")}.jpg`, PNG, T - 48 * HOUR);
  await symlink(target, join(dir, `${n("link00")}.png`));
  await mkdir(join(dir, `${n("dir000")}.png`));
  const events: Array<[string, unknown]> = [];
  const r = await sweepCaptures({ dir, now: () => T, keepNames: [n("keep00")], log: (e, f) => events.push([e, f]) });
  assert.deepEqual(r, { removed: 5, dirsRemoved: 0, kept: 2, keptBytes: 2 * PNG.length, errors: 0 });
  assert.deepEqual(await listing(dir), [`.${n("tmp002")}.tmp`, `${n("dir000")}.png`, `${n("fresh0")}.png`, `${n("jpg000")}.jpg`, `${n("keep00")}.png`, "notatki.txt"].sort());
  assert.ok((await stat(target)).isFile(), "cel dowiązania nietknięty");
  assert.deepEqual(events, [["captures.sweep", { removed: 5, dirs: 0, kept: 2, errors: 0 }]], "log tylko z liczbami");
});

test("sweepCaptures: twardy limit 50 plików — najstarsze pierwsze, zrzut zadania w toku zostaje mimo wieku", async (t) => {
  const dir = await tempDir(t);
  const names = Array.from({ length: 55 }, (_, i) => `20261025-213512-x${String(i).padStart(5, "0")}`);
  for (const [i, name] of names.entries()) await put(dir, `${name}.png`, PNG, T - (55 - i) * MIN);
  const r = await sweepCaptures({ dir, now: () => T, keepNames: [names[0]] });
  assert.equal(r.removed, 5);
  assert.equal(r.kept, 50);
  const left = await listing(dir);
  assert.ok(left.includes(`${names[0]}.png`), "najstarszy, ale należy do zadania w toku");
  for (const i of [1, 2, 3, 4, 5]) assert.ok(!left.includes(`${names[i]}.png`), `usunięty ${i}`);
  assert.ok(left.includes(`${names[6]}.png`));
  const again = await sweepCaptures({ dir, now: () => T });
  assert.deepEqual(again, { removed: 0, dirsRemoved: 0, kept: 50, keptBytes: 50 * PNG.length, errors: 0 }, "drugi przebieg nic nie rusza");
});

test("sweepCaptures: twardy limit bajtów — usuwa najstarsze, aż suma ≤ maxBytes", async (t) => {
  const dir = await tempDir(t);
  const data = Buffer.concat([SIG, Buffer.alloc(92)]);
  for (const [i, s] of ["b00000", "b00001", "b00002"].entries()) await put(dir, `20261025-213512-${s}.png`, data, T - (3 - i) * MIN);
  const r = await sweepCaptures({ dir, now: () => T, maxBytes: 250 });
  assert.deepEqual(r, { removed: 1, dirsRemoved: 0, kept: 2, keptBytes: 200, errors: 0 });
  assert.deepEqual(await listing(dir), ["20261025-213512-b00001.png", "20261025-213512-b00002.png"]);
});

test("sweepCaptures: podkatalogi captures/<taskId>/ — zakończone usunięte z zawartością, w toku i świeże zostają, cudze nietknięte", async (t) => {
  const dir = await tempDir(t);
  const outside = await tempDir(t);
  const mk = async (name: string, mtimeMs: number) => {
    await mkdir(join(dir, name));
    await put(join(dir, name), `${NAME}.png`, PNG);
    await utimes(join(dir, name), mtimeMs / 1000, mtimeMs / 1000);
  };
  await mk("t_0123abcd", T - HOUR);
  await mk("t_89abcdef", T - HOUR);
  await mk("t_00000000", T - CAPTURE_TASK_DIR_GRACE_MS + MIN);
  await mk("t_xyz", T - 48 * HOUR);
  await put(outside, "zostaje.txt", "x");
  await symlink(outside, join(dir, "t_11111111"));
  const r = await sweepCaptures({ dir, now: () => T, activeTaskIds: ["t_89abcdef"] });
  assert.equal(r.dirsRemoved, 1);
  assert.equal(r.errors, 0);
  assert.deepEqual(await listing(dir), ["t_00000000", "t_11111111", "t_89abcdef", "t_xyz"]);
  assert.ok((await stat(join(outside, "zostaje.txt"))).isFile(), "dowiązanie o nazwie zadania nie jest katalogiem zadania");
});

test("sweepCaptures: brak katalogu → zero bez błędu i bez logu; błąd unlink → klasa w logu, bez nazwy pliku", async (t) => {
  const events: Array<[string, unknown]> = [];
  const log = (e: string, f?: unknown) => { events.push([e, f]); };
  const root = await tempDir(t);
  assert.deepEqual(await sweepCaptures({ dir: join(root, "captures"), now: () => T, log }), { removed: 0, dirsRemoved: 0, kept: 0, keptBytes: 0, errors: 0 });
  assert.deepEqual(events, []);
  const dir = join(root, "ro");
  await mkdir(dir);
  await put(dir, `${NAME}.png`, PNG, T - 25 * HOUR);
  await chmod(dir, 0o500);
  let r;
  try {
    r = await sweepCaptures({ dir, now: () => T, log });
  } finally {
    await chmod(dir, 0o700);
  }
  if (process.getuid?.() === 0) return t.skip("root ignoruje prawa katalogu");
  assert.equal(r.errors, 1);
  assert.equal(r.removed, 0);
  assert.deepEqual(events[0], ["captures.error", { op: "unlink", code: "EACCES" }]);
  assert.ok(!JSON.stringify(events).includes(NAME), "w logu nie ma nazwy zrzutu");
});
