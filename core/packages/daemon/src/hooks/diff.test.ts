/** hooks/diff.ts: diff wyłącznie poddrzewa `hooks` (spec D5 v2 §5, §11.2 `diff`, K0-15, O-7) — nowy plik
 *  (`null` → obiekt), usunięcie, kontekst 3 i scalanie hunków, zakresy `@@` jak GNU diff (wyniki systemowego
 *  `diff -U` wpisane na sztywno), bezpiecznik dużego poddrzewa, brak linii `\ No newline`, poufność: plik
 *  z kluczem `env` z tokenem tuż obok `hooks`. Na końcu własność na losowych przypadkach (stałe ziarno):
 *  diff nałożony na „przed” daje „po”, liczba zmienionych linii jest minimalna (n + m − 2·LCS), hunki mają
 *  właściwy kontekst. Bez python3 i bez zewnętrznego `diff`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  DIFF_CONTEXT, DIFF_LABEL_AFTER, DIFF_LABEL_BEFORE, DIFF_MAX_CELLS, hooksDiff, hooksDiffLabels, hooksSubtreeText, unifiedDiff,
} from "./diff";
import { claudeGroups, type InstallGroup } from "./table";

const SETTINGS = "/Users/x/.claude/settings.json";
const HEAD = `--- ${SETTINGS} · hooks (teraz)\n+++ ${SETTINGS} · hooks (po zapisie)\n`;

/** Linie tekstu bez `\n` (jak w diff.ts). */
const lines = (text: string): string[] => {
  const out = text === "" ? [] : text.split("\n");
  if (out.length && out[out.length - 1] === "") out.pop();
  return out;
};
const text = (ls: readonly string[]): string => ls.map((l) => `${l}\n`).join("");
const numbered = (count: number): string[] => Array.from({ length: count }, (_, i) => `l${String(i + 1).padStart(2, "0")}`);

interface Hunk { aStart: number; aLen: number; bStart: number; bLen: number; body: string[] }

/** Parser wyniku: nagłówki, hunki z zakresami (początki od 0), ciało; sprawdza liczności zakresów. */
function parse(diff: string): { names: [string, string]; hunks: Hunk[] } {
  assert.ok(diff.endsWith("\n"), "diff kończy się \\n");
  const d = diff.slice(0, -1).split("\n");
  assert.match(d[0], /^--- /);
  assert.match(d[1], /^\+\+\+ /);
  const hunks: Hunk[] = [];
  for (let k = 2; k < d.length;) {
    const m = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@$/.exec(d[k]);
    assert.ok(m, `nagłówek hunka: ${JSON.stringify(d[k])}`);
    const aLen = m[2] === undefined ? 1 : Number(m[2]);
    const bLen = m[4] === undefined ? 1 : Number(m[4]);
    if (m[2] !== undefined) assert.notEqual(aLen, 1, "długość 1 bez przecinka");
    if (m[4] !== undefined) assert.notEqual(bLen, 1, "długość 1 bez przecinka");
    const hunk: Hunk = { aStart: aLen === 0 ? Number(m[1]) : Number(m[1]) - 1, aLen, bStart: bLen === 0 ? Number(m[3]) : Number(m[3]) - 1, bLen, body: [] };
    for (k++; k < d.length && !d[k].startsWith("@@"); k++) {
      assert.ok(/^[ +-]/.test(d[k]), `linia ciała: ${JSON.stringify(d[k])}`);
      hunk.body.push(d[k]);
    }
    assert.equal(hunk.body.filter((l) => l[0] !== "+").length, aLen, "liczność zakresu -");
    assert.equal(hunk.body.filter((l) => l[0] !== "-").length, bLen, "liczność zakresu +");
    hunks.push(hunk);
  }
  return { names: [d[0].slice(4), d[1].slice(4)], hunks };
}

/** Nakłada diff na tekst „przed” (sprawdza kontekst i usuwane linie) i zwraca tekst „po”. */
function apply(before: string, diff: string): string {
  if (diff === "") return before;
  const a = lines(before);
  const out: string[] = [];
  let pos = 0;
  for (const h of parse(diff).hunks) {
    assert.ok(h.aStart >= pos, "hunki rosnąco i bez nakładania");
    out.push(...a.slice(pos, h.aStart));
    pos = h.aStart;
    assert.equal(h.bStart, out.length, "początek zakresu + zgodny z pozycją po stronie „po”");
    for (const l of h.body) {
      const t = l.slice(1);
      if (l[0] !== "+") { assert.equal(a[pos], t, "kontekst/usuwana linia zgodna z „przed”"); pos++; }
      if (l[0] !== "-") out.push(t);
    }
  }
  out.push(...a.slice(pos));
  return text(out);
}

