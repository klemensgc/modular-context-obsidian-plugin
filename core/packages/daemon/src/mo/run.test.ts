import test from "node:test";
import assert from "node:assert/strict";
import { PassThrough } from "node:stream";
import { patternsFor } from "./mask";
import { runChild } from "./run";

const V = "fake-run-value-\"'$`\\-ł";

function sink(): { stream: PassThrough; text: () => string } {
  const stream = new PassThrough();
  const parts: Buffer[] = [];
  stream.on("data", (c: Buffer) => parts.push(c));
  return { stream, text: () => Buffer.concat(parts).toString("utf8") };
}

const node = (code: string) => [process.execPath, "-e", code];

test("środowisko: dziecko dostaje wartość, wyjście zamaskowane na stdout i stderr", async () => {
  const out = sink(); const err = sink();
  const code = await runChild({ argv: node("process.stdout.write(process.env.T); process.stderr.write(process.env.T); process.exit(process.env.T === " + JSON.stringify(V) + " ? 7 : 1)"),
    env: { ...process.env, T: V }, stdinValue: null, patterns: patternsFor([{ name: "T", value: V }]), mask: true, out: out.stream, err: err.stream });
  assert.equal(code, 7);
  assert.equal(out.text(), "[secret:T]");
  assert.equal(err.text(), "[secret:T]");
});

test("stdin: wartość bez końcowej nowej linii", async () => {
  const out = sink();
  const code = await runChild({ argv: node("let d='';process.stdin.on('data',c=>d+=c).on('end',()=>process.exit(d===" + JSON.stringify(V) + "?0:3))"),
    env: process.env, stdinValue: V, patterns: [], mask: true, out: out.stream, err: sink().stream });
  assert.equal(code, 0);
});

test("dziecko zabite sygnałem → 128 + numer; brak polecenia → 127", async () => {
  const code = await runChild({ argv: node("process.kill(process.pid,'SIGTERM'); setTimeout(()=>{},1000)"), env: process.env, stdinValue: null, patterns: [], mask: true, out: sink().stream, err: sink().stream });
  assert.equal(code, 143);
  const err = sink();
  assert.equal(await runChild({ argv: ["/nonexistent/mo-sejf-cmd"], env: process.env, stdinValue: null, patterns: [], mask: true, out: sink().stream, err: err.stream }), 127);
  assert.match(err.text(), /command not found/);
});
