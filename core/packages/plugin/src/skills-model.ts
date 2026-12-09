/** SKILLS w panelu: u góry 3 najczęściej używane skille w jednej linii,
 *  reszta pod „show N hidden”. „Najczęściej” = licznik uruchomień w data.json (`skillUsage`);
 *  dopóki liczniki są równe (np. zero danych), zostaje obecna kolejność. Czyste funkcje bez I/O. */

export const SKILLS_TOP_N = 3;
/** Limit wpisów licznika (data.json nie rośnie bez końca po usuniętych skillach). */
export const SKILL_USAGE_MAX_KEYS = 200;
const SKILL_ID_RE = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,79}$/;

export type SkillUsage = Record<string, number>;

/** Odczyt licznika z data.json: tylko poprawne identyfikatory i nieujemne liczby całkowite. */
export function normalizeSkillUsage(raw: unknown): SkillUsage {
  const out: SkillUsage = {};
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  let n = 0;
  for (const [id, v] of Object.entries(raw as Record<string, unknown>)) {
    if (n >= SKILL_USAGE_MAX_KEYS) break;
    if (!SKILL_ID_RE.test(id) || typeof v !== "number" || !Number.isFinite(v) || v <= 0) continue;
    out[id] = Math.floor(v);
    n++;
  }
  return out;
}

/** +1 dla uruchomionego skilla. Nowy obiekt; wejście bez zmian. */
export function bumpSkillUsage(usage: SkillUsage, id: string): SkillUsage {
  if (!SKILL_ID_RE.test(id)) return { ...usage };
  const next = { ...usage, [id]: (usage[id] ?? 0) + 1 };
  const keys = Object.keys(next);
  if (keys.length > SKILL_USAGE_MAX_KEYS) {
    // Wyrzuć najrzadziej używany (poza właśnie uruchomionym).
    const victim = keys.filter((k) => k !== id).sort((a, b) => next[a] - next[b])[0];
    if (victim) delete next[victim];
  }
  return next;
}

/** Podział na górę (≤ n) i resztę: malejąco po liczniku, remis = kolejność wejścia (sort stabilny). */
export function rankSkills<T extends { id: string }>(skills: T[], usage: SkillUsage, n = SKILLS_TOP_N): { top: T[]; rest: T[] } {
  const ranked = skills
    .map((s, i) => ({ s, i, c: usage[s.id] ?? 0 }))
    .sort((a, b) => b.c - a.c || a.i - b.i)
    .map((x) => x.s);
  const top = ranked.slice(0, Math.max(0, n));
  const topIds = new Set(top.map((s) => s.id));
  // Reszta w obecnej kolejności (nie po licznikach): lista pod „show N hidden” nie skacze.
  return { top, rest: skills.filter((s) => !topIds.has(s.id)) };
}

/** Etykieta w górnej linii (3 skille w 220 px): pierwsze słowo pełnej nazwy („Synthesise Files” →
 *  „Synthesise”, „Gmail + G-Suite” → „Gmail”). Pełna nazwa zostaje w podpowiedzi. Gdy pierwsze słowo
 *  jest za krótkie, żeby coś znaczyć (< 3 znaki), zostaje pełna nazwa (CSS i tak utnie „…”). */
export function shortSkillLabel(label: string): string {
  const full = (label ?? "").trim();
  const first = full.split(/\s+/)[0]?.replace(/[^\p{L}\p{N}]+$/u, "") ?? "";
  return Array.from(first).length >= 3 ? first : full;
}
