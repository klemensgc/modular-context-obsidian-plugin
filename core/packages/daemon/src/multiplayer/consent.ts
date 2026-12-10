/** Multiplayer, recipient side: the approval card and the person's decisions (A8).
 *
 *  The person approves a request ONCE; the approval is bound to the content hash they saw (another hash → 409
 *  `content-changed`) and to the 24-hour decision window (later → 409 `expired`). ask-person: nothing runs, the person
 *  types the answer (with `alwaysOpenQuestions` the card opens straight in `answering`). ask-agent and
 *  review-attachment: the person picks the session; the executor hands it one prompt. With `reviewAnswers` the agent's
 *  answer waits for the person's `send`.
 *
 *  What the other person will read (an answer, a decline reason) is masked; a strong secret blocks it, and a masked
 *  answer is sent only after the person read the masked text again (`confirm`, 409 `reconfirm-required` with that text
 *  otherwise). It is sealed (sealed cores) and written before the other side can read it: a failed write answers 503
 *  `not-saved` and changes nothing. A decline without a reason is written the same way (nothing runs for a question,
 *  so holding it before the write gains nothing). A stop holds at once (the turn is interrupted) and the other side
 *  reads it only once it is on disk; until then the card carries `declineSaved:false`. */
import { createHash } from "node:crypto";
import { AGENT_RUN_MAX_MS, AGENT_START_WAIT_MS, ANSWER_MAX, ATTACHMENT_PREVIEW_MAX, CODEX_MINUTES, DECLINE_TEXT_MAX, ESC_CONFIRM_MS, OWN_TEXT_MAX, PLAN_NOTE,
  PLAN_NOTE_CODEX, STOP_UNCONFIRMED_TEXT } from "./constants";
import { projectName, projectReal, type CodexRunner } from "./codex-exec";
import type { MultiplayerCore } from "./core";
import type { Executor } from "./executor";
import type { GrantBook } from "./grants";
import type { FlowHost } from "./host";
import { maskForPeer } from "./mask";
import { confirmHashOf, OutboundError } from "./outbound";
import { canonicalHash } from "./request-handler";
import { agentRequestScope, computeScope, executorScope, superagentScope } from "./scope";
import type { SuperagentRunner } from "./superagent-exec";
import { isObj, safeText, SchemaError } from "./schema";
import { keyWords } from "./signer";
import { CODEX_MODES, INBOUND_TERMINAL, inboundWait, type CodexMode, type InboundTask, type LiveIn, type SessionPermissions } from "./types";
import type { FlowSession } from "./host";
import { sessionTitle } from "../core/dock-model";

/** A project offered for a new Codex task on one card: an id valid for that card only, its real path, its folder name,
 *  the path as the person reads it (home as `~`) and the name the card uses for it (`label`: the folder name, or, when
 *  two projects share it, the end of the shown path that tells them apart). */
interface CardProject { id: string; real: string; name: string; path: string; label: string }

/** What the person picks on the card, resolved by the service (never a path from the request or from the body). */
type Pick = { kind: "claude-session"; session: FlowSession } | { kind: "codex-task"; project: CardProject; mode: CodexMode };

const PROJECT_ID_RE = /^prj_[A-Za-z0-9_-]{22}$/;

/** A real path as the person reads it: the home folder as `~` (the full home path is never shown). */
export function shownPath(real: string, home: string): string {
  if (home !== "/" && real.startsWith(`${home}/`)) return `~${real.slice(home.length)}`;
  return real;
}

/** The name each project goes by on the card: its folder name when no other project has it, otherwise the shortest
 *  end of its shown path that no other project of that name ends with (`work/api`, `side/api`). */
export function projectLabels<T extends { name: string; path: string; label: string }>(ps: T[]): T[] {
  return ps.map((p) => {
    const same = ps.filter((x) => x !== p && x.name === p.name);
    if (same.length === 0) return { ...p, label: p.name };
    const parts = p.path.split("/");
    const tail = (path: string, k: number) => path.split("/").slice(-k).join("/");
    for (let k = 2; k < parts.length; k++) {
      const end = tail(p.path, k);
      if (same.every((x) => tail(x.path, k) !== end)) return { ...p, label: end };
    }
    return { ...p, label: p.path };
  });
}

/** When the request ended at the recipient: the answer's time, otherwise the last change of an ended request. */
const decidedAt = (t: InboundTask): number | null =>
  t.state === "answered" ? (t.answeredAt ?? t.updatedAt) : INBOUND_TERMINAL.has(t.state) ? t.updatedAt : null;

/** The live view line of the card: "<name> will watch your agent work on this, live." */
export const liveViewText = (name: string): string => `${name} will watch your agent work on this, live.`;

const HASH_RE = /^[A-Za-z0-9_-]{43}$/;
const SID_RE = /^[A-Za-z0-9_-]{8,128}$/;

export class Consent {
  constructor(private readonly core: MultiplayerCore, private readonly exec: Executor, private readonly grants: GrantBook,
    private readonly host: FlowHost, private readonly now: () => number, private readonly codex: CodexRunner | null = null) {}

  /** A ready draft of an answer exists for this request (set by the flow; none = never). */
  draftReady: (id: string) => boolean = () => false;

  /** Etap 2: the agent that answers other people (set by the flow; null = none on this host). */
  superagent: SuperagentRunner | null = null;

  private get(id: string): InboundTask {
    const t = this.core.store.getInbound(id);
    if (!t) throw new OutboundError(404, "unknown-task");
    return this.core.handler.expireIfDue(t);
  }

  /** A decision about a request of a pair that is gone is refused (its requests are closed with the pair). */
  private paired(t: InboundTask): void {
    if (!this.core.trust.byId(t.peerId)) throw new OutboundError(409, "not-paired");
  }

  private fromOf(t: InboundTask): { displayName: string; login: string; verified: true; keyWords: string | null } {
    const p = this.core.trust.byId(t.peerId);
    return { displayName: p?.displayName ?? t.owner, login: t.owner, verified: true, keyWords: p?.key ? keyWords(p.key) : null };
  }

  /** Live view is offered for requests that run an agent (stage 1b, when the node has a hub). */
  liveView(t: InboundTask): { offered: true; text: string } | null {
    // The beta has no live view between people: the card never offers it.
    if (t.kind === "ask-person" || !this.core.hub || this.core.beta) return null;
    return { offered: true, text: liveViewText(this.fromOf(t).displayName) };
  }

