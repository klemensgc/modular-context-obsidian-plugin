/** hooks/plan.ts: czysta logika planu instalatora 1:1 z `hooks/install-dock-hooks.py` (D5 v2 P2).
 *  Przypadki przeniesione z `test-install-dock-hooks.py` w postaci czystych funkcji (bez dysku i bez Pythona):
 *  rozpoznawanie wpisów, cudze wpisy na miejscu, idempotencja, zła struktura, „odinstalowanie przywraca kształt
 *  sprzed instalacji”, migracja S0 z rekordem stanu i bez. Do tego `summarizePlan` (files[].changes, §2.5)
 *  i `planExpect` (§2.7, K0-15a) ze stałym wektorem policzonym poza kodem (`shasum -a 256`). */
import test from "node:test";
import assert from "node:assert/strict";
import { CLAUDE_TABLE, CODEX_EVENTS, claudeGroups, codexGroups, hookSpec, httpHook, type CommandHook, type InstallGroup } from "./table";
import { hookKind } from "../hooks-check";
import { JsonReadError } from "./json-read";
import {
  ABSENT, EXPECT_RE, HooksStructureError, badJsonError, countLegacy, countOursCurrent, createdRecords, expectRows, isLegacy,
  isObject, isOurs, mergeRecord, planExpect, planFile, sameContent, serialize, sha256Hex, sortedUnique, summarizePlan, walkHooks,
  type ExpectFile, type InstallRecord, type JsonObject,
} from "./plan";

const PORT = 47897;
const LAUNCHER = "/Users/x/.modular-context/dock/dock-hook.sh";
const G = claudeGroups(PORT, LAUNCHER);
const TABLE_EVENTS = CLAUDE_TABLE.map((s) => s.event);
const OLD_TABLE = [hookSpec("PreToolUse", "AskUserQuestion|ExitPlanMode", "decide", 620), ...CLAUDE_TABLE];
const OLD = claudeGroups(PORT, LAUNCHER, OLD_TABLE);
const OLD_EVENTS = OLD_TABLE.map((s) => s.event);
const CX = codexGroups(PORT, LAUNCHER);
// Stary wpis (`MC_DESK_BOARD=1 `) i polecenie shima z instalacji Pythonem — jak w test-install-dock-hooks.py,
// ze ścieżką interpretera bez cyfry wersji w nazwie pliku.
const LEGACY = "MC_DESK_BOARD=1 /opt/homebrew/opt/python@3.14/bin/python /Users/x/.modular-context/dock/dock-hook.py --port 47823";
const PY_SHIM = `MC_DOCK=2 /opt/homebrew/opt/python@3.14/bin/python /Users/x/.modular-context/dock/dock-hook.py --observe --agent claude --port ${PORT}`;

const legacyGroup = (matcher: string) => ({ matcher, hooks: [{ type: "command", command: LEGACY, timeout: 620 }] });
/** `foreign_fixture()` z testu Pythona: stare wpisy + cudze hooki (grupa mieszana stary+obcy, obce Stop i PreToolUse:Write, inne klucze). */
const foreignFixture = (): JsonObject => ({
  model: "sonnet",
  permissions: { ask: ["Bash"] },
  hooks: {
    Stop: [{ hooks: [{ type: "command", command: "obcy-stop" }] }],
    PreToolUse: [
      { matcher: "Write", hooks: [{ type: "command", command: "obcy-guard" }] },
      { matcher: "AskUserQuestion|ExitPlanMode", hooks: [
        { type: "command", command: "obcy-ask", timeout: 3 },
        { type: "command", command: LEGACY, timeout: 620 }] },
    ],
    PermissionRequest: [legacyGroup("*")],
  },
  env: { FOO: "1" },
});
const groupOf = (groups: InstallGroup[], event: string) => groups.find(([e]) => e === event)![1];
const hooksOf = (data: unknown) => (data as { hooks: Record<string, unknown[]> }).hooks;

// ── Atrapa dysku: jak `run` w IH (plan_target + commit + install-state), bez I/O ─────────────────

interface Disk { bytes: Buffer | null; record: InstallRecord | null; changed?: boolean }
const read = (d: Disk): unknown => (d.bytes ? JSON.parse(d.bytes.toString("utf8")) : {});

function install(d: Disk, groups: InstallGroup[], table: ReadonlyArray<string> = TABLE_EVENTS): Disk {
  const data = read(d);
  const next = planFile(data, groups, d.record ? d.record.events : null);
  const rec = createdRecords(data, groups, { fileExisted: d.bytes !== null, dirExisted: true });
  const changed = !sameContent(data, next, d.bytes);
  const record = countOursCurrent(next) > 0 ? mergeRecord(d.record, rec, table) : d.record;
  return { bytes: changed ? serialize(next) : d.bytes, record, changed };
}

