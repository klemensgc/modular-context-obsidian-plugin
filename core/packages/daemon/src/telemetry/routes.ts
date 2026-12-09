/** Trasy lokalne telemetrii (`127.0.0.1`, nagłówek `X-MC-Dock: 1`):
 *
 *  - `GET  /api/telemetry/status`: stan bramki i powód, liczniki; identyfikator instalacji tylko dla człowieka;
 *    `offSeen` z `offId`: wyłączenie zobaczone przez usługę (już zapisane w pliku stanu), do zapisu w aplikacji.
 *  - `POST /api/telemetry/event`: zdarzenie od aplikacji (`{event, properties}`), wyłącznie klasa A ze schematu
 *    z nadawcą `app`; tylko człowiek; najwyżej `routeEventsPerMinute` na minutę.
 *  - `POST /api/telemetry/switch`: wyłącznie `{enabled: false}`, od każdego. Włączenia tą trasą nie ma: przychodzi
 *    tylko ramką `telemetry.state` od aplikacji.
 *  - `POST /api/telemetry/reset-id`: tylko proces aplikacji (`peer.supervisor`).
 *  - `POST /api/telemetry/board-error`: błąd strony tablicy (`{error_class, file, line, col}`), tylko człowiek; strona
 *    nie wysyła komunikatu ani adresu pliku, a usługa i tak przepuszcza pola wyłącznie przez listy i zakresy.
 *
 *
 *  Zgłoszenia (feedback.ts), też tylko człowiek:
 *  - `POST /api/feedback/preview`: wejście formularza → właściwości dokładnie takie, jakie wyjdą, i ich skrót;
 *  - `POST /api/feedback` `{digest, seal}`: wysyłka podglądu o tym skrócie z pieczęcią aplikacji (bez niej 403
 *    `seal-required`); w budowie, która nie zbiera, 409 `inactive` i nic nie jest zapisywane;
 *  - `GET  /api/feedback/resolved`: numery naprawione w wydaniach (plik z budowy).
 *
 *  Odpowiedzi niosą wyłącznie stałe kody; nic z ciała żądania nie wraca do klienta ani do dziennika. Wyjątek to
 *  podgląd: wraca w nim tekst zgłoszenia po czyszczeniu, bo człowiek ma zobaczyć dokładnie to, co wyjdzie. */
import type { IncomingMessage, ServerResponse } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import type { TelemetryService } from "./service";

export const TELEMETRY_ROUTE_PREFIX = "/api/telemetry/";
export const TELEMETRY_BODY_MAX = 16 * 1024;
export const FEEDBACK_ROUTE = "/api/feedback";
export const FEEDBACK_PREVIEW_ROUTE = "/api/feedback/preview";
export const FEEDBACK_RESOLVED_ROUTE = "/api/feedback/resolved";
/** Tekst zgłoszenia ma do 4000 znaków (do 4 bajtów każdy) plus pola formularza. */
export const FEEDBACK_BODY_MAX = 32 * 1024;

/** Czy ścieżka należy do tras telemetrii i zgłoszeń (serwer tablicy kieruje je tutaj). */
export function isTelemetryPath(pathname: string): boolean {
  return pathname.startsWith(TELEMETRY_ROUTE_PREFIX) || pathname === FEEDBACK_ROUTE || pathname.startsWith(`${FEEDBACK_ROUTE}/`);
}

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

function reply(res: ServerResponse, status: number, body: unknown): void {
  const text = JSON.stringify(body);
  res.writeHead(status, { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "content-length": Buffer.byteLength(text) });
  res.end(text);
}

function readJson(req: IncomingMessage, max = TELEMETRY_BODY_MAX): Promise<{ ok: true; body: Record<string, unknown> } | { ok: false; error: string }> {
  return new Promise((resolve) => {
    let size = 0;
    const chunks: Buffer[] = [];
    let done = false;
    const finish = (r: { ok: true; body: Record<string, unknown> } | { ok: false; error: string }) => { if (!done) { done = true; resolve(r); } };
    req.on("data", (c: Buffer) => {
      size += c.length;
      if (size > max) { finish({ ok: false, error: "too-large" }); req.resume(); return; }
      chunks.push(c);
    });
    req.on("error", () => finish({ ok: false, error: "bad-request" }));
    req.on("end", () => {
      if (done) return;
      try {
        const o = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        finish(isObj(o) ? { ok: true, body: o } : { ok: false, error: "bad-request" });
      } catch { finish({ ok: false, error: "bad-request" }); }
    });
  });
}

