/** Sejf: trasy HTTP `/api/secrets/*` (kontrakt sejfu §4).
 *
 *  Każda trasa: `X-MC-Dock: 1` → identyfikacja strażnikiem → podmiot. Nieustalony wołający = 403 `peer-unknown` na
 *  KAŻDEJ trasie (bez polityki fail-open strażnika). `revoke` tylko człowiek, `sync` tylko nadzorca. Tras zatwierdzania,
 *  odmowy, tworzenia rekordu, odczytu wartości ani dziennika nie ma — i tak ma zostać. */
import type { IncomingMessage, ServerResponse } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { fail, type Reply, type SecretsService } from "./service";
import type { Subject } from "./subject";
import { LIMITS } from "./wire";

export const SECRETS_ROUTES = [
  "/api/secrets/whoami", "/api/secrets/list", "/api/secrets/status", "/api/secrets/request",
  "/api/secrets/cancel", "/api/secrets/use", "/api/secrets/revoke", "/api/secrets/sync",
] as const;
export const SECRETS_ROUTE_SET: ReadonlySet<string> = new Set<string>(SECRETS_ROUTES);

export interface SecretsRouteContext {
  service: SecretsService | null;
  identify(req: IncomingMessage): Promise<PeerInfo>;
  subject(peer: PeerInfo): Promise<Subject | null>;
}

const METHODS: Record<string, "GET" | "POST" | "BOTH"> = {
  "/api/secrets/whoami": "GET", "/api/secrets/list": "GET", "/api/secrets/status": "GET", "/api/secrets/request": "BOTH",
  "/api/secrets/cancel": "POST", "/api/secrets/use": "POST", "/api/secrets/revoke": "POST", "/api/secrets/sync": "GET",
};

function reply(res: ServerResponse, r: Reply): void {
  if (res.headersSent || res.destroyed) return;
  const body = JSON.stringify(r.body);
  res.writeHead(r.status, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", "Content-Length": Buffer.byteLength(body) });
  res.end(body);
}

type Body = { ok: true; value: Record<string, unknown> } | { ok: false };

function readBody(req: IncomingMessage): Promise<Body> {
  return new Promise((resolve) => {
    const ct = String(req.headers["content-type"] ?? "");
    if (!/^application\/json(\s*;|$)/i.test(ct)) { req.resume(); return resolve({ ok: false }); }
    const parts: Buffer[] = [];
    let size = 0, over = false;
    req.on("data", (c: Buffer) => {
      size += c.length;
      if (size > LIMITS.bodyMax) { over = true; return; }
      parts.push(c);
    });
    req.on("end", () => {
      const raw = Buffer.concat(parts);
      for (const p of parts) p.fill(0);
      if (over) return resolve({ ok: false });
      try {
        const v = JSON.parse(raw.toString("utf8"));
        resolve(v && typeof v === "object" && !Array.isArray(v) ? { ok: true, value: v } : { ok: false });
      } catch { resolve({ ok: false }); }
      finally { raw.fill(0); }
    });
    req.on("error", () => resolve({ ok: false }));
  });
}

const intParam = (v: string | null, min: number, max: number, dflt: number): number => {
  if (v === null || !/^\d{1,9}$/.test(v)) return dflt;
  return Math.min(max, Math.max(min, Number(v)));
};

/** Obsługa jednej trasy z `SECRETS_ROUTE_SET`. Zawsze odpowiada. */
export async function secretsRoute(req: IncomingMessage, res: ServerResponse, url: URL, ctx: SecretsRouteContext): Promise<void> {
  const path = url.pathname;
  const want = METHODS[path];
  if (!want || (want !== "BOTH" && req.method !== want) || (req.method !== "GET" && req.method !== "POST")) {
    req.resume();
    return reply(res, { status: 405, body: { ok: false, error: "bad-request", what: "method" } });
  }
  if (req.headers["x-mc-dock"] !== "1") {
    req.resume();
    res.writeHead(403, { "Content-Type": "text/plain; charset=utf-8" });
    res.end("Forbidden");
    return;
  }
  // Identyfikacja startuje od razu (połączenie musi być jeszcze otwarte, żeby lsof widział klienta).
  const peerP = ctx.identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown", reason: "lsof-error" }));
  const bodyP: Promise<Body> = req.method === "POST" ? readBody(req) : Promise.resolve({ ok: true, value: {} });
  const peer = await peerP;
  if (req.socket.destroyed) return;
  const svc = ctx.service;

  if (path === "/api/secrets/sync") {
    await bodyP;
    if (peer.kind !== "human" || peer.supervisor !== true) return reply(res, fail(peer.kind === "agent" ? "agent-caller" : "peer-unknown"));
    if (!svc || !svc.supervised) return reply(res, fail("vault-unavailable"));
    const nonce = req.headers["x-mo-sync-nonce"];
    if (typeof nonce !== "string" || !/^[A-Za-z0-9_-]{22}$/.test(nonce) || Buffer.from(nonce, "base64url").length !== 16) {
      return reply(res, { status: 400, body: { ok: false, error: "bad-nonce" } });
    }
    const ackRaw = url.searchParams.get("ack");
    return reply(res, await svc.sync(nonce, intParam(url.searchParams.get("since"), 0, Number.MAX_SAFE_INTEGER, 0),
      ackRaw === null ? null : intParam(ackRaw, 0, Number.MAX_SAFE_INTEGER, 0), intParam(url.searchParams.get("wait"), 0, LIMITS.longPollMaxSec, 0)));
  }

  if (peer.kind === "unknown") {
    await bodyP;
    svc?.noteRefused("peer-unknown");
    return reply(res, fail("peer-unknown"));
  }

  if (path === "/api/secrets/revoke") {
    const body = await bodyP;
    if (peer.kind !== "human" || peer.remote) return reply(res, fail(peer.kind === "agent" ? "agent-caller" : "peer-unknown"));
    if (!svc || !svc.supervised) return reply(res, fail("vault-unavailable"));
    if (!body.ok) return reply(res, fail("bad-request", { what: "body" }));
    return reply(res, svc.revoke(body.value));
  }

  const subject = await ctx.subject(peer).catch(() => null);
  const body = await bodyP;
  if (!subject) {
    svc?.noteRefused("peer-unknown");
    return reply(res, fail("peer-unknown"));
  }
  if (!svc || !svc.available) return reply(res, fail("vault-unavailable"));
  if (!body.ok) return reply(res, fail("bad-request", { what: "body" }));

  switch (path) {
    case "/api/secrets/whoami": return reply(res, svc.whoami(subject));
    case "/api/secrets/list": return reply(res, svc.list(subject));
    case "/api/secrets/status": return reply(res, svc.status(subject));
    case "/api/secrets/request":
      if (req.method === "POST") return reply(res, svc.request(subject, body.value));
      return reply(res, await svc.getRequest(subject, url.searchParams.get("id"), intParam(url.searchParams.get("wait"), 0, LIMITS.longPollMaxSec, 0)));
    case "/api/secrets/cancel": return reply(res, svc.cancel(subject, body.value.id));
    case "/api/secrets/use": return reply(res, await svc.use(subject, body.value));
  }
  return reply(res, fail("bad-request"));
}
