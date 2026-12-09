/** Automatyczna zgoda na samo czytanie plików (Settings › Agents › „Approve file reads automatically”).
 *
 *  Stała reguła bez modelu. Prośba o zgodę Claude Code (`PermissionRequest`) dostaje „allow” bez
 *  człowieka WYŁĄCZNIE, gdy naraz:
 *   (a) ustawienie jest włączone (domyślnie wyłączone; brak pola = wyłączone);
 *   (b) narzędzie tylko czyta i nie ma skutków ubocznych: Read, Glob, Grep, LS. Nigdy Bash, nigdy sieć,
 *       nigdy narzędzia MCP, nigdy Codex;
 *   (c) każda ścieżka po rozwinięciu dowiązań leży wewnątrz katalogu projektu sesji (`cwd`), a sam
 *       katalog projektu nie jest katalogiem domowym, jego przodkiem ani korzeniem dysku;
 *   (d) żadna ścieżka nie wygląda na sekret (pliki kluczy i haseł, katalogi konfiguracji agentów);
 *   (e) agent nie działa w trybie omijania zgód;
 *   (f) dane prośby są kompletne i znane (nieznane pole wejścia narzędzia = pytanie do człowieka).
 *  Każda wątpliwość, wyjątek albo błąd odczytu dysku = `ask` (człowiek odpowiada jak dotąd).
 *
 *  Dysk (rozwinięcie dowiązań, rodzaj pliku) wyłącznie asynchronicznie; `realpath` da się wstrzyknąć (testy). */
