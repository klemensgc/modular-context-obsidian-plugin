/** Migawka stanu do paczki zgłoszenia (formularz „Report a problem…” i `modularos report`): ostatnie zmiany agentów
 *  z wynikiem i przyczyną, stan aplikacji (przełącznik agentów, zgoda Automatyzacji dla Terminala, Tailscale,
 *  Multiplayer), liczby par Multiplayera i włączone dodatki.
 *
 *  Surowe dane przychodzą z aplikacji (ramki `app.log` i `app.read`) i z rdzenia Multiplayera; wychodzą wyłącznie
 *  wartości z zamkniętych list schematu, liczby i czas co do godziny (przy zamkniętej bramce co do doby). Wartość
 *  zmiany, nazwa Maca, osoby, login, adres i każdy inny napis przepadają: pole spoza listy dostaje `unknown`, `other`
 *  albo `none`, a wpis bez znanego klucza operacji staje się `other`. */
import { SCHEMA } from "./schema";

/** Surowe źródła migawki (wszystko niezaufane). */
export interface RawSnapshot {
  /** Wpisy dziennika zmian aplikacji (`app.log`): `{at, agent, key, value, result, cause?}`. */
  agentChanges?: unknown;
  /** Odczyt aplikacji (`app.read`) dla `SNAPSHOT_KEYS`. */
  appValues?: unknown;
  /** Przełącznik „Let agents change modularOS” w usłudze. */
  agentsSwitch?: unknown;
  /** Multiplayer z rdzenia: stan bramki i pary jako rola + stan. */
  multiplayer?: { gate?: unknown; peers?: unknown } | null;
}

/** Klucze odczytu aplikacji, z których migawka bierze stan (zamknięte listy wartości w operations.json). */
export const SNAPSHOT_KEYS = {
  base: ["multiplayer.on", "plugins.multiplayer", "plugins.phone", "plugins.voice", "plugins.secrets", "plugins.obsidian"],
  late: ["mac.terminal-control", "multiplayer.tailscale", "multiplayer.listening"],
} as const;

/** Dodatek w aplikacji → funkcja w schemacie (`diagnostics.features`). */
const PLUGIN_FEATURE: Readonly<Record<string, string>> = Object.freeze({
  "plugins.multiplayer": "multiplayer", "plugins.phone": "remote", "plugins.voice": "voice", "plugins.secrets": "secrets", "plugins.obsidian": "plugin",
});

const DIAG = (SCHEMA.structs.diagnostics as { fields: Record<string, any> }).fields;
const values = (spec: any): readonly string[] => spec?.values ?? [];
const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
/** Wartość z listy schematu; odczyt aplikacji ze spacją (`not asked`) ma w schemacie łącznik (`not-asked`). */
const pick = (v: unknown, allowed: readonly string[], fallback: string): string => {
  const w = typeof v === "string" ? v.replace(/ /g, "-") : null;
  return w !== null && allowed.includes(w) ? w : fallback;
};
const count = (n: number) => Math.max(0, Math.min(50, n));

/** Czas co do godziny (bramka otwarta) albo co do doby; napis spoza ISO = null (wpis wypada). */
function coarse(at: unknown, open: boolean): string | null {
  if (typeof at !== "string") return null;
  const t = Date.parse(at);
  if (!Number.isFinite(t)) return null;
  const iso = new Date(t).toISOString();
  return open ? `${iso.slice(0, 13)}:00:00.000Z` : `${iso.slice(0, 10)}T00:00:00.000Z`;
}

export interface SnapshotDiagnostics {
  agent_changes: { key: string; result: string; cause: string; at: string }[];
  app_state: Record<string, string | boolean>;
  multiplayer: Record<string, string | number>;
  features: string[];
}

/** Surowa migawka → pola paczki wyłącznie z list schematu. Nie rzuca. */
export function snapshotDiagnostics(raw: RawSnapshot, gateOpen: boolean): SnapshotDiagnostics {
  const ac = DIAG.agent_changes.item;
  const changes: SnapshotDiagnostics["agent_changes"] = [];
  if (Array.isArray(raw.agentChanges)) {
    for (const e of raw.agentChanges.slice(-50)) {
      if (!isObj(e)) continue;
      const at = coarse(e.at, gateOpen);
      if (!at || typeof e.result !== "string" || !values(ac.result).includes(e.result)) continue;
      // Zgłoszenie agenta nie jest zmianą: jego numer i tak stoi w zdarzeniu.
      if (e.key === "about.report") continue;
      changes.push({
        key: pick(e.key, values(ac.key), "other"),
        result: e.result,
        cause: e.result === "failed" ? pick(e.cause, values(ac.cause), e.cause === undefined ? "none" : "other") : "none",
        at,
      });
    }
  }
  const v = isObj(raw.appValues) ? raw.appValues : {};
  const as = DIAG.app_state;
  const app_state: Record<string, string | boolean> = {
    terminal_control: pick(v["mac.terminal-control"], values(as.terminal_control), "unknown"),
    tailscale: pick(v["multiplayer.tailscale"], values(as.tailscale), "unknown"),
    multiplayer: pick(v["multiplayer.on"], values(as.multiplayer), "unknown"),
    listening: pick(v["multiplayer.listening"], values(as.listening), "unknown"),
  };
  if (typeof raw.agentsSwitch === "boolean") app_state.agents_switch = raw.agentsSwitch;
  const mp = DIAG.multiplayer;
  const multiplayer: Record<string, string | number> = { gate: pick(raw.multiplayer?.gate, values(mp.gate), "unknown"), own_macs: 0, people: 0, waiting: 0, paused: 0 };
  const peers = Array.isArray(raw.multiplayer?.peers) ? raw.multiplayer!.peers as unknown[] : [];
  for (const p of peers.slice(0, 500)) {
    if (!isObj(p)) continue;
    const st = p.state;
    if (st === "paused") multiplayer.paused = count((multiplayer.paused as number) + 1);
    else if (st === "active") {
      if (p.role === "own") multiplayer.own_macs = count((multiplayer.own_macs as number) + 1);
      else multiplayer.people = count((multiplayer.people as number) + 1);
    } else multiplayer.waiting = count((multiplayer.waiting as number) + 1);
  }
  const allowed = values(DIAG.features);
  const features = Object.entries(PLUGIN_FEATURE).filter(([k]) => v[k] === "on").map(([, f]) => f).filter((f) => allowed.includes(f));
  return { agent_changes: changes.slice(-20), app_state, multiplayer, features };
}
