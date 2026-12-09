/** Konfiguracja nadawcy telemetrii: host chmury europejskiej, token projektu, flaga zdalnej konfiguracji.
 *
 *  Host jest stałą: nadawca łączy się wyłącznie z `EU_HOST` i nie idzie za przekierowaniem pod inny adres.
 *  Plik `telemetry/config.json` w korzeniu repo (wchodzi do bundla przy budowie) może tylko powtórzyć ten adres;
 *  inny host = konfiguracja odrzucona i nadawca nie powstaje. Jedyny wyjątek to atrapa serwera na `127.0.0.1` (testy), podana jawnie w kodzie testu.
 *
 *  Pusty token = konfiguracja nieaktywna: nadawca nie powstaje i nie otwiera żadnego połączenia. */
import configJson from "../../../../../telemetry/config.json";

/** Chmura europejska PostHoga. Jedyny host, do którego nadawca wysyła poza testami. */
export const EU_HOST = "https://eu.i.posthog.com";
/** Paczka zdarzeń. */
export const BATCH_PATH = "/batch/";
/** Pojedyncze zdarzenie (droga zapasowa dla wyjątków). */
export const SINGLE_PATH = "/i/v0/e/";
/** Zdalna konfiguracja (flagi z ładunkiem). */
export const FLAGS_PATH = "/flags/?v=2";

export type ExceptionTransport = "batch" | "single";

export interface TelemetryConfig {
  host: string;
  token: string;
  /** Klucz flagi zdalnej konfiguracji; pusty = bez zdalnej konfiguracji (nadawca nie pyta o `/flags`). */
  controlFlag: string;
  exceptionTransport: ExceptionTransport;
}

/** Token projektu: pusty albo `phc_` i znaki alfanumeryczne. */
const TOKEN_RE = /^(?:phc_[A-Za-z0-9]{20,80})?$/;
/** Token, z którym wolno wysyłać: niepusty i zgodny ze wzorcem tokenu projektu. */
const USABLE_TOKEN_RE = /^phc_[A-Za-z0-9]{20,80}$/;

/** Czy token nadaje się do wysyłki (nadawca sprawdza to przy tworzeniu i przed każdym żądaniem). */
export function tokenUsable(token: unknown): boolean {
  return typeof token === "string" && USABLE_TOKEN_RE.test(token);
}
const FLAG_RE = /^[a-z][a-z0-9-]{0,63}$/;
const LOOPBACK_RE = /^http:\/\/127\.0\.0\.1:\d{1,5}$/;

export type ConfigProblem = "shape" | "host" | "token" | "flag" | "transport";

/** Obiekt konfiguracji → konfiguracja albo powód odrzucenia. `allowLoopback` tylko w testach (atrapa serwera). */
export function parseTelemetryConfig(raw: unknown, opts: { allowLoopback?: boolean } = {}): { ok: true; config: TelemetryConfig } | { ok: false; problem: ConfigProblem } {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return { ok: false, problem: "shape" };
  const r = raw as Record<string, unknown>;
  const host = typeof r.host === "string" ? r.host.replace(/\/+$/, "") : "";
  if (!(host === EU_HOST || (opts.allowLoopback === true && LOOPBACK_RE.test(host)))) return { ok: false, problem: "host" };
  const token = r.projectToken ?? r.token;
  if (typeof token !== "string" || !TOKEN_RE.test(token)) return { ok: false, problem: "token" };
  const controlFlag = r.controlFlag ?? "telemetry-control";
  if (typeof controlFlag !== "string" || !(controlFlag === "" || FLAG_RE.test(controlFlag))) return { ok: false, problem: "flag" };
  const transport = r.exceptionTransport ?? "batch";
  if (transport !== "batch" && transport !== "single") return { ok: false, problem: "transport" };
  return { ok: true, config: { host, token, controlFlag, exceptionTransport: transport } };
}

/** Konfiguracja z budowy. Zła konfiguracja = pusty token (nic nie wychodzi). */
export function buildTelemetryConfig(): TelemetryConfig {
  const p = parseTelemetryConfig(configJson);
  return p.ok ? p.config : { host: EU_HOST, token: "", controlFlag: "telemetry-control", exceptionTransport: "batch" };
}
