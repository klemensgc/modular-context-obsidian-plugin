// High-level orchestrator: keeps MCP server state synced with plugin Google state.
// Multi-account aware (ADR-005); every operation works on one vault's own sidecar.

import { existsSync, rmSync } from "node:fs";
import type { AccountId, AccountIndex, StoredTokens } from "@mc/shared";
import { emailToAccountFilename, normalizeAccountId } from "@mc/shared";
import {
  SERVER_ENTRY,
  deleteAccountCredentials,
  ensureSidecarDirs,
  ensureSidecarGitignore,
  migrateLegacySidecarIfNeeded,
  migrateSharedAccount,
  readAccountCredentials,
  readAccountsIndex,
  removeIndexEntry,
  upsertIndexEntry,
  vaultSidecarPaths,
  writeAccountCredentials,
  writeAccountsIndex,
} from "./credentials-sidecar.js";
import { pointMcpConfigAtVault, readMcpServerEnv, removeMcpEntry, writeMcpConfig } from "./generator.js";
import { ensureServerInstalled } from "./installer.js";

/** OAuth client that issued an account's grant. Google refreshes a token only with that same client. */
export interface OAuthClientCreds {
  clientId: string;
  clientSecret: string;
}

/** Plugin-side tokens; `oauthClient` is recorded at sign-in so refreshes and the sidecar use the same client. */
export type TokensWithClient = StoredTokens & { oauthClient?: OAuthClientCreds };

/** The client recorded with the tokens when complete, otherwise the build's default client. */
export function clientForTokens(tokens: TokensWithClient, fallback: OAuthClientCreds): OAuthClientCreds {
  const c = tokens.oauthClient;
  if (c && typeof c.clientId === "string" && typeof c.clientSecret === "string" && c.clientId && c.clientSecret) {
    return { clientId: c.clientId, clientSecret: c.clientSecret };
  }
  return { clientId: fallback.clientId, clientSecret: fallback.clientSecret };
}

export interface McpSyncOptions {
  /** Absolute path to Obsidian vault root — where .mcp.json lives */
  vaultRoot: string;
  /** Absolute path to the bundled mcp-server.js in plugin install dir */
  sourceServerPath: string;
  /** OAuth credentials — needed in sidecar for MCP server refresh */
  clientId: string;
  clientSecret: string;
  /** Plugin version string for audit trail */
  pluginVersion: string;
}

export interface McpSyncResult {
  ok: boolean;
  message?: string;
  error?: unknown;
}

/**
 * Called after successful Connect (or Add Account) — writes account sidecar,
 * updates accounts-index, installs server (if first account), writes .mcp.json.
 *
 * accountId is derived from tokens.accountEmail.
 */
export function syncOnConnect(tokens: TokensWithClient, opts: McpSyncOptions): McpSyncResult {
  try {
    migrateLegacySidecarIfNeeded();
    const paths = vaultSidecarPaths(opts.vaultRoot);
    ensureSidecarDirs(paths);
    ensureSidecarGitignore();

    const id = normalizeAccountId(tokens.accountEmail);
    const filename = emailToAccountFilename(id);

    writeAccountCredentials(paths, id, tokens, {
      ...clientForTokens(tokens, opts),
      pluginVersion: opts.pluginVersion,
    });

    // Upsert index entry — first account becomes primary
    const existingIndex = readAccountsIndex(paths);
    const isFirstAccount = existingIndex.accounts.length === 0;
    upsertIndexEntry(paths, {
      id,
      email: tokens.accountEmail,
      filename,
      scope: tokens.scope,
      connectedAt: new Date().toISOString(),
      lastRefreshed: new Date().toISOString(),
      isPrimary: isFirstAccount || existingIndex.primaryAccount === id,
    });

    ensureServerInstalled(opts.sourceServerPath);
    writeMcpConfig(opts.vaultRoot);

    return {
      ok: true,
      message: isFirstAccount
        ? "MCP server installed. Restart Claude Code session to load Gmail + Calendar tools."
        : `Account ${tokens.accountEmail} added. Restart Claude Code session to pick up.`,
    };
  } catch (err) {
    return {
      ok: false,
      message:
        err instanceof Error
          ? `MCP setup failed: ${err.message}`
          : "MCP setup failed (unknown error)",
      error: err,
    };
  }
}

