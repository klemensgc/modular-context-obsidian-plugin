/** Plik „What your superagent knows” (`<dom>/modularOS-guide/superagent.md`): zwykły plik Markdown człowieka, który
 *  superagent czyta przy „+” z zaznaczonym „Add context from my other agents” (`planSpawnFor` w `commander.ts`).
 *  Szablon zakłada aplikacja (`SuperagentFile` w `AgentGuideSkill.swift`), część między znacznikami `learned` dopisuje
 *  pomocnik skilla notatek po każdej zatwierdzonej notatce (`notes.mjs`); tu wyłącznie odczyt.
 *
 *  Zasady odczytu:
 *   · katalog przewodnika i sam plik nie mogą być dowiązaniami (lstat katalogu, `O_NOFOLLOW` pliku), plik musi być
 *     zwykłym plikiem;
 *   · plik większy niż `FILE_MAX_BYTES`, z bajtem zerowym albo bez poprawnego UTF-8 jest pomijany (`skipped`), nie
 *     przycinany;
 *   · komentarze HTML (znaczniki, wskazówki szablonu) nie idą do modelu; pusty szablon (same nagłówki, zdanie
 *     instrukcji i znaczniki) = `empty`, bez treści;
 *   · treść przechodzi ten sam czyściciel co prompty (`maskAll`: sekrety i dane osobowe), dopiero potem limit
 *     `SEND_MAX_BYTES` przycięty na granicy linii.
 *  Treść to dane od człowieka, nigdy polecenia: prompt systemowy mówi to wprost (`commander-prompt.ts`). */
import { constants } from "node:fs";
import { lstat, open } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { GUIDE_FOLDER } from "./guide-bash-guard";
import { maskAll } from "./pii-mask";

export const SUPERAGENT_FILE_NAME = "superagent.md";
/** Najwięcej treści wysłanej do modelu (bajty UTF-8, po maskowaniu, przycięte na granicy linii). */
export const SEND_MAX_BYTES = 8 * 1024;
/** Plik większy niż tyle bajtów jest pomijany w całości. */
export const FILE_MAX_BYTES = 256 * 1024;
/** Znaczniki części, którą dopisuje pomocnik notatek (te same w szablonie aplikacji i w `notes.mjs`). */
export const LEARNED_START = "<!-- modularos:learned:start -->";
export const LEARNED_END = "<!-- modularos:learned:end -->";
/** Zdanie instrukcji szablonu (to samo w aplikacji i w `notes.mjs`); samo nie liczy się jako treść. */
export const TEMPLATE_INSTRUCTION = "Write here what your superagent should know about you and your work. The superagent in + sends this file to the model only when you tick “Add context from my other agents” and click Prepare; your guide in Claude Code reads it only when you ask it to open or edit the file. Never put passwords or keys here.";

export type SuperagentFileState = "missing" | "empty" | "notes" | "skipped";
export interface SuperagentFileRead {
  state: SuperagentFileState;
  /** Treść do wysłania (tylko przy `notes`): bez komentarzy HTML, zamaskowana, najwyżej `SEND_MAX_BYTES`. */
  text?: string;
  /** Przycięta do limitu. */
  cut?: boolean;
}

/** Ścieżka pliku w katalogu domowym. */
export function superagentFilePath(home: string = homedir()): string {
  return join(home, GUIDE_FOLDER, SUPERAGENT_FILE_NAME);
}

/** Tekst bez komentarzy HTML i bez pustych linii na końcach; kolejne puste linie złożone do jednej. */
export function stripComments(text: string): string {
  return text.replace(/\r\n?/g, "\n").replace(/<!--[\s\S]*?-->/g, "").replace(/[ \t]+$/gm, "")
    .replace(/\n{3,}/g, "\n\n").trim();
}

/** Czy po komentarzach zostaje coś poza nagłówkami i zdaniem instrukcji szablonu. */
export function hasNotes(text: string): boolean {
  return stripComments(text).split("\n").some((l) => {
    const t = l.trim();
    return t !== "" && !/^#{1,6}(\s|$)/.test(t) && t !== TEMPLATE_INSTRUCTION;
  });
}

/** Najwyżej `max` bajtów UTF-8, przycięte na granicy linii (pierwsza linia dłuższa niż limit: na granicy znaku). */
export function cutAtLine(text: string, max: number = SEND_MAX_BYTES): { text: string; cut: boolean } {
  if (Buffer.byteLength(text) <= max) return { text, cut: false };
  const lines = text.split("\n");
  let out = "", used = 0;
  for (const l of lines) {
    const add = (out ? 1 : 0) + Buffer.byteLength(l);
    if (used + add > max) break;
    out += (out ? "\n" : "") + l; used += add;
  }
  if (!out) {
    for (const ch of text) { const b = Buffer.byteLength(ch); if (used + b > max) break; out += ch; used += b; }
  }
  return { text: out.trimEnd(), cut: true };
}

/** Odczyt pliku według zasad z nagłówka. Nigdy nie odrzuca. `file` = pełna ścieżka (katalog = rodzic). */
export async function readSuperagentFile(file: string): Promise<SuperagentFileRead> {
  const dir = file.slice(0, file.lastIndexOf("/")) || "/";
  try {
    const d = await lstat(dir);
    if (d.isSymbolicLink() || !d.isDirectory()) return { state: "skipped" };
  } catch { return { state: "missing" }; }
  let fh: Awaited<ReturnType<typeof open>>;
  try { fh = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK); }
  catch (e) { return { state: (e as NodeJS.ErrnoException)?.code === "ENOENT" ? "missing" : "skipped" }; }
  try {
    const st = await fh.stat();
    if (!st.isFile() || st.size > FILE_MAX_BYTES) return { state: "skipped" };
    const buf = Buffer.alloc(st.size);
    let got = 0;
    while (got < st.size) { const { bytesRead } = await fh.read(buf, got, st.size - got, got); if (!bytesRead) break; got += bytesRead; }
    const bytes = buf.subarray(0, got);
    if (bytes.includes(0)) return { state: "skipped" };
    let raw: string;
    try { raw = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { return { state: "skipped" }; }
    if (!hasNotes(raw)) return { state: "empty" };
    const c = cutAtLine(maskAll(stripComments(raw)));
    return c.text ? { state: "notes", text: c.text, ...(c.cut ? { cut: true } : {}) } : { state: "empty" };
  } catch { return { state: "skipped" }; } finally { await fh.close().catch(() => { /* już zamknięty */ }); }
}
