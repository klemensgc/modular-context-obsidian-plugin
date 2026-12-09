/** Stan lokalnego wywołania. Na tablicę trafia tylko etykieta pytania lub ogólny opis pobrania. */
export interface CodexAction {
  kind: "question" | "download";
  text: string;
  at: number;
}

interface Pending {
  action: CodexAction;
  questions?: Map<number, string>;
}

const REPLY = "<send_user_message_question_reply>";
const DOWNLOAD_DELAY = 30_000;

export class CodexActionTracker {
  private readonly calls = new Map<string, Pending>();

  result(id: string): void {
    // Wynik narzędzia asynchronicznego potwierdza dostarczenie pytania.
    if (!this.calls.get(id)?.questions) this.calls.delete(id);
  }

  private reply(text: string): void {
    if (!text.startsWith(REPLY) || !text.trimEnd().endsWith("</send_user_message_question_reply>")) return;
    try {
      const body = text.slice(REPLY.length, text.lastIndexOf("</send_user_message_question_reply>"));
      for (const item of JSON.parse(body)) {
        const [tool, id, index] = JSON.parse(item.questionItemId);
        const pending = this.calls.get(id);
        if (tool !== "request_user_input_async" || !pending?.questions?.delete(index)) continue;
        const next = pending.questions.values().next();
        if (next.done) this.calls.delete(id);
        else pending.action.text = next.value;
      }
    } catch { /* Nieznany format odpowiedzi. */ }
  }

  read(type: string, p: any, at: number): void {
    if (type === "event_msg") {
      if (["task_started", "task_complete", "turn_aborted"].includes(p.type)) this.calls.clear();
      return;
    }
    if (type !== "response_item") return;
    if (p.type === "message" && p.role === "user" && Array.isArray(p.content)) {
      for (const part of p.content) if (typeof part?.text === "string") this.reply(part.text);
      return;
    }
    const id = p.call_id;
    if (typeof id !== "string" || !id || id.length > 256) return;
    if (p.type === "function_call_output") return this.result(id);
    if (p.type !== "function_call" || typeof p.arguments !== "string") return;
    const question = (!p.namespace || p.namespace === "functions")
      && ["request_user_input", "request_user_input_async"].includes(p.name);
    const browser = p.namespace === "mcp__cua_repl" && p.name === "js";
    if (!question && !browser) return;
    try {
      const args = JSON.parse(p.arguments);
      if (question && Array.isArray(args.questions) && args.questions.length) {
        const questions = new Map<number, string>();
        for (const [i, q] of args.questions.entries()) {
          const label = q?.question || q?.title;
          questions.set(i, typeof label === "string" ? label.replace(/[\x00-\x1f\x7f]/g, " ").trim().slice(0, 240) || "answer in Codex" : "answer in Codex");
        }
        this.calls.set(id, { action: { kind: "question", text: questions.get(0)!, at },
          questions: p.name === "request_user_input_async" ? questions : undefined });
      } else if (browser && typeof args.code === "string" && /\.waitForEvent\(\s*['"]download['"]|\.downloadMedia\(/.test(args.code)) {
        this.calls.set(id, { action: { kind: "download", text: "check in Codex · pending download", at } });
      }
    } catch { /* Nieznane argumenty nie są prośbą o akcję. */ }
  }

  pending(now: number): CodexAction | undefined {
    let download: CodexAction | undefined;
    for (const { action } of this.calls.values()) {
      if (action.kind === "question") return action;
      if (now - action.at >= DOWNLOAD_DELAY) download = action;
    }
    return download;
  }
}
