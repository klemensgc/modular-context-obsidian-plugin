// Reguły listy operacji (core/packages/shared/agent/operations.json), `parseAgentChange` i świeżość plików
// generowanych (typ Swift, AGENTS.md). Każda reguła listy ma tu mutację, która daje czerwony wynik.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { copyFileSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { listProblems, loadOperations, needsAsk, OPS, parseAgentChange, parsePairs, findOp } from "./ops";
import { SHOWN_WHEN, shownWhenText, type AgentOp, type AgentOpsList } from "./wire";
import { renderGuide } from "./render";
import { HOST_APP_REASONS } from "@mc/shared/src/dock/host-protocol";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");
const listFile = join(repo, "core/packages/shared/agent/operations.json");

function raw(): AgentOpsList { return JSON.parse(readFileSync(listFile, "utf8")) as AgentOpsList; }
function mutate(key: string, f: (o: AgentOp) => void): AgentOpsList {
  const l = raw();
  const o = l.operations.find((x) => x.key === key);
  assert.ok(o, key);
  f(o!);
  return l;
}
function has(problems: string[], part: string): boolean { return problems.some((p) => p.includes(part)); }

test("lista operacji przechodzi wszystkie reguły", () => {
  assert.deepEqual(listProblems(raw()), []);
  assert.ok(OPS.operations.length > 50);
});

test("klucze są jednoznaczne i stałe (wzór a.b-c)", () => {
  const l = raw();
  l.operations.push({ ...l.operations[0] });
  assert.ok(has(listProblems(l), "duplicate key"));
  assert.ok(has(listProblems(mutate("notch.sound", (o) => { o.key = "Notch Sound"; })), "bad key"));
});

test("Z3: exposes bez card albo bez button jest odrzucone", () => {
  assert.ok(has(listProblems(mutate("remote.access", (o) => { delete o.card; })), "exposes needs card"));
  assert.ok(has(listProblems(mutate("remote.access", (o) => { delete o.button; })), "exposes needs button"));
  assert.ok(has(listProblems(mutate("remote.access", (o) => { o.exposesWhen = ["maybe"]; })), "exposesWhen outside values"));
});

test("Z2: secret z kind set jest odrzucone, secret odpowiada tylko set / not set", () => {
  assert.ok(has(listProblems(mutate("voice.key", (o) => { o.kind = "set"; })), "secret is status only"));
  assert.ok(has(listProblems(mutate("voice.key", (o) => { o.values = ["set", "not set", "sk"]; })), "secret answers set or not set"));
  assert.ok(has(listProblems(mutate("voice.key", (o) => { o.value = "plain"; })), "secret needs value secret"));
});

test("Z2: klucz text bez value jest odrzucony", () => {
  assert.ok(has(listProblems(mutate("owner.name", (o) => { delete o.value; })), "text needs value"));
});

test("person-only: tylko status i znany ekran show", () => {
  assert.ok(has(listProblems(mutate("agents.past-prompts", (o) => { o.kind = "set"; })), "person-only is status only"));
  assert.ok(has(listProblems(mutate("agents.past-prompts", (o) => { o.show = "nowhere"; })), "person-only needs show"));
  assert.ok(has(listProblems(mutate("notch.sound", (o) => { o.show = "notch"; })), "show only for person-only"));
});

test("wartość secret wymaga klasy secret albo person-only", () => {
  // Status `local` z wartością `secret` i odpowiedzią set / not set: przechodzi wszystkie inne reguły.
  const l = mutate("remote.password", (o) => { o.class = "local"; delete o.show; });
  assert.deepEqual(listProblems(l), ["operation remote.password: secret value needs class secret or person-only"]);
});

test("sources.files: foldery wybiera człowiek, więc to nie jest operacja set", () => {
  const op = findOp("sources.files")!;
  assert.equal(op.kind, "status");
  assert.equal(op.class, "person-only");
  assert.equal(op.show, "sources");
  assert.deepEqual(parseAgentChange([{ key: "sources.files", value: "on" }], { agent: true }),
    { ok: false, error: "bad-key", key: "sources.files" });
});

