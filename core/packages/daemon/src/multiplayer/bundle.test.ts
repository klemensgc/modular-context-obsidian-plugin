/** Multiplayer: the SDK is bundled into the service without its optional server stacks (express, gRPC, databases). */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

test("service bundle has the A2A SDK and none of its optional peers", () => {
  const bundle = process.env.MC_DOCKD_BUNDLE;
  if (!bundle) return;
  const text = readFileSync(bundle, "utf8");
  assert.match(text, /a2a-protocol\.org/);
  for (const banned of [/require\("express"\)/, /require\("@grpc\/grpc-js"\)/, /require\("pg"\)/, /require\("mysql2/, /require\("better-sqlite3"\)/, /require\("kysely"\)/]) {
    assert.doesNotMatch(text, banned);
  }
});
