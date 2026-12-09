// Plaintext credentials sidecar for MCP server consumption.
// Multi-account layout per ADR-005, one account set per vault:
//   ~/.modular-context/mcp-google/
//     ├── vaults/{vaultKey}/
//     │   ├── accounts/{filename}/credentials.json (0600)
//     │   └── accounts-index.json
//     ├── accounts/ + accounts-index.json   (older shared layout: read-only source for migration)
//     ├── dist/                              (server, shared by all vaults)
//     └── logs/
// Each vault's .mcp.json points the server at its own accounts/ and index, so one vault's
// accounts, default account and orphan cleanup never reach another vault.

import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  renameSync,
  rmSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { createHash } from "node:crypto";
import { join, resolve } from "node:path";
import { homedir } from "node:os";
import {
  emailToAccountFilename,
  normalizeAccountId,
  type AccountId,
  type AccountIndex,
  type AccountsIndex,
  type StoredTokens,
} from "@mc/shared";
import { readSmallFile, readSmallJson } from "./safe-read.js";

export const SIDECAR_DIR = join(homedir(), ".modular-context", "mcp-google");
/** Older layout shared by every vault on the Mac. Never written by sync; only read during migration. */
export const SHARED_ACCOUNTS_DIR = join(SIDECAR_DIR, "accounts");
export const SHARED_ACCOUNTS_INDEX_PATH = join(SIDECAR_DIR, "accounts-index.json");
export const VAULTS_DIR = join(SIDECAR_DIR, "vaults");
export const LOGS_DIR = join(SIDECAR_DIR, "logs");
export const LOG_PATH = join(LOGS_DIR, "server.log");
export const DIST_DIR = join(SIDECAR_DIR, "dist");
export const SERVER_ENTRY = join(DIST_DIR, "index.js");

// Legacy single-account path (W2 — pre-multi-account)
export const LEGACY_CREDENTIALS_PATH = join(SIDECAR_DIR, "credentials.json");

export interface SidecarPaths {
  /** Directory holding this vault's accounts/ and index. */
  root: string;
  accountsDir: string;
  indexPath: string;
}

/** Stable key for a vault: the same folder always maps to the same sidecar directory. */
export function vaultSidecarKey(vaultRoot: string): string {
  return createHash("sha256").update(resolve(vaultRoot)).digest("hex").slice(0, 20);
}

export function vaultSidecarPaths(vaultRoot: string): SidecarPaths {
  const root = join(VAULTS_DIR, vaultSidecarKey(vaultRoot));
  return { root, accountsDir: join(root, "accounts"), indexPath: join(root, "accounts-index.json") };
}

/** The older shared layout, as a read-only source. */
export function sharedSidecarPaths(): SidecarPaths {
  return { root: SIDECAR_DIR, accountsDir: SHARED_ACCOUNTS_DIR, indexPath: SHARED_ACCOUNTS_INDEX_PATH };
}

export interface SidecarCredentials {
  accountId: AccountId;
  clientId: string;
  clientSecret: string;
  refreshToken: string;
  accessToken: string;
  accessTokenExpiresAt: string;
  accountEmail: string;
  scope: string;
  writtenAt: string;
  writtenBy: string;
}

export function ensureSidecarDirs(paths?: SidecarPaths): void {
  if (!existsSync(SIDECAR_DIR)) mkdirSync(SIDECAR_DIR, { recursive: true, mode: 0o700 });
  if (!existsSync(LOGS_DIR)) mkdirSync(LOGS_DIR, { recursive: true, mode: 0o700 });
  if (!existsSync(DIST_DIR)) mkdirSync(DIST_DIR, { recursive: true, mode: 0o755 });
  if (paths && !existsSync(paths.accountsDir)) mkdirSync(paths.accountsDir, { recursive: true, mode: 0o700 });
}

function accountDir(paths: SidecarPaths, accountId: AccountId): string {
  return join(paths.accountsDir, emailToAccountFilename(accountId));
}

