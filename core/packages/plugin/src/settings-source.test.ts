/** Test źródeł: data.json wtyczki czyta i zapisuje wyłącznie magazyn ustawień (src/settings-store.ts).
 *  Bezpośrednie loadData()/saveData() gdziekolwiek indziej wraca do wzoru, który gubił klucze. */
import test from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync, existsSync } from "node:fs";
import { join, relative, resolve } from "node:path";

const root = resolve(process.cwd());

function sources(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) out.push(...sources(p));
    else if (/\.tsx?$/.test(name) && !/\.test\.tsx?$/.test(name)) out.push(p);
  }
  return out;
}

test("źródła wtyczki: brak bezpośrednich loadData()/saveData() poza magazynem ustawień", () => {
  assert.ok(existsSync(join(root, "main.ts")), `uruchom z katalogu wtyczki (cwd: ${root})`);
  const files = [join(root, "main.ts"), ...sources(join(root, "src"))];
  const store = join(root, "src", "settings-store.ts");
  assert.ok(files.includes(store));
  const hits: string[] = [];
  for (const f of files) {
    if (f === store) continue;
    readFileSync(f, "utf8").split("\n").forEach((line, i) => {
      const code = line.replace(/\/\/.*$/, "").replace(/^\s*\*.*$/, "");
      if (/\.\s*(loadData|saveData)\s*\(/.test(code)) hits.push(`${relative(root, f)}:${i + 1}: ${line.trim()}`);
    });
  }
  assert.deepEqual(hits, []);
});

test("źródła wtyczki: magazyn jest jedynym miejscem wołającym loadData i saveData Obsidiana", () => {
  const text = readFileSync(join(root, "src", "settings-store.ts"), "utf8");
  assert.match(text, /plugin\.loadData\(\)/);
  assert.match(text, /plugin\.saveData\(data\)/);
  assert.match(readFileSync(join(root, "main.ts"), "utf8"), /settingsStoreForPlugin\(this,/);
});
