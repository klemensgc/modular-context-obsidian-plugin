/** Weryfikowane wpisywanie do edytora Claude Code (xterm). Czysta logika:
 *  bufor terminala i operacje zapisu/oczekiwania są wstrzykiwane przez options,
 *  więc moduł nie importuje node:* i może działać w rendererze.
 *  Sprawdzanie przodków procesu (isLiveProcessDescendant) zostaje po stronie Node
 *  w @mc/daemon (core/terminal-input.ts). */
import { NUDGE_MAX_CHARS, validCommanderPrompt } from "./text-rules";

/** Komórka bufora xterm (IBufferCell) — tylko to, czego potrzebuje reguła szarej podpowiedzi. */
export interface TerminalInputCell {
  getChars(): string;
  isDim(): number;
  isInverse(): number;
}

/** Linia bufora xterm (IBufferLine). `length` i `getCell` są opcjonalne: bufor xterm je ma (hosty
 *  przekazują `terminal.buffer.active` wprost), ekran Terminal.app i atrapy w testach — nie. */
export interface TerminalInputLine {
  isWrapped?: boolean;
  translateToString(trimRight?: boolean): string;
  length?: number;
  getCell?(x: number): TerminalInputCell | undefined;
}

/** Minimalny widok bufora xterm potrzebny do oceny edytora. */
export interface TerminalInputBuffer {
  baseY: number;
  cursorY: number;
  getLine(index: number): TerminalInputLine | undefined;
}

/** Szara podpowiedź Claude Code w PUSTYM edytorze (2.1.x: `chalk.dim(placeholder)`, a przy kursorze
 *  pierwsza litera w inwersji, reszta dim) — np. `Try "fix lint errors"` w świeżej sesji. Wiersz
 *  kursora: „❯", potem wyłącznie komórki dim (pierwsza może być inwersją = kursor), co najmniej
 *  jedna dim. Wpisany tekst nigdy nie jest cały dim, a jednoznakowy szkic z kursorem na nim (sama
 *  inwersja, bez dim) nie przechodzi. Bez atrybutów komórek (Terminal.app, atrapy) → false. */
export function hasClaudeDimPlaceholder(line: TerminalInputLine | undefined): boolean {
  if (!line || typeof line.getCell !== "function" || typeof line.length !== "number") return false;
  const cells: { ch: string; dim: boolean; inverse: boolean }[] = [];
  for (let x = 0; x < Math.min(line.length, 1000); x++) {
    const cell = line.getCell(x);
    if (!cell) return false;
    const ch = cell.getChars();
    // "" = pusta komórka albo druga połowa znaku szerokiego.
    if (!ch || !ch.trim()) continue;
    cells.push({ ch, dim: !!cell.isDim(), inverse: !!cell.isInverse() });
  }
  if (cells.length < 2 || cells[0].ch !== "❯") return false;
  const rest = cells.slice(1);
  return rest.some((c) => c.dim) && rest.every((c, i) => c.dim || (i === 0 && c.inverse));
}

/** Podpowiedź świeżej sesji Claude Code jako sam TEKST (Terminal.app: `contents of tab` nie niesie
 *  atrybutów). 2.1.303 składa ją jako `Try "<przykład>"` (fix lint errors, how does <plik> work?,
 *  refactor <plik>…) i pokazuje tylko przed pierwszym promptem sesji bez historii
 *  (`submitCount < 1 && !hasMessages`); wąski terminal ucina ją „…" (wrap truncate-end). Tekstowo
 *  nie do odróżnienia od szkicu — wołający musi mieć dowód, że sesja nie ma jeszcze promptu. */
export const CLAUDE_FRESH_HINT_RE = /^❯\s+Try "[^\r\n]*(?:"|…)$/u;

export function isClaudeFreshSessionHint(row: unknown): boolean {
  return typeof row === "string" && CLAUDE_FRESH_HINT_RE.test(row.trim());
}

/** Opcje reguły ekranu Terminal.app. */
export interface ScreenPromptOptions {
  /** Sesja bez żadnego promptu (dowód po stronie wołającego): wiersz `❯ Try "…"` = pusty edytor. */
  freshSessionHint?: boolean;
}

/** Zależności wysyłki: `ready` ponownie waliduje edytor (i stan wywołującego),
 *  `write` pisze do PTY, `wait` czeka na echo i zwraca false przy anulowaniu. */
export interface VerifiedSendOptions {
  text: string;
  ready(expected: string): boolean;
  write(text: string): Promise<void>;
  wait(): Promise<boolean>;
}

