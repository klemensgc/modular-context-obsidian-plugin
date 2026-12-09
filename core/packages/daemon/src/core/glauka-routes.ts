/** GLAUKA-AUTOPILOT etap 1 (projekt §13): `POST /api/glauka/prompt` — warstwy promptu Glauki w plikach.
 *  `{op:"get"}` (albo brak `op` = get), `{op:"save", layer:"character"|"style", text}`, `{op:"restore", version}`,
 *  `{op:"accept", layer}` (Z7: zmiana poza biurkiem przyjęta, nowa pieczęć).
 *  Odpowiedź: `{ ok, layers (z `changedOutside`), versions, calls:{hour, limit, week, day, dayLimit}, dir }`. Peer guard (agent = 403) robi serwer przed
 *  wejściem tutaj (`GLAUKA_GUARDED_ROUTES`); w `dock-server.ts` jest tylko blok delegujący przez `Commander`.
 *  Błędy to klasy (`bad-op`, `too-large`, `no-version`…), nigdy treść ani ścieżka. */
import { GlaukaFiles, GlaukaFilesError } from "./glauka-files";
import { GlaukaDraftError, type GlaukaDrafts } from "./glauka-draft";
import { AdvisorError, type AdvisorStore } from "./glauka-advisors";
import { AdvisorAskError, type AdvisorAsk } from "./glauka-advisor-ask";
import { CONTEXT_PREVIEW_CHARS } from "./glauka-advisor-context";
import { PromptsError, type PromptCollection } from "./glauka-prompts";
import { nowBlockFit, type RecentPrompts } from "./glauka-recent";
import { VaultError, type Vault } from "./glauka-vault";
import { WorkError } from "./work-archive";

export interface GlaukaRouteResult { status: number; body: Record<string, unknown> }

export async function glaukaPromptRoute(files: GlaukaFiles, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
  const fail = (status: number, error: string): GlaukaRouteResult => ({ status, body: { ok: false, error } });
  const op = o.op === undefined ? "get" : o.op;
  try {
    if (op === "get") { /* sam odczyt */ }
    else if (op === "save") {
      if (o.layer !== "character" && o.layer !== "style") return fail(400, "bad-layer");
      if (typeof o.text !== "string") return fail(400, "bad-text");
      await files.save(o.layer, o.text);
    } else if (op === "restore") {
      if (typeof o.version !== "string" || o.version.length > 64) return fail(400, "bad-version");
      await files.restore(o.version);
    } else if (op === "accept") {
      if (o.layer !== "character" && o.layer !== "style") return fail(400, "bad-layer");
      await files.accept(o.layer);
    } else return fail(400, "bad-op");
    return { status: 200, body: { ok: true, ...(await files.snapshot()) } };
  } catch (e) {
    if (e instanceof GlaukaFilesError) return fail(e.status, e.code);
    return fail(500, "io");
  }
}

// ── GLAUKA-AUTOPILOT etap 1, pakiet F2-CORE (§13): szkic, adresat, wysyłka, dziennik wysłanych ─────────────────────

/** Trasy szkicu i dziennika wysłanych (wszystkie POST, strzeżone jak `/api/glauka/did`: agent = 403). */
export const GLAUKA_DRAFT_PATHS = ["/api/glauka/draft", "/api/glauka/draft/target", "/api/glauka/draft/undo", "/api/glauka/draft/send",
  "/api/glauka/draft/close", "/api/glauka/draft/get", "/api/glauka/sent"] as const;
export type GlaukaDraftPath = typeof GLAUKA_DRAFT_PATHS[number];
export function isGlaukaDraftPath(p: string): p is GlaukaDraftPath { return (GLAUKA_DRAFT_PATHS as readonly string[]).includes(p); }