/** Wzorcowa długość LCS (prosta tablica, niezależnie od diff.ts). */
function lcsLength(a: readonly string[], b: readonly string[]): number {
  let prev = new Array<number>(b.length + 1).fill(0);
  for (let i = 1; i <= a.length; i++) {
    const cur = new Array<number>(b.length + 1).fill(0);
    for (let j = 1; j <= b.length; j++) cur[j] = a[i - 1] === b[j - 1] ? prev[j - 1] + 1 : Math.max(prev[j], cur[j - 1]);
    prev = cur;
  }
  return prev[b.length];
}

const changed = (diff: string): number => diff === "" ? 0 : parse(diff).hunks.reduce((n, h) => n + h.body.filter((l) => l[0] !== " ").length, 0);

/** Grupy instalatora → obiekt `hooks` (jedna grupa na zdarzenie, kolejność tabeli). */
function hooksObject(groups: InstallGroup[]): Record<string, unknown[]> {
  const out: Record<string, unknown[]> = {};
  for (const [event, group] of groups) {
    if (!out[event]) out[event] = [];
    out[event].push(group);
  }
  return out;
}

const STOP_OBSERVE = { Stop: [{ hooks: [{ type: "http", url: "http://127.0.0.1:47823/hook/observe", timeout: 5 }] }] };
const STOP_OBSERVE_LINES = [
  "{",
  '  "Stop": [',
  "    {",
  '      "hooks": [',
  "        {",
  '          "type": "http",',
  '          "url": "http://127.0.0.1:47823/hook/observe",',
  '          "timeout": 5',
  "        }",
  "      ]",
  "    }",
  "  ]",
  "}",
];

test("hooksSubtreeText: tylko poddrzewo hooks, wcięcie 2, zawsze \\n na końcu; brak pliku, brak klucza, nie-obiekt, delete → null", () => {
  assert.equal(hooksSubtreeText({ hooks: STOP_OBSERVE }), text(STOP_OBSERVE_LINES));
  assert.equal(hooksSubtreeText({ hooks: {} }), "{}\n");
  assert.equal(hooksSubtreeText({ hooks: [] }), "[]\n");
  // readJson przy braku pliku daje {}; plik bez klucza hooks; plik usuwany (delete) — wywołujący podaje null.
  for (const data of [{}, { env: { ANTHROPIC_API_KEY: "sk-ant-x" } }, null, undefined, [], [{ hooks: {} }], "hooks", 7, { hooks: null }, { hooks: undefined }]) {
    assert.equal(hooksSubtreeText(data), "null\n", JSON.stringify(data));
  }
  // Klucz dziedziczony nie jest poddrzewem pliku.
  assert.equal(hooksSubtreeText(Object.create({ hooks: STOP_OBSERVE })), "null\n");
  // Formatowanie oryginału nie ma znaczenia: te same dane z dwóch różnie sformatowanych tekstów → ten sam tekst.
  const compact = JSON.parse('{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"http","url":"http://127.0.0.1:47823/hook/observe","timeout":5}]}]}}');
  const spaced = JSON.parse('{\n    "hooks" : {\n        "Stop" : [ { "hooks" : [ { "type" : "http",\n "url" : "http://127.0.0.1:47823/hook/observe", "timeout" : 5 } ] } ]\n    },\n    "model": "sonnet"\n}');
  assert.equal(hooksSubtreeText(compact), hooksSubtreeText(spaced));
  // Znaki spoza ASCII bez ucieczek (jak serialize w instalatorze), sterujące jako ucieczki JSON — linia zostaje jedna.
  assert.equal(hooksSubtreeText({ hooks: { Stop: "zażółć\nx" } }), '{\n  "Stop": "zażółć\\nx"\n}\n');
});

