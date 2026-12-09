/** Strażnik źródeł telemetrii (skan statyczny drzewa repo):
 *  - nazwa hosta PostHoga stoi wyłącznie w konfiguracji (`telemetry/config.json`, stałe na górze `start.sh`,
 *    `config.ts` usługi) i w testach;
 *  - stałej hosta i połączenia (`fetch`) w kodzie telemetrii używa tylko nadawca (`sender.ts`);
 *  - każde wywołanie `emit("…")` w kodzie usługi i każde zdarzenie z podsłuchu używa nazwy ze schematu z nadawcą `service`;
 *  - każdy identyfikator błędu połykanego w kodzie jest na liście `SWALLOWED_SITES`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { EVENTS } from "./schema";
import { TAP_EVENTS } from "./tap";
import { SWALLOWED_SITES, USAGE_COUNTERS } from "./counters";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");

const SKIP_DIRS = new Set(["node_modules", "dist", ".build", ".git", "build", "DerivedData", ".wt"]);

function walk(dir: string, acc: string[] = []): string[] {
  let names: string[];
  try { names = readdirSync(dir); } catch { return acc; }
  for (const n of names) {
    if (SKIP_DIRS.has(n)) continue;
    const p = join(dir, n);
    let st;
    try { st = statSync(p); } catch { continue; }
    if (st.isDirectory()) walk(p, acc);
    else if (st.isFile() && st.size < 2 * 1024 * 1024 && /\.(ts|tsx|mjs|cjs|js|json|swift|sh|py|zsh|plist|html|css)$|^start\.sh$/.test(n)) acc.push(p);
  }
  return acc;
}

const isTest = (rel: string) => /\.test\.tsx?$|(^|\/)test-[^/]*\.sh$|(^|\/)Tests\/|(^|\/)testing\/|(^|\/)testdata\//.test(rel);

test("nazwa hosta PostHoga tylko w konfiguracji (i w testach)", (t) => {
  if (!existsSync(join(repo, "telemetry/config.json"))) return t.skip("brak drzewa repo obok pakietu");
  const roots = ["core/packages", "apps/macos/Sources", "apps/macos/scripts", "enabler", "scripts", "telemetry"].map((d) => join(repo, d));
  const files = [...roots.flatMap((d) => walk(d)), join(repo, "start.sh")].filter((f) => existsSync(f));
  const allowed = new Set(["telemetry/config.json", "start.sh", "core/packages/daemon/src/telemetry/config.ts"]);
  const hits: string[] = [];
  for (const f of files) {
    const rel = relative(repo, f);
    if (isTest(rel) || allowed.has(rel)) continue;
    if (/posthog\.com/i.test(readFileSync(f, "utf8"))) hits.push(rel);
  }
  assert.ok(files.length > 100, `skan widzi drzewo (${files.length} plików)`);
  assert.deepEqual(hits, []);
});

test("stała hosta i `fetch` w kodzie telemetrii tylko w nadawcy", () => {
  const dir = join(root, "src/telemetry");
  for (const n of readdirSync(dir)) {
    if (!n.endsWith(".ts") || n.endsWith(".test.ts")) continue;
    const text = readFileSync(join(dir, n), "utf8");
    if (n !== "sender.ts") assert.ok(!/\bfetch\s*\(/.test(text), `${n}: fetch poza nadawcą`);
    if (n !== "sender.ts" && n !== "config.ts") assert.ok(!/\bEU_HOST\b/.test(text), `${n}: stała hosta poza konfiguracją i nadawcą`);
  }
  const outside = walk(join(root, "src")).filter((f) => !f.includes("/telemetry/") && !isTest(relative(root, f)) && f.endsWith(".ts"));
  for (const f of outside) assert.ok(!/\bEU_HOST\b|telemetry\/sender/.test(readFileSync(f, "utf8")), `${relative(root, f)}: nadawca albo host poza telemetrią`);
});

test("wywołania `emit(\"…\")` w usłudze i zdarzenia podsłuchu: nazwy ze schematu z nadawcą `service`", () => {
  const files = walk(join(root, "src")).filter((f) => f.endsWith(".ts") && !isTest(relative(root, f)));
  const names = new Set<string>();
  for (const f of files) {
    for (const m of readFileSync(f, "utf8").matchAll(/\b(?:tel|telemetry|svc|this)\??\.emit\(\s*["'`]([^"'`]+)["'`]/g)) {
      if (/\/telemetry\//.test(f) || /\btel\b|telemetry/.test(m[0])) names.add(m[1]);
    }
  }
  assert.ok(names.has("service_started") && names.has("service_stopped") && names.has("heartbeat_daily"), [...names].join(","));
  for (const n of names) assert.ok(EVENTS.get(n)?.senders.includes("service"), `emit("${n}") spoza schematu albo nie od usługi`);
  for (const ev of Object.values(TAP_EVENTS)) assert.ok(EVENTS.get(ev.event)?.senders.includes("service"), ev.event);
});

test("identyfikatory błędów połykanych i liczników w kodzie są na zamkniętych listach", () => {
  const files = walk(join(root, "src")).filter((f) => f.endsWith(".ts") && !isTest(relative(root, f)));
  const sites = new Set<string>(), counters = new Set<string>();
  for (const f of files) {
    const text = readFileSync(f, "utf8");
    for (const m of text.matchAll(/noteSwallowed\(\s*"([^"]+)"/g)) sites.add(m[1]);
    for (const m of text.matchAll(/noteCount\(\s*"([^"]+)"/g)) counters.add(m[1]);
  }
  assert.ok(sites.size >= 6, [...sites].join(","));
  for (const s of sites) assert.ok((SWALLOWED_SITES as readonly string[]).includes(s), s);
  for (const c of counters) assert.ok((USAGE_COUNTERS as readonly string[]).includes(c), c);
});

test("teksty dla ludzi: bez obietnic „no telemetry”, „nothing is sent to …”, „anonymous” (wyjątki: zdania o jednej funkcji)", (t) => {
  if (!existsSync(join(repo, "telemetry/config.json"))) return t.skip("brak drzewa repo obok pakietu");
  // Pliki, które są także w drzewie publicznym (README.md jest tam angielską nakładką). Dokumenty tylko z repo
  // prywatnego sprawdza scripts/publikacja/test-skan-posthog.sh tym samym wzorcem.
  const single = ["TELEMETRY.md", "INSTALL.md", "README.md", "core/README.md", "start.sh", "enabler/bin/modularos-setup"];
  const dirs = ["apps/macos/Sources", "core/packages/plugin/src", "core/packages/shared/src", "core/packages/daemon/src", "core/packages/mcp-google/src"];
  const files = [...single.map((f) => join(repo, f)), ...dirs.flatMap((d) => walkAll(join(repo, d)))].filter((f) => existsSync(f));
  const promise = /no telemetry|zero telemetry|nothing is sent to (the authors|us|anyone|receptionos)|nothing leaves your mac|never leaves? your mac|\banonymous\b|nie ma telemetrii|phone-home|anonimow/i;
  // Zdania o konkretnej funkcji, prawdziwe w swoim kontekście (tokeny Google we wtyczce).
  const allowed = new Set([
    "core/packages/plugin/src/google/ui/connect-google-modal.ts|Your tokens never leave your machine.",
  ]);
  const hits: string[] = [];
  for (const f of files) {
    const rel = relative(repo, f);
    if (isTest(rel)) continue;
    readFileSync(f, "utf8").split("\n").forEach((line, i) => {
      const l = line.replace(/<anonymous>/g, "");
      if (!promise.test(l)) return;
      if ([...allowed].some((a) => { const [p, s] = a.split("|"); return p === rel && l.includes(s); })) return;
      hits.push(`${rel}:${i + 1}`);
    });
  }
  assert.ok(files.length > 100, `skan widzi drzewo (${files.length} plików)`);
  assert.deepEqual(hits, []);
});

function walkAll(dir: string, acc: string[] = []): string[] {
  let names: string[];
  try { names = readdirSync(dir); } catch { return acc; }
  for (const n of names) {
    if (SKIP_DIRS.has(n)) continue;
    const p = join(dir, n);
    let st;
    try { st = statSync(p); } catch { continue; }
    if (st.isDirectory()) walkAll(p, acc);
    else if (st.isFile() && st.size < 2 * 1024 * 1024 && /\.(ts|tsx|mjs|swift|md|html|yml|sh)$/.test(n)) acc.push(p);
  }
  return acc;
}
