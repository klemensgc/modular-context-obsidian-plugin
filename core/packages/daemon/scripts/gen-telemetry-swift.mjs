// Generator stałych telemetrii dla aplikacji Swift ze schematu (core/packages/shared/telemetry/schema.json)
// i z listy aplikacji w repo (src/telemetry/lists.swift.json); sam kodu nie skanuje, ale `--check` sprawdza też,
// czy ta lista odpowiada kodowi aplikacji:
//  - TelemetryEvent: zdarzenia klasy A, których schemat wymienia nadawcę `app` (inne nie istnieją w aplikacji);
//  - TelemetryProperty: właściwości tych zdarzeń i wspólne właściwości, które podaje aplikacja;
//  - TelemetrySite: miejsca błędów obsługiwanych (`site` w `$exception`);
//  - specyfikacje właściwości, przedziały, zamknięta lista klas błędów i nazw funkcji aplikacji.
// Wynik: apps/macos/Sources/MOCore/Telemetry/TelemetrySchema.generated.swift, deterministyczny. `--check` porównuje
// z plikiem i kończy kodem 1 przy rozjeździe (test świeżości); tak samo, gdy lists.swift.json nie odpowiada kodowi
// aplikacji. `--check` niczego nie zapisuje.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(process.env.MC_DAEMON_ROOT || join(dirname(fileURLToPath(import.meta.url)), '..'));
const repo = join(root, '../../..');
const schemaFile = join(root, '../shared/telemetry/schema.json');
const swiftListsFile = join(root, 'src/telemetry/lists.swift.json');
export const outFile = join(repo, 'apps/macos/Sources/MOCore/Telemetry/TelemetrySchema.generated.swift');

/** Wspólne właściwości, które aplikacja dokłada sama (resztę dokłada usługa przy wysyłce). */
const APP_COMMON = ['app_version', 'build', 'os_version'];
/** Pola `$exception` budowane w aplikacji przez osobną funkcję, nie przez `emit`. */
const EXCEPTION = '$exception';

const SWIFT_KEYWORDS = new Set(['as', 'break', 'case', 'catch', 'class', 'continue', 'default', 'defer', 'do', 'else', 'enum', 'extension',
  'fallthrough', 'false', 'for', 'func', 'guard', 'if', 'import', 'in', 'init', 'is', 'let', 'nil', 'operator', 'protocol', 'public',
  'repeat', 'return', 'self', 'static', 'struct', 'subscript', 'super', 'switch', 'throw', 'throws', 'true', 'try', 'var', 'where', 'while']);

function caseName(name) {
  const parts = name.replace(/^\$/, '').split(/[_ ]+/).filter(Boolean);
  const out = parts.map((p, i) => (i === 0 ? p : p[0].toUpperCase() + p.slice(1))).join('');
  return SWIFT_KEYWORDS.has(out) ? `\`${out}\`` : out;
}