export function accountCredentialsPath(paths: SidecarPaths, accountId: AccountId): string {
  return join(accountDir(paths, accountId), "credentials.json");
}

/**
 * Dane klienta OAuth do zapisu w sidecarze. Build bez „Quick Connect” ma puste clientId/clientSecret — wtedy
 * zostają dane, które sidecar już ma: pusty klient nigdy ich nie nadpisuje, bo serwer MCP bez clientId nie odświeży
 * tokena (TOKEN_INVALID „missing required field: clientId”).
 */
export function keepClientCreds(
  incoming: { clientId: string; clientSecret: string },
  existing: { clientId?: string; clientSecret?: string } | null,
): { clientId: string; clientSecret: string } {
  if (incoming.clientId && incoming.clientSecret) {
    return { clientId: incoming.clientId, clientSecret: incoming.clientSecret };
  }
  if (existing?.clientId && existing.clientSecret) {
    return { clientId: existing.clientId, clientSecret: existing.clientSecret };
  }
  return { clientId: incoming.clientId, clientSecret: incoming.clientSecret };
}

/** Sidecar credentials of one account, or null when absent, not a regular file, oversized or malformed. */
export function readAccountCredentials(
  paths: SidecarPaths,
  accountId: AccountId,
): Partial<SidecarCredentials> | null {
  return readSmallJson<Partial<SidecarCredentials>>(accountCredentialsPath(paths, normalizeAccountId(accountId)));
}

export function writeAccountCredentials(
  paths: SidecarPaths,
  accountId: AccountId,
  tokens: StoredTokens,
  opts: { clientId: string; clientSecret: string; pluginVersion: string },
): void {
  ensureSidecarDirs(paths);
  const id = normalizeAccountId(accountId);
  const dir = accountDir(paths, id);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true, mode: 0o700 });

  const finalPath = accountCredentialsPath(paths, id);
  const existing = readAccountCredentials(paths, id);
  // Stare dane klienta mają sens tylko razem ze starym refresh tokenem: nowy token (np. połączenie przez BYO)
  // z danymi innego klienta dałby serwerowi MCP parę, której Google nie odświeży.
  const sameGrant = !tokens.refreshToken || tokens.refreshToken === existing?.refreshToken;
  const client = keepClientCreds(opts, sameGrant ? existing : null);
  const creds: SidecarCredentials = {
    accountId: id,
    clientId: client.clientId,
    clientSecret: client.clientSecret,
    // Pusty refresh token z wtyczki nie kasuje tego, który sidecar już ma (serwer MCP nim odświeża).
    refreshToken: tokens.refreshToken || existing?.refreshToken || "",
    accessToken: tokens.accessToken,
    accessTokenExpiresAt: new Date(tokens.expiresAt).toISOString(),
    accountEmail: tokens.accountEmail,
    scope: tokens.scope,
    writtenAt: new Date().toISOString(),
    writtenBy: `plugin-${opts.pluginVersion}`,
  };
  writeFileAtomic(finalPath, JSON.stringify(creds, null, 2));
}

function writeFileAtomic(finalPath: string, content: string): void {
  const tmp = `${finalPath}.tmp`;
  try {
    unlinkSync(tmp);
  } catch {
    /* no leftover */
  }
  writeFileSync(tmp, content, { encoding: "utf8", mode: 0o600, flag: "wx" });
  chmodSync(tmp, 0o600);
  renameSync(tmp, finalPath);
  chmodSync(finalPath, 0o600);
}

export function deleteAccountCredentials(paths: SidecarPaths, accountId: AccountId): void {
  const id = normalizeAccountId(accountId);
  const dir = accountDir(paths, id);
  if (existsSync(dir)) rmSync(dir, { recursive: true, force: true });
}