/** Obsługa `/api/telemetry/*`. `identify` = strażnik tras serwera tablicy. */
export async function handleTelemetryRoute(req: IncomingMessage, res: ServerResponse, url: URL, svc: TelemetryService,
  identify: (req: IncomingMessage) => Promise<PeerInfo>): Promise<void> {
  if (req.headers["x-mc-dock"] !== "1") return reply(res, 403, { ok: false, error: "forbidden" });
  if (url.pathname === FEEDBACK_ROUTE || url.pathname.startsWith(`${FEEDBACK_ROUTE}/`)) return handleFeedbackRoute(req, res, url, svc, identify);
  const route = url.pathname.slice(TELEMETRY_ROUTE_PREFIX.length);
  if (req.method === "GET" && route === "status") {
    const peer = await identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown" }));
    const s = svc.status();
    return reply(res, 200, {
      ok: true, active: s.active, errors: s.errors, usage: s.usage, envVar: s.envVar, appFrame: s.appFrame, offSeen: s.offSeen, offId: s.offId,
      installId: peer.kind === "human" ? s.installId : null,
    });
  }
  if (req.method !== "POST" || !["event", "switch", "reset-id", "board-error"].includes(route)) return reply(res, 404, { ok: false, error: "not-found" });
  if (!/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) return reply(res, 415, { ok: false, error: "json-only" });
  const body = await readJson(req);
  if (!body.ok) return reply(res, body.error === "too-large" ? 413 : 400, { ok: false, error: body.error });
  const peer = await identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown" }));

  if (route === "switch") {
    if (body.body.enabled !== false || Object.keys(body.body).length !== 1) return reply(res, 400, { ok: false, error: "off-only" });
    try { svc.switchOff(); } catch { return reply(res, 503, { ok: false, error: "not-saved" }); }
    const s = svc.status();
    return reply(res, 200, { ok: true, errors: s.errors, usage: s.usage });
  }
  if (route === "reset-id") {
    if (peer.kind !== "human" || peer.supervisor !== true) return reply(res, 403, { ok: false, error: "app-only" });
    let id: string | null;
    try { id = svc.resetInstallId(); } catch { return reply(res, 503, { ok: false, error: "not-saved" }); }
    return reply(res, 200, { ok: true, installId: id });
  }
  if (route === "board-error") {
    if (peer.kind === "agent") return reply(res, 403, { ok: false, error: "agent-caller" });
    if (peer.kind !== "human") return reply(res, 403, { ok: false, error: "peer-unknown" });
    const b = body.body;
    if (Object.keys(b).some((k) => !["error_class", "file", "line", "col"].includes(k))) return reply(res, 400, { ok: false, error: "bad-request" });
    if (!svc.routeAllowance("board")) return reply(res, 429, { ok: false, error: "rate-limited" });
    const queued = svc.boardError({ errorClass: b.error_class, file: b.file, line: b.line, col: b.col });
    return reply(res, 202, { ok: true, queued });
  }
  // route === "event"
  if (peer.kind === "agent") return reply(res, 403, { ok: false, error: "agent-caller" });
  if (peer.kind !== "human") return reply(res, 403, { ok: false, error: "peer-unknown" });
  const { event, properties } = body.body;
  if (typeof event !== "string" || (properties !== undefined && !isObj(properties)) || Object.keys(body.body).some((k) => k !== "event" && k !== "properties")) {
    return reply(res, 400, { ok: false, error: "bad-request" });
  }
  if (!svc.routeAllowance("app")) return reply(res, 429, { ok: false, error: "rate-limited" });
  const queued = svc.emit(event, properties ?? {}, "app");
  return reply(res, 202, { ok: true, queued });
}

const SUBMIT_STATUS: Record<string, number> = {
  "bad-request": 400, inactive: 409, "preview-unknown": 409, duplicate: 409, "seal-key-missing": 503, "seal-required": 403,
  "not-saved": 503, "rate-limited": 429,
};

/** `/api/feedback*`: podgląd, wysyłka, numery naprawione. */
async function handleFeedbackRoute(req: IncomingMessage, res: ServerResponse, url: URL, svc: TelemetryService,
  identify: (req: IncomingMessage) => Promise<PeerInfo>): Promise<void> {
  if (req.method === "GET" && url.pathname === FEEDBACK_RESOLVED_ROUTE) return reply(res, 200, { ok: true, reports: svc.resolvedReports() });
  const post = url.pathname === FEEDBACK_PREVIEW_ROUTE || url.pathname === FEEDBACK_ROUTE;
  if (req.method !== "POST" || !post) return reply(res, 404, { ok: false, error: "not-found" });
  if (!/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) return reply(res, 415, { ok: false, error: "json-only" });
  const body = await readJson(req, FEEDBACK_BODY_MAX);
  if (!body.ok) return reply(res, body.error === "too-large" ? 413 : 400, { ok: false, error: body.error });
  const peer = await identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown" }));
  if (peer.kind === "agent") return reply(res, 403, { ok: false, error: "agent-caller" });
  if (peer.kind !== "human") return reply(res, 403, { ok: false, error: "peer-unknown" });
  if (url.pathname === FEEDBACK_PREVIEW_ROUTE) {
    await svc.refreshSnapshot();
    const r = svc.feedbackPreview(body.body);
    if (!r.ok) return reply(res, r.error === "bad-request" ? 400 : 422, { ok: false, error: r.error });
    return reply(res, 200, r);
  }
  const r = await svc.feedbackSubmit(body.body);
  if (r.ok) return reply(res, 202, r);
  return reply(res, SUBMIT_STATUS[r.error] ?? 400, r.error === "rate-limited" ? { ok: false, error: r.error, retryAt: r.retryAt } : { ok: false, error: r.error });
}

/** Haki dla serwera tablicy (`DockServerOptions.telemetry`). */
export function telemetryServerHooks(svc: TelemetryService) {
  return {
    handle: (req: IncomingMessage, res: ServerResponse, url: URL, identify: (req: IncomingMessage) => Promise<PeerInfo>) =>
      handleTelemetryRoute(req, res, url, svc, identify),
    routeError: (pathname: string, status: number, error: unknown) => svc.routeError(pathname, status, error),
  };
}
