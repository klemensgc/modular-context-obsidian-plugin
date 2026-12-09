/** PluginDockHost i sesja Codexa: prawdziwy bufor xterm z bajtami nagranymi w sondzie (pusta sesja codex-cli 0.171.0),
 *  wpisanie jako wklejka w nawiasach i Enter tylko wtedy, gdy pole Codexa pokazuje dokładnie nasz tekst. Atrapa Codexa
 *  rysuje pole po wklejce tak, jak robi to TUI (glif, tekst, kursor na końcu). */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { Terminal } from "@xterm/xterm";
import type { TerminalInputBuffer } from "@mc/shared";
import { PluginDockHost, type HostSessionLike, type HostTrackerLike, type HostViewLike } from "./dock-host";

const EMPTY = readFileSync(resolve(process.cwd(), "..", "daemon", "src", "core", "fixtures", "codex-tui-empty.bin"));
const UPDATE = readFileSync(resolve(process.cwd(), "..", "daemon", "src", "core", "fixtures", "codex-tui-update.bin"));
const write = (t: Terminal, d: string | Uint8Array) => new Promise<void>((r) => t.write(d, r));

/** Terminal z TUI Codexa: wklejka rysuje się w polu (albo jako zwinięta wklejka), Enter czyści pole. */
class CodexSession implements HostSessionLike {
  name = "codex"; destroyed = false; cwd = "/v"; skillName = null; glyph = "circle"; _lastStdoutAt = 1; _dockInputRevision = 0;
  claudeSessionId = null; _claudeLaunchAt = null;
  writes: string[] = [];
  /** Jak Codex pokazuje długą wklejkę: zwinięta w znacznik zamiast tekstu. */
  collapse = false;
  term = new Terminal({ cols: 100, rows: 32, allowProposedApi: true, scrollback: 0 });
  terminal = { buffer: { get active() { return null as unknown as TerminalInputBuffer; } } };
  process: { pid: number; stdin: { writable: boolean; write(d: string, cb?: (e?: Error | null) => void): boolean } };
  constructor(public id: number) {
    const self = this;
    Object.defineProperty(this.terminal.buffer, "active", { get: () => self.term.buffer.active as unknown as TerminalInputBuffer });
    this.process = { pid: 100 + id, stdin: { writable: true, write(d, cb) {
      self.writes.push(d);
      const text = d.replace(/^\x1b\[200~|\x1b\[201~$/g, "");
      const shown = self.collapse ? `[Pasted Content ${text.length} chars]` : text;
      const draw = d === "\r" ? "\x1b[29;1H\x1b[2K› \x1b[2mAsk Codex to do anything\x1b[22m\x1b[29;3H" : `\x1b[29;1H\x1b[2K› ${shown}\x1b[29;${shown.length + 3}H`;
      void write(self.term, draw).then(() => cb?.(null));
      return true;
    } } };
  }
}

class View implements HostViewLike<CodexSession> {
  aiProvider: "claude" | "codex" = "codex";
  activeSession: CodexSession | null;
  tracker = null;
  constructor(public viewNo: number, public sessions: CodexSession[]) { this.activeSession = sessions[0] ?? null; }
  createSession() { return null; }
  buildAgentCmd() { return ""; }
  buildSpawnCmd() { return ""; }
  switchTo() { /* nic */ }
}

function host(session: CodexSession) {
  const tracker: HostTrackerLike<CodexSession> = { getTracked: () => undefined, getStatus: () => undefined, dismiss: () => undefined, readRecentLines: () => [] };
  const view = new View(1, [session]);
  return new PluginDockHost<CodexSession, View, string>({
    vaultPath: "/v", leaves: () => [{ leaf: "l", view }], ensureLeaf: async () => undefined, revealLeaf: () => undefined,
    tracker: () => tracker, glyph: () => "", bringAppToFront: () => undefined, echoMs: 20, pid: 42, instanceId: "i1",
  });
}

const TERM = "obsidian:i1:1:1";
const TEXT = "Run the tests and tell me which fail.";

test("Codex: puste pole z nagranego ekranu → wklejka, pole pokazuje nasz tekst → jeden Enter; fakt mówi, że pole puste", async () => {
  const s = new CodexSession(1);
  await write(s.term, EMPTY);
  const h = host(s);
  assert.equal(h.terminal(TERM)?.editorEmpty, true, "puste pole Codexa liczy się jako pusty edytor");
  const typed = await h.typeText({ termId: TERM, text: TEXT, mode: "commander", inputRev: 0, ptyPid: 101, agent: "codex" });
  assert.equal(typed.ok, true);
  assert.deepEqual(await h.submit(TERM, (typed as { token: string }).token), { ok: true });
  assert.deepEqual(s.writes, [`\x1b[200~${TEXT}\x1b[201~`, "\r"]);
});

test("Codex: zwinięta wklejka albo pole Claude Code zamiast Codexa → bez Entera; ekran aktualizacji → nic nie wpisane", async () => {
  const s = new CodexSession(1);
  await write(s.term, EMPTY);
  s.collapse = true;
  const h = host(s);
  const typed = await h.typeText({ termId: TERM, text: TEXT, mode: "commander", inputRev: 0, ptyPid: 101, agent: "codex" });
  assert.equal(typed.ok, true);
  assert.deepEqual(await h.submit(TERM, (typed as { token: string }).token), { ok: false, reason: "not-ready" });
  assert.equal(s.writes.filter((w) => w === "\r").length, 0, "tekst zostaje w polu, Enter nie pada");
  // Ekran aktualizacji Codexa (w sondzie przejął Enter): ani wklejki, ani Entera.
  const u = new CodexSession(1);
  await write(u.term, UPDATE);
  const hu = host(u);
  assert.equal(hu.terminal(TERM)?.editorEmpty, false);
  assert.deepEqual(await hu.typeText({ termId: TERM, text: TEXT, mode: "commander", inputRev: 0, ptyPid: 101, agent: "codex" }), { ok: false, reason: "not-ready" });
  assert.deepEqual(u.writes, []);
  // Pole Codexa z prośbą jak do Claude Code (bez `agent`): host sprawdza edytor Claude, więc nic nie wpisuje.
  const c = new CodexSession(1);
  await write(c.term, EMPTY);
  assert.deepEqual(await host(c).typeText({ termId: TERM, text: TEXT, mode: "commander", inputRev: 0, ptyPid: 101 }), { ok: false, reason: "not-ready" });
  assert.deepEqual(c.writes, []);
});
