#!/usr/bin/env node
// Made-up data for the modularos-notes skill: a masked prompt collection (3 projects, 60 prompts, English and Polish,
// a few secrets already masked) and an empty vault, plus paths.json and the skill copied into <vault>/.claude/skills/.
// No real sessions are read. Usage: node gen-notes-skill-fixture.mjs <empty dir> [--skill <skill source dir>]
import { cpSync, mkdirSync, writeFileSync, chmodSync } from "node:fs";
import { join, resolve } from "node:path";

const DAY = 86_400_000;
const P = {
  "harbor-api": [
    "Add rate limiting to the /orders endpoint. Keep the existing tests green and do not touch the database schema.",
    "Before you change anything, read docs/ARCHITECTURE.md and tell me the plan in 5 bullets.",
    "Run the full test suite and show me only the failures, no summary.",
    "Rename OrderService to OrdersService everywhere. Do it in one commit, message starting with Refactor:.",
    "Use this key for the staging deploy: [redacted:openai-key] and never write it to a file.",
    "Why is the p95 latency worse after yesterday's change? Find the cause before proposing a fix.",
    "Do not push to main. Open a PR and stop there.",
    "Write a migration for the new column, but ask me before running it on staging.",
    "Short answer please: which file owns the retry logic?",
    "We decided to keep Postgres instead of moving to DynamoDB. Write that down in the ADR folder with the reason: team knows it, cost is predictable.",
    "Add a test first that reproduces the bug, then fix it.",
    "The CI token is [redacted:github-token], use the secret store, not the env file.",
    "Check the logs from the last deploy and tell me if anything is red.",
    "Remove the dead feature flags, but list them for me first.",
    "Please explain the change like I am reviewing it on my phone: 3 lines max.",
    "Keep functions under 40 lines; split if longer.",
    "Do not add new dependencies without asking.",
    "Bump the API version only when the contract changes.",
    "Compare the two caching options and recommend one. I decide.",
    "Stop and ask if the plan needs more than 5 files changed.",
  ],
  "sklep-front": [
    "Zrób nowy przycisk Kup teraz na karcie produktu, styl jak w design systemie, bez nowych kolorów.",
    "Najpierw pokaż mi zrzut ekranu na telefonie, potem desktop.",
    "Teksty w interfejsie po angielsku, komentarze w kodzie mogą być po polsku.",
    "Nie ruszaj koszyka, tylko karta produktu.",
    "Sprawdź kontrast przycisku, ma przejść WCAG AA.",
    "Hasło do panelu testowego: [redacted:password] — nie zapisuj go nigdzie.",
    "Zdecydowaliśmy: zostajemy przy Astro, nie przechodzimy na Next. Powód: szybsze strony i prostszy hosting.",
    "Zanim skończysz, uruchom lint i testy wizualne.",
    "Krótko: co zmieniłeś i dlaczego, w trzech punktach.",
    "Nie używaj lewego paska akcentu przy kartach, nie lubię tego.",
    "Animacje minimalne, maksymalnie 200 ms.",
    "Popraw literówki w stopce i nic więcej.",
    "Dodaj test e2e dla ścieżki zakupu.",
    "Jeśli nie wiesz, jaki ma być tekst, zapytaj mnie zamiast wymyślać.",
    "Porównaj dwa warianty nagłówka i zostaw mi wybór.",
    "Obrazki tylko w webp i z wymiarami.",
    "Nie publikuj na produkcję bez mojej zgody.",
    "Sprawdź, czy strona działa bez JavaScriptu.",
    "Zrób to w osobnej gałęzi i otwórz PR z opisem po polsku.",
    "Pokaż różnicę przed zapisaniem.",
  ],
  "notes-tools": [
    "Write a small script that renames my notes to kebab-case. Dry run first.",
    "Never delete files; move them to an archive folder instead.",
    "Use plain Markdown, no HTML in notes.",
    "Summarize this meeting transcript into decisions and next steps only.",
    "The webhook URL is hooks.slack.com/services/[redacted:slack-webhook], do not paste it in notes.",
    "Dates in ISO format, always.",
    "Ask me before you create a new folder.",
    "Keep the index file under 8 KB.",
    "Prefer one file per decision.",
    "When unsure about a name, check the people folder; do not guess.",
    "Write the commit message in English, imperative mood.",
    "Show me the plan, wait for my ok, then do it.",
    "Translate this note to English but keep the Polish names.",
    "Do not invent numbers; link to the source instead.",
    "Group tasks by project, not by date.",
    "Merge duplicate notes, keep the older file name.",
    "I review on Fridays; prepare a short list of what changed.",
    "Use tables only when there are more than 3 columns.",
    "No emojis in notes.",
    "Archive anything older than 90 days that nobody edited.",
  ],
};

export function generate(dir, { skill, now = Date.UTC(2026, 10, 18, 9) } = {}) {
  const root = resolve(dir);
  const prompts = join(root, "autopilot", "prompts"), vault = join(root, "autopilot", "vault");
  mkdirSync(prompts, { recursive: true, mode: 0o700 }); mkdirSync(vault, { recursive: true, mode: 0o700 });
  const byMonth = new Map();
  let n = 0;
  for (const [project, list] of Object.entries(P)) {
    list.forEach((text, i) => {
      const at = now - (list.length - i) * DAY * 1.5 - n * 60_000;
      const e = { at, src: i % 4 === 3 ? "codex" : "claude", project, sid: `s-${project}-${Math.floor(i / 4)}`, kind: "prompt", text, chars: text.length, h: `p${String(++n).padStart(3, "0")}` };
      const m = new Date(at).toISOString().slice(0, 7);
      byMonth.set(m, [...(byMonth.get(m) ?? []), JSON.stringify(e)]);
    });
  }
  for (const [m, lines] of byMonth) writeFileSync(join(prompts, `prompts-${m}.jsonl`), lines.join("\n") + "\n", { mode: 0o600 });
  let skillDir = null;
  if (skill) {
    skillDir = join(vault, ".claude", "skills", "modularos-notes");
    cpSync(skill, skillDir, { recursive: true });
    writeFileSync(join(skillDir, "paths.json"), JSON.stringify({ v: 1, vault, prompts, node: process.execPath }, null, 2) + "\n", { mode: 0o600 });
    chmodSync(join(skillDir, "paths.json"), 0o600);
  }
  return { root, prompts, vault, skillDir, count: n };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const dir = process.argv[2];
  if (!dir) { process.stderr.write("usage: gen-notes-skill-fixture.mjs <dir> [--skill <dir>]\n"); process.exit(64); }
  const i = process.argv.indexOf("--skill");
  process.stdout.write(JSON.stringify(generate(dir, i > 0 ? { skill: process.argv[i + 1] } : {}), null, 2) + "\n");
}
