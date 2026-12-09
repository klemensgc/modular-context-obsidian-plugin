/** WP-REMOTE (plan §5.2–§5.4): autorytet zdalnego dostępu w usłudze — WYŁĄCZNIE w pamięci.
 *
 *  Źródło prawdy to rekord w pęku kluczy aplikacji; usługa dostaje go ramką `remote.state` (rura stdin, której
 *  koniec zapisu ma tylko aplikacja) i niczego nie zapisuje ani nie czyta z dysku — agent z prawem zapisu do
 *  `~/.modular-context/dock` nic tu nie zmieni.
 *
 *  Zmiany powstałe w usłudze (nowe urządzenie po logowaniu hasłem, wylogowanie, blokada…) to operacje `ops`
 *  z rosnącym `n`: nakładane od razu na widok w pamięci (logowanie działa bez czekania na aplikację), trzymane
 *  do potwierdzenia przez `state.ack`, po każdym nowym `remote.state` nakładane ponownie na świeży stan.
 *  Aplikacja odbiera je z `GET /api/remote/sync`: `{payload, mac}`, mac = HMAC-SHA256(supKey, bajty UTF-8 payload).
 *
 *  Licznik `n` startuje od `max(ack)` widzianego w stanie: aplikacja pomija `n ≤ record.ack`, a `ack` przeżywa
 *  restart usługi, więc numeracja nie może zaczynać się od 1 po restarcie. */
import { createHmac } from "node:crypto";
import { cloneState, type RemoteDevice, type RemotePasskey, type RemotePushSub, type RemoteState } from "./state-schema";

export type RemoteOpBody =
  | { op: "device.add"; device: RemoteDevice }
  | { op: "device.touch"; id: string; lastSeenAt: number; seq: number }
  | { op: "device.signout"; id: string; validAfter: number }
  | { op: "passkey.add"; passkey: RemotePasskey }
  | { op: "passkey.count"; id: string; signCount: number }
  | { op: "push.vapid"; vapid: { pub: string; priv: string } }
  | { op: "push.sub"; sub: RemotePushSub }
  | { op: "push.unsub"; deviceId: string }
  | { op: "auth.lock"; at: number };
export type RemoteOp = RemoteOpBody & { n: number };

/** Najwyżej tyle niepotwierdzonych operacji (aplikacja nie odpytuje → nie rośniemy bez końca). */
export const MAX_PENDING_OPS = 256;

export type AuthorityPhase = "no-supervisor" | "bad-state" | "off" | "on";

export interface SyncStatus { [k: string]: unknown }

function applyOp(s: RemoteState, o: RemoteOpBody): void {
  switch (o.op) {
    case "device.add": {
      // Rekord aplikacji wygrywa: urządzenie, które już jest w stanie (np. odwołane na Macu), nie jest nadpisywane.
      if (!s.devices.some((d) => d.id === o.device.id)) s.devices.push(structuredClone(o.device));
      return;
    }
    case "device.touch": {
      const d = s.devices.find((x) => x.id === o.id);
      if (d) { d.lastSeenAt = Math.max(d.lastSeenAt, o.lastSeenAt); d.seq = Math.max(d.seq, o.seq); }
      return;
    }
    case "device.signout": {
      const d = s.devices.find((x) => x.id === o.id);
      if (d) d.validAfter = Math.max(d.validAfter, o.validAfter);
      return;
    }
    case "passkey.add":
      if (!s.account.passkeys.some((p) => p.id === o.passkey.id)) s.account.passkeys.push(structuredClone(o.passkey));
      return;
    case "passkey.count": {
      const p = s.account.passkeys.find((x) => x.id === o.id);
      if (p) p.signCount = Math.max(p.signCount, o.signCount);
      return;
    }
    case "push.vapid":
      s.push.vapid ??= { ...o.vapid };
      return;
    case "push.sub":
      s.push.subs = s.push.subs.filter((x) => x.deviceId !== o.sub.deviceId).concat([{ ...o.sub }]);
      return;
    case "push.unsub":
      s.push.subs = s.push.subs.filter((x) => x.deviceId !== o.deviceId);
      return;
    case "auth.lock":
      s.account.lock ??= { at: o.at, reason: "too-many-failures" };
      return;
  }
}

export interface RemoteAuthorityOptions {
  now?: () => number;
}

