/** Model sprzątania listy agentów: lista główna ma pomagać w skupieniu, a nie się zapychać. Jedno miejsce progów i księgi; zbiór „moich” liczy dalej
 *  `computeMine` (`mine.ts`), klienci (widget, tablica, panel) tylko wyświetlają.
 *
 *  Progi (`TIDY_DEFAULTS`, nadpisywane kluczem `dockTidy` w ustawieniach demona, także `POST /api/settings {tidy}`):
 *  - skończył i obejrzany → po `seenDoneMs` (5 min) z listy głównej do „Recent”;
 *  - skończył, nieobejrzany → na liście głównej najwyżej `unseenDoneMs` (2 h), potem „Recent” (dalej `unseen`);
 *  - bezczynny po turze → po `idleMs` (30 min) bez aktywności do „Recent” (zastępuje dawne 4 h `mineHideAfterMs`);
 *  - „Recent”: tylko aktywni w ostatnich `recentWindowMs` (12 h), najwyżej `recentMax` (8), czekający przed resztą;
 *  - stare pytanie (sesja bez żywego terminala): po `staleQuestionMs` (12 h) `stale` i bez bursztynowej kropki,
 *    po `staleQuestionDropMs` (24 h) poza `mine`;
 *  - obejrzany sukces workflowu zostaje klientom `workflowSeenKeepMs` (10 min), potem znika z `workflowEnds`.
 *
 *  Księga (`TidyBook`): ręczne schowania (`POST /api/dismiss`, `POST /api/tidy`) po sessionId — trwałe w
 *  `<dockDir>/r3/tidy.json` (0600, katalog 0700, zapis atomowy), wracają same przy nowej aktywności agenta — oraz
 *  w pamięci: kiedy wiersz skończył turę i kiedy właściciel ją obejrzał (reguły 2–3). Niczego nie kasuje: sesje
 *  zostają w historii i są wznawialne. Zero *Sync (zapadka sync-spawn.test.ts). */
import { randomBytes } from "node:crypto";
import { chmod, mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";
import { dirname } from "node:path";
import { errorClass } from "../logger";
import { RetryingWriter, type WriterStatus } from "./retrying-writer";
import type { DockAgent, DockGroup } from "./dock-server";

const MIN = 60_000;
const HOUR = 60 * MIN;

/** Progi modelu sprzątania (ms; `recentMax` = liczba wierszy). */
export interface TidyRules {
  /** Skończył i obejrzany: tyle po obejrzeniu schodzi z listy głównej. */
  seenDoneMs: number;
  /** Skończył, nieobejrzany: najwyżej tyle na liście głównej. */
  unseenDoneMs: number;
  /** Bezczynny po turze: tyle bez aktywności i schodzi z listy głównej. */
  idleMs: number;
  /** „Recent”: tylko wiersze z aktywnością w tym oknie. */
  recentWindowMs: number;
  /** „Recent”: najwyżej tyle wierszy. */
  recentMax: number;
  /** Pytanie w sesji bez żywego terminala starsze niż tyle = `stale` (bez kropki „ktoś czeka”). */
  staleQuestionMs: number;
  /** …a starsze niż tyle znika z `mine`. */
  staleQuestionDropMs: number;
  /** Obejrzany sukces workflowu: tyle po obejrzeniu zostaje w `workflowEnds` dla klientów. */
  workflowSeenKeepMs: number;
}
export type TidyOverrides = Partial<TidyRules>;

export const TIDY_DEFAULTS: Readonly<TidyRules> = Object.freeze({
  seenDoneMs: 5 * MIN,
  unseenDoneMs: 2 * HOUR,
  idleMs: 30 * MIN,
  recentWindowMs: 12 * HOUR,
  recentMax: 8,
  staleQuestionMs: 12 * HOUR,
  staleQuestionDropMs: 24 * HOUR,
  workflowSeenKeepMs: 10 * MIN,
});

/** Dopuszczalne zakresy (włącznie). Czasy: 1 min – 7 dni; `recentMax`: 0–50. */
export const TIDY_LIMITS: Readonly<Record<keyof TidyRules, readonly [number, number]>> = Object.freeze({
  seenDoneMs: [MIN, 7 * 24 * HOUR], unseenDoneMs: [MIN, 7 * 24 * HOUR], idleMs: [MIN, 7 * 24 * HOUR],
  recentWindowMs: [MIN, 7 * 24 * HOUR], recentMax: [0, 50], staleQuestionMs: [MIN, 7 * 24 * HOUR],
  staleQuestionDropMs: [MIN, 7 * 24 * HOUR], workflowSeenKeepMs: [0, 7 * 24 * HOUR],
});
export const TIDY_KEYS = Object.keys(TIDY_DEFAULTS) as (keyof TidyRules)[];

/** Chwila schowania a pierwsza „nowa” aktywność: krótszy odstęp to jeszcze ta sama tura (koniec przy kliknięciu). */
export const DISMISS_GRACE_MS = 2_000;
const DISMISS_STORE_MAX = 256;
/** Schowanie bez nowej aktywności starsze niż tyle wypada z księgi (wiersz i tak wyszedł już z okna „Recent”). */
const DISMISS_KEEP_MS = 30 * 24 * HOUR;
const TURNS_MAX = 512;
const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;

const validValue = (k: keyof TidyRules, v: unknown): v is number =>
  typeof v === "number" && Number.isInteger(v) && v >= TIDY_LIMITS[k][0] && v <= TIDY_LIMITS[k][1];

/** `dockTidy` z pliku (ręcznie edytowalny): zostają wyłącznie znane klucze z poprawną wartością. */
export function sanitizeTidyOverrides(raw: unknown): TidyOverrides {
  const out: TidyOverrides = {};
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  for (const k of TIDY_KEYS) {
    const v = (raw as Record<string, unknown>)[k];
    if (validValue(k, v)) out[k] = v;
  }
  return out;
}

/** Ciało `tidy` w POST /api/settings: każdy klucz sprawdzony; `null` zdejmuje nadpisanie (wraca domyślna).
 *  Zwraca nadpisania po zmianie albo nazwę pierwszego złego pola. */
export function parseTidyPatch(current: TidyOverrides, raw: unknown): { ok: true; tidy: TidyOverrides } | { ok: false; field: string } {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return { ok: false, field: "tidy" };
  const next: TidyOverrides = { ...current };
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    if (!(TIDY_KEYS as string[]).includes(k)) return { ok: false, field: `tidy.${k}` };
    const key = k as keyof TidyRules;
    if (v === null) { delete next[key]; continue; }
    if (!validValue(key, v)) return { ok: false, field: `tidy.${k}` };
    next[key] = v;
  }
  return { ok: true, tidy: next };
}

