/** Sondy hooków dla `dockd doctor` (krok 10; WP1-C10 = spec D5 v2 P9, §6.5) — czyste parsery tekstu,
 *  bez fs (I/O robi probeDaemon).
 *
 *  Rozpoznawanie wpisów jest lustrem instalatora (`dockd hooks install`, `src/hooks/install.ts`, 1:1 z
 *  `hooks/install-dock-hooks.py`):
 *    - stary wpis: command zaczynający się od „MC_DESK_BOARD=1 ",
 *    - nasz wpis: command „MC_DOCK=2 …" albo http na http://127.0.0.1:<port>/hook/… z nagłówkiem
 *      X-MC-Dock-Install: 2.
 *  Każdy nasz wpis jest porównywany z PEŁNYM wzorcem tabeli instalatora (matcher, typ, url, timeout,
 *  nagłówki, allowedEnvVars, async, polecenie shima). Markery, tabele i wpis http pochodzą z jedynego
 *  źródła `hooks/table.ts` (tu import + re-eksport pod dawnymi nazwami); zgodność pilnują
 *  hooks-check.test.ts (`runHooks` na plikach tymczasowych → sonda „ok") i hooks/table.test.ts.
 *  Polecenie shima: `MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe …` (launcher, K0-01); stary kształt
 *  `MC_DOCK=2 <python> <dir>/dock-hook.py …` przechodzi wzorzec, ale daje `warn` (stary shim działa,
 *  dopóki jest Python). Launcher i shim z bundla sprawdza `checkHookRuntime` (`parseLauncher`, sha256
 *  `S` == `BUNDLED_SHIM`); te same pola `node/nodeOk/shim/shimOk` liczy `hooks status` z planu.
 *  Zaufanie Codexa: `[hooks.state."<abs ścieżka hooks.json>:<zdarzenie_snake>:<grupa>:<hook>"]`
 *  z `trusted_hash = "sha256:…"` w config.toml (format z ~/.codex/config.toml i z `codex app-server`
 *  hooks/list, Codex 0.153.x). Algorytm hasha jest nieznany: bez --deep sama obecność kluczy NIE
 *  daje „ok" (klucze przeżywają zmianę polecenia, hashe nie) — tylko info albo warn. */
import { createHash } from "node:crypto";
import { parseLauncher } from "./hooks/launcher";
import { shellSplit } from "./hooks/shell";
import {
  CLAUDE_TABLE, CODEX_EVENTS, CODEX_TABLE, HTTP_URL_PREFIX_RE, INSTALL_HEADER, INSTALL_VERSION, LEGACY_MARKER, MARKER,
  httpHook, type HookSpec,
} from "./hooks/table";

export { shellSplit } from "./hooks/shell";
export { LEGACY_MARKER, MARKER, httpHook as expectedHttpHook, type HookSpec } from "./hooks/table";

export type CheckLevel = "ok" | "warn" | "fail" | "info";
export interface HookCheck { level: CheckLevel; detail: string }

const HTTP_URL_RE = /^http:\/\/127\.0\.0\.1:(\d+)\/hook\/([a-z-]+)$/;
const SHIM_PORT_DEFAULT = 47823;

/** Wzorzec wpisów Claude = `CLAUDE_TABLE` (hooks/table.ts, lustro tabeli instalatora). S0: bez
 *  PreToolUse — pytania i plany idą przez PermissionRequest; stary wpis PreToolUse wychodzi jako
 *  „nieaktualne wpisy … — dockd hooks install” (instalator go usuwa). */
export const CLAUDE_EXPECTED: ReadonlyArray<HookSpec> = CLAUDE_TABLE;
export const CODEX_EXPECTED = CODEX_EVENTS;
const CODEX_SPECS: ReadonlyArray<HookSpec> = CODEX_TABLE;
/** Nazwy zdarzeń w kluczach zaufania Codexa (snake_case). */
export const CODEX_SNAKE: Record<string, string> = {
  SessionStart: "session_start", UserPromptSubmit: "user_prompt_submit", Stop: "stop",
  SessionEnd: "session_end", Interrupt: "interrupt", PermissionRequest: "permission_request",
};

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);

/** Nasz wpis w postaci do porównań: route ("decide"…, "command"), port, miejsce w pliku, matcher
 *  grupy (null = brak klucza) i surowy obiekt hooka (do pełnego porównania ze wzorcem). */
