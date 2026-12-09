/** mcp-server.js next to main.js. BRAT copies only main.js, manifest.json and styles.css, so the plugin fetches
 *  mcp-server.js from its own release (same version) and checks it against the SHA-256 built into main.js.
 *  Runs on every platform. Written atomically (tmp + rename), only when the file is missing or its sum differs. */
import * as fs from "fs";
import * as path from "path";
import { getAllowed, InstallError, isVersion, RELEASE_BASE, releaseAssetUrl, sha256File, type HttpGet } from "./app-install";

export const MCP_SERVER_FILE = "mcp-server.js";
export const MAX_MCP_BYTES = 256 * 1024 * 1024;

export interface McpServerOptions {
  pluginDir: string;
  version: string;
  /** SHA-256 (hex) of the mcp-server.js built with this main.js; empty = dev build without it, do nothing. */
  expectedSha256: string;
  httpGet: HttpGet;
  releaseBase?: string;
  pid?: number;
  signal?: AbortSignal;
}

export type McpServerResult =
  | { status: "skipped" }
  | { status: "ok" }
  | { status: "updated" }
  | { status: "not-published" }
  | { status: "failed"; message: string };

export async function ensureMcpServer(o: McpServerOptions): Promise<McpServerResult> {
  const expected = o.expectedSha256.toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(expected) || !isVersion(o.version)) return { status: "skipped" };
  const dest = path.join(o.pluginDir, MCP_SERVER_FILE);
  try { if ((await sha256File(dest)) === expected) return { status: "ok" }; } catch {}

  const base = o.releaseBase ?? RELEASE_BASE;
  const prefix = new URL(base).pathname.replace(/\/?$/, "/");
  const tmp = path.join(o.pluginDir, `.${MCP_SERVER_FILE}.${o.pid ?? process.pid}.tmp`);
  try {
    const res = await getAllowed(o.httpGet, releaseAssetUrl(o.version, MCP_SERVER_FILE, base), prefix, o.signal);
    await res.saveTo(tmp, MAX_MCP_BYTES);
    if ((await sha256File(tmp)) !== expected) {
      fs.rmSync(tmp, { force: true });
      return { status: "failed", message: "mcp-server.js from the release does not match the sum built into the plugin" };
    }
    fs.chmodSync(tmp, 0o644);
    fs.renameSync(tmp, dest);
    return { status: "updated" };
  } catch (e) {
    try { fs.rmSync(tmp, { force: true }); } catch {}
    if (e instanceof InstallError && e.code === "not-found") return { status: "not-published" };
    return { status: "failed", message: e instanceof Error ? e.message : String(e) };
  }
}
