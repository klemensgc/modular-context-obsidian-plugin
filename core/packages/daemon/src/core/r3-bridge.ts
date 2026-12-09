/** R3 (kontrakt R3 §2.1): jedyny punkt styku torów C1 (skupienie, końce workflowów, krótka tura, powrót)
 *  i C2 (superagent, kronika). */
import { SessionMutes } from "./session-mute";
export type R3WorkflowOutcome = "completed" | "failed" | "killed";
export interface R3WorkflowEnd {
  id: string; rowId: string; sessionId: string; name: string; outcome: R3WorkflowOutcome;
  startedAt: number; endedAt: number;
  phases: { done: number; total: number }; agents: { done: number; total: number };
}
export type R3AlarmKind = "done" | "needs";
export class R3Bridge {
  /** Sesje ukryte w aplikacji („Hide” przy wcięciu, `session-mute.ts`): bez dźwięku alarmu i bez banera. */
  readonly mutes = new SessionMutes();
  private c2Quiet: (sessionId: string) => boolean = () => false;
  /** Ustawia C2: true = superagent prowadzi tę sesję teraz (auto włączone, cel ustawiony, stan ≠ blocked/limit),
   *  więc koniec jej tury NIE przerywa (C1 zwraca bell:false i workflowMs:null w interruptSourceFor). Odczyt dokłada
   *  sesje wyciszone przez „Hide” (`mutes`). */
  get autoQuiet(): (sessionId: string) => boolean {
    return (sid) => this.mutes.has(sid) || this.c2Quiet(sid);
  }
  set autoQuiet(f: (sessionId: string) => boolean) { this.c2Quiet = f; }
  /** Ustawia C1: głośny alarm wiersza bez progu tury (quiet:false, source:"superagent"). C2 woła przy blokadzie
   *  auto, limicie 5 i każdym pozwoleniu/planie w sesji auto. false = nie podniesiono (nieznany wiersz). */
  raiseAlarm: (rowId: string, kind: R3AlarmKind, reason: string) => boolean = () => false;
  private readonly endListeners = new Set<(e: R3WorkflowEnd) => void>();
  /** C2 subskrybuje (kronika); zwraca odpięcie. */
  onWorkflowEnd(cb: (e: R3WorkflowEnd) => void): () => void {
    this.endListeners.add(cb);
    return () => { this.endListeners.delete(cb); };
  }
  /** C1 emituje raz na każdy nowy wpis księgi końców (ważny workflow). Wyjątek słuchacza jest połykany. */
  emitWorkflowEnd(e: R3WorkflowEnd): void {
    for (const cb of [...this.endListeners]) { try { cb(e); } catch { /* słuchacz nie psuje emisji */ } }
  }
}
