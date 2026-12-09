/** WP-REMOTE (plan §14 B7, §15.1 H1 w wersji testowej): stanowisko `testing/sandbox.mjs` na prawdziwym bundlu
 *  (MC_DOCKD_BUNDLE z scripts/test.mjs), wolne porty od systemu. Logowanie hasłem → state.get pokazuje „Docs”
 *  w needs → answer z requestId zamyka decyzję, a hook /hook/decide niesie wybór; stary requestId → 409 changed;
 *  permission deny dociera do hooka; w dockd.log i w audycie nie ma tekstu pytania ani odpowiedzi; SIGTERM
 *  kończy stanowisko i usługę bez osieroconych procesów. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { request } from "node:http";
import { join } from "node:path";
import { envelope, enrollProof, freePort, makeDeviceKeys } from "./testing/fixtures";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const ROOT = process.env.MC_DAEMON_ROOT;
const skip = !BUNDLE || !existsSync(BUNDLE) || !ROOT ? "brak MC_DOCKD_BUNDLE / MC_DAEMON_ROOT (uruchom przez npm run test)" : false;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

function http(port: number, method: string, path: string, origin: string, body?: unknown): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false,
      headers: { Host: `localhost:${port}`, ...(body !== undefined ? { Origin: origin, "Content-Type": "application/json" } : {}) } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(JSON.stringify(body));
    r.end();
  });
}

const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };

function allFiles(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) out.push(...allFiles(p));
    else if (st.isFile() && st.size < 20 * 1024 * 1024 && !p.endsWith(".sock") && !p.endsWith(".cjs")) out.push(p);
  }
  return out;
}

test("H1: sandbox.mjs — hasło → Docs w needs → answer dochodzi do hooka; stary requestId 409; deny do hooka; log i audyt bez treści; SIGTERM sprząta", { skip, timeout: 90_000 }, async () => {
  const dir = mkdtempSync("/private/tmp/mc-remote-h1-");
  const port = await freePort();
  let gate = await freePort();
  while (gate === port) gate = await freePort();
  const sb = spawn(process.execPath, [join(ROOT!, "src/remote/testing/sandbox.mjs"), "--bundle", BUNDLE!, "--port", String(port), "--gate", String(gate), "--dir", dir],
    { stdio: ["ignore", "pipe", "pipe"] });
  const lines: any[] = [];
  let buf = "";
  sb.stdout!.on("data", (c) => {
    buf += c;
    let i;
    while ((i = buf.indexOf("\n")) >= 0) { lines.push(JSON.parse(buf.slice(0, i))); buf = buf.slice(i + 1); }
  });
  let err = "";
  sb.stderr!.on("data", (c) => { err += c; });
  const sbExit = new Promise<number | null>((r) => sb.on("exit", (code) => r(code)));
  const next = async (pred: (l: any) => boolean, ms = 20_000) => {
    const end = Date.now() + ms;
    for (;;) {
      const i = lines.findIndex(pred);
      if (i >= 0) return lines.splice(i, 1)[0];
      if (Date.now() > end) assert.fail(`brak linii stanowiska w ${ms} ms; stderr: ${err.slice(0, 400)}`);
      await sleep(20);
    }
  };
  let dockdPid = 0;
  try {
    const info = await next((l) => typeof l.origin === "string", 40_000);
    dockdPid = info.pid;
    assert.deepEqual([info.mainPort, info.gatePort, info.origin, info.dir], [port, gate, `http://localhost:${gate}`, dir]);
    assert.ok(alive(info.pid));
    const keys = await makeDeviceKeys();
    const hello = await http(gate, "GET", "/r/api/hello", info.origin);
    const login = await http(gate, "POST", "/r/api/login/password", info.origin, { nonce: hello.json.nonce, password: info.password,
      proof: await enrollProof(keys, hello.json.nonce, hello.json.mac.id), device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } });
    assert.equal(login.status, 200);
    let seq = 0;
    const env = async (kind: string, body: unknown = {}) => http(gate, "POST", "/r/api/call", info.origin,
      await envelope(keys, { mac: hello.json.mac.id, dev: login.json.device.id, sess: login.json.session.token, seq: ++seq, ts: Date.now(), kind, body }));
    const state = async () => (await env("state.get", {})).json.body.state;
    const s = await state();
    const docs = s.agents.find((a: any) => a.name === "Docs");
    const landing = s.agents.find((a: any) => a.name === "Landing");
    assert.deepEqual([docs.group, docs.ask, landing.group, landing.ask], ["needs", "question", "needs", "permission"]);
    assert.equal(s.mac.name, "Studio Mac");
    const answered = await env("answer", { id: docs.id, requestId: docs.requestId, option: 1 });
    assert.deepEqual([answered.status, answered.json.body], [200, { via: "decision" }]);
    const dec = await next((l) => l.ev === "decided" && l.agent === "Docs");
    assert.deepEqual(dec, { ev: "decided", agent: "Docs", behavior: "allow", answers: { "Which heading style should the guide use?": "Title Case" } });
    // Stanowisko zadaje pytanie od nowa (nowy requestId): stary → 409 changed, nic nie wysłane.
    for (let i = 0; i < 100; i++) {
      const d = (await state()).agents.find((a: any) => a.name === "Docs");
      if (d && d.requestId !== docs.requestId) break;
      await sleep(50);
    }
    const stale = await env("answer", { id: docs.id, requestId: docs.requestId, option: 2 });
    assert.deepEqual([stale.status, stale.json.error], [409, "changed"]);
    const deny = await env("permission", { id: landing.id, requestId: landing.requestId, allow: false });
    assert.deepEqual([deny.status, deny.json.body], [200, { via: "decision", allow: false }]);
    assert.deepEqual(await next((l) => l.ev === "decided" && l.agent === "Landing"), { ev: "decided", agent: "Landing", behavior: "deny" });
    assert.equal(lines.some((l) => l.ev === "decided" && l.agent === "Docs"), false, "stary requestId nic nie rozstrzygnął");
  } finally {
    if (sb.exitCode === null) sb.kill("SIGTERM");
    const code = await Promise.race([sbExit, sleep(8000).then(() => "timeout" as const)]);
    if (code === "timeout") { sb.kill("SIGKILL"); if (dockdPid) try { process.kill(dockdPid, "SIGKILL"); } catch { /* już nie żyje */ } }
    assert.equal(code, 0, "stanowisko kończy się kodem 0 po SIGTERM");
  }
  assert.equal(alive(dockdPid), false, "dockd nie żyje po SIGTERM stanowiska");
  try {
    const log = readFileSync(join(dir, "dockd.log"), "utf8");
    assert.match(log, /remote\.call kind=answer outcome=ok/);
    const texts = ["Which heading style", "Sentence case", "Title Case", "Keep as is", "Only the first word", "npm run build", "Rebuild the landing page"];
    for (const file of allFiles(dir)) {
      const isLog = file.endsWith("dockd.log") || /audit\/(remote|input)-\d{4}-\d{2}\.jsonl$/.test(file);
      if (!isLog) continue;
      const text = readFileSync(file, "utf8");
      for (const t of texts) assert.equal(text.includes(t), false, `„${t}” w ${file}`);
    }
    assert.ok(readdirSync(join(dir, "audit")).some((f) => /^remote-\d{4}-\d{2}\.jsonl$/.test(f)));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
