/** Normalizacja surowego JSON-a z hooka Claude Code (2.1.x) albo Codexa (0.153.x)
 *  do jednego zdarzenia AgentEvent dla reduktora (state.ts). Czysta funkcja.
 *
 *  Tolerancyjnie: brak wymaganego pola lub nieznane zdarzenie → null, nieznane
 *  pola są ignorowane, zbyt długie teksty przycinane. Treści poufne — prompt,
 *  tool_input, tool_response, message/title notyfikacji, error_details — nigdy
 *  nie trafiają do zdarzenia; zostają tylko nazwy, identyfikatory i krótki
 *  początek ostatniej odpowiedzi asystenta (dla „skończył: …” na tablicy). */
import { MESSAGE_HEAD_MAX, PERMISSION_MODES, type AgentEvent, type AgentKind, type PermissionMode, type StartSource, type TerminalMeta } from "./state";

export interface HookMeta {
  /** Czas odbioru przez demona (ms) — jedyny zegar zdarzenia. */
  receivedAt: number;
  /** Z nagłówków X-MC-Terminal / X-MC-Term-Session / X-MC-Term-Program. */
  terminal?: { mcTerminalId?: string | null; termSessionId?: string | null; termProgram?: string | null };
  agent: AgentKind;
  /** Hook przechodzi przez mostek decyzji (control-bridge) i czeka na odpowiedź z tablicy. */
  decision?: boolean;
  /** requestId nadany przez mostek (DockRequest.id). Bez niego: bridge_request_id z payloadu. */
  requestId?: string | null;
}

const SID_RE = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;
const START_SOURCES: StartSource[] = ["startup", "resume", "clear", "compact", "fork"];

function obj(v: unknown): v is Record<string, unknown> {
  return !!v && typeof v === "object" && !Array.isArray(v);
}

/** Jedna linia, bez znaków sterujących, przycięta; pusty → null. */
function line(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  // eslint-disable-next-line no-control-regex
  const t = v.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim();
  if (!t) return null;
  return t.length > max ? t.slice(0, max - 1) + "…" : t;
}

/** Ścieżka lub id: bez przycinania (ucięta ścieżka byłaby fałszywa), za długie → null. */
function exact(v: unknown, max: number): string | null {
  return typeof v === "string" && v.length > 0 && v.length <= max && !/[\u0000-\u001f]/.test(v) ? v : null;
}

function model(v: unknown): string | null {
  if (obj(v)) return line(v.id, 120) ?? line(v.display_name, 120);
  return line(v, 120);
}

function terminalOf(meta: HookMeta): TerminalMeta | undefined {
  const t = meta.terminal;
  if (!obj(t)) return undefined;
  const out: TerminalMeta = {
    mcTerminalId: exact(t.mcTerminalId, 256),
    termSessionId: exact(t.termSessionId, 256),
    termProgram: line(t.termProgram, 64),
  };
  return out.mcTerminalId || out.termSessionId || out.termProgram ? out : undefined;
}

export function normalizeHook(payload: unknown, meta: HookMeta): AgentEvent | null {
  if (!obj(payload) || !meta || typeof meta.receivedAt !== "number" || !Number.isFinite(meta.receivedAt)) return null;
  const agent: AgentKind = meta.agent === "codex" ? "codex" : "claude";
  const sid = typeof payload.session_id === "string" && SID_RE.test(payload.session_id) ? payload.session_id : null;
  const name = typeof payload.hook_event_name === "string" ? payload.hook_event_name : null;
  if (!sid || !name) return null;

  const terminal = terminalOf(meta);
  const base = {
    sid, agent, at: meta.receivedAt,
    cwd: exact(payload.cwd, 8192),
    transcriptPath: exact(payload.transcript_path, 8192),
    ...(terminal ? { terminal } : {}),
    // WP-GLAUKA-ROZMOWA §5.7: sama nazwa trybu (enum); inne wartości → null. Brak pola w payloadzie = brak klucza.
    ...(typeof payload.permission_mode === "string"
      ? { permissionMode: PERMISSION_MODES.includes(payload.permission_mode as PermissionMode) ? payload.permission_mode as PermissionMode : null } : {}),
  };
  const toolName = line(payload.tool_name, 160);
  const toolUseId = exact(payload.tool_use_id, 256);
  const requestId = exact(meta.requestId, 160) ?? exact(payload.bridge_request_id, 160);

  switch (name) {
    case "SessionStart": {
      const source = START_SOURCES.includes(payload.source as StartSource) ? (payload.source as StartSource) : "startup";
      return { ...base, kind: "session.start", source,
        title: line(payload.session_title, 200), model: model(payload.model) };
    }
    case "UserPromptSubmit":
      return { ...base, kind: "prompt" };
    case "PreToolUse":
    case "PermissionRequest":
      if (!toolName) return null;
      if (meta.decision) {
        if (!requestId) return null; // decyzja bez identyfikatora nie da się rozliczyć
        return { ...base, kind: "decision.requested", requestId, toolName, toolUseId, agentId: exact(payload.agent_id, 256) };
      }
      if (name === "PreToolUse") return { ...base, kind: "tool.pre", toolName, toolUseId };
      return agent === "codex"
        ? { ...base, kind: "codex.permission", toolName, toolUseId }
        : { ...base, kind: "permission.shown", toolName, toolUseId };
    case "PostToolUse":
    case "PostToolUseFailure":
      if (!toolName) return null;
      return { ...base, kind: "tool.post", toolName, toolUseId, failed: name === "PostToolUseFailure" };
    case "Notification": {
      const type = line(payload.notification_type, 64);
      return type ? { ...base, kind: "notification", type } : null;
    }
    case "Stop": {
      // Shim v2 (--observe) wysyła już przycięty początek jako last_assistant_head.
      const messageHead = line(typeof payload.last_assistant_message === "string"
        ? payload.last_assistant_message : payload.last_assistant_head, MESSAGE_HEAD_MAX);
      // Claude Code: polecenia w tle, które jeszcze biegną (sam licznik; opis i polecenie nie trafiają do zdarzenia).
      const background = Array.isArray(payload.background_tasks)
        ? payload.background_tasks.filter((b) => obj(b) && b.status === "running").length : 0;
      return agent === "codex" ? { ...base, kind: "codex.stop", messageHead }
        : { ...base, kind: "stop", messageHead, ...(background > 0 ? { background: Math.min(background, 64) } : {}) };
    }
    case "StopFailure": {
      // Tylko klasa błędu; error_details bywa treścią odpowiedzi API.
      const err = obj(payload.error) ? line(payload.error.type, 80) ?? line(payload.error.name, 80) : line(payload.error, 80);
      return { ...base, kind: "stop.failure", error: err ?? "unknown" };
    }
    case "SubagentStart":
    case "SubagentStop": {
      const agentId = exact(payload.agent_id, 256);
      if (!agentId) return null;
      return { ...base, kind: name === "SubagentStart" ? "subagent.start" : "subagent.stop", agentId };
    }
    case "PreCompact":
      return { ...base, kind: "compact.pre" };
    case "PostCompact":
      return { ...base, kind: "compact.post" };
    case "SessionEnd":
      return { ...base, kind: "session.end", reason: line(payload.reason, 64) ?? "other" };
    case "Interrupt":
      return agent === "codex" ? { ...base, kind: "codex.interrupt" } : null;
    default:
      return null;
  }
}
