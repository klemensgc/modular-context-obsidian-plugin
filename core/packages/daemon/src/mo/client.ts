/** HTTP do usługi dockd (kontrakt.md §4). Port z `MC_DOCK_PORT`, inaczej 47823, zawsze 127.0.0.1.
 *  Brak połączenia = `unavailable` (kod 123); żadnej zapasowej drogi. Ciała odpowiedzi nie są logowane. */
import { request as httpRequest } from "node:http";

export const DEFAULT_PORT = 47823;

export function servicePort(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.MC_DOCK_PORT;
  const n = raw && /^\d+$/.test(raw) ? Number(raw) : NaN;
  return n > 0 && n < 65536 ? n : DEFAULT_PORT;
}

export interface Reply { status: number; body: Record<string, unknown> }

export class ServiceDown extends Error {}

export class Client {
  constructor(private readonly port: number, private readonly timeoutMs = 35_000) {}

  get(path: string, query: Record<string, string | number> = {}, signal?: AbortSignal): Promise<Reply> {
    const qs = new URLSearchParams(Object.entries(query).map(([k, v]) => [k, String(v)])).toString();
    return this.send("GET", qs ? `${path}?${qs}` : path, undefined, signal);
  }

  post(path: string, body: unknown, signal?: AbortSignal): Promise<Reply> {
    return this.send("POST", path, JSON.stringify(body), signal);
  }

  private send(method: string, path: string, body: string | undefined, signal?: AbortSignal): Promise<Reply> {
    return new Promise((resolve, reject) => {
      const headers: Record<string, string | number> = { "X-MC-Dock": "1", Accept: "application/json" };
      if (body !== undefined) {
        headers["Content-Type"] = "application/json";
        headers["Content-Length"] = Buffer.byteLength(body);
      }
      const req = httpRequest({ host: "127.0.0.1", port: this.port, method, path, headers, signal, timeout: this.timeoutMs }, (res) => {
        const chunks: Buffer[] = [];
        let size = 0;
        res.on("data", (c: Buffer) => {
          size += c.length;
          if (size > 4 * 1024 * 1024) { req.destroy(new ServiceDown("reply too large")); return; }
          chunks.push(c);
        });
        res.on("end", () => {
          let parsed: Record<string, unknown> = {};
          try {
            const v = JSON.parse(Buffer.concat(chunks).toString("utf8"));
            if (v && typeof v === "object" && !Array.isArray(v)) parsed = v as Record<string, unknown>;
          } catch { /* ciało nie-JSON (np. 403 tekstem) → puste */ }
          resolve({ status: res.statusCode ?? 0, body: parsed });
        });
        res.on("error", (e) => reject(new ServiceDown(e.message)));
      });
      req.on("timeout", () => req.destroy(new ServiceDown("timeout")));
      req.on("error", (e: NodeJS.ErrnoException) => reject(e.name === "AbortError" ? e : new ServiceDown(e.code ?? e.message)));
      if (body !== undefined) req.write(body);
      req.end();
    });
  }
}