export function readAccountsIndex(paths: SidecarPaths): AccountsIndex {
  const parsed = readSmallJson<AccountsIndex>(paths.indexPath);
  if (!parsed || !Array.isArray(parsed.accounts)) {
    return { schemaVersion: 1, primaryAccount: null, accounts: [] };
  }
  return parsed;
}

export function writeAccountsIndex(paths: SidecarPaths, index: AccountsIndex): void {
  ensureSidecarDirs(paths);
  // Normalize invariants (match plugin-side MultiAccountSafeStorage)
  if (index.accounts.length > 0) {
    const primaryCount = index.accounts.filter((a) => a.isPrimary).length;
    if (primaryCount === 0) {
      index.accounts[0].isPrimary = true;
      index.primaryAccount = index.accounts[0].id;
    } else if (primaryCount > 1) {
      let seen = false;
      for (const a of index.accounts) {
        if (a.isPrimary && seen) a.isPrimary = false;
        if (a.isPrimary) seen = true;
      }
    }
  } else {
    index.primaryAccount = null;
  }
  writeFileAtomic(paths.indexPath, JSON.stringify(index, null, 2) + "\n");
}

/** Upsert an account entry into the sidecar index. */
export function upsertIndexEntry(paths: SidecarPaths, entry: AccountIndex): void {
  const index = readAccountsIndex(paths);
  const existing = index.accounts.find((a) => a.id === entry.id);
  if (existing) {
    existing.email = entry.email;
    existing.filename = entry.filename;
    existing.scope = entry.scope;
    existing.lastRefreshed = entry.lastRefreshed ?? new Date().toISOString();
    if (entry.isPrimary) {
      for (const a of index.accounts) a.isPrimary = a.id === entry.id;
      index.primaryAccount = entry.id;
    }
  } else {
    const becomesPrimary = entry.isPrimary || index.accounts.length === 0;
    if (becomesPrimary) {
      for (const a of index.accounts) a.isPrimary = false;
      entry.isPrimary = true;
      index.primaryAccount = entry.id;
    }
    index.accounts.push(entry);
  }
  writeAccountsIndex(paths, index);
}

/** Remove an account entry and promote next primary if needed. */
export function removeIndexEntry(paths: SidecarPaths, accountId: AccountId): void {
  const id = normalizeAccountId(accountId);
  const index = readAccountsIndex(paths);
  const wasPrimary = index.primaryAccount === id;
  index.accounts = index.accounts.filter((a) => a.id !== id);
  if (wasPrimary) {
    if (index.accounts.length > 0) {
      index.accounts[0].isPrimary = true;
      index.primaryAccount = index.accounts[0].id;
      for (let i = 1; i < index.accounts.length; i++) index.accounts[i].isPrimary = false;
    } else {
      index.primaryAccount = null;
    }
  }
  writeAccountsIndex(paths, index);
}

/**
 * Bring one account of this vault over from the older shared layout.
 * Copies only when this vault has no credentials for the account yet; the shared file is never changed
 * or removed, so a second run (or another vault) finds it intact. Returns what this vault has afterwards.
 */
export function migrateSharedAccount(paths: SidecarPaths, accountId: AccountId): "present" | "copied" | "missing" {
  const id = normalizeAccountId(accountId);
  const own = readAccountCredentials(paths, id);
  if (own && own.refreshToken) return "present";
  const shared = sharedSidecarPaths();
  const src = accountCredentialsPath(shared, id);
  const read = readSmallFile(src);
  if (read.kind !== "ok") return "missing";
  let parsed: Partial<SidecarCredentials>;
  try {
    parsed = JSON.parse(read.text) as Partial<SidecarCredentials>;
  } catch {
    return "missing";
  }
  if (!parsed || typeof parsed !== "object" || !parsed.refreshToken) return "missing";
  if (normalizeAccountId(String(parsed.accountEmail ?? parsed.accountId ?? "")) !== id) return "missing";
  ensureSidecarDirs(paths);
  const dir = accountDir(paths, id);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true, mode: 0o700 });
  writeFileAtomic(accountCredentialsPath(paths, id), read.text);
  return "copied";
}

