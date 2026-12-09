/** Treść dwóch plików, które zakłada `dockd agent-link install`: skrypt `~/.local/bin/modularos` (szablon
 *  `core/packages/shared/agent/shim.sh` z pierwszym kandydatem = pakiet, który instaluje) i notka dla Claude
 *  `$CLAUDE_CONFIG_DIR/skills/modularos/SKILL.md`.
 *
 *  Notka kieruje wyłącznie do `modularos guide`: jedno polecenie samo w zdaniu (Claude Code odrzuca polecenie
 *  złożone z `||` przy regule po nazwie, więc droga zapasowa stoi w osobnym zdaniu jako osobne polecenie), bez pola `allowed-tools`
 *  (karta Allow jest zgodą na każdą zmianę) i bez etykiet ekranów aplikacji (te zmieniają się między wersjami,
 *  aktualny tekst daje `guide`). Ostatnie zdanie mówi, co zrobić, gdy aplikacji już nie ma. */
// @ts-expect-error -- tekst przez loader `.sh` (esbuild.config.mjs); tsc nie zna tego rozszerzenia.
import SHIM_TEMPLATE_RAW from "../../../shared/agent/shim.sh";

/** Druga linia skryptu (po `#!/bin/bash`): po niej rozpoznajemy własny plik. */
export const COMMAND_MARKER = "# modularOS command for agents";
/** Komentarz w notce: po nim rozpoznajemy własną notkę. */
export const NOTE_MARKER = "<!-- installed by modularOS Connect -->";
/** Miejsce na pierwszego kandydata w szablonie: przypisanie `first="…"` (nazwa miejsca stoi też w komentarzu). */
export const APP_PLACEHOLDER = "first=\"@@MODULAROS_APP@@\"";

export const SHIM_TEMPLATE: string = SHIM_TEMPLATE_RAW as string;

// Każda tablica `NOTE_TEXT*` stoi w osobnym bloku `export const … = [` … `].join("\n");` z elementami w cudzysłowie
// (cudzysłów w środku jako `\"`): ten sam zapis czyta scripts/odinstaluj.sh (odinstalowanie bez usługi).

/** Notka dla Claude. Jedno polecenie samo w zdaniu; droga zapasowa tylko po „command not found” i jako osobne
 *  polecenie, z wprost zakazanym `||` i `&&` (wcześniejsza treść kończyła się sklejonym `a || b`). */
export const NOTE_TEXT = [
  "---",
  "name: modularos",
  "description: Use when the person asks about modularOS (the app at the top of their Mac screen that shows their AI agents), how it is set up, or to change one of its settings.",
  "---",
  NOTE_MARKER,
  "Run `modularos guide` as a single command, alone, and follow what it prints.",
  "Do not rely on what you remember about modularOS; it changes between versions.",
  "Only if the shell answers \"command not found\", run `~/.local/bin/modularos guide` as a new, separate command. Never join commands with `||` or `&&`.",
  "If that is not found either, modularOS is not installed on this Mac: tell the person and stop.",
  "",
].join("\n");

/** Pierwsza wydana treść notki (bez zmian: rozpoznawana jako własna, nie „edited”). */
export const NOTE_TEXT_V1 = [
  "---",
  "name: modularos",
  "description: Use when the person asks about modularOS (the app at the top of their Mac screen that shows their AI agents), how it is set up, or to change one of its settings.",
  "---",
  NOTE_MARKER,
  "Run `modularos guide` and follow what it prints.",
  "If the shell says that command is not found, run `~/.local/bin/modularos guide` instead.",
  "Do not rely on what you remember about modularOS; it changes between versions.",
  "If neither works, modularOS is not installed on this Mac: tell the person and stop.",
  "",
].join("\n");

/** Wcześniejsze własne treści notki: taka notka bez ręcznych zmian jest nasza także bez pliku stanu, więc
 *  `install` i `refresh` ją zastępują, a `uninstall` usuwa. Nowa treść = poprzednia dopisana tutaj. */
export const NOTE_PREVIOUS: readonly string[] = [NOTE_TEXT_V1];

/** Notka bajt w bajt równa obecnej albo którejś z wcześniejszych własnych treści. */
export function isKnownNote(bytes: Uint8Array): boolean {
  const b = Buffer.from(bytes);
  return [NOTE_TEXT, ...NOTE_PREVIOUS].some((t) => b.equals(Buffer.from(t, "utf8")));
}

/** Ścieżka pakietu w cudzysłowie basha: ucieczka `\`, `"`, `$` i `` ` ``. Nowa linia i NUL nie przechodzą
 *  (sprawdza `checkApp`). */
export function bashQuoted(s: string): string {
  return s.replace(/[\\"$`]/g, (c) => `\\${c}`);
}

/** Skrypt z pierwszym kandydatem (pusty = sam szablon bez ścieżki pakietu). */
export function commandText(app: string | null): string {
  const at = SHIM_TEMPLATE.indexOf(APP_PLACEHOLDER);
  if (at < 0 || SHIM_TEMPLATE.indexOf(APP_PLACEHOLDER, at + 1) >= 0) throw new Error("shim.sh: miejsce na pakiet musi być dokładnie jedno");
  return `${SHIM_TEMPLATE.slice(0, at)}first="${bashQuoted(app ?? "")}"${SHIM_TEMPLATE.slice(at + APP_PLACEHOLDER.length)}`;
}

/** Własny skrypt: `#!` w pierwszej linii i znacznik w drugiej. */
export function isOwnCommand(bytes: Uint8Array): boolean {
  const lines = Buffer.from(bytes).toString("utf8").split("\n", 3);
  return lines.length >= 2 && lines[0].startsWith("#!") && lines[1] === COMMAND_MARKER;
}

/** Skrypt równy szablonowi poza linią pierwszego kandydata (`first="…"`): nasz plik bez ręcznych zmian. */
export function matchesCommandTemplate(bytes: Uint8Array): boolean {
  const text = Buffer.from(bytes).toString("utf8");
  const lines = text.split("\n");
  const at = lines.findIndex((l) => /^first=".*"$/.test(l));
  if (at < 0) return false;
  lines[at] = APP_PLACEHOLDER;
  return lines.join("\n") === SHIM_TEMPLATE;
}

/** Własna notka: nagłówek z `name: modularos` i linia znacznika. */
export function isOwnNote(bytes: Uint8Array): boolean {
  const lines = Buffer.from(bytes).toString("utf8").split("\n");
  if (lines[0] !== "---") return false;
  const end = lines.indexOf("---", 1);
  return end > 0 && lines.slice(1, end).includes("name: modularos") && lines.slice(end + 1).includes(NOTE_MARKER);
}
