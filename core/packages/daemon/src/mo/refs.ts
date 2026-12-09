/** Odwołania do sekretów (kontrakt.md §4): NAME, mo://NAME, mo://NAME/field, @label, op://…
 *  oraz plik szablonu środowiska (`KEY=mo://…`) i zmienne środowiska, których wartość jest odwołaniem.
 *  Tu nie ma żadnych wartości — tylko nazwy i odwołania. */
import { readFileSync } from "node:fs";

const NAME = /^[A-Za-z0-9][A-Za-z0-9_.\-]{0,127}$/;
const FIELD = /^[A-Za-z0-9_\-]{1,64}$/;

export class RefError extends Error {}

export interface Ref {
  /** Napis wysyłany usłudze (kanoniczny). */
  ref: string;
  kind: "name" | "label" | "op";
  name: string | null;
  field: string | null;
}

export function isRefValue(v: string): boolean {
  return v.startsWith("mo://") || v.startsWith("op://");
}

export function parseRef(raw: string): Ref {
  const s = raw.trim();
  if (s.startsWith("op://")) {
    const rest = s.slice(5);
    // Zwykła spacja w środku nazwy sejfu/pozycji jest dozwolona (tak nazywa 1Password: „op://Private/Anthropic API/…”);
    // inne białe znaki, sterujące, DEL, puste człony i odwołania dłuższe niż 512 bajtów — nie. Odwołanie nigdy nie
    // trafia do powłoki ani systemu plików: usługa porównuje je dokładnym napisem ze spisem (mirror.ts resolveOne).
    if (Buffer.byteLength(s) > 512 || rest.split("/").length < 2 || rest.split("/").some((p) => !p || p !== p.trim())
      || /[\t\n\r\v\f\x00-\x1f\x7f\u0085\u00a0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u206f\u3000\ufeff]/.test(rest)) {
      throw new RefError(`${s.length > 80 ? `${s.slice(0, 80)}…` : s} is not a valid op:// reference`);
    }
    return { ref: s, kind: "op", name: null, field: null };
  }
  if (s.startsWith("@")) {
    const label = s.slice(1);
    if (!NAME.test(label)) throw new RefError(`${s} is not a valid label`);
    return { ref: s, kind: "label", name: null, field: null };
  }
  const body = s.startsWith("mo://") ? s.slice(5) : s;
  const parts = body.split("/");
  if (parts.length > 2 || !NAME.test(parts[0])) throw new RefError(`${s} is not a valid secret name`);
  if (parts.length === 2 && !FIELD.test(parts[1])) throw new RefError(`${s} has an invalid field`);
  const name = parts[0];
  const field = parts.length === 2 ? parts[1] : null;
  return { ref: field ? `mo://${name}/${field}` : `mo://${name}`, kind: "name", name, field };
}

/** Nazwa zmiennej środowiska dla pozycji zwróconej przez usługę: `value`/`text` → NAME, inne pole → NAME_FIELD. */
export function envNameFor(name: string, field: string): string {
  const base = name.toUpperCase().replace(/[^A-Z0-9_]/g, "_").replace(/^([0-9])/, "_$1");
  if (field === "value" || field === "text") return base;
  return `${base}_${field.toUpperCase().replace(/[^A-Z0-9_]/g, "_")}`;
}

export interface EnvTemplate {
  /** Zmienne z odwołaniem: nazwa → odwołanie. */
  refs: Array<{ name: string; ref: string }>;
  /** Zwykłe wpisy przechodzą bez zmian. */
  plain: Record<string, string>;
}

function unquote(v: string): string {
  const t = v.trim();
  if (t.length >= 2 && ((t[0] === '"' && t.endsWith('"')) || (t[0] === "'" && t.endsWith("'")))) return t.slice(1, -1);
  const hash = t.indexOf(" #");
  return hash >= 0 ? t.slice(0, hash).trimEnd() : t;
}

/** Plik szablonu: `KEY=VALUE`, `export KEY=VALUE`, komentarze `#`, puste wiersze. */
export function parseEnvTemplate(text: string): EnvTemplate {
  const out: EnvTemplate = { refs: [], plain: {} };
  for (const [i, line] of text.split(/\r?\n/).entries()) {
    const t = line.trim();
    if (!t || t.startsWith("#")) continue;
    const m = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$/.exec(t);
    if (!m) throw new RefError(`line ${i + 1} is not KEY=VALUE`);
    const value = unquote(m[2]);
    if (isRefValue(value)) out.refs.push({ name: m[1], ref: parseRef(value).ref });
    else out.plain[m[1]] = value;
  }
  return out;
}

export function readEnvTemplate(file: string): EnvTemplate {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch { throw new RefError(`cannot read env file ${file}`); }
  return parseEnvTemplate(text);
}

/** Zmienne już obecne w środowisku, których wartość to odwołanie (jak `op run`). */
export function refsInEnv(env: NodeJS.ProcessEnv): Array<{ name: string; ref: string }> {
  const out: Array<{ name: string; ref: string }> = [];
  for (const [name, value] of Object.entries(env)) {
    if (typeof value === "string" && isRefValue(value.trim())) out.push({ name, ref: parseRef(value).ref });
  }
  return out;
}
