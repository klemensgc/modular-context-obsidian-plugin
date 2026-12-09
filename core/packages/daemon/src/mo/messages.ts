/** Wszystkie zdania `mo` dla agenta i człowieka (kontrakt.md §8, projekt.md §c). Jedyne miejsce tekstów.
 *  Zdania niosą wyłącznie nazwy rekordów, nigdy wartości. */

export const EXIT = {
  ok: 0,
  denied: 121,
  waiting: 122,
  unavailable: 123,
  notAvailable: 124,
  usage: 125,
  peerUnknown: 126,
  commandNotFound: 127,
} as const;

export const VERSION = "mo 0.1.0 (modularOS Secrets, wire v1)";

const list = (names: string[]): string => (names.length ? names.join(", ") : "the secret");

export const M = {
  badRequest: (what: string) => `mo: bad request: ${what}`,
  unverified: () => "mo: modularOS could not verify who is asking, so the owner was not asked. Run the same command again from the agent's own shell.",
  peerUnknown: () => "mo: modularOS could not tell which agent is asking. Run mo from the agent's own shell.",
  agentCaller: () => "mo: only the owner can do this.",
  noGrant: (names: string[]) => `mo: no access to ${list(names)}. Run: mo request ${names.join(" ") || "NAME"}`,
  denied: (names: string[]) => `mo: the owner denied access to ${list(names)}. Do not retry. Ask in chat if you still need it.`,
  deniedCooldown: (names: string[], minutes: number) =>
    `mo: access to ${list(names)} was denied a moment ago. Do not retry for ${minutes} minutes.`,
  notAvailable: (names: string[]) => `mo: no secret named ${list(names)} is available to agents. See: mo list`,
  unknownRequest: () => "mo: that request no longer exists.",
  revealNever: (names: string[]) => `mo: ${list(names)} can never be printed. Use: mo run ${names[0] ?? "NAME"} -- command`,
  grantGone: (names: string[]) => `mo: access to ${list(names)} has ended. Asking the owner again…`,
  rateLimited: (seconds: number) => `mo: too many requests. Wait ${seconds} seconds.`,
  unavailable: () => "mo: modularOS Secrets is not running. Open modularOS.",
  paused: () => "mo: Secrets are paused while the screen is locked.",
  busy: () => "mo: modularOS did not answer. Try again.",
  stillWaiting: () => "mo: still waiting for the owner. The request stays open for 30 minutes. Run the same command again.",
  waiting: (names: string[]) => `mo: waiting for the owner to allow ${list(names)} in modularOS…`,
  allowedFor: (span: string) => `mo: allowed for ${span}.`,
  requestEnded: (state: string) => `mo: the request ${state}. Run the same command again to ask anew.`,
  cancelled: () => "mo: stopped. The request was cancelled.",
  sealFailed: () => "mo: could not open the sealed value.",
  unexpected: (status: number) => `mo: unexpected answer from modularOS (${status}).`,
  readNeedsReveal: (ref: string) =>
    `mo: read prints the value into this terminal and into the agent's context. To do it anyway: mo read ${ref} --reveal. Better: mo run NAME -- command`,
  revealWarning: () =>
    "mo: warning: the value is printed below. It is now in this agent's context, transcript and prompt history.",
  noMaskWarning: () =>
    "mo: warning: --no-mask is on. The command output is not filtered and may show the value to the agent.",
  commandNotFound: (cmd: string) => `mo: command not found: ${cmd}`,
  envNeedsField: (ref: string) => `mo: ${ref} has several fields. Name one, for example ${ref}/password`,
  envFileUnreadable: (file: string) => `mo: cannot read env file ${file}`,
  nothingToGet: () => "mo: name at least one secret, for example: mo run GITHUB_TOKEN -- gh pr list",
  missingCommand: () => "mo: give the command after --, for example: mo run GITHUB_TOKEN -- gh pr list",
  unknownCommand: (cmd: string) => `mo: unknown command ${cmd}. See: mo help`,
} as const;

export const HELP = `mo — give agents secrets from modularOS Secrets after the owner allows it once.

  mo run [NAME… | @label] [--env VAR=mo://NAME[/field]]… [--env-file FILE] [--stdin NAME[/field]]
         [--reason TEXT] [--uses N] [--wait SECONDS] [--no-mask] -- COMMAND [ARGS…]
  mo read mo://NAME[/field] --reveal [--reason TEXT] [-n]
  mo request NAME… [--reveal] [--uses N] [--reason TEXT] [--wait SECONDS]
  mo list [--json]      names you may ask for, never values
  mo status [--json]    your current access and when it ends
  mo whoami             how modularOS sees this shell
  mo help | mo --version

The value goes to the command in its environment (or on stdin with --stdin), never in its arguments.
Output of the command is filtered: the value shows as [secret:NAME].
References: NAME, mo://NAME, mo://NAME/field, @label, op://Vault/Item/field (when imported).

Exit codes: the command's own code, or 121 denied, 122 still waiting, 123 Secrets not running or locked,
124 no such secret, 125 usage error, 126 caller not recognised.
`;

/** "15 min", "1 h", "8 h" — czas do końca dzierżawy, do zdania „allowed for …”. */
export function span(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  if (s < 3600) return `${Math.max(1, Math.round(s / 60))} min`;
  return `${Math.round(s / 3600)} h`;
}