export function ensureSidecarGitignore(): void {
  const gitignorePath = join(SIDECAR_DIR, ".gitignore");
  const content = [
    "# mcp-google-workspace — never commit these",
    "accounts/",
    "accounts-index.json",
    "vaults/",
    "credentials.json",
    "logs/",
    "*.log",
    "",
  ].join("\n");
  // Always overwrite to ensure all current entries present (idempotent)
  writeFileSync(gitignorePath, content, { encoding: "utf8" });
}

/**
 * One-shot migration from W2 single-file sidecar to multi-account layout.
 * If legacy `credentials.json` exists at sidecar root, move it into accounts/{filename}/
 * and write an accounts-index.json. Preserves existing multi-account state if present.
 */
export function migrateLegacySidecarIfNeeded(): void {
  if (!existsSync(LEGACY_CREDENTIALS_PATH)) return;

  // If accounts dir has entries, legacy is stale → remove
  if (existsSync(SHARED_ACCOUNTS_DIR)) {
    const entries = readdirSync(SHARED_ACCOUNTS_DIR).filter((n) => !n.startsWith("."));
    if (entries.length > 0) {
      try {
        rmSync(LEGACY_CREDENTIALS_PATH, { force: true });
        console.log("[mc] Removed stale legacy credentials.json (accounts/ already populated)");
      } catch {
        /* ignore */
      }
      return;
    }
  }

  try {
    const read = readSmallFile(LEGACY_CREDENTIALS_PATH);
    if (read.kind !== "ok") {
      console.warn("[mc] Legacy credentials.json unreadable — leaving in place");
      return;
    }
    const raw = read.text;
    const creds = JSON.parse(raw) as Partial<SidecarCredentials> & { accountEmail?: string };
    const email = creds.accountEmail;
    if (!email) {
      console.warn("[mc] Legacy credentials.json missing accountEmail — leaving in place");
      return;
    }
    const id = normalizeAccountId(email);
    const filename = emailToAccountFilename(id);
    const dir = join(SHARED_ACCOUNTS_DIR, filename);
    if (!existsSync(SHARED_ACCOUNTS_DIR)) mkdirSync(SHARED_ACCOUNTS_DIR, { recursive: true, mode: 0o700 });
    if (!existsSync(dir)) mkdirSync(dir, { recursive: true, mode: 0o700 });

    // Annotate with accountId for new format
    const upgraded: SidecarCredentials = {
      accountId: id,
      clientId: creds.clientId ?? "",
      clientSecret: creds.clientSecret ?? "",
      refreshToken: creds.refreshToken ?? "",
      accessToken: creds.accessToken ?? "",
      accessTokenExpiresAt: creds.accessTokenExpiresAt ?? new Date(0).toISOString(),
      accountEmail: email,
      scope: creds.scope ?? "",
      writtenAt: creds.writtenAt ?? new Date().toISOString(),
      writtenBy: creds.writtenBy ?? "plugin-migrated",
    };
    const finalPath = join(dir, "credentials.json");
    writeFileSync(finalPath, JSON.stringify(upgraded, null, 2), { encoding: "utf8", mode: 0o600 });
    chmodSync(finalPath, 0o600);

    // Write fresh index with this as primary
    writeAccountsIndex(sharedSidecarPaths(), {
      schemaVersion: 1,
      primaryAccount: id,
      accounts: [
        {
          id,
          email,
          filename,
          scope: upgraded.scope,
          connectedAt: new Date().toISOString(),
          lastRefreshed: new Date().toISOString(),
          isPrimary: true,
        },
      ],
    });

    rmSync(LEGACY_CREDENTIALS_PATH, { force: true });
    console.log(`[mc] Migrated legacy credentials.json → accounts/${filename}/`);
  } catch (err) {
    console.error("[mc] Legacy sidecar migration failed:", err);
  }
}
