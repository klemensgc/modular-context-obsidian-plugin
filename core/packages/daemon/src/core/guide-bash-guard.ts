/** Folder przewodnika (`~/modularOS-guide`): sesja przewodnika uruchamia wyłącznie polecenie `modularos` i pomocnika
 *  notatek. Prośba Claude Code albo Codexa o zgodę na Bash (`PermissionRequest`) z sesji, której katalog leży
 *  w folderze przewodnika, dostaje odmowę, gdy polecenie nie jest jednym prostym wywołaniem `modularos …` albo
 *  `<dom>/.local/bin/modularos …` ani pomocnika notatek. Pomocnik (`.claude/skills/modularos-notes/scripts/notes …`
 *  względnie albo po pełnej ścieżce) przechodzi tylko wtedy, gdy katalog sesji po rozwinięciu dowiązań to dokładnie
 *  folder przewodnika, a ścieżka pomocnika po rozwinięciu dowiązań to dokładnie
 *  `<przewodnik po rozwinięciu>/.claude/skills/modularos-notes/scripts/notes` (plik musi istnieć; dowiązanie gdziekolwiek
 *  po drodze = odmowa). Proste = bez `;`, `&`, `|`, `$(`, `${`, odwróconych apostrofów, przekierowań i nowej linii.
 *  Jedyny wyjątek od „prostego”: zapis notatki `<pomocnik> write [--replace] <<'ZNACZNIK'` z cytowanym znacznikiem
 *  (bez rozwinięć w treści), po którym idą wyłącznie linie danych i jedna linia końca `ZNACZNIK` jako ostatnia; linia
 *  polecenia nie ma nic poza tym, a treść heredoc to dane. Ta postać przechodzi tylko dla pomocnika notatek.
 *  Polecenie `modularos` z podpoleceniem, które może przejść bez karty (wszystko poza `set`, `do`, `show`), przechodzi
 *  tylko w kształcie pozytywnym: proste argumenty `[A-Za-z0-9._-]` albo `report --kind <rodzaj> "<tekst>"` z tekstem
 *  bez znaków, które powłoka rozwija (`modularosArgsAllowed`); bez karty nic nie wynosi wartości zmiennej ani pliku.
 *
 *  Strażnik tylko odmawia: polecenie, które przechodzi, idzie zwykłą drogą (reguły folderu, karta Allow, człowiek).
 *  Niczego sam nie zatwierdza. Dysk (rozwinięcie dowiązań) wyłącznie asynchronicznie; `realpath` da się wstrzyknąć.
 *
 *  Ten sam predykat działa na dwóch zdarzeniach: `PermissionRequest` (prośba o zgodę) i `PreToolUse` Claude Code
 *  (przed każdym wywołaniem Bash, w każdym trybie uprawnień, także w trybie auto, w którym klasyfikator Claude Code
 *  wykonuje polecenie bez prośby o zgodę). `PreToolUse` przychodzi z hooka w regułach samego folderu przewodnika
 *  (`.claude/settings.json`, matcher `Bash|Monitor`, trasa /hook/decide); sesje poza tym folderem go nie wysyłają. Odpowiedź
 *  odmowy ma kształt zdarzenia, które ją wywołało (`guideDenyOutput` / `guidePreToolDenyOutput`). */
import { realpath as fsRealpath } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, join, sep } from "node:path";
import { REPORT_KINDS } from "../agent-ops/wire";

export const GUIDE_FOLDER = "modularOS-guide";
export const GUIDE_DENY_MESSAGE = "The guide only runs the modularos command, one plain command at a time, and a report text goes on one line in double quotes with only letters, digits, spaces and . , : - _ / % + @, other signs in words.";
const NOTES_HELPER = ".claude/skills/modularos-notes/scripts/notes";

/** Podpolecenia `modularos`, o które Claude Code w folderze przewodnika zawsze pyta kartą (nie ma ich w `allowed-tools`
 *  skilla przewodnika): człowiek widzi na karcie dosłowne polecenie, więc strażnik ich argumentów nie zawęża. Każde
 *  inne podpolecenie (także nieznane albo zapisane nietypowo) może przejść bez karty i przechodzi tylko w kształcie
 *  pozytywnym poniżej. */
const CARD_SUBCOMMANDS = new Set(["set", "do", "show"]);
/** Prosty argument: nic, co powłoka rozwija albo interpretuje (bez `$`, globów, tyldy, cudzysłowów i ukośnika wstecz). */
const PLAIN_ARGS = /^(?:[A-Za-z0-9._-]+(?: +[A-Za-z0-9._-]+)*)?$/;
/** Zgłoszenie: dokładnie `report --kind <rodzaj> "<tekst>"`. Tekst w podwójnym cudzysłowie, jeden argument, tylko
 *  litery (także spoza ASCII), znaki łączące, cyfry, spacja i `. , : - _ / % + @`: w podwójnym cudzysłowie żadnego
 *  z nich ani bash, ani zsh nie rozwija. */
const REPORT_ARGS = new RegExp(`^report +--kind +(?:${REPORT_KINDS.join("|")}) +"[\\p{L}\\p{M}\\p{N} .,:_/%+@-]+" *$`, "u");