import { realpath as fsRealpath, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { isAbsolute, resolve, sep } from "node:path";

/** Narzędzia, które wolno zatwierdzić automatycznie, i pola ich wejścia (inne pole = pytanie). */
export const AUTO_READ_TOOLS: Readonly<Record<string, readonly string[]>> = Object.freeze({
  Read: ["file_path", "offset", "limit", "pages"],
  Glob: ["pattern", "path"],
  Grep: ["pattern", "path", "glob", "type", "output_mode", "-i", "-n", "-A", "-B", "-C", "context", "multiline", "head_limit", "offset"],
  LS: ["path", "ignore"],
});

/** Tryby, w których agent naprawdę pyta o zgodę. `bypassPermissions` (i każdy nieznany) = pytanie. */
export const AUTO_READ_MODES: readonly string[] = ["default", "acceptEdits", "plan", "auto"];

/** Tryby wyjścia Grep, które pokazują tylko nazwy plików albo liczby (brak = files_with_matches). */
const GREP_NAME_MODES = new Set(["files_with_matches", "count"]);

/** Nazwy (pojedyncze człony ścieżki), które wyglądają na sekret. Porównanie bez wielkości liter. */
const SECRET_NAME_RES: readonly RegExp[] = [
  /^\.env/, /\.pem$/, /\.key$/, /^id_rsa/, /^id_ed25519/, /^id_ecdsa/, /^id_dsa/, /\.p12$/, /\.pfx$/,
  /^\.netrc$/, /^\.npmrc$/, /^\.pypirc$/, /^\.pgpass$/, /^credentials/, /^secrets?/,
  /\.keychain$/, /\.keychain-db$/, /^\.aws$/, /^\.ssh$/, /^\.gnupg$/, /^keychains$/,
];

/** Katalogi domowe, do których automatyczna zgoda nigdy nie sięga (także jako katalog projektu). */
export const AUTO_READ_HOME_DENY: readonly string[] = [".claude", ".codex", ".modular-context", ".ssh", ".aws", ".gnupg", "Library/Keychains"];

export type AutoReadReason =
  | "disabled" | "not-claude" | "not-permission-request" | "tool" | "mode" | "incomplete"
  | "unknown-field" | "dotdot" | "outside" | "secret" | "project-root" | "content-search" | "disk-error";

export type AutoReadVerdict =
  | { allow: true; tool: string }
  | { allow: false; reason: AutoReadReason };

export interface AutoReadEnv {
  /** Stan przełącznika. */
  enabled: boolean;
  /** Katalog domowy (testy podają własny). */
  home?: string;
  /** Rozwinięcie dowiązań; wyjątek albo `null` = ścieżka nieistniejąca lub nieczytelna. */
  realpath?: (p: string) => Promise<string | null>;
}

const ask = (reason: AutoReadReason): AutoReadVerdict => ({ allow: false, reason });
const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

async function defaultRealpath(p: string): Promise<string | null> {
  try { return await fsRealpath(p); } catch { return null; }
}

/** `child` leży w `parent` (albo jest nim). Obie ścieżki już rozwinięte. */
function within(parent: string, child: string): boolean {
  if (child === parent) return true;
  const base = parent.endsWith(sep) ? parent : parent + sep;
  return child.startsWith(base);
}

/** Człony ścieżki (bez pustych). */
const parts = (p: string) => p.split(/[\\/]+/).filter(Boolean);

/** Czy którykolwiek człon wygląda na sekret. */
export function looksSecret(p: string): boolean {
  return parts(p).some((seg) => { const s = seg.toLowerCase(); return SECRET_NAME_RES.some((re) => re.test(s)); });
}

/** Napis ścieżki/wzorca od agenta: niepusty, bez znaków sterujących, bez `..` i bez `~`. */
function plainArg(v: unknown): { ok: true; value: string } | { ok: false; reason: AutoReadReason } {
  if (typeof v !== "string" || v.length === 0 || v.length > 4096 || CONTROL.test(v)) return { ok: false, reason: "incomplete" };
  if (parts(v).includes("..") || v.startsWith("~")) return { ok: false, reason: "dotdot" };
  return { ok: true, value: v };
}

/** Reguła: czy tę prośbę o zgodę można zatwierdzić bez człowieka. Nigdy nie odrzuca obietnicy. */
export async function autoReadVerdict(raw: unknown, env: AutoReadEnv): Promise<AutoReadVerdict> {
  try {
    const pre = autoReadPrecheck(raw, env.enabled);
    if (pre) return pre;
    return await verdict(raw as Record<string, unknown>, env);
  } catch {
    return ask("disk-error");
  }
}

/** Część reguły bez dysku (warunki a, b, e, f): `null` = warto sprawdzić ścieżki, inaczej pytanie do człowieka. */
export function autoReadPrecheck(raw: unknown, enabled: boolean): AutoReadVerdict | null {
  // (a)
  if (enabled !== true) return ask("disabled");
  if (!isObj(raw)) return ask("incomplete");
  if (raw.hook_event_name !== "PermissionRequest") return ask("not-permission-request");
  if (raw.mc_agent === "codex") return ask("not-claude");
  // (b)
  const tool = raw.tool_name;
  if (typeof tool !== "string" || !Object.prototype.hasOwnProperty.call(AUTO_READ_TOOLS, tool)) return ask("tool");
  // (e)
  if (typeof raw.permission_mode !== "string" || !AUTO_READ_MODES.includes(raw.permission_mode)) return ask("mode");
  // (f)
  if (typeof raw.session_id !== "string" || !raw.session_id) return ask("incomplete");
  const input = raw.tool_input;
  if (!isObj(input)) return ask("incomplete");
  for (const k of Object.keys(input)) if (!AUTO_READ_TOOLS[tool].includes(k)) return ask("unknown-field");
  if (typeof raw.cwd !== "string" || !isAbsolute(raw.cwd) || CONTROL.test(raw.cwd) || parts(raw.cwd).includes("..")) return ask("incomplete");
  return null;
}

async function verdict(raw: Record<string, unknown>, env: AutoReadEnv): Promise<AutoReadVerdict> {
  const tool = raw.tool_name as string;
  const input = raw.tool_input as Record<string, unknown>;
  const realpath = async (p: string): Promise<string | null> => { try { return await (env.realpath ?? defaultRealpath)(p); } catch { return null; } };
  const homeRaw = env.home ?? homedir();
  const home = (await realpath(homeRaw)) ?? homeRaw;
  const project = await realpath(raw.cwd as string);
  if (!project) return ask("disk-error");
  // Katalog projektu: nie korzeń, nie dom ani jego przodek, nie wnętrze katalogów agentów i kluczy.
  if (project === sep || within(project, home)) return ask("project-root");
  if (AUTO_READ_HOME_DENY.some((d) => within(resolve(home, d), project))) return ask("secret");
  if (looksSecret(project)) return ask("secret");

  /** Ścieżka od agenta → rozwinięta ścieżka wewnątrz projektu albo powód pytania. */
  const target = async (v: unknown): Promise<{ ok: true; real: string } | { ok: false; reason: AutoReadReason }> => {
    const a = plainArg(v);
    if (!a.ok) return a;
    if (looksSecret(a.value)) return { ok: false, reason: "secret" };
    const abs = isAbsolute(a.value) ? a.value : resolve(project, a.value);
    const real = await realpath(abs);
    if (!real) return { ok: false, reason: "disk-error" };
    if (!within(project, real)) return { ok: false, reason: "outside" };
    if (looksSecret(real.slice(project.length))) return { ok: false, reason: "secret" };
    return { ok: true, real };
  };
  /** Wzorzec nazw (Glob `pattern`, Grep `glob`): względny, bez `..`, bez członów-sekretów. */
  const pattern = (v: unknown): AutoReadReason | null => {
    const a = plainArg(v);
    if (!a.ok) return a.reason;
    if (isAbsolute(a.value)) return "outside";
    if (looksSecret(a.value.replace(/[*?[\]{}]/g, ""))) return "secret";
    return null;
  };

  switch (tool) {
    case "Read": {
      const t = await target(input.file_path);
      return t.ok ? { allow: true, tool } : ask(t.reason);
    }
    case "LS": {
      const t = await target(input.path);
      if (!t.ok) return ask(t.reason);
      if (input.ignore !== undefined && !(Array.isArray(input.ignore) && input.ignore.every((x) => typeof x === "string"))) return ask("incomplete");
      return { allow: true, tool };
    }
    case "Glob": {
      const bad = pattern(input.pattern);
      if (bad) return ask(bad);
      if (input.path !== undefined) { const t = await target(input.path); if (!t.ok) return ask(t.reason); }
      return { allow: true, tool };
    }
    case "Grep": {
      if (typeof input.pattern !== "string" || !input.pattern) return ask("incomplete");
      if (input.glob !== undefined) { const bad = pattern(input.glob); if (bad) return ask(bad); }
      if (input.type !== undefined && (typeof input.type !== "string" || !/^[a-z0-9_+-]{1,32}$/i.test(input.type))) return ask("incomplete");
      const t = await target(input.path !== undefined ? input.path : project);
      if (!t.ok) return ask(t.reason);
      // Przeszukanie katalogu z treścią w wyniku mogłoby pokazać zawartość pliku z sekretem leżącego w projekcie:
      // automatycznie tylko nazwy i liczby, treść wyłącznie z jednego, sprawdzonego pliku.
      const mode = input.output_mode ?? "files_with_matches";
      if (typeof mode !== "string") return ask("incomplete");
      if (!GREP_NAME_MODES.has(mode) && !(await isRegularFile(t.real))) return ask("content-search");
      return { allow: true, tool };
    }
    default:
      return ask("tool");
  }
}

async function isRegularFile(p: string): Promise<boolean> {
  try { return (await stat(p)).isFile(); } catch { return false; }
}

/** Odpowiedź hooka `PermissionRequest` z automatyczną zgodą (wejście narzędzia bez zmian). */
export function autoReadAllowOutput(): object {
  return { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } };
}

/** Ustawienie z sekcji `agents` pliku ustawień usługi: `{autoApproveReads?: boolean}`. Brak sekcji, brak pola albo
 *  zła wartość = wyłączone. */
export function autoApproveReadsSetting(section: unknown): boolean {
  return isObj(section) && section.autoApproveReads === true;
}
