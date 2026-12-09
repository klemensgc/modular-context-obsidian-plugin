/** Model i wysiłek wywołań `claude -p` Glauki. Dwie grupy: rozmowa (odpowiedzi, szkice, doradcy, notatki) i czytanie
 *  agentów (karty). Wartości pochodzą z ustawień albo z prośby w rozmowie, ale do argv trafia wyłącznie wartość z
 *  zamkniętej listy: model z `GLAUKA_MODELS`, wysiłek z `CLAUDE_EFFORTS`. Cokolwiek innego zostaje poza argv.
 *
 *  Zachowanie CLI (Claude Code 2.1.329): nieznany poziom = ostrzeżenie na stderr i kod 0; poziom, którego model nie ma,
 *  CLI obniża sam. Wysiłku faktycznie użytego wynik nie podaje, więc interfejs pokazuje wysiłek zamówiony. Model, który
 *  naprawdę odpowiedział, stoi w kluczach `result.modelUsage` (nie w `system/init.model`). Tryb `plan` zmienia model
 *  `haiku`, więc Glauka go nie używa. Zmienna `CLAUDE_CODE_EFFORT_LEVEL` przebija `--effort`, dlatego środowisko dziecka
 *  jej nie dostaje (podobnie `CLAUDECODE` i `CLAUDE_EFFORT` sesji nadrzędnej).
 *
 *  Ponowienie: kod wyjścia różny od zera albo `result.is_error` z treścią o wysiłku = jedno ponowienie bez `--effort`
 *  (poziom oznaczony jako nieprzyjęty); z `model_not_found` albo „issue with the selected model” = jedno ponowienie bez
 *  `--model`. Proces zabity po limicie czasu nie jest ponawiany. */
import type { ExecFileException } from "node:child_process";

export const GLAUKA_MODELS = ["haiku", "sonnet", "opus"] as const;
export type GlaukaModel = typeof GLAUKA_MODELS[number];
/** Poziomy, które CLI przyjmuje (`claude --help`). Tylko te mogą stanąć po `--effort`. */
export const CLAUDE_EFFORTS = ["low", "medium", "high", "xhigh", "max"] as const;
export type ClaudeEffort = typeof CLAUDE_EFFORTS[number];
/** Poziomy do wyboru w Ustawieniach i w rozmowie. `xhigh` i `max` zostają dla sesji, które Glauka uruchamia. */
export const GLAUKA_EFFORTS = ["low", "medium", "high"] as const;
export type GlaukaEffort = typeof GLAUKA_EFFORTS[number];
export const MODEL_GROUPS = ["conversation", "reading"] as const;
export type ModelGroup = typeof MODEL_GROUPS[number];

export interface ModelChoice { model: GlaukaModel; effort: GlaukaEffort }
export interface GlaukaModelSettings { conversation: ModelChoice; reading: ModelChoice }
/** Zmiana ustawień: grupa → model i/lub wysiłek. */
export type GlaukaModelPatch = { [G in ModelGroup]?: Partial<ModelChoice> };
/** Prośba z rozmowy na jeden wątek: sam model, sam wysiłek albo oba. */
export type ModelOverride = Partial<ModelChoice>;

export const DEFAULT_MODEL_SETTINGS: Readonly<GlaukaModelSettings> = Object.freeze({
  conversation: Object.freeze({ model: "sonnet", effort: "medium" }) as ModelChoice,
  reading: Object.freeze({ model: "sonnet", effort: "low" }) as ModelChoice,
});

export const isGlaukaModel = (v: unknown): v is GlaukaModel => (GLAUKA_MODELS as readonly unknown[]).includes(v);
export const isGlaukaEffort = (v: unknown): v is GlaukaEffort => (GLAUKA_EFFORTS as readonly unknown[]).includes(v);
export const isClaudeEffort = (v: unknown): v is ClaudeEffort => (CLAUDE_EFFORTS as readonly unknown[]).includes(v);
export const isModelGroup = (v: unknown): v is ModelGroup => (MODEL_GROUPS as readonly unknown[]).includes(v);

/** Limit jednego wywołania rozmowy. Wyższy wysiłek myśli dłużej, więc dostaje dłuższy limit. */
export const MODEL_MS_BASE = 45_000;
export const MODEL_MS_HIGH = 90_000;
export function modelTimeoutMs(effort: unknown): number { return effort === "high" || effort === "xhigh" || effort === "max" ? MODEL_MS_HIGH : MODEL_MS_BASE; }