/**
 * Called after token refresh — rewrite sidecar for the account with fresh access_token.
 */
export function syncOnRefresh(
  accountId: AccountId,
  tokens: TokensWithClient,
  opts: McpSyncOptions,
): McpSyncResult {
  try {
    const paths = vaultSidecarPaths(opts.vaultRoot);
    const id = normalizeAccountId(accountId);
    writeAccountCredentials(paths, id, tokens, {
      ...clientForTokens(tokens, opts),
      pluginVersion: opts.pluginVersion,
    });
    // Update lastRefreshed in index
    const index = readAccountsIndex(paths);
    upsertIndexEntry(paths, {
      id,
      email: tokens.accountEmail,
      filename: emailToAccountFilename(id),
      scope: tokens.scope,
      connectedAt: index.accounts.find((a) => a.id === id)?.connectedAt ?? new Date().toISOString(),
      lastRefreshed: new Date().toISOString(),
      isPrimary: index.primaryAccount === id,
    });
    return { ok: true };
  } catch (err) {
    return {
      ok: false,
      message: err instanceof Error ? err.message : "refresh sidecar write failed",
      error: err,
    };
  }
}

/**
 * Called after Disconnect of a specific account — remove its sidecar + index entry.
 * If no accounts remain, also remove .mcp.json entry.
 */
export function syncOnDisconnect(
  accountId: AccountId,
  opts: Pick<McpSyncOptions, "vaultRoot">,
): McpSyncResult {
  try {
    const paths = vaultSidecarPaths(opts.vaultRoot);
    const id = normalizeAccountId(accountId);
    deleteAccountCredentials(paths, id);
    removeIndexEntry(paths, id);

    const remaining = readAccountsIndex(paths).accounts.length;
    if (remaining === 0) {
      removeMcpEntry(opts.vaultRoot);
      return {
        ok: true,
        message: "Last account disconnected. MCP config removed. Restart Claude Code.",
      };
    }
    return {
      ok: true,
      message: `Account disconnected (${remaining} remaining). Restart Claude Code to refresh.`,
    };
  } catch (err) {
    return {
      ok: false,
      message: err instanceof Error ? err.message : "disconnect cleanup failed",
      error: err,
    };
  }
}

export interface ReconcileResult extends McpSyncResult {
  /** Accounts of this vault with no usable sidecar credentials (neither here nor in the older shared layout). */
  missing: AccountId[];
}

/**
 * Reconcile this vault's sidecar with the plugin-side authoritative account list.
 *
 * Plugin-side (vault `.modular-context/accounts-index.json` via safeStorage) is the source of truth for this
 * vault. The vault's sidecar index must match it exactly — otherwise the MCP server picks the wrong default
 * account, points at deleted folders (TOKEN_MISSING), or exposes removed accounts. Only this vault's sidecar
 * is touched: accounts and the default account of other vaults are never pruned from here.
 *
 * Accounts that this vault's sidecar does not hold yet are copied from the older shared layout when it has
 * them (the shared files stay in place). Accounts found nowhere are reported in `missing` and left for the
 * user to sign in again — nothing is guessed.
 */