  /** What the person approves: the request content AND the live view line. The API field stays `contentHash`. */
  consentHash(t: InboundTask): string {
    return canonicalHash({ content: t.contentHash, liveView: this.liveView(t) });
  }

  summary(t: InboundTask): object {
    const from = this.fromOf(t);
    return { id: t.id, peerId: t.peerId, from: { displayName: from.displayName, login: from.login }, kind: t.kind, state: t.state,
      remainingMs: t.state === "received" || t.state === "answering" ? Math.max(0, t.decideBy - this.now()) : 0,
      quoteHead: maskForPeer(t.quote.slice(0, 160)).text, deliveredAt: t.deliveredAt, seenAt: t.seenAt, wait: inboundWait(t), ...this.unsavedMark(t),
      ...noteOf(t) };
  }

  /** A stop held in this process but not on disk: a restart brings the task back, so no screen may call it saved. */
  private unsavedMark(t: InboundTask): { declineSaved?: false } {
    return this.core.unsavedInbound(t.id) ? { declineSaved: false } : {};
  }

  list(): object[] {
    return this.core.store.listInbound().map((t) => this.core.handler.expireIfDue(t)).sort((a, b) => b.deliveredAt - a.deliveredAt).map((t) => this.summary(t));
  }

  card(id: string): object {
    const t = this.get(id);
    const from = this.fromOf(t);
    const att = t.attachment ? (() => {
      const m = maskForPeer(t.attachment.text.slice(0, ATTACHMENT_PREVIEW_MAX));
      return { name: t.attachment.filename, mediaType: t.attachment.mediaType, bytes: t.attachment.bytes, sha256: t.attachment.sha256, preview: m.text,
        previewTruncated: t.attachment.text.length > ATTACHMENT_PREVIEW_MAX, masked: m.hits };
    })() : null;
    const parent = t.parentLogin ? this.core.trust.byLogin(t.parentLogin) : null;
    const ex = t.executor ?? null;
    return {
      id: t.id, peerId: t.peerId, from, kind: t.kind,
      scope: this.core.beta && t.kind === "ask-agent" ? this.chosenScope(t) ?? agentRequestScope(from.displayName)
        : computeScope(t, { reviewAnswers: this.core.store.config().reviewAnswers, fromName: from.displayName, liveView: this.liveView(t)?.text ?? null }),
      liveView: this.liveView(t), live: t.live ?? "off",
      quote: maskForPeer(t.quote).text, attachment: att, plan: t.kind === "ask-person" ? null : ex?.kind === "codex-task" ? PLAN_NOTE_CODEX : PLAN_NOTE,
      // Who answers, as chosen (the names the card showed: a folder name, or the end of the shown path when two projects
      // share a name; never the home folder), and what a stop achieved: requested, confirmed, failed.
      executor: ex?.kind === "codex-task" ? { kind: ex.kind, project: ex.projectName, mode: ex.mode, session: null }
        : ex?.kind === "claude-session" ? { kind: ex.kind, project: null, mode: null, session: this.sessionName(t.agentSid) }
        : ex?.kind === "superagent" ? { kind: ex.kind, project: null, mode: null, session: null } : null,
      // Etap 2: the agent that answers (offer before the decision, its stage, proposal and question after it).
      superagent: this.superagentView(t),
      // Etap 2: "Start an agent" / "Start a new agent instead" (a busy session): the hash the start needs; null = none.
      startHash: t.state === "allowed" && ((t.executor?.kind === "superagent" && t.agentStage?.stage === "needs-person")
        || (t.executor?.kind === "claude-session" && !t.handedOffAt && !!t.execWait)) ? this.startHash(t) : null,
      stop: this.stopOf(t),
      remainingMs: t.state === "received" || t.state === "answering" ? Math.max(0, t.decideBy - this.now()) : 0,
      state: t.state, reason: t.reason, contentHash: this.consentHash(t), agentSid: t.agentSid,
      // Approved, not typed yet: the input guard of the session that holds it back, and since when.
      wait: inboundWait(t),
      chain: t.depth > 0 ? { depth: t.depth, parentFrom: parent?.displayName ?? t.parentLogin } : null,
      answer: t.answer ? { ...t.answer, viaAgent: t.answer.viaAgent === true } : null, seenAt: t.seenAt, deliveredAt: t.deliveredAt, answerReadAt: t.answerReadAt ?? null,
      // An answer the other side will never get: withheld after the pair's key was replaced, or read from disk without
      // its seal (the other side reads the task as declined or failed).
      withheld: t.withheld ?? (t.state === "answered" && t.answer && !this.core.answerShareable(t) ? "unsealed" : null),
      // What this person wrote when declining, and when the request ended here (the card reads the same after a restart).
      declineText: t.declineText, decidedAt: decidedAt(t), ...this.unsavedMark(t),
      // The sender's marker (`update` = a request to update modularOS); absent = none.
      ...noteOf(t),
    };
  }

  /** What a stop achieved: requested, confirmed, failed. A stop of this person asked before a restart and never
   *  finished reads failed (nothing here confirms it any more). */
  private stopOf(t: InboundTask): "requested" | "confirmed" | "failed" | null {
    if (t.interrupt === "confirmed") return "confirmed";
    if (t.interrupt === "unconfirmed") return "failed";
    if (t.interrupt !== "requested") return null;
    return t.state === "declined" && !this.stopping.has(t.id) ? "failed" : "requested";
  }

