/** Conformance lab for the official A2A TCK (sandbox only, never in the service).
 *
 *  The TCK knows neither our request signatures nor our required extensions. The lab starts a recipient node and a
 *  test sender identity in one process, pairs them through the normal pairing flow (human approvals minted in the
 *  lab, as a person would click), and puts a proxy in front of the recipient: for every TCK request it adds the
 *  `A2A-Extensions` header and our extension metadata to SendMessage, signs the request with the paired test key and
 *  forwards it through a stand-in for `tailscale serve` (which adds the tailnet login). The agent card URL is rewritten
 *  to the proxy. Production code paths are unchanged: the recipient verifies exactly as it always does. */
import { randomBytes } from "node:crypto";
import { createServer, request, type Server } from "node:http";
import type { PeerInfo } from "../../core/peer-guard";
import { A2A_VERSION, EXT_MP, EXT_SIG } from "../constants";
import { EXTENSIONS_HEADER_VALUE } from "../peer-client";
import { signRequest } from "../signature";
import { mintHumanApproval, type ApprovalAction } from "../trust-store";
import { startRig, type Rig } from "./harness";

const HUMAN: PeerInfo = { pid: 1, kind: "human" };

export interface TckLab { proxyPort: number; rig: Rig; close(): Promise<void> }

export async function startTckLab(o: { base: number; proxyPort: number }): Promise<TckLab> {
  const rig = await startRig(["tck", "sut"], o.base);
  // Real clock: the TCK talks in real time.
  const { tck, sut } = rig.nodes;
  const appr = (act: ApprovalAction, s: string) => mintHumanApproval(HUMAN, act, s, rig.clock.now())!;
  await tck.core.invite(appr("invite", sut.address), { address: sut.address, displayName: "SUT" });
  const incoming = sut.core.trust.byLogin(tck.login)!;
  await sut.core.accept(appr("accept", incoming.peerId), incoming.peerId, incoming.keyId!);
  const serve = rig.serve("tck", "sut");
  const authority = new URL(sut.address).host;
  let seq = 0;
  const proxy: Server = createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", async () => {
      rig.clock.t = Date.now();
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      let body = Buffer.concat(chunks);
      if (req.method === "POST" && url.pathname.endsWith("/message:send") && body.length) {
        try {
          const j = JSON.parse(body.toString("utf8")) as { message?: Record<string, unknown> };
          if (j.message && typeof j.message === "object") {
            j.message.extensions = [EXT_MP, EXT_SIG];
            j.message.metadata = { [EXT_MP]: { kind: "ask-person", senderTaskId: `tck_${++seq}`, ttlSeconds: 86400, returnContext: { hasReturnTo: false }, sentAt: Date.now() } };
          }
          body = Buffer.from(JSON.stringify(j), "utf8");
        } catch { /* forward as is: the recipient answers 400 */ }
      }
      const query = url.search || "?";
      const version = typeof req.headers["a2a-version"] === "string" ? req.headers["a2a-version"] : A2A_VERSION;
      const sig = await signRequest(tck.core.signer, { method: req.method ?? "GET", authority, path: url.pathname, query, body, a2aVersion: version,
        extensions: EXTENSIONS_HEADER_VALUE }, { now: Date.now(), nonce: randomBytes(16).toString("base64url") });
      const headers: Record<string, string | number> = { host: authority, accept: "application/a2a+json", ...sig, "content-length": body.length };
      if (req.method === "POST") headers["content-type"] = String(req.headers["content-type"] ?? "application/a2a+json");
      const up = request({ host: "127.0.0.1", port: serve.port, method: req.method, path: url.pathname + url.search, headers, agent: false }, (r) => {
        const rc: Buffer[] = [];
        r.on("data", (c: Buffer) => rc.push(c));
        r.on("end", () => {
          let out = Buffer.concat(rc);
          if (url.pathname === "/.well-known/agent-card.json" && r.statusCode === 200) {
            const card = JSON.parse(out.toString("utf8")) as { supportedInterfaces?: { url: string }[] };
            for (const i of card.supportedInterfaces ?? []) i.url = `http://127.0.0.1:${o.proxyPort}/a2a/v1`;
            out = Buffer.from(JSON.stringify(card), "utf8");
          }
          res.writeHead(r.statusCode ?? 502, { "content-type": String(r.headers["content-type"] ?? "application/json"), "content-length": out.length });
          res.end(out);
        });
      });
      up.on("error", () => { res.writeHead(502); res.end(); });
      up.end(body);
    });
  });
  await new Promise<void>((r) => proxy.listen(o.proxyPort, "127.0.0.1", () => r()));
  return { proxyPort: o.proxyPort, rig, close: async () => { proxy.closeAllConnections?.(); await new Promise<void>((r) => proxy.close(() => r())); await rig.close(); } };
}