test("diff: nagłówki `<ścieżka> · hooks (teraz)` / `· hooks (po zapisie)`, bez znacznika czasu i prefiksów a/ b/", () => {
  assert.equal(DIFF_LABEL_BEFORE, "hooks (teraz)");
  assert.equal(DIFF_LABEL_AFTER, "hooks (po zapisie)");
  assert.deepEqual(hooksDiffLabels(SETTINGS), [`${SETTINGS} · hooks (teraz)`, `${SETTINGS} · hooks (po zapisie)`]);
  const diff = hooksDiff(SETTINGS, {}, { hooks: STOP_OBSERVE });
  assert.ok(diff.startsWith(HEAD), diff);
  assert.deepEqual(parse(diff).names, hooksDiffLabels(SETTINGS));
  // Nazwa ze znakiem nowej linii nie rozbija nagłówka (wszystko w jednej linii, linie ciała bez zmian).
  const odd = unifiedDiff("a\n", "b\n", "/x\n+++ y\r", "/z\u0001", 3);
  assert.equal(odd, "--- /x\\n+++ y\\r\n+++ /z\\u0001\n@@ -1 +1 @@\n-a\n+b\n");
});

test("diff: nowy plik (null → obiekt) i plik bez klucza hooks", () => {
  const want = `${HEAD}@@ -1 +1,13 @@\n-null\n${STOP_OBSERVE_LINES.map((l) => `+${l}\n`).join("")}`;
  assert.equal(hooksDiff(SETTINGS, {}, { hooks: STOP_OBSERVE }), want);
  // Plik istniał, ale bez hooks (tylko inne klucze) → ten sam diff; inne klucze nie pojawiają się nigdzie.
  assert.equal(hooksDiff(SETTINGS, { model: "opus", env: { X: "1" } }, { model: "opus", env: { X: "1" }, hooks: STOP_OBSERVE }), want);
});

test("diff: usunięcie (obiekt → null; plik utworzony przez instalator, delete) i usunięcie klucza hooks", () => {
  const want = `${HEAD}@@ -1,13 +1 @@\n${STOP_OBSERVE_LINES.map((l) => `-${l}\n`).join("")}+null\n`;
  assert.equal(hooksDiff(SETTINGS, { hooks: STOP_OBSERVE }, null), want);
  assert.equal(hooksDiff(SETTINGS, { hooks: STOP_OBSERVE, model: "opus" }, { model: "opus" }), want);
  // Puste zdarzenie zostaje (jak w Pythonie) — diff pokazuje tylko usunięte linie grupy.
  const emptied = hooksDiff(SETTINGS, { hooks: STOP_OBSERVE }, { hooks: { Stop: [] } });
  assert.equal(emptied, `${HEAD}@@ -1,13 +1,3 @@\n {\n-  "Stop": [\n${STOP_OBSERVE_LINES.slice(2, 12).map((l) => `-${l}\n`).join("")}+  "Stop": []\n }\n`);
  assert.equal(apply(hooksSubtreeText({ hooks: STOP_OBSERVE }), emptied), hooksSubtreeText({ hooks: { Stop: [] } }));
});

test("diff: bez zmian poddrzewa → pusty napis, także przy zmianach poza hooks i innym formatowaniu", () => {
  assert.equal(hooksDiff(SETTINGS, { hooks: STOP_OBSERVE }, { hooks: structuredClone(STOP_OBSERVE) }), "");
  assert.equal(hooksDiff(SETTINGS, { env: { TOKEN: "stary" }, hooks: STOP_OBSERVE }, { env: { TOKEN: "nowy" }, hooks: STOP_OBSERVE }), "");
  assert.equal(hooksDiff(SETTINGS, {}, null), "");
  assert.equal(unifiedDiff("", "", "a", "b"), "");
  assert.equal(unifiedDiff("x\ny\n", "x\ny\n", "a", "b"), "");
});

test("diff: kontekst 3 — pojedyncza zmiana w środku, na początku i na końcu", () => {
  const base = numbered(20);
  const swap = (i: number) => base.map((l, k) => (k === i - 1 ? `X${l.slice(1)}` : l));
  assert.equal(unifiedDiff(text(base), text(swap(10)), "a", "b"),
    "--- a\n+++ b\n@@ -7,7 +7,7 @@\n l07\n l08\n l09\n-l10\n+X10\n l11\n l12\n l13\n");
  assert.equal(unifiedDiff(text(base), text(swap(1)), "a", "b"), "--- a\n+++ b\n@@ -1,4 +1,4 @@\n-l01\n+X01\n l02\n l03\n l04\n");
  assert.equal(unifiedDiff(text(base), text(swap(20)), "a", "b"), "--- a\n+++ b\n@@ -17,4 +17,4 @@\n l17\n l18\n l19\n-l20\n+X20\n");
  assert.equal(DIFF_CONTEXT, 3);
});

