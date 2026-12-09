/** Agent Gallery 2B (projekt §8): lint plików vaultu przed „Apply”. Sprawdza metryczkę (`title`, `type`, `confidence` przy
 *  `preference`, `about` przy `decision`), wymagane sekcje, rozmiary, nazwy kebab-case, daty w nagłówkach tylko w `## Log`
 *  i brak silnych sekretów. Typ `work` (archiwum pracy, `work/<projekt>/RRRR-MM/RRRR-MM-DD-<slug>-w_xxxxxxxx.md`): `id`
 *  zgodny z nazwą pliku, `outcome` z wyliczenia, sekcja `## Sources`, ≤ 4 KB; indeksy `work/INDEX.md` (≤ 8 KB) i
 *  `work/<projekt>/INDEX.md` (≤ 16 KB). Czysta funkcja; błędy to klasy z plikiem względnym. */
import { strongSecretKinds } from "./journal-mask";

export const VAULT_FILE_MAX = 16 * 1024;
export const VAULT_START_MAX = 8 * 1024;
export const VAULT_WORK_MAX = 4 * 1024;
export const VAULT_WORK_PROJECT_INDEX_MAX = 16 * 1024;
export type VaultType = "topic" | "preference" | "decision" | "index" | "schema" | "work" | "work-index";
export interface LintIssue { rel: string; code: string }

export function frontmatter(text: string): Record<string, string> | null {
  const m = /^---\n([\s\S]*?)\n---\n/.exec(text);
  if (!m) return null;
  const out: Record<string, string> = {};
  for (const line of m[1]!.split("\n")) {
    const kv = /^([a-z][a-z0-9_-]*):\s*(.*)$/.exec(line);
    if (kv) out[kv[1]!] = kv[2]!.replace(/^"(.*)"$/, "$1");
  }
  return out;
}

export function expectedType(rel: string): VaultType | null {
  if (rel === "START.md") return "index";
  if (rel === "_schema.md") return "schema";
  if (/^topics\/[a-z0-9][a-z0-9-]*\.md$/.test(rel)) return "topic";
  if (/^preferences\/[a-z0-9][a-z0-9-]*\.md$/.test(rel)) return "preference";
  if (/^decisions\/\d{4}\/\d{4}-\d{2}-\d{2}-[a-z0-9][a-z0-9-]*\.md$/.test(rel)) return "decision";
  if (/^work\/(?:[a-z0-9][a-z0-9-]*\/)?INDEX\.md$/.test(rel)) return "work-index";
  if (WORK_ENTRY_REL.test(rel)) return "work";
  return null;
}

const WORK_ENTRY_REL = /^work\/[a-z0-9][a-z0-9-]*\/\d{4}-\d{2}\/\d{4}-\d{2}-\d{2}-[a-z0-9][a-z0-9-]*-(w_[0-9a-f]{8})\.md$/;
const WORK_OUTCOMES = ["done", "partial", "stopped", "unknown"];

function maxBytes(rel: string, type: VaultType): number {
  if (rel === "START.md" || rel === "work/INDEX.md") return VAULT_START_MAX;
  if (type === "work") return VAULT_WORK_MAX;
  if (type === "work-index") return VAULT_WORK_PROJECT_INDEX_MAX;
  return VAULT_FILE_MAX;
}

export function lintFile(rel: string, text: string): LintIssue[] {
  const out: LintIssue[] = [];
  const bad = (code: string) => out.push({ rel, code });
  const want = expectedType(rel);
  if (!want) { bad("bad-name"); return out; }
  if (Buffer.byteLength(text) > maxBytes(rel, want)) bad("too-large");
  if (strongSecretKinds(text).length) bad("secret");
  if (want === "index" || want === "schema" || want === "work-index") return out;
  const fm = frontmatter(text);
  if (!fm) { bad("no-frontmatter"); return out; }
  if (!fm.title) bad("no-title");
  if (fm.type !== want) bad("bad-type");
  if ("updated" in fm) bad("updated-field");
  if (want === "preference" && !["high", "medium", "low"].includes(fm.confidence ?? "")) bad("bad-confidence");
  if (want === "decision" && !/^\[\[topics\/[a-z0-9-]+\]\]$/.test(fm.about ?? "")) bad("bad-about");
  if (want === "work") {
    if (fm.id !== WORK_ENTRY_REL.exec(rel)?.[1]) bad("bad-id");
    if (!WORK_OUTCOMES.includes(fm.outcome ?? "")) bad("bad-outcome");
    if (!fm.project) bad("no-project");
    if (fm.topic !== "none" && !/^\[\[topics\/[a-z0-9-]+\]\]$/.test(fm.topic ?? "")) bad("bad-topic");
  }
  const body = text.replace(/^---\n[\s\S]*?\n---\n/, "");
  const need = want === "decision" ? ["## Decision"] : want === "work" ? ["## Sources"] : ["## State", "## Log"];
  for (const h of need) if (!body.split("\n").includes(h)) bad("missing-section");
  // Datowane nagłówki tylko w `## Log` (i nigdy w metryczce poza `date` decyzji).
  let section = "";
  for (const line of body.split("\n")) {
    if (/^## /.test(line)) section = line;
    if (/^#{1,6} .*\b\d{4}-\d{2}-\d{2}\b/.test(line) && section !== "## Log" && !/^## Log/.test(line)) { bad("dated-heading"); break; }
  }
  return out;
}

export function lintAll(files: { rel: string; text: string }[]): LintIssue[] { return files.flatMap((f) => lintFile(f.rel, f.text)); }
