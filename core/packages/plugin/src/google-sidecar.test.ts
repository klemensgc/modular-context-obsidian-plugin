// Sidecar MCP Google: build bez danych „Quick Connect” nie może skasować clientId/clientSecret ani refresh tokena,
// które sidecar już ma (bez nich serwer MCP odpowiada TOKEN_INVALID „missing required field: clientId”).
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";

const home = mkdtempSync(join(tmpdir(), "mc-sidecar-"));
process.env.HOME = home; // SIDECAR_DIR liczy się z homedir() przy pierwszym imporcie modułu (niżej, dynamicznie)

const tokens = (over: Record<string, unknown> = {}) =>
  ({
    accessToken: "at-1",
    refreshToken: "rt-1",
    expiresAt: Date.parse("2026-11-19T12:00:00Z"),
    accountEmail: "k@example.com",
    scope: "openid",
    ...over,
  }) as any;

test("keepClientCreds: niepuste przychodzące wygrywają, puste nie kasują istniejących", async () => {
  const { keepClientCreds } = await import("./google/mcp-config/credentials-sidecar");
  assert.deepEqual(keepClientCreds({ clientId: "a", clientSecret: "b" }, { clientId: "x", clientSecret: "y" }), {
    clientId: "a",
    clientSecret: "b",
  });
  assert.deepEqual(keepClientCreds({ clientId: "", clientSecret: "" }, { clientId: "x", clientSecret: "y" }), {
    clientId: "x",
    clientSecret: "y",
  });
  assert.deepEqual(keepClientCreds({ clientId: "", clientSecret: "" }, null), { clientId: "", clientSecret: "" });
  // Połowiczne dane nie są danymi: bez sekretu nie da się odświeżyć tokena
  assert.deepEqual(keepClientCreds({ clientId: "a", clientSecret: "" }, { clientId: "x", clientSecret: "y" }), {
    clientId: "x",
    clientSecret: "y",
  });
});

test("writeAccountCredentials: zapis z buildu bez Quick Connect zachowuje dane klienta i refresh token", async () => {
  const mod = await import("./google/mcp-config/credentials-sidecar");
  try {
    assert.ok(mod.SIDECAR_DIR.startsWith(home), "test musi pisać w tymczasowym HOME");
    const P = mod.vaultSidecarPaths(join(home, "vault"));
    mod.writeAccountCredentials(P, "k@example.com", tokens(), { clientId: "cid", clientSecret: "sec", pluginVersion: "t" });
    mod.writeAccountCredentials(P, "k@example.com", tokens({ accessToken: "at-2", refreshToken: undefined }), {
      clientId: "",
      clientSecret: "",
      pluginVersion: "t",
    });
    const dir = P.accountsDir;
    const path = join(dir, "k-at-example-com", "credentials.json");
    const saved = JSON.parse(readFileSync(path, "utf8"));
    assert.equal(saved.clientId, "cid");
    assert.equal(saved.clientSecret, "sec");
    assert.equal(saved.refreshToken, "rt-1");
    assert.equal(saved.accessToken, "at-2");
    assert.equal(statSync(path).mode & 0o777, 0o600);

    // Nowy refresh token (inny grant, np. BYO) nie dostaje danych starego klienta
    mod.writeAccountCredentials(P, "k@example.com", tokens({ refreshToken: "rt-byo" }), {
      clientId: "",
      clientSecret: "",
      pluginVersion: "t",
    });
    const byo = JSON.parse(readFileSync(path, "utf8"));
    assert.equal(byo.refreshToken, "rt-byo");
    assert.equal(byo.clientId, "");

    // Uszkodzony plik nie blokuje zapisu
    writeFileSync(path, "{nie json");
    mod.writeAccountCredentials(P, "k@example.com", tokens(), { clientId: "cid", clientSecret: "sec", pluginVersion: "t" });
    assert.equal(JSON.parse(readFileSync(path, "utf8")).clientId, "cid");
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});
