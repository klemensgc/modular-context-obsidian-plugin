// Generator zamkniętych list telemetrii ze źródeł usługi (packages/daemon/src i packages/shared/src, bez testów):
//  - logLines: nazwa linii dziennika → klucz → literały, które kod wpisuje pod tym kluczem (wartość dynamiczna
//    nie dodaje niczego; filtr linii zamienia ją na <hidden>);
//  - functionNames: nazwy funkcji, metod i klas zdefiniowanych w kodzie (ramka stosu spoza listy → <fn>);
//  - errorClasses: klasy błędów z kodu, wbudowane klasy JS, kody błędów systemu i Node (spoza listy → other);
//  - routes: trasy lokalne `/api/…` zapisane w kodzie jako stałe, w postaci identyfikatora (ukośniki → kropki;
//    ścieżka spoza listy → other).
// Wynik: src/telemetry/lists.generated.json, posortowany, deterministyczny. `--check` porównuje z plikiem
// i kończy kodem 1 przy rozjeździe (test świeżości).
// `--swift`: osobno src/telemetry/lists.swift.json dla aplikacji: nazwy funkcji i typów z kodu Swift oraz klasy błędów
// aplikacji (typy zgodne z `Error`, typy błędów biblioteki standardowej Swift, znane domeny błędów Apple, typy wyjątków
// i sygnały z raportu awarii). Listy usługi i aplikacji są rozłączne w użyciu: walidator bierze listę nadawcy zdarzenia
// i języka ramki.
// `--swift --check` tylko porównuje ten plik z kodem i kończy kodem 1 przy rozjeździe (niczego nie zapisuje); ten sam
// rozjazd zgłasza `gen-telemetry-swift.mjs --check`, więc zmiana w aplikacji wymaga odświeżenia obu plików.
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import ts from 'typescript';

const root = resolve(process.env.MC_DAEMON_ROOT || join(dirname(fileURLToPath(import.meta.url)), '..'));
const outFile = join(root, 'src/telemetry/lists.generated.json');
const sourceRoots = [join(root, 'src'), join(root, '../shared/src')];
/** Kod aplikacji Swift (ten sam katalog repo). Brak katalogu = brak nazw ze Swifta. */
const swiftRoot = join(root, '../../../apps/macos/Sources');
const swiftOutFile = join(root, 'src/telemetry/lists.swift.json');

const BUILTIN_ERRORS = ['AbortError', 'AggregateError', 'DOMException', 'Error', 'EvalError', 'RangeError', 'ReferenceError',
  'SyntaxError', 'TimeoutError', 'TypeError', 'URIError'];
const ERRNO = ['E2BIG', 'EACCES', 'EADDRINUSE', 'EADDRNOTAVAIL', 'EAFNOSUPPORT', 'EAGAIN', 'EAI_AGAIN', 'EAI_FAIL', 'EAI_NONAME',
  'EALREADY', 'EBADF', 'EBUSY', 'ECANCELED', 'ECHILD', 'ECONNABORTED', 'ECONNREFUSED', 'ECONNRESET', 'EDEADLK', 'EDESTADDRREQ',
  'EDQUOT', 'EEXIST', 'EFAULT', 'EFBIG', 'EHOSTDOWN', 'EHOSTUNREACH', 'EILSEQ', 'EINPROGRESS', 'EINTR', 'EINVAL', 'EIO',
  'EISCONN', 'EISDIR', 'ELOOP', 'EMFILE', 'EMLINK', 'EMSGSIZE', 'ENAMETOOLONG', 'ENETDOWN', 'ENETRESET', 'ENETUNREACH',
  'ENFILE', 'ENOBUFS', 'ENODEV', 'ENOENT', 'ENOEXEC', 'ENOMEM', 'ENOSPC', 'ENOSYS', 'ENOTCONN', 'ENOTDIR', 'ENOTEMPTY',
  'ENOTSOCK', 'ENOTSUP', 'ENOTTY', 'ENXIO', 'EOPNOTSUPP', 'EOVERFLOW', 'EPERM', 'EPIPE', 'EPROTO', 'ERANGE', 'EROFS',
  'ESPIPE', 'ESRCH', 'ETIMEDOUT', 'ETXTBSY', 'EXDEV'];
