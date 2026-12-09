/** Zbudowany `mo.cjs` przeciw atrapie usługi (plan.md 1B, definicja ukończenia 1–10).
 *  Wszystkie wartości są zmyślone i tworzone w teście; piaskownica /private/tmp/mo-sejf-cli-*. */
import test, { after, before } from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { chmodSync, existsSync, mkdtempSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { StubService } from "./testing/stub-service";
import { rmTemp } from "../testing/rm-temp";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "..", "..");
const box = mkdtempSync("/private/tmp/mo-sejf-cli-");
const bundle = join(box, "mo.cjs");
const MARK = `fakeMARK${randomBytes(12).toString("hex")}`;
const LONG = `fakeLONG${"Zx9$`\"'\\é🔑".repeat(5000)}${randomBytes(8).toString("hex")}`;
const sha = (s: string) => createHash("sha256").update(s).digest("hex");

const stub = new StubService([
  { name: "API_TOKEN", kind: "api-key", values: { value: MARK }, labels: ["deploy"], opRefs: ["op://Agents/Api/credential"] },
  { name: "db", kind: "login", values: { username: "fake-user-01", password: `${MARK}-pw` } },
  { name: "LONG_ONE", kind: "token", values: { value: LONG } },
  { name: "NEVER", kind: "password", values: { value: `${MARK}-never` }, reveal: "never" },
]);

before(async () => {
  const b = spawnSync(process.execPath, ["-e", `require("esbuild").buildSync({entryPoints:["src/mo/main.ts"],bundle:true,platform:"node",target:"node22",format:"cjs",outfile:${JSON.stringify(bundle)},logLevel:"error"})`], { cwd: root, encoding: "utf8" });
  assert.equal(b.status, 0, b.stderr);
  await stub.start();
});
after(async () => { await stub.stop(); rmTemp(box); });

interface Result { code: number | null; signal: NodeJS.Signals | null; out: string; err: string }

function mo(args: string[], opts: { env?: NodeJS.ProcessEnv; port?: number; onSpawn?: (pid: number) => void; cwd?: string } = {}): Promise<Result> {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [bundle, ...args], {
      cwd: opts.cwd ?? box,
      env: { PATH: process.env.PATH, HOME: box, TMPDIR: join(box, "tmp"), MC_DOCK_PORT: String(opts.port ?? stub.port), ...opts.env },
      stdio: ["ignore", "pipe", "pipe"],
    });
    opts.onSpawn?.(child.pid ?? 0);
    let out = ""; let err = "";
    child.stdout.on("data", (c) => (out += c));
    child.stderr.on("data", (c) => (err += c));
    child.on("close", (code, signal) => resolve({ code, signal, out, err }));
  });
}

const node = (code: string) => [process.execPath, "-e", code];
const reset = (mode: StubService["mode"] = "granted") => { stub.mode = mode; stub.autoGrantMs = null; stub.corrupt = false; stub.requests.clear(); stub.granted.clear(); stub.calls.length = 0; };
const noMark = (r: Result) => { assert.ok(!r.out.includes(MARK), "value on stdout"); assert.ok(!r.err.includes(MARK), "value on stderr"); };

test("run: wartość w środowisku dziecka, wyjście zamaskowane, kod dziecka", async () => {
  reset();
  const r = await mo(["run", "API_TOKEN", "--", ...node(`console.log(process.env.API_TOKEN); console.error(Buffer.from(process.env.API_TOKEN).toString("base64")); process.exit(process.env.API_TOKEN === ${JSON.stringify(MARK)} ? 5 : 1)`)]);
  assert.equal(r.code, 5, r.err);
  assert.equal(r.out, "[secret:API_TOKEN]\n");
  assert.match(r.err, /\[secret:API_TOKEN\]/);
  noMark(r);
  const use = stub.calls.find((c) => c.path === "/api/secrets/use");
  assert.equal((use?.body as { mode?: string }).mode, "env");
  assert.equal(use?.headers["x-mc-dock"], "1");
  assert.ok(!JSON.stringify(stub.calls).includes(MARK), "mo sent the value to the service");
});

test("run: wartości nie widać w ps (argv dziecka ani mo), brak plików tymczasowych z wartością", async () => {
  reset();
  const pidFile = join(box, "child.pid");
  const tmp = join(box, "tmp");
  spawnSync("mkdir", ["-p", tmp]);
  let moPid = 0;
  const running = mo(["run", "API_TOKEN", "--", ...node(`require("fs").writeFileSync(${JSON.stringify(pidFile)}, String(process.pid)); setTimeout(()=>{}, 1500)`)], { onSpawn: (p) => (moPid = p) });
  // Plik powstaje, zanim dziecko zapisze w nim pid — czekamy na treść, nie na sam plik (wyścig z 1869/1870).
  const pidOf = () => (existsSync(pidFile) ? readFileSync(pidFile, "utf8").trim() : "");
  for (let i = 0; i < 100 && !/^\d+$/.test(pidOf()); i++) await new Promise((r) => setTimeout(r, 30));
  const childPid = pidOf();
  assert.match(childPid, /^\d+$/, "child never wrote its pid");
  for (const pid of [childPid, String(moPid)]) {
    const ps = spawnSync("ps", ["-ww", "-o", "command=", "-p", pid], { encoding: "utf8" });
    assert.ok(ps.stdout.length > 0, `ps saw nothing for ${pid}`);
    assert.ok(!ps.stdout.includes(MARK), "value visible in ps argv");
  }
  const r = await running;
  assert.equal(r.code, 0, r.err);
  const walk = (d: string): string[] => readdirSync(d).flatMap((f) => { const p = join(d, f); return statSync(p).isDirectory() ? walk(p) : [p]; });
  for (const f of walk(box)) if (f !== bundle) assert.ok(!readFileSync(f).includes(MARK), `value in file ${f}`);
});

test("run --stdin: wartość na stdin bez nowej linii; login → NAME_USERNAME i NAME_PASSWORD", async () => {
  reset();
  const s = await mo(["run", "--stdin", "API_TOKEN", "--", ...node(`let d="";process.stdin.on("data",c=>d+=c).on("end",()=>process.exit(d===${JSON.stringify(MARK)}?0:3))`)]);
  assert.equal(s.code, 0, s.err);
  assert.equal((stub.calls.find((c) => c.path === "/api/secrets/use")?.body as { mode?: string }).mode, "stdin");
  const l = await mo(["run", "db", "--", ...node(`process.exit(process.env.DB_USERNAME==="fake-user-01" && process.env.DB_PASSWORD===${JSON.stringify(`${MARK}-pw`)} ? 0 : 4)`)]);
  assert.equal(l.code, 0, l.err);
});

test("run: bardzo długa wartość ze znakami specjalnymi dochodzi bez zmian", async () => {
  reset();
  const r = await mo(["run", "LONG_ONE", "--", ...node(`const h=require("crypto").createHash("sha256").update(process.env.LONG_ONE).digest("hex"); process.stdout.write(process.env.LONG_ONE, () => process.exit(h===${JSON.stringify(sha(LONG))}?0:6))`)]);
  assert.equal(r.code, 0, r.err);
  assert.equal(r.out, "[secret:LONG_ONE]");
});

test("run: --env, --env-file (odwołania, op://, zwykłe wpisy) i odwołanie w istniejącym środowisku", async () => {
  reset();
  const file = join(box, ".env.mo");
  writeFileSync(file, "PLAIN=hello\nFROM_OP=op://Agents/Api/credential\nexport PW=mo://db/password\n");
  const r = await mo(["run", "--env", "GH=mo://API_TOKEN", "--env-file", file, "--", ...node(
    `const e=process.env; process.exit(e.GH===${JSON.stringify(MARK)} && e.FROM_OP===${JSON.stringify(MARK)} && e.PW===${JSON.stringify(`${MARK}-pw`)} && e.PLAIN==="hello" && e.PRESET===${JSON.stringify(MARK)} ? 0 : 8)`)],
  { env: { PRESET: "mo://API_TOKEN" } });
  assert.equal(r.code, 0, r.err);
  const amb = await mo(["run", "--env", "X=mo://db", "--", "true"]);
  assert.equal(amb.code, 125);
  assert.match(amb.err, /several fields/);
});

test("prośba czeka, potem zgoda: komunikat czekania, „allowed for”, kod dziecka", async () => {
  reset("pending");
  stub.autoGrantMs = 300;
  const r = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(r.code, 0, r.err);
  assert.match(r.err, /waiting for the owner to allow API_TOKEN in modularOS/);
  assert.match(r.err, /allowed for 1 h\./);
  noMark(r);
});

test("--wait mija → 122; ponowne uruchomienie dołącza do tej samej prośby", async () => {
  reset("pending");
  const a = await mo(["request", "API_TOKEN", "--wait", "1"]);
  assert.equal(a.code, 122);
  assert.match(a.err, /still waiting for the owner/);
  const b = await mo(["request", "API_TOKEN", "--wait", "0"]);
  assert.equal(b.code, 122);
  assert.equal(stub.requests.size, 1);
  const id = [...stub.requests.keys()][0];
  setTimeout(() => stub.decide(id, "granted"), 200);
  const c = await mo(["request", "API_TOKEN", "--wait", "5"]);
  assert.equal(c.code, 0, c.err);
});

test("odmowa → 121; cisza po odmowie → 121 z minutami", async () => {
  reset("denied");
  const d = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(d.code, 121);
  assert.match(d.err, /the owner denied access to API_TOKEN\. Do not retry/);
  reset("cooldown");
  const c = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(c.code, 121);
  assert.match(c.err, /Do not retry for 9 minutes/);
});

test("szlif 6: odmowa automatyczna aplikacji → 126 z własnym komunikatem, nie „denied”", async () => {
  reset("unverified");
  const d = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(d.code, 126);
  assert.match(d.err, /could not verify who is asking, so the owner was not asked/);
  assert.doesNotMatch(d.err, /denied/);
});

test("usługa niedostępna → 123 bez zapasowej drogi (op w PATH nie jest wołany, .env nie czytany)", async () => {
  const bin = join(box, "bin"); spawnSync("mkdir", ["-p", bin]);
  const sentinel = join(box, "op-called");
  writeFileSync(join(bin, "op"), `#!/bin/sh\ntouch ${sentinel}\n`); chmodSync(join(bin, "op"), 0o755);
  writeFileSync(join(box, ".env"), "API_TOKEN=from-dotenv\n");
  const r = await mo(["run", "API_TOKEN", "--", ...node("process.exit(process.env.API_TOKEN ? 9 : 0)")], { port: 47999 === stub.port ? 47998 : 47999, env: { PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(r.code, 123);
  assert.match(r.err, /modularOS Secrets is not running/);
  assert.ok(!existsSync(sentinel));
  for (const mode of ["unavailable", "busy", "paused"] as const) {
    reset(mode);
    assert.equal((await mo(["run", "API_TOKEN", "--", "true"])).code, 123, mode);
  }
});

test("nieznany sekret → 124, nieustalony wołający → 126, wygasła dzierżawa → jedno ponowne pytanie", async () => {
  reset();
  const n = await mo(["run", "NOPE", "--", "true"]);
  assert.equal(n.code, 124);
  assert.match(n.err, /no secret named NOPE is available to agents/);
  reset("peer-unknown");
  assert.equal((await mo(["status"])).code, 126);
  reset("gone");
  const g = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(g.code, 0, g.err);
  assert.match(g.err, /access to API_TOKEN has ended\. Asking the owner again/);
});

test("read: bez --reveal 125 z podpowiedzią; z --reveal wartość + ostrzeżenie; reveal never → 121", async () => {
  reset();
  const a = await mo(["read", "mo://API_TOKEN"]);
  assert.equal(a.code, 125);
  assert.match(a.err, /--reveal/);
  assert.equal(stub.calls.length, 0);
  const b = await mo(["read", "mo://API_TOKEN", "--reveal", "-n"]);
  assert.equal(b.code, 0, b.err);
  assert.equal(sha(b.out), sha(MARK));
  assert.match(b.err, /warning: the value is printed below/);
  const use = stub.calls.find((c) => c.path === "/api/secrets/use")?.body as { mode?: string; uses?: number };
  assert.deepEqual([use.mode, use.uses], ["print", 1]);
  const c = await mo(["read", "NEVER", "--reveal"]);
  assert.equal(c.code, 121);
  assert.match(c.err, /can never be printed/);
});

test("--no-mask żąda trybu print i ostrzega", async () => {
  reset();
  const r = await mo(["run", "--no-mask", "API_TOKEN", "--", "true"]);
  assert.equal(r.code, 0, r.err);
  assert.equal((stub.calls.find((c) => c.path === "/api/secrets/use")?.body as { mode?: string }).mode, "print");
  assert.match(r.err, /--no-mask is on/);
});

test("uszkodzona pieczęć → 123", async () => {
  reset();
  stub.corrupt = true;
  const r = await mo(["run", "API_TOKEN", "--", "true"]);
  assert.equal(r.code, 123);
  assert.match(r.err, /could not open the sealed value/);
});

test("SIGTERM w trakcie czekania: anulowanie własnej prośby, kod 143", async () => {
  reset("pending");
  let pid = 0;
  const running = mo(["run", "API_TOKEN", "--", "true"], { onSpawn: (p) => (pid = p) });
  for (let i = 0; i < 100 && stub.requests.size === 0; i++) await new Promise((r) => setTimeout(r, 30));
  await new Promise((r) => setTimeout(r, 100));
  process.kill(pid, "SIGTERM");
  const r = await running;
  assert.equal(r.code, 143);
  assert.equal([...stub.requests.values()][0].state, "cancelled");
  assert.ok(stub.calls.some((c) => c.path === "/api/secrets/cancel"));
});

test("SIGINT trafia do polecenia potomnego; kod = kod polecenia", async () => {
  reset();
  const ready = join(box, "ready");
  let pid = 0;
  const running = mo(["run", "API_TOKEN", "--", ...node(`process.on("SIGINT",()=>process.exit(42)); require("fs").writeFileSync(${JSON.stringify(ready)},"1"); setTimeout(()=>process.exit(1),5000)`)], { onSpawn: (p) => (pid = p) });
  for (let i = 0; i < 200 && !existsSync(ready); i++) await new Promise((r) => setTimeout(r, 25));
  process.kill(pid, "SIGINT");
  assert.equal((await running).code, 42);
});

test("równoległe wywołania dostają właściwe wartości", async () => {
  reset();
  const runs = await Promise.all(Array.from({ length: 8 }, (_, i) => (i % 2
    ? mo(["run", "API_TOKEN", "--", ...node(`process.exit(process.env.API_TOKEN===${JSON.stringify(MARK)}?0:1)`)])
    : mo(["run", "db", "--", ...node(`process.exit(process.env.DB_PASSWORD===${JSON.stringify(`${MARK}-pw`)}?0:1)`)]))));
  runs.forEach((r, i) => assert.equal(r.code, 0, `run ${i}: ${r.err}`));
});

test("list, status, whoami, help, --version — bez wartości", async () => {
  reset();
  const l = await mo(["list"]);
  assert.equal(l.code, 0);
  assert.match(l.out, /API_TOKEN\s+api-key\s+@deploy/);
  noMark(l);
  const lj = await mo(["list", "--json"]);
  assert.equal(JSON.parse(lj.out).items.length, 4);
  noMark(lj);
  assert.match((await mo(["status"])).out, /state: ready/);
  assert.match((await mo(["whoami"])).out, /agent: claude/);
  assert.match((await mo(["help"])).out, /mo run/);
  assert.match((await mo(["--version"])).out, /^mo \d/);
  assert.equal((await mo(["bogus"])).code, 125);
});
