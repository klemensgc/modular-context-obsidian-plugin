/** GLAUKA-AUTOPILOT etap 1 (projekt §2 stan 1b, §10 „Treść zrzutu”, „Wstrzyknięcie poleceń z ekranu”, §13 `look`): wejście „patrz”.
 *
 *  - Tryb modelu wybiera stała z wyniku sondy S1 (`GLAUKA_LOOK_MODE`, 17.11: 3/3 udane, mediana 2242 ms → obraz). `look.noImage`
 *    (ustawienie „Never send images” albo trafienie sekretu na zrzucie) wymusza tekst.
 *  - Obraz: plik z katalogu zrzutów przez `readShot` (reguły `captures.ts`: nazwa, zwykły plik w katalogu, ≤ 3,5 MB, ≤ 15 min, PNG).
 *    Plik jest kasowany zaraz po odpowiedzi modelu (albo po porzuceniu), sprzątanie 24 h zostaje jako zapas.
 *  - Tekst ze zrzutu (Vision w aplikacji): do 6000 znaków, po `maskText`. Dla modelu to DANE — siedzi w polu `look.text` wejścia JSON.
 *  - `marks`: fragmenty promptu wyglądające na polecenie powłoki albo adres (karta je podkreśla). */
import { unlink } from "node:fs/promises";
import { dirname, join } from "node:path";
import { homedir } from "node:os";
import { captureFile, readShot, type ShotRejectReason } from "./captures";
import { maskText, strongSecretKinds } from "./journal-mask";

/** Wynik sondy: `claude -p` przyjmuje obraz razem ze schematem. */
export const GLAUKA_LOOK_MODE: "image" | "text" = "image";
export const LOOK_TEXT_MAX = 6000;
const FRONT_APP_MAX = 200;

export interface LookRequest { shot?: string; text?: string; frontApp?: string; noImage?: boolean; secretOk?: boolean }
export type LookPrepared =
  | { kind: "image"; mediaType: "image/png"; data: string; text: string | null; frontApp: string | null; shot: string }
  | { kind: "text"; text: string; frontApp: string | null; shot: string | null };
export type LookError = { status: 400; error: "bad-look" } | { status: 422; error: "bad-shot"; reason: ShotRejectReason | "no-text" };

/** Walidacja kształtu `look` (bez dysku). `null`/brak = brak patrzenia. */
export function parseLook(raw: unknown): { ok: true; look: LookRequest | null } | { ok: false } {
  if (raw === undefined || raw === null) return { ok: true, look: null };
  if (typeof raw !== "object" || Array.isArray(raw)) return { ok: false };
  const o = raw as Record<string, unknown>;
  const look: LookRequest = {};
  if (o.shot !== undefined && o.shot !== null) { if (typeof o.shot !== "string" || o.shot.length > 200) return { ok: false }; look.shot = o.shot; }
  if (o.text !== undefined && o.text !== null) { if (typeof o.text !== "string" || o.text.length > LOOK_TEXT_MAX * 2) return { ok: false }; look.text = o.text; }
  if (o.frontApp !== undefined && o.frontApp !== null) { if (typeof o.frontApp !== "string" || o.frontApp.length > FRONT_APP_MAX) return { ok: false }; look.frontApp = o.frontApp; }
  if (o.noImage !== undefined) { if (typeof o.noImage !== "boolean") return { ok: false }; look.noImage = o.noImage; }
  if (o.secretOk !== undefined) { if (typeof o.secretOk !== "boolean") return { ok: false }; look.secretOk = o.secretOk; }
  if (!look.shot && !look.text?.trim()) return { ok: false };
  return { ok: true, look };
}

/** Tekst ze zrzutu dla modelu: znaki sterujące poza \n i \t → spacja, ≤ 6000 znaków, po `maskText`. */
export function lookText(raw: string): string {
  const flat = raw.replace(/\r\n?/g, "\n").replace(/[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u2028\u2029]/g, " ");
  return maskText(flat.slice(0, LOOK_TEXT_MAX)).slice(0, LOOK_TEXT_MAX);
}

/** Program z przodu to tablica (Obsidian albo modularOS): wtedy „aktywny terminal” wiersza mówi, gdzie patrzysz. */
export function frontIsBoard(frontApp: string | null | undefined): boolean {
  return typeof frontApp === "string" && /(^|[.\s])(obsidian|modularos|moduleone)($|[.\s])/i.test(frontApp.trim());
}

/** Katalog zrzutów demona (`paths.captures`) z katalogu dziennika, gdy usługa nie podała go wprost: przy MC_DOCK_DIR
 *  dziennik to `<dir>/journal`, a zrzuty `<dir>/captures`; domyślnie dziennik `~/.modular-context/journal`, zrzuty
 *  `~/.modular-context/dock/captures` (paths.ts, `journalDirFor`). */
export function capturesDirFor(journalDir: string, home = homedir()): string {
  return journalDir === join(home, ".modular-context", "journal") ? join(home, ".modular-context", "dock", "captures") : join(dirname(journalDir), "captures");
}

