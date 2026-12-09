// .mcp.json writer — generates Claude Code MCP server entry for google-workspace.
// Per ADR-005 (multi-account env vars).

import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LEGACY_CREDENTIALS_PATH, LOG_PATH, SERVER_ENTRY, vaultSidecarPaths } from "./credentials-sidecar.js";
import { readSmallFile } from "./safe-read.js";

/** .mcp.json is the user's file: other servers live there too, so an unreadable one is never replaced. */
const MAX_MCP_CONFIG_BYTES = 1024 * 1024;

export const MCP_SERVER_KEY = "google-workspace";

interface McpServerEntry {
  command: string;
  args: string[];
  env?: Record<string, string>;
}

interface McpConfig {
  mcpServers?: Record<string, McpServerEntry>;
  [key: string]: unknown;
}

/**
 * Write or update .mcp.json in vault root. Merges with existing servers.
 * Uses multi-account env vars (MC_ACCOUNTS_DIR + MC_ACCOUNTS_INDEX) pointing at this vault's own sidecar.
 * MC_CREDENTIALS_PATH kept for legacy fallback — server uses it only if
 * multi-account vars absent/empty.
 */
export function writeMcpConfig(vaultRoot: string): void {
  const path = join(vaultRoot, ".mcp.json");
  const existing = readMcpConfigOrThrow(path);
  const paths = vaultSidecarPaths(vaultRoot);

  const entry: McpServerEntry = {
    command: "node",
    args: [SERVER_ENTRY],
    env: {
      MC_ACCOUNTS_DIR: paths.accountsDir,
      MC_ACCOUNTS_INDEX: paths.indexPath,
      MC_CREDENTIALS_PATH: LEGACY_CREDENTIALS_PATH,
      MC_LOG_PATH: LOG_PATH,
      MC_LOG_LEVEL: "INFO",
    },
  };

  const merged: McpConfig = {
    ...existing,
    mcpServers: {
      ...(existing.mcpServers ?? {}),
      [MCP_SERVER_KEY]: entry,
    },
  };

  writeFileSync(path, JSON.stringify(merged, null, 2) + "\n", { encoding: "utf8" });
}

/**
 * Point an existing google-workspace entry at this vault's own sidecar. Only MC_ACCOUNTS_DIR and
 * MC_ACCOUNTS_INDEX change; the rest of the entry (other env such as MC_LOG_LEVEL, command, args) is kept.
 * The file is written only when one of the two values differs. Returns whether it was written.
 */
export function pointMcpConfigAtVault(vaultRoot: string): boolean {
  const path = join(vaultRoot, ".mcp.json");
  const existing = readMcpConfigOrThrow(path);
  const entry = existing.mcpServers?.[MCP_SERVER_KEY];
  if (!entry || typeof entry !== "object") return false;
  const paths = vaultSidecarPaths(vaultRoot);
  const env = entry.env && typeof entry.env === "object" ? entry.env : {};
  if (env.MC_ACCOUNTS_DIR === paths.accountsDir && env.MC_ACCOUNTS_INDEX === paths.indexPath) return false;
  const merged: McpConfig = {
    ...existing,
    mcpServers: {
      ...existing.mcpServers,
      [MCP_SERVER_KEY]: { ...entry, env: { ...env, MC_ACCOUNTS_DIR: paths.accountsDir, MC_ACCOUNTS_INDEX: paths.indexPath } },
    },
  };
  writeFileSync(path, JSON.stringify(merged, null, 2) + "\n", { encoding: "utf8" });
  return true;
}

/**
 * Remove our entry from .mcp.json, preserving other servers. No-op if absent.
 */
export function removeMcpEntry(vaultRoot: string): void {
  const path = join(vaultRoot, ".mcp.json");
  if (!existsSync(path)) return;
  const existing = readMcpConfigOrThrow(path);
  if (!existing.mcpServers || !(MCP_SERVER_KEY in existing.mcpServers)) return;

  const { [MCP_SERVER_KEY]: _removed, ...others } = existing.mcpServers;
  void _removed;
  const merged: McpConfig = { ...existing, mcpServers: others };

  writeFileSync(path, JSON.stringify(merged, null, 2) + "\n", { encoding: "utf8" });
}

function readMcpConfigOrThrow(path: string): McpConfig {
  const r = readSmallFile(path, { maxBytes: MAX_MCP_CONFIG_BYTES, followSymlinks: true });
  if (r.kind === "absent") return {};
  if (r.kind === "refused") throw new Error(`.mcp.json left unchanged (${r.reason})`);
  let parsed: unknown;
  try {
    parsed = JSON.parse(r.text);
  } catch {
    throw new Error(".mcp.json left unchanged (not valid JSON)");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error(".mcp.json left unchanged (not a JSON object)");
  }
  return parsed as McpConfig;
}

/** Env of the google-workspace entry in this vault's .mcp.json, or null when there is none. */
export function readMcpServerEnv(vaultRoot: string): Record<string, string> | null {
  const r = readSmallFile(join(vaultRoot, ".mcp.json"), { maxBytes: MAX_MCP_CONFIG_BYTES, followSymlinks: true });
  if (r.kind !== "ok") return null;
  try {
    const cfg = JSON.parse(r.text) as McpConfig;
    const env = cfg?.mcpServers?.[MCP_SERVER_KEY]?.env;
    return env && typeof env === "object" ? env : null;
  } catch {
    return null;
  }
}
