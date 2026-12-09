/** R3 C1 — księga końców ważnych workflowów (S3; kontrakt R3 §1, §3.4, §6.2 pkt 3–4): koniec zostaje chwilę
 *  widoczny, a po obejrzeniu wyników zmienia się w zieloną kropkę. Jedno miejsce, w którym demon liczy „koniec do obejrzenia” i „obejrzane” — widget, moduł i tablica tylko
 *  czytają `workflowEnds` i zgłaszają obejrzenie.
 *
 *  - **Wpis**: przejście przebiegu (`WorkflowRun`) wiersza z `mine` (visible ∪ others) z `running` do `done`/`stopped`
 *    (albo przebieg zakończony, którego biegu nie widzieliśmy, z końcem po starcie księgi) i długość
 *    `endedAt − startedAt ≥ minTurnMs` (ten sam próg co D6/S7). Jeden wpis na przebieg; emisja do `R3Bridge`.
 *  - **Obejrzane** — pierwsze z sześciu dróg (`seenVia`): `focus` (fokus terminala wiersza: widget, tablica „Open”,
 *    /api/focus-tab), `open`/`ok` (POST /api/workflow-ends/seen z karty), `ack` (OK alarmu na module), `panel` (karta
 *    TO REVIEW w panelu pluginu zdjęta albo terminal sesji stał się aktywny po końcu), `prompt` (nowy prompt
 *    właściciela ≥ 60 s po końcu).
 *  - **Retencja**: nieobejrzany do 24 h od końca; obejrzany do pierwszego z: nowy przebieg tej sesji, sesja zniknęła
 *    z wierszy na dłużej niż minutę, 12 h od obejrzenia. Widok: najwyżej 20, najnowszy pierwszy.
 *  - **Klientom** (sprzątanie 16.11, reguła 7): obejrzany sukces zostaje w widoku `keepSeenMs` (10 min) jako zielona
 *    kropka, potem znika z `workflowEnds`; porażka zostaje do OK (`seenVia` `ok`/`ack`), potem tak samo. Wpis zamknięty
 *    gestem „Clear finished” (`clearSucceeded`) znika od razu. Księga pamięta dłużej (retencja wyżej).
 *  - **Restart**: księga trwała w `<dockDir>/r3/workflow-ends.json` (0600, katalog 0700, zapis atomowy). Przebieg
 *    zakończony PRZED startem księgi, którego w niej nie ma, trafia do niej od razu jako obejrzany (`seenVia: null`,
 *    bez emisji) — po restarcie żadnych starych kart.
 *  Zero *Sync (zapadka sync-spawn.test.ts): odczyt i zapis przez fs/promises. */