/** Typy błędów biblioteki standardowej i Foundation widziane przez `type(of:)` w Swifcie. */
const SWIFT_STD_ERRORS = ['CancellationError', 'CocoaError', 'DecodingError', 'EncodingError', 'MachError', 'POSIXError', 'URLError'];
/** Znane domeny `NSError` z frameworków Apple (domena spoza listy → other). */
const APPLE_DOMAINS = ['AVFoundationErrorDomain', 'NSCocoaErrorDomain', 'NSMachErrorDomain', 'NSOSStatusErrorDomain', 'NSPOSIXErrorDomain',
  'NSURLErrorDomain', 'NSXMLParserErrorDomain', 'SCStreamErrorDomain', 'SFSpeechErrorDomain', 'WKErrorDomain', 'WebKitErrorDomain',
  'kAFAssistantErrorDomain', 'kCFErrorDomainCFNetwork', 'kCFErrorDomainOSStatus', 'kCFErrorDomainPOSIX', 'kLSRErrorDomain'];
/** Typy wyjątków Mach i sygnały z raportu awarii macOS. */
const CRASH_TYPES = ['EXC_ARITHMETIC', 'EXC_BAD_ACCESS', 'EXC_BAD_INSTRUCTION', 'EXC_BREAKPOINT', 'EXC_CRASH', 'EXC_EMULATION', 'EXC_GUARD',
  'EXC_RESOURCE', 'EXC_SOFTWARE', 'EXC_SYSCALL', 'SIGABRT', 'SIGBUS', 'SIGFPE', 'SIGILL', 'SIGKILL', 'SIGSEGV', 'SIGSYS', 'SIGTERM', 'SIGTRAP'];
const SWIFT_ERROR_PROTOCOLS = new Set(['Error', 'LocalizedError', 'CustomNSError']);

function walkSwift(dir, acc) {
  let entries;
  try { entries = readdirSync(dir).sort(); } catch { return acc; }
  for (const name of entries) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) walkSwift(p, acc);
    else if (name.endsWith('.swift') && !name.endsWith('.generated.swift')) acc.push(p);
  }
  return acc;
}

/** Kod Swift bez komentarzy i bez treści napisów (żeby proza ani tekst nie dodawały nazw). */
function stripSwift(code) {
  let out = '', i = 0;
  const n = code.length;
  while (i < n) {
    const c = code[i], d = code[i + 1];
    if (c === '/' && d === '/') { while (i < n && code[i] !== '\n') i++; continue; }
    if (c === '/' && d === '*') { const e = code.indexOf('*/', i + 2); i = e < 0 ? n : e + 2; out += ' '; continue; }
    if (c === '"') {
      if (code.startsWith('"""', i)) { const e = code.indexOf('"""', i + 3); i = e < 0 ? n : e + 3; out += '""'; continue; }
      let j = i + 1;
      while (j < n && code[j] !== '"' && code[j] !== '\n') { if (code[j] === '\\') j++; j++; }
      i = j + 1; out += '""'; continue;
    }
    out += c; i++;
  }
  return out;
}