function uninstall(d: Disk): Disk {
  if (d.bytes === null) return { bytes: null, record: null, changed: false };
  const data = read(d);
  const next = planFile(data, null, d.record ? d.record.events : null, d.record ? d.record.hooks_key : null);
  // IH plan_target: plik utworzony przez instalator, po odinstalowaniu `{}` → usunięcie.
  const remove = Boolean(d.record?.file) && Object.keys(next).length === 0;
  const changed = remove || !sameContent(data, next, d.bytes);
  return { bytes: remove ? null : changed ? serialize(next) : d.bytes, record: null, changed };
}

const disk = (data: unknown): Disk => ({ bytes: serialize(data), record: null });

// ── Rozpoznawanie wpisów ──────────────────────────────────────────────────────────────────

test("isOurs recognition", () => {
  // Sześć przypadków `test_is_ours_recognition`.
  assert.equal(isOurs({ type: "command", command: LEGACY }), true);
  assert.equal(isOurs({ type: "command", command: "MC_DOCK=2 /x/node /y --observe" }), true);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock-Install": "2" } }), true);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock": "1" } }), false, "cudzy http bez nagłówka instalacji");
  assert.equal(isOurs({ type: "http", url: "http://localhost:1/hook/observe", headers: { "X-MC-Dock-Install": "2" } }), false);
  assert.equal(isOurs({ type: "command", command: "echo MC_DOCK=2 " }), false, "prefiks, nie podciąg");
  // Rozszerzenia: nagłówek jako napis, prefiks adresu, znacznik ze spacją, typy pól.
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock-Install": 2 } }), false, "nagłówek \"2\" jako napis");
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:47823/hook/", headers: { "X-MC-Dock-Install": "2" } }), true);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:/hook/x", headers: { "X-MC-Dock-Install": "2" } }), false);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:47823/hooks/x", headers: { "X-MC-Dock-Install": "2" } }), false);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:47823/hook/x", headers: [["X-MC-Dock-Install", "2"]] }), false);
  assert.equal(isOurs({ type: "http", url: ["http://127.0.0.1:1/hook/x"], headers: { "X-MC-Dock-Install": "2" } }), false);
  assert.equal(isOurs({ type: "command", command: "MC_DOCK=2" }), false, "znacznik ma spację na końcu");
  assert.equal(isOurs({ type: "command", command: ["MC_DOCK=2 x"] }), false);
  assert.equal(isOurs({ type: "prompt", command: "MC_DOCK=2 x" }), false);
  for (const v of [null, undefined, [], "MC_DOCK=2 x", 5, true]) assert.equal(isOurs(v), false, String(v));
  // Wyłącznie własne pola (dict.get): dziedziczone nie liczą się.
  assert.equal(isOurs(Object.create({ type: "command", command: "MC_DOCK=2 x" })), false);
  assert.equal(isLegacy({ type: "command", command: LEGACY }), true);
  assert.equal(isLegacy({ type: "command", command: "MC_DOCK=2 x" }), false);
  assert.equal(isLegacy({ type: "http", url: LEGACY }), false);
  for (const [, group] of [...G, ...CX]) for (const hook of group.hooks) {
    assert.equal(isOurs(hook), true);
    assert.equal(isLegacy(hook), false);
  }
});

test("isOurs i isLegacy = hookKind doctora (jedna reguła w instalatorze i w doctorze)", () => {
  const corpus: unknown[] = [
    { type: "command", command: LEGACY }, { type: "command", command: "MC_DOCK=2 a" }, { type: "command", command: "echo MC_DOCK=2 " },
    { type: "command", command: 5 }, { type: "http", url: "http://127.0.0.1:1/hook/a", headers: { "X-MC-Dock-Install": "2" } },
    { type: "http", url: "http://127.0.0.1:1/hook/a", headers: { "X-MC-Dock-Install": 2 } }, { type: "http", url: "http://localhost:1/hook/a", headers: { "X-MC-Dock-Install": "2" } },
    { type: "http", url: "http://127.0.0.1:1/hook/a" }, { type: "http" }, {}, [], null, "x", 1,
    ...[...G, ...CX].flatMap(([, g]) => g.hooks),
  ].map((v) => JSON.parse(JSON.stringify(v ?? null)));
  for (const hook of corpus) {
    assert.equal(isOurs(hook), hookKind(hook) !== null, JSON.stringify(hook));
    assert.equal(isLegacy(hook), hookKind(hook) === "legacy", JSON.stringify(hook));
  }
});

test("walkHooks, countLegacy, countOursCurrent: tolerancyjnie, bez wyjątków", () => {
  const ours = httpHook(PORT, "observe", 5);
  const legacy = { type: "command", command: LEGACY };
  const data = { hooks: { A: "x", B: [1, { hooks: "nie" }, { hooks: [1, null, legacy] }, null], C: [{ hooks: [ours, { type: "command", command: "obcy" }] }] } };
  assert.deepEqual([...walkHooks(data)], [1, null, legacy, ours, { type: "command", command: "obcy" }]);
  assert.equal(countLegacy(data), 1);
  assert.equal(countOursCurrent(data), 1, "bez starych");
  for (const v of [null, [], "x", {}, { hooks: [] }, { hooks: null }, { hooks: { A: {} } }]) {
    assert.deepEqual([...walkHooks(v)], []);
    assert.equal(countLegacy(v) + countOursCurrent(v), 0);
  }
  assert.equal(countOursCurrent(planFile({}, G)), 13);
  assert.equal(countOursCurrent(planFile(foreignFixture(), OLD)), 14);
  assert.equal(countLegacy(foreignFixture()), 2);
});

