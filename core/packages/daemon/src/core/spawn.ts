/** Uruchamianie interaktywnych agentów z tablicy (WP-NOC K.5, K0-62): walidacja wejścia `POST /api/spawn`
 *  i limit przesuwny 3/min, 20/h. Samo uruchomienie (host z caps `spawn` albo Terminal.app) robi DockCore.
 *  Czyste funkcje i klasa bez I/O, poza `guideSpawnMode` (odczyt dysku przez wstrzykiwane funkcje).
 *
 *  Tryb uprawnień startu (`guideSpawnMode`): sesja Claude Code w folderze przewodnika (`<dom>/modularOS-guide`, po
 *  rozwinięciu dowiązań dokładnie ten folder) startuje z `--permission-mode auto`, gdy wersja Claude Code znana usłudze
 *  ma ten tryb (`GUIDE_AUTO_MIN_CLAUDE`) i reguły folderu mają hook PreToolUse strażnika na port tej usługi (bez niego
 *  polecenia zatwierdzone przez klasyfikator ominęłyby strażnika). Każdy inny przypadek: tryb zwykły, bez flagi.
 *  Pole `permissionMode` w żądaniu przyjmuje wyłącznie `auto` (zamknięta lista `SPAWN_PERMISSION_MODES`) i wyłącznie
 *  dla claude w folderze przewodnika; każda inna wartość albo inny folder = 400 `bad-request` z `field`. Trybów, które
 *  pomijają uprawnienia, nie ma na żadnej drodze. */
import { join, sep } from "node:path";
import {
  ANY_PROJECT_ID_RE, SPAWN_RATE, normalizeProjectName, normalizeSpawnPrompt,
  type SpawnRequest,
} from "@mc/shared";
import { claudeVersionAtLeast } from "./claude-cli";
import { GUIDE_FOLDER } from "./guide-bash-guard";

/** Jedyne tryby uprawnień, które usługa przyjmuje przy starcie. */
export const SPAWN_PERMISSION_MODES: readonly string[] = Object.freeze(["auto"]);
export type SpawnPermissionMode = "auto";
/** Najstarsza wersja Claude Code z trybem auto; ta sama co `AgentGuideSkill.autoModeMinClaude` w aplikacji. */
export const GUIDE_AUTO_MIN_CLAUDE = "2.1.329";
/** Żądanie po walidacji z trybem uprawnień, gdy go podano (klucz tylko przy `auto`). */
export type SpawnRequestMode = SpawnRequest & { permissionMode?: SpawnPermissionMode };

/** hostId jak w host-socket.ts (HOST_ID_RE). */
const HOST_ID_RE = /^[\w:.-]{1,128}$/;

export type SpawnParse =
  | { ok: true; req: SpawnRequest }
  | { ok: false; status: 400; body: { error: "bad-request"; field: string } | { error: "needs-confirm" } };

/** Wejście `POST /api/spawn` (K.5). Kolejność: pola (400 `bad-request` + `field`), potem `confirm: true`
 *  (400 `needs-confirm`). Projekt (404/400 bad-path) sprawdza dopiero DockCore. */
export function parseSpawnRequest(o: Record<string, unknown>): SpawnParse {
  const bad = (field: string): SpawnParse => ({ ok: false, status: 400, body: { error: "bad-request", field } });
  if (typeof o.project !== "string" || !ANY_PROJECT_ID_RE.test(o.project)) return bad("project");
  const prompt = normalizeSpawnPrompt(o.prompt);
  if (!prompt.ok) return bad("prompt");
  const provider = o.provider === undefined ? "claude" : o.provider;
  if (provider !== "claude" && provider !== "codex") return bad("provider");
  const name = normalizeProjectName(o.name);
  if (!name.ok) return bad("name");
  const target = o.target === undefined ? "auto" : o.target;
  if (target !== "auto" && target !== "obsidian" && target !== "terminal") return bad("target");
  if (o.hostId !== undefined && o.hostId !== null && (typeof o.hostId !== "string" || !HOST_ID_RE.test(o.hostId))) return bad("hostId");
  const mode = o.permissionMode === undefined || o.permissionMode === null ? null : o.permissionMode;
  if (mode !== null && (typeof mode !== "string" || !SPAWN_PERMISSION_MODES.includes(mode))) return bad("permissionMode");
  if (mode !== null && provider !== "claude") return bad("permissionMode");
  if (o.confirm !== true) return { ok: false, status: 400, body: { error: "needs-confirm" } };
  return { ok: true, req: { project: o.project, prompt: prompt.value, provider, name: name.value, target, hostId: typeof o.hostId === "string" ? o.hostId : null,
    ...(mode === "auto" ? { permissionMode: "auto" as const } : {}) } };
}

