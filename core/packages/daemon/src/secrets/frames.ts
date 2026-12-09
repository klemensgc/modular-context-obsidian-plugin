/** Sejf: ramki aplikacja → usługa na stdin (kontrakt sejfu §2).
 *
 *  Własny dekoder linii (NDJSON, linia ≤ 256 KB) niezależny od dekodera zdalnego dostępu: obaj słuchają tego samego
 *  stdin, każdy bierze swoje `t`. Ramki spoza `vault.*` są tu ciche (należą do zdalnego dostępu). Zły JSON, zły kształt
 *  i za długa linia są pomijane — wołający loguje samą klasę, nigdy treść. */
import {
  b64urlExact, isB64url, isInt, isRecordName, ID, LIMITS, RECORD_KINDS,
  type CatalogItem, type Grant, type GrantReject, type RecordKind, type SealedError, type VaultFrame,
} from "./wire";

export type VaultFrameSkip = "json" | "too-long" | "unknown-t" | "bad-shape" | "other";

const SEALED_ERRORS: readonly SealedError[] = ["grant-gone", "subject-gone", "paused", "record-gone", "read-failed"];
const str = (v: unknown, max = 256): v is string => typeof v === "string" && v.length > 0 && v.length <= max;
const strArr = (v: unknown, maxN: number, max = 256): v is string[] => Array.isArray(v) && v.length <= maxN && v.every((x) => str(x, max));

function parseItem(o: unknown): CatalogItem | null {
  if (!o || typeof o !== "object") return null;
  const r = o as Record<string, unknown>;
  if (typeof r.id !== "string" || !ID.record.test(r.id) || !isRecordName(r.name)) return null;
  if (!RECORD_KINDS.includes(r.kind as RecordKind)) return null;
  if (!strArr(r.fields, 16, 64) || !strArr(r.labels ?? [], 32, 64) || !strArr(r.opRefs ?? [], 16, 512)) return null;
  if (r.reveal !== "ask" && r.reveal !== "never") return null;
  // Sufit rekordu nigdy ponad sufit usługi.
  const maxTtl = isInt(r.maxTtl) && r.maxTtl > 0 ? Math.min(r.maxTtl, LIMITS.maxGrantSec) : LIMITS.maxGrantSec;
  return { id: r.id, name: r.name, kind: r.kind as RecordKind, fields: [...r.fields], labels: [...(r.labels as string[] ?? [])],
    reveal: r.reveal, maxTtl, opRefs: [...(r.opRefs as string[] ?? [])] };
}

/** Jedna dzierżawa z ramki `vault.grants` → dzierżawa albo klasa odrzucenia (kontrakt §2). */
export function parseGrant(o: unknown): Grant | GrantReject {
  if (!o || typeof o !== "object") return "bad-shape";
  const g = o as Record<string, unknown>;
  if (typeof g.id !== "string" || !ID.grant.test(g.id)) return "bad-shape";
  if (!isInt(g.createdAt) || !isInt(g.expiresAt) || g.expiresAt <= g.createdAt) return "bad-shape";
  if (g.expiresAt - g.createdAt > LIMITS.maxGrantSec) return "too-long";
  if (!Array.isArray(g.records) || g.records.length === 0 || g.records.length > LIMITS.maxRecordsPerGrant
    || !g.records.every((r) => typeof r === "string" && ID.record.test(r))) return "bad-records";
  if (g.scope !== "agent" && g.scope !== "project") return "bad-scope";
  const s = g.subject as Record<string, unknown> | null | undefined;
  if (!s || typeof s !== "object" || !isInt(s.pid) || s.pid <= 1 || !isInt(s.startedAt)) return "no-subject";
  if (s.kind !== "agent" && s.kind !== "human") return "no-subject";
  let project: string | null = null;
  if (g.scope === "project") {
    if (typeof g.project !== "string" || !g.project.startsWith("/") || g.project.length > 1024 || g.project.includes("\0")) return "no-project";
    project = g.project;
  }
  const maxUses = g.maxUses === null || g.maxUses === undefined ? null : isInt(g.maxUses) && g.maxUses > 0 ? g.maxUses : -1;
  if (maxUses === -1) return "bad-shape";
  const uses = isInt(g.uses) && g.uses >= 0 ? g.uses : 0;
  return {
    id: g.id, records: [...new Set(g.records as string[])], scope: g.scope, reveal: g.reveal === true,
    subject: { kind: s.kind, agent: s.agent === "claude" || s.agent === "codex" ? s.agent : null, pid: s.pid, startedAt: s.startedAt,
      label: typeof s.label === "string" ? s.label.slice(0, 64) : null },
    project, createdAt: g.createdAt, expiresAt: g.expiresAt, maxUses, uses,
  };
}

