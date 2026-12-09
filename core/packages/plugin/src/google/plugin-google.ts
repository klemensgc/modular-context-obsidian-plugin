// Wiring between the plugin (main.ts) and the Google account pieces: connect/reconnect commands, the options of
// the connect modal, the check after a sign-in, the hook after a token refresh and the "sign in again" notice.
// Kept out of main.ts so the trust decisions ("Connected" only when the tools accept the account, Reconnect
// removes nothing before Google confirms) run in tests exactly as the plugin runs them.

import { Notice } from "obsidian";
import type { AccountIndex, MultiTokenStorage, TokenStorageMethod } from "@mc/shared";
import type { ConnectGoogleModalOptions, ConnectGoogleState } from "./ui/connect-google-modal";
import {
  checkToolsReady,
  syncConnectedAccount,
  syncOnRefresh,
  type McpSyncOptions,
  type TokensWithClient,
} from "./mcp-config/mcp-sync";

export interface ConfirmResult {
  ok: boolean;
  message?: string;
}

/** Multi-account storage of the legacy storage object, or null when this build has none. */
export function multiOf(storage: TokenStorageMethod): MultiTokenStorage | null {
  const s = storage as TokenStorageMethod & { getMulti?: () => MultiTokenStorage };
  return typeof s.getMulti === "function" ? s.getMulti() : null;
}

/**
 * After a sign-in is saved: write the account for the tools, align this vault's sidecar with the account list
 * and check that the tools accept the account. Without accountId the primary account (or legacy tokens) is used.
 * `quiet` leaves the message to the caller (the modal shows it itself).
 */
export async function confirmGoogleAccount(
  storage: TokenStorageMethod,
  syncOptions: McpSyncOptions,
  accountId?: string,
  opts: { quiet?: boolean } = {},
): Promise<ConfirmResult> {
  const multi = multiOf(storage);
  let tokens: TokensWithClient | null = null;
  if (multi) {
    const id = accountId ?? (await multi.getPrimaryAccountId());
    tokens = id ? ((await multi.loadTokens(id).catch(() => null)) as TokensWithClient | null) : null;
  } else {
    tokens = (await storage.loadTokens().catch(() => null)) as TokensWithClient | null;
  }
  if (!tokens) return { ok: false, message: "the signed-in account could not be read back from this vault" };

  let plugin: { accounts: AccountIndex[]; primary: string | null } | null = null;
  if (multi) {
    try {
      plugin = { accounts: await multi.listAccounts(), primary: await multi.getPrimaryAccountId() };
    } catch (err) {
      console.error("[mc] post-connect account list failed:", err);
    }
  }
  const result = syncConnectedAccount(tokens, syncOptions, plugin);
  if (!result.ok) {
    if (result.error) console.error("[mc] MCP sync failed:", result.error);
    if (!opts.quiet) {
      new Notice(`Google Workspace: tools can't use ${tokens.accountEmail} yet: ${result.message ?? "unknown reason"}`);
    }
    return { ok: false, message: result.message };
  }
  if (!opts.quiet && result.message) new Notice(`Modular Context: ${result.message}`);
  return { ok: true, message: result.message };
}

export interface ConnectModalDeps {
  storage: TokenStorageMethod;
  multiStorage: MultiTokenStorage;
  quickConnect: { clientId: string; clientSecret: string };
  /** Sync + readiness check for one account; the modal shows "Connected" only on ok. */
  confirm: (accountId: string) => Promise<ConfirmResult>;
  /** Primary changed or an account was removed while others remain (the modal reports the new primary). */
  onAccountChanged: (accountId: string) => void;
  onAllDisconnected: () => void;
  /** Runs after every confirm, whatever its result (e.g. redraw an account card). */
  afterConfirm?: () => void;
}

/** Options of the connect modal as the plugin opens it. */
export function connectModalOptions(deps: ConnectModalDeps, opts: { reconnect?: boolean } = {}): ConnectGoogleModalOptions {
  return {
    storage: deps.storage,
    multiStorage: deps.multiStorage,
    quickConnect: deps.quickConnect,
    reconnect: opts.reconnect === true,
    confirmConnected: async (tokens) => {
      try {
        return await deps.confirm(tokens.accountEmail);
      } finally {
        deps.afterConfirm?.();
      }
    },
    onStateChange: (state: ConnectGoogleState) => {
      if (state.kind === "connected") deps.onAccountChanged(state.tokens.accountEmail);
      else if (state.kind === "disconnected") deps.onAllDisconnected();
    },
  };
}

