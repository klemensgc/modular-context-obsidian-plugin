/** Polecenie `mo` (projekt.md §c, kontrakt.md §4 i §8): sekrety z modularOS Secrets dla agentów
 *  po jednorazowej zgodzie właściciela. Wartości żyją wyłącznie w pamięci tego procesu; `mo` nie
 *  pisze plików, nie loguje, nie ma zapasowej drogi (bez `.env`, bez `op`, bez pęku kluczy). */
import { basename } from "node:path";
import { Client, ServiceDown, servicePort, Reply } from "./client";
import { parseArgs, Parsed, UsageError } from "./args";
import { EXIT, HELP, M, VERSION, span } from "./messages";
import { envNameFor, parseRef, readEnvTemplate, RefError, refsInEnv } from "./refs";
import { b64u, newKeyPair, openSeal, SealError } from "./seal";
import { patternsFor } from "./mask";
import { runChild } from "./run";
import { runMcp } from "./mcp";

class Exit extends Error {
  constructor(readonly code: number, readonly text: string | null) { super(text ?? ""); }
}

interface Item { ref: string; name: string; field: string }
interface Obtained { items: Item[]; values: string[] }

const say = (line: string) => process.stderr.write(`${line}\n`);
const clean = (s: unknown, max = 200): string =>
  typeof s === "string" ? s.replace(/[\x00-\x1f\x7f]/g, " ").slice(0, max) : "";
const strings = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x) => typeof x === "string").map((x) => clean(x, 128)) : []);
const now = () => Math.floor(Date.now() / 1000);

function displayNames(refs: string[]): string[] {
  return refs.map((r) => { try { const p = parseRef(r); return p.name ?? r; } catch { return r; } });
}

/** Odpowiedź błędu usługi → kod wyjścia i zdanie z kontraktu §8. */
export function failure(reply: Reply, fallbackNames: string[]): Exit {
  const b = reply.body;
  const names = strings(b.names).length ? strings(b.names) : fallbackNames;
  const retry = typeof b.retryAfter === "number" && b.retryAfter > 0 ? Math.ceil(b.retryAfter) : 60;
  switch (b.error) {
    case "bad-request": return new Exit(EXIT.usage, M.badRequest(clean(b.what ?? b.detail) || "invalid request"));
    case "peer-unknown": return new Exit(EXIT.peerUnknown, M.peerUnknown());
    case "agent-caller": return new Exit(EXIT.denied, M.agentCaller());
    case "no-grant": return new Exit(EXIT.denied, M.noGrant(names));
    case "denied": return new Exit(EXIT.denied, M.denied(names));
    case "denied-cooldown": return new Exit(EXIT.denied, M.deniedCooldown(names, Math.max(1, Math.ceil(retry / 60))));
    case "not-available": return new Exit(EXIT.notAvailable, M.notAvailable(names));
    case "unknown-request": return new Exit(EXIT.usage, M.unknownRequest());
    case "reveal-never": return new Exit(EXIT.denied, M.revealNever(names));
    case "grant-gone": return new Exit(EXIT.denied, M.grantGone(names).replace(" Asking the owner again…", ""));
    case "rate-limited":
    case "too-many-pending": return new Exit(EXIT.waiting, M.rateLimited(retry));
    case "vault-unavailable": return new Exit(EXIT.unavailable, M.unavailable());
    case "vault-paused": return new Exit(EXIT.unavailable, M.paused());
    case "vault-busy": return new Exit(EXIT.unavailable, M.busy());
  }
  if (reply.status === 403) return new Exit(EXIT.peerUnknown, M.peerUnknown());
  if (reply.status >= 500 || reply.status === 0) return new Exit(EXIT.unavailable, M.unavailable());
  return new Exit(EXIT.usage, M.unexpected(reply.status));
}

/** Oczekująca prośba: długie odpytywanie do zgody, odmowy albo końca `--wait`.
 *  SIGINT / SIGTERM w trakcie: anulowanie własnej prośby i wyjście 128 + sygnał. */
