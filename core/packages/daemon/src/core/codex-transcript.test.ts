/** Czytnik pliku sesji Codexa na oczyszczonym nagranym zapisie (`fixtures/codex-rollout-sample.jsonl`, codex-cli 0.165.0):
 *  do skrótu idą tylko wiadomości człowieka (`user.text`) i odpowiedzi agenta; wstrzyknięty kontekst, pola konta,
 *  zatwierdzone polecenia i limity planu nigdy. Plik z dysku: dowiązanie, potok nazwany, plik ponad okno, linia ponad
 *  limit. Sędzia na atrapie CLI: karta Codexa ze swoim identyfikatorem i kursorem, który przeżywa restart usługi. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { appendFileSync, chmodSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readCodexIncrement } from "./codex-transcript";
import { AgentJudge } from "./judge";
import { CardStore, cardId } from "./agent-card";
import { ACCOUNT, AGENTS_MD, APPROVED, INJECTED, USER_ID, rolloutLines } from "../testing/codex-rollout";

const box = () => mkdtempSync(join(tmpdir(), "mc-codex-tr-"));

test("nagrany zapis: wiadomość człowieka i odpowiedź agenta; kontekst wstrzyknięty, konto i limity planu nie", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  writeFileSync(file, rolloutLines().join("\n") + "\n");
  const inc = (await readCodexIncrement(file, null))!;
  assert.ok(inc);
  assert.match(inc.text, /USER: Reply with the single word OK\./);
  assert.match(inc.text, /AGENT: OK$/);
  assert.equal(inc.prompts, 1);
  assert.equal(inc.firstPrompt, "Reply with the single word OK.");
  assert.equal(inc.model, "gpt-6.1-terra");
  assert.equal(inc.to, statSync(file).size);
  const all = JSON.stringify(inc);
  for (const bad of [INJECTED, ACCOUNT, USER_ID, APPROVED, AGENTS_MD, "secret-place", "rate_limits", "used_percent", "<redacted", "environment_context"]) {
    assert.ok(!all.includes(bad), `nie wychodzi: ${bad}`);
  }
});

test("koniec tury bez odpowiedzi w response_item: tekst agenta z task_complete.last_agent_message, raz", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  writeFileSync(file, rolloutLines({ answer: "Tests pass on main.", withAssistant: false }).join("\n") + "\n");
  const inc = (await readCodexIncrement(file, null))!;
  assert.equal(inc.text.match(/AGENT: Tests pass on main\./g)?.length, 1);
  // Z odpowiedzią w response_item ta sama treść z task_complete nie dubluje się.
  writeFileSync(file, rolloutLines({ answer: "Tests pass on main." }).join("\n") + "\n");
  assert.equal((await readCodexIncrement(file, null))!.text.match(/AGENT:/g)?.length, 1);
});

test("kursor: druga tura czytana od kursora; niedokończona linia zostaje na następny raz", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  writeFileSync(file, rolloutLines().join("\n") + "\n");
  const first = (await readCodexIncrement(file, null))!;
  const turn2 = rolloutLines({ prompt: "Now run the dock tests", answer: "Dock tests pass." }).filter((l) => /"type":"(?:event_msg|response_item)"/.test(l) && !/session_meta|additional_tools/.test(l));
  const half = turn2.join("\n") + "\n" + turn2[0].slice(0, 20);
  appendFileSync(file, half);
  const second = (await readCodexIncrement(file, { ino: first.ino, offset: first.to }))!;
  assert.equal(second.reset, false);
  assert.equal(second.prompts, 1);
  assert.match(second.text, /USER: Now run the dock tests/);
  assert.doesNotMatch(second.text, /single word OK/);
  assert.equal(second.to, statSync(file).size - 20, "ucięta linia nie jest czytana");
});

test("plik z dysku: dowiązanie i potok nazwany = null bez zawieszenia; plik ponad okno od ogona; linia ponad limit pominięta", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  writeFileSync(file, rolloutLines().join("\n") + "\n");
  const link = join(dir, "rollout-link.jsonl");
  symlinkSync(file, link);
  assert.equal(await readCodexIncrement(link, null), null, "dowiązanie");
  const fifo = join(dir, "rollout-fifo.jsonl");
  execFileSync("mkfifo", [fifo]);
  assert.equal(await readCodexIncrement(fifo, null), null, "potok nazwany");
  assert.equal(await readCodexIncrement(dir, null), null, "katalog");
  // Okno 2 KB: czyta tylko ogon, pierwsza (ucięta) linia odpada, pierwsza wiadomość z początku pliku.
  const tail = (await readCodexIncrement(file, null, 8000, { windowBytes: 2048 }))!;
  assert.equal(tail.reset, true);
  assert.ok(tail.from > 0 && statSync(file).size - tail.from <= 2048);
  assert.equal(tail.firstPrompt, "Reply with the single word OK.");
  assert.doesNotMatch(tail.text, /USER:/, "wiadomość człowieka leży przed oknem");
  // Linia dłuższa niż limit: pominięta bez parsowania (wiadomość człowieka w niej nie istnieje dla skrótu).
  const long = rolloutLines({ prompt: "y".repeat(3000) });
  writeFileSync(file, long.join("\n") + "\n");
  const cut = (await readCodexIncrement(file, null, 8000, { lineMax: 2048 }))!;
  assert.equal(cut.prompts, 0);
  assert.match(cut.text, /AGENT: OK/);
});

test("sekret w wiadomości człowieka = przyrost oznaczony (karta z samych faktów)", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  const key = "sk-ant-" + "api03-" + "Q".repeat(40);
  writeFileSync(file, rolloutLines({ prompt: `use ${key} for the call` }).join("\n") + "\n");
  assert.equal((await readCodexIncrement(file, null))!.secret, true);
  // Druga tura czytana od kursora (bez pierwszej wiadomości z głowy pliku), klucz za 800 znakami tekstu.
  writeFileSync(file, rolloutLines().join("\n") + "\n");
  const first = (await readCodexIncrement(file, null))!;
  assert.equal(first.secret, false);
  const turn2 = rolloutLines({ prompt: `${"x".repeat(800)} ${key}`, answer: "Done." })
    .filter((l) => /"type":"(?:event_msg|response_item)"/.test(l) && !/session_meta|additional_tools/.test(l));
  appendFileSync(file, turn2.join("\n") + "\n");
  const second = (await readCodexIncrement(file, { ino: first.ino, offset: first.to }))!;
  assert.equal(second.reset, false);
  assert.equal(second.secret, true, "sekret w drugiej turze");
  // Klucz tylko w odpowiedzi agenta (za 700 znakami), wiadomość człowieka czysta.
  writeFileSync(file, rolloutLines({ answer: `${"y".repeat(700)} ${key}` }).join("\n") + "\n");
  assert.equal((await readCodexIncrement(file, null))!.secret, true, "sekret w odpowiedzi agenta");
});

/** Atrapa CLI sędziego: zapisuje payload ze stdin i oddaje nagrany werdykt; prawdziwy claude nie startuje. */
function fakeJudge(dir: string, out: Record<string, unknown>): string {
  const bin = join(dir, "claude");
  writeFileSync(join(dir, "out.json"), JSON.stringify({ structured_output: out }));
  writeFileSync(bin, `#!/bin/sh\ncat > "${dir}/payload-$$.txt"\ncat "${dir}/out.json"\n`);
  chmodSync(bin, 0o755);
  return bin;
}
const payloads = (dir: string) => readdirSync(dir).filter((f) => f.startsWith("payload-")).sort((a, b) => statSync(join(dir, a)).mtimeMs - statSync(join(dir, b)).mtimeMs)
  .map((f) => readFileSync(join(dir, f), "utf8"));
