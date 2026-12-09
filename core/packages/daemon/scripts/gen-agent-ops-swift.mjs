// Typ Swift listy operacji polecenia `modularos`: core/packages/shared/agent/operations.json →
// apps/macos/Sources/MOCore/Agent/AgentOperations.generated.swift (`AgentOpKey`, `AgentOpSpec`, `AgentOperations`).
// Przed zapisem lista przechodzi te same reguły co w usłudze (src/agent-ops/ops.ts, zbundlowany w locie esbuildem),
// więc lista z błędem nie daje pliku. `--check` porównuje plik z wynikiem (test usługi agent-ops/ops.test.ts);
// `--file <ścieżka>` sprawdza albo zapisuje inny plik (testy mutacji).
import { build } from 'esbuild';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const repo = resolve(root, '../../..');
export const SWIFT_OUT = join(repo, 'apps/macos/Sources/MOCore/Agent/AgentOperations.generated.swift');

/** Moduł src/agent-ops/ops.ts (listProblems, loadOperations, OPS). */
export async function opsModule() {
  const r = await build({
    entryPoints: [join(root, 'src/agent-ops/ops.ts')], absWorkingDir: root, bundle: true, platform: 'node',
    target: 'node22', format: 'esm', write: false, logLevel: 'silent',
  });
  const code = r.outputFiles[0].text;
  return import(`data:text/javascript;base64,${Buffer.from(code).toString('base64')}`);
}

const lit = (s) => `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n')}"`;
const arr = (a) => `[${(a ?? []).map(lit).join(', ')}]`;
const opt = (v) => (v === undefined ? 'nil' : lit(v));
const optInt = (v) => (v === undefined ? 'nil' : String(v));
const KEYWORDS = new Set(['do', 'enum', 'default', 'in', 'is', 'as', 'case', 'func', 'let', 'var', 'class', 'struct', 'return', 'switch']);
const ident = (s) => (KEYWORDS.has(s) ? `\`${s}\`` : s);

/** `notch.widget` → `notchWidget`, `agents.may-change` → `agentsMayChange`. */
export function caseName(key) {
  const parts = key.split(/[.-]/).filter(Boolean);
  return ident(parts.map((p, i) => (i === 0 ? p : p[0].toUpperCase() + p.slice(1))).join(''));
}

const CLASS = { local: '.local', exposes: '.exposes', secret: '.secret', 'person-only': '.personOnly' };