/** Progi obowiązujące: domyślne + nadpisania właściciela. */
export function effectiveTidyRules(o?: TidyOverrides | null): TidyRules {
  return { ...TIDY_DEFAULTS, ...sanitizeTidyOverrides(o ?? {}) };
}

// ── Księga ───────────────────────────────────────────────────────────────────────────────────────

interface DismissEntry { at: number; group: DockGroup }
interface TurnEntry { doneAt: number; seenAt: number | null }
/** Fakty księgi o wierszu dla `computeMine`. */
export interface RowTidy {
  /** Schowany ręcznie (gest) i bez nowej aktywności od tej chwili. */
  dismissed?: boolean;
  /** Koniec bieżącej tury (pierwsza obserwacja `done`; przybliżenie: ostatni znak życia). */
  doneAt?: number | null;
  /** Właściciel obejrzał koniec tej tury (wejście do terminala, OK, panel). */
  seenAt?: number | null;
}
/** Nowa aktywność wiersza po chwili schowania (`at`, grupa w chwili schowania) — wtedy schowanie się kończy. */
export type TidyFresh = (a: DockAgent, at: number, group: DockGroup) => boolean;

export interface TidyBookOptions {
  /** Plik schowań; null = tylko w pamięci (tryb embedded, testy). */
  file: string | null;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export class TidyError extends Error {
  constructor(readonly status: number, readonly code: "bad-request" | "unknown" | "no-session" | "pinned" | "working" | "unknown-project") { super(code); }
}

const keyOf = (a: DockAgent): string => a.sessionId || a.id;
const lastActiveOf = (a: DockAgent, now: number): number =>
  typeof a.lastActive === "number" ? a.lastActive : typeof a.ageMs === "number" ? now - a.ageMs : now;

export class TidyBook {
  private dismissed = new Map<string, DismissEntry>();
  private turns = new Map<string, TurnEntry>();
  private closed = false;
  /** Kod błędu odczytu pliku, który istnieje, ale nie da się go przeczytać: zapis zablokowany. */
  private unreadable: string | null = null;
  private readonly writer: RetryingWriter;

  constructor(private readonly o: TidyBookOptions) {
    this.writer = new RetryingWriter({
      write: () => this.writeState(this.o.file!),
      onError: (e) => this.o.log?.("tidy.save-failed", { code: errorClass(e) }),
    });
  }

  /** Odczyt schowań z dysku; zły albo brak pliku = start od zera (+ log klasy przy złym pliku). */
  async load(): Promise<void> {
    if (!this.o.file) return;
    let text: string;
    try { text = await readFile(this.o.file, "utf8"); }
    catch (e) {
      // Brak pliku = start od zera. Inny błąd (np. brak uprawnień): start od zera bez nadpisywania pliku.
      if (errorClass(e) !== "ENOENT") {
        this.unreadable = errorClass(e);
        this.o.log?.("tidy.read-error", { code: this.unreadable });
      }
      return;
    }
    try {
      const raw = JSON.parse(text);
      const list = raw && typeof raw.dismissed === "object" && !Array.isArray(raw.dismissed) ? raw.dismissed : {};
      const entries: [string, DismissEntry][] = [];
      for (const [sid, v] of Object.entries(list as Record<string, any>)) {
        if (!SID_RE.test(sid) || !v || typeof v.at !== "number" || !Number.isFinite(v.at)) continue;
        const group: DockGroup = ["needs", "working", "done", "idle", "terminal"].includes(v.group) ? v.group : "idle";
        entries.push([sid, { at: v.at, group }]);
      }
      entries.sort((a, b) => a[1].at - b[1].at);
      for (const [sid, e] of entries) if (!this.dismissed.has(sid)) this.dismissed.set(sid, e);
      while (this.dismissed.size > DISMISS_STORE_MAX) this.dismissed.delete(this.dismissed.keys().next().value!);
    } catch { this.o.log?.("tidy.load-failed", {}); }
  }