/** Tekst, który wolno wpisać danym trybem: nudge/retry — jedna linia ≤ NUDGE_MAX_CHARS,
 *  bez białych znaków na brzegach i bez znaków sterujących; commander — validCommanderPrompt.
 *  Te same reguły co na wejściu sendAtVerifiedPrompt / sendCommanderAtVerifiedPrompt. */
export function validVerifiedText(text: unknown, mode: "nudge" | "retry" | "commander"): text is string {
  if (mode === "commander") return validCommanderPrompt(text);
  return typeof text === "string" && !!text && text.length <= NUDGE_MAX_CHARS && text === text.trim() && !/[\x00-\x1f\x7f]/.test(text);
}

/** Only the known, entirely visible one-line editor is safe to submit. A blank
 * cursor row alone is insufficient: a multiline draft can continue below it. */
export function hasSingleLineClaudeInput(buffer: TerminalInputBuffer, expected = ""): boolean {
  if (/[\r\n\x00-\x1f\x7f]/.test(expected)) return false;
  const row = buffer.baseY + buffer.cursorY;
  if (!Number.isInteger(row) || row < 1) return false;
  const above = buffer.getLine(row - 1), current = buffer.getLine(row), below = buffer.getLine(row + 1);
  if (!above || !current || !below || current.isWrapped || below.isWrapped) return false;
  const separator = /^─{3,}$/;
  if (!separator.test(above.translateToString(true).trim()) || !separator.test(below.translateToString(true).trim())) return false;
  if (current.translateToString(true).trim() === (expected ? `❯ ${expected}` : "❯")) return true;
  // Pusty edytor z szarą podpowiedzią (atrybut dim komórek bufora xterm) też jest pusty.
  return !expected && hasClaudeDimPlaceholder(current);
}

/** Najniższa linia ekranu zaczynająca się od „❯" (wiersz kursora edytora Claude) albo -1. */
function lowestPromptRow(lines: readonly string[]): number {
  if (!Array.isArray(lines)) return -1;
  for (let i = lines.length - 1; i >= 0; i--) {
    if (typeof lines[i] === "string" && lines[i].startsWith("❯")) return i;
  }
  return -1;
}

/** Ekran karty Terminal.app (contents of tab → linie od najstarszej) jako dowód pustego,
 *  jednowierszowego edytora Claude: najniższa linia zaczynająca się od „❯" służy za wiersz kursora
 *  i musi przejść tę samą regułę co bufor xterm (hasSingleLineClaudeInput z pustym oczekiwaniem).
 *  Dialog uprawnień („❯ 1. Yes"), szkic, szkic wieloliniowy, prompt powłoki z „❯" i brak ramki → false.
 *  `freshSessionHint`: wiersz `❯ Try "…"` liczy się jak pusty (tylko z dowodem świeżej sesji). */
export function hasEmptyClaudePromptOnScreen(lines: readonly string[], options: ScreenPromptOptions = {}): boolean {
  if (!Array.isArray(lines) || lines.length < 3) return false;
  const idx = lowestPromptRow(lines);
  if (idx < 1) return false;
  const hint = options.freshSessionHint === true && isClaudeFreshSessionHint(lines[idx]);
  const buffer: TerminalInputBuffer = {
    baseY: 0,
    cursorY: idx,
    getLine: (i) => (i >= 0 && i < lines.length && typeof lines[i] === "string"
      ? { isWrapped: false, translateToString: () => (i === idx && hint ? "❯" : lines[i]) }
      : undefined),
  };
  return hasSingleLineClaudeInput(buffer, "");
}

/** Maks. liczba wierszy edytora, które bierze claudeEditorRowsOnScreen (200 znaków to kilka wierszy). */
const SCREEN_EDITOR_MAX_ROWS = 24;

/** Wiersze edytora Claude na ekranie Terminal.app: od najniższej linii z „❯" (z ramką „─" nad nią)
 *  do najbliższej ramki pod nią; pierwszy wiersz bez „❯". Brak górnej albo dolnej ramki → null. */
export function claudeEditorRowsOnScreen(lines: readonly string[]): string[] | null {
  const idx = lowestPromptRow(lines);
  const separator = /^─{3,}$/;
  if (idx < 1 || typeof lines[idx - 1] !== "string" || !separator.test(lines[idx - 1].trim())) return null;
  const rows: string[] = [];
  for (let i = idx; i < lines.length && i <= idx + SCREEN_EDITOR_MAX_ROWS; i++) {
    const line = lines[i];
    if (typeof line !== "string") return null;
    if (i > idx && separator.test(line.trim())) return rows;
    rows.push(i === idx ? line.slice(1) : line);
  }
  return null;
}

