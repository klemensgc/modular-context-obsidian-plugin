/** Kontrakt projektów agentów, uruchamiania (spawn) i przerywania tury (WP-NOC K.2, K0-60…K0-62, K0-65).
 *
 *  Projekt = grupa agentów ze wspólnym folderem startowym (wzorzec Herdr „space”). Demon jest jedynym
 *  źródłem prawdy: wylicza projekt wiersza z `cwd` (korzeń repo git, folder nadrzędny projektu albo sam folder),
 *  pamięta przypięcia (`projects.json`), zmiany nazw, grupy ręczne i przypisania (`agent-projects.json`).
 *  Tablica i plugin czytają `projects[]` z `GET /api/agents` / `GET /api/projects`, nie liczą ich same.
 *
 *  Czyste typy, stałe i funkcje normalizacji wejścia — bez importów node:* (plugin i strona mogą je kopiować). */

export type ProjectKind = "repo" | "folder" | "group";
export type ProjectState = "needs" | "stuck" | "working" | "done" | "idle" | "empty";
/** Kolejność tablicy (needs > stuck > working > done > idle), nie Herdr (blocked > done > working > idle). */
export const PROJECT_STATE_RANK: Record<ProjectState, number> = { needs: 0, stuck: 1, working: 2, done: 3, idle: 4, empty: 5 };
export const ANY_PROJECT_ID_RE = /^[pg]_[0-9a-f]{8}$/;
export const GROUP_ID_RE = /^g_[0-9a-f]{8}$/;
/** Nazwa projektu / grupy / sesji: punkty kodowe po trim, bez znaków sterujących. */
export const PROJECT_NAME_MAX = 48;
/** Pierwsza wiadomość uruchamianego agenta: punkty kodowe po normalizacji. */
export const SPAWN_PROMPT_MAX = 2000;
export const SPAWN_RATE = { perMinute: 3, perHour: 20 } as const;
export const PROJECT_GROUPS_MAX = 32;
/** WP-FOLLOW-CUSTOMIZE §4: grupa własna obejmuje 1–16 folderów (wszystko pod każdym z nich); `cwd` = pierwszy folder. */
export const PROJECT_GROUP_PATHS_MAX = 16;
/** Najwyżej tyle projektów w `projects[]`. */
export const PROJECTS_LIST_MAX = 40;

export interface AgentProjectRef { id: string; label: string }

export interface ProjectRow {
  id: string;
  label: string;
  /** Zmiana nazwy właściciela; null = etykieta automatyczna. */
  name: string | null;
  kind: ProjectKind;
  /** Absolutny realpath korzenia / folderu grupy. */
  cwd: string;
  branch: string | null;
  /** W projects.json albo grupa. */
  pinned: boolean;
  state: ProjectState;
  counts: { needs: number; stuck: number; working: number; done: number; idle: number; open: number };
  /** Max lastActive wierszy (otwartych i zamkniętych). */
  lastActive: number | null;
  /** cwd przechodzi validateProjectDir teraz. */
  canSpawn: boolean;
  // zgodność z D1 §7.3 (ProjectView): pola zawsze obecne
  /** Rejestr: lastUsedAt; inne: lastActive ?? 0. */
  lastUsedAt: number;
  mode: "default" | "acceptEdits" | "plan";
  trusted: boolean | null;
  /** WP-FOLLOW-CUSTOMIZE §4: foldery grupy własnej (realpath; pierwszy = `cwd`); brak = grupa bez folderów (tylko `cwd`
   *  do uruchamiania) albo inny rodzaj projektu. */
  paths?: string[];
}

export type SpawnProvider = "claude" | "codex";
export type SpawnTarget = "obsidian" | "terminal";
export const SPAWN_PROVIDERS: readonly SpawnProvider[] = ["claude", "codex"];
export const SPAWN_TARGETS: readonly ("auto" | SpawnTarget)[] = ["auto", "obsidian", "terminal"];

export interface SpawnCaps {
  /** Jest choć jeden cel i choć jeden dostawca. */
  available: boolean;
  /** claude, gdy bins.claude; codex, gdy bins.codex. */
  providers: SpawnProvider[];
  /** obsidian: host z caps "spawn"; terminal: ścieżka Terminal.app jak przy resume. */
  targets: SpawnTarget[];
  /** label = wherePrefix hosta („Obsidian”, „Obsidian #2”). */
  hosts: { hostId: string; label: string }[];
  /** SPAWN_PROMPT_MAX */
  maxPromptChars: number;
  /** remaining = min z dwóch okien. */
  rate: { perMinute: number; perHour: number; remaining: number };
}

/** Wejście `POST /api/spawn` po walidacji (K.5). */
export interface SpawnRequest {
  project: string;
  /** null = bez pierwszej wiadomości. */
  prompt: string | null;
  provider: SpawnProvider;
  /** null = bez nazwy. */
  name: string | null;
  target: "auto" | SpawnTarget;
  hostId: string | null;
}

/** Wynik 200 `POST /api/spawn`. */
export interface SpawnResult {
  ok: true;
  spawnId: string;
  provider: SpawnProvider;
  sessionId: string | null;
  target: SpawnTarget;
  /** Id wiersza tablicy (p:V:T albo c:<sid>), gdy wiadomo od razu. */
  id: string | null;
  project: AgentProjectRef;
}

const CONTROL = /\p{Cc}/u;
/** Jak TERMINAL_UNSAFE_CHARS (@mc/shared text-rules): sterujące, separatory wierszy, znaki kierunku. */
const UNSAFE = /[\p{Cc}\u2028\u2029\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/u;
const cpLen = (s: string) => [...s].length;

/** Pierwsza wiadomość (K.5): `\r?\n` → spacja, trim, ≤ SPAWN_PROMPT_MAX punktów kodowych, bez innych znaków
 *  sterujących (także tabulatora i znaków kierunku), nie zaczyna się od „-” (argument CLI wzięty za opcję).
 *  Wynik: `{ok:true, value: null}` dla braku/pustej, `{ok:false}` dla złej. */
export function normalizeSpawnPrompt(raw: unknown): { ok: true; value: string | null } | { ok: false } {
  if (raw === undefined || raw === null) return { ok: true, value: null };
  if (typeof raw !== "string") return { ok: false };
  const v = raw.replace(/\r?\n/g, " ").trim();
  if (!v) return { ok: true, value: null };
  if (UNSAFE.test(v) || v.startsWith("-") || cpLen(v) > SPAWN_PROMPT_MAX) return { ok: false };
  return { ok: true, value: v };
}

/** Nazwa projektu / grupy / sesji: trim, 1…PROJECT_NAME_MAX punktów kodowych, bez znaków sterujących
 *  i znaków kierunku, nie zaczyna się od „-”. `{ok:true, value:null}` = pusta (dla rename: przywróć automatyczną). */
export function normalizeProjectName(raw: unknown): { ok: true; value: string | null } | { ok: false } {
  if (raw === undefined || raw === null) return { ok: true, value: null };
  if (typeof raw !== "string") return { ok: false };
  if (CONTROL.test(raw)) return { ok: false };
  const v = raw.trim();
  if (!v) return { ok: true, value: null };
  if (UNSAFE.test(v) || v.startsWith("-") || cpLen(v) > PROJECT_NAME_MAX) return { ok: false };
  return { ok: true, value: v };
}