/** Jedna funkcja dla wszystkich tras szkicu. Błędy: `{ ok:false, error, ...extra }` (klasy, nigdy treść). */
export async function glaukaDraftRoute(drafts: GlaukaDrafts, path: GlaukaDraftPath, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
  try {
    switch (path) {
      case "/api/glauka/draft": return { status: 200, body: { ok: true, draft: await drafts.draft(o) } };
      case "/api/glauka/draft/target": return { status: 200, body: { ok: true, draft: drafts.target(o) } };
      case "/api/glauka/draft/undo": return { status: 200, body: { ok: true, draft: drafts.undo(o) } };
      case "/api/glauka/draft/send": return { status: 200, body: { ok: true, ...(await drafts.send(o)) } };
      case "/api/glauka/draft/close": { const r = drafts.close(o); return { status: 200, body: { ok: true, ...(r.next ? { next: r.next } : {}) } }; }
      case "/api/glauka/draft/get": return { status: 200, body: { ok: true, draft: drafts.get() } };
      case "/api/glauka/sent": return { status: 200, body: { ok: true, entries: await drafts.sentList(o) } };
    }
  } catch (e) {
    if (e instanceof GlaukaDraftError) return { status: e.status, body: { ok: false, error: e.code, ...e.extra } };
    return { status: 500, body: { ok: false, error: "internal" } };
  }
}

// ── Agent Gallery, pakiet 1B (kontrakt §2): doradcy, kontekst ze ścieżek, opinia ────────────────────────────────

/** Trasy galerii (wszystkie POST, strzeżone jak reszta Glauki: tylko pewny człowiek). */
export const GLAUKA_GALLERY_PATHS = ["/api/glauka/advisors", "/api/glauka/advisors/context", "/api/glauka/advisor/ask"] as const;
export type GlaukaGalleryPath = typeof GLAUKA_GALLERY_PATHS[number];
export function isGlaukaGalleryPath(p: string): p is GlaukaGalleryPath { return (GLAUKA_GALLERY_PATHS as readonly string[]).includes(p); }

/** Jedna funkcja dla tras galerii. Błędy: `{ ok:false, error, text? }` (klasy, nigdy treść ani ścieżka). */
export async function glaukaGalleryRoute(store: AdvisorStore, ask: AdvisorAsk, path: GlaukaGalleryPath, o: Record<string, unknown>,
  calls?: () => Promise<Record<string, unknown>>): Promise<GlaukaRouteResult> {
  const ok = (body: Record<string, unknown>): GlaukaRouteResult => ({ status: 200, body: { ok: true, ...body } });
  try {
    if (path === "/api/glauka/advisor/ask") {
      const opinion = await ask.ask(o);
      return ok({ opinion, ...(calls ? { calls: await calls() } : {}) });
    }
    if (path === "/api/glauka/advisors/context") {
      if (typeof o.id !== "string") return { status: 400, body: { ok: false, error: "bad-id" } };
      const a = await store.get(o.id);
      if (o.path !== undefined) {
        if (typeof o.path !== "string" || o.path.length > 4096) return { status: 400, body: { ok: false, error: "bad-request" } };
        const r = await ask.context(a.advisor);
        const c = r.chunks.find((x) => x.path === o.path);
        if (!c) return { status: 404, body: { ok: false, error: "no-file" } };
        return ok({ preview: c.text.slice(0, CONTEXT_PREVIEW_CHARS) });
      }
      return ok({ report: (await ask.context(a.advisor)).report });
    }
    const op = o.op === undefined ? "list" : o.op;
    const listed = async () => { const l = await store.list(); return { advisors: l.advisors, active: l.active }; };
    switch (op) {
      case "list": { const l = await store.list(); return ok({ advisors: l.advisors, active: l.active, dir: l.dir, limits: l.limits }); }
      case "save": return ok({ advisor: await store.save(o) });
      case "enable": await store.enable(o.id, o.on); return ok(await listed());
      case "order": await store.order(o.ids); return ok({ advisors: (await store.list()).advisors });
      case "select": return ok({ active: await store.select(o.id) });
      case "confirm": return ok({ advisor: await store.confirm(o.id, o.what) });
      case "add-path": return ok({ advisor: await store.addPath(o.id, o.path) });
      case "duplicate": return ok({ advisor: await store.duplicate(o.id) });
      case "delete": await store.remove(o.id); return ok({ advisors: (await store.list()).advisors });
      case "versions": return ok({ versions: await store.versions(o.id) });
      case "restore": return ok({ advisor: await store.restore(o.id, o.version), versions: await store.versions(o.id) });
      default: return { status: 400, body: { ok: false, error: "bad-op" } };
    }
  } catch (e) {
    if (e instanceof AdvisorError) return { status: e.status, body: { ok: false, error: e.code, ...(e.text ? { text: e.text } : {}) } };
    if (e instanceof AdvisorAskError) return { status: e.status, body: { ok: false, error: e.code, ...e.extra } };
    return { status: 500, body: { ok: false, error: "internal" } };
  }
}