import { randomBytes } from "node:crypto";
import { chmod, mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";
import { dirname } from "node:path";
import { errorClass } from "../logger";
import { RetryingWriter, type WriterStatus } from "./retrying-writer";
import type { DockAgent } from "./dock-server";
import type { WorkflowRun } from "./workflows";
import type { R3WorkflowEnd, R3WorkflowOutcome } from "./r3-bridge";
import { isMineRow } from "./mine";

export type WorkflowSeenVia = "focus" | "open" | "ok" | "ack" | "panel" | "prompt";
export interface WorkflowEnd extends R3WorkflowEnd {
  tabId?: string;
  seenAt: number | null;
  seenVia: WorkflowSeenVia | null;
  /** Sprzątanie: zamknięty gestem „Clear finished” (chwila) — poza widokiem klientów; pole wewnętrzne księgi. */
  clearedAt?: number;
  /** Sprzątanie: porażka potwierdzona OK (karta albo moduł), także gdy wcześniej obejrzana inaczej; pole wewnętrzne. */
  okAt?: number;
  /** Wynik wywnioskowany z ciszy (przebieg bez rekordu końcowego): tymczasowy, rekord końcowy go zastępuje; pole wewnętrzne. */
  inferred?: true;
}

export const WORKFLOW_ENDS_VIEW_MAX = 20;
const STORE_MAX = 64;
export const WORKFLOW_END_UNSEEN_MS = 24 * 3_600_000;
export const WORKFLOW_END_SEEN_MS = 12 * 3_600_000;
/** Sesja nieobecna w wierszach tyle ms = „wiersz zamknięty” (krótka przerwa hosta nie zdejmuje kropki). */
const GONE_MS = 60_000;
/** Prompt właściciela liczy się jako obejrzenie dopiero tyle po końcu (krótka odpowiedź przy końcu = nie patrzył). */
export const WORKFLOW_SEEN_PROMPT_MS = 60_000;
export const WF_ID_RE = /^wf_[A-Za-z0-9_-]{1,64}$/;

export interface WorkflowEndLedgerOptions {
  /** Plik księgi; null = tylko w pamięci (tryb embedded, testy). */
  file: string | null;
  now: () => number;
  emit?: (e: R3WorkflowEnd) => void;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export function runOutcome(r: WorkflowRun): R3WorkflowOutcome {
  if (r.outcome === "completed" || r.outcome === "failed" || r.outcome === "killed") return r.outcome;
  return r.state === "stopped" ? "killed" : "completed";
}

export function runEndedAt(r: WorkflowRun): number {
  return typeof r.endedAt === "number" && Number.isFinite(r.endedAt) ? r.endedAt : r.updatedAt;
}

function phaseCounts(r: WorkflowRun): { done: number; total: number } {
  const phases = Array.isArray(r.phases) ? r.phases : [];
  return { done: phases.filter((p) => p.total > 0 && p.done >= p.total).length, total: phases.length };
}

function sanitizeEntry(v: unknown): WorkflowEnd | null {
  if (!v || typeof v !== "object") return null;
  const o = v as Record<string, any>;
  const num = (x: unknown) => typeof x === "number" && Number.isFinite(x);
  const pair = (x: any) => x && num(x.done) && num(x.total) ? { done: x.done, total: x.total } : null;
  if (typeof o.id !== "string" || !WF_ID_RE.test(o.id) || typeof o.rowId !== "string" || typeof o.sessionId !== "string") return null;
  if (!["completed", "failed", "killed"].includes(o.outcome) || !num(o.startedAt) || !num(o.endedAt)) return null;
  const phases = pair(o.phases), agents = pair(o.agents);
  if (!phases || !agents) return null;
  const via = ["focus", "open", "ok", "ack", "panel", "prompt"].includes(o.seenVia) ? o.seenVia as WorkflowSeenVia : null;
  return {
    id: o.id, rowId: o.rowId, sessionId: o.sessionId, ...(typeof o.tabId === "string" ? { tabId: o.tabId } : {}),
    name: typeof o.name === "string" ? o.name.slice(0, 200) : "", outcome: o.outcome, startedAt: o.startedAt, endedAt: o.endedAt,
    phases, agents, seenAt: num(o.seenAt) ? o.seenAt : null, seenVia: num(o.seenAt) ? via : null,
    ...(num(o.clearedAt) ? { clearedAt: o.clearedAt } : {}),
    ...(num(o.okAt) ? { okAt: o.okAt } : {}),
    ...(o.inferred === true ? { inferred: true as const } : {}),
  };
}

/** Przebieg bez wyniku z rekordu końcowego (stan wywnioskowany z ciszy dziennika). */
const isInferred = (r: WorkflowRun): boolean => r.outcome !== "completed" && r.outcome !== "failed" && r.outcome !== "killed";

export class WorkflowEndLedger {
  private entries: WorkflowEnd[] = [];
  /** id przebiegu → ostatni zaobserwowany stan (`running` / koniec). */
  private lastState = new Map<string, string>();
  /** sessionId → pierwsza chwila, gdy sesji zabrakło w wierszach. */
  private missingSince = new Map<string, number>();
  /** Końce już zapisane i usunięte z księgi (obejrzane, retencja) → czy wynik był wywnioskowany. Czytnik zwraca zakończone
   *  przebiegi jeszcze przez chwilę: bez tej pamięci usunięty koniec wracałby jako nowy. */
  private dropped = new Map<string, boolean>();
  private readonly startedAt: number;
  private closed = false;
  /** Kod błędu odczytu pliku, który istnieje, ale nie da się go przeczytać: zapis zablokowany. */
  private unreadable: string | null = null;
  private readonly writer: RetryingWriter;

  constructor(private readonly o: WorkflowEndLedgerOptions) {
    this.startedAt = o.now();
    this.writer = new RetryingWriter({
      write: () => this.writeState(this.o.file!),
      onError: (e) => this.o.log?.("wfend.save-failed", { code: errorClass(e) }),
    });
  }

  /** Odczyt księgi z dysku; zły albo brak pliku = start od zera (+ log klasy przy złym pliku). */
  async load(): Promise<void> {
    if (!this.o.file) return;
    let text: string;
    try { text = await readFile(this.o.file, "utf8"); }
    catch (e) {
      // Brak pliku = start od zera. Inny błąd (np. brak uprawnień): start od zera bez nadpisywania pliku.
      if (errorClass(e) !== "ENOENT") {
        this.unreadable = errorClass(e);
        this.o.log?.("wfend.read-error", { code: this.unreadable });
      }
      return;
    }
    try {
      const raw = JSON.parse(text);
      const list = Array.isArray(raw?.entries) ? raw.entries : [];
      const known = new Set(this.entries.map((e) => e.id));
      for (const v of list) {
        const e = sanitizeEntry(v);
        if (e && !known.has(e.id)) { this.entries.push(e); known.add(e.id); }
      }
      this.entries.sort((a, b) => b.endedAt - a.endedAt);
      this.entries = this.entries.slice(0, STORE_MAX);
    } catch { this.o.log?.("wfend.load-failed", {}); }
  }

  /** Przegląd wierszy (każdy collect). `rowTab` = id wiersza → tabId (ta sama migawka). */
  observe(rows: readonly DockAgent[], now: number, minTurnMs: number, rowTab?: ReadonlyMap<string, string>): void {
    if (this.closed) return;
    let changed = false;
    const present = new Set<string>();
    for (const a of rows) {
      if (a.closed || !a.sessionId) continue;
      present.add(a.sessionId);
      if (!isMineRow(a)) continue;
      for (const r of a.workflows ?? []) {
        if (!r || typeof r.id !== "string" || !WF_ID_RE.test(r.id)) continue;
        const prev = this.lastState.get(r.id);
        const ended = r.state !== "running";
        this.lastState.set(r.id, ended ? "ended" : "running");
        if (!ended) {
          // Nowy przebieg tej sesji: obejrzane końce sesji schodzą.
          if (prev === undefined) changed = this.dropSeenOf(a.sessionId, r.startedAt) || changed;
          continue;
        }
        const known = this.entries.find((e) => e.id === r.id);
        if (known) {
          if (known.inferred && !isInferred(r)) changed = this.settle(known, r) || changed;
          continue;
        }
        // Usunięty koniec nie wraca; wyjątek: wynik wywnioskowany, który rekord końcowy zmienia na porażkę.
        const wasInferred = this.dropped.get(r.id);
        if (wasInferred !== undefined && !(wasInferred && !isInferred(r) && runOutcome(r) !== "completed")) continue;
        this.dropped.delete(r.id);
        const endedAt = runEndedAt(r);
        if (endedAt - r.startedAt < Math.max(0, minTurnMs)) continue;
        const sawRun = prev === "running";
        const stale = !sawRun && endedAt < this.startedAt;
        const entry: WorkflowEnd = {
          id: r.id, rowId: a.id, sessionId: a.sessionId, ...(rowTab?.get(a.id) ? { tabId: rowTab.get(a.id)! } : {}),
          name: typeof r.name === "string" ? r.name.slice(0, 200) : "", outcome: runOutcome(r), startedAt: r.startedAt, endedAt,
          phases: phaseCounts(r), agents: { done: r.done, total: r.total },
          seenAt: stale ? now : null, seenVia: null, ...(isInferred(r) ? { inferred: true as const } : {}),
        };
        this.entries.unshift(entry);
        changed = true;
        if (stale) continue;
        this.o.log?.("wfend.record", { outcome: entry.outcome });
        this.emitEntry(entry);
      }
    }
    for (const sid of new Set(this.entries.map((e) => e.sessionId))) {
      if (present.has(sid)) { this.missingSince.delete(sid); continue; }
      if (!this.missingSince.has(sid)) this.missingSince.set(sid, now);
    }
    changed = this.prune(now) || changed;
    if (this.lastState.size > 1024) for (const id of [...this.lastState.keys()].slice(0, this.lastState.size - 1024)) this.lastState.delete(id);
    if (changed) this.persist();
  }

  /** Rekord końcowy przyszedł po wyniku wywnioskowanym: wynik, czas końca i liczby z rekordu. Inny wynik niż sukces wraca jako
   *  nieobejrzany i niezamknięty (porażka zostaje do OK) i jest zgłaszany ponownie; ten sam wynik tylko się utrwala. */
  private settle(e: WorkflowEnd, r: WorkflowRun): boolean {
    const outcome = runOutcome(r);
    const changedOutcome = outcome !== e.outcome;
    e.outcome = outcome;
    e.endedAt = runEndedAt(r);
    e.phases = phaseCounts(r);
    e.agents = { done: r.done, total: r.total };
    delete e.inferred;
    if (changedOutcome && outcome !== "completed") {
      e.seenAt = null;
      e.seenVia = null;
      delete e.clearedAt;
      delete e.okAt;
      this.o.log?.("wfend.record", { outcome });
      this.emitEntry(e);
    }
    this.entries.sort((a, b) => b.endedAt - a.endedAt);
    return true;
  }

  private emitEntry(entry: WorkflowEnd): void {
    if (!this.o.emit) return;
    const { seenAt: _s, seenVia: _v, tabId: _t, clearedAt: _c, okAt: _o, inferred: _i, ...pub } = entry;
    try { this.o.emit({ ...pub, phases: { ...pub.phases }, agents: { ...pub.agents } }); } catch { /* emisja jest dodatkiem */ }
  }

  private remember(gone: WorkflowEnd[]): void {
    for (const e of gone) this.dropped.set(e.id, e.inferred === true);
    if (this.dropped.size > 1024) for (const id of [...this.dropped.keys()].slice(0, this.dropped.size - 1024)) this.dropped.delete(id);
  }

  /** Wpis po rowId z chwili końca albo po sessionId (po przeładowaniu pluginu id wiersza się zmienia). */
  private matches(e: WorkflowEnd, rowId: string | null, sessionId: string | null): boolean {
    return (!!rowId && e.rowId === rowId) || (!!sessionId && e.sessionId === sessionId);
  }

  /** Obejrzenie wszystkich nieobejrzanych końców wiersza/sesji (fokus, ack, panel, prompt). `endedBefore` = tylko
   *  końce wcześniejsze niż ta chwila (prompt: ≥ 60 s po końcu). Zwraca liczbę oznaczonych. */
  markSeenFor(rowId: string | null, sessionId: string | null, via: WorkflowSeenVia, now: number, endedBefore = Infinity): number {
    let n = 0;
    for (const e of this.entries) {
      // OK na module potwierdza porażkę także wtedy, gdy była już obejrzana inaczej (sprzątanie, reguła 7).
      if (via === "ack" && e.outcome !== "completed" && e.okAt === undefined && this.matches(e, rowId, sessionId) && e.endedAt <= now
        && e.seenAt !== null) { e.okAt = now; this.persist(); }
      if (e.seenAt !== null || !this.matches(e, rowId, sessionId) || e.endedAt > endedBefore || e.endedAt > now) continue;
      e.seenAt = now;
      e.seenVia = via;
      n++;
      this.o.log?.("wfend.seen", { via });
    }
    if (n) this.persist();
    return n;
  }

  /** POST /api/workflow-ends/seen: idempotentne (drugi raz = pierwsze `seenAt`); null = nieznany przebieg. */
  markSeen(id: string, via: "open" | "ok", now: number): { id: string; seenAt: number } | null {
    const e = this.entries.find((x) => x.id === id);
    if (!e) return null;
    if (via === "ok" && e.outcome !== "completed" && e.okAt === undefined) { e.okAt = now; if (e.seenAt !== null) this.persist(); }
    if (e.seenAt === null) {
      e.seenAt = now;
      e.seenVia = via;
      this.o.log?.("wfend.seen", { via });
      this.persist();
    }
    return { id: e.id, seenAt: e.seenAt };
  }

  /** Pole `workflowEnds` (§3.4): najnowszy pierwszy, najwyżej 20. Z `keep` (sprzątanie, reguła 7) bez wpisów
   *  zamkniętych gestem, bez obejrzanych sukcesów starszych niż `keep.seenMs` od obejrzenia i bez porażek potwierdzonych
   *  OK dawniej niż `keep.seenMs`. Pole `clearedAt` nie wychodzi do klientów. */
  view(keep?: { now: number; seenMs: number }): WorkflowEnd[] {
    const shown = keep ? this.entries.filter((e) => !this.hiddenFromClients(e, keep.now, keep.seenMs)) : this.entries;
    return shown.slice(0, WORKFLOW_ENDS_VIEW_MAX).map((e) => {
      const { clearedAt: _c, okAt: _o, inferred: _i, ...pub } = e;
      return { ...pub, phases: { ...e.phases }, agents: { ...e.agents } };
    });
  }

  private hiddenFromClients(e: WorkflowEnd, now: number, seenMs: number): boolean {
    if (typeof e.clearedAt === "number") return true;
    if (e.seenAt === null) return false;
    if (e.outcome === "completed") return now - e.seenAt > seenMs;
    // Porażka zostaje do OK (karta „OK” albo OK na module), potem jak sukces.
    const okAt = e.okAt ?? (e.seenVia === "ok" || e.seenVia === "ack" ? e.seenAt : null);
    return okAt !== null && now - okAt > seenMs;
  }

  /** „Clear finished” (POST /api/tidy): sukcesy oznaczone jako obejrzane (`ok`) i zamknięte — znikają z widoku od razu.
   *  Porażki zostają do OK. Zwraca liczbę zamkniętych. `only` (WP-FOLLOW-CUSTOMIZE, filtr projektu) = tylko sesje projektu. */
  clearSucceeded(now: number, only?: (sessionId: string) => boolean): number {
    let n = 0;
    for (const e of this.entries) {
      if (e.outcome !== "completed" || typeof e.clearedAt === "number" || e.endedAt > now) continue;
      if (only && !only(e.sessionId)) continue;
      if (e.seenAt === null) { e.seenAt = now; e.seenVia = "ok"; }
      e.clearedAt = now;
      n++;
    }
    if (n) { this.o.log?.("wfend.cleared", { n }); this.persist(); }
    return n;
  }

  /** Końce z przedziału [from, to] (karta powrotu, `away.workflows`). */
  endedBetween(from: number, to: number): WorkflowEnd[] {
    return this.entries.filter((e) => e.endedAt >= from && e.endedAt <= to);
  }

  /** Nieobejrzane końce sesji (S7: wiersz ze świeżym ważnym końcem nie podlega regule krótkiej tury). */
  hasUnseenFor(sessionId: string | null | undefined): boolean {
    return !!sessionId && this.entries.some((e) => e.sessionId === sessionId && e.seenAt === null);
  }

  private dropSeenOf(sessionId: string, startedAt: number): boolean {
    const before = this.entries.length;
    const drop = (e: WorkflowEnd) => e.sessionId === sessionId && e.seenAt !== null && startedAt > e.endedAt;
    this.remember(this.entries.filter(drop));
    this.entries = this.entries.filter((e) => !drop(e));
    return this.entries.length !== before;
  }

  private prune(now: number): boolean {
    const before = this.entries.length;
    const keep = (e: WorkflowEnd) => {
      if (e.seenAt === null) return now - e.endedAt <= WORKFLOW_END_UNSEEN_MS;
      if (now - e.seenAt > WORKFLOW_END_SEEN_MS) return false;
      const gone = this.missingSince.get(e.sessionId);
      return gone === undefined || now - gone <= GONE_MS;
    };
    this.remember(this.entries.filter((e) => !keep(e)));
    this.entries = this.entries.filter(keep);
    if (this.entries.length > STORE_MAX) { this.remember(this.entries.slice(STORE_MAX)); this.entries = this.entries.slice(0, STORE_MAX); }
    return this.entries.length !== before;
  }

  /** Zapis atomowy w tle (tmp + rename, 0600 w katalogu 0700); zapisy łączone — jeden w locie; nieudany ponawiany.
   *  Nieczytelny plik z load() nie jest nadpisywany: zmiany zostają w pamięci tej sesji. */
  private persist(): void {
    if (!this.o.file || this.closed || this.unreadable) return;
    this.writer.request();
  }

  private async writeState(file: string): Promise<void> {
    const body = JSON.stringify({ version: 1, entries: this.entries });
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
