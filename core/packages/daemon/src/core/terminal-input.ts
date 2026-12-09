import type { ProcTable } from "../proc-table";

// Czysta logika edytora (bez node:*) żyje w @mc/shared; re-eksport utrzymuje dotychczasowe importy.
export { hasSingleLineClaudeInput, sendAtVerifiedPrompt } from "@mc/shared";

/** Read live ancestry instead of the UI's cached host lookup. A persisted
 * session id (or a shell that also uses ❯) is not proof that Claude still owns it.
 * Krok 11: `parentOf` jest wymagany — źródłem jest migawka ProcTable (tableDescendant),
 * nigdy synchroniczny `ps`. */
export function isLiveProcessDescendant(pid: number, ancestor: number, parentOf: (p: number) => number): boolean {
  if (!Number.isInteger(pid) || pid <= 1 || !Number.isInteger(ancestor) || ancestor <= 1 || pid === ancestor) return false;
  const visited = new Set<number>();
  try {
    for (let depth = 0; depth < 14 && pid > 1 && !visited.has(pid); depth++) {
      visited.add(pid);
      pid = parentOf(pid);
      if (pid === ancestor) return true;
      if (!Number.isInteger(pid)) return false;
    }
  } catch {}
  return false;
}

/** Bramka potomków na ProcTable (przeniesiona z daemon.ts): tabela nieświeża (starsza niż
 *  freshMs) albo po błędzie `ps` = fail closed; pid nieznany w migawce = false. Świeżość przed
 *  wysyłką zapewnia refreshProcs wołające refresh() tuż przed bramką. */
export function tableDescendant(
  getTable: () => Pick<ProcTable, "ok" | "updatedAt" | "get"> | undefined,
  now: () => number,
  freshMs = 3000,
): (pid: number, ancestor: number) => boolean {
  return (pid: number, ancestor: number): boolean => {
    const table = getTable();
    if (!table || !table.ok || now() - table.updatedAt > freshMs) return false;
    return isLiveProcessDescendant(pid, ancestor, (p) => {
      const info = table.get(p);
      if (!info) throw new Error("unknown pid");
      return info.ppid;
    });
  };
}
