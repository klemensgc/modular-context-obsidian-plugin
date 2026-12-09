/** WP1-D1 (spec D1 v2 §5.2–5.3, §7.4; K0-17, K0-21a): stałe i reguły tekstu zadań `POST /api/tasks`. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  CAPTURE_NAME_RE, CLIENT_ID_RE, PROJECT_ID_RE, SID_RE, TASK_ID_RE, TASK_TITLE_MAX, taskTitleOf,
} from "./text-rules";

const cp = (...codes: number[]) => String.fromCodePoint(...codes);
const LRM = cp(0x200e);
const RLO = cp(0x202e);
const LS = cp(0x2028);
const NEL = cp(0x85);
const BEL = cp(0x07);
const ELLIPSIS = cp(0x2026);
const len = (s: string) => Array.from(s).length;

test("taskTitleOf: pierwsza linia z treścią, CRLF/CR/LS/NEL jako granice, białe znaki zwinięte", () => {
  assert.equal(TASK_TITLE_MAX, 48);
  assert.equal(taskTitleOf("Popraw literówkę"), "Popraw literówkę");
  assert.equal(taskTitleOf("Pierwsza linia\nDruga linia"), "Pierwsza linia");
  assert.equal(taskTitleOf("\n \n  Tytuł  \nreszta"), "Tytuł");
  assert.equal(taskTitleOf("a\r\nb"), "a");
  assert.equal(taskTitleOf("a\rb"), "a");
  assert.equal(taskTitleOf(`a${LS}b`), "a");
  assert.equal(taskTitleOf(`a${NEL}b`), "a");
  assert.equal(taskTitleOf("a\t\tb   c"), "a b c");
});

test("taskTitleOf: znaki sterujące → spacja, znaki kierunku tekstu usunięte, tekst bez znaków widocznych → pusty", () => {
  assert.equal(taskTitleOf(`a${BEL}b`), "a b");
  assert.equal(taskTitleOf(`ab${LRM}c`), "abc");
  assert.equal(taskTitleOf(`zadanie ${RLO}gpj.exe`), "zadanie gpj.exe");
  assert.equal(taskTitleOf(""), "");
  assert.equal(taskTitleOf(" \n\t\n "), "");
  assert.equal(taskTitleOf(`${LRM}${RLO}`), "");
  assert.equal(taskTitleOf(`${LRM}\nDruga`), "Druga", "linia z samymi znakami kierunku nie jest treścią");
});

test("taskTitleOf: ≤48 punktów kodowych; cięcie na granicy słowa z „…”, bez przecinka na końcu, bez rozcinania emoji", () => {
  const example = "Popraw literówkę w nagłówku strony głównej i sprawdź, czy build przechodzi";
  const title = taskTitleOf(example);
  assert.equal(title, `Popraw literówkę w nagłówku strony głównej i${ELLIPSIS}`);
  assert.ok(len(title) <= TASK_TITLE_MAX);
  const exact = "x".repeat(48);
  assert.equal(taskTitleOf(exact), exact, "dokładnie 48 → bez zmian");
  assert.equal(taskTitleOf("x".repeat(49)), `${"x".repeat(47)}${ELLIPSIS}`, "jedno długie słowo → cięcie w środku");
  assert.equal(taskTitleOf(`${"x".repeat(47)} reszta`), `${"x".repeat(47)}${ELLIPSIS}`, "spacja dokładnie na granicy");
  assert.equal(taskTitleOf(`${"x".repeat(40)} abcd, efghijkl mnop`), `${"x".repeat(40)} abcd${ELLIPSIS}`, "przecinek przed „…” znika");
  assert.equal(taskTitleOf(`ab ${"y".repeat(60)}`), `ab ${"y".repeat(44)}${ELLIPSIS}`, "spacja zbyt wcześnie → cięcie w słowie");
  const emoji = "😀".repeat(60);
  assert.equal(taskTitleOf(emoji), `${"😀".repeat(47)}${ELLIPSIS}`);
  assert.equal(taskTitleOf("-".repeat(60)), `${"-".repeat(47)}${ELLIPSIS}`, "same znaki końcówki → twarde cięcie zamiast pustego");
  for (let n = 40; n <= 120; n += 7) {
    const s = Array.from({ length: n }, (_, i) => (i % 9 === 8 ? " " : "ą")).join("");
    assert.ok(len(taskTitleOf(s)) <= TASK_TITLE_MAX, `n=${n}`);
  }
});

test("CLIENT_ID_RE (K0-17): 16–64 znaki [A-Za-z0-9_-]", () => {
  assert.equal(CLIENT_ID_RE.test("k7Qm2xP9aZt4LwB1"), true);
  assert.equal(CLIENT_ID_RE.test("a".repeat(64)), true);
  assert.equal(CLIENT_ID_RE.test("ab_-CD12".repeat(2)), true);
  for (const bad of ["a".repeat(15), "a".repeat(65), "k7Qm2xP9aZt4LwB1.", "k7Qm2xP9 aZt4LwB1", "k7Qm2xP9+aZt4LwB1", `${"a".repeat(16)}\n`, ""]) {
    assert.equal(CLIENT_ID_RE.test(bad), false, JSON.stringify(bad));
  }
});

test("PROJECT_ID_RE, TASK_ID_RE: p_/t_ + 8 hex małymi literami", () => {
  assert.equal(PROJECT_ID_RE.test("p_3f9a1c2b"), true);
  assert.equal(TASK_ID_RE.test("t_9c1e5a7f"), true);
  for (const bad of ["p_3F9A1C2B", "p_3f9a1c2", "p_3f9a1c2b0", "x_3f9a1c2b", "p-3f9a1c2b", "t_9c1e5a7f"]) assert.equal(PROJECT_ID_RE.test(bad), false, bad);
  for (const bad of ["t_9C1E5A7F", "t_9c1e5a7", "p_9c1e5a7f", "t_9c1e5a7fz"]) assert.equal(TASK_ID_RE.test(bad), false, bad);
});

test("SID_RE: UUID (jak UUID_RE w dock-server.ts), bez nawiasów i znaków na końcu", () => {
  assert.equal(SID_RE.test("0b6f6a0e-8a3c-4c1e-9f55-2a4b7d1e9c3a"), true);
  assert.equal(SID_RE.test("0B6F6A0E-8A3C-4C1E-9F55-2A4B7D1E9C3A"), true);
  for (const bad of ["0b6f6a0e8a3c4c1e9f552a4b7d1e9c3a", "{0b6f6a0e-8a3c-4c1e-9f55-2a4b7d1e9c3a}", "0b6f6a0e-8a3c-4c1e-9f55-2a4b7d1e9c3a\n", "--resume", ""]) {
    assert.equal(SID_RE.test(bad), false, JSON.stringify(bad));
  }
});

test("wyrażenia bez flag g/y: wielokrotne test() daje ten sam wynik (wspólne obiekty modułu)", () => {
  for (const re of [CAPTURE_NAME_RE, CLIENT_ID_RE, PROJECT_ID_RE, TASK_ID_RE, SID_RE]) {
    assert.ok(!re.global && !re.sticky, re.source);
  }
  assert.equal(CAPTURE_NAME_RE.test("20261025-213512-k3f9qz") && CAPTURE_NAME_RE.test("20261025-213512-k3f9qz"), true);
});