async function until(check: () => boolean | Promise<boolean>, ms = 20_000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await new Promise((r) => setTimeout(r, 15)); }
  assert.fail("warunek nie spełniony w czasie");
}

test("sędzia, sesja Codexa: karta codex z kursorem; po restarcie usługi czyta tylko nową turę", async (t) => {
  const dir = box();
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "rollout-x.jsonl");
  writeFileSync(file, rolloutLines().join("\n") + "\n");
  const bin = fakeJudge(dir, { kind: "done_verified", topic: "Codex reply check", goal: "Reply OK", done: ["Replied OK"], now: "Replied OK.", wants: "", nudge: "" });
  const cards = new CardStore(join(dir, "cards"));
  const sid = "019a0000-1111-7222-8333-444455556666";
  const want = (j: AgentJudge, sig: string) => j.want({ sid, sig, cwd: "/Users/x/projects/app", facts: "Codex session", screen: () => "", priority: 1, provider: "codex", transcript: file });
  const j1 = new AgentJudge(bin, join(dir, "cache.json"), 60, 2, { cards, dir: join(dir, "judge"), isPrivate: () => false });
  want(j1, "1");
  const id = cardId("codex", sid);
  assert.notEqual(id, cardId("claude", sid));
  await until(async () => (await new CardStore(join(dir, "cards")).get(id)) !== null);
  const c1 = (await new CardStore(join(dir, "cards")).get(id))!;
  assert.equal(c1.provider, "codex");
  assert.equal(c1.topic, "Codex reply check");
  assert.equal(c1.cursor?.offset, statSync(file).size);
  assert.equal(c1.model, "gpt-6.1-terra");
  j1.stop();
  const p1 = payloads(dir)[0];
  assert.match(p1, /USER: Reply with the single word OK\./);
  for (const bad of [INJECTED, ACCOUNT, USER_ID, APPROVED, AGENTS_MD, "secret-place"]) assert.ok(!p1.includes(bad), `payload bez: ${bad}`);
  // Restart: nowa instancja sędziego i nowy magazyn kart z tego samego katalogu.
  const turn2 = rolloutLines({ prompt: "Now run the dock tests", answer: "Dock tests pass." }).filter((l) => !/session_meta|additional_tools|world_state/.test(l));
  appendFileSync(file, turn2.join("\n") + "\n");
  const j2 = new AgentJudge(bin, join(dir, "cache2.json"), 60, 2, { cards: new CardStore(join(dir, "cards")), dir: join(dir, "judge"), isPrivate: () => false });
  t.after(() => j2.stop());
  want(j2, "2");
  await until(() => j2.get(sid)?.sig === "2");
  const p2 = payloads(dir)[1];
  assert.match(p2, /CONVERSATION SINCE YOUR LAST READ/);
  assert.match(p2, /USER: Now run the dock tests/);
  assert.doesNotMatch(p2, /single word OK/, "pierwsza tura nie wraca po restarcie");
});
