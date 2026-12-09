/** Multiplayer: the agent's answer = assistant text of the first turn after the prompt that carries the task marker,
 *  read from the session transcript (thinking, tools and sub-agents skipped, as the phone view does). The text is
 *  masked and cut to 16 000 characters. If the person typed another prompt meanwhile, only the first turn counts. */
import { ANSWER_MAX, EMPTY_ANSWER_TEXT } from "./constants";
import { maskForPeer } from "./mask";
import { scrubRemote } from "./schema";
import { candidate, recordEvents } from "../remote/transcript";
import { newBudget, TranscriptFile } from "../remote/transcript-reader";

export interface Answer { text: string; truncated: boolean; masked: number }

/** Pure: records in file order → text of the turn after the marked prompt. */
export function turnAfterMarker(records: Iterable<unknown>, marker: string): { found: boolean; text: string } {
  const tag = `MP-${marker}`;
  let found = false;
  let done = false;
  const parts: string[] = [];
  for (const o of records) {
    for (const ev of recordEvents(o)) {
      if (ev.t === "user") {
        if (found) { done = true; break; }
        if (ev.text.includes(tag)) found = true;
      } else if (found && ev.t === "agent") {
        parts.push(ev.text);
      }
    }
    if (done) break;
  }
  return { found, text: parts.join("\n\n").trim() };
}

/** The answer for the artifact: every character of the one unsafe list (`schema.ts`) becomes U+FFFD, then secrets are
 *  masked and the text is cut; empty text becomes a fixed sentence. The same for every agent that answers. */
export function buildAnswer(raw: string): Answer {
  if (!raw.trim()) return { text: EMPTY_ANSWER_TEXT, truncated: false, masked: 0 };
  const m = maskForPeer(scrubRemote(raw));
  const truncated = m.text.length > ANSWER_MAX;
  return { text: truncated ? m.text.slice(0, ANSWER_MAX) : m.text, truncated, masked: m.hits };
}

/** Reads the transcript backwards until the marked prompt, then the turn after it (budgeted, never the whole file). */
export async function readTurnFromTranscript(root: string, path: string | null, sid: string, marker: string): Promise<{ found: boolean; text: string }> {
  let file: TranscriptFile;
  try { file = await TranscriptFile.open(root, path, sid); } catch { return { found: false, text: "" }; }
  try {
    const budget = newBudget(undefined, 32 * 1024 * 1024, 3000);
    const end = await file.lastComplete(budget);
    const tag = Buffer.from(`MP-${marker}`);
    const tail: Buffer[] = [];
    let hit = false;
    for await (const line of file.backward(end, budget)) {
      if (!line.bytes) continue;
      tail.push(Buffer.from(line.bytes));
      if (line.bytes.includes(tag) && line.bytes.includes('"type":"user"')) { hit = true; break; }
    }
    if (!hit) return { found: false, text: "" };
    const recs: unknown[] = [];
    for (const b of tail.reverse()) {
      if (!candidate(b)) continue;
      try { recs.push(JSON.parse(b.toString("utf8"))); } catch { /* broken line */ }
    }
    return turnAfterMarker(recs, marker);
  } finally { await file.close(); }
}