async function waitFor(client: Client, id: string, names: string[], waitSeconds: number): Promise<number[]> {
  say(M.waiting(names));
  const deadline = Date.now() + waitSeconds * 1000;
  const abort = new AbortController();
  let caught: NodeJS.Signals | null = null;
  const onSignal = (sig: NodeJS.Signals) => { if (!caught) { caught = sig; abort.abort(); } };
  const sigs: NodeJS.Signals[] = ["SIGINT", "SIGTERM", "SIGHUP"];
  sigs.forEach((s) => process.on(s, onSignal));
  try {
    for (;;) {
      const remain = Math.ceil((deadline - Date.now()) / 1000);
      if (remain <= 0) throw new Exit(EXIT.waiting, M.stillWaiting());
      let reply: Reply;
      try {
        reply = await client.get("/api/secrets/request", { id, wait: Math.min(25, remain) }, abort.signal);
      } catch (error) {
        if (caught) break;
        throw error;
      }
      if (reply.status !== 200) throw failure(reply, names);
      const state = reply.body.state;
      if (state === "granted") {
        const grants = Array.isArray(reply.body.grants) ? reply.body.grants as Array<{ expiresAt?: unknown }> : [];
        return grants.map((g) => (typeof g.expiresAt === "number" ? g.expiresAt : 0)).filter((x) => x > 0);
      }
      if (state === "denied") throw new Exit(EXIT.denied, M.denied(names));
      if (state === "unverified") throw new Exit(EXIT.peerUnknown, M.unverified());
      if (state === "expired" || state === "cancelled") throw new Exit(EXIT.waiting, M.requestEnded(state));
      if (state !== "pending") throw new Exit(EXIT.usage, M.unexpected(reply.status));
    }
    // Przerwane sygnałem: anuluj własną prośbę (najwyżej 2 s), potem wyjdź jak po sygnale.
    const sig = caught as NodeJS.Signals | null;
    await Promise.race([
      client.post("/api/secrets/cancel", { id }).catch(() => undefined),
      new Promise((r) => setTimeout(r, 2000).unref()),
    ]);
    const num = sig === "SIGTERM" ? 15 : sig === "SIGHUP" ? 1 : 2;
    throw new Exit(128 + num, M.cancelled());
  } finally {
    sigs.forEach((s) => process.removeListener(s, onSignal));
  }
}

function sayAllowed(expiries: number[]): void {
  if (expiries.length) say(M.allowedFor(span(Math.min(...expiries) - now())));
}

/** Użycie z prośbą w razie braku dzierżawy; po zgodzie — ponowne użycie. 410 → jedno ponowne pytanie. */
async function obtain(client: Client, refs: string[], mode: "env" | "stdin" | "print", p: Parsed, cmd: string | null): Promise<Obtained> {
  const names = displayNames(refs);
  let askedAgain = false;
  for (let round = 0; round < 4; round++) {
    const kp = newKeyPair();
    const body: Record<string, unknown> = { refs, pub: b64u(kp.pub), mode, ask: true };
    if (cmd) body.cmd = cmd;
    if (p.reason) body.reason = p.reason;
    if (mode === "print") body.uses = 1;
    else if (p.uses !== null) body.uses = p.uses;
    const reply = await client.post("/api/secrets/use", body);
    if (reply.status === 200 && reply.body.ok === true) {
      const items = Array.isArray(reply.body.items) ? reply.body.items as Item[] : [];
      const useId = typeof reply.body.useId === "string" ? reply.body.useId : "";
      let values: string[];
      try {
        values = openSeal(kp, { epk: String(reply.body.epk), nonce: String(reply.body.nonce), box: String(reply.body.box) }, useId);
      } catch {
        throw new Exit(EXIT.unavailable, M.sealFailed());
      }
      if (values.length !== items.length || !items.every((i) => i && typeof i.name === "string" && typeof i.field === "string" && typeof i.ref === "string")) {
        throw new Exit(EXIT.unavailable, M.sealFailed());
      }
      return { items, values };
    }
    if (reply.status === 202 && reply.body.request && typeof reply.body.request === "object") {
      const req = reply.body.request as { id?: unknown; names?: unknown };
      if (typeof req.id !== "string") throw new Exit(EXIT.usage, M.unexpected(202));
      sayAllowed(await waitFor(client, req.id, strings(req.names).length ? strings(req.names) : names, p.wait));
      continue;
    }
    if (reply.body.error === "grant-gone" && !askedAgain) {
      askedAgain = true;
      say(M.grantGone(strings(reply.body.names).length ? strings(reply.body.names) : names));
      continue;
    }
    throw failure(reply, names);
  }
  throw new Exit(EXIT.unavailable, M.busy());
}

