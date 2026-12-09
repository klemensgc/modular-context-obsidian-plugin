/** `dockd telemetry status|off [--json]`. `main.ts` oddaje tu `argv.slice(1)`, gdy `argv[0] === "telemetry"`.
 *
 *  - `status`: widok z tego procesu (pliki, zmienne, token budowy). Stanu przełącznika z aplikacji polecenie nie zna
 *    (żyje w pamięci usługi), więc bez ramki bramka jest tu zawsze zamknięta, a tekst to mówi.
 *  - `off`: zapis `enabled: false` w pliku stanu. Polecenia `on` nie ma: włącza wyłącznie gest w aplikacji.
 *  Identyfikatora polecenie nigdy nie tworzy; reset jest tylko w aplikacji. Kody: 0 OK, 2 błąd użycia, 1 I/O. */
import { decide, envOff, type Channel } from "./telemetry/gate";
import { SCHEMA } from "./telemetry/schema";
import { lockFilePresent, readFileState, readInstallId, telemetryFiles, writeOff, type TelemetryFiles } from "./telemetry/state";

export const TELEMETRY_USAGE = "usage: telemetry status [--json]\n"
  + "       telemetry off [--json]\n"
  + "There is no `dockd` command in your PATH. Run it with the Node that ships inside the app, for example:\n"
  + "  /Applications/moduleONE.app/Contents/Helpers/node /Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs telemetry off\n"
  + "There is no `on`: reports are turned on only in the app (Settings › About).\n"
  + "To turn reports off with a variable, put MO_TELEMETRY=0, MODULAROS_TELEMETRY_DISABLED=1 or DO_NOT_TRACK=1\n"
  + "in ~/.zprofile (the app does not read ~/.zshrc) and restart modularOS. A variable set in a single terminal\n"
  + "window does not reach the service, so use the switch in the app or the command above instead.\n";

export interface TelemetryIo {
  out(s: string): void;
  err(s: string): void;
  env: Record<string, string | undefined>;
  home: string;
  /** Token projektu z budowy (pusty = ta budowa nic nie wysyła). */
  token: string;
  /** Kanał budowy (`SERVICE_CHANNEL`); brak = `other`. */
  channel?: Channel;
}

export function telemetryFilesFromEnv(env: Record<string, string | undefined>, home: string): TelemetryFiles {
  const dock = env.MC_DOCK_DIR?.trim();
  return telemetryFiles({ home, dockDir: dock || null });
}

function statusDoc(io: TelemetryIo, f: TelemetryFiles) {
  const lock = lockFilePresent(f);
  const envVar = envOff(io.env);
  const file = readFileState(f);
  const d = decide({ token: io.token, channel: io.channel ?? "other", devToken: false, sandbox: !!io.env.MC_DOCK_DIR?.trim(),
    lockFile: lock, envOff: envVar !== null, fileOff: file.off, offSeen: false, remote: null, app: null,
    noticeVersionRequired: SCHEMA.notice_version });
  return { schema: 1, errors: d.errors, usage: d.usage, lockFile: lock, envVar, fileOff: file.off, installId: readInstallId(f) };
}

const WHY: Record<string, string> = {
  "token-empty": "This build sends nothing.",
  channel: "This build sends nothing (unofficial channel).",
  sandbox: "Sandbox directory: nothing is sent.",
  "lock-file": "Turned off by a file on this Mac.",
  env: "Turned off by an environment variable.",
  "file-off": "Turned off.",
  "off-seen": "Turned off on this Mac.",
  "remote-off": "Paused remotely.",
  "no-app-frame": "Off until the app starts the service.",
  "app-off": "Turned off in the app.",
  "notice-not-shown": "Off until the notice is shown.",
  "usage-not-asked": "Usage statistics off.",
  open: "On.",
};

export function telemetryMain(argv: string[], io: TelemetryIo): number {
  if (argv.includes("--help") || argv.includes("-h")) { io.out(TELEMETRY_USAGE); return 0; }
  const json = argv.includes("--json");
  const rest = argv.filter((a) => a !== "--json");
  if (rest.length !== 1 || (rest[0] !== "status" && rest[0] !== "off")) { io.err(TELEMETRY_USAGE); return 2; }
  const f = telemetryFilesFromEnv(io.env, io.home);
  if (rest[0] === "off") {
    try { writeOff(f); } catch { io.err("dockd telemetry: cannot write the state file\n"); return 1; }
  }
  const doc = statusDoc(io, f);
  if (json) { io.out(JSON.stringify(doc) + "\n"); return 0; }
  const lines = [
    rest[0] === "off" ? "Usage and error reports: turned off." : `Usage and error reports: ${WHY[doc.errors.reason] ?? doc.errors.reason}`,
    `Installation ID: ${doc.installId ?? "none"}`,
  ];
  if (doc.envVar) lines.push(`Variable: ${doc.envVar}`);
  io.out(lines.join("\n") + "\n");
  return 0;
}
