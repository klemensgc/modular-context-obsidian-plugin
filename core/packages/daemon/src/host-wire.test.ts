/** Krok 9: dekoder NDJSON, walidatory ramek i sanityzacja faktów hosta. */
import test from "node:test";
import assert from "node:assert/strict";
import { SESSION_GLYPHS } from "@mc/shared";
import {
  NdjsonDecoder, encodeFrame, parseDaemonFrame, parseHostFrame, sanitizeFact, sanitizeFacts, sanitizeGlyphSvg, termIdPattern, MAX_FACTS,
  HOST_OSA_LIMITS, HOST_RPC_TIMEOUT_MS, osaArgsProblem, sanitizeCaps,
} from "./host-wire";
import { OSA_TIMEOUT_MS, osaArgs, SCRIPTS } from "./terminal-app";
import { packOsaArgs } from "./host-osa";

function decoder(max?: number) {
  const lines: string[] = [];
  let overflow = 0;
  const d = new NdjsonDecoder((l) => lines.push(l), () => overflow++, max);
  return { d, lines, overflow: () => overflow };
}

test("NdjsonDecoder: ramka w kawałkach, kilka ramek w jednym kawałku, UTF-8 przecięte w środku znaku", () => {
  const { d, lines } = decoder();
  const a = encodeFrame({ t: "facts", seq: 1, terminals: [] });
  d.push(Buffer.from(a.slice(0, 5)));
  d.push(Buffer.from(a.slice(5)));
  const two = Buffer.from(encodeFrame({ t: "result", reqId: "1", ok: true, value: "żółć" }) + encodeFrame({ t: "result", reqId: "2", ok: true, value: 1 }));
  const cut = two.indexOf(Buffer.from("ż")) + 1;
  d.push(two.subarray(0, cut));
  d.push(two.subarray(cut));
  assert.equal(lines.length, 3);
  assert.equal(JSON.parse(lines[1]).value, "żółć");
  assert.equal(JSON.parse(lines[2]).reqId, "2");
});

test("NdjsonDecoder: linia ponad limit → overflow (także bez znaku nowej linii), potem cisza", () => {
  const { d, lines, overflow } = decoder(64);
  d.push(Buffer.from("x".repeat(40)));
  d.push(Buffer.from("y".repeat(40)));
  assert.equal(overflow(), 1);
  d.push(Buffer.from('{"t":"facts"}\n'));
  assert.deepEqual(lines, []);
  const big = decoder();
  big.d.push(Buffer.from("z".repeat(1024 * 1024 + 1) + "\n"));
  assert.equal(big.overflow(), 1);
});

test("parseHostFrame / parseDaemonFrame: zły JSON i nieznane t → null", () => {
  assert.equal(parseHostFrame("{nie json"), null);
  assert.equal(parseHostFrame('{"t":"nope"}'), null);
  assert.equal(parseHostFrame('{"t":"facts","seq":"1","terminals":[]}'), null);
  assert.equal(parseHostFrame('[1,2]'), null);
  assert.ok(parseHostFrame('{"t":"hello","protocol":1}'));
  assert.equal(parseDaemonFrame('{"t":"cmd","reqId":"1","op":"rm -rf","args":{}}'), null);
  assert.ok(parseDaemonFrame('{"t":"cmd","reqId":"1","op":"focus","args":{"termId":"x"}}'));
  assert.ok(parseDaemonFrame('{"t":"welcome","protocol":1,"daemonInstanceId":"a","httpPort":1}'));
  assert.equal(parseDaemonFrame('{"t":"welcome","protocol":1}'), null);
});

const RE = termIdPattern("obsidian", "abc12345");
function fact(over: Record<string, unknown> = {}) {
  return {
    termId: "obsidian:abc12345:1:2", view: { index: 0, count: 1 }, slot: { termNo: 2, index: 1, count: 1 },
    ptyPid: 4242, stdinWritable: true, cwd: "/v", name: "zsh", nameLocked: false, skill: null,
    glyphSvg: '<svg viewBox="0 0 24 24" stroke-linejoin="round"><path d="M1 1"/></svg>', active: true,
    lastStdoutAt: 5, lastLine: "ok", tracker: { status: "waiting", reason: null, lastActivityAt: 1, stateChangedAt: 2 },
    boundSessionId: null, inputRev: 3, editorEmpty: true, sending: false, provider: "claude", ...over,
  };
}