/** Argumenty po pierwszym słowie polecenia `modularos`. Wiersz dzieli się wyłącznie spacjami; tabulator, znak sterujący
 *  albo inny biały znak = odmowa (strażnik nie rozkłada wiersza inaczej niż powłoka, więc w razie wątpliwości odmawia). */
function modularosArgsAllowed(command: string, first: string): boolean {
  const line = command.replace(/^ +| +$/g, "");
  if (!line.startsWith(first)) return false;
  const args = line.slice(first.length).replace(/^ +/, "");
  if (args && !line.slice(first.length).startsWith(" ")) return false;
  if (/[\p{Cc}\p{Zl}\p{Zp}]|[^\S ]/u.test(args)) return false;
  const sub = args.split(" ")[0]!;
  if (CARD_SUBCOMMANDS.has(sub)) return true;
  if (sub === "report") return REPORT_ARGS.test(args);
  return PLAIN_ARGS.test(args);
}

export interface GuideGuardEnv {
  /** Katalog domowy (testy podają własny, tymczasowy). */
  home?: string;
  realpath?: (p: string) => Promise<string | null>;
}

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

async function real(p: string, env: GuideGuardEnv): Promise<string | null> {
  try { return await (env.realpath ?? ((x: string) => fsRealpath(x)))(p); } catch { return null; }
}

function within(parent: string, child: string): boolean {
  return child === parent || child.startsWith(parent.endsWith(sep) ? parent : parent + sep);
}

/** Pierwsze słowo prostego polecenia; null = polecenie złożone, puste albo z czymkolwiek, co powłoka (bash albo zsh)
 *  mogłaby wykonać zamiast samego `modularos`: podstawienia `$(…)`, `${…}`, odwrócone apostrofy, nawiasy (w zsh
 *  `=(…)` uruchamia polecenie, a kwalifikator globu `*(e:'…':)` wykonuje kod), arytmetyka `$[…]`, nazwane katalogi
 *  `~[…]` i słowo zaczynające się od `=` (rozwinięcie ścieżki polecenia w zsh). Argumenty `modularos` tego nie
 *  potrzebują, więc odmowa jest szersza niż ściśle konieczna. */