test("diff: scalanie hunków — przerwa 6 linii przy kontekście 3 to jeden hunk, 7 linii to dwa (jak diff -U3)", () => {
  const base = numbered(20);
  const swap = (...at: number[]) => base.map((l, k) => (at.includes(k + 1) ? `X${l.slice(1)}` : l));
  const six = unifiedDiff(text(base), text(swap(5, 12)), "a", "b");
  assert.deepEqual(parse(six).hunks.map((h) => [h.aStart + 1, h.aLen, h.bStart + 1, h.bLen]), [[2, 14, 2, 14]]);
  assert.ok(six.includes("@@ -2,14 +2,14 @@\n l02\n l03\n l04\n-l05\n+X05\n l06\n l07\n l08\n l09\n l10\n l11\n-l12\n+X12\n l13\n l14\n l15\n"));
  const seven = unifiedDiff(text(base), text(swap(5, 13)), "a", "b");
  assert.equal(seven, "--- a\n+++ b\n"
    + "@@ -2,7 +2,7 @@\n l02\n l03\n l04\n-l05\n+X05\n l06\n l07\n l08\n"
    + "@@ -10,7 +10,7 @@\n l10\n l11\n l12\n-l13\n+X13\n l14\n l15\n l16\n");
  // Przy kontekście 0 zmiany w sąsiednich liniach to jeden hunk, rozdzielone jedną linią — dwa.
  assert.equal(unifiedDiff(text(base), text(swap(5, 6)), "a", "b", 0), "--- a\n+++ b\n@@ -5,2 +5,2 @@\n-l05\n-l06\n+X05\n+X06\n");
  assert.equal(unifiedDiff(text(base), text(swap(5, 7)), "a", "b", 0), "--- a\n+++ b\n@@ -5 +5 @@\n-l05\n+X05\n@@ -7 +7 @@\n-l07\n+X07\n");
});

test("diff: zakresy @@ jak GNU diff — długość 1 bez przecinka, pusty zakres -0,0 / +0,0 / -N,0", () => {
  // Wyniki `diff -U3`/`-U0` (Apple diff, FreeBSD) wpisane na sztywno.
  assert.equal(unifiedDiff("", "a\n", "e", "a"), "--- e\n+++ a\n@@ -0,0 +1 @@\n+a\n");
  assert.equal(unifiedDiff("a\n", "", "a", "e"), "--- a\n+++ e\n@@ -1 +0,0 @@\n-a\n");
  assert.equal(unifiedDiff("1\n2\n3\n", "1\n2\nX\n3\n", "t3", "t4", 0), "--- t3\n+++ t4\n@@ -2,0 +3 @@\n+X\n");
  assert.equal(unifiedDiff("1\n2\n3\n", "1\n3\n", "t3", "t2", 0), "--- t3\n+++ t2\n@@ -2 +1,0 @@\n-2\n");
  assert.equal(unifiedDiff("1\n2\n3\n", "1\n2\nX\n3\n", "t3", "t4"), "--- t3\n+++ t4\n@@ -1,3 +1,4 @@\n 1\n 2\n+X\n 3\n");
  assert.equal(unifiedDiff("a\nb\n", "c\n", "x", "y"), "--- x\n+++ y\n@@ -1,2 +1 @@\n-a\n-b\n+c\n");
  // Pusta linia kontekstu to sama spacja.
  assert.equal(unifiedDiff("\nx\n", "\ny\n", "a", "b"), "--- a\n+++ b\n@@ -1,2 +1,2 @@\n \n-x\n+y\n");
});