// ── Plan pliku ────────────────────────────────────────────────────────────────────────────

test("planFile: czysty plik dostaje pełną tabelę, nowe zdarzenia na końcu w kolejności tabeli", () => {
  const out = planFile({}, G);
  const expected = { hooks: Object.fromEntries(G.map(([event, group]) => [event, [group]])) };
  assert.equal(JSON.stringify(out), JSON.stringify(expected), "kolejność kluczy = kolejność tabeli");
  assert.deepEqual(Object.keys(planFile({ model: "opus" }, G)), ["model", "hooks"], "klucz hooks dopisany na koniec");
  // Grupy są kopiowane: zmiana wyniku nie rusza tabeli.
  (hooksOf(out).Stop[0] as { hooks: unknown[] }).hooks.length = 0;
  assert.equal(groupOf(G, "Stop").hooks.length, 1);
  // Pusta lista grup to wciąż instalacja (klucz hooks powstaje), `null` to odinstalowanie.
  assert.deepEqual(planFile({ model: "x" }, []), { model: "x", hooks: {} });
  assert.deepEqual(planFile({ model: "x" }, null), { model: "x" });
});

test("planFile: stare wpisy usunięte, cudze zostają na miejscu", () => {
  const input = foreignFixture();
  const snapshot = JSON.stringify(input);
  const data = planFile(input, G);
  assert.equal(JSON.stringify(input), snapshot, "wejście nietknięte");
  assert.doesNotMatch(JSON.stringify(data), /MC_DESK_BOARD/);
  assert.deepEqual(Object.keys(data), ["model", "permissions", "hooks", "env"]);
  assert.deepEqual([data.model, data.permissions, data.env], ["sonnet", { ask: ["Bash"] }, { FOO: "1" }]);
  const hooks = hooksOf(data);
  // Obce zdarzenia na swoich miejscach; zdarzenie opróżnione z samych starych wpisów (PermissionRequest) zostaje
  // na swoim miejscu, bo zaraz je wypełnimy (inaczej reinstalacja przestawiałaby kolejność).
  assert.deepEqual(Object.keys(hooks).slice(0, 3), ["Stop", "PreToolUse", "PermissionRequest"]);
  assert.deepEqual(hooks.Stop[0], { hooks: [{ type: "command", command: "obcy-stop" }] });
  assert.deepEqual(hooks.PreToolUse, [
    { matcher: "Write", hooks: [{ type: "command", command: "obcy-guard" }] },
    { matcher: "AskUserQuestion|ExitPlanMode", hooks: [{ type: "command", command: "obcy-ask", timeout: 3 }] },
  ], "w PreToolUse tylko cudze grupy, klucze grupy mieszanej na miejscach");
  assert.deepEqual(hooks.Stop[1], groupOf(G, "Stop"), "nasze na końcu listy");
  assert.deepEqual(hooks.PermissionRequest, [groupOf(G, "PermissionRequest")]);
  assert.equal(countOursCurrent(data), 13);
});

test("planFile: install(install(x)) == install(x), zmiana portu zostawia jeden zestaw", () => {
  for (const x of [{}, foreignFixture(), { hooks: { Stop: [] } }, planFile({ model: "x" }, OLD)]) {
    const once = planFile(x, G);
    assert.ok(serialize(planFile(once, G)).equals(serialize(once)), JSON.stringify(x).slice(0, 60));
    assert.equal(sameContent(once, planFile(once, G), serialize(once)), true);
  }
  const moved = planFile(planFile(foreignFixture(), G), claudeGroups(47899, LAUNCHER));
  const text = JSON.stringify(moved);
  assert.equal(countOursCurrent(moved), 13);
  assert.doesNotMatch(text, new RegExp(`:${PORT}/|--port ${PORT}`));
  assert.match(text, /http:\/\/127\.0\.0\.1:47899\/hook\/decide/);
});

