/** Atrapa serwera zbierającego dla testów telemetrii: wyłącznie `127.0.0.1`, port 0 (wolny, przydzielony przez
 *  system). Zapisuje każde żądanie; `/flags` odpowiada pustą konfiguracją. Żaden test nie łączy się z niczym innym. */
import { createServer, type Server } from "node:http";

export interface CollectedRequest { method: string; url: string; body: string; json: any }

export class FakeCollector {
  readonly server: Server;
  readonly reqs: CollectedRequest[] = [];
  url = "";

  constructor() {
    this.server = createServer((req, res) => {
      let body = "";
      req.on("data", (c) => { body += c; });
      req.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(body); } catch {}
        this.reqs.push({ method: req.method ?? "", url: req.url ?? "", body, json });
        res.writeHead(200, { "content-type": "application/json" });
        res.end(req.url?.startsWith("/flags") ? JSON.stringify({ flags: {} }) : "{}");
      });
    });
  }

  async listen(): Promise<this> {
    await new Promise<void>((ok) => this.server.listen(0, "127.0.0.1", ok));
    const a = this.server.address();
    this.url = `http://127.0.0.1:${typeof a === "object" && a ? a.port : 0}`;
    return this;
  }

  /** Żądania wysyłki (bez `/flags`). */
  sends(): CollectedRequest[] { return this.reqs.filter((r) => !r.url.startsWith("/flags")); }

  /** Zdarzenia ze wszystkich wysyłek (paczka i pojedyncze). */
  events(): any[] {
    return this.sends().flatMap((r) => (r.url === "/batch/" ? r.json?.batch ?? [] : [r.json]));
  }

  async close(): Promise<void> {
    this.server.closeAllConnections();
    await new Promise<void>((ok) => this.server.close(() => ok()));
  }
}