/** Flagi modelu i wysiłku dla argv. Model spoza listy = model domyślny (`sonnet`), wysiłek spoza listy = bez flagi.
 *  `drop` usuwa flagę przy ponowieniu (bez `--model` CLI bierze własny model domyślny). */
export function modelArgs(choice: { model?: unknown; effort?: unknown } | null | undefined, drop: { model?: boolean; effort?: boolean } = {}): string[] {
  const out: string[] = [];
  if (!drop.model) out.push("--model", isGlaukaModel(choice?.model) ? choice!.model as string : DEFAULT_MODEL_SETTINGS.conversation.model);
  if (!drop.effort && isClaudeEffort(choice?.effort)) out.push("--effort", choice!.effort as string);
  return out;
}

/** Zmienne sesji nadrzędnej, które zmieniają model albo wysiłek dziecka. */
export const STRIPPED_ENV = ["CLAUDE_CODE_EFFORT_LEVEL", "CLAUDECODE", "CLAUDE_EFFORT"] as const;
/** Środowisko procesu `claude`: kopia bez zmiennych z `STRIPPED_ENV`. */
export function childEnv(base: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...base };
  for (const k of STRIPPED_ENV) delete env[k];
  return env;
}

const MODEL_ID_RE = /^[a-z0-9][a-z0-9.\-_]{0,63}$/;
/** Obiekt wyniku (`type:"result"`) z wyjścia `--output-format json` albo `stream-json`; brak = null. */
export function resultObject(stdout: string): Record<string, unknown> | null {
  const text = String(stdout ?? "").trim();
  if (!text) return null;
  try {
    const j = JSON.parse(text);
    if (j && typeof j === "object" && !Array.isArray(j)) return j as Record<string, unknown>;
  } catch { /* stream-json: po linii */ }
  let out: Record<string, unknown> | null = null;
  for (const line of text.split("\n")) {
    try { const j = JSON.parse(line); if (j && typeof j === "object" && j.type === "result") out = j; } catch { /* nie JSON */ }
  }
  return out;
}

/** Model, który naprawdę odpowiedział: klucz `result.modelUsage` z największą liczbą tokenów wyjścia. Klucz o złym
 *  kształcie jest pomijany; brak pola = null. */
export function modelUsed(result: Record<string, unknown> | null): string | null {
  const mu = result?.modelUsage;
  if (!mu || typeof mu !== "object" || Array.isArray(mu)) return null;
  let best: string | null = null, top = -1;
  for (const [k, v] of Object.entries(mu as Record<string, unknown>)) {
    if (!MODEL_ID_RE.test(k)) continue;
    const o = v && typeof v === "object" ? v as Record<string, unknown> : {};
    const n = typeof o.outputTokens === "number" && Number.isFinite(o.outputTokens) ? o.outputTokens : 0;
    if (n > top) { top = n; best = k; }
  }
  return best;
}

/** Alias rodziny modelu (`claude-opus-5-5` → `opus`); nieznany = null. */
export function aliasOf(id: string | null | undefined): GlaukaModel | null {
  if (typeof id !== "string") return null;
  for (const m of GLAUKA_MODELS) if (id.toLowerCase().includes(m)) return m;
  return null;
}

/** Linia ostrzeżenia CLI o nieznanym poziomie (kod 0, domyślny wysiłek). */
export function effortWarning(stderr: string): boolean {
  return String(stderr ?? "").split("\n").some((l) => l.trimStart().startsWith("Warning: Unknown --effort value"));
}

/** Bez której flagi ponowić nieudane wywołanie: `effort`, `model` albo null (bez ponowienia). */
export function retryWithout(stderr: string, resultText: string): "effort" | "model" | null {
  const t = `${stderr ?? ""}\n${resultText ?? ""}`;
  if (/model_not_found|issue with the selected model/i.test(t)) return "model";
  if (/effort/i.test(t)) return "effort";
  return null;
}

export interface ClaudeRun { error: ExecFileException | null; stdout: string; stderr: string }
export interface ModelRun extends ClaudeRun {
  /** Wynik `type:"result"` (null = brak albo zły JSON). */
  result: Record<string, unknown> | null;
  /** Model z `result.modelUsage`. */
  used: string | null;
  /** Flaga zdjęta przy ponowieniu. */
  dropped: "effort" | "model" | null;
  /** Poziom nie został przyjęty (ostrzeżenie CLI albo ponowienie bez `--effort`). */
  effortRejected: boolean;
}

