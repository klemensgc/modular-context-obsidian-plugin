/** Multiplayer: replay protection. A nonce is remembered per key id until `expires + 60 s` and the set is written to
 *  `nonces.json`, so a request captured before a restart is still a replay after it. Expired nonces of every key go
 *  (a key with none left is forgotten), and at most `NONCE_KEYS_MAX` keys are remembered: past that a new key is
 *  refused, never a remembered one dropped (that would let its requests be replayed). The walk over every key runs at
 *  most once a second, so a sender who fills the limit cannot make each request walk the whole cache. */
import { join } from "node:path";
import { CLOCK_SKEW_S, FILES, NONCE_KEYS_MAX, NONCES_PER_KEY_MAX } from "./constants";
import { AtomicJsonFile, readJsonFile } from "./fsx";
import { isObj } from "./schema";

export class NonceCache {
  private byKey = new Map<string, Map<string, number>>();
  private readonly file: AtomicJsonFile;
  /** `keysMax`: tests use a small limit. */
  constructor(dir: string, private readonly now: () => number = Date.now, onError: (e: unknown) => void = () => undefined,
    private readonly keysMax = NONCE_KEYS_MAX) {
    this.file = new AtomicJsonFile(join(dir, FILES.nonces), onError);
  }

  async load(): Promise<void> {
    const raw = await readJsonFile(this.file.path, this.now);
    this.byKey.clear();
    if (!isObj(raw) || raw.v !== 1 || !isObj(raw.byKey)) return;
    const t = this.now();
    for (const [k, list] of Object.entries(raw.byKey)) {
      if (!Array.isArray(list)) continue;
      const m = new Map<string, number>();
      for (const e of list) if (Array.isArray(e) && typeof e[0] === "string" && typeof e[1] === "number" && e[1] > t) m.set(e[0], e[1]);
      if (m.size) this.byKey.set(k, m);
    }
  }

  /** true = new nonce (now remembered and persisted); false = replay, the key is flooding, or too many keys. */
  async accept(keyId: string, nonce: string, expiresS: number): Promise<boolean> {
    const t = this.now();
    this.sweep(t);
    let m = this.byKey.get(keyId);
    if (m) for (const [n, until] of m) if (until <= t) m.delete(n);
    if (m?.has(nonce)) return false;
    if (m && m.size >= NONCES_PER_KEY_MAX) return false;
    if (!m) {
      if (this.byKey.size >= this.keysMax) return false;
      m = new Map();
      this.byKey.set(keyId, m);
    }
    m.set(nonce, (expiresS + CLOCK_SKEW_S) * 1000);
    await this.file.write(() => this.snapshot());
    return true;
  }

  has(keyId: string, nonce: string): boolean { return this.byKey.get(keyId)?.has(nonce) ?? false; }
  /** Key ids remembered now (tests). */
  get keys(): number { return this.byKey.size; }

  /** Drops expired nonces of every key and keys left without any; the whole walk at most once a second, also at the
   *  key limit (a new key is then refused without a walk, so a full cache costs no more per request than a busy one). */
  private sweep(t: number): void {
    if (t < this.nextSweep) return;
    this.nextSweep = t + 1000;
    for (const [k, m] of this.byKey) {
      for (const [n, until] of m) if (until <= t) m.delete(n);
      if (!m.size) this.byKey.delete(k);
    }
  }
  private nextSweep = 0;
  flush(): Promise<void> { return this.file.flush(); }

  private snapshot(): unknown {
    const t = this.now();
    const byKey: Record<string, Array<[string, number]>> = {};
    for (const [k, m] of this.byKey) {
      const list = [...m].filter(([, u]) => u > t);
      if (list.length) byKey[k] = list;
    }
    return { v: 1, byKey };
  }
}