  /** The other side reads "Seen" only once it is on disk (PersistError otherwise: 503, nothing marked). */
  async seen(id: string): Promise<object> {
    const t = this.get(id);
    if (t.seenAt || INBOUND_TERMINAL.has(t.state)) return { ok: true, seenAt: t.seenAt };
    const u = await this.core.store.commitInbound(t.id, { seenAt: this.now() });
    void this.core.journal.append({ ev: "in.seen", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName } });
    return { ok: true, seenAt: u.seenAt };
  }

  private checkOpen(t: InboundTask, body: Record<string, unknown>): void {
    if (t.state === "expired") throw new OutboundError(409, "expired");
    if (t.state !== "received" && t.state !== "answering") throw new OutboundError(409, "state-changed");
    if (typeof body.contentHash !== "string" || !HASH_RE.test(body.contentHash)) throw new SchemaError("contentHash");
    if (body.contentHash !== this.consentHash(t)) throw new OutboundError(409, "content-changed");
  }

  /** The session's short title (`sessionTitle`): the card's executor line names it without the project in front. */
  private sessionName(sid: string | null): string | null {
    const s = sid ? this.host.sessions().find((x) => x.sid === sid) : undefined;
    return s ? sessionTitle(s.name, s.cwd).title : null;
  }

  /** Scope lines of the executor chosen at approval (null before a choice). */
  private chosenScope(t: InboundTask): string[] | null {
    const ex = t.executor;
    const fromName = this.fromOf(t).displayName;
    if (ex?.kind === "codex-task") return executorScope({ kind: "codex-task", project: ex.projectName, mode: ex.mode, minutes: CODEX_MINUTES }, fromName);
    if (ex?.kind === "claude-session") {
      const s = this.host.sessions().find((x) => x.sid === t.agentSid);
      // The lines as approved: an approval recorded without the permission state says nothing is known about it.
      return executorScope({ kind: "claude-session", session: s ? sessionTitle(s.name, s.cwd).title : "the session", project: s?.cwd ? projectName(s.cwd) : null,
        permissions: ex.permissions ?? "unknown" }, fromName);
    }
    return null;
  }

  /** Projects a new Codex task may run in for this card: the board's projects and the folders of open sessions, each
   *  an existing directory by its real path, never a forbidden place; the id is valid for this card only. */
  projectsFor(t: InboundTask): CardProject[] {
    const out: CardProject[] = [];
    const paths = [...(this.host.projects?.() ?? []).map((p) => p.cwd), ...this.host.sessions().map((s) => s.cwd).filter((c): c is string => !!c)];
    const where = { home: this.codex?.home ?? "/", dockDir: this.codex?.dockDir ?? this.core.store.dir };
    for (const p of paths) {
      const real = projectReal(p, where);
      if (!real || out.some((x) => x.real === real)) continue;
      const id = `prj_${createHash("sha256").update(`${t.id}\0${real}`).digest("base64url").slice(0, 22)}`;
      const name = projectName(real);
      out.push({ id, real, name, path: shownPath(real, where.home), label: name });
    }
    return projectLabels(out);
  }

  /** Scope lines and the hash the person approves for one choice: content, executor, project path, sandbox and the
   *  lines (plan included). Another project, sandbox or session gives another hash. */
  private pickView(t: InboundTask, p: Pick): { scope: string[]; contentHash: string } {
    const fromName = this.fromOf(t).displayName;
    const scope = p.kind === "codex-task"
      ? executorScope({ kind: "codex-task", project: p.project.label, mode: p.mode, minutes: CODEX_MINUTES }, fromName)
      : executorScope({ kind: "claude-session", session: sessionTitle(p.session.name, p.session.cwd).title, project: p.session.cwd ? projectName(p.session.cwd) : null,
        permissions: Consent.permissionsOf(p.session) }, fromName);
    const executor = p.kind === "codex-task" ? { kind: p.kind, project: p.project.real, mode: p.mode } : { kind: p.kind, sid: p.session.sid };
    return { scope, contentHash: canonicalHash({ content: t.contentHash, executor, scope }) };
  }

  /** What a session that may answer does about permission questions: it asks only when its mode is known. */
  private static permissionsOf(s: FlowSession): SessionPermissions {
    return s.permissionMode && s.permissionMode !== "bypassPermissions" ? "asks" : "unknown";
  }

  /** Why a session cannot answer (null = it can): a Codex session (only a new Codex task answers), or one that skips
   *  permission questions. */
  private static sessionBar(s: FlowSession): "codex-session" | "bypass-session" | null {
    if (s.agent === "codex") return "codex-session";
    if (s.permissionMode === "bypassPermissions") return "bypass-session";
    return null;
  }

  /** Who may answer, computed by code: Claude Code sessions (idle first; Codex sessions and sessions without permission
   *  questions shown as unavailable) and, when Codex is installed, a new Codex task in a known project. Each choice
   *  carries its scope lines and the hash its approval needs. Only an idle session known to ask is suggested: one whose
   *  permission mode is not known is offered with its warning line, never picked in advance. */
  async agents(id: string): Promise<object> {
    // In the beta the sessions of this Mac are listed only for an agent request while the app shows them
    // (`agentRequests`): never for a question to the person, never with agent requests off.
    if (this.core.beta && !this.core.agentRequests) throw new OutboundError(409, "not-in-beta");
    const t = this.get(id);
    if (this.core.beta && t.kind !== "ask-agent") throw new OutboundError(409, "not-in-beta");
    const beta = this.core.beta;
    const rows = this.host.sessions().map((s) => {
      const why = Consent.sessionBar(s);
      const legacy = s.agent === "claude";
      const supported = beta ? why === null : legacy;
      const named = sessionTitle(s.name, s.cwd);
      return { sid: s.sid, name: named.title, project: named.project,
        agent: s.agent, idle: s.idle, supported, why,
        permissions: s.permissionMode === "bypassPermissions" ? "skips" : s.permissionMode ? "asks" : "unknown",
        ...(beta && supported ? this.pickView(t, { kind: "claude-session", session: s }) : { scope: null, contentHash: null }) };
    }).sort((a, b) => Number(b.supported) - Number(a.supported) || Number(b.idle) - Number(a.idle));
    const installed = beta && this.codex ? !!(await this.host.codexBin?.()) : false;
    const projects = installed ? this.projectsFor(t).map((p) => ({ id: p.id, name: p.name, path: p.path, label: p.label,
      modes: CODEX_MODES.map((mode) => ({ mode, ...this.pickView(t, { kind: "codex-task", project: p, mode }) })) })) : [];
    return { ok: true, agents: rows, suggested: rows.find((r) => r.supported && r.idle && r.permissions === "asks")?.sid ?? null, codex: { installed, projects } };
  }

  // ── Etap 2: the agent that answers other people (Superagent) ──

  /** The request may go to the agent that answers: a question or an agent request of a person (never a prompt from
   *  another Mac of ours, never a request to update modularOS). */
  static superagentKind(t: InboundTask): boolean {
    return (t.kind === "ask-agent" || t.kind === "ask-person") && t.note !== "update" && t.depth === 0 && !t.attachment;
  }

  /** Etap 3: the shown labels of real project paths (the thread's session tag of the agent that answers). */
  projectNames(projects: string[]): string[] {
    return projectLabels(projects.map((real) => ({ name: projectName(real), path: shownPath(real, this.superagent?.home ?? "/"), label: "" }))).map((p) => p.label);
  }

  /** The ticked projects the agent may read now (real paths). */
  agentProjects(): string[] { return this.superagent ? this.superagent.readable() : []; }

  /** Why the agent cannot take a request now (null = it can): requests to agents are off here (`agentRequests`), no
   *  Claude Code, or no project ticked. */
  superagentBar(): "not-in-beta" | "no-claude" | "no-projects" | null {
    if (!this.superagent) return "no-claude";
    if (this.core.beta && !this.core.agentRequests) return "not-in-beta";
    if (this.superagent.lastAvailable === false) return "no-claude";
    if (!this.agentProjects().length) return "no-projects";
    return null;
  }

  /** The scope and the hash of approving the agent for this request with these projects. */
  private superagentPick(t: InboundTask, projects: string[]): { scope: string[]; contentHash: string } {
    const names = projectLabels(projects.map((real) => ({ name: projectName(real), path: shownPath(real, this.superagent?.home ?? "/"), label: "" }))).map((p) => p.label);
    const hold = this.core.trust.byId(t.peerId)?.holdAnswers === true;
    const scope = superagentScope({ projects: names, hold, minutes: Math.round(AGENT_RUN_MAX_MS / 60_000) }, this.fromOf(t).displayName);
    return { scope, contentHash: canonicalHash({ content: t.contentHash, executor: { kind: "superagent", projects }, scope }) };
  }

  /** What the card says about the agent that answers (null = not for this request). One shape before and after the
   *  decision: `available`/`why`/`scope`/`contentHash` offer it on an open card; `auto`/`stage`/`proposal`/`ownerAsk`
   *  say where it is once approved (null before). */
  private superagentView(t: InboundTask): object | null {
    if (!Consent.superagentKind(t)) return null;
    const ex = t.executor?.kind === "superagent" ? t.executor : null;
    const open = t.state === "received" || t.state === "answering";
    if (!open && !ex) return null;
    const bar = open ? this.superagentBar() : null;
    const projects = ex ? ex.projects : this.agentProjects();
    const names = projectLabels(projects.map((real) => ({ name: projectName(real), path: shownPath(real, this.superagent?.home ?? "/"), label: "" }))).map((p) => p.label);
    const pick = open && bar === null ? this.superagentPick(t, projects) : null;
    const p = t.proposal ?? null;
    return { available: open ? bar === null : true, why: bar, projects: names, scope: pick?.scope ?? null, contentHash: pick?.contentHash ?? null,
      alwaysAllow: this.core.trust.byId(t.peerId)?.alwaysOpenQuestions === true,
      auto: ex ? ex.auto : null, stage: t.agentStage?.stage ?? null, since: t.agentStage?.since ?? null,
      proposal: p ? { summary: p.summary, project: p.project, at: p.at, contentHash: this.startHash(t) } : null,
      ownerAsk: t.ownerAsk ? { text: t.ownerAsk.text, askedAt: t.ownerAsk.askedAt, replied: t.ownerAsk.reply !== undefined } : null,
      tries: t.agent?.tries ?? 0 };
  }

  /** The hash "Start an agent" needs: the request and the project the new agent starts in. */
  startHash(t: InboundTask): string | null {
    const cwd = this.startCwd(t);
    return cwd ? canonicalHash({ content: t.contentHash, start: cwd }) : null;
  }

  /** Where a new agent for this request starts: the project of the agent's proposal, else the first approved one; for a
   *  request waiting on a busy session, that session's folder. Only a project that still is one (`projectReal`). */
  private startCwd(t: InboundTask): string | null {
    const where = { home: this.codex?.home ?? this.superagent?.home ?? "/", dockDir: this.codex?.dockDir ?? this.superagent?.dockDir ?? this.core.store.dir };
    if (t.executor?.kind === "superagent") {
      const list = t.executor.projects;
      const named = t.proposal?.project ? list.find((x) => projectName(x) === t.proposal!.project) : undefined;
      for (const c of [named, ...list]) { if (c && projectReal(c, where) === c) return c; }
      return null;
    }
    if (t.executor?.kind === "claude-session" && t.agentSid) {
      const s = this.host.sessions().find((x) => x.sid === t.agentSid);
      return s?.cwd ? projectReal(s.cwd, where) : null;
    }
    return null;
  }

  /** Checks of an approval for the agent that answers (nothing is written; `allow` repeats them right before writing). */
  checkSuperagent(id: string, body: Record<string, unknown>): { t: InboundTask; projects: string[] } {
    if (!this.accepting()) throw new OutboundError(409, "not-accepting");
    if (Object.keys(body).some((k) => k !== "contentHash" && k !== "executor" && k !== "always")) throw new SchemaError("body");
    if (body.always !== undefined && body.always !== true) throw new SchemaError("always");
    if (typeof body.contentHash !== "string" || !HASH_RE.test(body.contentHash)) throw new SchemaError("contentHash");
    const ex = body.executor;
    if (!isObj(ex) || ex.kind !== "superagent" || Object.keys(ex).some((k) => k !== "kind")) throw new SchemaError("executor");
    const t = this.get(id);
    this.paired(t);
    if (!Consent.superagentKind(t)) throw new OutboundError(409, "not-for-agent");
    if (t.state === "expired") throw new OutboundError(409, "expired");
    if (t.state !== "received" && t.state !== "answering") throw new OutboundError(409, "state-changed");
    const bar = this.superagentBar();
    if (bar) throw new OutboundError(409, bar);
    const projects = this.agentProjects();
    if (body.contentHash !== this.superagentPick(t, projects).contentHash) throw new OutboundError(409, "content-changed");
    return { t, projects };
  }

  /** Approves the agent for one request (`auto`: by "Always allow", without a card). On disk before it counts; the
   *  runner starts it when a slot is free. */
  async allowSuperagent(t: InboundTask, projects: string[], auto: boolean): Promise<InboundTask> {
    const u = await this.core.store.commitInbound(t.id, { state: "allowed", allowedAt: this.now(), live: "off",
      executor: { kind: "superagent", auto, projects }, agentStage: { stage: "queued", since: this.now() } }, { expectState: t.state });
    void this.core.journal.append({ ev: "in.allowed", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      exec: { executor: "superagent", outcome: auto ? "always" : "once", code: null }, counts: { projects: projects.length } });
    if (!this.accepting()) {
      await this.stop(u.id).catch(() => undefined);
      throw new OutboundError(409, "not-accepting");
    }
    this.superagent?.enqueue();
    return u;
  }

  /** "Always allow": a request of a pair with the flag goes to the agent at once when the agent can take it; otherwise
   *  it stays a card. Never a request to update modularOS, never with requests off. */
  async autoAllow(t: InboundTask): Promise<boolean> {
    if (t.state !== "received" || !Consent.superagentKind(t) || !this.accepting() || !this.superagent) return false;
    const p = this.core.trust.byId(t.peerId);
    if (!p || p.alwaysOpenQuestions !== true || !this.core.inboundPermitted(t)) return false;
    if (this.core.beta && !this.core.agentRequests) return false;
    if (!(await this.superagent.available())) return false;
    const projects = this.agentProjects();
    if (!projects.length) return false;
    const cur = this.core.store.getInbound(t.id);
    if (!cur || cur.state !== "received") return false;
    try { await this.allowSuperagent(cur, projects, true); return true; } catch { return false; }
  }

  /** "Start an agent" (the agent proposed work that needs changes, or "Start a new agent instead" of a busy session):
   *  a new Claude Code session starts in the project, and the request goes to it as one prompt, the way a chosen
   *  session gets it. Only from the app process; the body carries the hash of the card the person saw. */
  async startAgent(id: string, body: Record<string, unknown>): Promise<object> {
    if (!this.accepting()) throw new OutboundError(409, "not-accepting");
    if (Object.keys(body).some((k) => k !== "contentHash")) throw new SchemaError("body");
    if (typeof body.contentHash !== "string" || !HASH_RE.test(body.contentHash)) throw new SchemaError("contentHash");
    const t = this.get(id);
    this.paired(t);
    if (t.state !== "allowed") throw new OutboundError(409, "state-changed");
    const proposal = t.executor?.kind === "superagent" && t.agentStage?.stage === "needs-person";
    const busy = t.executor?.kind === "claude-session" && !t.handedOffAt && !!t.execWait;
    if (!proposal && !busy) throw new OutboundError(409, "state-changed");
    const cwd = this.startCwd(t);
    if (!cwd) throw new OutboundError(409, "bad-project");
    if (body.contentHash !== canonicalHash({ content: t.contentHash, start: cwd })) throw new OutboundError(409, "content-changed");
    if (!this.host.spawn) throw new OutboundError(409, "no-spawn");
    let sid: string | null;
    try { sid = await this.host.spawn(cwd); } catch { sid = null; }
    if (!sid) throw new OutboundError(409, "spawn-failed");
    const s = await this.waitSession(sid);
    if (!s) throw new OutboundError(409, "spawn-failed");
    const cur = this.get(id);
    if (cur.state !== "allowed" || (cur.handedOffAt && busy)) throw new OutboundError(409, "state-changed");
    const u = await this.core.store.commitInbound(id, { agentSid: sid, executor: { kind: "claude-session", permissions: Consent.permissionsOf(s) },
      agentStage: null, execWait: null }, { expectState: "allowed" });
    void this.core.journal.append({ ev: "in.agent.started", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      exec: { executor: "claude-session", project: projectName(cwd), outcome: proposal ? "from-proposal" : "instead-of-busy", code: null } });
    // A request that waited on a busy session goes on in the same hand-off (it reads the session again before each try).
    this.exec.start(u.id);
    return { ok: true, state: u.state, session: this.sessionName(sid) };
  }

  /** The new session shows on the board (up to AGENT_START_WAIT_MS). */
  startWaitMs = AGENT_START_WAIT_MS;
  private async waitSession(sid: string): Promise<FlowSession | null> {
    const end = Date.now() + this.startWaitMs;
    for (;;) {
      const s = this.host.sessions().find((x) => x.sid === sid);
      if (s) return s;
      if (Date.now() >= end) return null;
      await new Promise<void>((r) => { const x = setTimeout(r, 250); x.unref?.(); });
    }
  }

  /** The person here answers the agent's question; the agent runs once more with the reply. */
  async ownerReply(id: string, body: Record<string, unknown>): Promise<object> {
    if (Object.keys(body).some((k) => k !== "text")) throw new SchemaError("body");
    const text = safeText(body.text, OWN_TEXT_MAX, "text");
    const t = this.get(id);
    this.paired(t);
    if (!this.superagent || t.state !== "allowed" || t.agentStage?.stage !== "asks-owner") throw new OutboundError(409, "state-changed");
    const u = await this.superagent.ownerReply(id, text).catch((e) => { if (e instanceof Error && e.message === "state-changed") throw new OutboundError(409, "state-changed"); throw e; });
    void this.core.journal.append({ ev: "in.agent.owner-reply", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName } });
    return { ok: true, state: u.state };
  }

  /** Answers of the agent to one pair in the last 24 hours that left without a click ("Always allow"). */
  agentAnswersDay(peerId?: string): number {
    const since = this.now() - 24 * 60 * 60 * 1000;
    return this.core.store.listInbound().filter((t) => (!peerId || t.peerId === peerId) && t.executor?.kind === "superagent" && t.executor.auto
      && t.state === "answered" && typeof t.answeredAt === "number" && t.answeredAt > since).length;
  }

  /** "Always allow" off (or the pair lowered): every automatic run of that pair, running or waiting, stops. */
  async stopAuto(peerId: string): Promise<number> {
    const ids = this.core.store.listInbound().filter((t) => t.peerId === peerId && t.state === "allowed" && t.executor?.kind === "superagent" && t.executor.auto)
      .map((t) => t.id);
    await Promise.all(ids.map((id) => this.stop(id).catch(() => undefined)));
    return ids.length;
  }

  /** The board's rows of the agent that answers (no text: the person's name, the stage and since when). */
  runs(): { taskId: string; name: string; state: string; since: number; peerId: string }[] {
    return this.core.store.listInbound().filter((t) => t.state === "allowed" && t.executor?.kind === "superagent" && t.agentStage)
      .sort((a, b) => (a.allowedAt ?? 0) - (b.allowedAt ?? 0))
      // Etap 3: `peerId` so a click on the board row opens that person's conversation.
      .map((t) => ({ taskId: t.id, name: this.fromOf(t).displayName, state: t.agentStage!.stage, since: t.agentStage!.since, peerId: t.peerId }));
  }

  /** Checks run at once (a refusal throws before anything is written); the approval counts, and the agent gets the
   *  request, only once it is on disk (PersistError otherwise: 503, the card stays as it was). In the beta an agent
   *  request names its executor (`{kind:"claude-session", sid}` or `{kind:"codex-task", project, mode?}`, the project
   *  by its id on this card); the older body (`agent`, `liveView`) is the whole protocol only. */
  allow(id: string, body: Record<string, unknown>): Promise<object> {
    // Requests from people no longer accepted here (or Multiplayer off): nothing more starts for them.
    if (!this.accepting()) throw new OutboundError(409, "not-accepting");
    if (this.core.beta || (isObj(body.executor) && body.executor.kind === "superagent")) return this.allowPick(id, body);
    if (Object.keys(body).some((k) => k !== "contentHash" && k !== "agent" && k !== "liveView")) throw new SchemaError("body");
    if (body.liveView !== undefined && body.liveView !== false) throw new SchemaError("liveView");
    const t = this.get(id);
    this.paired(t);
    if (t.kind === "ask-person") throw new OutboundError(409, "answer-instead");
    this.checkOpen(t, body);
    if (typeof body.agent !== "string" || !SID_RE.test(body.agent)) throw new SchemaError("agent");
    const sid = body.agent;
    const s = this.host.sessions().find((x) => x.sid === sid);
    if (!s) throw new OutboundError(404, "unknown-session");
    const live: LiveIn = this.liveView(t) && body.liveView !== false ? "ready" : "off";
    return this.core.store.commitInbound(t.id, { state: "allowed", allowedAt: this.now(), agentSid: sid, live }, { expectState: "received" }).then((u) => {
      void this.core.journal.append({ ev: "in.allowed", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
        content: { reason: live === "ready" ? "live view on" : "live view off" } });
      this.exec.start(u.id);
      return { ok: true, state: u.state, codex: s.agent === "codex" };
    });
  }

  /** Codex approvals being written, by task: the pair they belong to (the valve counts them). */
  private readonly approving = new Map<string, string>();

  private async allowPick(id: string, body: Record<string, unknown>): Promise<object> {
    // Etap 2: the agent that answers (a question or an agent request).
    if (isObj(body.executor) && body.executor.kind === "superagent") {
      const { t, projects } = this.checkSuperagent(id, body);
      const u = await this.allowSuperagent(t, projects, false);
      return { ok: true, state: u.state, codex: false };
    }
    if (!this.core.agentRequests) throw new OutboundError(409, "not-in-beta");
    if (Object.keys(body).some((k) => k !== "contentHash" && k !== "executor")) throw new SchemaError("body");
    if (typeof body.contentHash !== "string" || !HASH_RE.test(body.contentHash)) throw new SchemaError("contentHash");
    const ex = body.executor;
    if (!isObj(ex) || (ex.kind !== "claude-session" && ex.kind !== "codex-task")) throw new SchemaError("executor");
    if (ex.kind === "claude-session" && (Object.keys(ex).some((k) => k !== "kind" && k !== "sid") || typeof ex.sid !== "string" || !SID_RE.test(ex.sid))) throw new SchemaError("executor.sid");
    if (ex.kind === "codex-task") {
      if (Object.keys(ex).some((k) => k !== "kind" && k !== "project" && k !== "mode")) throw new SchemaError("executor");
      if (typeof ex.project !== "string" || ex.project.length > 512) throw new SchemaError("executor.project");
      if (ex.mode !== undefined && !CODEX_MODES.includes(ex.mode as CodexMode)) throw new SchemaError("executor.mode");
    }
    const t = this.get(id);
    this.paired(t);
    if (t.kind === "ask-person") throw new OutboundError(409, "answer-instead");
    if (t.state === "expired") throw new OutboundError(409, "expired");
    if (t.state !== "received") throw new OutboundError(409, "state-changed");
    let pick: Pick;
    if (ex.kind === "claude-session") {
      const s = this.host.sessions().find((x) => x.sid === ex.sid);
      if (!s) throw new OutboundError(404, "unknown-session");
      const bar = Consent.sessionBar(s);
      if (bar) throw new OutboundError(409, bar);
      pick = { kind: "claude-session", session: s };
    } else {
      // Only an id of this card's list: a path, an id of another card or of a project gone since is refused.
      const project = PROJECT_ID_RE.test(ex.project as string) ? this.projectsFor(t).find((p) => p.id === ex.project) : undefined;
      if (!project) throw new OutboundError(409, "bad-project");
      if (!this.codex || !(await this.host.codexBin?.())) throw new OutboundError(409, "no-codex");
      pick = { kind: "codex-task", project, mode: (ex.mode as CodexMode | undefined) ?? "read-only" };
    }
    if (body.contentHash !== this.pickView(t, pick).contentHash) throw new OutboundError(409, "content-changed");
    if (pick.kind === "codex-task" && this.codex) {
      // A valve for memory and processes (not a usage limit): the card stays open for another try. Approvals still
      // being written count too: a task reads as allowed only once its approval is on disk.
      const load = this.codex.load(t.peerId);
      const writing = [...this.approving].filter(([id]) => id !== t.id).map(([, peer]) => peer);
      const pair = load.pair + writing.filter((p) => p === t.peerId).length, mac = load.mac + writing.length;
      if (pair >= this.codex.limits.perPair || mac >= this.codex.limits.perMac) throw new OutboundError(409, "busy");
    }
    const patch: Partial<InboundTask> = pick.kind === "codex-task"
      ? { state: "allowed", allowedAt: this.now(), live: "off", executor: { kind: "codex-task", project: pick.project.real, projectName: pick.project.label, mode: pick.mode } }
      : { state: "allowed", allowedAt: this.now(), live: "off", agentSid: pick.session.sid,
        executor: { kind: "claude-session", permissions: Consent.permissionsOf(pick.session) } };
    const counted = pick.kind === "codex-task" && !this.approving.has(t.id);
    if (counted) this.approving.set(t.id, t.peerId);
    let u: InboundTask;
    try { u = await this.core.store.commitInbound(t.id, patch, { expectState: "received" }); } finally { if (counted) this.approving.delete(t.id); }
    void this.core.journal.append({ ev: "in.allowed", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      exec: pick.kind === "codex-task" ? { executor: "codex-task", mode: pick.mode, project: pick.project.name } : { executor: "claude-session", project: pick.session.cwd ? projectName(pick.session.cwd) : null } });
    if (!this.accepting()) {
      // Lowered while the approval was being written: the lowering stopped what ran then, not this task, so it is
      // stopped here before anything starts (nothing ran, so the stop is confirmed).
      await this.stop(u.id).catch(() => undefined);
      throw new OutboundError(409, "not-accepting");
    }
    if (pick.kind === "codex-task") this.codex!.start(u.id);
    else this.exec.start(u.id);
    return { ok: true, state: u.state, codex: false };
  }

  /** The reason a decline carries, checked (empty = none). A secret of any kind blocks it: it is one short line. */
  static declineReason(body: Record<string, unknown>): string {
    if (Object.keys(body).some((k) => k !== "reason")) throw new SchemaError("body");
    const reason = body.reason === undefined || body.reason === "" ? "" : safeText(body.reason, DECLINE_TEXT_MAX, "reason", { singleLine: true });
    if (reason && maskForPeer(reason).hits > 0) throw new OutboundError(409, "secret-in-reason");
    return reason;
  }

  async decline(id: string, body: Record<string, unknown>): Promise<object> {
    const reason = Consent.declineReason(body);
    const t = this.get(id);
    this.paired(t);
    if (t.state === "expired") throw new OutboundError(409, "expired");
    if (t.state !== "received" && t.state !== "answering" && t.state !== "answer-ready") throw new OutboundError(409, "state-changed");
    // With or without a reason, the other side reads the decline only once it is on disk (PersistError otherwise: 503,
    // the card stays open and a retry declines again).
    const seal = reason ? await this.core.sealText(t.id, t.peerId, "decline", reason) : null;
    const u = await this.core.store.commitInbound(t.id, { state: "declined", reason: "declined", declineText: reason || null, ...(seal ? { declineSeal: seal } : {}) },
      { expectState: t.state });
    this.grants.revokeTask(t.id);
    void this.core.journal.append({ ev: "in.declined", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      content: { reason } });
    return { ok: true, state: u.state };
  }

  async answer(id: string, body: Record<string, unknown>): Promise<object> {
    if (Object.keys(body).some((k) => k !== "contentHash" && k !== "text" && k !== "confirm")) throw new SchemaError("body");
    const t = this.get(id);
    this.paired(t);
    // An agent request is answered by a text of the person only after a draft of it is ready (`draft.ts`): the person
    // read the draft and sends this text; the agents of this Mac are not asked to answer.
    if (t.kind !== "ask-person" && !(t.kind === "ask-agent" && this.draftReady(t.id))) throw new OutboundError(409, "not-a-question");
    this.checkOpen(t, body);
    const text = safeText(body.text, ANSWER_MAX, "text");
    const m = maskForPeer(text);
    if (m.strong > 0) throw new OutboundError(409, "strong-secret");
    if (m.hits > 0 && body.confirm !== confirmHashOf(m.text)) {
      throw new OutboundError(409, "reconfirm-required", { masked: { text: m.text, hits: m.hits }, confirm: confirmHashOf(m.text) });
    }
    // Sent while a ready draft of the agent of this Mac existed: the answer carries the mark (the other side shows it).
    const viaAgent = this.draftReady(t.id);
    const seal = await this.core.sealText(t.id, t.peerId, "answer", m.text);
    const u = await this.core.store.commitInbound(t.id, { state: "answered", answer: { text: m.text, truncated: false, masked: m.hits, ...(viaAgent ? { viaAgent: true } : {}) },
      answeredAt: this.now(), ...(seal ? { answerSeal: seal } : {}) }, { expectState: t.state });
    void this.core.journal.append({ ev: "in.answer", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      content: { answer: m.text } });
    return { ok: true, state: u.state, masked: m.hits };
  }

  /** reviewAnswers: the person sends the agent's answer (optionally shortened); the other side reads it only once it is
   *  on disk (PersistError otherwise). */
  async send(id: string, body: Record<string, unknown>): Promise<object> {
    if (Object.keys(body).some((k) => k !== "text")) throw new SchemaError("body");
    const t = this.get(id);
    this.paired(t);
    if (t.state !== "answer-ready" || !t.answer) throw new OutboundError(409, "state-changed");
    let answer = t.answer;
    if (body.text !== undefined) {
      const m = maskForPeer(safeText(body.text, ANSWER_MAX, "text"));
      answer = { text: m.text, truncated: false, masked: m.hits };
    }
    const seal = await this.core.sealText(t.id, t.peerId, "answer", answer.text);
    const u = await this.core.store.commitInbound(t.id, { state: "answered", answer, answeredAt: this.now(), ...(seal ? { answerSeal: seal } : {}) },
      { expectState: "answer-ready" });
    void this.core.journal.append({ ev: "in.answer", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      content: { answer: answer.text } });
    return { ok: true, state: u.state };
  }

  /** "Stop sharing": the sender stops seeing the work at once (no way back for this task); the work and the answer go on.
   *  Reported only once on disk (503 `not-saved` otherwise, the stop holds; a retry only saves). */
  async stopSharing(id: string): Promise<object> {
    const t = this.get(id);
    if (INBOUND_TERMINAL.has(t.state)) throw new OutboundError(409, "finished");
    const live = t.live ?? "off";
    if (live === "stopped") { await this.core.store.persistInbox(); return { ok: true, live }; }
    if (live === "off") throw new OutboundError(409, "not-sharing");
    this.core.hub?.stopSharing(t.id);
    const u = this.core.store.updateInbound(t.id, { live: "stopped" });
    void this.core.journal.append({ ev: "in.live.stop-sharing", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName } });
    await this.core.store.persistInbox();
    return { ok: true, live: u.live };
  }

  /** Requests from people are accepted here now: Multiplayer on and `acceptRequests` on. */
  private accepting(): boolean { return this.core.enabled && this.core.store.config().acceptRequests === true; }

  /** Lowering (`acceptRequests:false`, or Multiplayer switched off): every request of another person that an agent of
   *  this Mac works on, or is about to, is stopped the way the person's own stop does it (the other side reads
   *  "Stopped by <name>" only once the end is confirmed, "Stop not confirmed" otherwise). Prompts from another Mac of
   *  ours (`own-prompt`) follow `ownControl`, not this. Resolves once every stop has an outcome. */
  async stopPeopleWork(): Promise<number> {
    const ids = this.core.store.listInbound().filter((t) => t.kind !== "own-prompt" && (t.state === "allowed" || t.state === "working")).map((t) => t.id);
    await Promise.all(ids.map((id) => this.stop(id).catch(() => undefined)));
    return ids.length;
  }

  /** Stops in flight, by task: a second click gets the same outcome. */
  private readonly stopping = new Map<string, Promise<object>>();

  /** "Stop", from approval on: the request ends at once (nothing it produces is taken), and what runs is asked to end:
   *  Esc to the session's turn (only when its prompt may have reached it), or the whole process tree of a Codex task
   *  (one still starting is waited for). The line the other side reads is "Stopped by <name>" only once that end is
   *  confirmed; until then, and when it is not, it reads "Stop not confirmed" (reason `stop-unconfirmed`, the card's
   *  stop `failed`). The stop holds at once and is reported only once on disk (503 `not-saved` otherwise; a retry
   *  only saves). Until then the other side keeps reading the task as it is on disk (`core.unsavedInbound`), and the
   *  card carries `declineSaved:false`; any later write of inbox.json that carries the stop ends that, as the retry
   *  does. The answer says whether the prompt may have reached the agent (`reached`). This covers a prompt from
   *  another Mac of ours (`own-prompt`) as well, also one accepted and not typed in yet. */
  stop(id: string): Promise<object> {
    const inFlight = this.stopping.get(id);
    if (inFlight) return inFlight;
    const p = this.stopNow(id).finally(() => this.stopping.delete(id));
    this.stopping.set(id, p);
    return p;
  }

  private async stopNow(id: string): Promise<object> {
    const t = this.get(id);
    if (t.state === "declined" && (t.reason === "stopped" || t.reason === "stop-unconfirmed") && this.core.heldInbound.has(t.id)) {
      await this.core.store.persistInbox();
      this.core.heldInbound.delete(t.id);
      return { ok: true, state: t.state, interrupted: null };
    }
    if (t.state !== "working" && t.state !== "allowed") throw new OutboundError(409, "state-changed");
    const codex = t.executor?.kind === "codex-task" && this.codex !== null;
    const agent = t.executor?.kind === "superagent";
    const pending = STOP_UNCONFIRMED_TEXT;
    const pendingSeal = await this.core.sealText(t.id, t.peerId, "decline", pending);
    // Read again after the await: the copy held is the one on disk now.
    const before = this.get(id);
    if (before.state !== "working" && before.state !== "allowed") throw new OutboundError(409, "state-changed");
    this.core.holdInbound(before);
    let u = this.core.store.updateInbound(t.id, { state: "declined", reason: "stop-unconfirmed", declineText: pending,
      ...(pendingSeal ? { declineSeal: pendingSeal } : {}), interrupt: "requested" }, { expectState: before.state });
    this.grants.revokeTask(t.id);
    let interrupted = false;
    // A Codex task is stopped when none of its processes is left; a session gets Esc (its turn ends, it stays open)
    // when its prompt may have reached it, and nothing at all when it never did: an accepted prompt not typed in yet
    // is then never typed in (the hand-off reads the state before every try, and a restart fails what is allowed).
    let reached = !!before.handedOffAt;
    // The agent that answers only reads: its run ends with its process group (nothing it read has left).
    if (agent) { reached = before.agentStage?.stage === "working"; interrupted = this.superagent ? await this.superagent.stop(t.id) : true; }
    else if (codex) interrupted = await this.codex!.stop(t.id);
    else {
      reached = await this.exec.handedOff(t.id);
      if (!reached) interrupted = true;
      else if (t.agentSid && this.host.interrupt) interrupted = await this.escStopped(t.agentSid);
    }
    const text = interrupted ? `Stopped by ${this.core.displayName}`.slice(0, DECLINE_TEXT_MAX) : pending;
    const seal = interrupted ? await this.core.sealText(t.id, t.peerId, "decline", text) : null;
    u = this.core.store.updateInbound(t.id, interrupted
      ? { reason: "stopped", declineText: text, ...(seal ? { declineSeal: seal } : {}), interrupt: "confirmed" }
      : { interrupt: "unconfirmed" }, { expectState: "declined" });
    void this.core.journal.append({ ev: "in.stopped", side: "in", taskId: t.id, kind: t.kind, peer: { login: t.owner, displayName: this.fromOf(t).displayName },
      content: { reason: text } });
    await this.core.store.persistInbox();
    this.core.heldInbound.delete(t.id);
    return { ok: true, state: u.state, interrupted, reached };
  }

  /** How long a session's return to its prompt is awaited after Esc (tests shorten it). */
  escConfirmMs = ESC_CONFIRM_MS;

  /** Esc to the session, confirmed: the host took Esc for its terminal AND the session is back at its prompt (idle)
   *  within `escConfirmMs`. Esc refused or failing, a session that is gone or still busy: not confirmed. */
  private async escStopped(sid: string): Promise<boolean> {
    let sent: boolean;
    try { sent = await this.host.interrupt!(sid); } catch { return false; }
    if (sent !== true) return false;
    const end = Date.now() + this.escConfirmMs;
    for (;;) {
      const s = this.host.sessions().find((x) => x.sid === sid);
      if (!s) return false;
      if (s.idle === true) return true;
      if (Date.now() >= end) return false;
      await new Promise<void>((r) => { const x = setTimeout(r, 50); x.unref?.(); });
    }
  }

  /** Widget data: origin of a permission question of a session that works on a request. */
  originOf(sid: string | null | undefined): { mpTaskId: string; fromDisplayName: string } | null {
    if (!sid) return null;
    // A prompt from another Mac of ours is not another person's request (it shows as `mpControl`, see the flow).
    const t = this.core.store.listInbound().find((x) => x.kind !== "own-prompt" && x.agentSid === sid && (x.state === "working" || x.state === "allowed"));
    return t ? { mpTaskId: t.id, fromDisplayName: this.fromOf(t).displayName } : null;
  }

  static isBody(v: unknown): v is Record<string, unknown> { return isObj(v); }
}

/** The sender's marker on a request (protocol 2), only when there is one. */
function noteOf(t: { note?: InboundTask["note"] }): { note?: "update" } {
  return t.note === "update" ? { note: "update" } : {};
}