/** Jedno wywołanie z wybranym modelem i wysiłkiem, najwyżej jedno ponowienie bez flagi, która przeszkadza. `build`
 *  składa argv z flag modelu; `run` uruchamia proces (środowisko z `childEnv`, limit czasu, przerwanie). */
export async function runWithModel(choice: { model?: unknown; effort?: unknown }, build: (flags: string[]) => string[],
  run: (args: string[]) => Promise<ClaudeRun>, log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void): Promise<ModelRun> {
  const first = modelArgs(choice);
  let r = await run(build(first));
  let result = resultObject(r.stdout);
  let dropped: ModelRun["dropped"] = null;
  let rejected = false;
  if (effortWarning(r.stderr)) { rejected = first.includes("--effort"); try { log?.("glauka.model.effort-ignored", { effort: String(choice.effort ?? "") }); } catch { /* log */ } }
  const killed = !!r.error && (r.error.killed === true || r.error.signal === "SIGKILL");
  const failed = !killed && (!!r.error || result?.is_error === true);
  if (failed) {
    const without = retryWithout(r.stderr, typeof result?.result === "string" ? result.result : "");
    const drop = without === "effort" && first.includes("--effort") ? { effort: true } : without === "model" ? { model: true } : null;
    if (drop) {
      dropped = without;
      if (without === "effort") rejected = true;
      try { log?.("glauka.model.retry", { without: without!, model: String(choice.model ?? ""), effort: String(choice.effort ?? "") }); } catch { /* log */ }
      r = await run(build(modelArgs(choice, drop)));
      result = resultObject(r.stdout);
    }
  }
  return { ...r, result, used: modelUsed(result), dropped, effortRejected: rejected };
}

/** Ustawienia modelu z dowolnego źródła: wartość spoza listy = domyślna. */
export function cleanModelSettings(v: unknown): GlaukaModelSettings {
  const o = v && typeof v === "object" && !Array.isArray(v) ? v as Record<string, unknown> : {};
  const group = (g: ModelGroup): ModelChoice => {
    const s = o[g] && typeof o[g] === "object" && !Array.isArray(o[g]) ? o[g] as Record<string, unknown> : {};
    const d = DEFAULT_MODEL_SETTINGS[g];
    return { model: isGlaukaModel(s.model) ? s.model : d.model, effort: isGlaukaEffort(s.effort) ? s.effort : d.effort };
  };
  return { conversation: group("conversation"), reading: group("reading") };
}

/** Łatka z żądania: tylko znane grupy i klucze, wartości z zamkniętej listy. Zły kształt = `null` (nic nie zapisane). */
export function parseModelPatch(v: unknown): GlaukaModelPatch | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const out: GlaukaModelPatch = {};
  for (const [g, raw] of Object.entries(v as Record<string, unknown>)) {
    if (!isModelGroup(g) || !raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    const p: Partial<ModelChoice> = {};
    for (const [k, val] of Object.entries(raw as Record<string, unknown>)) {
      if (k === "model" && isGlaukaModel(val)) p.model = val;
      else if (k === "effort" && isGlaukaEffort(val)) p.effort = val;
      else return null;
    }
    if (!Object.keys(p).length) return null;
    out[g] = p;
  }
  return Object.keys(out).length ? out : null;
}

/** Wybór na jedno wywołanie: ustawienia grupy z prośbą wątku na wierzchu (tylko wartości z listy). */
export function applyOverride(base: ModelChoice, o: ModelOverride | null | undefined): ModelChoice {
  return { model: isGlaukaModel(o?.model) ? o!.model! : base.model, effort: isGlaukaEffort(o?.effort) ? o!.effort! : base.effort };
}

/** Plakietka rozmowy: `opus`, `opus · high` albo `sonnet · high` (sam wysiłek). Brak prośby = null. */
export function overrideLabel(base: ModelChoice, o: ModelOverride | null | undefined): string | null {
  if (!o || (!isGlaukaModel(o.model) && !isGlaukaEffort(o.effort))) return null;
  const c = applyOverride(base, o);
  return isGlaukaEffort(o.effort) ? `${c.model} · ${c.effort}` : c.model;
}