/** Nazwy funkcji i typów oraz typy zgodne z `Error` z kodu Swift aplikacji. */
export function scanSwift(dir) {
  const fns = new Set(['init', 'deinit']);
  const errors = new Set();
  const files = walkSwift(dir, []);
  for (const file of files) {
    const code = stripSwift(readFileSync(file, 'utf8'));
    for (const m of code.matchAll(/\bfunc\s+([A-Za-z_]\w*)/g)) fns.add(m[1]);
    for (const m of code.matchAll(/\b(?:class|struct|enum|actor|protocol|extension)\s+([A-Za-z_]\w*)/g)) fns.add(m[1]);
    for (const m of code.matchAll(/\b(?:enum|struct|class|actor|extension)\s+([A-Za-z_]\w*)\s*(?:<[^>{]*>)?\s*:\s*([^{]*)\{/g)) {
      const inherits = m[2].split(/[,\s&]+/).map((x) => x.trim());
      if (inherits.some((x) => SWIFT_ERROR_PROTOCOLS.has(x))) errors.add(m[1]);
    }
  }
  return { files: files.length, fns, errors };
}

/** Linie składane w kodzie szablonem (routeConsole w logger.ts) — nazwa nie jest literałem, klucze są stałe. */
const TEMPLATE_LINES = { 'console.error': ['err', 'tag'], 'console.info': ['err', 'tag'], 'console.log': ['err', 'tag'], 'console.warn': ['err', 'tag'] };
const LINE_NAME = /^[a-z][\w.-]{0,60}$/i;
const SAFE_KEY = /^[A-Za-z][\w.-]{0,40}$/;
const CODE_LITERAL = /^(E[A-Z0-9_]{2,30}|ERR_[A-Z0-9_]{2,60})$/;
const FN_NAME = /^[\w$]{1,80}$/;
const ROUTE_LITERAL = /^\/api\/[a-z0-9][a-z0-9/_-]{0,78}$/;

function walk(dir, acc) {
  let entries;
  try { entries = readdirSync(dir).sort(); } catch { return acc; }
  for (const name of entries) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) {
      if (name === 'node_modules' || name === 'testing' || name === 'testdata') continue;
      walk(p, acc);
    } else if (/\.(ts|tsx|mts)$/.test(name) && !/\.test\.tsx?$/.test(name) && !name.endsWith('.d.ts')) acc.push(p);
  }
  return acc;
}

function literalsOf(node) {
  if (!node) return null;
  if (ts.isParenthesizedExpression(node) || ts.isAsExpression(node)) return literalsOf(node.expression);
  if (ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) return [node.text];
  if (ts.isConditionalExpression(node)) {
    const a = literalsOf(node.whenTrue), b = literalsOf(node.whenFalse);
    return a && b ? [...a, ...b] : null;
  }
  return null;
}

function propName(n) {
  if (!n) return null;
  if (ts.isIdentifier(n) || ts.isStringLiteral(n) || ts.isPrivateIdentifier(n)) return n.text;
  return null;
}

export function generate() {
  const logLines = new Map();
  const fns = new Set();
  const classParents = new Map();
  const codes = new Set();
  const routes = new Set();
  const addLine = (name) => { if (!logLines.has(name)) logLines.set(name, new Map()); return logLines.get(name); };
  const addKey = (line, key, lits) => {
    if (!line.has(key)) line.set(key, new Set());
    for (const l of lits ?? []) line.get(key).add(l);
  };
  for (const [name, keys] of Object.entries(TEMPLATE_LINES)) { const l = addLine(name); for (const k of keys) addKey(l, k, null); }

  const files = sourceRoots.flatMap((d) => walk(d, []));
  for (const file of files) {
    const sf = ts.createSourceFile(file, readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true, file.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
    const walkNode = (node) => {
      if (ts.isCallExpression(node)) {
        const callee = node.expression;
        const isLog = (ts.isIdentifier(callee) && callee.text === 'log')
          || (ts.isPropertyAccessExpression(callee) && callee.name.text === 'log' && !(ts.isIdentifier(callee.expression) && callee.expression.text === 'console'));
        const first = node.arguments[0];
        if (isLog && first && (ts.isStringLiteral(first) || ts.isNoSubstitutionTemplateLiteral(first)) && LINE_NAME.test(first.text)) {
          const line = addLine(first.text);
          const obj = node.arguments[1];
          if (obj && ts.isObjectLiteralExpression(obj)) {
            for (const p of obj.properties) {
              if (ts.isPropertyAssignment(p)) {
                const k = propName(p.name);
                if (k && SAFE_KEY.test(k)) addKey(line, k, literalsOf(p.initializer));
              } else if (ts.isShorthandPropertyAssignment(p)) {
                if (SAFE_KEY.test(p.name.text)) addKey(line, p.name.text, null);
              }
            }
          }
        }
      }
      if ((ts.isFunctionDeclaration(node) || ts.isFunctionExpression(node) || ts.isClassDeclaration(node) || ts.isClassExpression(node)) && node.name) fns.add(node.name.text);
      if ((ts.isMethodDeclaration(node) || ts.isGetAccessorDeclaration(node) || ts.isSetAccessorDeclaration(node) || ts.isPropertyDeclaration(node)) && propName(node.name)) {
        if (!ts.isPropertyDeclaration(node) || (node.initializer && (ts.isArrowFunction(node.initializer) || ts.isFunctionExpression(node.initializer)))) fns.add(propName(node.name));
      }
      if (ts.isVariableDeclaration(node) && ts.isIdentifier(node.name) && node.initializer && (ts.isArrowFunction(node.initializer) || ts.isFunctionExpression(node.initializer))) fns.add(node.name.text);
      if (ts.isPropertyAssignment(node) && propName(node.name) && (ts.isArrowFunction(node.initializer) || ts.isFunctionExpression(node.initializer))) fns.add(propName(node.name));
      if (ts.isClassDeclaration(node) && node.name && node.heritageClauses) {
        for (const h of node.heritageClauses) for (const t of h.types) if (ts.isIdentifier(t.expression)) classParents.set(node.name.text, t.expression.text);
      }
      if ((ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) && CODE_LITERAL.test(node.text)) codes.add(node.text);
      if ((ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) && ROUTE_LITERAL.test(node.text) && !node.text.endsWith('/')) {
        routes.add(node.text.slice(1).replace(/\//g, '.'));
      }
      ts.forEachChild(node, walkNode);
    };
    walkNode(sf);
  }

  const errorClasses = new Set([...BUILTIN_ERRORS, ...ERRNO, ...codes]);
  let grew = true;
  while (grew) {
    grew = false;
    for (const [cls, parent] of classParents) if (!errorClasses.has(cls) && errorClasses.has(parent) && /^\w{1,40}$/.test(cls)) { errorClasses.add(cls); grew = true; }
  }
  const sortObj = (m) => Object.fromEntries([...m.keys()].sort().map((k) => [k, m.get(k) instanceof Map ? sortObj(m.get(k)) : [...m.get(k)].sort()]));
  return {
    sources: files.map((f) => relative(root, f)).sort().length,
    logLines: sortObj(logLines),
    functionNames: [...fns].filter((n) => FN_NAME.test(n)).sort(),
    errorClasses: [...errorClasses].sort(),
    routes: [...routes].sort(),
  };
}

/** Czy `lists.swift.json` na dysku jest tym, co dałby generator (`text` = gotowy wynik; domyślnie liczony teraz). */
export function swiftListsFresh(text = JSON.stringify(generateSwift(), null, 1) + '\n') {
  let cur = '';
  try { cur = readFileSync(swiftOutFile, 'utf8'); } catch {}
  return cur === text;
}

/** Listy z kodu aplikacji Swift (osobny plik; świeżość sprawdza `--swift --check` i `gen-telemetry-swift.mjs --check`). */
export function generateSwift() {
  const swift = scanSwift(swiftRoot);
  return {
    swiftSources: swift.files,
    functionNames: [...swift.fns].filter((n) => FN_NAME.test(n)).sort(),
    errorClasses: [...new Set([...swift.errors, ...SWIFT_STD_ERRORS, ...APPLE_DOMAINS, ...CRASH_TYPES])].filter((n) => /^\w{1,40}$/.test(n)).sort(),
  };
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain && process.argv.includes('--swift')) {
  const text = JSON.stringify(generateSwift(), null, 1) + '\n';
  if (process.argv.includes('--check')) {
    // Samo porównanie: `--check` niczego nie zapisuje.
    if (!swiftListsFresh(text)) { console.error('lists.swift.json is stale: run node scripts/gen-telemetry-lists.mjs --swift'); process.exit(1); }
    console.log('lists.swift.json up to date');
  } else {
    writeFileSync(swiftOutFile, text);
    console.log(`written ${relative(root, swiftOutFile)}`);
  }
} else if (isMain) {
  const text = JSON.stringify(generate(), null, 1) + '\n';
  if (process.argv.includes('--check')) {
    let cur = '';
    try { cur = readFileSync(outFile, 'utf8'); } catch {}
    if (cur !== text) { console.error('lists.generated.json is stale: run node scripts/gen-telemetry-lists.mjs'); process.exit(1); }
    console.log('lists.generated.json up to date');
  } else {
    writeFileSync(outFile, text);
    console.log(`written ${relative(root, outFile)}`);
  }
}
