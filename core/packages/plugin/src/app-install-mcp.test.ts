/** mcp-server.js from the plugin's own release, checked against the sum built into main.js. Fake network, temp folder. */
import test from "node:test";
import assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as crypto from "crypto";
import { RELEASE_BASE, type HttpResponse } from "./app-install";
import { ensureMcpServer, MCP_SERVER_FILE } from "./app-install-mcp";

const sum = (b: Buffer | string) => crypto.createHash("sha256").update(b).digest("hex");
const GOOD = Buffer.from("#!/usr/bin/env node\nconsole.log('mcp');\n");
const URL_ = `${RELEASE_BASE}/v2.6.0/${MCP_SERVER_FILE}`;
const CDN = "https://release-assets.githubusercontent.com/y/mcp-server.js";

function world(routes: Record<string, { status: number; body?: Buffer; location?: string }>) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mc-mcp-"));
  const calls: string[] = [];
  const httpGet = async (url: string): Promise<HttpResponse> => {
    calls.push(url);
    const r = routes[url] ?? { status: 404 };
    const body = r.body ?? Buffer.alloc(0);
    return {
      status: r.status, location: r.location, discard() {},
      async text() { return body.toString("utf8"); },
      async saveTo(dest) { fs.writeFileSync(dest, body); return body.length; },
    };
  };
  return { dir, calls, httpGet, cleanup: () => fs.rmSync(dir, { recursive: true, force: true }) };
}

const published = { [URL_]: { status: 302, location: CDN }, [CDN]: { status: 200, body: GOOD } };

test("mcp-server.js missing: fetched through the allowed redirect, written atomically", async () => {
  const w = world(published);
  try {
    const r = await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: sum(GOOD), httpGet: w.httpGet });
    assert.deepEqual(r, { status: "updated" });
    assert.deepEqual(fs.readFileSync(path.join(w.dir, MCP_SERVER_FILE)), GOOD);
    assert.deepEqual(fs.readdirSync(w.dir), [MCP_SERVER_FILE], "no temporary file left");
    assert.deepEqual(w.calls, [URL_, CDN]);
  } finally { w.cleanup(); }
});

test("mcp-server.js with the right sum: no network", async () => {
  const w = world(published);
  try {
    fs.writeFileSync(path.join(w.dir, MCP_SERVER_FILE), GOOD);
    assert.deepEqual(await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: sum(GOOD), httpGet: w.httpGet }), { status: "ok" });
    assert.equal(w.calls.length, 0);
  } finally { w.cleanup(); }
});

test("mcp-server.js with another sum: replaced", async () => {
  const w = world(published);
  try {
    fs.writeFileSync(path.join(w.dir, MCP_SERVER_FILE), "old");
    assert.deepEqual(await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: sum(GOOD), httpGet: w.httpGet }), { status: "updated" });
    assert.deepEqual(fs.readFileSync(path.join(w.dir, MCP_SERVER_FILE)), GOOD);
  } finally { w.cleanup(); }
});

test("download with a wrong sum: the existing file stays, nothing half-written", async () => {
  const w = world({ [URL_]: { status: 200, body: Buffer.from("tampered") } });
  try {
    fs.writeFileSync(path.join(w.dir, MCP_SERVER_FILE), "old");
    const r = await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: sum(GOOD), httpGet: w.httpGet });
    assert.equal(r.status, "failed");
    assert.equal(fs.readFileSync(path.join(w.dir, MCP_SERVER_FILE), "utf8"), "old");
    assert.deepEqual(fs.readdirSync(w.dir), [MCP_SERVER_FILE]);
  } finally { w.cleanup(); }
});

test("not published (404) is quiet; foreign redirect fails; dev build without a sum does nothing", async () => {
  const w = world({ [URL_]: { status: 302, location: "https://evil.example/mcp-server.js" } });
  try {
    assert.deepEqual(await ensureMcpServer({ pluginDir: w.dir, version: "2.6.1", expectedSha256: sum(GOOD), httpGet: w.httpGet }), { status: "not-published" });
    const r = await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: sum(GOOD), httpGet: w.httpGet });
    assert.equal(r.status, "failed");
    assert.ok(!w.calls.includes("https://evil.example/mcp-server.js"));
    const n = w.calls.length;
    assert.deepEqual(await ensureMcpServer({ pluginDir: w.dir, version: "2.6.0", expectedSha256: "", httpGet: w.httpGet }), { status: "skipped" });
    assert.equal(w.calls.length, n);
    assert.deepEqual(fs.readdirSync(w.dir), []);
  } finally { w.cleanup(); }
});
