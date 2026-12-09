// Typy dla testów TS (src/core/glauka-prompts.test.ts) — generator zmyślonych sesji.
export const SECRETS: Record<string, string>;
export interface GaleriaExpected {
  prompts: number; commands: number; duplicatesByText: number; privateExcluded: number; privatePath: string;
  projects: Record<string, string>; secrets: string[]; injected: string[]; bigHumans: number; texts: string[];
}
export function generate(root: string, opts?: { now?: number; bigMb?: number }): { home: string; claude: string; codex: string; expected: GaleriaExpected };
