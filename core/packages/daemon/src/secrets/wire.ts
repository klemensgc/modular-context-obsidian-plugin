/** Sejf haseł (kontrakt sejfu v1, §2–§8): typy drutu, walidatory, limity i kody błędów.
 *
 *  Usługa jest kurierem: nigdy nie widzi jawnej wartości sekretu. Trzyma w pamięci lustro spisu (bez wartości),
 *  lustro dzierżaw, oczekujące prośby i liczniki. Jedynym autorytetem zgód są ramki aplikacji na stdin. */

export const WIRE_V = 1;

/** §7. Wartości w sekundach, o ile nie zaznaczono inaczej. */
export const LIMITS = {
  /** Najdłuższa dzierżawa (sufit twardy, niezależny od tego, co przyśle aplikacja). */
  maxGrantSec: 86_400,
  maxRecordsPerGrant: 8,
  pendingPerSubject: 3,
  pendingTotal: 12,
  requestLifeSec: 1_800,
  deniedCooldownSec: 600,
  newRequestsPerSubjectPerMin: 6,
  newRequestsTotalPerMin: 20,
  usesPerGrantPerMin: 120,
  readsPerSubjectPerMin: 30,
  burstDistinct: 5,
  burstWindowSec: 600,
  sealWaitMs: 5_000,
  longPollMaxSec: 25,
  bodyMax: 16 * 1024,
  frameLineMax: 256 * 1024,
  catalogMax: 1_000,
  reasonMax: 200,
  cmdMax: 64,
  /** Tolerancja czasu startu procesu podmiotu (usługa liczy go z `etime`). */
  startSkewSec: 3,
  /** Zdarzeń czekających na `ack` (nadmiar: najstarsze wypadają). */
  eventsMax: 200,
  /** Wspólny limit oczekujących użyć (każde żyje ≤ sealWaitMs). */
  usesInFlightMax: 32,
} as const;

export const ERROR_STATUS = {
  "bad-request": 400,
  "peer-unknown": 403,
  "agent-caller": 403,
  "no-grant": 403,
  "denied": 403,
  "denied-cooldown": 403,
  "not-available": 404,
  "unknown-request": 404,
  "reveal-never": 409,
  "grant-gone": 410,
  "rate-limited": 429,
  "too-many-pending": 429,
  "vault-unavailable": 503,
  "vault-paused": 503,
  "vault-busy": 503,
} as const;
export type SecretsError = keyof typeof ERROR_STATUS;

export const ID = {
  record: /^rec_[0-9a-f]{16}$/,
  request: /^req_[0-9a-f]{16}$/,
  grant: /^gr_[0-9a-f]{16}$/,
  use: /^use_[0-9a-f]{16}$/,
} as const;

export type RecordKind = "password" | "api-key" | "token" | "login" | "note";
export const RECORD_KINDS: readonly RecordKind[] = ["password", "api-key", "token", "login", "note"];

/** Pozycja lustra spisu — bez wartości. */
export interface CatalogItem {
  id: string;
  name: string;
  kind: RecordKind;
  fields: string[];
  labels: string[];
  reveal: "ask" | "never";
  maxTtl: number;
  opRefs: string[];
}

export interface GrantSubject {
  kind: "agent" | "human";
  agent: "claude" | "codex" | null;
  pid: number;
  startedAt: number;
  label: string | null;
}

export interface Grant {
  id: string;
  records: string[];
  scope: "agent" | "project";
  reveal: boolean;
  subject: GrantSubject;
  project: string | null;
  createdAt: number;
  expiresAt: number;
  maxUses: number | null;
  uses: number;
}

export type GrantReject = "too-long" | "bad-records" | "bad-scope" | "no-subject" | "no-project" | "bad-shape" | "expired-on-arrival";

export type SealedError = "grant-gone" | "subject-gone" | "paused" | "record-gone" | "read-failed";

export type VaultFrame =
  | { t: "vault.hello"; key: Buffer }
  | { t: "vault.catalog"; n: number; items: CatalogItem[]; truncated: boolean }
  | { t: "vault.grants"; n: number; state: "ready" | "paused"; grants: Grant[]; rejected: GrantReject[] }
  | { t: "vault.decision"; requestId: string; decision: "granted" | "denied" | "unverified"; grantId: string | null }
  | { t: "vault.sealed"; useId: string; ok: true; epk: string; nonce: string; box: string; usesLeft: Record<string, number | null> }
  | { t: "vault.sealed"; useId: string; ok: false; error: SealedError };

/** base64url bez wypełnienia o dokładnej długości w bajtach; inaczej null. */
export function b64urlExact(v: unknown, bytes: number): Buffer | null {
  if (typeof v !== "string" || !/^[A-Za-z0-9_-]+$/.test(v)) return null;
  const b = Buffer.from(v, "base64url");
  return b.length === bytes && b.toString("base64url") === v ? b : null;
}

/** Dowolny base64url (szyfrogram) z limitem długości napisu. */
export function isB64url(v: unknown, maxLen: number): v is string {
  return typeof v === "string" && v.length > 0 && v.length <= maxLen && /^[A-Za-z0-9_-]+$/.test(v);
}

/** Znaki sterujące, znaki kierunku tekstu i niewidoczne łączniki — tekst od agenta nie może udawać linii zaufanej. */
const UNSAFE = /[\p{Cc}\p{Cf}\u2028\u2029]/gu;

/** Tekst od agenta (`reason`, `cmd`): bez znaków sterujących i kierunku, przycięty, pusty → null. */
export function cleanText(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  const s = v.replace(UNSAFE, " ").replace(/\s+/g, " ").trim();
  if (!s) return null;
  return [...s].slice(0, max).join("");
}

export const isInt = (v: unknown): v is number => typeof v === "number" && Number.isSafeInteger(v);

const NAME = /^[A-Za-z_][A-Za-z0-9_.-]{0,127}$/;
export const isRecordName = (v: unknown): v is string => typeof v === "string" && NAME.test(v);
