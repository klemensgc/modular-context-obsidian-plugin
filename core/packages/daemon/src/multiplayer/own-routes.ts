/** Multiplayer stage 1c ("Your Macs"): local routes of the controlling side, human only (an agent or an unidentified
 *  caller gets 403 before any of them runs). `own/send` mints the one-time `HumanApproval("own-send")` from the human
 *  request itself; nothing else can create an own-prompt. A masked prompt needs `confirm` (the second consent, checked
 *  here, not only in the client). Status, cancel and the live view use `outbox/*`. */
import type { LocalCtx, LocalHandler, LocalRoutes } from "./local-routes";
import { LocalRouteError } from "./local-routes";
import type { OwnControl } from "./own-control";
import { isObj, SchemaError } from "./schema";
import type { OutboundTask } from "./types";

/** `own` is read per request: the flow creates it in `start()`, which `wrap` awaits. */
export function installOwnRoutes(r: LocalRoutes, ownOf: () => OwnControl, wrap: (h: LocalHandler) => LocalHandler, view: (t: OutboundTask) => object): void {
  const reg = (m: "GET" | "POST", path: string, h: LocalHandler) => r.register(m, path, wrap(h), { guard: "human" });
  const ok = (body: object) => ({ status: 200, body: { ok: true, ...body } });
  reg("GET", "own", () => ok({ macs: ownOf().macs() }));
  reg("GET", "own/{id}/agents", async (c) => ok({ agents: await ownOf().agents(c.params[0]) }));
  reg("POST", "own/preview", (c) => ok({ preview: ownOf().preview(c.body) }));
  reg("POST", "own/send", async (c: LocalCtx) => {
    if (!isObj(c.body) || Object.keys(c.body).some((k) => k !== "previewToken" && k !== "confirm")) throw new SchemaError("body");
    const peerId = ownOf().peerOfToken(c.body.previewToken);
    const a = c.approve("own-send", peerId);
    if (!a) throw new LocalRouteError(403, "no-approval");
    return ok({ task: view(await ownOf().send(c.body.previewToken as string, a, c.body.confirm)) });
  });
  reg("POST", "own/{id}/revoke", async (c) => {
    if (Object.keys(c.body).length) throw new SchemaError("body");
    return ok({ revoked: await ownOf().revoke(c.params[0]) });
  });
}
