/** @mc/daemon — rdzeń tablicy agentów. Re-eksportuje symbole, których używają
 *  klienci (plugin Obsidiana i jego skrypty deweloperskie). */

export {
  startDockServer,
  DOCK_SETTINGS_DEFAULTS,
  applyDockSettingsPatch,
  sanitizeDockSettings,
  type DockAgent,
  type DockBoardSettings,
  type DockFocusResult,
  type DockGroup,
  type DockMasterSettings,
  type DockResumeResult,
  type DockServerHandle,
  type DockSettingsPatch,
} from "./core/dock-server";

export {
  ClaudeAgentsSource,
  resolveClaudeBin,
  transcriptPath,
  type ClaudeAgentInfo,
  type TranscriptInfo,
} from "./core/claude-agents";

export { DockSessionRegistry } from "./core/dock-sessions";
export { AgentJudge, type JudgeVerdict } from "./core/judge";
export { focusHost, hostOfTable, type HostApp } from "./core/host-app";
export { WorkflowReader } from "./core/workflows";

export {
  buildDockAgent,
  dedupeClaudeAgents,
  finalizeDockAgents,
  isCliPlaceholder,
  isFallbackDockName,
  type DockTerminalFacts,
} from "./core/dock-model";

export { ClaudeConnectionMonitor } from "./core/connection";
export { hasSingleLineClaudeInput, isLiveProcessDescendant, sendAtVerifiedPrompt, tableDescendant } from "./core/terminal-input";
export { Commander } from "./core/commander";
export { hasCommanderInput, sendCommanderAtVerifiedPrompt } from "./core/commander-input";

// Używane przez okno tablicy w pluginie (dock-window.ts).
export { allowsDockMicrophone } from "./core/dock-permissions";

// Używane przez skrypty deweloperskie pluginu (podgląd i przegląd designu).
export { DOCK_PAGE_HTML } from "./core/dock-page";
export { getDockAsset } from "./core/dock-assets";
export { type DockRequest } from "./core/control-bridge";

// Tabela procesów (krok 5) — jeszcze niepodpięta do serwera tablicy.
export { ProcTable } from "./proc-table";
export { type ProcInfo } from "./proc-table";
export { type AgentProcess } from "./proc-table";
export { type ProcHost } from "./proc-table";
export { type ProcHostApp } from "./proc-table";
export { type ProcTableOptions } from "./proc-table";

// Reduktor stanu sesji z hooków (krok 6) — jeszcze niepodpięty do serwera.
export { reduce } from "./state";
export { emptyState } from "./state";
export { snapshotForStorage } from "./state";
export { restoreFromStorage } from "./state";
export { cliPhase } from "./state";
export { type Phase } from "./state";
export { type SessionRec } from "./state";
export { type State } from "./state";
export { type AgentEvent } from "./state";
export { normalizeHook } from "./hooks-ingest";
export { type HookMeta } from "./hooks-ingest";

// Magazyn stanu sesji i przyjmowanie hooków (krok 7) — serwer przyjmuje je przez DockServerHooks.sessions.
export { SessionStore } from "./session-store";
export { type SessionStoreOptions } from "./session-store";
export { type SessionDispatchResult } from "./session-store";
export { type SessionChangeListener } from "./session-store";
export { ROLLOUT_MARGIN_MS } from "./state";
export { type CliSessionInfo } from "./state";
export { type ProcSessionInfo } from "./state";
export { HookIntake } from "./core/hook-intake";
export { type HookStats } from "./core/hook-intake";
export { type HookTerminal } from "./core/hook-intake";
export { DECIDE_DEDUPE_MS, HASH_DEDUPE_MS } from "./core/hook-intake";
export { type DockServerHooks } from "./core/dock-server";
export { type DockServerOptions } from "./core/dock-server";

// Rdzeń tablicy w trybie embedded (krok 8): cała logika dawnego kleju z main.ts pluginu.
export { DockCore } from "./dock-core";
export { DOCK_DEFAULT_PORT } from "./dock-core";
export { readDockSettings } from "./dock-core";
export { readDockMaster } from "./dock-core";
export { dockSettingsToData } from "./dock-core";
export { type DockCoreDeps } from "./dock-core";
export { type DockSettingsPersistence } from "./dock-core";
export { type ClaudeFeed } from "./dock-core";
export { OwnerIdleSampler } from "./owner-idle";
export { readHidIdleMs } from "./owner-idle";
export { hookBucket } from "./core/dock-model";
export { type DockFacts } from "./core/dock-model";
export { type DockSessionFacts } from "./core/dock-model";

// Demon dockd (krok 9): ścieżki, ramki gniazda host.sock i lock — używane też przez plugin
// (tryb dockBackend "daemon"). CLI (main.ts) i składanie demona (daemon.ts) nie są eksportowane.
export { resolveDockPaths, DockPathsError, DOCK_LABEL, type DockPaths } from "./paths";
export {
  NdjsonDecoder, encodeFrame, parseDaemonFrame, parseHostFrame, sanitizeFact, termIdPattern,
  HOST_PROTOCOL, HOST_LINE_MAX_BYTES, HOST_TIMING, HOST_RPC_TIMEOUT_MS,
} from "./host-wire";
export { liveDockdLock, readLock, type LockInfo } from "./lock";
export { HostRegistry, RemoteHost, VIEW_STRIDE } from "./hosts";