test("diff: brak linii `\\ No newline at end of file` — każda linia wyniku kończy się \\n", () => {
  const diff = hooksDiff(SETTINGS, { hooks: STOP_OBSERVE }, { hooks: { ...STOP_OBSERVE, SessionEnd: [] } });
  assert.ok(diff.length > 0);
  assert.ok(!diff.includes("\\ No newline"));
  assert.ok(diff.endsWith("\n"));
  assert.ok(diff.slice(0, -1).split("\n").every((l) => /^(--- |\+\+\+ |@@ |[ +-])/.test(l)));
  // Wejście bez końcowego \n (spoza hooksSubtreeText) traktowane jak z \n: ani znacznika, ani fałszywej zmiany.
  assert.equal(unifiedDiff("a\nb", "a\nb\n", "x", "y"), "");
  assert.equal(unifiedDiff("a\nb", "a\nc", "x", "y"), "--- x\n+++ y\n@@ -1,2 +1,2 @@\n a\n-b\n+c\n");
});

test("diff: migracja z Pythona zmienia jedną linię command w SessionStart, z 3 liniami kontekstu", () => {
  const launcher = "/Users/x/.modular-context/dock/dock-hook.sh";
  const python = "MC_DOCK=2 /opt/homebrew/bin/python3 /Users/x/.modular-context/dock/dock-hook.py --observe --agent claude --port 47823";
  const after = hooksObject(claudeGroups(47823, launcher));
  const before = structuredClone(after) as { SessionStart: Array<{ hooks: Array<{ command: string }> }> };
  before.SessionStart[0].hooks[0].command = python;
  const diff = hooksDiff(SETTINGS, { env: { ANTHROPIC_API_KEY: "sk-ant-api03-sekret" }, hooks: before }, { env: { ANTHROPIC_API_KEY: "sk-ant-api03-sekret" }, hooks: after });
  const { hunks } = parse(diff);
  assert.equal(hunks.length, 1);
  const at = lines(hooksSubtreeText({ hooks: before })).findIndex((l) => l.includes("dock-hook.py"));
  assert.ok(at >= 3);
  assert.deepEqual([hunks[0].aStart, hunks[0].aLen, hunks[0].bStart, hunks[0].bLen], [at - 3, 7, at - 3, 7]);
  assert.deepEqual(hunks[0].body, [
    '       "hooks": [',
    "         {",
    '           "type": "command",',
    `-          "command": ${JSON.stringify(python)},`,
    '+          "command": "MC_DOCK=2 /bin/sh /Users/x/.modular-context/dock/dock-hook.sh --observe --agent claude --port 47823",',
    '           "async": true,',
    '           "timeout": 5',
    "         }",
  ]);
  assert.ok(!diff.includes("sk-ant"));
});