test("planFile: odinstalowanie bez rekordu i z rekordem (createdEvents, createdHooksKey)", () => {
  const installed = planFile({ model: "x" }, G);
  // Bez rekordu stanu (instalacja sprzed install-state.json): co opróżniliśmy, było nasze — zdarzenia i klucz znikają.
  assert.deepEqual(planFile(installed, null), { model: "x" });
  assert.deepEqual(planFile(installed, null, null, null), { model: "x" });
  // Rekord: zdarzenia nasze, klucz hooks nie (istniał przed instalacją) → pusty obiekt zostaje.
  assert.deepEqual(planFile(installed, null, TABLE_EVENTS, false), { model: "x", hooks: {} });
  // Rekord: nic nie utworzyliśmy → puste zdarzenia zostają na miejscach, klucz też.
  const kept = planFile(installed, null, [], false);
  assert.deepEqual(Object.keys(kept.hooks as JsonObject), TABLE_EVENTS);
  assert.ok(Object.values(kept.hooks as JsonObject).every((v) => Array.isArray(v) && v.length === 0));
  // Rekord: wszystko nasze → jak bez rekordu.
  assert.deepEqual(planFile(installed, null, TABLE_EVENTS, true), { model: "x" });
  // Klucz hooks pusty od początku (nic nie usunęliśmy) zostaje także przy createdHooksKey = true.
  assert.deepEqual(planFile({ hooks: {} }, null, [], true), { hooks: {} });
  // Zdarzenie puste od początku zostaje, nawet gdy rekord mówi, że je utworzyliśmy (nie my je opróżniliśmy).
  assert.deepEqual(planFile({ hooks: { Stop: [] } }, null, ["Stop"], true), { hooks: { Stop: [] } });
});

test("planFile: zła struktura → HooksStructureError z tekstami IH, także przy odinstalowaniu", () => {
  const cases: Array<[unknown, string]> = [
    [[], "korzeń pliku nie jest obiektem JSON"], ["x", "korzeń pliku nie jest obiektem JSON"], [null, "korzeń pliku nie jest obiektem JSON"],
    [{ hooks: [] }, "klucz hooks nie jest obiektem"], [{ hooks: null }, "klucz hooks nie jest obiektem"],
    [{ hooks: { Stop: {} } }, "zdarzenie Stop nie jest listą"],
    [{ hooks: { Stop: [1] } }, "zła grupa hooków w zdarzeniu Stop"], [{ hooks: { Stop: [{ hooks: {} }] } }, "zła grupa hooków w zdarzeniu Stop"],
    [{ hooks: { Stop: [{ nohooks: 1 }] } }, "zła grupa hooków w zdarzeniu Stop"], [{ hooks: { Stop: [[]] } }, "zła grupa hooków w zdarzeniu Stop"],
  ];
  for (const [data, message] of cases) for (const groups of [G, null]) {
    assert.throws(() => planFile(data, groups), (error: unknown) => {
      assert.ok(error instanceof HooksStructureError);
      assert.equal(error.message, message);
      assert.equal(error.kind, "bad-structure");
      assert.equal(error.code, null);
      return true;
    }, JSON.stringify(data));
  }
  assert.throws(() => createdRecords({ hooks: [] }, G, { fileExisted: true, dirExisted: true }), HooksStructureError);
});

