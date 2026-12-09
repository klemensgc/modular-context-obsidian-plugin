/** Kopia typów kontraktu projektów (WP-NOC K.2, K.3, K.6) do czasu scalenia rundy nocnej.
 *
 *  Kanonem jest `packages/shared/src/dock/projects-contract.ts` i `host-protocol.ts` z toru A
 *  (gałąź noc/demon). Plugin nie importuje ich jeszcze, bo powstają równolegle. Po scaleniu
 *  (noc/razem) ten plik można zastąpić re-eksportem z `@mc/shared` bez zmiany reszty pluginu.
 *  Wszystkie pola odpowiedzi demona są opcjonalne: stary demon ich nie wysyła. */

export type ProjectKind = "repo" | "folder" | "group";
export type ProjectState = "needs" | "stuck" | "working" | "done" | "idle" | "empty";
export const PROJECT_STATE_RANK: Record<ProjectState, number> = { needs: 0, stuck: 1, working: 2, done: 3, idle: 4, empty: 5 };
export const ANY_PROJECT_ID_RE = /^[pg]_[0-9a-f]{8}$/;
export const GROUP_ID_RE = /^g_[0-9a-f]{8}$/;
/** Punkty kodowe, po trim, bez znaków sterujących. */
export const PROJECT_NAME_MAX = 48;
/** Punkty kodowe po normalizacji (nowe linie → spacje, trim). */
export const SPAWN_PROMPT_MAX = 2000;
export const SPAWN_RATE = { perMinute: 3, perHour: 20 } as const;
export const PROJECT_GROUPS_MAX = 32;

export interface AgentProjectRef { id: string; label: string }

export interface ProjectRow {
  id: string;
  label: string;
  /** Nazwa nadana przez właściciela; null = etykieta automatyczna. */
  name: string | null;
  kind: ProjectKind;
  /** Absolutny realpath korzenia albo folderu grupy. */
  cwd: string;
  branch: string | null;
  pinned: boolean;
  state: ProjectState;
  counts: { needs: number; stuck: number; working: number; done: number; idle: number; open: number };
  lastActive: number | null;
  canSpawn: boolean;
  lastUsedAt: number;
  mode: "default" | "acceptEdits" | "plan";
  trusted: boolean | null;
}

export type SpawnProvider = "claude" | "codex";
export type SpawnTarget = "obsidian" | "terminal";
export interface SpawnCaps {
  available: boolean;
  providers: SpawnProvider[];
  targets: SpawnTarget[];
  hosts: { hostId: string; label: string }[];
  maxPromptChars: number;
  rate: { perMinute: number; perHour: number; remaining: number };
}

/** Grupa stanu wiersza tablicy (DockGroup demona). */
export type AgentGroup = "needs" | "working" | "done" | "idle" | "terminal";

/** Te pola wiersza `GET /api/agents`, których używa plugin (reszta jest ignorowana). */
export interface AgentRowLite {
  id: string;
  sessionId?: string | null;
  name: string;
  group: AgentGroup | string;
  kind?: string;
  cwd?: string;
  inPlugin?: boolean;
  closed?: boolean;
  resumable?: boolean;
  empty?: boolean;
  lastActive?: number | null;
  verdict?: string | null;
  detail?: { kind: string; text: string };
  where?: string;
  /** K.3 (nowe, opcjonalne). */
  project?: AgentProjectRef | null;
  branch?: string | null;
  canInterrupt?: boolean;
  /** Na przyszłość: jeśli demon zacznie wysyłać termId terminala hosta. */
  termId?: string;
}

// ── Protokół hosta (K.6) ─────────────────────────────────────────────────────

export type HostCap = "spawn" | "keys";
export const PLUGIN_HOST_CAPS: HostCap[] = ["spawn", "keys"];

export interface HostSpawnArgs {
  spawnId: string;
  cwd: string;
  provider: SpawnProvider;
  sessionId: string | null;
  prompt: string | null;
  name: string;
  projectId: string;
}

export interface HostKeysArgs { termId: string; key: "esc" }
