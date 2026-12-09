// Testy wtyczki (src/*.test.ts): każdy plik bundluje esbuild (te same loadery co esbuild.config.mjs, „obsidian”
// i „electron” zewnętrzne), potem uruchamia je wbudowany runner `node --test`. Uruchom: npm run test:plugin.
import esbuild from "esbuild";
import { readdirSync, mkdtempSync, rmSync } from "node:fs";
import { join, resolve } from "node:path";
import { tmpdir } from "node:os";
import { spawnSync } from "node:child_process";

const root = resolve(import.meta.dirname, "..");
const tests = readdirSync(join(root, "src")).filter((f) => f.endsWith(".test.ts")).sort();
const out = mkdtempSync(join(tmpdir(), "mc-plugin-test-"));
try {
  await esbuild.build({
    entryPoints: tests.map((f) => join(root, "src", f)),
    bundle: true,
    outdir: out,
    outExtension: { ".js": ".cjs" },
    external: ["obsidian", "electron"],
    format: "cjs",
    platform: "node",
    target: "node20",
    logLevel: "warning",
    loader: { ".py": "text", ".png": "binary", ".ttf": "binary", ".wasm": "binary", ".txt": "text" },
    define: { __MC_BUILD__: JSON.stringify("test") },
  });
  const files = tests.map((f) => join(out, f.replace(/\.ts$/, ".cjs")));
  const r = spawnSync(process.execPath, ["--test", "--test-timeout=30000", ...files], { stdio: "inherit", cwd: root });
  process.exitCode = r.status ?? 1;
} finally {
  rmSync(out, { recursive: true, force: true });
}