test("planFile: __proto__ i constructor to zwykłe klucze (jak dict w Pythonie)", () => {
  const text = '{"hooks":{"__proto__":[{"hooks":[{"type":"command","command":"MC_DOCK=2 x"}]}],"constructor":[]},"__proto__":{"a":1}}';
  const out = planFile(JSON.parse(text), null);
  assert.equal(serialize(out).toString("utf8"), '{\n  "hooks": {\n    "constructor": []\n  },\n  "__proto__": {\n    "a": 1\n  }\n}\n');
  assert.equal(Object.getPrototypeOf(out), Object.prototype);
  assert.equal(Object.getPrototypeOf(out.hooks), Object.prototype);
  const kept = planFile(JSON.parse('{"hooks":{"__proto__":[{"hooks":[{"type":"command","command":"obcy"}]}]}}'), G);
  const hooks = kept.hooks as JsonObject;
  assert.equal(Object.getPrototypeOf(hooks), Object.prototype, "prototyp nie podmieniony");
  assert.deepEqual(Object.keys(hooks), ["__proto__", ...TABLE_EVENTS]);
  assert.match(JSON.stringify(kept), /^\{"hooks":\{"__proto__":\[\{"hooks":\[\{"type":"command","command":"obcy"\}\]\}\],"PermissionRequest"/);
  assert.equal(countOursCurrent(kept), 13);
});

test("serialize i sameContent", () => {
  assert.equal(serialize({ "ł": "żółć 🎉", n: [1, {}], e: [], c: "\u0001\t" }).toString("utf8"),
    '{\n  "ł": "żółć 🎉",\n  "n": [\n    1,\n    {}\n  ],\n  "e": [],\n  "c": "\\u0001\\t"\n}\n', "indent 2, bez ucieczek poza sterującymi, \\n na końcu");
  assert.ok(serialize({ a: "ż" }).equals(Buffer.from('{\n  "a": "ż"\n}\n', "utf8")));
  const data = { model: "x", hooks: { Stop: [] } };
  assert.equal(sameContent(data, structuredClone(data), null), false, "plik nie istniał → zmiana");
  assert.equal(sameContent(data, structuredClone(data), Buffer.from("{}")), true);
  assert.equal(sameContent({ a: 1, b: 2 }, { b: 2, a: 1 }, Buffer.from("{}")), false, "kolejność kluczy się liczy");
  // Samo przeformatowanie nie jest zmianą: plik zwarty bez naszych wpisów, odinstalowanie → bez zmian.
  const compact = '{"model":"x"}';
  const parsed = JSON.parse(compact);
  assert.equal(sameContent(parsed, planFile(parsed, null), Buffer.from(compact)), true);
  assert.equal(serialize(parsed).toString("utf8") === compact, false);
});

// ── Rekordy i przebiegi instalacji ────────────────────────────────────────────────────────

test("uninstall restores pre-install shape (rekordy install-state, reinstalacja na innym porcie)", () => {
  const originals: JsonObject[] = [
    { model: "x", hooks: { Stop: [], PreToolUse: [{ matcher: "W", hooks: [{ type: "command", command: "obcy" }] }] } },
    { hooks: {} },
    { model: "x" },
  ];
  for (const original of originals) {
    const first = install(disk(original), G);
    const second = install(first, claudeGroups(PORT + 1, LAUNCHER));
    assert.equal(second.changed, true);
    const back = uninstall(second);
    assert.ok(back.bytes?.equals(serialize(original)), `${JSON.stringify(original)} → ${back.bytes?.toString("utf8")}`);
  }
  // Plik utworzony przez instalator: po odinstalowaniu znika; Codex tak samo.
  for (const [groups, table] of [[G, TABLE_EVENTS], [CX, [...CODEX_EVENTS]]] as const) {
    const created = install({ bytes: null, record: null }, [...groups], table);
    assert.equal(created.record?.file, true);
    assert.equal(created.record?.hooks_key, true);
    assert.deepEqual(created.record?.events, sortedUnique(table));
    assert.equal(uninstall(created).bytes, null);
  }
  // Odinstalowanie bez naszych wpisów: bez zmian, bajty te same.
  const plain = disk({ model: "x" });
  const same = uninstall(plain);
  assert.equal(same.changed, false);
  assert.equal(same.bytes, plain.bytes);
});

test("migration from pre-S0 install: PreToolUse znika, rekord bez PreToolUse, odinstalowanie wraca do oryginału", () => {
  const originals: JsonObject[] = [
    { model: "x" },
    { model: "x", hooks: { PreToolUse: [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }] } },
    { hooks: { PreToolUse: [] } },
  ];
  for (const original of originals) {
    const old = install(disk(original), OLD, OLD_EVENTS);
    const before = read(old);
    assert.equal(countOursCurrent(before), 14);
    const preToolUse = hooksOf(before).PreToolUse;
    assert.equal((preToolUse[preToolUse.length - 1] as { matcher: string }).matcher, "AskUserQuestion|ExitPlanMode");
    const migrated = install(old, G);
    const data = read(migrated);
    assert.equal(countOursCurrent(data), 13);
    assert.doesNotMatch(JSON.stringify(data), /AskUserQuestion\|ExitPlanMode/);
    const originalHooks = original.hooks as Record<string, unknown> | undefined;
    if (originalHooks && "PreToolUse" in originalHooks) assert.deepEqual(hooksOf(data).PreToolUse, originalHooks.PreToolUse, "cudze PreToolUse zostaje");
    else assert.equal("PreToolUse" in hooksOf(data), false, "zdarzenie utworzone przez instalator znika");
    assert.equal(migrated.record?.events.includes("PreToolUse"), false);
    assert.deepEqual(summarizePlan(before, data), { added: [], removed: ["PreToolUse"], replaced: [], legacyRemoved: 0,
      foreignKept: originalHooks?.PreToolUse ? (originalHooks.PreToolUse as unknown[]).length : 0 });
    const again = install(migrated, G);
    assert.equal(again.changed, false, "bez zmian");
    assert.ok(uninstall(again).bytes?.equals(serialize(original)), JSON.stringify(original));
  }
});

test("migration without install-state: cudze grupy zostają, nowy rekord bez PreToolUse", () => {
  const foreign = [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }];
  for (const original of [{ model: "x" }, { model: "x", hooks: { PreToolUse: foreign } }] as JsonObject[]) {
    const old: Disk = { ...install(disk(original), OLD, OLD_EVENTS), record: null }; // install-state.json skasowany
    const migrated = install(old, G);
    const data = read(migrated);
    assert.equal(countOursCurrent(data), 13);
    assert.doesNotMatch(JSON.stringify(data), /AskUserQuestion\|ExitPlanMode/);
    if ("hooks" in original) assert.deepEqual(hooksOf(data).PreToolUse, foreign, "cudze PreToolUse zostaje");
    else assert.equal("PreToolUse" in hooksOf(data), false, "puste po naszym wpisie zdarzenie znika");
    assert.equal(migrated.record?.events.includes("PreToolUse"), false);
    assert.equal(install(migrated, G).changed, false);
    const after = read(uninstall(migrated)) as JsonObject;
    assert.equal(countOursCurrent(after), 0);
    assert.doesNotMatch(JSON.stringify(after), /X-MC-Dock-Install/);
    assert.equal(after.model, "x");
    assert.deepEqual((after.hooks as Record<string, unknown> | undefined)?.PreToolUse ?? [], "hooks" in original ? foreign : []);
  }
});

