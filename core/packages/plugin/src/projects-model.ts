/** Uruchomienie agenta z tablicy moduleONE (WP-NOC tor C): czyste funkcje bez Obsidiana i bez I/O.
 *
 *  Z projektów w pluginie zostaje wyłącznie to, czego potrzebuje
 *  host demona (`dock-host.ts`: spawn, keys, projectId w faktach) i `buildSpawnCmd` widoku.
 *  Panel projektów, magazyn odpytujący demona, filtr kart i komendy palety zostały wycięte. */
import { PROJECT_NAME_MAX, SPAWN_PROMPT_MAX, type SpawnProvider } from "./projects-types";

// ── Uruchomienie agenta: tekst i polecenie ───────────────────────────────────

/** Znaki sterujące C0, DEL i C1. */
export const CONTROL_RE = /[\u0000-\u001f\u007f-\u009f]/;
export const hasControlChars = (s: string | null | undefined): boolean => !!s && CONTROL_RE.test(s);
const codePoints = (s: string) => Array.from(s).length;

export type PromptCheck = { ok: true; prompt: string | null } | { ok: false; error: "too-long" | "control" | "dash" };

/** Pierwsza wiadomość jak w K.5: nowe linie (i tabulatory z pola tekstowego) → spacje, trim,
 *  ≤ 2000 punktów kodowych, bez znaków sterujących, nie zaczyna się od „-” (to byłaby flaga CLI). */
export function normalizeSpawnPrompt(raw: string | null | undefined, max = SPAWN_PROMPT_MAX): PromptCheck {
  const s = (raw ?? "").replace(/\r?\n|\r|\t/g, " ").trim();
  if (!s) return { ok: true, prompt: null };
  if (CONTROL_RE.test(s)) return { ok: false, error: "control" };
  if (s.startsWith("-")) return { ok: false, error: "dash" };
  if (codePoints(s) > max) return { ok: false, error: "too-long" };
  return { ok: true, prompt: s };
}

export type NameCheck = { ok: true; name: string | null } | { ok: false; error: "too-long" | "control" };

/** Nazwa projektu, grupy albo agenta: trim, ≤ 48 punktów kodowych, bez znaków sterujących. */
export function normalizeName(raw: string | null | undefined): NameCheck {
  const s = (raw ?? "").trim();
  if (!s) return { ok: true, name: null };
  if (CONTROL_RE.test(s)) return { ok: false, error: "control" };
  if (codePoints(s) > PROJECT_NAME_MAX) return { ok: false, error: "too-long" };
  return { ok: true, name: s };
}

/** Cytowanie POSIX: całość w apostrofach, apostrof → '\''. Bezpieczne dla $, `, ;, &&, spacji. */
export function posixQuote(s: string): string {
  return "'" + s.replace(/'/g, "'\\''") + "'";
}

export interface SpawnCommandOptions {
  provider: SpawnProvider;
  sessionId: string | null;
  prompt: string | null;
  name: string | null;
  /** true tylko z modalu pluginu (decyzja przy Macu). Operacja z demona: zawsze false (K0-62). */
  auto: boolean;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isSessionUuid = (s: unknown): s is string => typeof s === "string" && UUID_RE.test(s);

/** `claude [--dangerously-skip-permissions] --session-id <sid> [-n '<name>'] ['<prompt>']`
 *  albo `codex [--full-auto] ['<prompt>']`. Bez promptu ostatni argument odpada. */
export function buildSpawnCommand(o: SpawnCommandOptions): string {
  const parts: string[] = [];
  if (o.provider === "codex") {
    parts.push("codex");
    if (o.auto) parts.push("--full-auto");
  } else {
    parts.push("claude");
    if (o.auto) parts.push("--dangerously-skip-permissions");
    if (o.sessionId && isSessionUuid(o.sessionId)) parts.push("--session-id", o.sessionId);
    if (o.name) parts.push("-n", posixQuote(o.name));
  }
  if (o.prompt) parts.push(posixQuote(o.prompt));
  return parts.join(" ");
}
