/** Multiplayer, live view, recipient side: what the sender may see of the agent's work on the request.
 *
 *  The tap reads the session transcript FORWARD from the prompt that carries the task marker (`MP-<marker>`, the same
 *  record `readTurnFromTranscript` finds) and turns records into four kinds of events, with the parser of the phone
 *  view (`recordEvents`, `toolLabel`):
 *
 *  - `say`: assistant text after `maskForPeer`, cut to 2000 characters (not sent at all with "Review answers");
 *  - `tool`: the step label of the phone view (tool name and a short masked argument, a file name, never a path);
 *  - `tool-end`: only `ok` or `error`, never the result;
 *  - `state`: working, sharing-stopped, limit, ended.
 *
 *  Never: tool results, thinking, images, sub-agents, injected instructions, the owner's prompts, anything before the
 *  marker, other sessions, permission prompts. The window ends at the next prompt (a human typed something) and on
 *  Stop / a terminal state. Remaining risk: a secret of an unusual shape inside a Bash command or the agent's text. */
import { LIVE_SAY_MAX } from "./constants";
import { maskForPeer } from "./mask";
import { candidate, recordEvents } from "../remote/transcript";
import { newBudget, TranscriptFile } from "../remote/transcript-reader";
import type { LiveKind } from "./types";

export interface LiveRaw { kind: LiveKind; text: string; ok?: boolean; cut?: boolean }

/** Pure state machine over transcript records in file order. */
export class LiveWindow {
  /** The marked prompt was seen. */
  found = false;
  /** The window closed (another prompt after the marked one). */
  done = false;
  private readonly tools = new Set<string>();
  constructor(private readonly marker: string, private readonly opts: { say: boolean }) {}

  feed(records: Iterable<unknown>): LiveRaw[] {
    const tag = `MP-${this.marker}`;
    const out: LiveRaw[] = [];
    for (const o of records) {
      if (this.done) break;
      for (const ev of recordEvents(o)) {
        if (ev.t === "user") {
          if (this.found) { this.done = true; break; }
          if (ev.text.includes(tag)) this.found = true;
          continue;
        }
        if (!this.found) continue;
        if (ev.t === "agent") {
          if (!this.opts.say) continue;
          const m = maskForPeer(ev.text);
          const cut = m.text.length > LIVE_SAY_MAX;
          const text = (cut ? m.text.slice(0, LIVE_SAY_MAX) : m.text).trim();
          if (text) out.push({ kind: "say", text, ...(cut ? { cut: true } : {}) });
        } else if (ev.t === "tool") {
          this.tools.add(ev.tid);
          out.push({ kind: "tool", text: maskForPeer(ev.label).text });
        } else if (ev.t === "result") {
          if (!this.tools.has(ev.tid)) continue;
          this.tools.delete(ev.tid);
          out.push({ kind: "tool-end", text: "", ok: !ev.error });
        }
        // notes (compaction, interruption, commands, API errors) and hidden records are not shown
      }
    }
    return out;
  }
}

/** Forward read of a transcript from a cursor (host-specific; the stand-in uses record indexes). */
export interface LiveRead { found: boolean; records: unknown[]; cursor: number }
export type LiveReader = (sid: string, marker: string, cursor: number | null) => Promise<LiveRead>;

/** One task's tap: reads forward on each `pump()` and hands new events to `emit`. */
export class LiveTap {
  private cursor: number | null = null;
  private readonly win: LiveWindow;
  private reading: Promise<void> | null = null;
  constructor(readonly taskId: string, private readonly sid: string, private readonly marker: string, private readonly read: LiveReader,
    private readonly emit: (e: LiveRaw) => void, opts: { say: boolean }) {
    this.win = new LiveWindow(marker, opts);
  }

  get done(): boolean { return this.win.done; }

  /** One forward read (serialised: concurrent calls wait for the running one). */
  pump(): Promise<void> {
    this.reading ??= (async () => {
      try {
        const r = await this.read(this.sid, this.marker, this.cursor);
        if (!r.found) return;
        this.cursor = r.cursor;
        for (const e of this.win.feed(r.records)) this.emit(e);
      } catch { /* transcript unavailable for now; the next pump retries */ }
    })().finally(() => { this.reading = null; });
    return this.reading;
  }
}

/** Real transcript (daemon): the marked prompt is found backwards once (32 MiB budget), then the file is read forward
 *  from the cursor in bounded portions (8 MiB, 300 ms); only complete lines, only records the phone parser reads. */
export async function readLiveFromTranscript(root: string, path: string | null, sid: string, marker: string, cursor: number | null):
  Promise<{ found: boolean; records: unknown[]; cursor: number }> {
  let file: TranscriptFile;
  try { file = await TranscriptFile.open(root, path, sid); } catch { return { found: false, records: [], cursor: cursor ?? 0 }; }
  try {
    let from = cursor;
    if (from === null) {
      const budget = newBudget(undefined, 32 * 1024 * 1024, 3000);
      const end = await file.lastComplete(budget);
      const tag = Buffer.from(`MP-${marker}`);
      for await (const line of file.backward(end, budget)) {
        if (line.bytes && line.bytes.includes(tag) && line.bytes.includes('"type":"user"') && !line.bytes.includes('"tool_result"')) { from = line.start; break; }
      }
      if (from === null) return { found: false, records: [], cursor: 0 };
    }
    const records: unknown[] = [];
    let next = from;
    for await (const line of file.forward(from, newBudget(undefined, 8 * 1024 * 1024, 300))) {
      next = line.end + 1;
      if (!line.bytes || !candidate(line.bytes)) continue;
      try { records.push(JSON.parse(line.bytes.toString("utf8"))); } catch { /* broken line */ }
    }
    return { found: true, records, cursor: next };
  } finally { await file.close(); }
}
