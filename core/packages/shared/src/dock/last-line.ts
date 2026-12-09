/** Ostatnia sensowna linia terminala dla wiersza tablicy — pomija ozdobniki
 *  Claude Code (ramki, ❯, podpowiedzi). Czysta funkcja, bez importów node:*. */

/** `recentNewestFirst`: niepuste linie od NAJNOWSZEJ (jak AgentTracker.readRecentLines). */
export function dockLastLine(recentNewestFirst: readonly string[]): string {
  for (const raw of recentNewestFirst) {
    const line = raw.replace(/^[│╭╰╮╯─>\s]+/, "").replace(/[│╮╯─\s]+$/, "").trim();
    if (!line || /^❯/.test(line) || /^[─━═_\-\s]+$/.test(line)) continue;
    if (/^(\?\s*for shortcuts|esc to interrupt|⏵⏵|auto-accept|bypass permissions|context left)/i.test(line)) continue;
    return line.length > 90 ? line.slice(0, 89) + "…" : line;
  }
  return "";
}