export function parseVaultFrame(line: string): VaultFrame | VaultFrameSkip {
  let o: unknown;
  try { o = JSON.parse(line); } catch { return "json"; }
  if (!o || typeof o !== "object" || Array.isArray(o)) return "bad-shape";
  const f = o as Record<string, unknown>;
  if (typeof f.t !== "string") return "bad-shape";
  if (!f.t.startsWith("vault.")) return "other";
  if (f.v !== 1) return "bad-shape";
  switch (f.t) {
    case "vault.hello": {
      const key = b64urlExact(f.key, 32);
      return key ? { t: "vault.hello", key } : "bad-shape";
    }
    case "vault.catalog": {
      if (!isInt(f.n) || f.n < 0 || !Array.isArray(f.items)) return "bad-shape";
      const items: CatalogItem[] = [];
      for (const raw of f.items.slice(0, LIMITS.catalogMax)) { const it = parseItem(raw); if (it) items.push(it); }
      return { t: "vault.catalog", n: f.n, items, truncated: f.truncated === true || f.items.length > LIMITS.catalogMax };
    }
    case "vault.grants": {
      if (!isInt(f.n) || f.n < 0 || !Array.isArray(f.grants) || (f.state !== "ready" && f.state !== "paused")) return "bad-shape";
      const grants: Grant[] = [], rejected: GrantReject[] = [];
      for (const raw of f.grants.slice(0, 64)) { const g = parseGrant(raw); if (typeof g === "string") rejected.push(g); else grants.push(g); }
      return { t: "vault.grants", n: f.n, state: f.state, grants, rejected };
    }
    case "vault.decision": {
      if (typeof f.requestId !== "string" || !ID.request.test(f.requestId)) return "bad-shape";
      if (f.decision !== "granted" && f.decision !== "denied" && f.decision !== "unverified") return "bad-shape";
      const grantId = typeof f.grantId === "string" && ID.grant.test(f.grantId) ? f.grantId : null;
      return { t: "vault.decision", requestId: f.requestId, decision: f.decision, grantId };
    }
    case "vault.sealed": {
      if (typeof f.useId !== "string" || !ID.use.test(f.useId)) return "bad-shape";
      if (f.ok === true) {
        if (!b64urlExact(f.epk, 32) || !b64urlExact(f.nonce, 12) || !isB64url(f.box, 200_000)) return "bad-shape";
        const usesLeft: Record<string, number | null> = {};
        if (f.usesLeft && typeof f.usesLeft === "object") {
          for (const [k, v] of Object.entries(f.usesLeft as Record<string, unknown>)) {
            if (ID.grant.test(k) && (v === null || (isInt(v) && v >= 0))) usesLeft[k] = v as number | null;
          }
        }
        return { t: "vault.sealed", useId: f.useId, ok: true, epk: f.epk as string, nonce: f.nonce as string, box: f.box, usesLeft };
      }
      if (f.ok === false && SEALED_ERRORS.includes(f.error as SealedError)) return { t: "vault.sealed", useId: f.useId, ok: false, error: f.error as SealedError };
      return "bad-shape";
    }
    default: return "unknown-t";
  }
}

/** Kawałki bajtów → linie → ramki. Linia ponad limit odrzucana w całości, bez buforowania ponad limit. */
export class VaultFrameDecoder {
  private parts: Buffer[] = [];
  private size = 0;
  private discarding = false;

  constructor(private readonly onFrame: (f: VaultFrame) => void, private readonly onSkip: (why: VaultFrameSkip) => void = () => undefined) {}

  push(chunk: Buffer | string): void {
    let buf = typeof chunk === "string" ? Buffer.from(chunk, "utf8") : chunk;
    while (buf.length) {
      const nl = buf.indexOf(0x0a);
      const piece = nl === -1 ? buf : buf.subarray(0, nl);
      if (!this.discarding) {
        if (this.size + piece.length > LIMITS.frameLineMax) {
          this.discarding = true;
          this.parts = [];
          this.size = 0;
          this.onSkip("too-long");
        } else {
          this.parts.push(Buffer.from(piece));
          this.size += piece.length;
        }
      }
      if (nl === -1) break;
      if (!this.discarding) {
        const line = Buffer.concat(this.parts).toString("utf8").trim();
        // Linia mogła nieść klucz — bufor zerowany po parsowaniu.
        for (const p of this.parts) p.fill(0);
        this.parts = [];
        this.size = 0;
        if (line) {
          const r = parseVaultFrame(line);
          if (typeof r === "string") { if (r !== "other") this.onSkip(r); }
          else this.onFrame(r);
        }
      } else {
        this.discarding = false;
      }
      buf = buf.subarray(nl + 1);
    }
  }

  reset(): void { for (const p of this.parts) p.fill(0); this.parts = []; this.size = 0; this.discarding = false; }
}
