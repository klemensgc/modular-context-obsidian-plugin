/** Ustawienia › Voice, wiersz „Keep a work journal”: zdanie pod nim mówi prawdę o tym, dokąd idą wpisy. Rozmowa
 *  z Glauką wkłada wpisy dziennika do wejścia modelu (`buildGlaukaInput`), więc zdanie nie może obiecywać, że nic nie
 *  opuszcza Maca, i ma powiedzieć, że wpisy idą do modelu. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { buildGlaukaInput } from "./glauka-context";
import { normalizeEntry, type JournalEntry } from "./journal";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const pane = join(root, "../../..", "apps/macos/Sources/MOCore/Keys/VoicePane.swift");

test("dziennik pracy: wpis idzie do wejścia modelu, a zdanie w Ustawieniach to mówi", (t) => {
  if (!existsSync(pane)) return t.skip("brak drzewa aplikacji obok pakietu");
  const sub = /journalSub = "([^"]*)"/.exec(readFileSync(pane, "utf8"))?.[1] ?? "";
  assert.ok(sub.length > 0, "brak journalSub w VoicePane.swift");
  const at = Date.parse("2030-01-15T10:00:00+01:00");
  const e = normalizeEntry({ at, kind: "prompt", sid: "s1", agent: "Invoices", project: "billing",
    text: "JOURNAL-MARK-7731: fix the VAT rounding in src/totals.ts" } as any)! as JournalEntry;
  const input = buildGlaukaInput({ message: "What did we do today?", lang: "en",
    hint: { intent: "done", days: ["2030-01-15"], agentIds: [], followup: false } as any,
    nowMs: at + 3_600_000, tz: "Europe/Warsaw", today: "2030-01-15", weekday: 2, rows: [], pointed: [],
    days: [{ day: "2030-01-15", state: "ok", entries: [e] }], includeJournal: true,
    agentLogs: [{ agentId: "p:0:1", name: "Invoices", entries: [e] }], thread: null });
  assert.ok(JSON.stringify(input).includes("JOURNAL-MARK-7731"), "wpis dziennika nie trafił do wejścia modelu: test nie sprawdza już tego, co miał");
  assert.ok(!/nothing leaves/i.test(sub), `zdanie obiecuje, że nic nie opuszcza Maca: ${sub}`);
  assert.match(sub, /model/i, `zdanie nie mówi, że wpisy idą do modelu: ${sub}`);
});
