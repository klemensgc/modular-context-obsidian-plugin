/** Atrapa usługi sejfu dla testów `mo` (kontrakt.md §4, §8). Słucha wyłącznie na 127.0.0.1, porty
 *  47990–47999 (zajęty = następny). Gra też rolę aplikacji: pieczętuje zmyślone wartości kluczem
 *  `mo` (sealForTest). Tryby: granted, pending (→ granted po `decide`/`autoGrantMs`), denied,
 *  cooldown, gone (410 raz, potem jak granted), unavailable, busy, paused, peer-unknown. */
import { createServer, IncomingMessage, Server, ServerResponse } from "node:http";
import { fromB64u, sealForTest } from "../seal";

export type StubMode = "granted" | "pending" | "denied" | "unverified" | "cooldown" | "gone" | "unavailable" | "busy" | "paused" | "peer-unknown";

export interface StubRecord { name: string; kind: "password" | "api-key" | "token" | "login" | "note"; values: Record<string, string>; labels?: string[]; reveal?: "ask" | "never"; opRefs?: string[] }

export interface StubRequest { id: string; refs: string[]; reveal: boolean; state: "pending" | "granted" | "denied" | "unverified" | "expired" | "cancelled" }

export class StubService {
  server: Server | null = null;
  port = 0;
  mode: StubMode = "granted";
  autoGrantMs: number | null = null;
  ttl = 3600;
  /** Uszkodzony znacznik pieczęci (test kodu 123). */
  corrupt = false;
  readonly calls: Array<{ method: string; path: string; body: unknown; headers: IncomingMessage["headers"] }> = [];
  readonly requests = new Map<string, StubRequest>();
  readonly granted = new Set<string>();
  private goneOnce = false;
  private seq = 0;

  constructor(readonly records: StubRecord[]) {}

  async start(from = 47990, to = 47999): Promise<number> {
    for (let port = from; port <= to; port++) {
      const server = createServer((req, res) => this.handle(req, res));
      const ok = await new Promise<boolean>((resolve) => {
        server.once("error", () => resolve(false));
        server.listen(port, "127.0.0.1", () => resolve(true));
      });
      if (ok) { this.server = server; this.port = port; return port; }
    }
    throw new Error("no free stub port in 47990–47999");
  }

  stop(): Promise<void> {
    return new Promise((r) => { if (!this.server) { r(); return; } this.server.closeAllConnections(); this.server.close(() => r()); });
  }

  decide(id: string, decision: "granted" | "denied" | "unverified"): void {
    const r = this.requests.get(id);
    if (!r) return;
    r.state = decision;
    if (decision === "granted") r.refs.forEach((x) => this.granted.add(this.key(x, r.reveal)));
  }

  private key(ref: string, reveal: boolean): string { return `${reveal ? "print" : "use"}:${ref}`; }

  private find(ref: string): StubRecord[] {
    if (ref.startsWith("@")) return this.records.filter((r) => r.labels?.includes(ref.slice(1)));
    if (ref.startsWith("op://")) return this.records.filter((r) => r.opRefs?.includes(ref));
    const name = ref.replace(/^mo:\/\//, "").split("/")[0];
    return this.records.filter((r) => r.name === name);
  }

  private items(ref: string): Array<{ ref: string; name: string; field: string; value: string }> | null {
    const recs = this.find(ref);
    if (!recs.length) return null;
    const field = ref.startsWith("mo://") ? ref.slice(5).split("/")[1] : undefined;
    const out: Array<{ ref: string; name: string; field: string; value: string }> = [];
    for (const r of recs) {
      if (field) {
        if (!(field in r.values)) return null;
        out.push({ ref, name: r.name, field, value: r.values[field] });
      } else {
        for (const [f, v] of Object.entries(r.values)) out.push({ ref, name: r.name, field: f, value: v });
      }
    }
    return out;
  }

  private send(res: ServerResponse, status: number, body: unknown): void {
    const text = JSON.stringify(body);
    res.writeHead(status, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(text) });
    res.end(text);
  }

  private newRequest(refs: string[], reveal: boolean): StubRequest {
    const existing = [...this.requests.values()].find((r) => r.state === "pending" && r.reveal === reveal && r.refs.join() === refs.join());
    if (existing) return existing;
    const id = `req_${(++this.seq).toString(16).padStart(16, "0")}`;
    const r: StubRequest = { id, refs, reveal, state: "pending" };
    this.requests.set(id, r);
    if (this.mode === "denied") setTimeout(() => this.decide(id, "denied"), 50);
    if (this.mode === "unverified") setTimeout(() => this.decide(id, "unverified"), 50);
    if (this.autoGrantMs !== null) setTimeout(() => this.decide(id, "granted"), this.autoGrantMs);
    return r;
  }