const lit = (s) => {
  if (!/^[\x20-\x7e]*$/.test(s) || s.includes('"#')) throw new Error(`napis spoza zakresu: ${JSON.stringify(s)}`);
  return /["\\]/.test(s) ? `#"${s}"#` : `"${s}"`;
};
const list = (xs, indent) => {
  const lines = [];
  let cur = '';
  for (const x of xs.map(lit)) {
    if (cur && cur.length + x.length + 2 > 110) { lines.push(cur); cur = ''; }
    cur += (cur ? ', ' : '') + x;
  }
  if (cur) lines.push(cur);
  return lines.map((l) => indent + l + ',').join('\n');
};

function spec(s, schema, where) {
  switch (s.type) {
    case 'bool': return '.bool';
    case 'int': return `.int(${s.min}, ${s.max})`;
    case 'enum': return `.oneOf([${s.values.map(lit).join(', ')}])`;
    case 'enum_set': return `.setOf([${s.values.map(lit).join(', ')}])`;
    case 'count_bucket': return '.countBucket';
    case 'duration_bucket': return '.durationBucket';
    case 'version': return '.version';
    case 'error_class': return '.errorClass';
    case 'status_row_set': return `.setOf([${schema.types.status_row_set.values.map(lit).join(', ')}])`;
    default: throw new Error(`${where}: typ ${s.type} nieobsługiwany w aplikacji`);
  }
}

export function generate() {
  const schema = JSON.parse(readFileSync(schemaFile, 'utf8'));
  const swiftLists = JSON.parse(readFileSync(swiftListsFile, 'utf8'));
  const events = schema.events.filter((e) => e.class === 'A' && !e.deprecated && e.senders.includes('app'));
  const props = new Set(APP_COMMON);
  for (const e of events) if (e.name !== EXCEPTION) for (const k of Object.keys(e.properties)) props.add(k);
  const exc = schema.events.find((e) => e.name === EXCEPTION);
  const sites = exc?.properties.site?.values ?? [];
  const swiftFns = [...new Set(swiftLists.functionNames)].sort();
  const errorClasses = [...new Set(swiftLists.errorClasses)].sort();

  const out = [];
  out.push('// Wygenerowane przez core/packages/daemon/scripts/gen-telemetry-swift.mjs ze schematu telemetrii');
  out.push('// (core/packages/shared/telemetry/schema.json) i z kodu aplikacji. Nie edytować ręcznie.');
  out.push('import Foundation');
  out.push('');
  out.push('/// Zdarzenia, które wolno zgłosić aplikacji (klasa A, nadawca `app` w schemacie).');
  out.push('public enum TelemetryEvent: String, CaseIterable, Sendable {');
  for (const e of events) out.push(`  case ${caseName(e.name)} = ${lit(e.name)}`);
  out.push('}');
  out.push('');
  out.push('/// Właściwości zdarzeń aplikacji i wspólne właściwości, które podaje aplikacja.');
  out.push('public enum TelemetryProperty: String, CaseIterable, Sendable {');
  for (const p of [...props].sort()) out.push(`  case ${caseName(p)} = ${lit(p)}`);
  out.push('}');
  out.push('');
  out.push('/// Miejsca błędów obsługiwanych w aplikacji (`site` w `$exception`).');
  out.push('public enum TelemetrySite: String, CaseIterable, Sendable {');
  for (const s of sites) out.push(`  case ${caseName(s)} = ${lit(s)}`);
  out.push('}');
  out.push('');
  out.push('enum TelemetryGenerated {');
  out.push(`  static let schemaVersion = ${schema.schema_version}`);
  out.push(`  static let noticeVersion = ${schema.notice_version}`);
  out.push(`  static let versionPattern = #"${schema.types.version.pattern}"#`);
  out.push(`  static let versionMaxLength = ${schema.types.version.maxLength}`);
  out.push(`  static let durationBuckets: [String] = [${schema.buckets.duration.map(lit).join(', ')}]`);
  out.push(`  static let countBuckets: [String] = [${schema.buckets.count.map(lit).join(', ')}]`);
  out.push(`  static let exceptionOrigins: [String] = [${schema.types.exception_value.values.map(lit).join(', ')}]`);
  out.push(`  static let frameFiles: [String] = [${schema.types.frame_file.values.map(lit).join(', ')}]`);
  out.push(`  static let errorCodeRange = ${exc.properties.error_code.min}...${exc.properties.error_code.max}`);
  out.push('  static let common: [TelemetryProperty: TelemetrySpec] = [');
  for (const p of APP_COMMON) out.push(`    .${caseName(p)}: ${spec(schema.common[p], schema, p)},`);
  out.push('  ]');
  out.push('  static let events: [TelemetryEvent: [TelemetryProperty: TelemetrySpec]] = [');
  for (const e of events) {
    if (e.name === EXCEPTION) { out.push(`    .${caseName(e.name)}: [:],`); continue; }
    const entries = Object.entries(e.properties);
    if (!entries.length) { out.push(`    .${caseName(e.name)}: [:],`); continue; }
    out.push(`    .${caseName(e.name)}: [`);
    for (const [k, s] of entries) out.push(`      .${caseName(k)}: ${spec(s, schema, `${e.name}.${k}`)},`);
    out.push('    ],');
  }
  out.push('  ]');
  out.push('  static let errorClasses: [String] = [');
  out.push(list(errorClasses, '    '));
  out.push('  ]');
  out.push('  /// Nazwy funkcji i typów z kodu aplikacji (ramka raportu awarii spoza listy → `<fn>`).');
  out.push('  static let functionNames: [String] = [');
  out.push(list(swiftFns, '    '));
  out.push('  ]');
  out.push('}');
  return out.join('\n') + '\n';
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const text = generate();
  if (process.argv.includes('--check')) {
    // Stałe biorą nazwy z lists.swift.json: nieaktualna lista z kodu aplikacji to też nieaktualne stałe.
    const { swiftListsFresh } = await import('./gen-telemetry-lists.mjs');
    if (!swiftListsFresh()) {
      console.error('lists.swift.json is stale: run node scripts/gen-telemetry-lists.mjs --swift, then node scripts/gen-telemetry-swift.mjs');
      process.exit(1);
    }
    let cur = '';
    try { cur = readFileSync(outFile, 'utf8'); } catch {}
    if (cur !== text) { console.error('TelemetrySchema.generated.swift is stale: run node scripts/gen-telemetry-swift.mjs'); process.exit(1); }
    console.log('TelemetrySchema.generated.swift up to date');
  } else {
    writeFileSync(outFile, text);
    console.log(`written ${relative(repo, outFile)}`);
  }
}