async function cmdRun(client: Client, p: Parsed): Promise<number> {
  // Zmienna → odwołanie. Kolejność nadpisywania: środowisko, plik szablonu, --env.
  const bound = new Map<string, string>();
  const plain: Record<string, string> = {};
  for (const r of refsInEnv(process.env)) bound.set(r.name, r.ref);
  for (const file of p.envFiles) {
    const t = readEnvTemplate(file);
    for (const [k, v] of Object.entries(t.plain)) { plain[k] = v; bound.delete(k); }
    for (const r of t.refs) bound.set(r.name, r.ref);
  }
  for (const e of p.env) bound.set(e.name, parseRef(e.ref).ref);
  const loose = p.names.map((n) => parseRef(n).ref);
  const stdinRef = p.stdin !== null ? parseRef(p.stdin).ref : null;
  const refs = [...new Set([...loose, ...bound.values(), ...(stdinRef ? [stdinRef] : [])])];
  if (refs.length === 0) throw new Exit(EXIT.usage, M.nothingToGet());
  if (refs.length > 8) throw new Exit(EXIT.usage, M.badRequest("at most 8 secrets at once"));
  if (p.noMask) say(M.noMaskWarning());

  const mode = p.noMask ? "print" : stdinRef && bound.size === 0 && loose.length === 0 ? "stdin" : "env";
  const got = await obtain(client, refs, mode, p, clean(basename(p.argv[0]), 64));
  const byRef = new Map<string, Array<{ item: Item; value: string }>>();
  got.items.forEach((item, i) => {
    const list = byRef.get(item.ref) ?? [];
    list.push({ item, value: got.values[i] });
    byRef.set(item.ref, list);
  });
  const one = (ref: string) => {
    const hit = byRef.get(ref) ?? [];
    if (hit.length !== 1) throw new Exit(EXIT.usage, M.envNeedsField(ref));
    return hit[0].value;
  };

  const env: NodeJS.ProcessEnv = { ...process.env, ...plain };
  for (const ref of loose) for (const { item, value } of byRef.get(ref) ?? []) env[envNameFor(item.name, item.field)] = value;
  for (const [name, ref] of bound) env[name] = one(ref);
  const stdinValue = stdinRef ? one(stdinRef) : null;
  const patterns = patternsFor(got.items.map((item, i) => ({ name: clean(item.name, 128), value: got.values[i] })));
  return runChild({ argv: p.argv, env, stdinValue, patterns, mask: !p.noMask });
}

async function cmdRead(client: Client, p: Parsed): Promise<number> {
  const ref = parseRef(p.names[0]).ref;
  if (!p.reveal) throw new Exit(EXIT.usage, M.readNeedsReveal(ref));
  const got = await obtain(client, [ref], "print", p, null);
  if (got.values.length !== 1) throw new Exit(EXIT.usage, M.envNeedsField(ref));
  say(M.revealWarning());
  process.stdout.write(p.noNewline ? got.values[0] : `${got.values[0]}\n`);
  return EXIT.ok;
}

async function cmdRequest(client: Client, p: Parsed): Promise<number> {
  const refs = [...new Set(p.names.map((n) => parseRef(n).ref))];
  const names = displayNames(refs);
  const body: Record<string, unknown> = { refs };
  if (p.reveal) body.reveal = true;
  if (p.uses !== null) body.uses = p.uses;
  if (p.reason) body.reason = p.reason;
  const reply = await client.post("/api/secrets/request", body);
  const expiries = (g: unknown) => (Array.isArray(g) ? g : []).map((x: { expiresAt?: unknown }) => (typeof x?.expiresAt === "number" ? x.expiresAt : 0)).filter((x) => x > 0);
  if (reply.status === 200 && reply.body.state === "granted") { sayAllowed(expiries(reply.body.grants)); return EXIT.ok; }
  if (reply.status === 202 && reply.body.request && typeof (reply.body.request as { id?: unknown }).id === "string") {
    const req = reply.body.request as { id: string; names?: unknown };
    sayAllowed(await waitFor(client, req.id, strings(req.names).length ? strings(req.names) : names, p.wait));
    return EXIT.ok;
  }
  throw failure(reply, names);
}

