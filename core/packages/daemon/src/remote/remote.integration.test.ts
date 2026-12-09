/** WP-REMOTE: prawdziwy bundel (MC_DOCKD_BUNDLE z scripts/test.mjs) jako proces pod atrapą nadzorcy
 *  (`MC_DOCK_SUPERVISOR=stdin`, rura trzymana przez test), katalog i porty z piaskownicy (wolne porty od systemu).
 *  Bez ramek port furtki zamknięty; po hello+state otwarty; po enabled:false zamknięty; koniec rury dalej kończy
 *  usługę ≤ 1 s; w dockd.log i w całym <dir> brak hasła, weryfikatora, sessionKey, supKey i żetonu. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { enrollProof, freePort, makeDeviceKeys, makeState, TEST_HASH, TEST_PASSWORD } from "./testing/fixtures";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const skip = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

async function until<T>(check: () => T | Promise<T>, ms: number, what: string): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await check();
    if (v) return v;
    if (Date.now() > end) assert.fail(`${what}: nie spełniony w ${ms} ms`);
    await sleep(25);
  }
}

function http(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}
const gateOpen = (port: number) => http(port, "GET", "/r/").then((r) => r.status === 200, () => false);
const health = (port: number) => fetch(`http://127.0.0.1:${port}/api/health`).then((r) => (r.ok ? r.json() as Promise<any> : null), () => null);

function allFiles(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) out.push(...allFiles(p));
    else if (st.isFile() && st.size < 20 * 1024 * 1024 && !p.endsWith(".sock")) out.push(p);
  }
  return out;
}

test("furtka w procesie usługi: zamknięta bez ramek, otwarta po hello+state, zamknięta po enabled:false; EOF ≤ 1 s; zero sekretów na dysku", { skip, timeout: 60_000 }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-remote-int-"));
  writeFileSync(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  const port = await freePort();
  let rport = await freePort();
  while (rport === port) rport = await freePort();
  const child = spawn(process.execPath, [BUNDLE!, "run"], {
    env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MC_DOCK_PORT: String(port), MC_DOCK_REMOTE_PORT: String(rport),
      MC_DOCK_SUPERVISOR: "stdin", MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8" },
    stdio: ["pipe", "pipe", "pipe"],
  });
  let out = "";
  child.stdout!.on("data", (c) => { out += c; });
  child.stderr!.on("data", (c) => { out += c; });
  const exited = new Promise<number | null>((r) => child.on("exit", (code) => r(code)));
  const write = (o: unknown) => child.stdin!.write(JSON.stringify(o) + "\n");
  const supKey = Buffer.alloc(32, 0x5a).toString("base64url");
  const mac = await makeDeviceKeys();
  const state = makeState({ origin: `http://localhost:${rport}`, macEcdh: mac.ecdhPub });
  let token = "";
  try {
    await until(() => health(port).then((h) => h?.mode === "daemon"), 15_000, "health");
    assert.equal(await gateOpen(rport), false, "bez ramek port furtki zamknięty");
    // Stan przed hello jest pomijany.
    write({ t: "remote.state", v: 1, n: 1, state });
    await sleep(300);
    assert.equal(await gateOpen(rport), false, "state przed hello pomijany");
    write({ t: "remote.hello", v: 1, supKey });
    write({ t: "remote.state", v: 1, n: 2, state });
    await until(() => gateOpen(rport), 5000, "furtka otwarta po hello+state");
    const caps = await fetch(`http://127.0.0.1:${port}/api/capabilities`).then((r) => r.json() as Promise<any>);
    assert.deepEqual(caps.remote, { available: true, enabled: true, gate: "listening", port: rport });
    // Trasy tablicy nie istnieją na furtce.
    assert.equal((await http(rport, "GET", "/api/agents")).status, 404);
    // Logowanie hasłem — żeton, który potem szukamy na dysku.
    const keys = await makeDeviceKeys();
    const hello = await http(rport, "GET", "/r/api/hello");
    const login = await http(rport, "POST", "/r/api/login/password", { Origin: `http://localhost:${rport}`, "Content-Type": "application/json" },
      JSON.stringify({ nonce: hello.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, hello.json.nonce),
        device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }));
    assert.equal(login.status, 200);
    token = login.json.session.token;
    const bad = await http(rport, "POST", "/r/api/login/password", { Origin: `http://localhost:${rport}`, "Content-Type": "application/json" },
      JSON.stringify({ nonce: (await http(rport, "GET", "/r/api/hello")).json.nonce, password: "secret-" + "guess-123", proof: "x",
        device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }));
    assert.equal(bad.json.error, "bad-proof");
    // Wyłączenie.
    write({ t: "remote.state", v: 1, n: 3, state: { ...state, enabled: false } });
    await until(() => gateOpen(rport).then((o) => !o), 2000, "furtka zamknięta po enabled:false");
    // Śmieci na rurze nie kończą usługi; koniec rury — tak, ≤ 1 s.
    child.stdin!.write("ping\n{bad\n");
    await sleep(100);
    assert.equal(child.exitCode, null);
    const t0 = Date.now();
    child.stdin!.end();
    const code = await Promise.race([exited, sleep(3000).then(() => "żyje" as const)]);
    assert.equal(code, 0);
    assert.ok(Date.now() - t0 <= 1500, `stop po EOF trwał ${Date.now() - t0} ms`);
  } finally {
    if (child.exitCode === null) child.kill("SIGKILL");
  }
  const log = readFileSync(join(dir, "dockd.log"), "utf8");
  assert.match(log, /remote\.gate\.listening/);
  assert.match(log, /remote\.login\.ok/);
  assert.match(log, /remote\.frame\.ignored why=before-hello/);
  assert.ok(existsSync(join(dir, "audit")), "katalog audytu");
  assert.ok(readdirSync(join(dir, "audit")).some((f) => /^remote-\d{4}-\d{2}\.jsonl$/.test(f)), "plik audytu remote-YYYY-MM.jsonl");
  const secrets: Record<string, string> = { password: TEST_PASSWORD, guess: "secret-guess-123", hash: TEST_HASH, sessionKey: state.sessionKey!, supKey, token,
    tokenMac: token.slice(token.lastIndexOf(".") + 1) };
  assert.ok(token.length > 50);
  for (const file of allFiles(dir)) {
    const text = readFileSync(file).toString("latin1") + readFileSync(file, "utf8");
    for (const [what, s] of Object.entries(secrets)) assert.equal(text.includes(s), false, `${what} w ${file}`);
  }
  for (const [what, s] of Object.entries(secrets)) assert.equal(out.includes(s), false, `${what} na stdout/stderr`);
});
