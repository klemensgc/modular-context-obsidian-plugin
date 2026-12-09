/** Powłoka POSIX dla poleceń hooków: cytowanie (port `shlex.quote` z Pythona, którym instalator
 *  `hooks/install-dock-hooks.py` buduje polecenie shima) i podział polecenia (odczyt w doctorze
 *  i przy rozpoznawaniu launchera). Czyste funkcje, bez I/O. */

/** Znaki, które `shlex.quote` zostawia bez cudzysłowów: `\w` w trybie ASCII (litery, cyfry, `_`)
 *  oraz `@%+=:,./-` (CPython `shlex._find_unsafe = re.compile(r'[^\w@%+=:,./-]', re.ASCII)`). */
const SAFE_RE = /^[A-Za-z0-9_@%+=:,./-]+$/;

/** `shlex.quote`: pusty napis → `''`; same znaki bezpieczne → bez zmian; inaczej całość
 *  w apostrofach, a każdy `'` → `'"'"'`. Znaki spoza ASCII zawsze wymuszają cudzysłów. */
export function shellQuote(s: string): string {
  if (s === "") return "''";
  if (SAFE_RE.test(s)) return s;
  return `'${s.replace(/'/g, `'"'"'`)}'`;
}

/** Podział polecenia jak POSIX sh (apostrofy, cudzysłowy, backslash) — tylko do odczytu polecenia shima,
 *  które instalator buduje przez shlex.quote. null = niedomknięty cudzysłów. */
export function shellSplit(s: string): string[] | null {
  const out: string[] = [];
  let cur = "";
  let inTok = false;
  let i = 0;
  while (i < s.length) {
    const c = s[i];
    if (c === "'") {
      const j = s.indexOf("'", i + 1);
      if (j < 0) return null;
      cur += s.slice(i + 1, j); inTok = true; i = j + 1; continue;
    }
    if (c === '"') {
      i++; inTok = true;
      while (i < s.length && s[i] !== '"') {
        if (s[i] === "\\" && i + 1 < s.length && '"\\$`'.includes(s[i + 1])) { cur += s[i + 1]; i += 2; } else { cur += s[i]; i++; }
      }
      if (i >= s.length) return null;
      i++; continue;
    }
    if (c === "\\") {
      if (i + 1 >= s.length) return null;
      cur += s[i + 1]; inTok = true; i += 2; continue;
    }
    if (/\s/.test(c)) { if (inTok) { out.push(cur); cur = ""; inTok = false; } i++; continue; }
    cur += c; inTok = true; i++;
  }
  if (inTok) out.push(cur);
  return out;
}