  private names(refs: string[]): string[] {
    return [...new Set(refs.flatMap((r) => (this.find(r).map((x) => x.name))))];
  }

  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? "/", "http://127.0.0.1");
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    let body: Record<string, unknown> = {};
    try { if (chunks.length) body = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch { /* zostaje puste */ }
    this.calls.push({ method: req.method ?? "", path: url.pathname, body, headers: req.headers });
    if (req.headers["x-mc-dock"] !== "1") { res.writeHead(403); res.end("forbidden"); return; }
    if (this.mode === "unavailable") return this.send(res, 503, { ok: false, error: "vault-unavailable" });
    if (this.mode === "peer-unknown") return this.send(res, 403, { ok: false, error: "peer-unknown" });
    if (this.mode === "paused") return this.send(res, 503, { ok: false, error: "vault-paused" });
    const t = Math.floor(Date.now() / 1000);
    const refs = Array.isArray(body.refs) ? (body.refs as string[]) : [];
    const reveal = body.mode === "print" || body.reveal === true;

    switch (`${req.method} ${url.pathname}`) {
      case "GET /api/secrets/whoami":
        return this.send(res, 200, { caller: { kind: "agent", agent: "claude", label: "stub", subjectPid: process.pid } });
      case "GET /api/secrets/list":
        return this.send(res, 200, { items: this.records.map((r) => ({ name: r.name, kind: r.kind, fields: Object.keys(r.values), labels: r.labels ?? [], reveal: r.reveal ?? "ask", access: this.granted.has(this.key(`mo://${r.name}`, false)) ? { expiresAt: t + this.ttl, usesLeft: null } : null })), truncated: false });
      case "GET /api/secrets/status":
        return this.send(res, 200, { state: "ready", grants: [...this.granted].map((g, i) => ({ id: `gr_${i}`, names: [g.split("://")[1]], scope: "agent", reveal: g.startsWith("print"), expiresAt: t + this.ttl, usesLeft: null })), pending: [...this.requests.values()].filter((r) => r.state === "pending").map((r) => ({ id: r.id, names: this.names(r.refs), expiresAt: t + 1800 })) });
      case "POST /api/secrets/revoke":
        return this.send(res, 403, { ok: false, error: "agent-caller" });
      case "POST /api/secrets/cancel": {
        const r = this.requests.get(String(body.id));
        if (r && r.state === "pending") r.state = "cancelled";
        return this.send(res, 200, {});
      }
      case "GET /api/secrets/request": {
        const r = this.requests.get(url.searchParams.get("id") ?? "");
        if (!r) return this.send(res, 404, { ok: false, error: "unknown-request" });
        const wait = Math.min(25, Number(url.searchParams.get("wait") ?? 0)) * 1000;
        const until = Date.now() + wait;
        while (r.state === "pending" && Date.now() < until && !req.destroyed) await new Promise((x) => setTimeout(x, 20));
        return this.send(res, 200, { state: r.state, ...(r.state === "granted" ? { grants: [{ id: "gr_1", expiresAt: t + this.ttl }] } : {}) });
      }
      case "POST /api/secrets/request":
      case "POST /api/secrets/use": {
        const isUse = url.pathname.endsWith("/use");
        if (!refs.length || refs.length > 8) return this.send(res, 400, { ok: false, error: "bad-request", what: "refs" });
        const resolved = refs.map((r) => this.items(r));
        if (resolved.some((x) => x === null)) return this.send(res, 404, { ok: false, error: "not-available", names: refs.map((r) => r.replace(/^mo:\/\//, "")) });
        const names = this.names(refs);
        if (reveal && refs.some((r) => this.find(r).some((x) => x.reveal === "never"))) return this.send(res, 409, { ok: false, error: "reveal-never", names });
        if (this.mode === "cooldown") return this.send(res, 403, { ok: false, error: "denied-cooldown", names, retryAfter: 540 });
        if (this.mode === "busy" && isUse) return this.send(res, 503, { ok: false, error: "vault-busy" });
        if (this.mode === "gone" && isUse && !this.goneOnce) { this.goneOnce = true; return this.send(res, 410, { ok: false, error: "grant-gone", names }); }
        const has = this.mode === "granted" || this.mode === "gone" || refs.every((r) => this.granted.has(this.key(r, reveal)));
        if (!has) {
          if (isUse && body.ask !== true) return this.send(res, 403, { ok: false, error: "no-grant", names });
          const r = this.newRequest(refs, reveal);
          return this.send(res, 202, { state: "pending", request: { id: r.id, names, expiresAt: t + 1800 } });
        }
        if (!isUse) return this.send(res, 200, { state: "granted", grants: [{ id: "gr_1", names, expiresAt: t + this.ttl }] });
        const flat = resolved.flatMap((x) => x ?? []);
        const useId = `use_${(++this.seq).toString(16).padStart(16, "0")}`;
        const sealed = sealForTest(fromB64u(String(body.pub)), flat.map((x) => x.value), useId);
        if (this.corrupt) sealed.box = sealed.box.slice(0, -2) + (sealed.box.endsWith("AA") ? "BB" : "AA");
        return this.send(res, 200, { ok: true, useId, items: flat.map(({ ref, name, field }) => ({ ref, name, field })), ...sealed, expiresAt: t + this.ttl, usesLeft: null });
      }
    }
    return this.send(res, 404, { ok: false, error: "not-found" });
  }
}
