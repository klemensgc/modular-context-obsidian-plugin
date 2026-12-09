/** Testowy TerminalHost: terminale opisane danymi (FakeView/FakeSession), wywołania
 *  zapisywane, gotowość hosta (host-ready) emulowana z pól sesji. Bez Obsidiana i bez PTY.
 *  Używany przez dock-core.test.ts i dock-core.parity.test.ts. */
import { validVerifiedText, type HostOpenResult, type HostRefusal, type HostSendMode, type HostAgent, type HostTerminalFact, type HostTrackerFact, type TerminalHost } from "@mc/shared";

export interface FakeSession {
  id: number;
  destroyed?: boolean;
  /** pid helpera PTY. */
  pid: number | null;
  stdinWritable?: boolean;
  cwd: string | null;
  name: string;
  autoNameLocked?: boolean;
  skillName?: string | null;
  glyphSvg?: string;
  lastStdoutAt?: number;
  lastLine?: string;
  tracker?: HostTrackerFact | null;
  claudeSessionId?: string | null;
  /** Sesja podłączona z tablicy (claude attach). */
  attached?: string | null;
  /** hasSingleLineClaudeInput(buffer, "") */
  editorEmpty?: boolean;
  inputRev?: number;
  /** Niepuste linie ekranu od NAJNOWSZEJ (jak AgentTracker.readRecentLines). */
  recent?: string[];
  /** Tekst w edytorze po wpisaniu (emulacja bufora dla submit). */
  draft?: string;
  /** Tab pluginu (kontrakt tabów widgetu); brak = fakt bez pól tabów (stary plugin). */
  tab?: { id: string; name: string; order: number };
}

export interface FakeView {
  viewNo: number;
  sessions: FakeSession[];
  /** id aktywnej sesji. */
  active?: number | null;
  provider?: "claude" | "codex";
}

export interface FakeCall { op: string; termId?: string; [k: string]: unknown }

export class FakeHost implements TerminalHost {
  readonly hello;
  views: FakeView[];
  calls: FakeCall[] = [];
  /** Wynik focus; domyślnie "focused" dla istniejącego terminala. */
  focusResult: "focused" | "gone" | null = null;
  resumeResult: HostOpenResult | null = null;
  attachResult: HostOpenResult | null = null;
  /** Wywoływane po zapisie tekstu, przed echem — test może tu zmienić stan („użytkownik pisze"). */
  onTyped: ((termId: string, text: string) => void) | null = null;
  /** Echo: domyślnie natychmiast; ustaw na ręczne, żeby testować stop() w trakcie. */
  manualEcho = false;
  private echoes = new Set<(ok: boolean) => void>();
  private locks = new Map<string, { token: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number }>();
  private seq = 0;

  constructor(views: FakeView[], vaultPath: string | null = "/Users/x/vault") {
    this.views = views;
    this.hello = { hostId: "fake", app: "obsidian" as const, pid: 1, vaultPath };
  }

  termIdOf(view: FakeView, s: FakeSession): string {
    return `obsidian:${view.viewNo}:${s.id}`;
  }

  private find(termId: string): { view: FakeView; session: FakeSession } | null {
    for (const view of this.views) for (const session of view.sessions) {
      if (!session.destroyed && this.termIdOf(view, session) === termId) return { view, session };
    }
    return null;
  }

  terminals(): HostTerminalFact[] {
    const out: HostTerminalFact[] = [];
    this.views.forEach((view, vi) => {
      const live = view.sessions.filter((s) => !s.destroyed);
      live.forEach((s, i) => out.push(this.factOf(view, vi, s, i + 1, live.length)));
    });
    return out;
  }

  terminal(termId: string): HostTerminalFact | null {
    return this.terminals().find((f) => f.termId === termId) ?? null;
  }

  private factOf(view: FakeView, vi: number, s: FakeSession, index: number, count: number): HostTerminalFact {
    const termId = this.termIdOf(view, s);
    const tab = s.tab ? { tabId: s.tab.id, tabName: s.tab.name, tabOrder: s.tab.order } : {};
    return {
      termId,
      view: { index: vi, count: this.views.length },
      slot: { termNo: s.id, index, count },
      ptyPid: s.pid,
      stdinWritable: s.stdinWritable !== false,
      cwd: s.cwd,
      name: s.name,
      // Ta sama reguła co w dawnym collectDockAgents (i w PluginDockHost).
      nameLocked: !!s.autoNameLocked && !(s.skillName && s.name.toLowerCase().startsWith(s.skillName.toLowerCase())),
      skill: s.skillName ?? null,
      glyphSvg: s.glyphSvg ?? "",
      active: view.active === s.id,
      lastStdoutAt: s.lastStdoutAt ?? 0,
      lastLine: s.lastLine ?? "",
      tracker: s.tracker ?? null,
      boundSessionId: s.claudeSessionId ?? s.attached ?? null,
      inputRev: s.inputRev ?? 0,
      editorEmpty: s.editorEmpty === true,
      sending: this.locks.has(termId),
      provider: view.provider ?? "claude",
      ...tab,
    };
  }