/** Edytor Claude na ekranie pokazuje DOKŁADNIE `expected` (jedna linia tekstu): wiersze edytora
 *  złączone w kolejności, każdy bez białych znaków na brzegach (wcięcie zawinięcia, dopełnienie
 *  Terminala); na złączeniu w `expected` może stać dowolna liczba białych znaków albo żaden
 *  (zawinięcie w środku słowa), WEWNĄTRZ wiersza tekst musi się zgadzać znak w znak. Pusty wiersz
 *  w środku edytora = nowa linia, nie zawinięcie → false; puste wiersze na końcu są pomijane (to nasz
 *  Enter połknięty jako nowa linia wklejki — druga faza go właśnie dosyła); zwinięta wklejka
 *  („[Pasted text #1]"), cudzy tekst, nadmiar albo brak znaków → false.
 *  Świadoma luka: złączenie bez białego znaku jest dozwolone bez sprawdzenia, czy poprzedni wiersz
 *  wypełnia szerokość edytora — „ab cd" zawinięte na spacji („ab" / „cd") pasuje do „abcd". Szerokości
 *  nie znamy pewnie (contents of tab bez geometrii, znaki szerokie, margines kursora), a zła tolerancja
 *  psułaby fazę 2 dla każdego długiego tekstu zawiniętego w środku słowa. Fałszywe „nasz tekst" wymaga
 *  edycji człowieka dokładnie w miejscu zawinięcia w ~2 s między odczytami, a skutkiem jest wysłanie
 *  tekstu, który człowiek sam poprawił (sendToTab i tak porównuje cały ekran tuż przed `do script`). */
export function claudeEditorShowsOnScreen(lines: readonly string[], expected: string): boolean {
  if (typeof expected !== "string" || !expected || expected !== expected.trim() || /[\r\n]/.test(expected)) return false;
  const rows = claudeEditorRowsOnScreen(lines);
  if (!rows || !rows.length) return false;
  // Pusty wiersz NA KOŃCU = nasz własny Enter, który TUI połknął jako nową linię wklejki (E2E 19.10:
  // 187 znaków przez `do script` → tekst + pusty wiersz z kursorem). Pusty wiersz w środku zostaje odmową.
  while (rows.length > 1 && !rows[rows.length - 1].trim()) rows.pop();
  let pos = 0;
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i].trim();
    if (!row) return false;
    if (i > 0) while (pos < expected.length && /\s/.test(expected[pos])) pos++;
    if (!expected.startsWith(row, pos)) return false;
    pos += row.length;
  }
  return pos === expected.length;
}

/** Callers revalidate identity, source state, generation and user-input revision
 * as well as the whole editor. Failure after typing deliberately leaves text
 * unsent for the user; it never erases a possibly edited draft. */
export async function sendAtVerifiedPrompt(options: VerifiedSendOptions): Promise<boolean> {
  const { text, ready, write, wait } = options;
  if (!text || text.length > NUDGE_MAX_CHARS || text !== text.trim() || /[\x00-\x1f\x7f]/.test(text)) return false;
  try {
    if (!ready("")) return false;
    await write(text);
    if (!(await wait()) || !ready(text)) return false;
    await write("\r");
    return true;
  } catch {
    return false;
  }
}

/** Before typing we require the known empty, one-line editor. After a bracketed
 * paste, accept only an entirely visible editor whose text matches the reviewed
 * prompt. Wrapped/indented display whitespace is ignored; no extra content is.
 * Collapsed paste placeholders and off-screen text deliberately fail closed. */
export function hasCommanderInput(buffer: TerminalInputBuffer, expected: string): boolean {
  if (!expected) return hasSingleLineClaudeInput(buffer);
  const cursor = buffer.baseY + buffer.cursorY;
  const line = (i: number) => buffer.getLine(i)?.translateToString(true);
  const separator = /^─{3,}$/;
  let top = cursor - 1, bottom = cursor + 1;
  while (top >= Math.max(0, cursor - 100) && !separator.test(line(top)?.trim() ?? "")) top--;
  while (bottom <= cursor + 100 && line(bottom) !== undefined && !separator.test(line(bottom)!.trim())) bottom++;
  if (top < 0 || !separator.test(line(top)?.trim() ?? "") || !separator.test(line(bottom)?.trim() ?? "")) return false;
  const rows: string[] = [];
  for (let i = top + 1; i < bottom; i++) {
    const text = line(i);
    if (text === undefined) return false;
    rows.push(text);
  }
  if (!rows.length || !/^\s*❯(?:\s|$)/.test(rows[0])) return false;
  rows[0] = rows[0].replace(/^\s*❯\s?/, "");
  const compact = (text: string) => text.replace(/\s/g, "");
  return compact(rows.join("")) === compact(expected);
}