// ── Agent Gallery, pakiet 2B (kontrakt §3–§4): zbiór promptów, Recent, vault ──────────────────────────────────────

/** Trasy zbioru promptów, okna Recent, vaultu i archiwum pracy (POST, strzeżone: tylko pewny człowiek). */
export const GLAUKA_PROMPTS_PATHS = ["/api/glauka/prompts", "/api/glauka/recent", "/api/glauka/vault", "/api/glauka/work"] as const;
export type GlaukaPromptsPath = typeof GLAUKA_PROMPTS_PATHS[number];
export function isGlaukaPromptsPath(p: string): p is GlaukaPromptsPath { return (GLAUKA_PROMPTS_PATHS as readonly string[]).includes(p); }

/** Jedna funkcja dla tras 2B. Błędy: `{ ok:false, error, text? }` (klasy, nigdy treść ani ścieżka). */
export async function glaukaPromptsRoute(c: PromptCollection, recent: RecentPrompts, vault: Vault, path: GlaukaPromptsPath, o: Record<string, unknown>): Promise<GlaukaRouteResult> {
  const ok = (body: Record<string, unknown>): GlaukaRouteResult => ({ status: 200, body: { ok: true, ...body } });
  const op = o.op;
  try {
    if (path === "/api/glauka/prompts") {
      switch (op === undefined ? "status" : op) {
        case "status": return ok(await c.status());
        case "preview": return ok({ sample: await c.preview(o) });
        case "consent": return ok({ consent: await c.setConsent(o) });
        case "start": return ok({ job: await c.start(o) });
        case "progress": return ok(c.progress());
        case "cancel": return ok({ job: c.cancel() });
        case "search": return ok(await c.search(o));
        case "delete": await c.remove(o); return ok({});
        default: return { status: 400, body: { ok: false, error: "bad-op" } };
      }
    }
    if (path === "/api/glauka/recent") {
      switch (op === undefined ? "get" : op) {
        case "get": { const window = await recent.get(o); return ok({ window, fit: nowBlockFit(window, Date.now()).fit }); }
        case "set": return ok({ n: await recent.set(o) });
        default: return { status: 400, body: { ok: false, error: "bad-op" } };
      }
    }
    if (path === "/api/glauka/work") {
      // Archiwum pracy (zakładka Work): lista i usuwanie z zakresem (`entry`, `project`, `all`) z liczbą widzianą w pytaniu.
      switch (op === undefined ? "list" : op) {
        case "list": return ok(await vault.work.list());
        case "delete": return ok({ ...(await vault.work.remove(o)), ...(await vault.work.list()) });
        default: return { status: 400, body: { ok: false, error: "bad-op" } };
      }
    }
    switch (op === undefined ? "status" : op) {
      case "status": return ok(await vault.status());
      case "plan": return ok(await vault.plan(o));
      case "build": return ok({ job: await vault.start(o, "build") });
      case "refresh": return ok({ job: await vault.start(o, "refresh") });
      case "progress": return ok({ job: vault.progress() });
      case "cancel": return ok({ job: vault.cancel() });
      case "apply": return ok(await vault.apply());
      case "list": return ok({ files: await vault.list() });
      case "read": return ok(await vault.read(o));
      case "delete": return ok(await vault.remove(o));
      default: return { status: 400, body: { ok: false, error: "bad-op" } };
    }
  } catch (e) {
    if (e instanceof PromptsError || e instanceof VaultError) return { status: e.status, body: { ok: false, error: e.code, ...(e.text ? { text: e.text } : {}) } };
    if (e instanceof WorkError) return { status: e.status, body: { ok: false, error: e.code } };
    return { status: 500, body: { ok: false, error: path === "/api/glauka/vault" || path === "/api/glauka/work" ? "internal" : "read-failed" } };
  }
}
