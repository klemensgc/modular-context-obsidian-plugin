/** Kolejka szkiców Glauki: widoczny jest najwyżej jeden szkic, szkice dla innych agentów czekają FIFO (najwyżej
 *  `DRAFT_QUEUE_MAX`). Czyste funkcje bez zegara, bez I/O i bez mutacji pozycji: usługa (`GlaukaDrafts`) trzyma stan
 *  i woła je przy każdym przyjściu szkicu, wysyłce, odrzuceniu i sprawdzeniu aktualności.
 *
 *  - Przyjście (`queueArrive`): bez widocznego szkicu nowy staje się widoczny. Szkic, który przyszedł sam (odpowiedź
 *    rozmowy), staje na końcu kolejki i nie zmienia widocznego. Szkic zamówiony gestem w tej chwili (Look, doradca:
 *    karta pokazuje już „Looking…”) bierze miejsce widocznego, a poprzedni widoczny wraca na początek kolejki; gdy
 *    widoczny właśnie się wysyła, nowy staje na początku kolejki. Ponad limit wypada najstarszy czekający (`overflow`).
 *  - Ten sam agent: `queueFind` wskazuje jego pozycję (widoczną albo w kolejce); usługa dokłada tam wersję albo
 *    podmienia szkic w miejscu (`queueReplace`), nigdy nie tworzy drugiej pozycji.
 *  - Odejście widocznego (`queueLeave`: wysłany, odrzucony, skopiowany, wygasły): najpierw wypadają nieaktualne
 *    czekające, potem pierwszy z kolejki staje się widoczny (`shown`).
 *  - Aktualność (`queuePrune`, `queueStale`): czekający szkic wypada, gdy sesja agenta się skończyła, agent ma inną
 *    sesję albo dostał nową turę po ustawieniu szkicu w kolejce (sam człowiek napisał do agenta albo agent już nie
 *    czeka). */

export const DRAFT_QUEUE_MAX = 5;
/** Tolerancja zegara między chwilą ustawienia w kolejce a zdarzeniami z pliku sesji (ms). */
export const DRAFT_QUEUE_SLACK_MS = 2_000;

export type QueueDropWhy = "overflow" | "gone" | "session" | "busy" | "replaced";

export interface QueueItem {
  id: string;
  /** Adresat szkicu (klucz pozycji); null = szkic bez adresata, nigdy nie łączony z innym. */
  agent: string | null;
}

export interface DraftQueue<T extends QueueItem> {
  readonly visible: T | null;
  readonly waiting: readonly T[];
}

export interface QueueDrop<T> { item: T; why: QueueDropWhy }

export function emptyQueue<T extends QueueItem>(): DraftQueue<T> { return { visible: null, waiting: [] }; }

/** Pozycja szkicu dla agenta (widoczna albo w kolejce); null = nigdzie albo `agent` null. */
export function queueFind<T extends QueueItem>(q: DraftQueue<T>, agent: string | null): { where: "visible" | "waiting"; item: T } | null {
  if (agent === null) return null;
  if (q.visible && q.visible.agent === agent) return { where: "visible", item: q.visible };
  const w = q.waiting.find((x) => x.agent === agent);
  return w ? { where: "waiting", item: w } : null;
}

/** Nowy szkic do kolejki. `take` = zamówiony gestem w tej chwili; `hold` = widoczny właśnie się wysyła (nie ustępuje). */
export function queueArrive<T extends QueueItem>(q: DraftQueue<T>, item: T, o: { take: boolean; hold: boolean; max?: number }):
  { queue: DraftQueue<T>; where: "visible" | "waiting"; dropped: QueueDrop<T>[] } {
  const max = Math.max(0, o.max ?? DRAFT_QUEUE_MAX);
  if (!q.visible) return { queue: { visible: item, waiting: [...q.waiting] }, where: "visible", dropped: [] };
  let visible: T = q.visible;
  let waiting: T[];
  let where: "visible" | "waiting";
  if (o.take && !o.hold) { waiting = [q.visible, ...q.waiting]; visible = item; where = "visible"; }
  else if (o.take) { waiting = [item, ...q.waiting]; where = "waiting"; }
  else { waiting = [...q.waiting, item]; where = "waiting"; }
  const dropped: QueueDrop<T>[] = [];
  // Ponad limit wypada najstarszy czekający, nigdy szkic, który właśnie przyszedł.
  while (waiting.length > Math.max(max, 1)) {
    const i = waiting[0] === item ? 1 : 0;
    dropped.push({ item: waiting.splice(i, 1)[0], why: "overflow" });
  }
  return { queue: { visible, waiting }, where, dropped };
}

