/** Test helper: supervisor frame lines for a sandbox service (`remote.hello` first, then `multiplayer.state`). */
import { randomBytes } from "node:crypto";

export function helloLine(): string {
  return JSON.stringify({ t: "remote.hello", v: 1, supKey: randomBytes(32).toString("base64url") }) + "\n";
}

export function multiplayerLine(n: number, enabled: boolean, selfAddress: string | null, displayName = "Tester"): string {
  return JSON.stringify({ t: "multiplayer.state", v: 1, n, enabled, selfAddress, displayName }) + "\n";
}
