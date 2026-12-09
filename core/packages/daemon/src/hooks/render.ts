/** Wyjście `dockd hooks …` dla człowieka (tekst, §2.3) i dla aplikacji (JSON `schema: 1`, §2.5; K0-15, K0-15a,
 *  K0-15c). Czyste funkcje bez I/O: wejściem jest `HooksOutcome` (raport `runHooks` albo sklasyfikowany błąd
 *  z `cli.ts`), wyjściem tekst stdout/stderr albo jeden dokument JSON zakończony `\n`.
 *
 *  JSON (kontrakt z `DaemonJSON.swift`, `DaemonJSONTests` czyta pliki wzorcowe `src/hooks/fixtures/*.json`):
 *  pola K0-15 dokładnie pod tymi nazwami — `result`, `exitCode`, `files[{path, status, diff}]`,
 *  `launcher{node, nodeOk, shim, shimOk}`, `server{ok, url}`, `claude{path, version, minOk}`,
 *  `error?{kind, code, hint}` (hint = argv BEZ nazwy programu), `summary`, `backups: string[]` (K0-15c:
 *  `HooksReport.backups[].path`) — plus dodatki D5 v2 §2.5: `schema`, `command`, `dryRun`, `expect` (K0-15a:
 *  suma całego planu, `null`, gdy planu nie policzono), `files[].target/before/after/changes/reformat`,
 *  `launcher.path/status`, `server.state`, `error.message/path`, `warnings`, `restartSessions`,
 *  `codexTrustInvalidated`. Klucz `error` tylko przy błędzie. `exitCode` == kod procesu. Dokument nie zawiera
 *  treści plików poza `files[].diff` (poddrzewo `hooks`, tylko przy `--dry-run`).
 *
 *  Tekst: podgląd `=== <ścieżka> (<status>)` + diff, `launcher: <dir>/dock-hook.sh (<nowy|aktualny|zmieniony>)
 *  node <N> shim <S>`, `serwer: <notatka>`, `Podgląd — nic nie zapisano. Zatwierdź: dockd hooks <polecenie>`;
 *  wynik zapisu = zdanie z raportu (+ `Kopia zapasowa: <ścieżka>`); ostrzeżenia `ostrzeżenie: …`, odmowy
 *  `ODMOWA: …`, błędy `BŁĄD: …` na stderr (podpowiedź z nazwą programu siedzi już w treści odmowy, O-3). */
import type { ClaudeInfo, HooksCommand, HooksReport, HooksWarning, FileStatus, LauncherStatus, ServerState } from "./install";
import type { PlanChanges } from "./plan";
import type { HookAgent } from "./table";

/** Wersja kontraktu JSON (zmiana niekompatybilna = 2; aplikacja odrzuca nieznany numer). */
export const HOOKS_JSON_SCHEMA = 1;

export type HooksSubcommand = HooksCommand | "status";

/** Klasy błędów (§2.2): `refusal` i `usage` → 2; `bad-json`, `bad-structure` → 3; reszta → 1. */
export type HooksErrorKind = "refusal" | "usage" | "bad-json" | "bad-structure" | "io" | "race" | "changed-since-preview" | "locked";

/** Błąd po klasyfikacji (`cli.ts` → `classifyHooksError`). */
export interface HooksCliError {
  kind: HooksErrorKind;
  /** `refusal`: kod odmowy (§2.4); `bad-json`: `syntax|utf8|bom`; `io`: kod Node (`EACCES`…) albo `unexpected`;
   *  pozostałe: nazwa klasy (`usage`, `bad-structure`, `race`, `changed-since-preview`, `locked`). */
  code: string;
  /** Zdanie po polsku bez treści plików i bez stosu. */
  message: string;
  path: string | null;
  /** argv bez nazwy programu (`legacy-other-file`, `duplicate-set`: `hooks uninstall --only claude …`). */
  hint: string[] | null;
  exitCode: 1 | 2 | 3;
}

/** Wynik jednego wywołania CLI do wyrenderowania. */
export interface HooksOutcome {
  /** `null`: polecenie nierozpoznane (błąd użycia). */
  command: HooksSubcommand | null;
  dryRun: boolean;
  report: HooksReport | null;
  error: HooksCliError | null;
}

/** `result` (§2.5). `status` (WP1-C8): `ok | outdated | not-installed | broken`. */
export type HooksJsonResult =
  | "preview" | "installed" | "unchanged" | "uninstalled" | "nothing-to-remove" | "refused" | "error"
  | "ok" | "outdated" | "not-installed" | "broken";

export interface HooksJsonFile {
  target: HookAgent;
  path: string;
  status: FileStatus;
  diff: string | null;
  before: { exists: boolean; sha256: string | null; ours: number; legacy: number };
  after: { exists: boolean; sha256: string | null; ours: number };
  changes: PlanChanges;
  reformat: boolean;
}

export interface HooksJsonLauncher {
  path: string;
  status: LauncherStatus;
  node: string | null;
  nodeOk: boolean;
  shim: string | null;
  shimOk: boolean;
}

export interface HooksJsonError {
  kind: HooksErrorKind;
  code: string;
  message: string;
  path: string | null;
  hint: string[] | null;
}

/** Dokument `dockd hooks … --json` (`schema: 1`). Kolejność kluczy jak w §2.5. */
export interface HooksJsonDocument {
  schema: typeof HOOKS_JSON_SCHEMA;
  command: HooksSubcommand | null;
  dryRun: boolean;
  result: HooksJsonResult;
  exitCode: number;
  expect: string | null;
  files: HooksJsonFile[];
  launcher: HooksJsonLauncher | null;
  server: { ok: boolean; url: string; state: ServerState } | null;
  claude: ClaudeInfo | null;
  error?: HooksJsonError;
  summary: string;
  backups: string[];
  warnings: HooksWarning[];
  restartSessions: boolean;
  codexTrustInvalidated: boolean;
}