/** Codex CLI composer row: the prompt glyph `›` (0.171) or `»`, then a space or nothing. */
const CODEX_PROMPT_RE = /^[\u203a\u00bb](?: |$)/u;
/** How far the composer may reach above and below the cursor row. */
const CODEX_COMPOSER_MAX_ROWS = 40;

/** Cells after the prompt glyph are all dim (the placeholder of an empty composer, e.g. `Ask Codex to do anything`).
 *  Without cell attributes (Terminal.app text, stubs) → false: a placeholder cannot be told from a draft there. */
function codexPlaceholderOnly(line: TerminalInputLine): boolean {
  if (typeof line.getCell !== "function" || typeof line.length !== "number") return false;
  let glyph = false, dim = 0;
  for (let x = 0; x < Math.min(line.length, 1000); x++) {
    const cell = line.getCell(x);
    if (!cell) return false;
    const ch = cell.getChars();
    if (!ch || !ch.trim()) continue;
    if (!glyph) { if (!CODEX_PROMPT_RE.test(ch)) return false; glyph = true; continue; }
    if (!cell.isDim()) return false;
    dim++;
  }
  return glyph && dim > 0;
}

/** The Codex CLI composer as the only safe place to type: the cursor sits inside a block that starts with the prompt glyph
 *  and ends at the first blank row. Empty (`expected` = ""): one row with the glyph and only the dim placeholder (or
 *  nothing), and the footer with `for shortcuts` within three rows below the blank row. With `expected`: the composer rows
 *  joined, whitespace ignored, equal `expected` exactly; a collapsed paste (`[Pasted Content …]`), a popup between the
 *  composer and the blank row, another person's text or text off screen fail closed. */
export function hasCodexInput(buffer: TerminalInputBuffer, expected = ""): boolean {
  const cursor = buffer.baseY + buffer.cursorY;
  if (!Number.isInteger(cursor) || cursor < 0) return false;
  const text = (i: number): string | undefined => buffer.getLine(i)?.translateToString(true);
  let top = cursor;
  while (top >= Math.max(0, cursor - CODEX_COMPOSER_MAX_ROWS) && !CODEX_PROMPT_RE.test(text(top) ?? "")) {
    if (top < cursor && !(text(top) ?? "").trim()) return false;
    top--;
  }
  if (top < 0 || !CODEX_PROMPT_RE.test(text(top) ?? "")) return false;
  let blank = top + 1;
  while (blank <= top + CODEX_COMPOSER_MAX_ROWS && text(blank) !== undefined && text(blank)!.trim()) blank++;
  if (text(blank) === undefined || text(blank)!.trim() || cursor >= blank) return false;
  if (!expected) {
    const row = buffer.getLine(top);
    if (blank !== top + 1 || top !== cursor || !row) return false;
    const rest = (text(top) ?? "").replace(CODEX_PROMPT_RE, "").trim();
    if (rest && !codexPlaceholderOnly(row)) return false;
    for (let i = blank + 1; i <= blank + 3; i++) if ((text(i) ?? "").includes("for shortcuts")) return true;
    return false;
  }
  const first = buffer.getLine(top);
  if (!first || codexPlaceholderOnly(first)) return false;
  const rows: string[] = [];
  for (let i = top; i < blank; i++) rows.push(text(i) ?? "");
  rows[0] = rows[0].replace(CODEX_PROMPT_RE, "");
  const compact = (v: string) => v.replace(/\s/g, "");
  return compact(rows.join("")) === compact(expected);
}

export async function sendCommanderAtVerifiedPrompt(options: VerifiedSendOptions): Promise<boolean> {
  if (!validCommanderPrompt(options.text)) return false;
  try {
    if (!options.ready("")) return false;
    // Newlines must be editor content, never implicit Enter presses.
    await options.write(`\x1b[200~${options.text}\x1b[201~`);
    if (!(await options.wait()) || !options.ready(options.text)) return false;
    await options.write("\r");
    return true;
  } catch { return false; }
}