test("sanitizeFact: zły prefiks odpada, glyphSvg ze skryptem → \"\", wherePrefix usunięty, długości przycięte", () => {
  assert.equal(sanitizeFact(fact({ termId: "obsidian:other:1:2" }), RE), null);
  assert.equal(sanitizeFact(fact({ termId: "app:abc12345:x" }), RE), null);
  assert.equal(sanitizeFact(fact({ ptyPid: "1" }), RE), null);
  assert.equal(sanitizeFact(fact({ tracker: { status: "evil" } }), RE), null);
  const ok = sanitizeFact(fact({ wherePrefix: "Fałszywy", name: "n".repeat(500), lastLine: "l".repeat(900), cwd: "c".repeat(5000) }), RE)!;
  assert.ok(ok);
  assert.equal("wherePrefix" in ok, false);
  assert.equal(ok.name.length, 200);
  assert.equal(ok.lastLine.length, 500);
  assert.equal(ok.cwd!.length, 4096);
  assert.match(ok.glyphSvg, /^<svg/, "zwykły SVG (stroke-linejoin) przechodzi");
  for (const evil of ['<svg><script>alert(1)</script></svg>', '<svg onload="x()"></svg>', '<svg><a href="javascript:x"/></svg>', '<img src=x onerror=1>']) {
    assert.equal(sanitizeFact(fact({ glyphSvg: evil }), RE)!.glyphSvg, "", evil);
  }
});

test("regresja review: glyphSvg z białej listy — obejścia czarnej listy odpadają, glify pluginu i Lucide przechodzą", () => {
  for (const evil of [
    '<svg><iframe srcdoc="&lt;script&gt;alert(1)&lt;/script&gt;"></iframe></svg>',
    '<svg><a href="jav&#x61;script:alert(1)"><path d="M1 1"/></a></svg>',
    '<svg><foreignObject><div></div></foreignObject></svg>',
    '<svg><style>*{}</style></svg>',
    '<svg><path d="M1 1" style="x"/></svg>',
    '<svg><use href="#x"/></svg>',
    '<svg><path d="M1&#x20;1"/></svg>',
    '<svg xmlns="http://evil/"><path d="M1 1"/></svg>',
    '<svg><path d=\'M1 1\'/></svg>',
    '<svg>tekst</svg>',
    '<svg><!-- x --></svg>',
    '<svg><path d="M1 1"></svg>',
    '<svg><path d="M1 1"/></svg><img src=x>',
    '<svg><set attributeName="onload" to="alert(1)"/></svg>',
  ]) assert.equal(sanitizeGlyphSvg(evil), "", evil);
  for (const g of SESSION_GLYPHS) assert.equal(sanitizeGlyphSvg(g.svg), g.svg, g.id);
  const lucide = '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" class="svg-icon lucide-sparkles"><path d="M9.937 15.5A2 2 0 0 0 8.5 14.063l-6.135-1.582a.5.5 0 0 1 0-.962L8.5 9.936"></path><circle cx="12" cy="12" r="3"></circle><polyline points="1,2 3,4"></polyline></svg>';
  assert.equal(sanitizeGlyphSvg(lucide), lucide);
});

test("sanitizeFacts: zły fakt odpada pojedynczo, duplikat termId odpada, maks. 256", () => {
  const list = [fact(), fact({ termId: "bad" }), fact(), fact({ termId: "obsidian:abc12345:1:3" })];
  assert.deepEqual(sanitizeFacts(list, RE).map((f) => f.termId), ["obsidian:abc12345:1:2", "obsidian:abc12345:1:3"]);
  const many = Array.from({ length: 300 }, (_, i) => fact({ termId: `obsidian:abc12345:1:${i}` }));
  assert.equal(sanitizeFacts(many, RE).length, MAX_FACTS);
  const app = termIdPattern("app", "abc12345");
  assert.ok(app.test("app:abc12345:term-7"));
  assert.ok(!app.test("app:abc12345:a:b"));
});

