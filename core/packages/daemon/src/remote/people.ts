/** Prośby od osób (Multiplayer) widziane z telefonu: pytanie do osoby i prośba do agenta, które czekają na decyzję
 *  na tym Macu. Telefon dostaje tylko imię osoby z tego Maca, rodzaj i czas do wygaśnięcia: nigdy tekst prośby,
 *  loginu, kodu klucza, nazwy projektu ani liczby próśb. Odpowiada się wyłącznie na Macu: strona telefonu nie ma
 *  żadnej drogi do zgody, odmowy ani odpowiedzi (żaden rodzaj koperty nie sięga Multiplayera).
 *
 *  Źródło (`PeopleSource`) podaje usługa Multiplayera; przy wyłączonym Multiplayerze albo `acceptRequests:false`
 *  zwraca pustą listę, więc telefon nie ma wtedy ani bloku, ani powiadomienia. */

export type PeopleAskKind = "question" | "agent";

/** Jedna czekająca rzecz od osoby (wejście z usługi Multiplayera). */
export interface PeopleAsk {
  /** Nieprzezroczysty identyfikator pary na tym Macu. */
  peerId: string;
  /** Etykieta osoby z tego Maca (surowa; czyści ją `personName`). */
  name: string;
  kind: PeopleAskKind;
  deliveredAt: number;
  /** Koniec czasu na decyzję (`decideBy`). */
  expiresAt: number;
  /** Ktoś na tym Macu otworzył już kartę (`seenAt`). */
  seen: boolean;
}

export type PeopleSource = () => readonly PeopleAsk[];

/** Wiersz bloku „<imię> asks …” w widoku telefonu: jedna osoba, jej najstarsza czekająca rzecz. */
export interface PhonePerson { peerId: string; name: string; kind: PeopleAskKind; expiresAt: number }

export const PERSON_NAME_MAX = 40;
export const PEOPLE_MAX = 8;
const PEER_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;

// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f-\u009f\u00ad\u061c\u180e\u200b-\u200f\u2028-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb]+/g;

/** Imię do tytułu powiadomienia i do strony: bez znaków sterujących i znaków zmiany kierunku pisma, białe znaki
 *  zwinięte, najwyżej 40 znaków; puste → „Someone”. */
export function personName(raw: unknown): string {
  const t = typeof raw === "string" ? raw.replace(CONTROL, " ").replace(/\s+/g, " ").trim() : "";
  const cps = [...t];
  return (cps.length > PERSON_NAME_MAX ? cps.slice(0, PERSON_NAME_MAX).join("").trimEnd() : t) || "Someone";
}

/** Czekające rzeczy, które telefon w ogóle bierze pod uwagę: znany kształt, przyszły termin. */
export function liveAsks(list: readonly PeopleAsk[] | null | undefined, now: number): PeopleAsk[] {
  const out: PeopleAsk[] = [];
  for (const a of list ?? []) {
    if (!a || typeof a.peerId !== "string" || !PEER_ID_RE.test(a.peerId)) continue;
    if (a.kind !== "question" && a.kind !== "agent") continue;
    if (typeof a.expiresAt !== "number" || !(a.expiresAt > now)) continue;
    out.push(a);
  }
  return out.sort((x, y) => (x.deliveredAt - y.deliveredAt) || (x.peerId < y.peerId ? -1 : x.peerId > y.peerId ? 1 : 0));
}

/** Blok telefonu: jedna pozycja na osobę (jej najstarsza czekająca rzecz), osoby od najdłużej czekającej. */
export function phonePeople(list: readonly PeopleAsk[] | null | undefined, now: number): PhonePerson[] {
  const seen = new Set<string>();
  const out: PhonePerson[] = [];
  for (const a of liveAsks(list, now)) {
    if (seen.has(a.peerId)) continue;
    seen.add(a.peerId);
    out.push({ peerId: a.peerId, name: personName(a.name), kind: a.kind, expiresAt: a.expiresAt });
    if (out.length >= PEOPLE_MAX) break;
  }
  return out;
}

/** Odczyt źródła odporny na wyjątek (usługa Multiplayera mogła się jeszcze nie podnieść). */
export function readPeople(src: PeopleSource | null | undefined): readonly PeopleAsk[] {
  if (!src) return [];
  try { return src() ?? []; } catch { return []; }
}
