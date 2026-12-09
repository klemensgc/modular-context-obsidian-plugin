/** Pole Codex CLI (`hasCodexInput`) na prawdziwym ekranie: bajty z PTY nagrane w sondzie (codex-cli 0.171.0, pusta sesja,
 *  ścieżka katalogu zamazana) przechodzą przez xterm tak jak w terminalu wtyczki. Ekran aktualizacji, który w sondzie
 *  przejął Enter, nigdy nie jest pustym polem. Stan po wklejce dopisany sekwencjami terminala na nagranym ekranie. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Terminal } from "@xterm/xterm";
import { hasCodexInput, hasCommanderInput, hasSingleLineClaudeInput, type TerminalInputBuffer } from "./verified-input";

const ROOT = process.env.MC_DAEMON_ROOT ?? join(__dirname, "..", "..", "..", "daemon");
const fixture = (name: string) => readFileSync(join(ROOT, "src", "core", "fixtures", name));

async function screen(bytes: Uint8Array | string, extra = ""): Promise<TerminalInputBuffer> {
  const t = new Terminal({ cols: 100, rows: 32, allowProposedApi: true, scrollback: 0 });
  await new Promise<void>((r) => t.write(bytes, r));
  if (extra) await new Promise<void>((r) => t.write(extra, r));
  return t.buffer.active as unknown as TerminalInputBuffer;
}

/** Wiersz pola (29. wiersz ekranu, liczony od 1) po wklejce: glif, tekst bez przygaszenia, kursor na końcu. */
const typed = (...rows: string[]) => rows.map((r, i) => `\x1b[${29 + i};1H\x1b[2K${i === 0 ? "› " : "  "}${r}`).join("")
  + `\x1b[${29 + rows.length};1H\x1b[2K\x1b[${28 + rows.length};${(rows[rows.length - 1].length + 3)}H`;

test("nagrany pusty ekran Codexa: puste pole; podpowiedź nie jest tekstem; edytor Claude Code go nie bierze", async () => {
  const buf = await screen(fixture("codex-tui-empty.bin"));
  assert.equal(hasCodexInput(buf, ""), true);
  assert.equal(hasCodexInput(buf, "Ask Codex to do anything"), false, "przygaszona podpowiedź to nie wpisany tekst");
  assert.equal(hasSingleLineClaudeInput(buf, ""), false);
  assert.equal(hasCommanderInput(buf, ""), false);
  // Ten sam wiersz z glifem i podpowiedzią, ale bez stopki Codexa pod spodem (np. podobny prompt powłoki): nie.
  const noFooter = await screen(fixture("codex-tui-empty.bin"), "\x1b[31;1H\x1b[2K\x1b[32;1H\x1b[2K\x1b[29;3H");
  assert.equal(hasCodexInput(noFooter, ""), false);
});

test("nagrany ekran aktualizacji (przejął Enter w sondzie): nigdy puste pole", async () => {
  const buf = await screen(fixture("codex-tui-update.bin"));
  assert.equal(hasCodexInput(buf, ""), false);
  assert.equal(hasCodexInput(buf, "1. Update now (runs `npm install -g @openai/codex`)"), false);
});

test("po wklejce: dokładnie nasz tekst (także zawinięty); cudzy, ucięty, zwinięta wklejka albo okienko pod polem — nie", async () => {
  const base = fixture("codex-tui-empty.bin");
  const one = await screen(base, typed("Reply with the single word OK."));
  assert.equal(hasCodexInput(one, "Reply with the single word OK."), true);
  assert.equal(hasCodexInput(one, ""), false, "pole z tekstem nie jest puste");
  assert.equal(hasCodexInput(one, "Reply with the single word OK"), false);
  const wrapped = await screen(base, typed("Run the tests in the core package and tell me", "which ones fail."));
  assert.equal(hasCodexInput(wrapped, "Run the tests in the core package and tell me which ones fail."), true);
  assert.equal(hasCodexInput(await screen(base, typed("[Pasted Content 1204 chars]")), "x".repeat(1204)), false);
  // Okienko (np. lista plików) między polem a pustym wierszem: pole kończy się dopiero na pustym wierszu.
  const popup = await screen(base, `${typed("Fix @src")}\x1b[30;1H\x1b[2K  src/main.ts\x1b[29;11H`);
  assert.equal(hasCodexInput(popup, "Fix @src"), false);
});

test("bez atrybutów komórek (tekst ekranu jak z Terminal.app) puste pole Codexa nie jest rozpoznane", () => {
  const rows = ["", "› Ask Codex to do anything", "", "  GPT · /tmp/w", "  ← for agents · ? for shortcuts"];
  const buf: TerminalInputBuffer = { baseY: 0, cursorY: 1, getLine: (i) => rows[i] === undefined ? undefined : { translateToString: () => rows[i] } };
  assert.equal(hasCodexInput(buf, ""), false);
});