async function cmdInfo(client: Client, p: Parsed): Promise<number> {
  const path = p.command === "list" ? "/api/secrets/list" : p.command === "status" ? "/api/secrets/status" : "/api/secrets/whoami";
  const reply = await client.get(path);
  if (reply.status !== 200) throw failure(reply, []);
  const b = reply.body;
  if (p.json) { process.stdout.write(`${JSON.stringify(b, null, 2)}\n`); return EXIT.ok; }
  const lines: string[] = [];
  const left = (t: unknown) => (typeof t === "number" ? `ends in ${span(t - now())}` : "");
  if (p.command === "whoami") {
    const c = (b.caller ?? {}) as Record<string, unknown>;
    lines.push(`kind: ${clean(c.kind)}`, `agent: ${clean(c.agent) || "-"}`, `label: ${clean(c.label) || "-"}`, `pid: ${typeof c.subjectPid === "number" ? c.subjectPid : "-"}`);
  } else if (p.command === "list") {
    const items = Array.isArray(b.items) ? b.items as Array<Record<string, unknown>> : [];
    if (!items.length) lines.push("No secrets are available to agents yet.");
    for (const it of items) {
      const access = it.access && typeof it.access === "object" ? left((it.access as { expiresAt?: unknown }).expiresAt) : "ask first";
      const labels = strings(it.labels).map((l) => `@${l}`).join(" ");
      lines.push([clean(it.name, 128), clean(it.kind, 32), labels, access].filter(Boolean).join("  "));
    }
    if (b.truncated === true) lines.push("(list cut short)");
  } else {
    lines.push(`state: ${clean(b.state) || "-"}`);
    const grants = Array.isArray(b.grants) ? b.grants as Array<Record<string, unknown>> : [];
    const pending = Array.isArray(b.pending) ? b.pending as Array<Record<string, unknown>> : [];
    if (!grants.length && !pending.length) lines.push("No access right now.");
    for (const g of grants) lines.push(`allowed: ${strings(g.names).join(", ")}  ${clean(g.scope, 16)}${g.reveal === true ? "  print" : ""}  ${left(g.expiresAt)}${typeof g.usesLeft === "number" ? `  ${g.usesLeft} uses left` : ""}`);
    for (const r of pending) lines.push(`waiting: ${strings(r.names).join(", ")}  ${left(r.expiresAt).replace("ends", "request ends")}`);
  }
  process.stdout.write(`${lines.join("\n")}\n`);
  return EXIT.ok;
}

export async function main(argv: string[]): Promise<number> {
  // `mo mcp`: the Multiplayer tools for agents as a stdio MCP server (see mcp.ts); no secrets are involved.
  if (argv[0] === "mcp" && argv.length === 1) return runMcp(process.stdin, process.stdout, new Client(servicePort()), VERSION);
  let p: Parsed;
  try { p = parseArgs(argv); } catch (error) {
    if (error instanceof UsageError) { say(`mo: ${error.message}. See: mo help`); return EXIT.usage; }
    throw error;
  }
  if (p.command === "help") { process.stdout.write(HELP); return EXIT.ok; }
  if (p.command === "version") { process.stdout.write(`${VERSION}\n`); return EXIT.ok; }
  const client = new Client(servicePort());
  try {
    switch (p.command) {
      case "run": return await cmdRun(client, p);
      case "read": return await cmdRead(client, p);
      case "request": return await cmdRequest(client, p);
      default: return await cmdInfo(client, p);
    }
  } catch (error) {
    if (error instanceof Exit) { if (error.text) say(error.text); return error.code; }
    if (error instanceof RefError || error instanceof UsageError) { say(`mo: ${error.message}`); return EXIT.usage; }
    if (error instanceof ServiceDown) { say(M.unavailable()); return EXIT.unavailable; }
    if (error instanceof SealError) { say(M.sealFailed()); return EXIT.unavailable; }
    say("mo: internal error.");
    return EXIT.usage;
  }
}

if (require.main === module) {
  main(process.argv.slice(2)).then((code) => { process.exitCode = code; });
}