test("codex: cudzy Stop zostaje pierwszy, odinstalowanie wraca bajt w bajt", () => {
  const foreign = { hooks: { Stop: [{ hooks: [{ type: "command", command: "obcy-codex" }] }] } };
  const installed = install(disk(foreign), CX, [...CODEX_EVENTS]);
  const data = read(installed);
  assert.deepEqual(Object.keys(hooksOf(data)), ["Stop", "SessionStart", "UserPromptSubmit", "SessionEnd", "Interrupt", "PermissionRequest"]);
  assert.deepEqual(hooksOf(data).Stop, [foreign.hooks.Stop[0], groupOf(CX, "Stop")]);
  assert.equal(countOursCurrent(data), 6);
  const moved = planFile(data, codexGroups(PORT + 1, LAUNCHER));
  assert.deepEqual(summarizePlan(data, moved).replaced, ["Stop", "SessionStart", "UserPromptSubmit", "SessionEnd", "Interrupt", "PermissionRequest"]);
  assert.ok(uninstall(installed).bytes?.equals(serialize(foreign)));
});

test("createdRecords i mergeRecord (IH plan_target, merge_record)", () => {
  const all = sortedUnique(TABLE_EVENTS);
  assert.deepEqual(createdRecords({}, G, { fileExisted: false, dirExisted: false }), {
    created: { file: true, dir: true, hooks_key: true, events: all },
    createdRaw: { file: true, dir: true, hooks_key: true, events: all },
  });
  // Zdarzenie z samymi starymi wpisami: `created` liczy je jako nasze (plik bez wpisów tablicy), `createdRaw` nie.
  const data = { hooks: { Stop: [], PermissionRequest: [legacyGroup("*")] } };
  const rec = createdRecords(data, G, { fileExisted: true, dirExisted: true });
  assert.deepEqual(rec.created, { file: false, dir: false, hooks_key: false, events: all.filter((e) => e !== "Stop") });
  assert.deepEqual(rec.createdRaw, { file: false, dir: false, hooks_key: false, events: all.filter((e) => e !== "Stop" && e !== "PermissionRequest") });
  assert.deepEqual(Object.keys(rec.created), ["file", "dir", "hooks_key", "events"], "kolejność kluczy jak w install-state.json Pythona");
  // Bez poprzedniego wpisu: `created` (kopia, nie ta sama tablica).
  const first = mergeRecord(null, rec, TABLE_EVENTS);
  assert.deepEqual(first, rec.created);
  first.events.push("X");
  assert.equal(rec.created.events.includes("X"), false);
  assert.deepEqual(mergeRecord(undefined, rec), rec.created);
  // Z poprzednim: suma flag i zdarzeń (prev ∪ raw), przecięta z bieżącą tabelą.
  const previous: InstallRecord = { file: true, dir: false, hooks_key: false, events: ["PreToolUse", "Stop"] };
  const raw = { ...rec, createdRaw: { file: false, dir: true, hooks_key: true, events: ["UserPromptSubmit"] } };
  assert.deepEqual(mergeRecord(previous, raw, TABLE_EVENTS), { file: true, dir: true, hooks_key: true, events: ["Stop", "UserPromptSubmit"] });
  assert.deepEqual(mergeRecord(previous, raw).events, ["PreToolUse", "Stop", "UserPromptSubmit"], "bez tabeli PreToolUse zostaje");
  assert.deepEqual(mergeRecord(previous, raw, null).events, ["PreToolUse", "Stop", "UserPromptSubmit"]);
  // sorted() Pythona = punkty kodowe: U+FFFF przed znakiem spoza BMP (domyślny sort JS odwróciłby kolejność).
  assert.deepEqual(sortedUnique(["￿", "😀", "b", "a", "a", "B", "ą"]), ["B", "a", "b", "ą", "￿", "😀"]);
  assert.deepEqual(["￿", "😀"].sort(), ["😀", "￿"], "kontrola: tak sortuje JS");
});

// ── Streszczenie zmian ────────────────────────────────────────────────────────────────────