export class RemoteAuthority {
  private supKey: Buffer | null = null;
  /** Ostatni stan od aplikacji (po walidacji); null = brak albo wyłączony (sekrety wymazane). */
  private base: RemoteState | null = null;
  /** base + niepotwierdzone ops. */
  private view: RemoteState | null = null;
  private ops: RemoteOp[] = [];
  private counter = 0;
  private bad = false;
  private stateSeen = false;
  private readonly listeners = new Set<() => void>();
  private readonly now: () => number;

  constructor(opts: RemoteAuthorityOptions = {}) {
    this.now = opts.now ?? Date.now;
  }

  // ── Ramki nadzorcy ──

  hello(supKey: Buffer): boolean {
    if (this.supKey) return false;
    this.supKey = Buffer.from(supKey);
    this.emit();
    return true;
  }

  /** Pełna podmiana stanu. `bad` = ramka przyszła, ale stan nie przeszedł walidacji. */
  setState(state: RemoteState | null, bad = false): void {
    this.stateSeen = true;
    this.bad = bad;
    if (bad || !state || !state.enabled) {
      // Wyłączenie / zły stan: wymazanie z pamięci (klucz sesji, weryfikator, urządzenia, niepotwierdzone ops).
      if (state) this.counter = Math.max(this.counter, state.ack);
      this.base = null;
      this.view = null;
      this.ops = [];
      this.emit();
      return;
    }
    this.counter = Math.max(this.counter, state.ack);
    this.base = cloneState(state);
    this.ops = this.ops.filter((o) => o.n > state.ack);
    this.rebuild();
    this.emit();
  }

  // ── Odczyt ──

  get phase(): AuthorityPhase {
    if (!this.supKey) return "no-supervisor";
    if (this.bad) return "bad-state";
    return this.view ? "on" : "off";
  }
  get hasSupervisor(): boolean { return !!this.supKey; }
  get stateReceived(): boolean { return this.stateSeen; }
  /** Bieżący stan z nałożonymi operacjami (tylko do odczytu — nie modyfikować). */
  get state(): Readonly<RemoteState> | null { return this.view; }
  get pendingOps(): readonly RemoteOp[] { return this.ops; }

  onChange(fn: () => void): () => void {
    this.listeners.add(fn);
    return () => { this.listeners.delete(fn); };
  }

  // ── Operacje usługi ──

  /** Nakłada operację od razu i trzyma ją do `ack`. Bez stanu (wyłączony) — nic (null). */
  addOp(op: RemoteOpBody): RemoteOp | null {
    if (!this.view) return null;
    // device.touch: najnowszy na urządzenie wystarcza — starszy wypada (kolejka nie puchnie).
    if (op.op === "device.touch") this.ops = this.ops.filter((o) => !(o.op === "device.touch" && o.id === op.id));
    const full = { ...structuredClone(op), n: ++this.counter } as RemoteOp;
    this.ops.push(full);
    if (this.ops.length > MAX_PENDING_OPS) {
      // Najstarsze touch odpadają pierwsze; reszta (urządzenia, blokada) zostaje.
      const i = this.ops.findIndex((o) => o.op === "device.touch");
      this.ops.splice(i >= 0 ? i : 0, 1);
    }
    applyOp(this.view, op);
    this.emit();
    return full;
  }

  /** Ładunek `GET /api/remote/sync`; null bez nadzorcy (brak `supKey`). `pending` = czekające urządzenia z furtki (§5.3). */
  syncPayload(nonce: string, status: SyncStatus = {}, pending: readonly unknown[] = []): { payload: string; mac: string } | null {
    if (!this.supKey) return null;
    const payload = JSON.stringify({ v: 1, nonce, at: this.now(), rev: this.base?.rev ?? null, status, pending, ops: this.ops });
    return { payload, mac: syncMac(this.supKey, payload) };
  }

  /** Wymazanie wszystkiego (koniec usługi). */
  wipe(): void {
    this.supKey?.fill(0);
    this.supKey = null;
    this.base = null;
    this.view = null;
    this.ops = [];
    this.emit();
  }

  private rebuild(): void {
    if (!this.base) { this.view = null; return; }
    const v = cloneState(this.base);
    for (const o of this.ops) applyOp(v, o);
    this.view = v;
  }

  private emit(): void {
    for (const fn of [...this.listeners]) { try { fn(); } catch { /* słuchacz nie psuje autorytetu */ } }
  }
}

/** HMAC-SHA256(supKey, bajty UTF-8 payload) w b64url (§5.3, wektor §5.4). */
export function syncMac(supKey: Buffer, payload: string): string {
  return createHmac("sha256", supKey).update(Buffer.from(payload, "utf8")).digest("base64url");
}