export interface OurHook { event: string; route: string; port: number; group: number; index: number; matcher?: string | null; raw?: Record<string, unknown> }

export type HookKind = "legacy" | "ours" | null;

export function hookKind(h: unknown): HookKind {
  if (!isObj(h)) return null;
  if (h.type === "command" && typeof h.command === "string") {
    if (h.command.startsWith(LEGACY_MARKER)) return "legacy";
    if (h.command.startsWith(MARKER)) return "ours";
    return null;
  }
  if (h.type === "http" && typeof h.url === "string" && HTTP_URL_PREFIX_RE.test(h.url)
    && isObj(h.headers) && h.headers[INSTALL_HEADER] === INSTALL_VERSION) return "ours";
  return null;
}

function ourHook(event: string, h: Obj, group: number, index: number): OurHook {
  if (h.type === "http") {
    const m = HTTP_URL_RE.exec(String(h.url));
    return { event, route: m ? m[2] : "?", port: m ? Number(m[1]) : -1, group, index };
  }
  const m = /\s--port\s+(\d+)(?:\s|$)/.exec(String(h.command));
  return { event, route: "command", port: m ? Number(m[1]) : SHIM_PORT_DEFAULT, group, index };
}

/** Kanoniczny JSON (klucze posortowane) — porównanie wpisu ze wzorcem bez zależności od kolejności kluczy. */
function canon(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canon).join(",")}]`;
  if (isObj(v)) return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canon(v[k])}`).join(",")}}`;
  return JSON.stringify(v) ?? "undefined";
}

// shellSplit: hooks/shell.ts (re-eksport u góry pliku).

/** Środowisko sprawdzeń polecenia shima: oczekiwana ścieżka launchera (`paths.hookLauncher`) i test
 *  wykonywalności interpretera z polecenia (`/bin/sh`; w starej instalacji python). Pominięte pole = to
 *  sprawdzenie pomijane (testy czystych parserów). */
export interface CommandEnv { shim?: string; isExecutable?: (path: string) => boolean }

/** Nazwa pliku starego shima Pythona (`<dir>/dock-hook.py`, `DockPaths.legacyShimPy`). */
export const LEGACY_SHIM_PY_NAME = "dock-hook.py";
/** Polecenie wskazuje stary shim Pythona (ścieżka kończąca się na `/dock-hook.py`). */
export const isLegacyShimPy = (script: string): boolean => script === LEGACY_SHIM_PY_NAME || script.endsWith(`/${LEGACY_SHIM_PY_NAME}`);
/** Wskazówka naprawy w tekstach sond (spec D5 v2 §6.5: zamiast „uruchom instalator”). */
const FIX = "dockd hooks install";

/** Różnica wpisu względem wzorca: null = zgodny. Port sprawdza osobny krok (czytelniejszy komunikat). */
function specDiff(h: OurHook, spec: HookSpec, port: number, agent: "claude" | "codex"): string | null {
  const raw = h.raw ?? {};
  if ((h.matcher ?? null) !== spec.matcher) return "matcher";
  if (spec.route !== "command") return canon(raw) === canon(httpHook(port, spec.route, spec.timeout)) ? null : "pola wpisu http";
  // Wpis czekający (Codex PermissionRequest): bez `async`, polecenie z `--wait 3>&1`.
  if (raw.type !== "command" || (spec.wait ? "async" in raw : raw.async !== true) || raw.timeout !== spec.timeout) return "pola wpisu command";
  const keys = Object.keys(raw).sort().join(",");
  if (keys !== (spec.wait ? "command,timeout,type" : "async,command,timeout,type")) return "pola wpisu command";
  const argv = shellSplit(String(raw.command));
  const tail = ["--observe", "--agent", agent, "--port", String(port), ...(spec.wait ? ["--wait", "3>&1"] : [])];
  if (!argv || argv.length !== 3 + tail.length || argv[0] !== "MC_DOCK=2" || argv.slice(3).join(" ") !== tail.join(" ")) return "polecenie";
  return null;
}

/** Ostrzeżenia polecenia shima (interpreter, ścieżka launchera, stary shim Pythona) — różne od
 *  „nieaktualnych wpisów” (spec D5 v2 §6.5). Stary shim to `warn`, nie `fail`: działa, dopóki jest Python. */
function commandWarnings(hooks: OurHook[], env: CommandEnv): string[] {
  const out: string[] = [];
  for (const h of hooks) {
    if (h.route !== "command") continue;
    const argv = shellSplit(String(h.raw?.command ?? ""));
    if (!argv || argv.length < 3) continue;
    const [, interpreter, script] = argv;
    if (env.isExecutable && !env.isExecutable(interpreter)) out.push(`${h.event}: interpreter ${interpreter} nie istnieje albo nie jest wykonywalny`);
    if (isLegacyShimPy(script)) out.push(`${h.event}: hooki używają shima Pythona — ${FIX} przełączy je na node`);
    else if (env.shim && script !== env.shim) out.push(`${h.event}: launcher ${script} ≠ ${env.shim}`);
  }
  return [...new Set(out)];
}

/** Ostrzeżenia złączone w jedną linię sondy; wskazówka `fix` na końcu, chyba że każde już ją ma. */
function warnDetail(head: string, warnings: string[], fix: string): string {
  return `${head}; ${warnings.join("; ")}${warnings.every((w) => w.includes(FIX)) ? "" : ` — ${fix}`}`;
}

export interface ParsedHooks { ours: OurHook[]; legacy: number }

/** hooks z sparsowanego pliku; tolerancyjnie (zła struktura = pomijana). */
export function scanHooks(data: unknown): ParsedHooks {
  const out: ParsedHooks = { ours: [], legacy: 0 };
  const hooks = isObj(data) ? data.hooks : null;
  if (!isObj(hooks)) return out;
  for (const [event, groups] of Object.entries(hooks)) {
    if (!Array.isArray(groups)) continue;
    groups.forEach((g, gi) => {
      if (!isObj(g) || !Array.isArray(g.hooks)) return;
      g.hooks.forEach((h, hi) => {
        const kind = hookKind(h);
        if (kind === "legacy") out.legacy++;
        else if (kind === "ours") {
          out.ours.push({ ...ourHook(event, h as Obj, gi, hi), matcher: typeof g.matcher === "string" ? g.matcher : null, raw: h as Obj });
        }
      });
    });
  }
  return out;
}

/** Plik do sprawdzenia: text null = brak pliku; error = nie udało się przeczytać (klasa błędu). */
export interface HookFile { path: string; text: string | null; error?: string }

function parseFile(f: HookFile): { data: unknown } | { error: string } | null {
  if (f.error) return { error: f.error };
  if (f.text === null) return null;
  try { return { data: JSON.parse(f.text) }; } catch (e) { return { error: e instanceof Error ? e.name : "SyntaxError" }; }
}

/** hooks.claude: oba pliki ustawień Claude Code (settings.json i settings.local.json). Każdy wpis
 *  porównany z pełnym wzorcem; python/shim z polecenia SessionStart sprawdzane przez env. */
export function checkClaudeHooks(files: HookFile[], port: number, env: CommandEnv = {}): HookCheck {
  const scans: { path: string; scan: ParsedHooks }[] = [];
  for (const f of files) {
    const p = parseFile(f);
    if (!p) continue;
    if ("error" in p) return { level: "fail", detail: `nieczytelny ${f.path} (${p.error})` };
    scans.push({ path: f.path, scan: scanHooks(p.data) });
  }
  const legacy = scans.filter((s) => s.scan.legacy > 0);
  if (legacy.length) {
    return { level: "fail", detail: `stare hooki MC_DESK_BOARD (${legacy.map((s) => `${s.scan.legacy} w ${s.path}`).join(", ")}) — ${FIX}` };
  }
  const withOurs = scans.filter((s) => s.scan.ours.length > 0);
  if (!withOurs.length) return { level: "warn", detail: `nie zainstalowane (${FIX})` };
  if (withOurs.length > 1) return { level: "fail", detail: `zestaw zdublowany w ${withOurs.map((s) => s.path).join(" i ")} — zdarzenia przyjdą dwa razy` };
  const { path, scan } = withOurs[0];
  const r = compareSet(scan.ours, CLAUDE_EXPECTED, port, "claude");
  const total = CLAUDE_EXPECTED.length;
  if (r.missing.length) return { level: "fail", detail: `niekompletne ${total - r.missing.length}/${total} w ${path}, brak: ${r.missing.join(", ")} — ${FIX}` };
  if (r.stale.length) return { level: "fail", detail: `nieaktualne wpisy w ${path}: ${r.stale.join(", ")} — ${FIX}` };
  if (r.ports.length !== 1 || r.ports[0] !== port) {
    return { level: "fail", detail: `inny port w ${path}: ${r.ports.join(", ")} (demon: ${port}) — ${FIX} --port ${port}` };
  }
  if (r.diff.length) return { level: "fail", detail: `nieaktualne wpisy w ${path}: ${r.diff.join(", ")} — ${FIX}` };
  const warnings = commandWarnings(scan.ours, env);
  if (warnings.length) return { level: "warn", detail: warnDetail(`${total}/${total} w ${path}, port ${port}`, warnings, FIX) };
  return { level: "ok", detail: `${total}/${total} w ${path}, port ${port}` };
}

/** Porównanie naszych wpisów z tabelą: braki, duble/zła trasa/nadmiarowe, porty, różnice pól. */
function compareSet(ours: OurHook[], specs: ReadonlyArray<HookSpec>, port: number, agent: "claude" | "codex") {
  const missing: string[] = [];
  const stale: string[] = [];
  const diff: string[] = [];
  for (const spec of specs) {
    const mine = ours.filter((h) => h.event === spec.event);
    if (!mine.length) missing.push(spec.event);
    else if (mine.length > 1) stale.push(spec.event);
    else if (mine[0].route !== spec.route) stale.push(spec.event);
    else {
      const d = specDiff(mine[0], spec, port, agent);
      if (d) diff.push(`${spec.event} (${d})`);
    }
  }
  const expected = new Set(specs.map((s) => s.event));
  stale.push(...ours.filter((h) => !expected.has(h.event)).map((h) => h.event));
  return { missing, stale, diff, ports: [...new Set(ours.map((h) => h.port))] };
}

// ── Codex ──────────────────────────────────────────────────────────────────────

export interface CodexEntries { level: CheckLevel; detail: string; ours: OurHook[] }

export function checkCodexEntries(file: HookFile, port: number, codexInstalled: boolean, env: CommandEnv = {}): CodexEntries {
  const p = parseFile(file);
  const absent = { level: (codexInstalled ? "warn" : "info") as CheckLevel, detail: "nie zainstalowane (opcjonalne, --codex)", ours: [] };
  if (!p) return absent;
  if ("error" in p) return { level: "fail", detail: `nieczytelny ${file.path} (${p.error})`, ours: [] };
  const scan = scanHooks(p.data);
  if (!scan.ours.length) return absent;
  const r = compareSet(scan.ours, CODEX_SPECS, port, "codex");
  const total = CODEX_EXPECTED.length;
  if (r.missing.length) return { level: "fail", detail: `niekompletne ${total - r.missing.length}/${total}, brak: ${r.missing.join(", ")} — ${FIX} --codex`, ours: scan.ours };
  if (r.stale.length) return { level: "fail", detail: `nieaktualne albo zdublowane: ${r.stale.join(", ")} — ${FIX} --codex`, ours: scan.ours };
  if (r.ports.length !== 1 || r.ports[0] !== port) return { level: "fail", detail: `inny port: ${r.ports.join(", ")} (demon: ${port}) — ${FIX} --codex --port ${port}`, ours: scan.ours };
  if (r.diff.length) return { level: "fail", detail: `nieaktualne wpisy: ${r.diff.join(", ")} — ${FIX} --codex`, ours: scan.ours };
  const warnings = commandWarnings(scan.ours, env);
  if (warnings.length) return { level: "warn", detail: warnDetail(`${total}/${total}, port ${port}`, warnings, `${FIX} --codex`), ours: scan.ours };
  return { level: "ok", detail: `${total}/${total}, port ${port}`, ours: scan.ours };
}

/** Wynik parsera [hooks.state]: mapa klucz → trusted_hash albo null, gdy format jest nieznany. */
export function parseCodexTrust(toml: string): Map<string, string> | null {
  const out = new Map<string, string>();
  const lines = toml.split(/\r?\n/);
  let current: string | null = null;
  let inPlainState = false;
  for (const raw of lines) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    if (line.startsWith("[")) {
      inPlainState = false;
      current = null;
      const m = /^\[hooks\.state\."((?:[^"\\]|\\.)*)"\]\s*(?:#.*)?$/.exec(line);
      if (m) { current = m[1].replace(/\\(["\\])/g, "$1"); continue; }
      if (/^\[hooks\.state\]\s*(?:#.*)?$/.test(line)) { inPlainState = true; continue; }
      // [hooks.state.'…'], [[hooks.state…]] albo zagnieżdżenia — format, którego nie znamy.
      if (/^\[\[?\s*hooks\.state\b/.test(line)) return null;
      continue;
    }
    // Wpisy bezpośrednio pod [hooks.state] (np. tabele inline) — format nieznany.
    if (inPlainState) return null;
    if (current !== null) {
      const t = /^trusted_hash\s*=\s*"([^"]*)"\s*(?:#.*)?$/.exec(line);
      if (t) out.set(current, t[1]);
    }
  }
  return out;
}

/** Klucze zaufania naszych grup w bieżącym hooks.json (indeksy z pozycji w pliku). */
export function codexTrustKeys(hooksPath: string, ours: OurHook[]): { event: string; key: string }[] {
  return CODEX_EXPECTED.flatMap((event) => ours.filter((h) => h.event === event)
    .map((h) => ({ event, key: `${hooksPath}:${CODEX_SNAKE[event]}:${h.group}:${h.index}` })));
}

/** hooks.codex: wpisy + zatwierdzenia. configText null = brak config.toml; configError = nieczytelny.
 *  Poziom „ok" wyłącznie z `codex app-server` (--deep). Statycznie: brak kluczy → warn; klucze są,
 *  ale hooks.json zmieniony później niż config.toml → warn (zmiana polecenia unieważnia hash);
 *  inaczej info „nie da się sprawdzić". */
export function checkCodexHooks(i: {
  hooks: HookFile; hooksRealPath: string | null; port: number; codexInstalled: boolean;
  configText: string | null; configError?: string;
  /** Wynik `codex app-server` hooks/list (--deep): klucz → trustStatus; null = brak/nieudane. */
  deepTrust?: Map<string, string> | null;
  /** mtime hooks.json i config.toml (ms); null/brak = nieznane. */
  hooksMtimeMs?: number | null; configMtimeMs?: number | null;
  env?: CommandEnv;
}): HookCheck {
  const entries = checkCodexEntries(i.hooks, i.port, i.codexInstalled, i.env);
  if (entries.level !== "ok" && entries.level !== "warn") return { level: entries.level, detail: entries.detail };
  if (entries.level === "warn" && !entries.ours.length) return { level: entries.level, detail: entries.detail };
  const cap = (c: HookCheck): HookCheck => (entries.level === "warn" && c.level !== "fail" ? { ...c, level: "warn" } : c);
  const paths = [i.hooks.path, ...(i.hooksRealPath && i.hooksRealPath !== i.hooks.path ? [i.hooksRealPath] : [])];
  const keySets = paths.map((p) => codexTrustKeys(p, entries.ours));
  const total = keySets[0].length;
  if (i.deepTrust) {
    const statuses = keySets[0].map((_k, n) => {
      for (const set of keySets) { const s = i.deepTrust!.get(set[n].key); if (s) return s; }
      return "brak";
    });
    const trusted = statuses.filter((s) => s === "trusted").length;
    return cap(trusted === total
      ? { level: "ok", detail: `${entries.detail}; zatwierdzone ${trusted}/${total} (codex app-server)` }
      : { level: "warn", detail: `${entries.detail}; zatwierdzone ${trusted}/${total} (codex app-server: ${[...new Set(statuses)].join(", ")}) — zatwierdź w Codexie: /hooks` });
  }
  if (i.configError) return cap({ level: "info", detail: `${entries.detail}; zatwierdzenia: nie da się sprawdzić (${i.configError})` });
  const trust = parseCodexTrust(i.configText ?? "");
  if (!trust) return cap({ level: "info", detail: `${entries.detail}; zatwierdzenia: nie da się sprawdzić (nieznany format [hooks.state])` });
  const keyed = keySets[0].filter((_k, n) => keySets.some((set) => trust.has(set[n].key))).length;
  if (keyed < total) return { level: "warn", detail: `${entries.detail}; zatwierdzone ${keyed}/${total} — zatwierdź w Codexie: /hooks` };
  if (i.hooksMtimeMs != null && i.configMtimeMs != null && i.hooksMtimeMs > i.configMtimeMs) {
    return { level: "warn", detail: `${entries.detail}; klucze zatwierdzeń ${keyed}/${total}, ale hooks.json zmieniony po ostatnim zapisie config.toml — zatwierdzenia mogą być nieważne: /hooks w Codexie albo dockd doctor --deep` };
  }
  return cap({ level: "info", detail: `${entries.detail}; klucze zatwierdzeń ${keyed}/${total} są, ważności hasha nie da się sprawdzić statycznie — dockd doctor --deep albo /hooks w Codexie` });
}

/** Odpowiedź `hooks/list` z `codex app-server` → klucz → trustStatus (tolerancyjnie). */
export function trustFromHooksList(result: unknown): Map<string, string> {
  const out = new Map<string, string>();
  const data = isObj(result) && Array.isArray(result.data) ? result.data : [];
  for (const entry of data) {
    if (!isObj(entry) || !Array.isArray(entry.hooks)) continue;
    for (const h of entry.hooks) {
      if (isObj(h) && typeof h.key === "string" && typeof h.trustStatus === "string") out.set(h.key, h.trustStatus);
    }
  }
  return out;
}

// ── Launcher i shim (spec D5 v2 §6.5, K0-01) ─────────────────────────────────────

export const sha256 = (b: Buffer | Uint8Array | string) => createHash("sha256").update(b).digest("hex");

/** Wynik sondy launchera: poziom i opis jak każda sonda + `node`/`nodeOk`/`shim`/`shimOk` (te same nazwy
 *  co `launcher` w `dockd hooks … --json`, K0-15). `node`/`shim` = `null`, gdy launchera nie ma albo nie
 *  da się go odczytać (ręczna edycja). */
export interface HookRuntimeCheck extends HookCheck { node: string | null; nodeOk: boolean; shim: string | null; shimOk: boolean }

export interface HookRuntimeInput {
  /** `<dir>/dock-hook.sh` (`paths.hookLauncher`). */
  launcherPath: string;
  /** Treść launchera; `null` = brak pliku (albo nieczytelny). */
  launcherText: string | null;
  /** Bajty pliku `S` wskazanego przez launcher; `null` = brak albo nieczytelny. */
  shimBytes: Uint8Array | null;
  /** Shim wbudowany w bieżący `dockd.cjs` (`BUNDLED_SHIM`, tekst `mc:dock-hook-shim`). */
  bundled: string | Uint8Array;
  /** Wykonywalność `N` (sprawdzona z góry asynchronicznie — parser jest czysty). */
  isExecutable: (path: string) => boolean;
}

/** Launcher `<dir>/dock-hook.sh` i shim Node z bundla (zastępuje sondę kopii `dock-hook.py`, `checkShim`):
 *  brak launchera → warn; `parseLauncher` = null (ręczna edycja, cudzy plik) → fail; `N` niewykonywalny
 *  albo brak `S` → warn (przeniesiono albo usunięto aplikację; launcher i tak zwraca 0); sha256 `S` ≠
 *  sha256 `BUNDLED_SHIM` → warn (w bundlu niemożliwe; w instalacji deweloperskiej nieprzebudowany `dist/`);
 *  inaczej ok. */
export function checkHookRuntime(i: HookRuntimeInput): HookRuntimeCheck {
  const none = { node: null, nodeOk: false, shim: null, shimOk: false };
  if (i.launcherText === null) return { level: "warn", detail: `brak ${i.launcherPath} — nie zainstalowane (${FIX})`, ...none };
  const parsed = parseLauncher(i.launcherText);
  if (!parsed) return { level: "fail", detail: `${i.launcherPath} zmieniony ręcznie — ${FIX}`, ...none };
  const nodeOk = i.isExecutable(parsed.node);
  const want = sha256(typeof i.bundled === "string" ? Buffer.from(i.bundled, "utf8") : i.bundled);
  const have = i.shimBytes === null ? null : sha256(i.shimBytes);
  const out = { node: parsed.node, nodeOk, shim: parsed.shim, shimOk: have === want };
  if (!nodeOk || have === null) {
    const missing = [...(nodeOk ? [] : [`node ${parsed.node}`]), ...(have === null ? [`shim ${parsed.shim}`] : [])];
    return { level: "warn", detail: `node albo shim nie istnieje (przeniesiono albo usunięto aplikację?): ${missing.join(", ")} — uruchom moduleONE albo ${FIX}`, ...out };
  }
  if (have !== want) {
    return { level: "warn", detail: `shim z innej wersji niż demon: ${parsed.shim} (${have.slice(0, 12)}… ≠ ${want.slice(0, 12)}…) — ${FIX} (instalacja deweloperska: przebuduj dist/)`, ...out };
  }
  return { level: "ok", detail: `node ${parsed.node}, shim ${parsed.shim} (sha256 ${have.slice(0, 12)}…, zgodny z demonem)`, ...out };
}
