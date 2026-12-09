/** Glauka na telefonie: adapter rdzenia dla furtki (`remote/glauka-phone.ts`). Leży w `core/`, bo tryb osadzony
 *  (`dock-core.ts`, wtyczka) nie importuje kodu `src/remote`; furtka dostaje tę samą instancję `Commander` co trasy Maca
 *  (te same wątki, kolejka szkiców „jeden naraz” i licznik wywołań). */
import type { CardView } from "./agent-card";
import type { Commander, CommanderPlan } from "./commander";
import type { DockAgent } from "./dock-server";
import type { Draft } from "./glauka-draft";
import type { WorkEntry } from "./work-archive";

/** Glauka z rdzenia, widziana przez furtkę (adapter `phoneGlauka`). */
export interface RemoteGlauka {
  ready(): boolean;
  plan(message: string, conversationId: string, signal: AbortSignal): Promise<CommanderPlan>;
  draft(): Draft | null;
  mark(): { id: string; rev: number; sig: string } | null;
  send(o: { draftId: string; rev: number; sig: string }): Promise<{ status: number; body: Record<string, unknown> }>;
  discard(draftId: string): Promise<{ status: number; body: Record<string, unknown> }>;
  card(id: string): Promise<CardView | null>;
  work(): Promise<WorkEntry[]>;
  brief(input: unknown, lang: "pl" | "en", signal?: AbortSignal): Promise<string>;
  lang(): "pl" | "en";
}

/** Adapter rdzenia: ta sama instancja `Commander` co trasy Maca (te same wątki, kolejka szkiców i licznik wywołań). */
export function phoneGlauka(cmd: Commander, deps: { decorate?: (rows: DockAgent[]) => DockAgent[]; card(id: string): Promise<{ status: number; body: Record<string, unknown> }> }): RemoteGlauka {
  return {
    ready: () => cmd.phoneReady(),
    plan: (message, conversationId, signal) => cmd.plan({ message, mode: "model", persona: "glauka", conversationId },
      { ...(deps.decorate ? { decorate: deps.decorate } : {}), signal, human: false, phone: true }),
    draft: () => cmd.phoneDraft(),
    mark: () => cmd.phoneDraftMark(),
    send: (o) => cmd.glaukaRoute("/api/glauka/draft/send", { draftId: o.draftId, rev: o.rev, sig: o.sig }),
    discard: (draftId) => cmd.glaukaRoute("/api/glauka/draft/close", { draftId, why: "discard" }),
    card: async (id) => {
      const r = await deps.card(id);
      const c = r.status === 200 ? (r.body.card as CardView | undefined) : undefined;
      return c ?? null;
    },
    work: () => cmd.workEntries(),
    brief: (input, lang, signal) => cmd.glaukaBrief(input, lang, signal),
    lang: () => cmd.defaultLang(),
  };
}