  async readRecentLines(termId: string, n: number): Promise<string[]> {
    this.calls.push({ op: "lines", termId, n });
    const hit = this.find(termId);
    return hit ? (hit.session.recent ?? []).slice(0, n).reverse() : [];
  }

  private ready(s: FakeSession, lock: { inputRev: number; ptyPid: number }, expected: string): boolean {
    if (s.destroyed || s.stdinWritable === false || s.pid !== lock.ptyPid || (s.inputRev ?? 0) !== lock.inputRev
      || s.tracker?.status === "working") return false;
    return expected ? s.draft === expected : s.editorEmpty === true && !s.draft;
  }

  async typeText(req: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; agent?: HostAgent }):
    Promise<{ ok: true; token: string } | { ok: false; reason: HostRefusal }> {
    this.calls.push({ op: "type", ...req });
    const hit = this.find(req.termId);
    if (!hit) return { ok: false, reason: "gone" };
    if (this.locks.has(req.termId)) return { ok: false, reason: "busy" };
    if (!validVerifiedText(req.text, req.mode)) return { ok: false, reason: "bad-text" };
    if (!this.ready(hit.session, req, "")) return { ok: false, reason: "not-ready" };
    const token = `t${++this.seq}`;
    this.locks.set(req.termId, { token, text: req.text, mode: req.mode, inputRev: req.inputRev, ptyPid: req.ptyPid });
    hit.session.draft = req.text;
    hit.session.editorEmpty = false;
    this.onTyped?.(req.termId, req.text);
    const echoed = await this.echo();
    if (!echoed) { this.locks.delete(req.termId); return { ok: false, reason: "cancelled" }; }
    return { ok: true, token };
  }

  private echo(): Promise<boolean> {
    if (!this.manualEcho) return Promise.resolve(true);
    return new Promise((resolve) => this.echoes.add(resolve));
  }

  /** Kończy wszystkie oczekujące echa sukcesem. */
  flushEcho(): void {
    for (const r of [...this.echoes]) { this.echoes.delete(r); r(true); }
  }

  get pendingEchoes(): number { return this.echoes.size; }

  async submit(termId: string, token: string): Promise<{ ok: boolean; reason?: HostRefusal }> {
    this.calls.push({ op: "submit", termId, token });
    const lock = this.locks.get(termId);
    if (!lock || lock.token !== token) return { ok: false, reason: "changed" };
    this.locks.delete(termId);
    const hit = this.find(termId);
    if (!hit) return { ok: false, reason: "gone" };
    if (!this.ready(hit.session, lock, lock.text)) return { ok: false, reason: "not-ready" };
    hit.session.draft = "";
    hit.session.editorEmpty = true;
    return { ok: true };
  }

  release(termId: string, token: string): void {
    this.calls.push({ op: "release", termId, token });
    const lock = this.locks.get(termId);
    if (lock && lock.token === token) this.locks.delete(termId);
  }

  cancelPending(): void {
    this.calls.push({ op: "cancel" });
    for (const r of [...this.echoes]) { this.echoes.delete(r); r(false); }
  }

  async focus(termId: string): Promise<"focused" | "gone"> {
    this.calls.push({ op: "focus", termId });
    if (this.focusResult) return this.focusResult;
    return this.find(termId) ? "focused" : "gone";
  }

  async openResume(req: { sessionId: string; cwd: string; title?: string }): Promise<HostOpenResult> {
    this.calls.push({ op: "resume", ...req });
    return this.resumeResult ?? { ok: true, termId: "obsidian:1:99", view: { index: 0 }, slot: { termNo: 99, index: 3 } };
  }

  async openAttach(req: { sessionId: string; shortId: string; name: string }): Promise<HostOpenResult> {
    this.calls.push({ op: "attach", ...req });
    return this.attachResult ?? { ok: true, termId: "obsidian:1:98", view: { index: 0 }, slot: { termNo: 98, index: 2 } };
  }

  ops(op: string): FakeCall[] {
    return this.calls.filter((c) => c.op === op);
  }
}
