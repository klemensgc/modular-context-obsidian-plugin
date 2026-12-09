/** Zapytania pluginu do demona tablicy (tryb dockBackend "daemon") przez moduł http Node.
 *  Nie przez fetch/requestUrl: renderer Obsidiana dokłada `Origin: app://obsidian.md`, a serwer
 *  tablicy odrzuca obce Origin (403). Klient lokalny bez Origin + X-MC-Dock: 1 przechodzi. */

export interface DockHttpResult { status: number; json: any }

function call(port: number, method: "GET" | "POST", path: string, body: unknown, timeoutMs: number): Promise<DockHttpResult | null> {
  return new Promise((resolve) => {
    let http: typeof import("http");
    try { http = require("http"); } catch { resolve(null); return; }
    const payload = body === undefined ? null : Buffer.from(JSON.stringify(body), "utf8");
    const headers: Record<string, string | number> = { "X-MC-Dock": "1" };
    if (payload) { headers["Content-Type"] = "application/json"; headers["Content-Length"] = payload.length; }
    const req = http.request({ host: "127.0.0.1", port, path, method, headers, timeout: timeoutMs }, (res) => {
      const chunks: Buffer[] = [];
      res.on("data", (c: Buffer) => chunks.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch {}
        resolve({ status: res.statusCode ?? 0, json });
      });
      res.on("error", () => resolve(null));
    });
    req.on("timeout", () => { req.destroy(); resolve(null); });
    req.on("error", () => resolve(null));
    req.end(payload ?? undefined);
  });
}

export const dockHttp = {
  get: (port: number, path: string, timeoutMs = 3000) => call(port, "GET", path, undefined, timeoutMs),
  post: (port: number, path: string, body: unknown, timeoutMs = 5000) => call(port, "POST", path, body, timeoutMs),
  /** true, gdy port obsługuje demon (health z mode:"daemon"). */
  async health(port: number, timeoutMs = 1500): Promise<boolean> {
    const r = await call(port, "GET", "/api/health", undefined, timeoutMs);
    return r?.status === 200 && r.json?.mode === "daemon";
  },
};