/** Dysk i stan usługi dla `guideSpawnMode` (testy podają własne). */
export interface GuideSpawnEnv {
  home: string;
  /** Port tej usługi (adres hooka strażnika w regułach folderu); null = nieznany (tryb zwykły). */
  port: number | null;
  /** Wersja Claude Code znana usłudze (`/api/health` → `claude.version`); null = nieznana (tryb zwykły). */
  claudeVersion: string | null;
  realpath: (p: string) => Promise<string>;
  readFile: (p: string) => Promise<string>;
}

/** Adres hooka strażnika w regułach folderu przewodnika. */
export const guideHookUrl = (port: number): string => `http://127.0.0.1:${port}/hook/decide`;

/** Matcher hooka strażnika w regułach folderu przewodnika: oba narzędzia uruchamiające powłokę. */
export const GUIDE_HOOK_MATCHER = "Bash|Monitor";

/** Reguły folderu (`.claude/settings.json`) mają hook PreToolUse dla Bash i Monitor na trasę decyzji tej usługi. */
export function guideHookInstalled(settings: unknown, port: number): boolean {
  const o = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
  if (!o(settings) || !o(settings.hooks) || !Array.isArray(settings.hooks.PreToolUse)) return false;
  return settings.hooks.PreToolUse.some((g: unknown) => o(g) && g.matcher === GUIDE_HOOK_MATCHER && Array.isArray(g.hooks)
    && g.hooks.some((h: unknown) => o(h) && h.type === "http" && h.url === guideHookUrl(port)));
}

/** Tryb uprawnień startu sesji (zasady w nagłówku). `{ok:false}` = żądany tryb poza folderem przewodnika albo nie dla
 *  claude (odmowa); `mode: null` = start bez flagi. Nie rzuca. */
export async function guideSpawnMode(cwd: string, provider: "claude" | "codex", requested: SpawnPermissionMode | undefined,
  env: GuideSpawnEnv): Promise<{ ok: true; mode: SpawnPermissionMode | null } | { ok: false }> {
  const real = async (p: string) => { try { return await env.realpath(p); } catch { return null; } };
  const strip = (p: string) => (p.length > 1 && p.endsWith(sep) ? p.slice(0, -1) : p);
  const guide = await real(join(env.home, GUIDE_FOLDER));
  const here = await real(cwd);
  const inGuide = guide !== null && here !== null && strip(guide) === strip(here);
  if (requested !== undefined && (!inGuide || provider !== "claude")) return { ok: false };
  if (!inGuide || provider !== "claude" || env.port === null) return { ok: true, mode: null };
  if (claudeVersionAtLeast(env.claudeVersion, GUIDE_AUTO_MIN_CLAUDE) !== true) return { ok: true, mode: null };
  let settings: unknown = null;
  try { settings = JSON.parse(await env.readFile(join(guide, ".claude", "settings.json"))); } catch { return { ok: true, mode: null }; }
  return { ok: true, mode: guideHookInstalled(settings, env.port) ? "auto" : null };
}

/** Limit przesuwny w pamięci (K.5 pkt 2): `perMinute` w 60 s i `perHour` w 3600 s. */
export class SpawnRateLimiter {
  private stamps: number[] = [];
  constructor(private readonly now: () => number = Date.now, private readonly rate: { perMinute: number; perHour: number } = SPAWN_RATE) {}

  private prune(): void {
    const t = this.now();
    this.stamps = this.stamps.filter((s) => t - s < 3600_000);
  }

  /** Ile uruchomień zostało teraz (minimum z dwóch okien). */
  remaining(): number {
    this.prune();
    const t = this.now();
    const minute = this.stamps.filter((s) => t - s < 60_000).length;
    return Math.max(0, Math.min(this.rate.perMinute - minute, this.rate.perHour - this.stamps.length));
  }

  /** 0 = wolno teraz; inaczej ms do zwolnienia miejsca w przekroczonym oknie. */
  retryAfterMs(): number {
    this.prune();
    const t = this.now();
    const minute = this.stamps.filter((s) => t - s < 60_000);
    let wait = 0;
    if (minute.length >= this.rate.perMinute) wait = Math.max(wait, minute[minute.length - this.rate.perMinute] + 60_000 - t);
    if (this.stamps.length >= this.rate.perHour) wait = Math.max(wait, this.stamps[this.stamps.length - this.rate.perHour] + 3600_000 - t);
    return Math.max(0, wait);
  }

  /** Zapis próby (tuż przed wysłaniem do celu). */
  take(): void {
    this.prune();
    this.stamps.push(this.now());
  }
}