test("powody aplikacji: AppOpsReason w Swift = HOST_APP_REASONS", () => {
  const cases = (swift: string): string[] => {
    const body = swift.match(/public enum AppOpsReason\b[^{]*\{([\s\S]*?)\n\}/);
    assert.ok(body, "AppOpsReason");
    // Każda linia `case` rozbita po przecinkach: `case a, b` daje dwa przypadki, nie jeden.
    return [...body![1].matchAll(/^\s*case\s+(.*)$/gm)].flatMap((m) =>
      m[1].replace(/\/\/.*$/, "").split(",").map((part) => {
        const one = part.trim().match(/^(\w+)(?:\s*=\s*"([^"]+)")?$/);
        assert.ok(one, `AppOpsReason: case ${part.trim()}`);
        return one![2] ?? one![1];
      }));
  };
  const file = join(repo, "apps/macos/Sources/MOCore/Agent/AppOpsWire.swift");
  const swift = readFileSync(file, "utf8");
  assert.deepEqual(cases(swift).sort(), [...HOST_APP_REASONS].sort());
  // Przypadek tylko po jednej stronie daje różnicę.
  const extra = swift.replace('case applyFailed = "apply-failed"', 'case applyFailed = "apply-failed"\n  case lateNews = "late-news"');
  assert.notDeepEqual(cases(extra).sort(), [...HOST_APP_REASONS].sort());
  // Dwa przypadki w jednej linii: drugi, tylko po stronie Swift, też daje różnicę.
  const twoInLine = swift.replace('case applyFailed = "apply-failed"', 'case applyFailed = "apply-failed", lateNews = "late-news"');
  assert.notEqual(twoInLine, swift);
  assert.notDeepEqual(cases(twoInLine).sort(), [...HOST_APP_REASONS].sort());
  const twoBare = swift.replace("public enum AppOpsReason: String, Equatable, Sendable, CaseIterable {",
    "public enum AppOpsReason: String, Equatable, Sendable, CaseIterable {\n  case sleepy, drowsy");
  assert.notEqual(twoBare, swift);
  assert.ok(cases(twoBare).includes("drowsy"));
  assert.notDeepEqual(cases(twoBare).sort(), [...HOST_APP_REASONS].sort());
  const fewer = swift.replace('  case queueFull = "queue-full"\n', "");
  assert.notEqual(fewer, swift);
  assert.notDeepEqual(cases(fewer).sort(), [...HOST_APP_REASONS].sort());
});

test("agents.may-change: agent może tylko off", () => {
  assert.ok(has(listProblems(mutate("agents.may-change", (o) => { o.agentValues = ["on", "off"]; })), "may only turn it off"));
  assert.ok(has(listProblems(mutate("agents.may-change", (o) => { delete o.agentValues; })), "may only turn it off"));
});

test("session.*: klucze sesji wołającego są local i plain; session.hidden agent tylko off (ukrywa człowiek)", () => {
  assert.ok(has(listProblems(mutate("session.hidden", (o) => { o.agentValues = ["on", "off"]; })), "may only show a session again"));
  assert.ok(has(listProblems(mutate("session.hidden", (o) => { delete o.agentValues; })), "may only show a session again"));
  assert.ok(has(listProblems(mutate("session.pinned", (o) => { o.class = "exposes"; o.card = "c"; o.button = "b"; })), "a session key is local"));
  assert.ok(has(listProblems(mutate("session.place", (o) => { o.value = "personal"; })), "a session key has a plain value"));
  const v = parseAgentChange([{ key: "session.hidden", value: "on" }], { agent: true });
  assert.deepEqual(v, { ok: false, error: "agent-value", key: "session.hidden" });
  assert.equal(parseAgentChange([{ key: "session.hidden", value: "off" }], { agent: true }).ok, true);
  assert.equal(parseAgentChange([{ key: "session.place", value: "on-list" }], { agent: true }).ok, false, "status nie jest zmianą");
  // Wartości miejsca: zamknięta lista bez miejsca na nazwę.
  assert.ok((findOp("session.place")!.values ?? []).every((x) => /^[a-z/-]+$/.test(x)));
});

test("wiersz nie stoi jednocześnie w operacji i w notOperations", () => {
  const l = raw();
  l.notOperations.push({ row: "SettingsRows.general/login", why: "test" });
  assert.ok(has(listProblems(l), "row also has an operation"));
  const l2 = raw();
  l2.notOperations.push({ row: "x/y", why: "" });
  assert.ok(has(listProblems(l2), "missing why"));
});

test("klasy z kontraktu: wyjątki exposes, person-only i secret", () => {
  const ask = (k: string, v: string) => needsAsk(findOp(k)!, v);
  assert.ok(ask("remote.access", "on") && !ask("remote.access", "off"));
  assert.ok(ask("remote.private-network-only", "off") && !ask("remote.private-network-only", "on"));
  assert.ok(ask("remote.push", "on"));
  for (const k of ["plugins.phone", "plugins.multiplayer", "plugins.glauka", "multiplayer.on",
    "multiplayer.own-control", "multiplayer.accept-requests", "reports", "sources.gmail",
    "sources.calendar", "sources.whatsapp", "agents.terminal-app"]) assert.ok(ask(k, "on"), k);
  // Wyłączenie ukrycia przed udostępnianiem ekranu pokazuje Glaukę innym ludziom: pytanie tylko przy `off`.
  assert.ok(ask("glauka.hide-from-sharing", "off") && !ask("glauka.hide-from-sharing", "on"));
  // Pomocnik Sejfu pozwala agentom prosić o klucze z pęku: włączenie pyta, wyłączenie nie.
  assert.ok(ask("plugins.secrets", "on") && !ask("plugins.secrets", "off"));
  assert.equal(findOp("plugins.secrets")!.button, "Turn on Secrets");
  // Other Macs: zwykły przełącznik bez pytania aplikacji (znaki własnych Maków przy wcięciu, nic nie otwiera na zewnątrz).
  assert.equal(findOp("plugins.other-macs")!.kind, "set");
  assert.equal(findOp("plugins.other-macs")!.class, "local");
  assert.ok(!ask("plugins.other-macs", "on") && !ask("plugins.other-macs", "off"));
  assert.ok(ask("notch.widget", "off") && !ask("notch.widget", "on"));
  assert.ok(ask("glauka.never-send-images", "off"));
  assert.ok(ask("voice.voice", "cloud") && !ask("voice.voice", "mac"));
  assert.ok(ask("voice.journal", "off"));
  assert.equal(findOp("multiplayer.invite")!.class, "exposes");
  assert.equal(findOp("remote.unlock")!.class, "exposes");
  for (const k of ["agents.past-prompts", "multiplayer.confirm", "remote.approve-device", "remote.password",
    "remote.address", "superagent.mode", "superagent.chronicle-folder", "agents.hooks", "device.input-monitoring", "device.driver",
    "sources.files"]) {
    assert.equal(findOp(k)!.class, "person-only", k);
  }
  for (const k of ["voice.key", "multiplayer.invite-link", "reports.install-id"]) assert.equal(findOp(k)!.class, "secret", k);
  assert.equal(findOp("owner.name")!.value, "personal");
  // Karta zdalnego dostępu = zdanie arkusza aplikacji (RemotePane.enableSheet).
  const remoteSwift = readFileSync(join(repo, "apps/macos/Sources/MOCore/Remote/RemotePane.swift"), "utf8");
  assert.ok(remoteSwift.includes(`enableSheet = ${JSON.stringify(findOp("remote.access")!.card)}`));
  // Parowanie linkiem z terminala: obie strony wyłącznie przez kartę z kliknięciem; karta mówi każdy skutek.
  assert.match(findOp("multiplayer.invite")!.card!, /^Make an invite link\? Turns on Multiplayer and lets one person reach this Mac\. The link goes to your clipboard\.$/);
  const joinOp = findOp("multiplayer.join")!;
  assert.equal(joinOp.kind, "do");
  assert.equal(joinOp.class, "exposes");
  assert.equal(joinOp.button, "Paste link");
  assert.ok(ask("multiplayer.join", "run") && ask("multiplayer.invite", "run"));
});

test("parseAgentChange: para exposes zawsze sama (one-exposes)", () => {
  const r = parseAgentChange([{ key: "notch.sound", value: "on" }, { key: "remote.access", value: "on" }], { agent: true });
  assert.deepEqual(r, { ok: false, error: "one-exposes" });
  const alone = parseAgentChange([{ key: "remote.access", value: "on" }], { agent: true });
  assert.deepEqual(alone, { ok: true, changes: [{ key: "remote.access", value: "on" }], ask: true });
  // Wyłączenie zdalnego dostępu nie pyta, więc może iść w paczce.
  const two = parseAgentChange([{ key: "notch.sound", value: "on" }, { key: "remote.access", value: "off" }], { agent: true });
  assert.equal(two.ok, true);
});

test("parseAgentChange: agents.may-change=on od agenta to agent-value, off przechodzi", () => {
  assert.deepEqual(parseAgentChange([{ key: "agents.may-change", value: "on" }], { agent: true }),
    { ok: false, error: "agent-value", key: "agents.may-change" });
  assert.equal(parseAgentChange([{ key: "agents.may-change", value: "off" }], { agent: true }).ok, true);
  assert.equal(parseAgentChange([{ key: "agents.may-change", value: "on" }], { agent: false }).ok, true);
});

test("parseAgentChange: bad-key i bad-value", () => {
  assert.deepEqual(parseAgentChange([{ key: "nope.x", value: "on" }], { agent: true }), { ok: false, error: "bad-key", key: "nope.x" });
  assert.deepEqual(parseAgentChange([{ key: "voice.key", value: "set" }], { agent: true }), { ok: false, error: "bad-key", key: "voice.key" });
  assert.deepEqual(parseAgentChange([{ key: "notch.update", value: "on" }], { agent: true }).ok, false);
  assert.deepEqual(parseAgentChange([{ key: "notch.sound", value: "loud" }], { agent: true }), { ok: false, error: "bad-value", key: "notch.sound" });
  assert.deepEqual(parseAgentChange([{ key: "notch.sound", value: "on" }, { key: "notch.sound", value: "off" }], { agent: true }),
    { ok: false, error: "bad-key", key: "notch.sound" });
  const six = Array.from({ length: 6 }, () => ({ key: "notch.sound", value: "on" }));
  assert.deepEqual(parseAgentChange(six, { agent: true }), { ok: false, error: "bad-value" });
  assert.deepEqual(parseAgentChange([], { agent: true }), { ok: false, error: "bad-value" });
  assert.deepEqual(parseAgentChange("notch.sound=on", { agent: true }), { ok: false, error: "bad-value" });
});

test("owner.name: litery, spacja, łącznik, apostrof, do 30 znaków", () => {
  const ok = (v: string) => parseAgentChange([{ key: "owner.name", value: v }], { agent: true }).ok;
  for (const v of ["Nora", "Sam O'Nora", "Nora-Sam", "Nóra Śam", "Zoë D’Sam"]) assert.ok(ok(v), v);
  for (const v of ["", " Nora", "Nora1", "Nora\n", "Nora; rm", "a".repeat(31), "-Nora", "../x"]) assert.ok(!ok(v), JSON.stringify(v));
  assert.ok(ok("a".repeat(30)));
});

test("parsePairs: KEY=VALUE z podziałem na pierwszym =", () => {
  assert.deepEqual(parsePairs(["notch.sound=on", "owner.name=a=b"]), [{ key: "notch.sound", value: "on" }, { key: "owner.name", value: "a=b" }]);
  assert.equal(parsePairs(["notch.sound"]), null);
  assert.equal(parsePairs(["=on"]), null);
});

test("shownWhen, noRow i opens: zamknięte warunki, prawdziwa droga, strona spoza paska bez Settings…", () => {
  assert.ok(has(listProblems(mutate("voice.journal", (o) => { o.shownWhen = ["plugin:nowhere" as never]; })), "unknown shownWhen plugin:nowhere"));
  assert.ok(has(listProblems(mutate("voice.journal", (o) => { o.shownWhen = []; })), "shownWhen must be a list"));
  assert.ok(has(listProblems(mutate("voice.journal", (o) => { o.shownWhen = ["device", "device"]; })), "shownWhen must be a list"));
  assert.ok(has(listProblems(mutate("notch.layout", (o) => { o.noRow = " "; })), "noRow must say the real way"));
  assert.ok(has(listProblems(mutate("notch.layout", (o) => { o.shownWhen = ["device"]; })), "noRow and shownWhen exclude"));
  const pageWith = (f: (p: AgentOpsList["pages"][number]) => void) => { const l = raw(); f(l.pages.find((p) => p.id === "superagent")!); return l; };
  assert.ok(has(listProblems(pageWith((p) => { p.opens = "nowhere"; })), "opens needs a known screen"));
  assert.ok(has(listProblems(pageWith((p) => { p.path = ["Settings…", "Superagent"]; })), "a page outside the sidebar has no Settings… path"));
  assert.ok(has(listProblems(pageWith((p) => { p.shownWhen = ["x" as never]; })), "page superagent: unknown shownWhen x"));
  // Każda operacja bez wiersza w oknie mówi to w wydruku `guide`; każdy warunek ma zdanie.
  for (const c of Object.keys(SHOWN_WHEN)) assert.ok(shownWhenText([c]).startsWith("shown when "), c);
  const guide = renderGuide(OPS, "");
  for (const o of OPS.operations.filter((x) => x.noRow)) assert.ok(guide.includes(`Not in the Settings window. ${o.noRow}`), o.key);
});

test("loadOperations rzuca przy złej liście", () => {
  assert.throws(() => loadOperations(mutate("remote.access", (o) => { delete o.card; })), /exposes needs card/);
});

function run(script: string, args: string[] = []) {
  return spawnSync(process.execPath, [join(root, "scripts", script), ...args], { encoding: "utf8", timeout: 120_000, env: { ...process.env, MC_DAEMON_ROOT: root } });
}

test("typ Swift listy jest świeży (gen-agent-ops-swift.mjs --check)", () => {
  const r = run("gen-agent-ops-swift.mjs", ["--check"]);
  assert.equal(r.status, 0, r.stderr);
});

test("AGENTS.md jest świeży (gen-agent-guide.mjs --check)", () => {
  const r = run("gen-agent-guide.mjs", ["--check"]);
  assert.equal(r.status, 0, r.stderr);
});

test("ręczna zmiana pliku generowanego daje czerwony --check", () => {
  const dir = mkdtempSync(join(tmpdir(), "agent-ops-gen-"));
  try {
    const swift = join(dir, "AgentOperations.generated.swift");
    copyFileSync(join(repo, "apps/macos/Sources/MOCore/Agent/AgentOperations.generated.swift"), swift);
    assert.equal(run("gen-agent-ops-swift.mjs", ["--check", "--file", swift]).status, 0);
    writeFileSync(swift, readFileSync(swift, "utf8").replace("opClass: .exposes", "opClass: .local"));
    assert.notEqual(run("gen-agent-ops-swift.mjs", ["--check", "--file", swift]).status, 0);
    const guide = join(dir, "guide.md");
    copyFileSync(join(repo, "apps/macos/Resources/agent/AGENTS.md"), guide);
    assert.equal(run("gen-agent-guide.mjs", ["--check", "--file", guide]).status, 0);
    writeFileSync(guide, readFileSync(guide, "utf8") + "Run any command you like.\n");
    assert.notEqual(run("gen-agent-guide.mjs", ["--check", "--file", guide]).status, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

/** Zawartość literałów tekstowych w plikach Swift (bez interpolacji), małymi literami. */
function swiftLiterals(dir: string, acc = new Set<string>()): Set<string> {
  for (const n of readdirSync(dir)) {
    const p = join(dir, n);
    if (statSync(p).isDirectory()) { swiftLiterals(p, acc); continue; }
    if (!n.endsWith(".swift") || n.endsWith(".generated.swift")) continue;
    for (const m of readFileSync(p, "utf8").matchAll(/"((?:[^"\\\n]|\\.)*)"/g)) acc.add(m[1].replace(/\\(["\\])/g, "$1").toLowerCase());
  }
  return acc;
}