/** Podmiana szkicu w miejscu (ten sam agent, nowy szkic): pozycja zostaje, stary szkic wypada jako `replaced`. */
export function queueReplace<T extends QueueItem>(q: DraftQueue<T>, oldId: string, item: T): { queue: DraftQueue<T>; dropped: QueueDrop<T>[] } {
  if (q.visible?.id === oldId) return { queue: { visible: item, waiting: [...q.waiting] }, dropped: [{ item: q.visible, why: "replaced" }] };
  const i = q.waiting.findIndex((x) => x.id === oldId);
  if (i < 0) return { queue: q, dropped: [] };
  const waiting = [...q.waiting];
  const [old] = waiting.splice(i, 1, item);
  return { queue: { visible: q.visible, waiting }, dropped: [{ item: old, why: "replaced" }] };
}

/** Usuwa z kolejki szkic czekający (np. zastąpiony szkicem zamówionym gestem); widocznego nie rusza. */
export function queueRemove<T extends QueueItem>(q: DraftQueue<T>, id: string, why: QueueDropWhy): { queue: DraftQueue<T>; dropped: QueueDrop<T>[] } {
  const hit = q.waiting.find((x) => x.id === id);
  if (!hit) return { queue: q, dropped: [] };
  return { queue: { visible: q.visible, waiting: q.waiting.filter((x) => x !== hit) }, dropped: [{ item: hit, why }] };
}

/** Nieaktualne czekające wypadają; widoczny zostaje (jego aktualność sprawdza wysyłka). */
export function queuePrune<T extends QueueItem>(q: DraftQueue<T>, stale: (item: T) => QueueDropWhy | null): { queue: DraftQueue<T>; dropped: QueueDrop<T>[] } {
  const dropped: QueueDrop<T>[] = [];
  const waiting = q.waiting.filter((x) => { const why = stale(x); if (why) dropped.push({ item: x, why }); return !why; });
  return dropped.length ? { queue: { visible: q.visible, waiting }, dropped } : { queue: q, dropped };
}

/** Widoczny odchodzi (wysłany, odrzucony, skopiowany, wygasły): pierwszy aktualny z kolejki staje się widoczny. Inny `id`
 *  niż widoczny = nic się nie dzieje (stara karta nie zamyka nowszej). */
export function queueLeave<T extends QueueItem>(q: DraftQueue<T>, id: string, stale: (item: T) => QueueDropWhy | null):
  { queue: DraftQueue<T>; shown: T | null; dropped: QueueDrop<T>[] } {
  if (!q.visible || q.visible.id !== id) return { queue: q, shown: null, dropped: [] };
  const p = queuePrune({ visible: null, waiting: q.waiting }, stale);
  const [shown = null, ...rest] = p.queue.waiting;
  return { queue: { visible: shown, waiting: rest }, shown, dropped: p.dropped };
}

/** Co wiadomo o czekającym szkicu w chwili ustawienia w kolejce. */
export interface QueueMark { session: string | null; queuedAt: number; working: boolean }
/** Pola wiersza agenta, które rozstrzygają o aktualności. */
export interface QueueAgentView {
  sessionId?: string | null; group: string; elapsedMs: number | null; closed?: boolean; empty?: boolean; activity?: number[];
}

/** Czy czekający szkic jest nieaktualny: `gone` (agenta nie ma na liście albo sesja zamknięta), `session` (inna sesja),
 *  `busy` (agent dostał nową turę po ustawieniu szkicu: pracuje, choć wtedy czekał, jego tura zaczęła się później, albo
 *  w pliku sesji czekającego agenta pojawiło się nowe zdarzenie). null = aktualny. */
export function queueStale(m: QueueMark, a: QueueAgentView | undefined, now: number): QueueDropWhy | null {
  if (!a || a.closed || a.empty) return "gone";
  if ((a.sessionId ?? null) !== m.session) return "session";
  if (a.group === "working") {
    if (!m.working) return "busy";
    if (a.elapsedMs !== null && now - a.elapsedMs > m.queuedAt + DRAFT_QUEUE_SLACK_MS) return "busy";
    return null;
  }
  if (!m.working) {
    const last = Math.max(0, ...(a.activity ?? []).filter((t) => Number.isFinite(t)));
    if (last > m.queuedAt + DRAFT_QUEUE_SLACK_MS) return "busy";
  }
  return null;
}
