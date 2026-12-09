/** Wspólna atrapa trybu kart (testy `core/kropki-karty.test.ts` i migawki kadrów wcięcia): jeden widok wtyczki z pięcioma
 *  kartami w dwóch tabach — praca, sama powłoka, bezczynna od 3 godzin, pytanie, koniec — oraz dwóch agentów spoza
 *  wtyczki (Terminal z pytaniem, sesja w tle). `collision` dokłada dwie sesje z Terminala w tym samym folderze. */
import { agent, baseFixture, transcript, VAULT, NOW } from "./fixtures";
import type { DockFixture } from "./legacy-collect";

export const sid = (n: number) => `bbbbbbbb-1111-4222-8333-${String(n).padStart(12, "0")}`;
export const [A, B, C, D, E, F, G, H] = [1, 2, 3, 4, 5, 6, 7, 8].map(sid);
const MAIN = { id: "main", name: "Main", order: 0 };
const DOCS = { id: "t_aaaaaaa1", name: "Docs", order: 1 };
const HOUR = 3_600_000;

export function cardsFixture(opts: { collision?: boolean } = {}): DockFixture {
  const working = { status: "working" as const, reason: null, lastActivityAt: NOW - 1_000, stateChangedAt: NOW - 60_000 };
  const repo = "/Users/x/projects/modular-context";
  const f = baseFixture("kropki-karty", {
    master: { judge: false, nudges: false },
    claude: [
      agent({ sessionId: A, status: "busy", state: "working", cwd: VAULT }),
      agent({ sessionId: B, status: "idle", state: "done", cwd: VAULT }),
      agent({ sessionId: C, status: "waiting", state: "blocked", waitingFor: "input", cwd: VAULT }),
      agent({ sessionId: E, status: "idle", state: "done", cwd: VAULT }),
      // Spoza wtyczki: Terminal z pytaniem i sesja w tle.
      agent({ sessionId: D, pid: 2001, status: "waiting", state: "blocked", waitingFor: "input", cwd: "/Users/x/projects/api" }),
      agent({ sessionId: F, pid: 2002, kind: "background", status: "busy", state: "working", cwd: VAULT, shortId: "1a2b3c4d" }),
    ],
    transcripts: {
      [A]: transcript({ mtime: NOW - 1_000, firstUser: "Review the deck", lastTool: "Edit deck.md", lastUserAt: NOW - 60_000, turns: 3, lastEvent: "tool" }),
      // Bezczynna od 3 godzin: bez trybu kart zeszłaby z listy głównej po ciszy.
      [B]: transcript({ mtime: NOW - 3 * HOUR, firstUser: "Write the release notes", lastAssistant: "Done.", turns: 4, lastEvent: "assistant-text" }),
      [C]: transcript({ mtime: NOW - 60_000, firstUser: "Plan the docs", question: "Which section first?", lastAssistant: "Which section first?", turns: 2, lastEvent: "assistant-text" }),
      [E]: transcript({ mtime: NOW - 120_000, firstUser: "Copy for the site", lastAssistant: "Ready.", turns: 2, lastEvent: "assistant-text" }),
      [D]: transcript({ mtime: NOW - 60_000, firstUser: "Add pagination", question: "Page size 20 or 50?", lastAssistant: "Page size 20 or 50?", turns: 2, lastEvent: "assistant-text" }),
      [F]: transcript({ mtime: NOW - 2_000, firstUser: "Nightly sync", lastTool: "Read notes.md", lastUserAt: NOW - 900_000, turns: 5, lastEvent: "tool" }),
    },
    hosts: { 2001: { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys004", chain: [2001, 2000, 1999] } },
    // Kolejność w panelu: pozycje 1–5; taby Main (0) i Docs (1). Numery terminali celowo nie idą po kolei.
    views: [{ viewNo: 1, active: 3, sessions: [
      { id: 3, pid: 103, cwd: VAULT, name: "Deck review", claudeSessionId: A, tracker: working, tab: MAIN },
      { id: 1, pid: 101, cwd: VAULT, name: "zsh 469", lastLine: "~/vault %", tab: MAIN },
      { id: 7, pid: 107, cwd: VAULT, name: "Release notes", claudeSessionId: B, tab: DOCS },
      { id: 4, pid: 104, cwd: VAULT, name: "zsh 12", claudeSessionId: C, tab: DOCS },
      { id: 9, pid: 109, cwd: VAULT, name: "Site copy", autoNameLocked: true, claudeSessionId: E, tab: MAIN },
    ] }],
  });
  if (opts.collision) {
    // Dwie sesje z Terminala w tym samym folderze: etykieta projektu taka sama, tytuły nadane przez agenta różne.
    f.claude.push(agent({ sessionId: G, pid: 2003, status: "busy", state: "working", cwd: repo, name: "Prepare the pricing page" }),
      agent({ sessionId: H, pid: 2004, status: "idle", state: "done", cwd: repo, name: "Polish the onboarding copy" }));
    f.transcripts[G] = transcript({ mtime: NOW - 3_000, firstUser: "Prepare the pricing page", lastTool: "Edit deck.md", lastUserAt: NOW - 90_000, turns: 3, lastEvent: "tool" });
    f.transcripts[H] = transcript({ mtime: NOW - 300_000, firstUser: "Polish the onboarding copy", lastAssistant: "Copy updated.", turns: 2, lastEvent: "assistant-text" });
    f.hosts[2003] = { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys005", chain: [2003, 2000, 1999] };
    f.hosts[2004] = { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys006", chain: [2004, 2000, 1999] };
  }
  return f;
}


/** Nazwy kart atrapy wielu kart (kolejność kart w panelu). */
export const MANY_NAMES = ["Deck review", "Site copy", "Release notes", "Plan the docs", "Pricing page", "Onboarding",
  "Changelog", "Invoices", "Blog draft", "Support replies", "Test plan", "Roadmap", "Hiring post", "Metrics"];

/** Stany kart atrapy wielu kart po kolei („idle” = koniec sprzed 3 godzin). */
export const MANY_STATES = ["working", "done", "idle", "needs", "working", "done", "working", "done", "needs", "working", "done", "idle",
  "working", "done"] as const;

/** Atrapa wielu kart z agentem (domyślnie 12, jak u osoby z wieloma kartami naraz): jeden widok, dwa taby, karty
 *  w kolejności pozycji, stany z `MANY_STATES`. Do tego agent spoza
 *  wtyczki z pytaniem (Terminal), więc ostatnia kropka to „reszta”. */
export function manyCardsFixture(n = 12): DockFixture {
  const working = { status: "working" as const, reason: null, lastActivityAt: NOW - 1_000, stateChangedAt: NOW - 60_000 };
  const s = (i: number) => sid(100 + i);
  const kindOf = (i: number) => MANY_STATES[i % MANY_STATES.length];
  const claude = [], transcripts: DockFixture["transcripts"] = {}, sessions = [];
  for (let i = 0; i < n; i++) {
    const k = kindOf(i), name = MANY_NAMES[i % MANY_NAMES.length];
    claude.push(agent(k === "working" ? { sessionId: s(i), status: "busy", state: "working", cwd: VAULT }
      : k === "needs" ? { sessionId: s(i), status: "waiting", state: "blocked", waitingFor: "input", cwd: VAULT }
      : { sessionId: s(i), status: "idle", state: "done", cwd: VAULT }));
    transcripts[s(i)] = k === "working"
      ? transcript({ mtime: NOW - 1_000 - i, firstUser: name, lastTool: "Edit notes.md", lastUserAt: NOW - 60_000, turns: 3, lastEvent: "tool" })
      : k === "needs" ? transcript({ mtime: NOW - 60_000, firstUser: name, question: "Which one first?", lastAssistant: "Which one first?", turns: 2, lastEvent: "assistant-text" })
      : transcript({ mtime: NOW - (k === "idle" ? 3 * HOUR : 120_000 + i), firstUser: name, lastAssistant: "Done.", turns: 2, lastEvent: "assistant-text" });
    sessions.push({ id: 20 + i, pid: 300 + i, cwd: VAULT, name, autoNameLocked: true, claudeSessionId: s(i),
      ...(k === "working" ? { tracker: working } : {}), tab: i < n / 2 ? MAIN : DOCS });
  }
  claude.push(agent({ sessionId: D, pid: 2001, status: "waiting", state: "blocked", waitingFor: "input", cwd: "/Users/x/projects/api" }));
  transcripts[D] = transcript({ mtime: NOW - 60_000, firstUser: "Add pagination", question: "Page size 20 or 50?", lastAssistant: "Page size 20 or 50?", turns: 2, lastEvent: "assistant-text" });
  return baseFixture("kropki-wiele-kart", {
    master: { judge: false, nudges: false }, claude, transcripts,
    hosts: { 2001: { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys004", chain: [2001, 2000, 1999] } },
    views: [{ viewNo: 1, active: 20, sessions }],
  });
}
