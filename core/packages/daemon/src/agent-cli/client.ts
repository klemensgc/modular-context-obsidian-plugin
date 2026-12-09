// HTTP polecenia `modularos` do usługi: zawsze 127.0.0.1, nagłówek `X-MC-Dock: 1`, ciało JSON. Na wzór
// src/mo/client.ts. Ciała odpowiedzi nie są nigdzie logowane: idą wyłącznie do sprawdzenia i maskowania w main.ts.
import { request as httpRequest } from "node:http";

/** Największa odpowiedź, jaką polecenie czyta (lista wszystkich ustawień mieści się z zapasem). */
const REPLY_MAX_BYTES = 1024 * 1024;

export interface Reply { status: number; body: Record<string, unknown> }

/** Brak odpowiedzi: `code` to `timeout`, `too-large` albo kod błędu gniazda (np. `ECONNREFUSED`, `EPERM`). */
export class ServiceDown extends Error {
  constructor(readonly code: string) { super(code); this.name = "ServiceDown"; }
}

export function send(port: number, method: "GET" | "POST", path: string, body: unknown, timeoutMs: number): Promise<Reply> {
  return new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const headers: Record<string, string | number> = { "X-MC-Dock": "1", Accept: "application/json" };
    if (payload !== undefined) {
      headers["Content-Type"] = "application/json";
      headers["Content-Length"] = Buffer.byteLength(payload);
    }
    let done = false;
    const fail = (code: string) => { if (!done) { done = true; reject(new ServiceDown(code)); } };
    const req = httpRequest({ host: "127.0.0.1", port, method, path, headers, timeout: timeoutMs }, (res) => {
      const chunks: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => {
        size += c.length;
        if (size > REPLY_MAX_BYTES) { fail("too-large"); req.destroy(); return; }
        chunks.push(c);
      });
      res.on("end", () => {
        if (done) return;
        let parsed: Record<string, unknown> = {};
        try {
          const v = JSON.parse(Buffer.concat(chunks).toString("utf8"));
          if (v && typeof v === "object" && !Array.isArray(v)) parsed = v as Record<string, unknown>;
        } catch { /* ciało nie-JSON → puste */ }
        done = true;
        resolve({ status: res.statusCode ?? 0, body: parsed });
      });
      res.on("error", (e: NodeJS.ErrnoException) => fail(e.code ?? "reply"));
    });
    req.on("timeout", () => { fail("timeout"); req.destroy(); });
    req.on("error", (e: NodeJS.ErrnoException) => fail(e.code ?? "connect"));
    req.end(payload);
  });
}
