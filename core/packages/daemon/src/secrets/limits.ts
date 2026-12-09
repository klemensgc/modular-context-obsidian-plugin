/** Sejf: liczniki okienkowe (kontrakt sejfu §7). Zegar wstrzykiwany (ms, monotoniczny), pamięć ograniczona. */

export class WindowCounter {
  private readonly hits = new Map<string, number[]>();

  constructor(private readonly limit: number, private readonly windowMs: number, private readonly now: () => number, private readonly maxKeys = 4096) {}

  /** Czy klucz ma jeszcze miejsce; przy `take` zużywa jedno. Zwraca sekundy do zwolnienia (0 = wolno). */
  take(key: string): number {
    const wait = this.peek(key);
    if (wait > 0) return wait;
    const t = this.now();
    const arr = this.hits.get(key) ?? [];
    arr.push(t);
    this.hits.delete(key);
    this.hits.set(key, arr);
    while (this.hits.size > this.maxKeys) this.hits.delete(this.hits.keys().next().value!);
    return 0;
  }

  peek(key: string): number {
    const t = this.now();
    const arr = (this.hits.get(key) ?? []).filter((x) => t - x < this.windowMs);
    if (arr.length) this.hits.set(key, arr); else this.hits.delete(key);
    if (arr.length < this.limit) return 0;
    return Math.max(1, Math.ceil((arr[0] + this.windowMs - t) / 1000));
  }

  clear(): void { this.hits.clear(); }
}