test("diff: klucz env z tokenem obok hooks (plik na dysku) nie występuje w diffie — ani jako zmiana, ani jako kontekst", () => {
  const TOKEN = "sk-" + "ant-api03-RmFrZVRva2VuRG9UZXN0dURpZmZ1LTAxMjM0NTY3ODlhYmNkZWY";
  const HELPER = "gh" + "p_FakeFakeFake0123456789abcdefABCDEF12";
  const dir = mkdtempSync(join(tmpdir(), "mc-diff-"));
  try {
    const path = join(dir, "settings.json");
    // Plik użytkownika: env z tokenem bezpośrednio przed "hooks", apiKeyHelper z tokenem bezpośrednio po; własne formatowanie.
    writeFileSync(path, `{
  "env": {
    "ANTHROPIC_API_KEY": "${TOKEN}"
  },
  "hooks": {
    "Stop": [ { "hooks": [ { "type": "command", "command": "~/bin/moje-powiadomienie.sh" } ] } ]
  },
  "apiKeyHelper": "echo ${HELPER}"
}
`, { mode: 0o600 });
    const beforeText = readFileSync(path, "utf8");
    const before = JSON.parse(beforeText) as { env: unknown; hooks: Record<string, unknown[]>; apiKeyHelper: string };
    // Instalacja: nowe zdarzenie na początku i na końcu poddrzewa — zmiany przy samych granicach `hooks`.
    const ours = hooksObject(claudeGroups(47823, "/Users/x/.modular-context/dock/dock-hook.sh"));
    const after = { ...before, hooks: { PermissionRequest: ours.PermissionRequest, ...before.hooks, SessionEnd: ours.SessionEnd } };

    // Kontrola czułości: diff całego pliku (jak `difflib` w Pythonie, IH:310-316) pokazałby oba tokeny w kontekście.
    const wholeFile = unifiedDiff(beforeText, `${JSON.stringify(after, null, 2)}\n`, path, path);
    assert.ok(wholeFile.includes(TOKEN), "kontrola: diff całego pliku zawiera token env");
    assert.ok(wholeFile.includes(HELPER), "kontrola: diff całego pliku zawiera token apiKeyHelper");

    // Instalacja, odinstalowanie, usunięcie pliku, nowy plik: w każdym kierunku zero sekretów, podgląd poprawny.
    const pairs: Array<[from: unknown, to: unknown]> = [[before, after], [after, before], [after, null], [{}, after]];
    for (const [from, to] of pairs) {
      const diff = hooksDiff(path, from, to);
      assert.ok(diff.includes("/hook/decide"), "diff pokazuje nasze wpisy");
      for (const secret of [TOKEN, HELPER, "sk-ant", "ghp_", "ANTHROPIC_API_KEY", "apiKeyHelper", '"env"']) {
        assert.ok(!diff.includes(secret), `diff nie zawiera ${secret}`);
      }
      assert.equal(apply(hooksSubtreeText(from), diff), hooksSubtreeText(to));
    }
    // Zmiana tuż przy granicy poddrzewa: hunk zaczyna się od pierwszej linii `hooks` — w diffie całego pliku
    // właśnie tu kontekst sięgał do `env`.
    assert.equal(parse(hooksDiff(path, before, after)).hunks[0].aStart, 0);
    // Rotacja tokenu bez zmiany hooks → pusty diff (nic z pliku nie trafia na ekran).
    assert.equal(hooksDiff(path, before, { ...before, env: { ANTHROPIC_API_KEY: `${TOKEN}-nowy` } }), "");
    // Dokument JSON z polem diff (kontrakt --json, §2.5) też bez tokenu.
    assert.ok(!JSON.stringify({ files: [{ path, diff: hooksDiff(path, before, after) }] }).includes(TOKEN));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("diff: bezpiecznik — tablica LCS 2000 × 2000 liczona, 2001 × 2001 = jeden hunk „całość usunięta / całość dodana”", () => {
  assert.equal(DIFF_MAX_CELLS, 4_000_000);
  const make = (first: string, last: string, middle: number) => text([first, ...Array.from({ length: middle }, (_, i) => `s${i}`), last]);
  // 2000 × 2000 = DIFF_MAX_CELLS (nie więcej): LCS znajduje wspólny środek → dwa hunki, po jednej zmianie.
  const a2000 = make("x", "y", 1998);
  const b2000 = make("X", "Y", 1998);
  const atLimit = unifiedDiff(a2000, b2000, "a", "b");
  assert.deepEqual(parse(atLimit).hunks.map((h) => [h.aStart + 1, h.aLen, h.bStart + 1, h.bLen]), [[1, 4, 1, 4], [1997, 4, 1997, 4]]);
  assert.equal(changed(atLimit), 4);
  // 2001 × 2001 > DIFF_MAX_CELLS: bez tablicy LCS, cała część różniąca się w jednym hunku; podgląd nadal poprawny.
  const a2001 = make("x", "y", 1999);
  const b2001 = make("X", "Y", 1999);
  const over = unifiedDiff(a2001, b2001, "a", "b");
  const { hunks } = parse(over);
  assert.equal(hunks.length, 1);
  assert.deepEqual([hunks[0].aStart + 1, hunks[0].aLen, hunks[0].bStart + 1, hunks[0].bLen], [1, 2001, 1, 2001]);
  assert.ok(hunks[0].body.slice(0, 2001).every((l) => l[0] === "-") && hunks[0].body.slice(2001).every((l) => l[0] === "+"));
  assert.equal(apply(a2001, over), b2001);
});

test("diff: bezpiecznik dużego poddrzewa hooks — podgląd poprawny; drobna zmiana w dużym poddrzewie to zwykły hunk", () => {
  // 400 cudzych zdarzeń po ~9 linii (≈ 3600 linii poddrzewa) — anomalia, ale podgląd musi być poprawny i szybki.
  const big = (tag: string) => {
    const hooks: Record<string, unknown[]> = {};
    for (let i = 0; i < 400; i++) hooks[`Event${i}`] = [{ hooks: [{ type: "command", command: `~/bin/${tag}-${i}.sh`, timeout: 5 }] }];
    return { hooks };
  };
  const before = big("stary");
  const after = big("nowy");
  const n = lines(hooksSubtreeText(before)).length;
  assert.ok(n * n > DIFF_MAX_CELLS, `poddrzewo ${n} linii przekracza bezpiecznik`);
  const t0 = Date.now();
  const diff = hooksDiff(SETTINGS, before, after);
  assert.ok(Date.now() - t0 < 2000, "bez tablicy LCS — szybko");
  const { hunks } = parse(diff);
  assert.equal(hunks.length, 1, "jeden hunk");
  assert.equal(apply(hooksSubtreeText(before), diff), hooksSubtreeText(after));
  // Ta sama wielkość, jedna zmieniona linia: wspólny początek i koniec odcięte, bezpiecznik nie działa.
  const one = structuredClone(before) as { hooks: Record<string, Array<{ hooks: Array<{ command: string }> }>> };
  one.hooks.Event200[0].hooks[0].command = "~/bin/inny.sh";
  const small = hooksDiff(SETTINGS, before, one);
  assert.equal(parse(small).hunks.length, 1);
  assert.equal(changed(small), 2);
  assert.equal(parse(small).hunks[0].body.length, 8);
});

test("diff: context musi być nieujemną liczbą całkowitą", () => {
  for (const bad of [-1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
    assert.throws(() => unifiedDiff("a\n", "b\n", "x", "y", bad), RangeError, String(bad));
  }
  assert.equal(unifiedDiff("a\n", "b\n", "x", "y", 0), "--- x\n+++ y\n@@ -1 +1 @@\n-a\n+b\n");
});

test("diff: własność na losowych przypadkach — nałożony daje „po”, zmian minimum (n + m − 2·LCS), kontekst i scalanie poprawne", () => {
  let seed = 0x5eed1234;
  const rand = (k: number): number => { // mulberry32, stałe ziarno
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return (((t ^ (t >>> 14)) >>> 0) % k);
  };
  const alphabet = ["{", "}", "],", '"a": 1,', '"b": 2', ""];
  for (let round = 0; round < 400; round++) {
    const a = Array.from({ length: rand(25) }, () => alphabet[rand(alphabet.length)]);
    const b = rand(3) === 0
      ? Array.from({ length: rand(25) }, () => alphabet[rand(alphabet.length)])
      : a.flatMap((l) => (rand(5) === 0 ? [] : rand(6) === 0 ? [l, alphabet[rand(alphabet.length)]] : [l])); // drobne edycje
    const context = rand(5);
    const before = text(a);
    const after = text(b);
    const diff = unifiedDiff(before, after, "a", "b", context);
    const label = JSON.stringify({ a, b, context });
    assert.equal(apply(before, diff), after, label);
    assert.equal(changed(diff), a.length + b.length - 2 * lcsLength(a, b), `minimalność ${label}`);
    if (diff === "") { assert.deepEqual(a, b, label); continue; }
    const hunks = parse(diff).hunks;
    for (const [i, h] of hunks.entries()) {
      const firstChange = h.body.findIndex((l) => l[0] !== " ");
      const lastChange = h.body.length - 1 - [...h.body].reverse().findIndex((l) => l[0] !== " ");
      assert.ok(firstChange >= 0, `hunk ma zmianę ${label}`);
      // Kontekst wiodący/końcowy = context, krótszy tylko przy granicy pliku.
      assert.ok(firstChange === context || (firstChange < context && h.aStart === 0 && h.bStart === 0), `kontekst przed ${label}`);
      const trailing = h.body.length - 1 - lastChange;
      assert.ok(trailing === context || (trailing < context && h.aStart + h.aLen === a.length), `kontekst po ${label}`);
      // Wewnątrz hunka żadna seria kontekstu nie przekracza 2·context (inaczej to byłyby dwa hunki).
      let run = 0;
      for (const l of h.body.slice(firstChange, lastChange + 1)) { run = l[0] === " " ? run + 1 : 0; assert.ok(run <= 2 * context, `scalanie ${label}`); }
      // Między hunkami co najmniej jedna niepokazana linia.
      if (i > 0) assert.ok(h.aStart > hunks[i - 1].aStart + hunks[i - 1].aLen, `rozdzielenie ${label}`);
    }
  }
});