/** Kod wyjścia procesu = `exitCode` w JSON (§2.2): raport → 0, błąd → jego klasa. */
export function exitCodeOf(outcome: HooksOutcome): number {
  return outcome.error ? outcome.error.exitCode : 0;
}

function jsonFiles(report: HooksReport): HooksJsonFile[] {
  return report.files.map((f) => ({
    target: f.target, path: f.path, status: f.status, diff: f.diff,
    before: { exists: f.before.exists, sha256: f.before.sha256, ours: f.before.ours, legacy: f.before.legacy },
    after: { exists: f.after.exists, sha256: f.after.sha256, ours: f.after.ours },
    changes: {
      added: [...f.changes.added], removed: [...f.changes.removed], replaced: [...f.changes.replaced],
      legacyRemoved: f.changes.legacyRemoved, foreignKept: f.changes.foreignKept,
    },
    reformat: f.reformat,
  }));
}

/** Dokument JSON z wyniku (bez serializacji). */
export function hooksJsonDocument(outcome: HooksOutcome): HooksJsonDocument {
  const { report, error } = outcome;
  const exitCode = exitCodeOf(outcome);
  if (error || !report) {
    const e: HooksCliError = error ?? {
      kind: "io", code: "unexpected", message: "nieoczekiwany błąd", path: null, hint: null, exitCode: 1,
    };
    return {
      schema: HOOKS_JSON_SCHEMA, command: outcome.command, dryRun: outcome.dryRun,
      result: e.kind === "refusal" ? "refused" : "error", exitCode: error ? exitCode : 1, expect: null,
      files: [], launcher: null, server: null, claude: null,
      error: { kind: e.kind, code: e.code, message: e.message, path: e.path, hint: e.hint ? [...e.hint] : null },
      summary: e.message, backups: [], warnings: [], restartSessions: false, codexTrustInvalidated: false,
    };
  }
  const l = report.launcher;
  return {
    schema: HOOKS_JSON_SCHEMA, command: report.command, dryRun: report.dryRun, result: report.result, exitCode,
    expect: report.expect,
    files: jsonFiles(report),
    launcher: { path: l.path, status: l.status, node: l.node, nodeOk: l.nodeOk, shim: l.shim, shimOk: l.shimOk },
    server: report.server ? { ok: report.server.ok, url: report.server.url, state: report.server.state } : null,
    claude: report.claude ? { path: report.claude.path, version: report.claude.version, minOk: report.claude.minOk } : null,
    summary: report.summary,
    backups: report.backups.map((b) => b.path),
    warnings: report.warnings.map((w) => ({ code: w.code, message: w.message })),
    restartSessions: report.restartSessions,
    codexTrustInvalidated: report.codexTrustInvalidated,
  };
}

/** Jeden dokument JSON (wcięcie 2) zakończony `\n` — cały stdout przy `--json`. */
export function renderJson(outcome: HooksOutcome): string {
  return `${JSON.stringify(hooksJsonDocument(outcome), null, 2)}\n`;
}

/** Linia użycia `dockd hooks` (stderr przy błędzie użycia w trybie tekstowym). */
export const HOOKS_USAGE = [
  "użycie: dockd hooks install   [--json] [--dry-run] [--expect <sha>] [--node <abs>] [--codex] [--claude-settings <plik>]",
  "        dockd hooks uninstall [--json] [--dry-run] [--expect <sha>] [--only claude|codex] [--codex] [--claude-settings <plik>]",
  "        dockd hooks status    [--json] [--codex] [--node <abs>] [--claude-settings <plik>]",
  "  deweloperskie: --claude-local-settings <plik> --codex-hooks <plik> --client-dir <katalog> --port <N> --force-offline",
].join("\n") + "\n";

export interface RenderedText { stdout: string; stderr: string }

const line = (s: string) => (s.endsWith("\n") ? s : `${s}\n`);

/** Tekst dla człowieka (§2.3). */
export function renderText(outcome: HooksOutcome): RenderedText {
  const { report, error } = outcome;
  if (error || !report) {
    const e = error ?? { kind: "io" as const, message: "nieoczekiwany błąd" };
    if (e.kind === "usage") return { stdout: "", stderr: `dockd hooks: ${line(e.message)}${HOOKS_USAGE}` };
    return { stdout: "", stderr: `${e.kind === "refusal" ? "ODMOWA" : "BŁĄD"}: ${line(e.message)}` };
  }
  let stdout = "";
  let stderr = "";
  // W podglądzie notatkę o serwerze niesie linia `serwer:` na stdout (jak IH); przy zapisie — ostrzeżenie.
  for (const w of report.warnings) {
    if (report.dryRun && w.code.startsWith("server-")) continue;
    stderr += `ostrzeżenie: ${line(w.message)}`;
  }
  if (report.dryRun) {
    for (const f of report.files) {
      stdout += `=== ${f.path} (${f.statusText})\n`;
      if (f.diff) stdout += line(f.diff);
    }
    if (report.command === "install") {
      const l = report.launcher;
      stdout += `launcher: ${l.path} (${l.statusText}) node ${l.node ?? "?"} shim ${l.shim ?? "?"}\n`;
    }
    if (report.server) stdout += `serwer: ${report.server.note}\n`;
    stdout += `Podgląd — nic nie zapisano. Zatwierdź: dockd hooks ${report.command}\n`;
    return { stdout, stderr };
  }
  stdout += line(report.summary);
  for (const b of report.backups) stdout += `Kopia zapasowa: ${b.path}\n`;
  return { stdout, stderr };
}
