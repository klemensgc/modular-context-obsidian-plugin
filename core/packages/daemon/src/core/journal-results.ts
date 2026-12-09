/** Wyniki tury i filtr człowieka z ogona transkryptu (WP-GLAUKA-ROZMOWA §2.3).
 *
 *  Czyta wyłącznie: rekordy `type:user` z tekstem promptu (pola `origin.kind`, `promptSource`, `isMeta`,
 *  `isCompactSummary`), wywołania Write/Edit/MultiEdit/NotebookEdit (samo `file_path`), rekordy `pr-link` i `frame-link`.
 *  Nigdy wyjścia narzędzi, diffów ani treści plików. Commity: `git log` z limitem 2 s, bez zapisu do repo. */
import { execFile } from "node:child_process";
import { open, stat } from "node:fs/promises";
import { isInjectedPromptText, relFile, type JournalCommit, type JournalLink } from "./journal";
export { isInjectedPromptText };

/** Ogon pliku: ostatnie `maxBytes` bajtów, od pierwszej pełnej linii. Brak pliku = null. */
export async function readTail(path: string, maxBytes: number): Promise<string | null> {
  try {
    const st = await stat(path);
    if (!st.isFile()) return null;
    const start = Math.max(0, st.size - maxBytes);
    const fh = await open(path, "r");
    try {
      const buf = Buffer.alloc(st.size - start);
      await fh.read(buf, 0, buf.length, start);
      const text = buf.toString("utf8");
      if (start === 0) return text;
      const nl = text.indexOf("\n");
      return nl >= 0 ? text.slice(nl + 1) : "";
    } finally { await fh.close(); }
  } catch { return null; }
}

/** Rekordy JSONL ogona (złe linie pomijane). */
export function parseLines(tail: string): Record<string, unknown>[] {
  const out: Record<string, unknown>[] = [];
  for (const line of tail.split("\n")) {
    if (!line.trim() || line[0] !== "{") continue;
    try { const r = JSON.parse(line); if (r && typeof r === "object" && !Array.isArray(r)) out.push(r); } catch { /* ucięta linia */ }
  }
  return out;
}

const obj = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);
export function recordAt(r: Record<string, unknown>): number | null {
  const t = typeof r.timestamp === "string" ? Date.parse(r.timestamp) : typeof r.timestamp === "number" ? r.timestamp : NaN;
  return Number.isFinite(t) ? t : null;
}

/** Tekst promptu z rekordu `type:user` (napis albo bloki `text`); rekord z `tool_result` to nie prompt. */
export function userPromptText(r: Record<string, unknown>): string | null {
  if (r.type !== "user" || !obj(r.message)) return null;
  const c = r.message.content;
  if (typeof c === "string") return c;
  if (!Array.isArray(c) || c.some((x) => obj(x) && x.type === "tool_result")) return null;
  const parts = c.filter((x) => obj(x) && x.type === "text" && typeof x.text === "string").map((x) => x.text as string);
  return parts.length ? parts.join("\n") : null;
}

/** Czy rekord promptu pochodzi od człowieka (§2.3): `origin.kind:"human"` z `promptSource` `typed`/`queued` albo bez tych
 *  pól (starsze Claude Code) i bez wstrzykniętego tekstu. `isMeta`, `isCompactSummary`, powiadomienia zadań, wyjście komend
 *  i auto-kontynuacje = nie. */
export function isHumanPromptRecord(r: Record<string, unknown>): boolean {
  if (r.isMeta === true || r.isCompactSummary === true || r.isSidechain === true) return false;
  const text = userPromptText(r);
  if (text !== null && isInjectedPromptText(text)) return false;
  const origin = obj(r.origin) ? r.origin : null;
  const source = typeof r.promptSource === "string" ? r.promptSource : null;
  if (!origin && !source) return true;
  if (origin && origin.kind !== "human") return false;
  return source === null || source === "typed" || source === "queued";
}

/** Filtr człowieka dla promptu z hooka o chwili `promptAt`: ostatni rekord promptu sprzed końca tury, najbliższy `promptAt`. */
export function humanPromptVerdict(tail: string, promptAt: number): "human" | "not-human" | "unknown" {
  let best: { r: Record<string, unknown>; d: number } | null = null;
  for (const r of parseLines(tail)) {
    if (userPromptText(r) === null) continue;
    const at = recordAt(r);
    if (at === null) continue;
    const d = Math.abs(at - promptAt);
    if (d <= 30_000 && (!best || d < best.d)) best = { r, d };
  }
  if (!best) return "unknown";
  return isHumanPromptRecord(best.r) ? "human" : "not-human";
}

