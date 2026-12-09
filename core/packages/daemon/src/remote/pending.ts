/** WP-REMOTE (plan §5.3 `pending`, §6 „Logowanie passkeyem”): urządzenia czekające na zgodę na Macu.
 *
 *  Nowe urządzenie zalogowane passkeyem nie dostaje sesji od razu: trafia tutaj (`202 {pending}`), a aplikacja
 *  widzi je w `sync` → `pending` i pokazuje kod `words`. Zgoda nie ma ramki — aplikacja dopisuje urządzenie do
 *  rekordu (`approvedVia:"mac"`) i wysyła `remote.state`; odmowa = ramka `remote.deny {pendingId}`.
 *
 *  Zasady: wpis żyje 120 s; najwyżej 3 naraz; jeden na klucz podpisu (nowy zastępuje stary tego samego klucza).
 *  Wynik (approved / denied / expired) jest trzymany jeszcze 120 s, żeby telefon go odczytał. Każde odpytanie
 *  `POST /r/api/login/pending` niesie dowód kluczem urządzenia (`pendingProofString`). Wszystko tylko w pamięci;
 *  zamknięcie furtki czyści listę. */
import { randomBytes } from "node:crypto";
import { sameKey } from "./envelope";
import { pendingWords } from "./words";
import type { DeviceKind, JwkP256, RemoteState } from "./state-schema";

export const PENDING_TTL_MS = 120_000;
export const PENDING_MAX = 3;
/** Ile trzymamy rozstrzygnięty wpis, żeby telefon zdążył odczytać wynik. */
export const PENDING_KEEP_MS = 120_000;
export const PENDING_ID = /^pend_[0-9a-f]{16}$/;

export interface PendingDevice { id: string; name: string; kind: DeviceKind; signPub: JwkP256; ecdhPub: JwkP256 }

export type PendingPhase = "pending" | "approved" | "denied" | "expired";

export interface PendingEntry {
  id: string;
  device: PendingDevice;
  words: string;
  via: "passkey";
  createdAt: number;
  expiresAt: number;
  phase: PendingPhase;
  /** Kiedy wpis przestał czekać (do sprzątania). */
  settledAt: number | null;
}

/** Wpis w `sync` → `pending` (§5.3) — tylko czekające. */
export interface PendingSyncItem { id: string; device: PendingDevice; words: string; via: "passkey"; createdAt: number; expiresAt: number }

/** Napis dowodu przy odpytaniu: `mo-remote-pending-v1\n<mac.id>\n<pendingId>`. */
export function pendingProofString(macId: string, pendingId: string): string {
  return `mo-remote-pending-v1\n${macId}\n${pendingId}`;
}

export class PendingDevices {
  private entries: PendingEntry[] = [];
  constructor(private readonly now: () => number = Date.now) {}

  /** Nowy wpis albo null, gdy już 3 czekają (inny klucz). Ten sam klucz zastępuje stary wpis. */
  add(device: PendingDevice): PendingEntry | null {
    const now = this.now();
    this.prune(now);
    this.entries = this.entries.filter((e) => !(e.phase === "pending" && sameKey(e.device.signPub, device.signPub)));
    if (this.waiting(now).length >= PENDING_MAX) return null;
    const id = `pend_${randomBytes(8).toString("hex")}`;
    const e: PendingEntry = { id, device: structuredClone(device), words: pendingWords(id, device.signPub), via: "passkey",
      createdAt: now, expiresAt: now + PENDING_TTL_MS, phase: "pending", settledAt: null };
    this.entries.push(e);
    return e;
  }

  get(id: string): PendingEntry | null {
    this.prune(this.now());
    return this.entries.find((e) => e.id === id) ?? null;
  }

  /** Ramka `remote.deny`. true = był taki czekający wpis. */
  deny(id: string): boolean {
    const now = this.now();
    this.prune(now);
    const e = this.entries.find((x) => x.id === id && x.phase === "pending");
    if (!e) return false;
    e.phase = "denied";
    e.settledAt = now;
    return true;
  }

  /** Nowy stan od aplikacji: urządzenie z tym id i tym kluczem, nieodwołane → zgoda. Zwraca zatwierdzone. */
  reconcile(state: Readonly<RemoteState> | null): PendingEntry[] {
    const now = this.now();
    this.prune(now);
    const out: PendingEntry[] = [];
    if (!state) return out;
    for (const e of this.entries) {
      if (e.phase !== "pending") continue;
      const d = state.devices.find((x) => x.id === e.device.id && sameKey(x.signPub, e.device.signPub));
      if (!d) continue;
      e.phase = d.revokedAt === null ? "approved" : "denied";
      e.settledAt = now;
      out.push(e);
    }
    return out;
  }

  /** Czekające (do `sync`). */
  syncList(): PendingSyncItem[] {
    return this.waiting(this.now()).map((e) => ({ id: e.id, device: structuredClone(e.device), words: e.words, via: e.via,
      createdAt: e.createdAt, expiresAt: e.expiresAt }));
  }

  clear(): void { this.entries = []; }
  get size(): number { return this.entries.length; }

  private waiting(now: number): PendingEntry[] {
    return this.entries.filter((e) => e.phase === "pending" && e.expiresAt > now);
  }

  private prune(now: number): void {
    for (const e of this.entries) {
      if (e.phase === "pending" && e.expiresAt <= now) { e.phase = "expired"; e.settledAt = e.expiresAt; }
    }
    this.entries = this.entries.filter((e) => e.settledAt === null || now - e.settledAt < PENDING_KEEP_MS);
  }
}