// ── WP1-C9: host moduleONE i polecenie `osa` (spec D5 v2 §9.2, K0-04a) ──────────────────────────

test("osaArgsProblem: limity ramki osa — 64 elementy, 64 KB (bajty UTF-8), timeoutMs 1…10 000", () => {
  assert.deepEqual(HOST_OSA_LIMITS, { maxArgs: 64, maxBytes: 65536, maxTimeoutMs: 10_000 });
  assert.equal(HOST_RPC_TIMEOUT_MS.osa, 6000, "najdłuższy OSA_TIMEOUT_MS (5 s) + margines");
  assert.ok(Math.max(...Object.values(OSA_TIMEOUT_MS)) + 1000 <= HOST_RPC_TIMEOUT_MS.osa);
  // Elementy: 31 par „-e <linia>” + „--” + 1 dana = dokładnie 64.
  const at64 = [...Array.from({ length: 31 }, () => ["-e", "x"]).flat(), "--", "d"];
  assert.equal(at64.length, 64);
  assert.equal(osaArgsProblem(at64, 1000), null);
  assert.equal(osaArgsProblem([...at64, "e"], 1000), "count");
  // Bajty, nie znaki: „ż” = 2 B. 2 + 2·32767 = 65 536 B mieści się, o jeden znak więcej już nie.
  assert.equal(osaArgsProblem(["-e", "ż".repeat(32767)], 1000), null);
  assert.equal(osaArgsProblem(["-e", "ż".repeat(32768)], 1000), "bytes");
  assert.equal(osaArgsProblem(["-e", "x", "--", "a".repeat(65536 - 5)], 1000), null);
  assert.equal(osaArgsProblem(["-e", "x", "--", "a".repeat(65536 - 4)], 1000), "bytes");
  assert.equal(osaArgsProblem(["-e", "x"], 10_000), null);
  assert.equal(osaArgsProblem(["-e", "x"], 1), null);
  for (const t of [10_001, 0, -1, 1.5, Number.NaN, Number.POSITIVE_INFINITY, "3000", null, undefined]) {
    assert.equal(osaArgsProblem(["-e", "x"], t), "timeout", String(t));
  }
});

test("osaArgsProblem: tylko kształt osaArgs (pary -e, potem -- i dane) — bez pliku skryptu, -l i NUL", () => {
  // Wszystkie skrypty demona po spakowaniu runnera hosta (jeden `-e`) mieszczą się w limitach.
  for (const [name, script] of Object.entries(SCRIPTS)) {
    assert.equal(osaArgsProblem(packOsaArgs(osaArgs(script, ["/dev/ttys004", "tekst", "ekran", ""])), 5000), null, name);
    assert.equal(osaArgsProblem(packOsaArgs(osaArgs(script)), 5000), null, `${name} bez argv`);
  }
  // Bez pakowania: para `-e` na linię — `send` (33 linie + `--` + 4 dane = 71) przekracza 64 elementy.
  assert.equal(osaArgs(SCRIPTS.send, ["a", "b", "c", ""]).length, 71);
  assert.equal(osaArgsProblem(osaArgs(SCRIPTS.send, ["a", "b", "c", ""]), 5000), "count");
  assert.equal(osaArgsProblem(osaArgs(SCRIPTS.read, ["/dev/ttys004"]), 3000), null, "56 elementów");
  assert.equal(osaArgsProblem(["-e", "x", "--"], 1000), null, "same -- bez danych (nieszkodliwe)");
  assert.equal(osaArgsProblem(["-e", "x", "--", "-e", "--"], 1000), null, "po -- wszystko jest danymi");
  for (const bad of [
    [], ["-e"], ["x"], ["--", "a"], ["/tmp/skrypt.scpt"], ["-l", "JavaScript", "-e", "x"], ["-e", "x", "-e"], ["-e", "x", "y"],
    ["-e", "x", "-s", "o"], ["-e", 1], ["-e", "a\u0000b"], ["-e", "x", "--", "a\u0000"],
  ] as unknown[][]) assert.equal(osaArgsProblem(bad, 1000), "shape", JSON.stringify(bad));
  for (const bad of ["-e x", null, undefined, { 0: "-e", 1: "x" }]) assert.equal(osaArgsProblem(bad, 1000), "shape", String(bad));
});

