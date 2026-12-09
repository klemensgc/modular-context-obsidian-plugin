/** Zgłoszenie, które lokalny agent wysyła poleceniem `modularos report` po „tak” człowieka w rozmowie, i zdarzenia
 *  o przebiegu konfiguracji (`agent_op_finished`, `guide_step_marked`).
 *
 *  Limit zgłoszeń agentów (`AGENT_REPORTS_PER_HOUR`, `AGENT_REPORTS_PER_DAY`) jest zapisany na dysku
 *  (`agent-reports.json` w katalogu telemetrii, prawa 0600), więc restart usługi go nie zeruje. W tym samym pliku
 *  leżą ostatnie zgłoszenia agentów (numer, czas, rodzaj, wejście, tekst po masce), żeby człowiek mógł zobaczyć,
 *  co wyszło; plik nie opuszcza Maca. Gdy zapisu pliku nie da się zrobić, wysłane zgłoszenie liczy się w limicie
 *  w pamięci procesu (do udanego zapisu albo restartu), więc błąd zapisu nie znosi limitu.
 *
 *  Tryb startu przewodnika liczy się ze znaczników (`first-setup-started` → `setup`, `menu-started` → `menu`) per sesja,
 *  tylko w pamięci procesu. */
import { randomBytes } from "node:crypto";
import { chmodSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { AGENT_REPORTS_PER_DAY, AGENT_REPORTS_PER_HOUR, type GuideMode, type GuideStep } from "../agent-ops/wire";
import { readRegularFile, writeFileAtomic } from "./safe-io";
import { EVENTS } from "./schema";

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
/** Najwięcej ostatnich zgłoszeń agentów trzymanych do obejrzenia. */
export const AGENT_REPORTS_KEPT = 20;
export const AGENT_REPORTS_FILE = "agent-reports.json";
const CODE_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
const CODE_RE = /^MO-[2-9A-HJ-NP-Z]{6}$/;

/** Numer `MO-` + sześć znaków z alfabetu bez mylących liter, z systemowego źródła losowości (jak `ReportCode.make`). */
export function newReportCode(random: (n: number) => Buffer = randomBytes): string {
  const b = random(6);
  return "MO-" + [...b.subarray(0, 6)].map((x) => CODE_ALPHABET[x & 31]).join("");
}

export interface AgentReportRecord { code: string; at: number; kind: string; entry: string; message: string }

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

/** Plik limitu i ostatnich zgłoszeń agentów. Zły kształt = puste (plik leży w katalogu człowieka; kto może go
 *  zmienić, może też wysłać cokolwiek innym programem). */
export class AgentReportBook {
  private readonly file: string;
  /** Chwile zgłoszeń, których nie udało się zapisać w pliku (liczą się w limicie, dopisane przy następnym zapisie). */
  private unsaved: number[] = [];
  constructor(private readonly dir: string, private readonly now: () => number = Date.now) {
    this.file = join(dir, AGENT_REPORTS_FILE);
  }

  private read(): { hits: number[]; recent: AgentReportRecord[] } {
    const text = readRegularFile(this.file, 256 * 1024);
    if (text === null) return { hits: [], recent: [] };
    try {
      const o = JSON.parse(text) as unknown;
      if (!isObj(o) || o.version !== 1) return { hits: [], recent: [] };
      const t = this.now();
      const hits = (Array.isArray(o.hits) ? o.hits : []).filter((h): h is number => typeof h === "number" && Number.isFinite(h) && t - h < DAY && h <= t + 60_000);
      const recent = (Array.isArray(o.recent) ? o.recent : []).filter((r): r is AgentReportRecord => isObj(r)
        && typeof r.code === "string" && CODE_RE.test(r.code) && typeof r.at === "number" && typeof r.kind === "string"
        && typeof r.entry === "string" && typeof r.message === "string").slice(-AGENT_REPORTS_KEPT);
      return { hits, recent };
    } catch { return { hits: [], recent: [] }; }
  }

  private write(v: { hits: number[]; recent: AgentReportRecord[] }): boolean {
    try {
      mkdirSync(this.dir, { recursive: true, mode: 0o700 });
      try { chmodSync(this.dir, 0o700); } catch {}
      writeFileAtomic(this.file, JSON.stringify({ version: 1, hits: v.hits, recent: v.recent.slice(-AGENT_REPORTS_KEPT) }) + "\n");
      return true;
    } catch { return false; }
  }

  /** null = wolno; inaczej chwila (ms), od której znów wolno. */
  blockedUntil(): number | null {
    const t = this.now();
    const hits = [...this.read().hits, ...this.unsaved.filter((h) => t - h < DAY)];
    const hour = hits.filter((h) => t - h < HOUR).sort((a, b) => a - b);
    if (hour.length >= AGENT_REPORTS_PER_HOUR) return hour[0] + HOUR;
    if (hits.length >= AGENT_REPORTS_PER_DAY) return [...hits].sort((a, b) => a - b)[0] + DAY;
    return null;
  }

  /** Zapis wysłanego (albo zapisanego w kolejce) zgłoszenia: limit i tekst po masce do obejrzenia. */
  note(r: AgentReportRecord): boolean {
    const v = this.read();
    const t = this.now();
    const pending = this.unsaved.filter((h) => t - h < DAY && !v.hits.includes(h));
    v.hits.push(...pending, t);
    v.recent.push(r);
    if (this.write(v)) { this.unsaved = []; return true; }
    this.unsaved = [...pending, t];
    return false;
  }

  recent(): AgentReportRecord[] { return this.read().recent; }
}

/** Tryb startu przewodnika per sesja (tylko pamięć, najwyżej 200 sesji). */
export class GuideModes {
  private readonly bySid = new Map<string, GuideMode>();
  note(sid: string | null, step: GuideStep): void {
    if (!sid) return;
    const mode: GuideMode | null = step === "first-setup-started" ? "setup" : step === "menu-started" ? "menu" : null;
    if (!mode) return;
    this.bySid.delete(sid);
    this.bySid.set(sid, mode);
    while (this.bySid.size > 200) this.bySid.delete(this.bySid.keys().next().value as string);
  }
  of(sid: string | null): GuideMode { return (sid && this.bySid.get(sid)) || "none"; }
}

// ── Zdarzenia o przebiegu ───────────────────────────────────────────────────

const enumOf = (event: string, prop: string): readonly string[] =>
  ((EVENTS.get(event)?.properties[prop] as { values?: string[] } | undefined)?.values) ?? [];

/** Właściwości `agent_op_finished` z wartościami wyłącznie z list schematu: klucz spoza listy = `other`, powód spoza
 *  listy = `none`, wynik spoza listy = brak zdarzenia (null). */
export function agentOpProps(i: { op: string; result: string; reason?: string | null; caller: string; mode: string }): Record<string, string> | null {
  const E = "agent_op_finished";
  if (!enumOf(E, "result").includes(i.result)) return null;
  return {
    op: enumOf(E, "op").includes(i.op) ? i.op : "other",
    result: i.result,
    reason: i.reason && enumOf(E, "reason").includes(i.reason) ? i.reason : "none",
    caller: enumOf(E, "caller").includes(i.caller) ? i.caller : "other",
    guide_mode: enumOf(E, "guide_mode").includes(i.mode) ? i.mode : "none",
  };
}

/** Właściwości `guide_step_marked`; krok spoza listy schematu = brak zdarzenia (null). */
export function guideStepProps(i: { step: string; caller: string; mode: string }): Record<string, string> | null {
  const E = "guide_step_marked";
  if (!enumOf(E, "step").includes(i.step)) return null;
  return {
    step: i.step,
    caller: enumOf(E, "caller").includes(i.caller) ? i.caller : "other",
    guide_mode: enumOf(E, "guide_mode").includes(i.mode) ? i.mode : "none",
  };
}

// ── Słownik czyściciela ──────────────────────────────────────────────────────

/** Źródła nazw, które czyściciel tekstu zgłoszenia zamienia na `<name>` (każde może rzucić: wtedy pomijane). */
export interface ReportNameSources {
  owner?: () => string | null | undefined;
  groups?: () => readonly { name: string }[];
  projects?: () => readonly { label: string }[];
  /** Sesje na tablicy: tytuł i katalog roboczy (do słownika idzie nazwa folderu). */
  agents?: () => readonly { name?: string; cwd?: string }[];
  /** Multiplayer: nazwa tego Maca, login i pary (Maki i osoby). */
  multiplayer?: () => { displayName?: string | null; selfLogin?: string | null; peers: readonly { displayName?: string | null; login?: string | null }[] } | null;
}

/** Nazwy z magazynów usługi: imię właściciela, grupy, projekty, tytuły sesji i nazwy ich folderów, nazwy i loginy
 *  z Multiplayera. Bez duplikatów, bez napisów krótszych niż 3 znaki (te i tak pomija czyściciel). */
export function collectReportNames(s: ReportNameSources): string[] {
  const out = new Set<string>();
  const add = (v: unknown) => { if (typeof v === "string" && v.trim().length >= 3) out.add(v.trim()); };
  const each = (f: () => void) => { try { f(); } catch { /* źródło jest dodatkiem */ } };
  each(() => add(s.owner?.()));
  each(() => { for (const g of s.groups?.() ?? []) add(g.name); });
  each(() => { for (const p of s.projects?.() ?? []) add(p.label); });
  each(() => {
    for (const a of s.agents?.() ?? []) {
      add(a.name);
      if (typeof a.cwd === "string") add(a.cwd.replace(/\/+$/, "").split("/").pop());
    }
  });
  each(() => {
    const m = s.multiplayer?.();
    if (!m) return;
    if (m.displayName && m.displayName !== "modularOS") add(m.displayName);
    add(m.selfLogin);
    for (const p of m.peers) { add(p.displayName); add(p.login); }
  });
  return [...out];
}