function simpleFirst(command: string): string | null {
  if (typeof command !== "string") return null;
  if (/[;&|<>`()\n\r\u0000]/.test(command) || command.includes("$(") || command.includes("${")) return null;
  if (command.includes("$[") || command.includes("~[")) return null;
  const cmd = command.trim();
  if (!cmd) return null;
  const words = cmd.split(/[ \t]+/);
  if (words.some((w) => w.startsWith("=") || /^["']+=/.test(w))) return null;
  return words[0]!;
}

const HEREDOC_HEAD = /^[ \t]*(\S+)[ \t]+write(?:[ \t]+--replace)?[ \t]+<<[ \t]*(['"])([A-Za-z_][A-Za-z0-9_]*)\2[ \t]*$/;

/** Pierwsze słowo zapisu notatki przez heredoc z cytowanym znacznikiem; null = inna postać. Linia polecenia ma tylko
 *  `<słowo> write [--replace] <<'ZNACZNIK'`; po pierwszej linii równej znacznikowi (koniec heredoc) są co najwyżej
 *  puste linie, więc nic po heredoc nie staje się poleceniem. */
function notesHeredocFirst(command: string): string | null {
  if (typeof command !== "string") return null;
  const lines = command.split("\n");
  const head = HEREDOC_HEAD.exec(lines[0]!);
  if (!head) return null;
  const first = head[1]!;
  if (/[;&|<>`$'"\\(){}*?[\]~!#=]/.test(first)) return null;
  const tag = head[3]!;
  const end = lines.indexOf(tag, 1);
  if (end < 0 || lines.slice(end + 1).some((l) => l !== "")) return null;
  return first;
}

/** Pierwsze słowo polecenia, które strażnik w ogóle rozważa: proste polecenie albo zapis notatki przez heredoc. */
function commandFirst(command: string): { first: string; heredoc: boolean } | null {
  const simple = simpleFirst(command);
  if (simple) return { first: simple, heredoc: false };
  const h = notesHeredocFirst(command);
  return h ? { first: h, heredoc: true } : null;
}

/** Jedno proste polecenie, które przewodnik może uruchomić. `atGuide` = katalog sesji to dokładnie folder przewodnika
 *  (tylko wtedy przechodzi pomocnik notatek; jego plik sprawdza jeszcze `guideBashVerdict` po rozwinięciu dowiązań). */
export function guideCommandAllowed(command: string, home: string, guide: string, atGuide = false): boolean {
  const c = commandFirst(command);
  if (!c) return false;
  const h = home.endsWith(sep) ? home.slice(0, -1) : home;
  const g = guide.endsWith(sep) ? guide.slice(0, -1) : guide;
  const notes = atGuide ? [NOTES_HELPER, `./${NOTES_HELPER}`, `${g}/${NOTES_HELPER}`] : [];
  // Heredoc tylko dla pomocnika notatek; `modularos` zawsze jako proste polecenie.
  const modularos = c.heredoc ? [] : ["modularos", `${h}/.local/bin/modularos`, "~/.local/bin/modularos"];
  if (modularos.includes(c.first)) return modularosArgsAllowed(command, c.first);
  return new Set(notes).has(c.first);
}

/** Pierwsze słowo to pomocnik notatek (względnie albo po pełnej ścieżce), nie polecenie `modularos`. */
function isNotesHelper(first: string): boolean {
  return first === NOTES_HELPER || first === `./${NOTES_HELPER}` || first.endsWith(`/${NOTES_HELPER}`);
}

/** Wynik strażnika: `deny` = odmowa z `GUIDE_DENY_MESSAGE`; null = strażnik nie ma zdania (zwykła droga). */
export async function guideBashVerdict(raw: unknown, env: GuideGuardEnv = {}): Promise<"deny" | null> {
  if (!guideBashCandidate(raw)) return null;
  const r = raw as Record<string, unknown>;
  const homeRaw = env.home ?? homedir();
  const home = (await real(homeRaw, env)) ?? homeRaw;
  const guideRaw = `${homeRaw.endsWith(sep) ? homeRaw.slice(0, -1) : homeRaw}${sep}${GUIDE_FOLDER}`;
  const guide = (await real(guideRaw, env)) ?? guideRaw;
  const cwd = r.cwd as string;
  const cwdReal = (await real(cwd, env)) ?? cwd;
  // W folderze przewodnika po rozwinięciu dowiązań albo dosłownie (folder mógł zniknąć w trakcie).
  const inGuide = within(guide, cwdReal) || within(guideRaw, cwd);
  if (!inGuide) return null;
  const strip = (p: string) => (p.length > 1 && p.endsWith(sep) ? p.slice(0, -1) : p);
  // Dokładnie folder przewodnika po rozwinięciu dowiązań (sam pomocnik notatek tego wymaga).
  const atGuide = strip(cwdReal) === strip(guide);
  // Monitor uruchamia powłokę (albo połączenie sieciowe) poza Bash: w folderze przewodnika zawsze odmowa.
  if (r.tool_name !== "Bash") return "deny";
  const input = r.tool_input as Record<string, unknown>;
  const command = input.command;
  if (typeof command !== "string") return "deny";
  if (!(guideCommandAllowed(command, home, guide, atGuide) || guideCommandAllowed(command, homeRaw, guideRaw, atGuide))) return "deny";
  const first = commandFirst(command)!.first;
  if (!isNotesHelper(first)) return null;
  // Pomocnik notatek: plik po rozwinięciu dowiązań musi być dokładnie plikiem w folderze przewodnika.
  const helper = await real(isAbsolute(first) ? first : join(cwdReal, first), env);
  return helper !== null && helper === join(strip(guide), NOTES_HELPER) ? null : "deny";
}

/** Zdarzenia hooka, które strażnik ogląda. */
const GUIDE_EVENTS = new Set(["PermissionRequest", "PreToolUse"]);

/** Narzędzia uruchamiające powłokę, które strażnik ogląda: Bash i Monitor Claude Code (polecenie powłoki w tym samym
 *  środowisku co Bash albo połączenie WebSocket). Monitor w folderze przewodnika dostaje odmowę zawsze. */
export const GUIDE_SHELL_TOOLS: readonly string[] = ["Bash", "Monitor"];

/** Prośba, którą strażnik w ogóle ogląda: PermissionRequest Claude Code albo Codexa albo PreToolUse Claude Code,
 *  o narzędzie z `GUIDE_SHELL_TOOLS`, z bezwzględnym `cwd`. */
export function guideBashCandidate(raw: unknown): boolean {
  if (!isObj(raw)) return false;
  if (typeof raw.hook_event_name !== "string" || !GUIDE_EVENTS.has(raw.hook_event_name)) return false;
  if (typeof raw.tool_name !== "string" || !GUIDE_SHELL_TOOLS.includes(raw.tool_name) || !isObj(raw.tool_input)) return false;
  if (typeof raw.cwd !== "string" || !isAbsolute(raw.cwd)) return false;
  // Bez dysku: tylko katalog z członem folderu przewodnika (Claude Code podaje `cwd` po rozwinięciu dowiązań). Reszta
  // próśb idzie od razu zwykłą drogą, bez czekania na dysk.
  return raw.cwd.split(/[\\/]+/).some((seg) => seg.toLowerCase() === GUIDE_FOLDER.toLowerCase());
}

/** Odpowiedź hooka `PermissionRequest` z odmową strażnika. */
export function guideDenyOutput(): object {
  return { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: GUIDE_DENY_MESSAGE } } };
}

/** Odpowiedź hooka `PreToolUse` z odmową strażnika (Claude Code: `permissionDecision: "deny"` zatrzymuje wywołanie
 *  w każdym trybie uprawnień, a powód trafia do agenta jako wynik narzędzia). */
export function guidePreToolDenyOutput(): object {
  return { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: GUIDE_DENY_MESSAGE } };
}