/** Przygotowanie wejścia: obraz (tryb image, bez noImage, z `shot`) albo tekst. Błąd zrzutu = 422 z powodem. */
export async function prepareLook(look: LookRequest, opts: { capturesDir: string | null; mode: "image" | "text"; now?: () => number }): Promise<{ ok: true; look: LookPrepared } | { ok: false; err: LookError }> {
  const text = look.text?.trim() ? lookText(look.text) : null;
  const frontApp = look.frontApp?.trim() ? look.frontApp.trim().slice(0, FRONT_APP_MAX) : null;
  // Z1: SILNY sekret w tekście zrzutu bez „Send anyway” (`secretOk`) = obraz nieczytany, plik kasowany, tryb tekstowy.
  // Słabe trafienia (goły hash 40 hex, base64 o wysokiej entropii) są maskowane w tekście, ale nie blokują obrazu — jak aplikacja.
  const secretSeen = !!look.text && strongSecretKinds(look.text).length > 0 && look.secretOk !== true;
  if (secretSeen && look.shot) await dropShot(opts.capturesDir, look.shot);
  const wantImage = opts.mode === "image" && !look.noImage && !!look.shot && !secretSeen;
  if (wantImage) {
    if (!opts.capturesDir) return { ok: false, err: { status: 422, error: "bad-shot", reason: "missing" } };
    const r = await readShot(look.shot, { dir: opts.capturesDir, ...(opts.now ? { now: opts.now } : {}) });
    if (!r.ok) return { ok: false, err: { status: 422, error: "bad-shot", reason: r.reason } };
    return { ok: true, look: { kind: "image", mediaType: "image/png", data: r.data, text, frontApp, shot: look.shot! } };
  }
  if (!text) return { ok: false, err: { status: 422, error: "bad-shot", reason: "no-text" } };
  return { ok: true, look: { kind: "text", text, frontApp, shot: secretSeen ? null : look.shot ?? null } };
}

/** Kasuje plik zrzutu (tylko poprawna nazwa w katalogu zrzutów; brak pliku = nic). Nigdy nie rzuca. */
export async function dropShot(capturesDir: string | null, shot: string | null): Promise<void> {
  if (!capturesDir || !shot) return;
  const file = captureFile(capturesDir, shot);
  if (file) await unlink(file).catch(() => undefined);
}

const CMD_WORDS = "sudo|rm|curl|wget|chmod|chown|ssh|scp|rsync|bash|sh|zsh|eval|exec|kill|pkill|killall|launchctl|osascript|defaults|security|dd|mkfs|xattr|nc|python3?|node";
/** Narzędzia z podpoleceniem („npm test”, „git push”): znacznik już od samego podpolecenia, z flagami i ścieżkami po nim. */
const TOOL_WORDS = "git|npm|npx|pnpm|yarn|brew|pip3?|docker|kubectl|gh|swift|cargo";
const ARG = "(?:\\s+(?:-{1,2}[\\w-]+(?:=[^\\s]+)?|[\\w./~:@=-]*[/.~=:@][\\w./~:@=-]*[\\w/~]))*";
/** Polecenie powłoki: `$ …`, „`…`”, słowo polecenia z argumentem do końca linii lub zdania, potoki do powłoki. */
const MARK_RES: RegExp[] = [
  /`[^`\n]{2,400}`/g,
  /(?:^|\n)\s*[$#>]\s+[^\n]{2,400}/g,
  new RegExp(`(?<![\\p{L}\\p{N}_./-])(?:${TOOL_WORDS})\\s+[a-z][\\w:-]*${ARG}`, "gu"),
  new RegExp(`(?<![\\p{L}\\p{N}_./-])(?:${CMD_WORDS})\\s+(?:-{1,2}[\\w-]+|[\\w./~:@=-]*[/.~=-][\\w./~:@=-]*)[^\\n]{0,300}?(?=$|\\n|[.;!?](?:\\s|$))`, "gu"),
  /\|\s*(?:ba|z)?sh\b/g,
  /\bhttps?:\/\/[^\s<>"'`]+/gi,
  /\bwww\.[^\s<>"'`]+/gi,
  /\b[\w.+-]+@[\w-]+(?:\.[\w-]+)+\b/g,
  /\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{2,5})?\b/g,
  /\b(?:localhost|127\.0\.0\.1):\d{2,5}\S*/g,
];

/** Zakresy [start, end) fragmentów wyglądających na polecenie powłoki albo adres, scalone i posortowane. */
export function marksOf(prompt: string): [number, number][] {
  const raw: [number, number][] = [];
  for (const re of MARK_RES) {
    re.lastIndex = 0;
    for (const m of prompt.matchAll(re)) {
      let s = m.index ?? 0;
      let e = s + m[0].length;
      while (s < e && /\s/.test(prompt[s])) s++;
      while (e > s && /[\s.,;:!?)]/.test(prompt[e - 1])) e--;
      if (e > s) raw.push([s, e]);
    }
  }
  raw.sort((a, b) => a[0] - b[0] || b[1] - a[1]);
  const out: [number, number][] = [];
  for (const r of raw) {
    const last = out[out.length - 1];
    if (last && r[0] <= last[1]) last[1] = Math.max(last[1], r[1]);
    else out.push([r[0], r[1]]);
  }
  return out;
}
