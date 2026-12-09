/** Wątki rozmowy z Glauką (WP-GLAUKA-ROZMOWA §4): tylko w RAM, najwyżej 8 wątków, w wątku 8 ostatnich wymian, wątek
 *  wygasa po 20 min bez wymiany. Restart demona czyści wątki; trwały ślad zostaje w dzienniku (`glauka`). */
import type { GlaukaIntent } from "./glauka-intent";
import type { ModelOverride } from "./glauka-model";

export const THREAD_TTL_MS = 20 * 60_000;
export const THREAD_MAX = 8;
export const THREAD_EXCHANGES = 8;
export const CONVERSATION_ID_RE = /^c_[0-9a-f]{12}$/;
export const DEFAULT_CONVERSATION = "c_default";

export interface GlaukaExchange {
  at: number; you: string; say: string; intent: GlaukaIntent; days: string[]; refs: string[];
  suggestions: { id: string; kind: string; agentId?: string }[];
}
export interface GlaukaThread {
  id: string; lastAt: number; exchanges: GlaukaExchange[];
  /** Model albo wysiłek na ten wątek („use opus”); znika z wątkiem (20 min ciszy, nowa rozmowa, restart usługi). */
  model?: ModelOverride;
}

export class GlaukaThreads {
  private threads = new Map<string, GlaukaThread>();
  constructor(private readonly now: () => number = Date.now) {}

  /** Wątek (świeży) albo null; wygasły jest usuwany. */
  get(id: string): GlaukaThread | null {
    const t = this.threads.get(id);
    if (!t) return null;
    if (this.now() - t.lastAt > THREAD_TTL_MS) { this.threads.delete(id); return null; }
    return t;
  }

  append(id: string, x: GlaukaExchange): GlaukaThread {
    const t = this.get(id) ?? { id, lastAt: x.at, exchanges: [] };
    t.exchanges = [...t.exchanges, {
      ...x, you: x.you.slice(0, 500), say: x.say.slice(0, 200), refs: x.refs.slice(0, 3), days: x.days.slice(0, 2),
      suggestions: x.suggestions.slice(0, 3),
    }].slice(-THREAD_EXCHANGES);
    t.lastAt = x.at;
    this.threads.delete(id);
    this.threads.set(id, t);
    this.prune();
    return t;
  }

  /** Model i wysiłek wątku: `null` = wróć do ustawień. Brak wątku = nowy, pusty (prośba bywa pierwszą wiadomością). */
  setModel(id: string, model: ModelOverride | null): void {
    let t = this.get(id);
    if (!t) {
      if (!model) return;
      t = { id, lastAt: this.now(), exchanges: [] };
      this.threads.set(id, t);
      this.prune();
    }
    if (model && (model.model || model.effort)) t.model = { ...model }; else delete t.model;
  }

  /** Dopisek akcji do ostatniej wymiany wątku (`POST /api/glauka/did`): „Sent to Invoices.”. */
  note(id: string, text: string): void {
    const t = this.get(id);
    if (!t || !t.exchanges.length) return;
    const last = t.exchanges[t.exchanges.length - 1];
    last.say = `${last.say} ${text}`.trim().slice(0, 200);
    t.lastAt = this.now();
  }

  size(): number { this.prune(); return this.threads.size; }
  clear(): void { this.threads.clear(); }

  private prune(): void {
    const now = this.now();
    for (const [id, t] of this.threads) if (now - t.lastAt > THREAD_TTL_MS) this.threads.delete(id);
    while (this.threads.size > THREAD_MAX) {
      let oldest: string | null = null, at = Infinity;
      for (const [id, t] of this.threads) if (t.lastAt < at) { at = t.lastAt; oldest = id; }
      if (oldest === null) break;
      this.threads.delete(oldest);
    }
  }
}
