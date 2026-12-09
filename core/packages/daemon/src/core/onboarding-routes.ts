// Onboarding 2 (plan §1): `POST /api/onboarding` — jedna trasa, 7 operacji. Strażnik (tylko pewny człowiek) siedzi
// w dock-server.ts; tu tylko rozdział `op` i błędy w kształcie galerii `{ ok:false, error:<klasa> }` — bez treści i ścieżek.
import { LearnError, type OnboardingLearn } from "./onboarding-learn";

export const ONBOARDING_OPS = ["status", "learn-preview", "learn-read", "learn-build", "learn-stop", "learn-seen", "learn-delete"] as const;
export type OnboardingOp = typeof ONBOARDING_OPS[number];
export interface OnboardingRouteResult { status: number; body: Record<string, unknown> }

export async function onboardingRoute(learn: OnboardingLearn, o: Record<string, unknown>): Promise<OnboardingRouteResult> {
  const op = o.op;
  if (typeof op !== "string" || !(ONBOARDING_OPS as readonly string[]).includes(op)) return { status: 400, body: { ok: false, error: "bad-op" } };
  try {
    switch (op as OnboardingOp) {
      case "status": return { status: 200, body: await learn.status() };
      case "learn-preview": return { status: 200, body: await learn.preview() };
      case "learn-read":
        if (o.excluded !== undefined && !Array.isArray(o.excluded)) return { status: 400, body: { ok: false, error: "bad-request" } };
        await learn.read(o.excluded === undefined ? {} : { excluded: o.excluded });
        break;
      case "learn-build":
        // Notatki powstają w Terminalu ze skillem; automat ma własną trasę w Agent Gallery. Ta operacja niczego nie uruchamia.
        return { status: 410, body: { ok: false, error: "moved" } };
      case "learn-stop": await learn.stop(); break;
      case "learn-seen": await learn.seen(); break;
      case "learn-delete":
        // Dwa wybory „Delete everything…”: notatki (domyślnie tak) i historia pracy (domyślnie nie).
        if ((o.notes !== undefined && typeof o.notes !== "boolean") || (o.work !== undefined && typeof o.work !== "boolean") || (o.notes === false && o.work !== true))
          return { status: 400, body: { ok: false, error: "bad-request" } };
        await learn.remove({ ...(o.notes !== undefined ? { notes: o.notes as boolean } : {}), ...(o.work !== undefined ? { work: o.work as boolean } : {}) });
        break;
    }
    const st = await learn.status();
    return { status: 200, body: { ok: true, learn: st.learn } };
  } catch (e) {
    const status = e instanceof LearnError ? e.status : typeof (e as { status?: unknown }).status === "number" ? (e as { status: number }).status : 500;
    const code = e instanceof LearnError ? e.code : typeof (e as { code?: unknown }).code === "string" ? (e as { code: string }).code : "internal";
    return { status: status >= 400 && status < 600 ? status : 500, body: { ok: false, error: code } };
  }
}