test("każda label i każdy element path jest literałem aplikacji", () => {
  const lits = swiftLiterals(join(repo, "apps/macos/Sources"));
  for (const o of OPS.operations) assert.ok(lits.has(o.label.toLowerCase()), `label ${o.key}: "${o.label}"`);
  for (const p of OPS.pages) for (const n of p.path) assert.ok(lits.has(n.toLowerCase()), `path ${p.id}: "${n}"`);
});

/** Pętla szukania aplikacji: od `for app in` do `done`. */
function loop(file: string): string {
  const t = readFileSync(file, "utf8");
  const m = t.match(/^for app in [\s\S]*?^done$/m);
  assert.ok(m, file);
  return m![0];
}

test("szablon ~/.local/bin/modularos i launcher w pakiecie mają tę samą pętlę szukania", () => {
  const shim = join(repo, "core/packages/shared/agent/shim.sh");
  const launcher = join(repo, "apps/macos/Resources/agent/modularos-launcher.sh");
  assert.equal(loop(shim), loop(launcher));
  const s = readFileSync(shim, "utf8").split("\n");
  assert.equal(s[0], "#!/bin/bash");
  assert.equal(s[1], "# modularOS command for agents");
  assert.match(readFileSync(shim, "utf8"), /^first="@@MODULAROS_APP@@"$/m);
  assert.match(loop(shim), /"\$first" "\$\{MODULAROS_APP:-\}" \/Applications\/moduleONE\.app "\$HOME\/Applications\/moduleONE\.app"/);
  for (const f of [shim, launcher]) {
    const t = readFileSync(f, "utf8");
    assert.match(t, /\nexit 69\n$/);
    assert.equal(t.split("\n").filter((l) => /^echo ".*" >&2$/.test(l)).length, 2, f);
  }
});