  /** Przegląd wierszy (każdy collect, po S7): koniec i obejrzenie tury, koniec schowania przy nowej aktywności. */
  observe(rows: readonly DockAgent[], now: number, fresh: TidyFresh): void {
    if (this.closed) return;
    let changed = false;
    for (const a of rows) {
      if (a.closed) continue;
      const key = keyOf(a);
      const rec = this.turns.get(key);
      if (a.group === "working" || a.group === "needs") this.turns.delete(key);
      else if (a.group === "done") {
        if (!rec) this.turns.set(key, { doneAt: Math.min(now, lastActiveOf(a, now)), seenAt: null });
      } else if (rec && rec.seenAt === null) {
        // done → idle bez nowej tury: obejrzane (klik na tablicy/w widgecie, karta panelu zdjęta) — dock-model.
        rec.seenAt = now;
      }
      const d = a.sessionId ? this.dismissed.get(a.sessionId) : undefined;
      if (d) {
        let back = false;
        try { back = fresh(a, d.at, d.group) === true; } catch { back = false; }
        if (back) {
          this.dismissed.delete(a.sessionId!);
          changed = true;
          this.o.log?.("tidy.back", {});
        }
      }
    }
    while (this.turns.size > TURNS_MAX) this.turns.delete(this.turns.keys().next().value!);
    for (const [sid, e] of this.dismissed) if (now - e.at > DISMISS_KEEP_MS) { this.dismissed.delete(sid); changed = true; }
    if (changed) this.persist();
  }

  /** Fakty wiersza dla `computeMine`. */
  info(a: DockAgent): RowTidy {
    const t = this.turns.get(keyOf(a));
    return {
      ...(a.sessionId && this.dismissed.has(a.sessionId) ? { dismissed: true } : {}),
      ...(t ? { doneAt: t.doneAt, seenAt: t.seenAt } : {}),
    };
  }

  /** Obejrzenie końca tury poza zmianą grupy (OK alarmu na module). */
  markSeen(a: Pick<DockAgent, "id" | "sessionId">, now: number): void {
    const t = this.turns.get(a.sessionId || a.id);
    if (t && t.seenAt === null) t.seenAt = now;
  }

  isDismissed(sid: string | null | undefined): boolean {
    return !!sid && this.dismissed.has(sid);
  }

  /** Schowanie sesji (gest). Trwałe; wraca przy nowej aktywności (`observe`). */
  dismiss(sid: string, group: DockGroup, now: number): void {
    if (!SID_RE.test(sid)) throw new TidyError(400, "bad-request");
    this.dismissed.delete(sid);
    this.dismissed.set(sid, { at: now, group });
    while (this.dismissed.size > DISMISS_STORE_MAX) this.dismissed.delete(this.dismissed.keys().next().value!);
    this.persist();
  }

  /** Cofnięcie schowania (telefon: Undo i „Unhide”); false = sesja nie była schowana. */
  undismiss(sid: string): boolean {
    if (!this.dismissed.delete(sid)) return false;
    this.persist();
    return true;
  }

  get dismissedCount(): number { return this.dismissed.size; }

  /** Zapis atomowy w tle (tmp + rename, 0600 w katalogu 0700); zapisy łączone — jeden w locie; nieudany ponawiany.
   *  Nieczytelny plik z load() nie jest nadpisywany: zmiany zostają w pamięci tej sesji. */
  private persist(): void {
    if (!this.o.file || this.closed || this.unreadable) return;
    this.writer.request();
  }

  private async writeState(file: string): Promise<void> {
    const dismissed: Record<string, DismissEntry> = {};
    for (const [sid, e] of this.dismissed) dismissed[sid] = { ...e };
    const body = JSON.stringify({ version: 1, dismissed });
    const tmp = `${file}.${randomBytes(4).toString("hex")}.tmp`;
    try {
      await mkdir(dirname(file), { recursive: true, mode: 0o700 });
      await chmod(dirname(file), 0o700).catch(() => undefined);
      await writeFile(tmp, body, { mode: 0o600 });
      await rename(tmp, file);
    } catch (e) {
      await unlink(tmp).catch(() => undefined);
      throw e;
    }
  }

  /** Czeka na trwający zapis i od razu próbuje zaległy (shutdown, testy). */
  async flush(): Promise<void> {
    await this.writer.flush();
  }

  /** Stan zapisu dla /api/health: nieudane zapisy, zmiana czekająca na dysk, plik nieczytelny. */
  saveStatus(): WriterStatus & { unreadable: string | null } {
    return { ...this.writer.status(), unreadable: this.unreadable };
  }

  close(): void { this.closed = true; this.writer.stop(); }
}
