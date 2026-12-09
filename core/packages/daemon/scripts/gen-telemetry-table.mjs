// Tabela zdarzeń do TELEMETRY.md generowana ze schematu (core/packages/shared/telemetry/schema.json).
// Bez argumentów: wypisuje tabelę. `--write PLIK`: podmienia blok między znacznikami w pliku.
// `--check PLIK`: kod 1, gdy blok w pliku różni się od wygenerowanego.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(process.env.MC_DAEMON_ROOT || join(dirname(fileURLToPath(import.meta.url)), '..'));
export const START = '<!-- telemetry-table:start (generated from schema.json, do not edit) -->';
export const END = '<!-- telemetry-table:end -->';
const CLASS = { A: 'automatic', K: 'on click', S: 'product page' };

function typeText(spec, schema) {
  switch (spec.type) {
    case 'enum': return `one of ${spec.values.join(', ')}`;
    case 'enum_set': return `set of ${spec.values.join(', ')}`;
    case 'bool': return 'yes/no';
    case 'int': return `whole number ${spec.min}–${spec.max}`;
    case 'number': return `number ${spec.min}–${spec.max}`;
    case 'const': return `always ${JSON.stringify(spec.value)}`;
    case 'count_bucket': return `count range (${schema.buckets.count.join(', ')})`;
    case 'duration_bucket': return `time range (${schema.buckets.duration.join(', ')})`;
    default: return spec.type;
  }
}

export function renderTable(schema) {
  const esc = (s) => String(s).replace(/\|/g, '\\|');
  const rows = ['| Event | Kind | Sent by | What it says | Properties |', '|---|---|---|---|---|'];
  for (const e of schema.events) {
    if (e.deprecated) continue;
    const props = Object.entries(e.properties).map(([k, v]) => `\`${k}\`: ${typeText(v, schema)}`);
    for (const d of e.dynamicProperties ?? []) props.push(`\`${d.prefix}<id>\`: ${typeText(d.type, schema)}`);
    rows.push(`| \`${esc(e.name)}\` | ${CLASS[e.class]} | ${e.senders.join(', ')} | ${esc(e.description)} | ${esc(props.join('; ') || 'none')} |`);
  }
  const common = Object.entries(schema.common).map(([k, v]) => `\`${k}\` (${typeText(v, schema)})`).join(', ');
  return `${START}\nSchema version ${schema.schema_version}. Events can also carry: ${esc(common)}.\n\n${rows.join('\n')}\n${END}`;
}

export function loadSchema() {
  return JSON.parse(readFileSync(join(root, '../shared/telemetry/schema.json'), 'utf8'));
}

function splice(text, table) {
  const a = text.indexOf(START), b = text.indexOf(END);
  if (a < 0 || b < a) return null;
  return text.slice(0, a) + table + text.slice(b + END.length);
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const table = renderTable(loadSchema());
  const [mode, file] = process.argv.slice(2);
  if (!mode) { console.log(table); process.exit(0); }
  const text = readFileSync(file, 'utf8');
  const next = splice(text, table);
  if (next === null) { console.error(`no table markers in ${file}`); process.exit(1); }
  if (mode === '--check') { if (next !== text) { console.error(`${file}: telemetry table is stale`); process.exit(1); } console.log('telemetry table up to date'); }
  else if (mode === '--write') writeFileSync(file, next);
  else { console.error('usage: gen-telemetry-table.mjs [--write|--check FILE]'); process.exit(2); }
}
