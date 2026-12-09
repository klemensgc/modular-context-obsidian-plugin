/** WP-REMOTE §5.2: dekoder ramek ze stdin — śmieci, linia > 256 KB, hello ×2, state przed hello, deny. */
import test from "node:test";
import assert from "node:assert/strict";
import { FRAME_LINE_MAX, SupervisorFrameDecoder, SupervisorLink, type FrameSkip, type SupervisorFrame } from "./supervisor-frames";
import { makeDeviceKeys, makeState } from "./testing/fixtures";

const KEY = Buffer.alloc(32, 9).toString("base64url");

function collect() {
  const frames: SupervisorFrame[] = [];
  const skips: FrameSkip[] = [];
  const d = new SupervisorFrameDecoder((f) => frames.push(f), (w) => skips.push(w));
  return { d, frames, skips };
}

test("śmieci i nieznane ramki są pomijane; dobre ramki przechodzą, także pocięte na kawałki", async () => {
  const { d, frames, skips } = collect();
  d.push("ping\n{not json}\n[1]\n{\"t\":\"other\",\"v\":1}\n\n");
  d.push(`{"t":"remote.hello","v":1,"supKey":"${KEY.slice(0, 10)}`);
  d.push(`${KEY.slice(10)}"}\n`);
  d.push('{"t":"remote.hello","v":1,"supKey":"short"}\n');
  d.push('{"t":"remote.deny","v":1,"pendingId":"pend_0011223344556677"}\n');
  d.push('{"t":"remote.state","v":1,"n":2,"state":null}\n');
  assert.deepEqual(skips, ["json", "json", "bad-shape", "unknown-t", "bad-shape"]);
  assert.equal(frames.length, 3);
  assert.equal(frames[0].t, "remote.hello");
  assert.deepEqual((frames[0] as any).supKey, Buffer.alloc(32, 9));
  assert.deepEqual(frames[1], { t: "remote.deny", pendingId: "pend_0011223344556677" });
  assert.deepEqual(frames[2], { t: "remote.state", n: 2, state: null, bad: false });
});

test("linia > 256 KB odrzucona w całości; następna linia działa", () => {
  const { d, frames, skips } = collect();
  const big = '{"t":"remote.hello","v":1,"supKey":"' + "A".repeat(FRAME_LINE_MAX) + '"}';
  for (let i = 0; i < big.length; i += 50_000) d.push(big.slice(i, i + 50_000));
  d.push(`\n{"t":"remote.hello","v":1,"supKey":"${KEY}"}\n`);
  assert.deepEqual(skips, ["too-long"]);
  assert.equal(frames.length, 1);
});

test("remote.state z złym stanem → bad:true (furtka bad-state), nie pominięty", async () => {
  const { d, frames } = collect();
  const mac = await makeDeviceKeys();
  const good = makeState({ origin: "http://localhost:47961", macEcdh: mac.ecdhPub });
  d.push(JSON.stringify({ t: "remote.state", v: 1, n: 1, state: good }) + "\n");
  d.push(JSON.stringify({ t: "remote.state", v: 1, n: 2, state: { ...good, origin: "http://evil.example" } }) + "\n");
  assert.equal((frames[0] as any).bad, false);
  assert.ok((frames[0] as any).state);
  assert.deepEqual(frames[1], { t: "remote.state", n: 2, state: null, bad: true });
});

test("SupervisorLink: hello raz, druga pomijana; state i deny przed hello pomijane", () => {
  const calls: string[] = [];
  const ignored: string[] = [];
  const link = new SupervisorLink({ hello: (k) => calls.push(`hello:${k[0]}`), state: (n) => calls.push(`state:${n}`), deny: (p) => calls.push(`deny:${p}`) },
    (w) => ignored.push(w));
  link.accept({ t: "remote.state", n: 1, state: null, bad: false });
  link.accept({ t: "remote.deny", pendingId: "pend_0011223344556677" });
  link.accept({ t: "remote.hello", supKey: Buffer.alloc(32, 1) });
  link.accept({ t: "remote.hello", supKey: Buffer.alloc(32, 2) });
  link.accept({ t: "remote.state", n: 2, state: null, bad: false });
  link.accept({ t: "remote.deny", pendingId: "pend_0011223344556677" });
  assert.deepEqual(calls, ["hello:1", "state:2", "deny:pend_0011223344556677"]);
  assert.deepEqual(ignored, ["before-hello", "before-hello", "hello-again"]);
});
