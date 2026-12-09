/** Agent Gallery (projekt §4.1, plan 1B krok 1): maskowanie danych osobowych przed wysłaniem tekstu do modelu i przed
 *  podglądem. Uzupełnia `maskText` (sekrety, `journal-mask.ts`) — oba wołane razem przez `maskAll`.
 *
 *  Zamiany: e-mail → `[email]`, telefon (PL 9 cyfr, +48, międzynarodowy +CC) → `[phone]`, PESEL (z sumą kontrolną) i NIP
 *  (z sumą kontrolną) → `[id]`, IBAN (mod 97) → `[account]`, numer karty 13–19 cyfr (Luhn) → `[card]`.
 *  Ostrożnie z fałszywymi trafieniami: PESEL/NIP/karta tylko przy poprawnej sumie, telefon tylko w typowych układach
 *  cyfr (hash commita, numer wersji, data nie są maskowane). Czysta funkcja, bez stanu. */
import { maskText } from "./journal-mask";

export type PiiKind = "email" | "phone" | "id" | "account" | "card";
export interface PiiCounts { email: number; phone: number; id: number; account: number; card: number }

const digits = (s: string) => s.replace(/\D/g, "");

export function peselValid(s: string): boolean {
  const d = digits(s);
  if (d.length !== 11) return false;
  const w = [1, 3, 7, 9, 1, 3, 7, 9, 1, 3];
  let sum = 0;
  for (let i = 0; i < 10; i++) sum += w[i]! * Number(d[i]);
  const month = Number(d.slice(2, 4)) % 20;
  if (month < 1 || month > 12) return false;
  return (10 - (sum % 10)) % 10 === Number(d[10]);
}

export function nipValid(s: string): boolean {
  const d = digits(s);
  if (d.length !== 10) return false;
  const w = [6, 5, 7, 2, 3, 4, 5, 6, 7];
  let sum = 0;
  for (let i = 0; i < 9; i++) sum += w[i]! * Number(d[i]);
  const c = sum % 11;
  return c !== 10 && c === Number(d[9]);
}

export function luhnValid(s: string): boolean {
  const d = digits(s);
  if (d.length < 13 || d.length > 19 || /^(\d)\1+$/.test(d)) return false;
  let sum = 0;
  for (let i = 0; i < d.length; i++) {
    let n = Number(d[d.length - 1 - i]);
    if (i % 2 === 1) { n *= 2; if (n > 9) n -= 9; }
    sum += n;
  }
  return sum % 10 === 0;
}

export function ibanValid(s: string): boolean {
  const t = s.replace(/\s/g, "").toUpperCase();
  if (!/^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$/.test(t)) return false;
  const r = t.slice(4) + t.slice(0, 4);
  let rem = 0;
  for (const ch of r) {
    const v = /\d/.test(ch) ? ch : String(ch.charCodeAt(0) - 55);
    for (const c of v) rem = (rem * 10 + Number(c)) % 97;
  }
  return rem === 1;
}

interface Rule { kind: PiiKind; re: RegExp; ok?: (m: string) => boolean }

/** Kolejność: e-mail, IBAN, karta, PESEL, NIP, telefon (dłuższe ciągi cyfr przed krótszymi). */
const RULES: Rule[] = [
  { kind: "email", re: /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b/g },
  { kind: "account", re: /\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b/g, ok: ibanValid },
  // Polski rachunek bez prefiksu kraju: 26 cyfr (z odstępami po 4) — sprawdzany jak IBAN z PL.
  { kind: "account", re: /(?<![\d-])\d{2}(?:[ ]?\d{4}){6}(?![\d-])/g, ok: (m) => ibanValid("PL" + digits(m)) },
  { kind: "card", re: /(?<![\d-])\d(?:[ -]?\d){12,18}(?![\d-])/g, ok: luhnValid },
  { kind: "id", re: /(?<![\d-])\d{11}(?![\d-])/g, ok: peselValid },
  { kind: "id", re: /(?<![\d-])(?:\d{3}-\d{3}-\d{2}-\d{2}|\d{3}-\d{2}-\d{2}-\d{3}|\d{10})(?![\d-])/g, ok: nipValid },
  { kind: "phone", re: /(?<![\w+])\+\d{1,3}[ .-]?(?:\(?\d{1,4}\)?[ .-]?){2,4}\d{2,4}(?![\w])/g, ok: (m) => { const n = digits(m).length; return n >= 8 && n <= 15; } },
  { kind: "phone", re: /(?<![\w.:/-])(?:\(?0?\d{2}\)?[ -]?)?\d{3}[ -]\d{3}[ -]\d{3}(?![\w:/-]|\.\d)/g },
  { kind: "phone", re: /(?<![\w.:/#-])[4-8]\d{8}(?![\w:/-]|\.\d)/g },
];

/** Tekst po maskowaniu danych osobowych i liczba zamian per rodzaj. */
export function maskPiiCount(text: unknown): { text: string; counts: PiiCounts } {
  const counts: PiiCounts = { email: 0, phone: 0, id: 0, account: 0, card: 0 };
  if (typeof text !== "string" || !text) return { text: "", counts };
  let out = text;
  for (const r of RULES) {
    out = out.replace(r.re, (m) => { if (r.ok && !r.ok(m)) return m; counts[r.kind]++; return `[${r.kind}]`; });
  }
  return { text: out, counts };
}

export function maskPii(text: unknown): string { return maskPiiCount(text).text; }

/** Sekrety (`maskText`) i dane osobowe (`maskPii`) — kolejność: najpierw sekrety (dłuższe wzorce). */
export function maskAll(text: unknown): string { return maskPii(maskText(text)); }