export function reconcileMcpSidecar(
  pluginAccounts: AccountIndex[],
  pluginPrimary: AccountId | null,
  opts: Pick<McpSyncOptions, "vaultRoot">,
): ReconcileResult {
  try {
    const paths = vaultSidecarPaths(opts.vaultRoot);
    ensureSidecarDirs(paths);
    const pluginIds = new Set(pluginAccounts.map((a) => a.id));
    const serverIndex = readAccountsIndex(paths);

    const missing: AccountId[] = [];
    for (const pa of pluginAccounts) {
      if (migrateSharedAccount(paths, pa.id) === "missing") missing.push(pa.id);
    }

    // Start from plugin list (source of truth), preserving server timestamps where available
    const reconciled: AccountIndex[] = pluginAccounts.map((pa) => {
      const existing = serverIndex.accounts.find((sa) => sa.id === pa.id);
      return {
        ...pa,
        // Keep whichever connectedAt is older (first connection)
        connectedAt: existing?.connectedAt ?? pa.connectedAt,
        // Keep whichever lastRefreshed is newer
        lastRefreshed: pickLatestIso(existing?.lastRefreshed, pa.lastRefreshed),
        // Primary is decided by pluginPrimary; isPrimary set in writeAccountsIndex invariant fixup
        isPrimary: pa.id === pluginPrimary,
      };
    });

    writeAccountsIndex(paths, {
      schemaVersion: 1,
      primaryAccount: reconciled.length > 0 ? pluginPrimary : null,
      accounts: reconciled,
    });

    // Delete orphaned sidecars (accounts in this vault's sidecar but not in this vault's plugin list)
    for (const sa of serverIndex.accounts) {
      if (!pluginIds.has(sa.id)) {
        deleteAccountCredentials(paths, sa.id);
      }
    }

    return {
      ok: true,
      missing,
      message: `MCP sidecar reconciled: ${reconciled.length} account(s)`,
    };
  } catch (err) {
    return {
      ok: false,
      missing: [],
      message: err instanceof Error ? err.message : "sidecar reconciliation failed",
      error: err,
    };
  }
}

export interface PrepareVaultOptions extends McpSyncOptions {
  accounts: AccountIndex[];
  primary: AccountId | null;
  loadTokens: (id: AccountId) => Promise<TokensWithClient | null>;
  /**
   * "if-present": when .mcp.json already has the google-workspace entry, only its account paths are pointed at
   * this vault (the rest of the entry stays, the file is written only on a change). "always": write the entry.
   */
  updateConfig: "if-present" | "always";
}

/**
 * Bring this vault's sidecar and .mcp.json up to date at startup: copy accounts from the older shared
 * layout, rebuild a missing sidecar from this vault's own tokens when the client that issued them is known,
 * and point .mcp.json at this vault's sidecar. Returns the accounts that still need a fresh sign-in.
 */
export async function prepareVaultSidecar(opts: PrepareVaultOptions): Promise<ReconcileResult> {
  if (opts.accounts.length === 0) return { ok: true, missing: [] };
  const rec = reconcileMcpSidecar(opts.accounts, opts.primary, opts);
  if (!rec.ok) return rec;
  const paths = vaultSidecarPaths(opts.vaultRoot);
  const missing: AccountId[] = [];
  for (const id of rec.missing) {
    let tokens: TokensWithClient | null = null;
    try {
      tokens = await opts.loadTokens(id);
    } catch {
      tokens = null;
    }
    const client = tokens ? clientForTokens(tokens, { clientId: "", clientSecret: "" }) : null;
    if (!tokens || !tokens.refreshToken || !client?.clientId) {
      missing.push(id);
      continue;
    }
    try {
      writeAccountCredentials(paths, id, tokens, { ...client, pluginVersion: opts.pluginVersion });
    } catch {
      missing.push(id);
    }
  }
  try {
    if (opts.updateConfig === "always") {
      if (!existsSync(SERVER_ENTRY)) ensureServerInstalled(opts.sourceServerPath);
      writeMcpConfig(opts.vaultRoot);
    } else if (readMcpServerEnv(opts.vaultRoot) !== null) {
      if (!existsSync(SERVER_ENTRY)) ensureServerInstalled(opts.sourceServerPath);
      pointMcpConfigAtVault(opts.vaultRoot);
    }
  } catch (err) {
    return {
      ok: false,
      missing,
      message: err instanceof Error ? err.message : "MCP config update failed",
      error: err,
    };
  }
  return { ok: true, missing, message: rec.message };
}

