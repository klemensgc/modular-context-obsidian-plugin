// Uprząż mutacyjna werdyktu tras /api/agent/*: bundluje src/core/agent-mutations.test.ts tak jak scripts/test.mjs
// i uruchamia go. Test wyłącza po kolei każdą regułę R1–R6 (AGENT_RULES w src/core/agent-verdict.ts); scenariusz,
// którego wynik się nie zmienia, albo reguła bez scenariusza oznacza regułę bez testu, który jej pilnuje.
// Potem mutacje źródeł (MUTATIONS): każda podmienia jeden fragment kodu w bundlu (plik na dysku zostaje nietknięty)
// i uruchamia wskazane testy; mutant, przy którym testy przechodzą, oznacza linię bez testu, który jej pilnuje.
import { build } from 'esbuild';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

/** Mutacje źródeł: plik, fragment (dokładnie jedno wystąpienie), zamiennik, plik testów i filtr nazw testów. */
const MUTATIONS = [
  { what: 'poręczenie promptu bez sprawdzenia łańcucha launchera', file: 'src/core/agent-verdict.ts',
    find: '    if (at > 0 && !hookLaunchChain(procs.slice(0, at), agent)) return false;\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'shim pod powłoką w tle' },
  { what: 'łańcuch launchera bez limitu wieku', file: 'src/core/agent-verdict.ts',
    find: 'p.elapsedSec <= HOOK_CHAIN_MAX_AGE_SEC', replace: 'p.elapsedSec >= 0',
    test: 'src/core/agent-verdict.test.ts', names: 'łańcuch hooka|shim pod powłoką w tle' },
  { what: 'powłoka hooka z dowolnym poleceniem', file: 'src/core/agent-verdict.ts',
    find: 'return !!got && got.length === want.length && got.every((w, i) => w === want[i]);', replace: 'return !!c;',
    test: 'src/core/agent-verdict.test.ts', names: 'łańcuch hooka|shim pod powłoką w tle' },
  { what: 'przerwane narzędzie nigdy nie wygasa (dropStaleTools nic nie robi)', file: 'src/core/agent-verdict.ts',
    find: 'for (const [key, at] of [...map]) if (now - at > maxAgeMs) map.delete(key);', replace: 'void now;',
    test: 'src/core/agent-verdict.test.ts', names: 'Esc w trakcie narzędzia' },
  { what: 'limit przerwanego narzędzia nieskończony', file: 'src/core/agent-verdict.ts',
    find: 'export const TOOL_STALE_MS = 30_000;', replace: 'export const TOOL_STALE_MS = Infinity;',
    test: 'src/core/agent-verdict.test.ts', names: 'Esc w trakcie narzędzia' },
  { what: 'PostToolUse nie zdejmuje wpisu prośby bez tool_use_id', file: 'src/core/agent-verdict.ts',
    find: '    map.delete(`#${tool ?? ""}`);\n  }', replace: '  }',
    test: 'src/core/agent-verdict.test.ts', names: 'prośba o zgodę bez tool_use_id' },
  { what: 'R2 znów przepuszcza sam tty', file: 'src/core/agent-verdict.ts',
    find: '!f.terminalApp && !f.loginShell)', replace: '!f.tty && !f.terminalApp)',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'korzenie drzewa usługi bez filtra stanu zadania', file: 'src/multiplayer/flow.ts',
    find: '        if (!running && c.ended !== false) continue;\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'korzenie' },
  { what: 'korzenie sprzed restartu bez potwierdzenia procesu', file: 'src/multiplayer/flow.ts',
    find: 'return !!fresh && p.res === "same";', replace: 'return true;',
    test: 'src/core/agent-verdict.test.ts', names: 'korzenie' },
  { what: 'korzenie sprzed restartu odrzucone bez sprawdzenia', file: 'src/multiplayer/flow.ts',
    find: '        if (this.provenSame(t.id, pid, c.started, c.bin)) out.push(pid);\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'korzenie po restarcie' },
  { what: 'shim pod Claude\'em poręcza prompt', file: 'src/core/agent-verdict.ts',
    find: '    if (at > 0 && agent === "claude") return false;\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'shim pod claude' },
  { what: 'launcher z innym --agent niż agent nad nim', file: 'src/core/agent-verdict.ts',
    find: '  if (agent !== undefined && m[3] !== agent) return false;\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'shim pod claude|łańcuch hooka' },
  { what: 'polecenie powłoki hooka porównane bez podziału jak w sh', file: 'src/core/agent-verdict.ts',
    find: 'const got = shellSplit(shell.args.slice(c[0].length));', replace: 'const got = shell.args.slice(c[0].length).split(" ");',
    test: 'src/core/agent-verdict.test.ts', names: 'łańcuch hooka' },
  { what: 'rozstrzygnięcie zgody nie odświeża wieku wpisu narzędzia', file: 'src/core/agent-verdict.ts',
    find: '    map.delete(ask.key);\n    map.set(ask.key, this.now());\n', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'zgoda rozstrzygnięta' },
  { what: 'R2 bez powłoki logowania z flagą -l', file: 'src/core/agent-verdict.ts',
    find: '&& flags.some((f) => LOGIN_FLAGS.has(f))\n', replace: '&& false\n',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje powłokę z -l i skryptem za powłokę logowania', file: 'src/core/agent-verdict.ts',
    find: '&& flags.every((f) => LOGIN_SHELL_FLAGS.has(f)) ', replace: '',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 bez terminali Fleet, Nova i Emacs', file: 'src/core/agent-verdict.ts',
    find: '|Fleet|Nova|Emacs"', replace: '"',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje zsh -l bez tty albo pod launchd', file: 'src/core/agent-verdict.ts',
    find: '\n    && !!p.tty && p.ppid !== 1;', replace: ';',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje zsh -l bez tty', file: 'src/core/agent-verdict.ts',
    find: '&& !!p.tty && p.ppid !== 1;', replace: '&& p.ppid !== 1;',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje zsh -l pod launchd', file: 'src/core/agent-verdict.ts',
    find: '&& !!p.tty && p.ppid !== 1;', replace: '&& !!p.tty;',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje pakiet terminala w katalogu tymczasowym', file: 'src/core/agent-verdict.ts',
    find: '(TERMINAL_APP_RE.test(p.exe) && !TEMP_DIR_RE.test(p.exe))', replace: 'TERMINAL_APP_RE.test(p.exe)',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje ścieżkę z członem ..', file: 'src/core/agent-verdict.ts',
    find: '(?:\\/|$)|\\/\\.\\.?(?:\\/|$)/i;', replace: '(?:\\/|$)/i;',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje pakiet terminala bez /Contents/', file: 'src/core/agent-verdict.ts',
    find: '+ ")\\\\.app/Contents/", "i");', replace: '+ ")\\\\.app/", "i");',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje obcą nazwę z przedrostkiem JetBrains', file: 'src/core/agent-verdict.ts',
    find: '|Rider|DataGrip|Android Studio)"', replace: '|Rider|DataGrip|Android Studio)[^/]*"',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'R2 uznaje dowolne słowo po spacji w nazwie JetBrains', file: 'src/core/agent-verdict.ts',
    find: '|Canary|\\\\d{4}', replace: '|Canary|\\\\w+|\\\\d{4}',
    test: 'src/core/agent-verdict.test.ts', names: 'człowiek w każdym znanym terminalu' },
  { what: 'poręczenie promptu nie zużywa się przy pierwszym dojściu zdarzenia', file: 'src/core/agent-verdict.ts',
    find: 'this.vouchedEvents.delete(ev)', replace: 'this.vouchedEvents.has(ev)',
    test: 'src/core/agent-verdict.test.ts', names: 'poręczenie należy do jednego zdarzenia' },
  { what: 'poręczenie promptu po chwili zdarzenia zamiast po samym zdarzeniu', file: 'src/core/agent-verdict.ts',
    find: 'this.onPrompt(ev.sid, typeof ev.at === "number" ? ev.at : this.now(), this.vouchedEvents.delete(ev));',
    replace: 'this.onPrompt(ev.sid, typeof ev.at === "number" ? ev.at : this.now(), this.vouchedEvents.delete(ev) || undefined);',
    test: 'src/core/agent-verdict.test.ts', names: 'poręczenie należy do jednego zdarzenia' },
  { what: 'poręczenie promptu dowolnej sesji z ciała', file: 'src/core/hook-intake.ts',
    find: 'vouchSid !== null && ev.kind === "prompt" && ev.sid.toLowerCase() === vouchSid.toLowerCase()', replace: 'ev.kind === "prompt"',
    test: 'src/core/agent-verdict.test.ts', names: 'podrobiony UserPromptSubmit' },
  { what: 'zdarzenie bez zmiany stanu sesji nie dochodzi do tur', file: 'src/core/hook-intake.ts',
    find: 'if (!result?.changed && this.turns)', replace: 'if (false && this.turns)',
    test: 'src/core/agent-verdict.test.ts', names: 'w tej samej milisekundzie' },
  { what: 'cel session.* z ciała żądania zamiast z sesji wołającego', file: 'src/core/agent-routes.ts',
    find: 'const caller = forSession && callerSid ? withSession(from, callerSid) : from;',
    replace: 'const caller = forSession ? { ...from, sid: typeof body.sid === "string" ? body.sid : callerSid ?? "" } : from;',
    test: 'src/core/agent-routes.test.ts', names: 'session\\.\\*: cel' },
  { what: 'zmiana session.* bez sesji wołającego idzie do aplikacji', file: 'src/core/agent-routes.ts',
    find: '  if (forSession && !callerSid) { refuse(res, "no-session"); return true; }\n', replace: '',
    test: 'src/core/agent-routes.test.ts', names: 'session\\.\\*: wołający bez sesji' },
  { what: 'odczyt session.* bez sesji wołającego nie odmawia', file: 'src/core/agent-routes.ts',
    find: '  if (sessionKeys.length && !plainKeys.length && !callerSid) { refuse(res, "no-session"); return true; }\n', replace: '',
    test: 'src/core/agent-routes.test.ts', names: 'session\\.\\*: wołający bez sesji' },
  { what: 'pełna sesja wołającego w ramce zwykłej zmiany', file: 'src/core/agent-routes.ts',
    find: 'ask: parsed.ask, from: caller, origin', replace: 'ask: parsed.ask, from: callerSid ? withSession(from, callerSid) : from, origin',
    test: 'src/core/agent-routes.test.ts', names: 'session\\.\\*: cel' },
  { what: 'PreToolUse w folderze przewodnika bez odmowy strażnika', file: 'src/core/hook-intake.ts',
    find: '        if (v === "deny") { answer(guidePreToolDenyOutput()); return; }\n', replace: '',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse w folderze przewodnika' },
  { what: 'strażnik ogląda tylko PermissionRequest (PreToolUse poza nim)', file: 'src/core/guide-bash-guard.ts',
    find: 'const GUIDE_EVENTS = new Set(["PermissionRequest", "PreToolUse"]);', replace: 'const GUIDE_EVENTS = new Set(["PermissionRequest"]);',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse w folderze przewodnika' },
  { what: 'strażnik przepuszcza nawiasy (zsh: =(…) i kwalifikator globu wykonują polecenie)', file: 'src/core/guide-bash-guard.ts',
    find: '/[;&|<>`()\\n\\r\\u0000]/', replace: '/[;&|<>`\\n\\r\\u0000]/',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse w folderze przewodnika' },
  { what: 'strażnik ogląda tylko Bash (Monitor poza nim)', file: 'src/core/guide-bash-guard.ts',
    find: 'export const GUIDE_SHELL_TOOLS: readonly string[] = ["Bash", "Monitor"];', replace: 'export const GUIDE_SHELL_TOOLS: readonly string[] = ["Bash"];',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse Monitor' },
  { what: 'Monitor w folderze przewodnika idzie predykatem Bash', file: 'src/core/guide-bash-guard.ts',
    find: '  if (r.tool_name !== "Bash") return "deny";\n', replace: '',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse Monitor' },
  { what: 'tryb auto z hookiem strażnika tylko dla Bash (bez Monitor)', file: 'src/core/spawn.ts',
    find: 'export const GUIDE_HOOK_MATCHER = "Bash|Monitor";', replace: 'export const GUIDE_HOOK_MATCHER = "Bash";',
    test: 'src/core/spawn-mode.test.ts', names: 'spawn przewodnika przez Terminal.app' },
  { what: 'tryb uprawnień startu spoza listy {auto} przyjęty', file: 'src/core/spawn.ts',
    find: '  if (mode !== null && (typeof mode !== "string" || !SPAWN_PERMISSION_MODES.includes(mode))) return bad("permissionMode");\n', replace: '',
    test: 'src/core/spawn-mode.test.ts', names: 'parseSpawnRequest: permissionMode' },
  { what: 'polecenie Terminal.app z trybem spoza listy {auto}', file: 'src/terminal-app.ts',
    find: '  if (mode !== null && mode !== "auto") return null;\n', replace: '',
    test: 'src/core/spawn-mode.test.ts', names: 'spawnCommand: --permission-mode' },
  { what: 'flaga trybu auto dla folderu innego niż przewodnik', file: 'src/core/spawn.ts',
    find: '  if (!inGuide || provider !== "claude" || env.port === null) return { ok: true, mode: null };', replace: '  if (provider !== "claude" || env.port === null) return { ok: true, mode: null };',
    test: 'src/core/spawn-mode.test.ts', names: 'spawn poza folderem przewodnika' },
  { what: 'żądany tryb auto poza folderem przewodnika przyjęty', file: 'src/core/spawn.ts',
    find: '  if (requested !== undefined && (!inGuide || provider !== "claude")) return { ok: false };\n', replace: '',
    test: 'src/core/spawn-mode.test.ts', names: 'spawn poza folderem przewodnika' },
  { what: 'tryb auto bez progu wersji Claude Code', file: 'src/core/spawn.ts',
    find: '  if (claudeVersionAtLeast(env.claudeVersion, GUIDE_AUTO_MIN_CLAUDE) !== true) return { ok: true, mode: null };\n', replace: '',
    test: 'src/core/spawn-mode.test.ts', names: 'spawn przewodnika przez Terminal.app' },
  { what: 'tryb auto bez hooka strażnika w regułach folderu', file: 'src/core/spawn.ts',
    find: 'mode: guideHookInstalled(settings, env.port) ? "auto" : null', replace: 'mode: "auto"',
    test: 'src/core/spawn-mode.test.ts', names: 'bez hooka strażnika' },
  { what: 'strażnik odmawia w folderze o tej samej nazwie w innym miejscu (PreToolUse)', file: 'src/core/guide-bash-guard.ts',
    find: '  if (!inGuide) return null;\n', replace: '',
    test: 'src/core/guide-pretool.test.ts', names: 'PreToolUse poza folderem przewodnika' },
  { what: 'strażnik odmawia w folderze o tej samej nazwie w innym miejscu (PermissionRequest)', file: 'src/core/guide-bash-guard.ts',
    find: '  if (!inGuide) return null;\n', replace: '',
    test: 'src/core/guide-bash-guard.test.ts', names: 'poza folderem przewodnika strażnik nie ma zdania' },
  { what: 'Codex w folderze przewodnika dostaje tryb auto (droga hosta)', file: 'src/core/spawn.ts',
    find: '  if (!inGuide || provider !== "claude" || env.port === null) return { ok: true, mode: null };', replace: '  if (!inGuide || env.port === null) return { ok: true, mode: null };',
    test: 'src/core/spawn-mode.test.ts', names: 'spawn przewodnika przez host wtyczki' },
  { what: 'modularos log wypuszcza wartość personal', file: 'src/agent-cli/main.ts',
    find: 'cleanValue(op, e.value, false) ?? "unknown"', replace: 'cleanValue(op, e.value, true) ?? "unknown"',
    test: 'src/agent-cli/main.test.ts', names: 'log: wartość personal' },
];

/** Wtyczka esbuild podmieniająca jeden fragment jednego pliku. */
function mutate(m) {
  const target = join(root, m.file);
  return {
    name: 'mutation',
    setup(b) {
      b.onLoad({ filter: /\.ts$/ }, (args) => {
        if (resolve(args.path) !== target) return undefined;
        const src = readFileSync(target, 'utf8');
        const n = src.split(m.find).length - 1;
        if (n !== 1) throw new Error(`mutacja "${m.what}": fragment występuje ${n} razy w ${m.file}`);
        return { contents: src.replace(m.find, m.replace), loader: 'ts' };
      });
    },
  };
}

const dir = mkdtempSync(join(tmpdir(), 'agent-mut-'));
const env = { ...process.env, MC_DAEMON_ROOT: root };
try {
  const out = join(dir, 'mut.test.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [join(root, 'src/core/agent-mutations.test.ts')], outfile: out, });
  const r = spawnSync(process.execPath, ['--test', '--test-reporter=spec', out], { stdio: 'inherit', env });
  let failed = (r.status ?? 1) !== 0;
  for (const [i, m] of MUTATIONS.entries()) {
    const plain = join(dir, `plain-${i}.test.cjs`);
    const mutant = join(dir, `mutant-${i}.test.cjs`);
    await build({ ...DOCKD_BUILD, entryPoints: [join(root, m.test)], outfile: plain });
    await build({ ...DOCKD_BUILD, plugins: [mutate(m), ...(DOCKD_BUILD.plugins ?? [])], entryPoints: [join(root, m.test)], outfile: mutant });
    const args = (f) => ['--test', `--test-name-pattern=${m.names}`, '--test-reporter=dot', f];
    const base = spawnSync(process.execPath, args(plain), { stdio: 'ignore', env });
    const mut = spawnSync(process.execPath, args(mutant), { stdio: 'ignore', env });
    const ok = base.status === 0 && mut.status !== 0;
    if (!ok) failed = true;
    console.log(`${ok ? 'ok  ' : 'FAIL'} mutacja: ${m.what} (bez mutacji: ${base.status === 0 ? 'zielone' : 'czerwone'}, z mutacją: ${mut.status === 0 ? 'zielone' : 'czerwone'})`);
  }
  process.exitCode = failed ? 1 : 0;
} finally { rmSync(dir, { recursive: true, force: true }); }
