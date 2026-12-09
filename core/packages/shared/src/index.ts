/** @mc/shared — portable modules shared between Obsidian plugin and Electron app. */

export {
  SESSION_GLYPHS,
  SLOT_COUNT,
  type FullscreenLayout,
  type DisplayMode,
  type SessionGlyph,
} from "./ui/glyphs";

export {
  buildXtermTheme,
  type XtermThemeColors,
  type XtermThemeOptions,
} from "./ui/xterm-theme";

export {
  BookmarkManager,
  type Bookmark,
} from "./ui/BookmarkManager";

export {
  FullscreenManager,
  type FullscreenAdapter,
  type FullscreenContextMenuItem,
} from "./ui/FullscreenManager";

export { PTY_HELPER_SOURCE } from "./terminal/pty-helper-loader";

export {
  spawnPtyShell,
  buildPtyEnv,
  type PtySpawnOptions,
  type PtySpawnResult,
} from "./terminal/pty-spawn";

export {
  type VaultAdapter,
  type FileEntry,
  type VaultEvent,
} from "./vault/VaultAdapter";

export {
  AgentTracker,
  type TrackedSession,
  type TrackableSession,
  type TransitionReason,
  MIN_DWELL_MS,
  IDLE_PROMPT_MS,
  IDLE_SAFETY_MS,
  REVIVE_BYTES,
  REVIVE_WINDOW_MS,
  AUTO_DETECT_WINDOW_MS,
  EXT_WAITING_MIN_AGE_MS,
  EXT_IDLE_MIN_AGE_MS,
  REVIEW_MAX_MS,
  reviewExpired,
} from "./agent/AgentTracker";

export {
  ClaudeSessionRegistry,
  type ClaudeRegistryEntry,
  type ClaudeSessionStatus,
} from "./agent/SessionRegistry";

// Google Workspace types (W1 + W2 + multi-account)
export {
  type StoredTokens,
  type OAuthConfig,
  type TokenStorageMethod,
  type TokensMeta,
  type GoogleWorkspaceScope,
  type AccountId,
  type AccountIndex,
  type AccountsIndex,
  type MultiTokenStorage,
  MCGoogleError,
  GOOGLE_WORKSPACE_SCOPES,
  emailToAccountFilename,
  normalizeAccountId,
  computeMissingScopes,
} from "./google/types";

// Session snapshots (smart restore picker)
export {
  type SessionSnapshot,
  type RestoreState,
  type RestoreLayout,
  RESTORE_STATE_VERSION,
  emptyRestoreState,
} from "./session/snapshot";

// Skill library (registry fetch + install + prereq gating)
export {
  SKILL_REGISTRY_URL,
  SKILL_BASE_URL,
  CATEGORY_META,
  type SkillDef,
  type RegistrySkill,
  type RegistryData,
  type InstalledSkillInfo,
} from "./skills/types";

export {
  SkillRegistry,
  type SkillRegistryHost,
} from "./skills/SkillRegistry";

export {
  evaluateSetupFlag,
  checkSkillPrereqs,
} from "./skills/setup-flags";

export {
  sendWhenReady,
  type PromptWatchProcess,
  type PromptWatchOptions,
} from "./skills/prompt-watch";

export {
  buildOnboardingPrompt,
  type OnboardingMission,
} from "./skills/onboarding-prompt";

export {
  buildConnectionPrompt,
  type ConnectionKind,
} from "./skills/connection-prompts";

// Tablica agentów (dock): czyste reguły tekstu, weryfikowane wpisywanie, protokół host ↔ daemon
export {
  NUDGE_DELAY_MS,
  NUDGE_MAX_CHARS,
  NUDGE_DENY,
  COMMANDER_MAX_MESSAGE,
  validCommanderPrompt,
  TERMINAL_LINE_MAX_CHARS,
  TERMINAL_APP_MAX_CHARS,
  TERMINAL_UNSAFE_CHARS,
  validTerminalLine,
} from "./dock/text-rules";

export {
  hasSingleLineClaudeInput,
  hasEmptyClaudePromptOnScreen,
  hasClaudeDimPlaceholder,
  isClaudeFreshSessionHint,
  CLAUDE_FRESH_HINT_RE,
  claudeEditorRowsOnScreen,
  claudeEditorShowsOnScreen,
  sendAtVerifiedPrompt,
  hasCommanderInput,
  hasCodexInput,
  sendCommanderAtVerifiedPrompt,
  validVerifiedText,
  type TerminalInputBuffer,
  type TerminalInputLine,
  type TerminalInputCell,
  type ScreenPromptOptions,
  type VerifiedSendOptions,
} from "./dock/verified-input";

export { dockLastLine } from "./dock/last-line";

export {
  type HostHello,
  type HostTerminalFact,
  type HostTrackerFact,
  type HostSendMode,
  type HostAgent,
  type HostRefusal,
  type HostOpenResult,
  type TerminalHost,
  HOST_PROTOCOL,
  HOST_LINE_MAX_BYTES,
  HOST_TIMING,
  HOST_KEEPALIVE,
  HOST_RPC_TIMEOUT_MS,
  type HostHelloFrame,
  type HostPongFrame,
  type DaemonPingFrame,
  type HostFactsFrame,
  type HostResultFrame,
  type HostFrame,
  type DaemonWelcomeFrame,
  type DaemonErrorFrame,
  type HostCmdArgs,
  type HostCmdValue,
  type HostCmdOp,
  type DaemonCmdFrame,
  type DaemonFrame,
  type HostCap,
  HOST_CAPS,
  type HostAppChange,
  type HostAppCaller,
  type HostAppDoResult,
  type HostAppReason,
  type HostAppLogEntry,
  HOST_APP_REASONS,
} from "./dock/host-protocol";

export {
  type ProjectKind,
  type ProjectState,
  type AgentProjectRef,
  type ProjectRow,
  type SpawnProvider,
  type SpawnTarget,
  type SpawnCaps,
  type SpawnRequest,
  type SpawnResult,
  PROJECT_STATE_RANK,
  ANY_PROJECT_ID_RE,
  GROUP_ID_RE,
  PROJECT_NAME_MAX,
  SPAWN_PROMPT_MAX,
  SPAWN_RATE,
  PROJECT_GROUPS_MAX,
  PROJECT_GROUP_PATHS_MAX,
  PROJECTS_LIST_MAX,
  SPAWN_PROVIDERS,
  SPAWN_TARGETS,
  normalizeSpawnPrompt,
  normalizeProjectName,
} from "./dock/projects-contract";
