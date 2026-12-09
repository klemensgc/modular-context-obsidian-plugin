/** Multiplayer: the supervisor frame `multiplayer.state` (app → service on stdin). It is the ONLY way to switch the
 *  feature on: the app owns the flag `experimental.multiplayer`; files planted in the service directory cannot. */
import { sanitizeDisplayName, sanitizeAddress, sanitizeLogin } from "./schema";

export interface MultiplayerStateFrame {
  t: "multiplayer.state";
  n: number;
  enabled: boolean;
  selfAddress: string | null;
  displayName: string;
  /** Tailscale login of this Mac (stage 2: from the local Tailscale API). Without it the role `own` is impossible. */
  selfLogin: string | null;
  /** Requests to this person's agent are announced and taken in the beta (optional key, absent = false): the app sends
   *  true only once it shows them. */
  agentRequests: boolean;
}

/** Parsed object of a frame line (after JSON.parse) → frame or null (bad shape). */
export function parseMultiplayerFrame(f: Record<string, unknown>, opts: { sandbox?: boolean } = {}): MultiplayerStateFrame | null {
  if (f.t !== "multiplayer.state" || f.v !== 1) return null;
  for (const k of Object.keys(f)) if (!["t", "v", "n", "enabled", "selfAddress", "displayName", "selfLogin", "agentRequests"].includes(k)) return null;
  if (typeof f.n !== "number" || !Number.isSafeInteger(f.n) || f.n < 0) return null;
  if (typeof f.enabled !== "boolean") return null;
  let selfAddress: string | null = null;
  if (f.selfAddress !== null && f.selfAddress !== undefined) {
    selfAddress = sanitizeAddress(f.selfAddress, opts);
    if (!selfAddress) return null;
  }
  const displayName = f.displayName === undefined ? "modularOS" : sanitizeDisplayName(f.displayName);
  if (!displayName) return null;
  let selfLogin: string | null = null;
  if (f.selfLogin !== null && f.selfLogin !== undefined) {
    selfLogin = sanitizeLogin(f.selfLogin);
    if (!selfLogin) return null;
  }
  if (f.agentRequests !== undefined && typeof f.agentRequests !== "boolean") return null;
  return { t: "multiplayer.state", n: f.n, enabled: f.enabled, selfAddress, displayName, selfLogin, agentRequests: f.agentRequests === true };
}

/** The installation key frame `{t:"multiplayer.key", v:1, jwk:{kty,crv,x,y,d}}` (app → service, once after
 *  `remote.hello`). Exactly these keys; the JWK itself is checked by `signerFromJwk`. Null = bad shape. */
export function parseMultiplayerKeyFrame(f: Record<string, unknown>): { jwk: Record<string, unknown> } | null {
  if (f.t !== "multiplayer.key" || f.v !== 1) return null;
  for (const k of Object.keys(f)) if (!["t", "v", "jwk"].includes(k)) return null;
  const j = f.jwk;
  if (!j || typeof j !== "object" || Array.isArray(j)) return null;
  return { jwk: j as Record<string, unknown> };
}