test("summarizePlan: added/removed/replaced/legacyRemoved/foreignKept", () => {
  const empty = { added: [], removed: [], replaced: [], legacyRemoved: 0, foreignKept: 0 };
  // Czysty plik: 13 nowych w kolejności tabeli.
  assert.deepEqual(summarizePlan({}, planFile({}, G)), { ...empty, added: TABLE_EVENTS });
  // Stare wpisy i cudze hooki: stare liczone osobno, cudze zostają (obcy-stop, obcy-guard, obcy-ask).
  const foreign = foreignFixture();
  const installed = planFile(foreign, G);
  assert.deepEqual(summarizePlan(foreign, installed), {
    ...empty, added: ["Stop", "PermissionRequest", ...TABLE_EVENTS.filter((e) => e !== "Stop" && e !== "PermissionRequest")],
    legacyRemoved: 2, foreignKept: 3,
  });
  // Bez zmian.
  assert.deepEqual(summarizePlan(installed, planFile(installed, G)), { ...empty, foreignKept: 3 });
  // Zmiana portu: wszystkie 13 zastąpione, w kolejności pliku po zapisie (cudzy Stop był pierwszy w pliku).
  const oursOrder = Object.keys(hooksOf(installed)).filter((e) => e !== "PreToolUse");
  assert.deepEqual(oursOrder.slice(0, 3), ["Stop", "PermissionRequest", "SessionStart"]);
  assert.deepEqual(summarizePlan(installed, planFile(installed, claudeGroups(PORT + 1, LAUNCHER))), { ...empty, replaced: oursOrder, foreignKept: 3 });
  assert.deepEqual(summarizePlan(planFile({}, G), planFile(planFile({}, G), claudeGroups(PORT + 1, LAUNCHER))), { ...empty, replaced: TABLE_EVENTS });
  // Migracja z instalacji Pythonem: zmienia się tylko polecenie SessionStart (http bajt w bajt).
  const pyGroups = G.map(([event, group]): InstallGroup => event !== "SessionStart" ? [event, group]
    : [event, { ...group, hooks: [{ ...(group.hooks[0] as CommandHook), command: PY_SHIM }] }]);
  const fromPython = planFile({ model: "x" }, pyGroups);
  assert.deepEqual(summarizePlan(fromPython, planFile(fromPython, G)), { ...empty, replaced: ["SessionStart"] });
  // Odinstalowanie: 13 usuniętych w kolejności pliku przed, cudze zostają.
  assert.deepEqual(summarizePlan(installed, planFile(installed, null)), {
    ...empty, removed: Object.keys(hooksOf(installed)).filter((e) => e !== "PreToolUse"), foreignKept: 3,
  });
  // Grupa mieszana (cudzy + nasz pod matcherem "*") → nasz wychodzi do własnej grupy bez matchera: zastąpiony.
  const ours = groupOf(G, "Stop").hooks[0];
  const mixed = { hooks: { ...hooksOf(planFile({}, G)), Stop: [{ matcher: "*", hooks: [{ type: "command", command: "obcy" }, ours] }] } };
  assert.deepEqual(summarizePlan(mixed, planFile(mixed, G)), { ...empty, replaced: ["Stop"], foreignKept: 1 });
  // Samo przestawienie naszej grupy na koniec listy: plik się zmienia, listy puste (zdanie buduje render z `status`).
  const reordered = planFile({}, G);
  hooksOf(reordered).Stop = [groupOf(G, "Stop"), { hooks: [{ type: "command", command: "obcy" }] }];
  const fixed = planFile(reordered, G);
  assert.equal(sameContent(reordered, fixed, Buffer.from("{}")), false);
  assert.deepEqual(summarizePlan(reordered, fixed), { ...empty, foreignKept: 1 });
  // Śmieci na wejściu: zera, bez wyjątków.
  assert.deepEqual(summarizePlan(null, "x"), empty);
  assert.deepEqual(summarizePlan({ hooks: { A: "x", B: [1, { hooks: 2 }] } }, {}), empty);
});

// ── Suma planu ────────────────────────────────────────────────────────────────────────────

const H = (c: string) => c.repeat(64);
const FILES: ExpectFile[] = [
  { target: "codex", path: "/HOME/.codex/hooks.json", before: { sha256: null }, after: { sha256: H("a") } },
  { target: "claude", path: "/HOME/.claude/settings.json", before: { sha256: H("b") }, after: { sha256: H("c") } },
];
const LAUNCH = { path: "/HOME/.modular-context/dock/dock-hook.sh", beforeSha256: null, afterSha256: H("d") };

test("planExpect: suma całego planu (Claude + Codex + launcher), stały wektor", () => {
  assert.deepEqual(expectRows(FILES, LAUNCH), [
    ["codex", "/HOME/.codex/hooks.json", "absent", H("a")],
    ["claude", "/HOME/.claude/settings.json", H("b"), H("c")],
    ["launcher", "/HOME/.modular-context/dock/dock-hook.sh", "absent", H("d")],
  ]);
  assert.equal(ABSENT, "absent");
  // Wektory policzone poza kodem: printf '%s' '<JSON wierszy>' | shasum -a 256.
  assert.equal(planExpect(FILES, LAUNCH), "2caf54039bef45f0cfa3218c61455425650add1609c78c0ff84da01f9c092a96");
  // Odinstalowanie pliku utworzonego przez instalator: Claude → brak pliku, launcher zostaje (przed = po).
  const kept = { ...LAUNCH, beforeSha256: H("d"), afterSha256: H("d") };
  assert.equal(planExpect([{ target: "claude", path: "/HOME/.claude/settings.json", before: { sha256: H("b") }, after: { sha256: null } }], kept),
    "17020a1b6eb24282aa2a493dd94c3339b433f88fa0c685f134def6677dc39746");
  // Pusty plan: zostaje wiersz launchera (K0-15a — launcher zawsze w sumie).
  assert.equal(planExpect([], { ...LAUNCH, afterSha256: null }), "b761704a1ea95735eaedb847802f701739b5ef7a08233d2f1af6e90f2b20d333");
  assert.match(planExpect(FILES, LAUNCH), EXPECT_RE);
  assert.equal(planExpect(FILES, LAUNCH), planExpect(structuredClone(FILES), { ...LAUNCH }), "deterministyczne");
  assert.equal(planExpect(FILES, LAUNCH), sha256Hex(JSON.stringify(expectRows(FILES, LAUNCH))));
});