export interface GoogleCommandDeps extends Omit<ConnectModalDeps, "multiStorage"> {
  /** Opens the modal with these options (main.ts: `new ConnectGoogleModal(app, o).open()`). */
  open: (options: ConnectGoogleModalOptions) => void;
}

export interface GoogleCommand {
  id: string;
  name: string;
  callback: () => void;
}

/**
 * Connect, Add account and Reconnect commands. Reconnect keeps every account until Google confirms a new
 * sign-in; the modal then replaces only the account the user picked, so cancel or denial changes nothing.
 */
export function googleConnectCommands(deps: GoogleCommandDeps): GoogleCommand[] {
  const openModal = (reconnect: boolean) => {
    const multi = multiOf(deps.storage);
    if (!multi) {
      new Notice("Google Workspace: multi-account storage unavailable");
      return;
    }
    deps.open(connectModalOptions({ ...deps, multiStorage: multi }, { reconnect }));
  };
  return [
    { id: "google-workspace-connect", name: "Google Workspace: Connect (or add account)", callback: () => openModal(false) },
    { id: "google-workspace-add-account", name: "Google Workspace: Add another account", callback: () => openModal(false) },
    { id: "google-workspace-reconnect", name: "Google Workspace: Reconnect (upgrade scopes)", callback: () => openModal(true) },
  ];
}

/**
 * Hook for the refresh timer: rewrite the account for the tools with the fresh token, then check that the tools
 * still accept it. A failed check is reported once per account per session.
 */
export function tokensUpdatedHandler(deps: {
  syncOptions: () => McpSyncOptions;
  notify?: (message: string) => void;
}): (accountId: string, tokens: TokensWithClient) => Promise<void> {
  const told = new Set<string>();
  const notify = deps.notify ?? ((m: string) => new Notice(m, 15_000));
  return async (accountId, tokens) => {
    const options = deps.syncOptions();
    const result = syncOnRefresh(accountId, tokens, options);
    if (!result.ok) console.error("[mc] MCP sidecar refresh sync failed:", result.error);
    const ready = checkToolsReady(options.vaultRoot, accountId);
    if (!ready.ok && !told.has(accountId)) {
      told.add(accountId);
      notify(`Google Workspace: tools can't use ${tokens.accountEmail}: ${ready.reason}`);
    }
  };
}

/**
 * Notice for accounts whose tool credentials were not found in this vault. Shown once per account per session
 * (`always` for an explicit command such as Repair).
 * Accounts without a recorded OAuth client cannot use Reconnect in a build without Quick Connect (every public
 * release), so they get the steps that work there (Disconnect, then connect again with your own OAuth client).
 */
export function signInAgainNotifier(deps: {
  multiStorage: MultiTokenStorage;
  quickConnectAvailable: boolean;
  notify?: (message: string) => void;
}): (accountIds: string[], opts?: { always?: boolean }) => Promise<void> {
  const told = new Set<string>();
  const notify = deps.notify ?? ((m: string) => new Notice(m, 20_000));
  return async (accountIds, opts = {}) => {
    const fresh = opts.always ? [...new Set(accountIds)] : accountIds.filter((id) => !told.has(id));
    if (fresh.length === 0) return;
    for (const id of fresh) told.add(id);
    const viaReconnect: string[] = [];
    const viaAdvanced: string[] = [];
    for (const id of fresh) {
      const t = (await deps.multiStorage.loadTokens(id).catch(() => null)) as TokensWithClient | null;
      const hasClient = !!(t?.oauthClient?.clientId && t.oauthClient.clientSecret);
      (hasClient || deps.quickConnectAvailable ? viaReconnect : viaAdvanced).push(id);
    }
    const parts: string[] = [];
    if (viaReconnect.length > 0) {
      parts.push(
        `sign in again in this vault for ${viaReconnect.join(", ")}: run "Google Workspace: Reconnect" and choose the account.`,
      );
    }
    if (viaAdvanced.length > 0) {
      parts.push(
        `${viaAdvanced.join(", ")} has no OAuth client saved with it: Disconnect it, then connect it again with your own OAuth client.`,
      );
    }
    notify(`Google Workspace: ${parts.join(" ")}`);
  };
}