export interface GlaukaModelsOptions {
  /** Ustawienia z `settings.json` (brak = w pamięci procesu, wartości domyślne). */
  store?: { get(): GlaukaModelSettings; set(patch: GlaukaModelPatch): Promise<void> } | null;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

/** Wybory modelu obu grup i znacznik „ostatni poziom nieprzyjęty”. Znacznik dotyczy konkretnej pary model+wysiłek,
 *  więc znika sam po zmianie ustawień grupy. Trzymany tylko w pamięci: po restarcie pierwsze wywołanie sprawdzi go znowu. */
export class GlaukaModels {
  private mem: GlaukaModelSettings = cleanModelSettings(null);
  private rejectedFor: Partial<Record<ModelGroup, string>> = {};
  constructor(private readonly o: GlaukaModelsOptions = {}) {}

  settings(): GlaukaModelSettings {
    if (!this.o.store) return cleanModelSettings(this.mem);
    try { return cleanModelSettings(this.o.store.get()); } catch { return cleanModelSettings(null); }
  }
  choice(group: ModelGroup, override?: ModelOverride | null): ModelChoice { return applyOverride(this.settings()[group], override); }

  /** Zapis łatki (już sprawdzonej przez `parseModelPatch`). Błąd zapisu = wyjątek; bez magazynu = pamięć procesu. */
  async set(patch: GlaukaModelPatch): Promise<GlaukaModelSettings> {
    if (this.o.store) await this.o.store.set(patch);
    else {
      const next = cleanModelSettings(this.mem);
      for (const g of MODEL_GROUPS) if (patch[g]) next[g] = applyOverride(next[g], patch[g]);
      this.mem = next;
    }
    return this.settings();
  }

  /** Wynik wywołania grupy: poziom nieprzyjęty dla tej pary albo przyjęty (znacznik znika). */
  noteResult(group: ModelGroup, choice: ModelChoice, effortRejected: boolean): void {
    const key = `${choice.model}:${choice.effort}`;
    if (effortRejected) this.rejectedFor[group] = key;
    else if (this.rejectedFor[group] === key) delete this.rejectedFor[group];
  }
  /** Poziom bieżących ustawień grupy nie został przyjęty przy ostatnim wywołaniu. */
  rejected(group: ModelGroup): boolean {
    const c = this.settings()[group];
    return this.rejectedFor[group] === `${c.model}:${c.effort}`;
  }

  view(): { conversation: ModelChoice; reading: ModelChoice; rejected: Record<ModelGroup, boolean>; models: readonly string[]; efforts: readonly string[] } {
    const s = this.settings();
    return { conversation: s.conversation, reading: s.reading, rejected: { conversation: this.rejected("conversation"), reading: this.rejected("reading") },
      models: GLAUKA_MODELS, efforts: GLAUKA_EFFORTS };
  }
}

/** Trasa Settings › models (`POST /api/glauka/models`, po strażniku człowieka): `get` = wybory obu grup, znacznik poziomu
 *  nieprzyjętego i to, co dokłada usługa (licznik wywołań, czy jest Claude Code); `set` = zmiana grupy. Wartość spoza
 *  zamkniętej listy albo nieznany klucz = 400 i nic nie zapisane; błąd zapisu = 500 z poprzednimi wartościami. */
export async function glaukaModelsRoute(models: GlaukaModels, o: Record<string, unknown>, extra: () => Promise<Record<string, unknown>>): Promise<{ status: number; body: Record<string, unknown> }> {
  const view = async () => {
    const v = models.view();
    let more: Record<string, unknown> = {};
    try { more = await extra(); } catch { more = {}; }
    return { models: { conversation: v.conversation, reading: v.reading }, rejected: v.rejected, options: { models: v.models, efforts: v.efforts }, ...more };
  };
  const op = o.op === undefined ? "get" : o.op;
  if (op === "set") {
    const rest: Record<string, unknown> = { ...o };
    delete rest.op;
    const patch = parseModelPatch(rest);
    if (!patch) return { status: 400, body: { ok: false, error: "bad-models" } };
    try { await models.set(patch); }
    catch { return { status: 500, body: { ok: false, error: "settings-write-failed", ...(await view()) } }; }
  } else if (op !== "get") return { status: 400, body: { ok: false, error: "bad-op" } };
  return { status: 200, body: { ok: true, ...(await view()) } };
}