test("planExpect: czułe na bajty przed, po, launcher, ścieżkę, cel i kolejność", () => {
  const base = planExpect(FILES, LAUNCH);
  const variants: Array<[string, string]> = [
    ["before claude", planExpect([FILES[0], { ...FILES[1], before: { sha256: H("e") } }], LAUNCH)],
    ["before brak", planExpect([FILES[0], { ...FILES[1], before: { sha256: null } }], LAUNCH)],
    ["after codex", planExpect([{ ...FILES[0], after: { sha256: H("e") } }, FILES[1]], LAUNCH)],
    ["after brak (usunięcie)", planExpect([{ ...FILES[0], after: { sha256: null } }, FILES[1]], LAUNCH)],
    ["launcher bieżący", planExpect(FILES, { ...LAUNCH, beforeSha256: H("f") })],
    ["launcher nowy", planExpect(FILES, { ...LAUNCH, afterSha256: H("e") })],
    ["launcher bez zmian", planExpect(FILES, { ...LAUNCH, beforeSha256: H("d") })],
    ["launcher brak po obu stronach", planExpect(FILES, { ...LAUNCH, afterSha256: null })],
    ["ścieżka launchera", planExpect(FILES, { ...LAUNCH, path: "/HOME/inny/dock-hook.sh" })],
    ["ścieżka", planExpect([FILES[0], { ...FILES[1], path: "/HOME/.claude/settings.local.json" }], LAUNCH)],
    ["cel", planExpect([{ ...FILES[0], target: "claude" }, FILES[1]], LAUNCH)],
    ["kolejność", planExpect([FILES[1], FILES[0]], LAUNCH)],
    ["bez Codexa", planExpect([FILES[1]], LAUNCH)],
  ];
  const seen = new Set([base]);
  for (const [name, value] of variants) {
    assert.match(value, EXPECT_RE, name);
    assert.notEqual(value, base, name);
    assert.equal(seen.has(value), false, `${name}: zderzenie z innym wariantem`);
    seen.add(value);
  }
  // Na prawdziwym planie: bajty z serialize, plik bez zmian ma before == after.
  const before = serialize(foreignFixture());
  const after = serialize(planFile(foreignFixture(), G));
  const file = (b: Buffer | null, a: Buffer | null): ExpectFile => ({ target: "claude", path: "/HOME/.claude/settings.json",
    before: { sha256: b && sha256Hex(b) }, after: { sha256: a && sha256Hex(a) } });
  assert.notEqual(planExpect([file(before, after)], LAUNCH), planExpect([file(after, after)], LAUNCH));
  assert.notEqual(planExpect([file(null, after)], LAUNCH), planExpect([file(before, after)], LAUNCH), "absent ≠ istniejący plik");
  assert.equal(sha256Hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
  assert.equal(sha256Hex(Buffer.from("żółć")), sha256Hex("żółć"));
  for (const bad of ["", H("A"), H("a").slice(1), `${H("a")}0`, `x${H("a").slice(1)}`]) assert.doesNotMatch(bad, EXPECT_RE, bad);
});

test("HooksStructureError i badJsonError (kody wyjścia 3 w CLI)", () => {
  const bom = badJsonError("/HOME/.claude/settings.json", new JsonReadError("bom"));
  assert.ok(bom instanceof HooksStructureError && bom instanceof Error);
  assert.equal(bom.message, "uszkodzony JSON w /HOME/.claude/settings.json: BOM");
  assert.equal(bom.kind, "bad-json");
  assert.equal(bom.code, "bom");
  assert.equal(badJsonError("/p", new JsonReadError("syntax")).message, "uszkodzony JSON w /p: SyntaxError");
  assert.equal(badJsonError("/p", new JsonReadError("utf8")).code, "utf8");
  const structure = new HooksStructureError("klucz hooks nie jest obiektem");
  assert.equal(structure.kind, "bad-structure");
  assert.equal(structure.code, null);
  assert.equal(structure.name, "HooksStructureError");
  assert.equal(isObject({}), true);
  for (const v of [null, [], "x", 1]) assert.equal(isObject(v), false);
});