const EDIT_TOOLS = new Set(["Write", "Edit", "MultiEdit", "NotebookEdit"]);

/** Pliki (Write/Edit), PR-y i artefakty z ogona od `since`. Ścieżki względne do cwd, ≤ 20; linki ≤ 10. */
export function turnResults(tail: string, since: number, cwd: string | null): { files: string[]; links: JournalLink[] } {
  const files: string[] = [];
  const links: JournalLink[] = [];
  for (const r of parseLines(tail)) {
    const at = recordAt(r);
    if (at !== null && at < since - 1_000) continue;
    if (r.type === "assistant" && obj(r.message) && Array.isArray(r.message.content)) {
      for (const c of r.message.content) {
        if (!obj(c) || c.type !== "tool_use" || !EDIT_TOOLS.has(c.name) || !obj(c.input)) continue;
        const p = typeof c.input.file_path === "string" ? c.input.file_path : typeof c.input.notebook_path === "string" ? c.input.notebook_path : null;
        const rel = p ? relFile(p, cwd) : null;
        if (rel && !files.includes(rel)) files.push(rel);
      }
    } else if (r.type === "pr-link" && typeof r.prUrl === "string") {
      const n = typeof r.prNumber === "number" ? r.prNumber : null;
      if (!links.some((l) => l.url === r.prUrl)) links.push({ kind: "pr", title: n !== null ? `#${n}` : "PR", url: r.prUrl });
    } else if (r.type === "frame-link" && typeof r.frameUrl === "string") {
      if (!links.some((l) => l.url === r.frameUrl)) links.push({ kind: "artifact", title: typeof r.title === "string" && r.title ? r.title : "Artifact", url: r.frameUrl });
    }
  }
  return { files: files.slice(-20), links: links.slice(-10) };
}

/** Codex: ostatni `response_item` z `role:user` od `since` (tekst `input_text`; wstrzyknięte bloki `<…>` pomijane). */
export function codexLastPrompt(tail: string, since: number): { text: string; at: number } | null {
  let last: { text: string; at: number } | null = null;
  for (const r of parseLines(tail)) {
    if (r.type !== "response_item" || !obj(r.payload)) continue;
    const p = r.payload;
    if (p.type !== "message" || p.role !== "user" || !Array.isArray(p.content)) continue;
    const text = p.content.filter((c: unknown) => obj(c) && c.type === "input_text" && typeof c.text === "string")
      .map((c: Record<string, string>) => c.text).join("\n").trim();
    if (!text || text.startsWith("<")) continue;
    const at = recordAt(r);
    if (at === null || at < since - 1_000) continue;
    last = { text, at };
  }
  return last;
}

export type ExecGit = (args: string[], opts: { timeoutMs: number }) => Promise<string>;

const realGit: ExecGit = (args, opts) => new Promise((resolve, reject) => {
  execFile("git", args, { timeout: opts.timeoutMs, killSignal: "SIGKILL", maxBuffer: 64 * 1024,
    env: { ...process.env, GIT_OPTIONAL_LOCKS: "0", GIT_TERMINAL_PROMPT: "0" } }, (err, stdout) => (err ? reject(err) : resolve(String(stdout))));
});

/** `git -C <cwd> log --since=<turnStart> -n 10 --format=%h%x09%s` (limit 2 s). Błąd = []. */
export async function gitCommitsSince(cwd: string, since: number, exec: ExecGit = realGit): Promise<JournalCommit[]> {
  try {
    const out = await exec(["-C", cwd, "--no-optional-locks", "log", `--since=@${Math.floor(since / 1000)}`, "-n", "10", "--no-decorate", "--format=%h%x09%s"], { timeoutMs: 2_000 });
    return out.split("\n").map((l) => l.split("\t")).filter((p) => p.length >= 2 && /^[0-9a-f]{7,40}$/.test(p[0]))
      .map(([hash, ...s]) => ({ hash: hash.slice(0, 7), subject: s.join("\t").slice(0, 100) }));
  } catch { return []; }
}
