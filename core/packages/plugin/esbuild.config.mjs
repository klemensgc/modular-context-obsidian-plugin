import esbuild from "esbuild";
import { readFileSync, existsSync } from "node:fs";
import { resolve as resolvePath } from "node:path";

// Quick Connect OAuth credentials (Google). Never committed. The first source with BOTH values wins (an ID and a
// secret from different sources would be a mismatched pair):
//   1. process env (GOOGLE_OAUTH_CLIENT_ID / GOOGLE_OAUTH_CLIENT_SECRET),
//   2. .env.local next to this file (gitignored),
//   3. ~/.modular-context/google-oauth-client.env — one file per user account, read by every checkout of the repo.
// Without them the build still works: Quick Connect is off and a Google account connects with your own OAuth client.
// A release build (MC_RELEASE=1) never builds a client in, whatever the environment holds: the public release ships
// without a Quick Connect client and every user connects Google with their own OAuth client.
// The plugin keeps the client used at sign-in with the account and refreshes that account's token with it.
// The plugin never overwrites stored client data with an empty client (credentials-sidecar.ts, keepClientCreds).
import { homedir } from "node:os";
const KEYS = ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"];
function readEnvFile(path) {
  const out = {};
  if (!existsSync(path)) return out;
  for (const line of readFileSync(path, "utf8").split("\n")) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const eq = trimmed.indexOf("=");
    if (eq === -1) continue;
    const key = trimmed.slice(0, eq).trim();
    const value = trimmed.slice(eq + 1).trim().replace(/^(["'])(.*)\1$/, "$2");
    if (KEYS.includes(key)) out[key] = value;
  }
  return out;
}
const complete = (src) => KEYS.every((k) => src[k]);
const RELEASE_BUILD = process.env.MC_RELEASE === "1";
// A release build does not even read the sources.
const sources = RELEASE_BUILD ? [] : [
  { GOOGLE_OAUTH_CLIENT_ID: process.env.GOOGLE_OAUTH_CLIENT_ID, GOOGLE_OAUTH_CLIENT_SECRET: process.env.GOOGLE_OAUTH_CLIENT_SECRET },
  readEnvFile(resolvePath(process.cwd(), ".env.local")),
  readEnvFile(resolvePath(homedir(), ".modular-context", "google-oauth-client.env")),
];
const envVars = {
  GOOGLE_OAUTH_CLIENT_ID: "",
  GOOGLE_OAUTH_CLIENT_SECRET: "",
  ...(sources.find(complete) ?? {}),
};
if (RELEASE_BUILD) {
  console.log(
    "[build] release build (MC_RELEASE=1): no Google OAuth client is built in (environment, .env.local and " +
      "~/.modular-context/google-oauth-client.env are ignored). Quick Connect is off; users connect Google with " +
      "their own OAuth client.",
  );
} else if (!envVars.GOOGLE_OAUTH_CLIENT_ID || !envVars.GOOGLE_OAUTH_CLIENT_SECRET) {
  console.warn(
    "[build] note: no Google OAuth client data found, so Quick Connect is off in this build. Connecting Google " +
      "with your own OAuth client (in the connect window) works; the plugin refreshes that account " +
      "with the same client. To build a Quick Connect client in, set GOOGLE_OAUTH_CLIENT_ID and " +
      "GOOGLE_OAUTH_CLIENT_SECRET in the environment.",
  );
}

import { copyFileSync } from "node:fs";
import { execFileSync } from "node:child_process";

// Release build (MC_RELEASE=1): minified, no source map, smaller main.js. The release attaches only the built
// files; the full source is in this repository.
const RELEASE = RELEASE_BUILD;

// Build tag (WP-NOC, K0-68): "<manifest version>+noc.<YYYYMMDD-HHMM>.<git short sha | nogit>",
// for a release build just "<manifest version>" (no private commit hash in a public file).
// The manifest version stays (no release); render-events.log and the settings tab show this tag.
function buildTag() {
  let version = "0.0.0";
  try { version = JSON.parse(readFileSync(resolvePath(process.cwd(), "manifest.json"), "utf8")).version || version; } catch {}
  const d = new Date();
  const p = (n) => String(n).padStart(2, "0");
  const stamp = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`;
  let sha = "nogit";
  try { sha = execFileSync("git", ["rev-parse", "--short", "HEAD"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim() || sha; } catch {}
  return RELEASE ? version : `${version}+noc.${stamp}.${sha}`;
}
const MC_BUILD = buildTag();
console.log(`[build] ${MC_BUILD}`);

// modularOS app installer (src/app-install*.ts). Three values are fixed at build time; an empty one means the plugin
// never installs the app (and, for the sum, never fetches mcp-server.js):
//   - Sparkle EdDSA public key: SUPublicEDKey from apps/macos/Resources/Info.plist, the same key the app is built
//     with; when the template still holds a placeholder, MC_SPARKLE_PUBLIC_KEY (both set and different = error);
//   - Developer ID team the app must be signed by: MC_APP_TEAM_ID (10 characters A-Z, 0-9);
//   - SHA-256 of mcp-server.js (../mcp-google/dist/index.js, so build mcp-google before the plugin).
import { createHash } from "node:crypto";
function sparklePublicKey() {
  const valid = (k) => typeof k === "string" && /^[A-Za-z0-9+/]{43}=$/.test(k) && Buffer.from(k, "base64").length === 32;
  let fromPlist = "";
  const plist = resolvePath(process.cwd(), "../../../apps/macos/Resources/Info.plist");
  if (existsSync(plist)) {
    const m = /<key>SUPublicEDKey<\/key>\s*<string>([^<]*)<\/string>/.exec(readFileSync(plist, "utf8"));
    if (m && valid(m[1].trim())) fromPlist = m[1].trim();
  }
  const fromEnv = (process.env.MC_SPARKLE_PUBLIC_KEY || "").trim();
  if (fromEnv && !valid(fromEnv)) throw new Error("MC_SPARKLE_PUBLIC_KEY is not a 32-byte base64 Ed25519 public key");
  if (fromPlist && fromEnv && fromPlist !== fromEnv) throw new Error("MC_SPARKLE_PUBLIC_KEY differs from SUPublicEDKey in apps/macos/Resources/Info.plist");
  return fromPlist || fromEnv;
}
const APP_SPARKLE_KEY = sparklePublicKey();
const APP_TEAM_ID = (process.env.MC_APP_TEAM_ID || "").trim();
if (APP_TEAM_ID && !/^[A-Z0-9]{10}$/.test(APP_TEAM_ID)) throw new Error("MC_APP_TEAM_ID must be 10 characters A-Z, 0-9");
const mcpDistForSum = resolvePath("../mcp-google/dist/index.js");
const MCP_SERVER_SHA256 = existsSync(mcpDistForSum) ? createHash("sha256").update(readFileSync(mcpDistForSum)).digest("hex") : "";
if (!APP_SPARKLE_KEY || !APP_TEAM_ID) {
  console.warn(`[build] note: the modularOS app installer is off in this build (missing: ${[
    !APP_SPARKLE_KEY && "Sparkle public key", !APP_TEAM_ID && "MC_APP_TEAM_ID"].filter(Boolean).join(", ")}).`);
}
if (RELEASE && !MCP_SERVER_SHA256) {
  console.error("[build] release build needs ../mcp-google/dist/index.js (npm run build:mcp-google first): its SHA-256 goes into main.js");
  process.exit(1);
}

await esbuild.build({
  entryPoints: ["main.ts"],
  bundle: true,
  outfile: "main.js",
  external: ["obsidian", "electron", "child_process"],
  format: "cjs",
  platform: "node",
  target: "es2020",
  sourcemap: RELEASE ? false : "inline",
  minify: RELEASE,
  keepNames: RELEASE,
  legalComments: RELEASE ? "none" : "inline",
  loader: {
    ".py": "text",
    ".png": "binary",
    ".ttf": "binary",
    ".wasm": "binary",
    ".txt": "text",
  },
  define: {
    "process.env.GOOGLE_OAUTH_CLIENT_ID": JSON.stringify(envVars.GOOGLE_OAUTH_CLIENT_ID),
    "process.env.GOOGLE_OAUTH_CLIENT_SECRET": JSON.stringify(envVars.GOOGLE_OAUTH_CLIENT_SECRET),
    __MC_BUILD__: JSON.stringify(MC_BUILD),
    __MC_APP_TEAM_ID__: JSON.stringify(APP_TEAM_ID),
    __MC_SPARKLE_PUBLIC_KEY__: JSON.stringify(APP_SPARKLE_KEY),
    __MC_MCP_SERVER_SHA256__: JSON.stringify(MCP_SERVER_SHA256),
  },
}).catch(() => process.exit(1));

// Copy MCP Google server binary to plugin folder so it ships alongside main.js/styles.css.
// User's copy-to-vault flow: cp main.js styles.css manifest.json mcp-server.js <plugin-dir>/
const mcpDist = resolvePath("../mcp-google/dist/index.js");
if (existsSync(mcpDist)) {
  copyFileSync(mcpDist, "mcp-server.js");
  console.log("[build] Copied mcp-google dist → mcp-server.js");
} else {
  console.warn(
    "[build] WARNING: ../mcp-google/dist/index.js missing. " +
      "Run 'npm run build' in packages/mcp-google first, or Google Workspace MCP features will not work.",
  );
}
