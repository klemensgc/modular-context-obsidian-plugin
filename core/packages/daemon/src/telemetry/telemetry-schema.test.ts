/** Schemat telemetrii, trucizna, czyściciel i filtr linii (zestaw z testing/suite.ts), świeżość list ze źródeł,
 *  blokada wersji schematu i generator tabeli. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { SCHEMA, type PropSpec } from "./schema";
import { runSuite, narrowBoundaryCases, poisonCorpus } from "./testing/suite";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");

test("zestaw telemetrii: zero porażek przy wszystkich regułach", () => {
  assert.deepEqual(runSuite(), []);
});

test("korpus trucizny ma ok. 200 wartości, zestaw typów wąskich obejmuje każdy typ napisowy", () => {
  assert.ok(poisonCorpus().length >= 150, `korpus: ${poisonCorpus().length}`);
  const names = narrowBoundaryCases().map(([n]) => n).join("\n");
  for (const t of Object.keys(SCHEMA.types)) assert.ok(names.includes(t) || (t === "timestamp" && names.includes("timestamp")) || (t === "uuid" && names.includes("distinct_id")),
    `brak zestawu granicznego dla typu ${t}`);
});

test("schemat: nazwy, typy, brak wolnego napisu, typy wąskie tylko w swoich polach", () => {
  const names = new Set<string>();
  const known = (t: string) => SCHEMA.base_types.includes(t) || t in SCHEMA.types || t in SCHEMA.structs;
  const used = new Map<string, Set<string>>();
  const walkNode = (spec: PropSpec, field: string) => {
    assert.notEqual(spec.type, "string", `wolny string w ${field}`);
    assert.ok(known(spec.type), `nieznany typ ${spec.type} w ${field}`);
    if (spec.type in SCHEMA.types) { if (!used.has(spec.type)) used.set(spec.type, new Set()); used.get(spec.type)!.add(field); }
    if (spec.type === "enum" || spec.type === "enum_set") assert.ok((spec as { values: string[] }).values.length > 0, field);
  };
  for (const e of SCHEMA.events) {
    assert.ok(!names.has(e.name), `duplikat ${e.name}`);
    names.add(e.name);
    assert.ok(/^\$?[a-z][a-z0-9_]*$/.test(e.name) || SCHEMA.spaced_event_names.includes(e.name), `nazwa ${e.name}`);
    assert.ok(e.name.startsWith("$") ? ["$exception", "$pageview"].includes(e.name) : true, `zarezerwowany przedrostek: ${e.name}`);
    assert.ok(["A", "K", "S"].includes(e.class));
    assert.ok(e.description.length > 0 && !/[ąćęłńóśźż]/i.test(e.description), `opis po angielsku: ${e.name}`);
    for (const [k, s] of Object.entries(e.properties)) { assert.ok(/^\$?[a-z][a-z0-9_]*$/.test(k), `właściwość ${k}`); walkNode(s, k); }
  }
  for (const [k, s] of Object.entries(SCHEMA.common)) walkNode(s, k);
  assert.equal(SCHEMA.events.length, 54);
  for (const [t, fields] of used) for (const f of fields) {
    assert.ok(SCHEMA.types[t].fields.some((x) => x === f || x.endsWith(`.${f}`) || x.startsWith(`${f}[`)), `typ ${t} użyty w niedozwolonym polu ${f}`);
  }
  for (const [n, t] of Object.entries(SCHEMA.types)) {
    assert.ok(t.fields.length > 0, `typ ${n} bez listy pól`);
    if (t.kind === "pattern" || t.kind === "pattern_set") assert.ok(t.pattern?.startsWith("^") && t.pattern.endsWith("$"), `wzorzec ${n} bez kotwic`);
  }
  assert.deepEqual(SCHEMA.types.user_text.fields, ["message"]);
});

test("schemat: każda zmiana podnosi schema_version (blokada skrótów)", () => {
  const lock = JSON.parse(readFileSync(join(root, "../shared/telemetry/schema.lock.json"), "utf8")) as Record<string, string>;
  const raw = JSON.parse(readFileSync(join(root, "../shared/telemetry/schema.json"), "utf8"));
  const version = raw.schema_version;
  delete raw.schema_version;
  const hash = createHash("sha256").update(JSON.stringify(raw)).digest("hex");
  assert.equal(lock[String(version)], hash, `schema.json zmieniony bez podniesienia schema_version (albo bez wpisu w schema.lock.json)`);
  for (const v of Object.keys(lock)) assert.ok(Number(v) <= version);
});

test("listy ze źródeł są świeże (gen-telemetry-lists.mjs --check)", () => {
  const r = spawnSync(process.execPath, [join(root, "scripts/gen-telemetry-lists.mjs"), "--check"], { encoding: "utf8", env: { ...process.env, MC_DAEMON_ROOT: root } });
  assert.equal(r.status, 0, r.stderr);
});

test("tabela TELEMETRY.md generowana ze schematu: każde zdarzenie, bez zdarzeń wycofanych, deterministycznie", () => {
  const run = () => spawnSync(process.execPath, [join(root, "scripts/gen-telemetry-table.mjs")], { encoding: "utf8", env: { ...process.env, MC_DAEMON_ROOT: root } });
  const a = run(), b = run();
  assert.equal(a.status, 0, a.stderr);
  assert.equal(a.stdout, b.stdout);
  for (const e of SCHEMA.events) assert.ok(a.stdout.includes(`| \`${e.name}\` |`), e.name);
  assert.ok(!/ph[cx]_/.test(a.stdout));
});

test("TELEMETRY.md w korzeniu repo: tabela zgodna ze schematem; bez obietnicy okresu przechowywania i usunięcia", (t) => {
  const doc = join(root, "../../../TELEMETRY.md");
  let text: string;
  try { text = readFileSync(doc, "utf8"); } catch { return t.skip("brak drzewa repo obok pakietu"); }
  const r = spawnSync(process.execPath, [join(root, "scripts/gen-telemetry-table.mjs"), "--check", doc], { encoding: "utf8", env: { ...process.env, MC_DAEMON_ROOT: root } });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(!/\b(retain|retention|kept for|stored for|deleted after|we delete|will be deleted)\b/i.test(text), "dokument nie obiecuje okresu ani usunięcia");
  assert.ok(text.replace(/\s+/g, " ").includes("IP addresses are not stored, and no location is derived from them"));
  assert.ok(/\*\*Data controller:\*\* \S/.test(text) && /\*\*Contact for data matters:\*\* \S+@\S+/.test(text), "administrator i kontakt");
  assert.ok(!/ph[cx]_/.test(text));
});

test("TELEMETRY.md: wyłączniki, które naprawdę działają (profil czytany przez sondę, polecenie, które istnieje)", (t) => {
  const doc = join(root, "../../../TELEMETRY.md");
  let text: string;
  try { text = readFileSync(doc, "utf8"); } catch { return t.skip("brak drzewa repo obok pakietu"); }
  const flat = text.replace(/\s+/g, " ");
  // Aplikacja zbiera zmienne sondą `/bin/zsh -lc` (powłoka logowania, nieinteraktywna): czyta ~/.zprofile, nie ~/.zshrc.
  assert.ok(flat.includes("`~/.zprofile`"), "dokument nie wskazuje ~/.zprofile");
  assert.ok(!/~\/\.zshrc`?\)? and restart/.test(flat) && !/for example `~\/\.zshrc`/.test(flat), "dokument każe wpisać zmienną do ~/.zshrc");
  // W PATH nie ma polecenia `dockd`: demon to dockd.cjs w paczce, uruchamiany jej node.
  assert.ok(!/`dockd telemetry off`/.test(flat), "dokument podaje polecenie `dockd`, którego nie ma w PATH");
  const cmd = /`(\S+\/Contents\/Helpers\/node) (\S+\/Contents\/Resources\/daemon\/dockd\.cjs) telemetry off`/.exec(flat);
  assert.ok(cmd, "brak pełnego polecenia wyłączenia");
  assert.equal(cmd![1].replace("/Contents/Helpers/node", ""), cmd![2].replace("/Contents/Resources/daemon/dockd.cjs", ""), "node i dockd.cjs z tej samej paczki");
});