test("parseDaemonFrame: cmd osa w limitach przechodzi, poza limitami albo bez argv → null", () => {
  const frame = (args: unknown) => JSON.stringify({ t: "cmd", reqId: "7", op: "osa", args });
  const argv = osaArgs(SCRIPTS.probe);
  assert.deepEqual(parseDaemonFrame(frame({ argv, timeoutMs: 3000 })), { t: "cmd", reqId: "7", op: "osa", args: { argv, timeoutMs: 3000 } });
  assert.equal(parseDaemonFrame(frame({ argv, timeoutMs: 10_001 })), null);
  assert.equal(parseDaemonFrame(frame({ argv: [...argv, "--", ...Array.from({ length: 64 }, () => "d")], timeoutMs: 3000 })), null);
  assert.equal(parseDaemonFrame(frame({ argv: ["-e", "ż".repeat(32768)], timeoutMs: 3000 })), null);
  assert.equal(parseDaemonFrame(frame({ timeoutMs: 3000 })), null);
  assert.equal(parseDaemonFrame(frame({ argv: ["/tmp/x.scpt"], timeoutMs: 3000 })), null);
  // Stary kształt z K0-04a (script na wierzchu ramki) nie jest ramką protokołu.
  assert.equal(parseDaemonFrame(JSON.stringify({ t: "cmd", reqId: "7", op: "osa", script: "return 1", timeoutMs: 3000 })), null);
});

test("hello moduleone: rodzaj hosta bez terminali — wzorzec termId nie pasuje do niczego, fakty odpadają", () => {
  assert.ok(parseHostFrame(JSON.stringify({ t: "hello", protocol: 1, app: "moduleone", hostId: "moduleone-abc12345", pid: 2, vaultPath: null, instanceId: "abc12345", token: "x" })));
  const re = termIdPattern("moduleone", "abc12345");
  for (const id of ["moduleone:abc12345:1", "moduleone:abc12345:1:2", "app:abc12345:x", "obsidian:abc12345:1:2", ""]) assert.equal(re.test(id), false, id);
  assert.deepEqual(sanitizeFacts([fact(), fact({ termId: "moduleone:abc12345:1" }), fact({ termId: "app:abc12345:x" })], re), []);
  assert.deepEqual(sanitizeFacts([], re), [], "pusta lista = sygnał życia");
});

// ── Runda nocna (WP-NOC K.6, K0-67) ──

test("sanitizeCaps: tablica → znane wartości bez powtórzeń; inny typ → undefined; limity RPC spawn 5 s, keys 1 s", () => {
  assert.deepEqual(sanitizeCaps(["keys", "spawn", "keys", "x", null, 1]), ["keys", "spawn"]);
  assert.deepEqual(sanitizeCaps([]), []);
  for (const v of [undefined, null, "spawn", { spawn: true }]) assert.equal(sanitizeCaps(v), undefined);
  assert.equal(HOST_RPC_TIMEOUT_MS.spawn, 5000);
  assert.equal(HOST_RPC_TIMEOUT_MS.keys, 1000);
});

test("sanitizeFact: projectId tylko p_/g_ + 8 hex; parseDaemonFrame przyjmuje spawn i keys", () => {
  assert.equal(sanitizeFact(fact({ projectId: "p_0123abcd" }), RE)?.projectId, "p_0123abcd");
  assert.equal(sanitizeFact(fact({ projectId: "g_0123abcd" }), RE)?.projectId, "g_0123abcd");
  for (const bad of ["x_0123abcd", "p_0123ABCD", "p_0123abc", 5, null]) assert.equal("projectId" in sanitizeFact(fact({ projectId: bad }), RE)!, false, String(bad));
  assert.equal(parseDaemonFrame(JSON.stringify({ t: "cmd", reqId: "1", op: "spawn", args: { spawnId: "s_1" } }))?.t, "cmd");
  assert.equal(parseDaemonFrame(JSON.stringify({ t: "cmd", reqId: "1", op: "keys", args: { termId: "x", key: "esc" } }))?.t, "cmd");
});