export function generate(list) {
  const out = [];
  out.push('// Wygenerowane przez core/packages/daemon/scripts/gen-agent-ops-swift.mjs z core/packages/shared/agent/operations.json.');
  out.push('// Nie edytuj ręcznie: zmień listę i uruchom generator (test usługi sprawdza świeżość: --check).');
  out.push('import Foundation');
  out.push('');
  out.push('/// Klucz operacji polecenia `modularos`. Klucz nie zmienia się po wydaniu.');
  out.push('public enum AgentOpKey: String, CaseIterable, Sendable {');
  for (const o of list.operations) out.push(`  case ${caseName(o.key)} = ${lit(o.key)}`);
  out.push('}');
  out.push('');
  out.push('public enum AgentOpKind: String, Sendable { case set, `do`, status }');
  out.push('public enum AgentOpType: String, Sendable { case `enum`, int, text }');
  out.push('/// `local` od razu; `exposes` po kliknięciu pytania aplikacji; `secret` tylko „set / not set”; `person-only` tylko');
  out.push('/// odczyt i ekran do otwarcia.');
  out.push('public enum AgentOpClass: String, Sendable { case local, exposes, secret, personOnly = "person-only" }');
  out.push('/// Jak wartość wychodzi: `personal` tylko przez jawne `get KEY`, `secret` nigdy.');
  out.push('public enum AgentOpValueKind: String, Sendable { case plain, personal, secret }');
  out.push('');
  out.push('public struct AgentOpSpec: Equatable, Sendable {');
  out.push('  public let key: AgentOpKey');
  out.push('  public let kind: AgentOpKind');
  out.push('  public let type: AgentOpType?');
  out.push('  public let values: [String]');
  out.push('  public let min: Int?');
  out.push('  public let max: Int?');
  out.push('  public let pattern: String?');
  out.push('  public let page: String');
  out.push('  public let label: String');
  out.push('  public let opClass: AgentOpClass');
  out.push('  /// Wartości wymagające pytania aplikacji; pusta lista przy `exposes` = każda wartość.');
  out.push('  public let exposesWhen: [String]');
  out.push('  /// Wartości dla wołającego z agentem; pusta lista = wszystkie z `values`.');
  out.push('  public let agentValues: [String]');
  out.push('  public let card: String?');
  out.push('  public let button: String?');
  out.push('  public let value: AgentOpValueKind');
  out.push('  public let show: String?');
  out.push('');
  out.push('  /// Zmiana na `value` wymaga kliknięcia w pytanie aplikacji.');
  out.push('  public func needsAsk(_ value: String) -> Bool {');
  out.push('    opClass == .exposes && (exposesWhen.isEmpty || exposesWhen.contains(value))');
  out.push('  }');
  out.push('}');
  out.push('');
  out.push('public enum AgentOperations {');
  out.push(`  public static let schema = ${list.schema}`);
  out.push('  /// Strony: id → droga w aplikacji.');
  out.push('  public static let pages: [String: [String]] = [');
  for (const p of list.pages) out.push(`    ${lit(p.id)}: ${arr(p.path)},`);
  out.push('  ]');
  out.push('  /// Ekrany, które `modularos show` może otworzyć.');
  out.push(`  public static let screens: [String] = ${arr(list.screens.map((s) => s.id))}`);
  out.push('  public static let specs: [AgentOpKey: AgentOpSpec] = [');
  for (const o of list.operations) {
    out.push(`    .${caseName(o.key)}: AgentOpSpec(`);
    out.push(`      key: .${caseName(o.key)}, kind: .${ident(o.kind)}, type: ${o.type ? `.${ident(o.type)}` : 'nil'}, values: ${arr(o.values)},`);
    out.push(`      min: ${optInt(o.min)}, max: ${optInt(o.max)}, pattern: ${opt(o.pattern)}, page: ${lit(o.page)}, label: ${lit(o.label)},`);
    out.push(`      opClass: ${CLASS[o.class]}, exposesWhen: ${arr(o.exposesWhen)}, agentValues: ${arr(o.agentValues)},`);
    out.push(`      card: ${opt(o.card)}, button: ${opt(o.button)}, value: .${o.value ?? 'plain'}, show: ${opt(o.show)}),`);
  }
  out.push('  ]');
  out.push('');
  out.push('  public static func spec(_ key: AgentOpKey) -> AgentOpSpec { specs[key]! }');
  out.push('}');
  return out.join('\n') + '\n';
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const i = process.argv.indexOf('--file');
  const file = i > 0 && process.argv[i + 1] ? resolve(process.argv[i + 1]) : SWIFT_OUT;
  const m = await opsModule();
  const problems = m.listProblems(JSON.parse(readFileSync(join(repo, 'core/packages/shared/agent/operations.json'), 'utf8')));
  if (problems.length) { console.error(`operations.json: ${problems.join('; ')}`); process.exit(1); }
  const text = generate(m.OPS);
  if (process.argv.includes('--check')) {
    let cur = '';
    try { cur = readFileSync(file, 'utf8'); } catch {}
    if (cur !== text) { console.error('AgentOperations.generated.swift is stale: run node scripts/gen-agent-ops-swift.mjs'); process.exit(1); }
    console.log('AgentOperations.generated.swift up to date');
  } else {
    writeFileSync(file, text);
    console.log(`written ${relative(repo, file)}`);
  }
}
