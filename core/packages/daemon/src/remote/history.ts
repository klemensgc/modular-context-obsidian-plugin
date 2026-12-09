/** Telefon, krok 1 (kontrakt §4): `history.get` — zakończone sesje z rejestru tablicy (7 dni, ≤ 500 rekordów).
 *  Tylko sesje interaktywne Claude, bez schowanych gestem (`archived`) i bez tych, które znów żyją (to filtruje
 *  rejestr). Ustawienie tablicy „Show closed sessions” nie ma wpływu. Kolejność: `endedAt` malejąco, remis po `id`.
 *  Kursor `h1.<endedAt>.<8 hex SHA-256 sid>`. Bez treści rozmowy i bez ścieżek; `name` i `line` po maskowaniu. */
import { createHash } from "node:crypto";
import type { DockAgent } from "../core/dock-server";
import { maskText } from "./secret-mask";
import { cleanLine, LINE_MAX } from "./slim";

export const HISTORY_LIMIT_DEFAULT = 10;
export const HISTORY_LIMIT_MAX = 30;
const CURSOR_RE = /^h1\.(\d{1,15})\.([0-9a-f]{8})$/;

export interface HistoryRow {
  id: string; name: string; line: string; provider: "claude"; where: string; project: string | null; model: string;
  endedAt: number; lastActive: number | null; transcript: boolean;
}
export interface HistoryPage { sessions: HistoryRow[]; total: number; next: string | null }

const sidHash = (sid: string) => createHash("sha256").update(sid).digest("hex").slice(0, 8);

/** Wiersze, które pokazuje historia (bez sortowania). */
export function historyRows(closed: readonly DockAgent[]): DockAgent[] {
  return closed.filter((a) => a.closed === true && a.kind !== "background" && (a.provider ?? "claude") === "claude"
    && typeof a.sessionId === "string" && typeof a.closedAt === "number" && (a as { archived?: boolean }).archived !== true);
}

const order = (a: DockAgent, b: DockAgent) => (b.closedAt! - a.closedAt!) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

export class BadCursor extends Error {}

export function historyPage(closed: readonly DockAgent[], body: { before?: unknown; limit?: unknown }): HistoryPage {
  const limit = body.limit === undefined ? HISTORY_LIMIT_DEFAULT : body.limit;
  if (typeof limit !== "number" || !Number.isInteger(limit) || limit < 1 || limit > HISTORY_LIMIT_MAX) throw new BadCursor();
  let rows = historyRows(closed).sort(order);
  const total = rows.length;
  if (body.before !== undefined && body.before !== null) {
    const m = typeof body.before === "string" ? CURSOR_RE.exec(body.before) : null;
    if (!m) throw new BadCursor();
    const t = Number(m[1]);
    const i = rows.findIndex((a) => a.closedAt === t && sidHash(a.sessionId!) === m[2]);
    // Wiersz kursora zniknął (TTL, schowany): dalej od pierwszego starszego niż jego czas.
    rows = i >= 0 ? rows.slice(i + 1) : rows.filter((a) => a.closedAt! < t);
  }
  const page = rows.slice(0, limit);
  const lastRow = page[page.length - 1];
  return {
    sessions: page.map(historyRow),
    total,
    next: rows.length > limit && lastRow ? `h1.${lastRow.closedAt}.${sidHash(lastRow.sessionId!)}` : null,
  };
}

export function historyRow(a: DockAgent): HistoryRow {
  const line = a.report?.now || a.report?.topic || "";
  return {
    id: `c:${a.sessionId}`,
    name: cleanLine(maskText(a.name), 60) || "Agent",
    line: cleanLine(maskText(line), LINE_MAX),
    provider: "claude",
    where: cleanLine(maskText((a.where ?? "").split(" · ")[0]), 40),
    project: a.project?.label ? cleanLine(maskText(a.project.label), 60) : null,
    model: cleanLine(a.model ?? "", 40),
    endedAt: a.closedAt!,
    lastActive: typeof a.lastActive === "number" ? a.lastActive : null,
    transcript: a.resumable === true,
  };
}
