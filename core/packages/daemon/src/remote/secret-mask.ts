/** Telefon, krok 1 (kontrakt §1): maskowanie sekretów w każdym tekście, który furtka wysyła na telefon.
 *
 *  Jedno źródło reguł: `core/journal-mask.ts` (lista utwardzana w przeglądach Glauki). Ten moduł dodaje tylko to, czego
 *  potrzebuje strona: obcięcie wejścia do `MASK_INPUT_MAX`, licznik trafień (`hits`, `strong`) i tryb `weak:false`
 *  dla polecenia do zatwierdzenia (bez reguł słabych hex/base64, żeby pełny skrót commita był widoczny).
 *  Brakujące u Glauki postacie dopisuje się DO journal-mask.ts, nie tutaj. Zamiana: `[redacted:<rodzaj>]`. */
import { maskWithRules } from "../core/journal-mask";

export const MASK_INPUT_MAX = 64 * 1024;

export interface MaskResult { text: string; hits: number; strong: number }

/** Maskuje sekrety. `weak:false` = tylko reguły silne (polecenie do zatwierdzenia). */
export function maskSecrets(raw: unknown, opts: { weak?: boolean } = {}): MaskResult {
  if (typeof raw !== "string" || !raw) return { text: typeof raw === "string" ? raw : "", hits: 0, strong: 0 };
  const text = raw.length > MASK_INPUT_MAX ? raw.slice(0, MASK_INPUT_MAX) : raw;
  const r = maskWithRules(text, { weak: opts.weak });
  return { text: r.text, hits: r.strong + r.weak, strong: r.strong };
}

/** Skrót: tekst po wszystkich regułach. */
export function maskText(text: unknown): string {
  return maskSecrets(text).text;
}