/**
 * After a sign-in is saved: write the account for the tools, align this vault's sidecar with the plugin's
 * account list, then check that the tools accept the account. Only an ok result may be shown as "Connected".
 */
export function syncConnectedAccount(
  tokens: TokensWithClient,
  opts: McpSyncOptions,
  plugin: { accounts: AccountIndex[]; primary: AccountId | null } | null,
): McpSyncResult {
  const result = syncOnConnect(tokens, opts);
  if (!result.ok) return result;
  if (plugin) {
    const rec = reconcileMcpSidecar(plugin.accounts, plugin.primary, opts);
    if (!rec.ok) return { ok: false, message: rec.message, error: rec.error };
  }
  const ready = checkToolsReady(opts.vaultRoot, tokens.accountEmail);
  if (!ready.ok) return { ok: false, message: ready.reason };
  return result;
}

export type ToolsReadiness = { ok: true; accountId: AccountId } | { ok: false; reason: string };

/**
 * Would the MCP server accept this vault's connection for `accountId` (default account when omitted)?
 * Follows the server's own lookup: .mcp.json entry → this vault's index → account credentials with the
 * fields the server requires before it uses or refreshes a token.
 */
export function checkToolsReady(vaultRoot: string, accountId?: AccountId): ToolsReadiness {
  const env = readMcpServerEnv(vaultRoot);
  if (!env) return { ok: false, reason: "Claude Code tools are not configured in this vault (.mcp.json)" };
  const paths = vaultSidecarPaths(vaultRoot);
  if (env.MC_ACCOUNTS_DIR !== paths.accountsDir || env.MC_ACCOUNTS_INDEX !== paths.indexPath) {
    return { ok: false, reason: ".mcp.json points the tools at another account list" };
  }
  const index = readAccountsIndex(paths);
  const target = accountId ? normalizeAccountId(accountId) : index.primaryAccount;
  if (!target) return { ok: false, reason: "no default account for the tools" };
  if (!index.accounts.some((a) => a.id === target)) {
    return { ok: false, reason: `${target} is not in the tools' account list` };
  }
  const creds = readAccountCredentials(paths, target);
  if (!creds) return { ok: false, reason: `no saved credentials for ${target}` };
  for (const field of ["clientId", "clientSecret", "refreshToken", "accountEmail"] as const) {
    const v = creds[field];
    if (!v || typeof v !== "string") {
      return {
        ok: false,
        reason:
          field === "clientId" || field === "clientSecret"
            ? "the OAuth client used to sign in was not saved for the tools"
            : `saved credentials for ${target} are incomplete`,
      };
    }
  }
  if (normalizeAccountId(String(creds.accountEmail)) !== target) {
    return { ok: false, reason: `saved credentials belong to another account than ${target}` };
  }
  return { ok: true, accountId: target };
}

function pickLatestIso(a?: string, b?: string): string | undefined {
  if (!a) return b;
  if (!b) return a;
  return Date.parse(a) > Date.parse(b) ? a : b;
}

/**
 * Remove ALL of this vault's account sidecars + index + .mcp.json entry.
 * Used by a full "disconnect all" command.
 */
export function syncDisconnectAll(opts: Pick<McpSyncOptions, "vaultRoot">): McpSyncResult {
  try {
    const paths = vaultSidecarPaths(opts.vaultRoot);
    // Only this vault's sidecar; other vaults and the older shared layout stay as they are.
    if (existsSync(paths.root)) {
      rmSync(paths.root, { recursive: true, force: true });
    }
    removeMcpEntry(opts.vaultRoot);
    return { ok: true, message: "All accounts disconnected. Restart Claude Code." };
  } catch (err) {
    return { ok: false, error: err };
  }
}
