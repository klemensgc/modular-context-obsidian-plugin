/** Test stand-in for `tailscale serve`: an HTTP proxy that drops any `Tailscale-User-Login` sent by the client, adds
 *  the configured login and forwards to the entrance port with the original `Host`. `mutateResponse` lets a test
 *  tamper with answers (for example strip the signature). An SSE answer (`text/event-stream`) is passed through
 *  chunk by chunk, as `tailscale serve` does, optionally through `mutateChunk`. Every byte sent back is kept in
 *  `captured` (tests look for needles in what crossed the "network"). Never touches Tailscale itself. */
import { createServer, request, type IncomingHttpHeaders, type Server } from "node:http";

export interface FakeServe {
  port: number;
  /** Change the login injected for following requests. */
  login: string;
  mutateResponse: ((status: number, headers: IncomingHttpHeaders, body: Buffer) => { status: number; headers: IncomingHttpHeaders; body: Buffer }) | null;
  /** Last forwarded raw request (for replay tests). */
  last: { method: string; path: string; headers: IncomingHttpHeaders; body: Buffer } | null;
  /** Tamper with stream chunks (null = pass through). */
  mutateChunk: ((chunk: Buffer) => Buffer) | null;
  /** All response bytes forwarded so far (capped at 16 MiB). */
  captured: Buffer[];
  /** The other Mac is off: requests are taken but never forwarded or answered (the caller's own time limit ends them). */
  offline: boolean;
  /** The other Mac is slow: each request is forwarded only after this many milliseconds. */
  delayMs: number;
  /** Cut every open stream (simulated network break). */
  cutStreams(): void;
  /** Open stream connections. */
  readonly streams: number;
  close(): Promise<void>;
}

export async function startFakeServe(opts: { port?: number; targetPort: number | (() => number | null); login: string }): Promise<FakeServe> {
  const open = new Set<import("node:http").ServerResponse>();
  let capturedBytes = 0;
  const capture = (b: Buffer) => { if (capturedBytes < 16 * 1024 * 1024) { state.captured.push(Buffer.from(b)); capturedBytes += b.length; } };
  const state: FakeServe = { port: 0, login: opts.login, mutateResponse: null, mutateChunk: null, captured: [], last: null, close: async () => undefined,
    offline: false, delayMs: 0,
    cutStreams: () => { for (const r of open) r.destroy(); open.clear(); }, get streams() { return open.size; } };
  const server: Server = createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => {
      if (state.offline) return;
      if (state.delayMs > 0) setTimeout(forward, state.delayMs);
      else forward();
    });
    const forward = () => {
      const body = Buffer.concat(chunks);
      const headers: IncomingHttpHeaders = { ...req.headers };
      delete headers["tailscale-user-login"];
      delete headers["tailscale-user-name"];
      headers["tailscale-user-login"] = state.login;
      headers.connection = "close";
      // Live view subscriptions run in the background; `last` keeps the last request of the stage-1 operations.
      if (!/:subscribe(?:\?|$)/.test(req.url ?? "")) state.last = { method: req.method ?? "GET", path: req.url ?? "/", headers: { ...req.headers }, body };
      const up = request({ host: "127.0.0.1", port: (typeof opts.targetPort === "function" ? opts.targetPort() : opts.targetPort) ?? 1, method: req.method, path: req.url, headers, agent: false }, (r) => {
        if (/^text\/event-stream/i.test(String(r.headers["content-type"] ?? ""))) {
          const h = { ...r.headers };
          delete h["content-length"]; delete h["transfer-encoding"]; delete h.connection;
          res.writeHead(r.statusCode ?? 200, h as Record<string, string>);
          res.flushHeaders();
          open.add(res);
          r.on("data", (c: Buffer) => { const out = state.mutateChunk ? state.mutateChunk(c) : c; capture(out); res.write(out); });
          r.on("end", () => { open.delete(res); res.end(); });
          r.on("error", () => { open.delete(res); res.destroy(); });
          res.on("close", () => { open.delete(res); r.destroy(); });
          return;
        }
        const rc: Buffer[] = [];
        r.on("data", (c: Buffer) => rc.push(c));
        r.on("end", () => {
          let out: { status: number; headers: IncomingHttpHeaders; body: Buffer } = { status: r.statusCode ?? 502, headers: { ...r.headers }, body: Buffer.concat(rc) };
          if (state.mutateResponse) out = state.mutateResponse(out.status, out.headers, out.body);
          capture(out.body);
          out.headers["content-length"] = String(out.body.length);
          delete out.headers["transfer-encoding"];
          delete out.headers.connection;
          res.writeHead(out.status, out.headers as Record<string, string>);
          res.end(out.body);
        });
      });
      up.on("error", () => { res.writeHead(502); res.end(); });
      up.end(body);
    };
  });
  await new Promise<void>((resolve, reject) => { server.once("error", reject); server.listen(opts.port ?? 0, "127.0.0.1", () => resolve()); });
  const bound = server.address();
  state.port = bound && typeof bound === "object" ? bound.port : 0;
  state.close = () => new Promise<void>((r) => { server.closeAllConnections?.(); server.close(() => r()); });
  return state;
}
