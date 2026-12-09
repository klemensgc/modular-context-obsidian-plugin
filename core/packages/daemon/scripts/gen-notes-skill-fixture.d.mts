// Typy dla testów TS (src/core/notes-skill.test.ts) — zmyślony zbiór promptów i pusty vault dla skilla modularos-notes.
export function generate(dir: string, opts?: { skill?: string; now?: number }): { root: string; prompts: string; vault: string; skillDir: string | null; count: number };
