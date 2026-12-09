/** Maskowanie sekretów przed zapisem do dziennika pracy i przed włożeniem tekstu do wejścia modelu
 *  (wzorce dosłownie z kontraktu R3 §8.4). Moduł powstał od nowa z tej samej listy wzorców co wcześniejsze
 *  maskowanie kroniki.
 *
 *  Zamiana na `[redacted:<rodzaj>]`. Nie maskuje zwykłych hashy commitów (7–12 hex) ani ścieżek: hex i base64 łapie
 *  dopiero od 40 znaków i przy wysokiej entropii. Czysta funkcja, bez stanu. */

export type MaskKind = "anthropic-key" | "openai-key" | "github-token" | "slack-token" | "aws-key" | "google-key" | "jwt"
  | "private-key" | "gitlab-token" | "hf-token" | "npm-token" | "url-credentials" | "assignment" | "phrase" | "bearer" | "secret-key" | "db-password" | "docker-password" | "netrc" | "slack-webhook" | "sendgrid-key" | "digitalocean-token"
  | "discord-webhook" | "telegram-token" | "cli-password" | "curl-password" | "service-token" | "posthog-key"
  | "hex" | "base64";

const R = (kind: MaskKind) => `[redacted:${kind}]`;

/** Entropia Shannona (bity na znak). */
function entropy(s: string): number {
  const counts = new Map<string, number>();
  for (const c of s) counts.set(c, (counts.get(c) ?? 0) + 1);
  let h = 0;
  for (const n of counts.values()) { const p = n / s.length; h -= p * Math.log2(p); }
  return h;
}

interface Rule { kind: MaskKind; re: RegExp; replace?: (m: string, ...g: string[]) => string }

/** Kolejność ma znaczenie: najpierw bloki i formy złożone, potem ogólne ciągi. */
const RULES: Rule[] = [
  { kind: "private-key", re: /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----)?/g },
  { kind: "anthropic-key", re: /\bsk-ant-[A-Za-z0-9_-]{8,}/g },
  { kind: "openai-key", re: /\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}/g },
  { kind: "github-token", re: /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}|\bgithub_pat_[A-Za-z0-9_]{20,}/g },
  { kind: "gitlab-token", re: /\bglpat-[A-Za-z0-9_-]{20}/g },
  { kind: "hf-token", re: /\bhf_[A-Za-z0-9]{30,}/g },
  { kind: "npm-token", re: /\bnpm_[A-Za-z0-9]{36}/g },
  { kind: "slack-token", re: /\bxox[abprs]-[A-Za-z0-9-]{8,}/g },
  { kind: "aws-key", re: /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g },
  { kind: "google-key", re: /\bAIza[0-9A-Za-z_-]{35}/g },
  { kind: "jwt", re: /\beyJ[A-Za-z0-9_-]{4,}\.eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}/g },
  { kind: "slack-webhook", re: /hooks\.slack\.com\/services\/[^\s"'<>]+/g, replace: () => `hooks.slack.com/services/${R("slack-webhook")}` },
  { kind: "sendgrid-key", re: /\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}/g },
  { kind: "digitalocean-token", re: /\bdo[por]_v1_[A-Za-z0-9]{20,}/g },
  // Runda 4: webhook Discorda, token bota Telegrama (`123456:AA…`), sekret webhooka Stripe `whsec_`
  { kind: "discord-webhook", re: /discord(?:app)?\.com\/api\/webhooks\/[^\s"'<>]+/g, replace: () => `discord.com/api/webhooks/${R("discord-webhook")}` },
  { kind: "telegram-token", re: /(?<![A-Za-z0-9_])(?:bot)?\d{6,}:AA[A-Za-z0-9_-]{30,}/g },
  { kind: "secret-key", re: /\bwhsec_[A-Za-z0-9]{24,}/g },
  // Szlif galerii: popularne tokeny usług (Google OAuth, Groq, Shopify, Slack app, Notion, Resend, Linear, Perplexity,
  // Square, Meta, Mailgun, Twilio SID, Fireworks) i token bota Telegrama bez przedrostka `AA`
  // PostHog: klucz osobisty `phx_` (sekret) i token projektu `phc_` (publiczny, ale w dzienniku zbędny)
  { kind: "posthog-key", re: /(?<![A-Za-z0-9_])ph[cx]_[A-Za-z0-9]{20,}/g },
  { kind: "service-token", re: /\bya29\.[A-Za-z0-9_-]{20,}/g },
  { kind: "service-token", re: /(?<![A-Za-z0-9])(?:gsk|shpat|shpss|shpca|shppa|ntn|re|lin_api|fw)_[A-Za-z0-9]{20,}/g },
  { kind: "service-token", re: /\b(?:xapp|pplx)-[A-Za-z0-9-]{20,}/g },
  { kind: "service-token", re: /\bsq0(?:atp|csp)-[A-Za-z0-9_-]{20,}/g },
  { kind: "service-token", re: /\bEAA[A-Za-z0-9]{60,}/g },
  { kind: "service-token", re: /\bkey-[A-Za-z0-9]{32}\b/g },
  { kind: "service-token", re: /\bAC[a-fA-F0-9]{32}\b/g },
  { kind: "telegram-token", re: /(?<![A-Za-z0-9_])\d{8,10}:[A-Za-z0-9_-]{35}(?![A-Za-z0-9_-])/g },
  // Odbiór 2 #2: pusta nazwa użytkownika (`redis://:hasło@host`) też jest poświadczeniem
  { kind: "url-credentials", re: /:\/\/[^\s/:@]*:[^\s/@]+@/g, replace: () => `://${R("url-credentials")}@` },
  // Runda 4: sam token jako nazwa użytkownika (`https://TOKEN@github.com/…`), od 20 znaków — `git@`, `me@` zostają
  { kind: "url-credentials", re: /:\/\/(?!\[redacted:)[A-Za-z0-9_-]{20,}@/g, replace: () => `://${R("url-credentials")}@` },
  { kind: "bearer", re: /\b(Authorization\s*:\s*(?:Basic|Bearer|Token|Digest))\s+\S+/gi, replace: (_m, head) => `${head} ${R("bearer")}` },
  { kind: "bearer", re: /\b(bearer)\s+(?!\[redacted:)[A-Za-z0-9._-]{20,}/gi, replace: (_m, head) => `${head} ${R("bearer")}` },
  // Odbiór 2 #1: klient bazy z hasłem doklejonym do `-p` (`mysql -uroot -pHASŁO prod`)
  { kind: "db-password", re: /((?<![\w-])(?:mysql|mysqldump|mysqladmin|mariadb)\b[^\n]{0,400}?\s-p)(?!\[redacted:)([^\s-]\S{2,})/g, replace: (_m, head) => `${head}${R("db-password")}` },
  // Odbiór 2 #4: `docker login -u me -p HASŁO registry` / `--password HASŁO` (bez `--password-stdin`)
  { kind: "docker-password", re: /(\bdocker\s+login\b[^\n]{0,400}?\s(?:-p|--password)(?:\s+|=))(?!\[redacted:)([^\s-]\S*)/gi, replace: (_m, head) => `${head}${R("docker-password")}` },
  // Runda 4: hasło w wierszu klienta (`sshpass -p HASŁO`, `mongosh -u a -p HASŁO`, `redis-cli -a HASŁO`)
  { kind: "cli-password", re: /((?<![\w-])(?:sshpass\s+-p\s*|(?:mongo|mongosh|mongodump|mongorestore)\b[^\n]{0,400}?\s(?:-p|--password)(?:\s+|=)|redis-cli\b[^\n]{0,400}?\s(?:-a|--pass)(?:\s+|=)))(?!\[redacted:)([^\s-]\S{2,})/g, replace: (_m, head) => `${head}${R("cli-password")}` },
  // Runda 4: `curl -u user:HASŁO` / `--user=user:HASŁO`
  { kind: "curl-password", re: /(\bcurl\b[^\n]{0,400}?\s(?:-u|--user)(?:\s+|=)["']?[^\s:"']+:)(?!\[redacted:)([^\s"']{3,})/g, replace: (_m, head) => `${head}${R("curl-password")}` },
  // Odbiór 2 #5: wpis ~/.netrc (`machine host login me password HASŁO`, także w kolejnych wierszach)
  { kind: "netrc", re: /(^[ \t]*(?:machine[ \t]+\S+|default)\b[^\n]*(?:\n(?![ \t]*(?:machine|default)\b)[^\n]*){0,3}?\bpassword[ \t]+)(?!\[redacted:)(\S+)/gim, replace: (_m, head) => `${head}${R("netrc")}` },
  // Odbiór 2 #3: zmienna środowiskowa z przyrostkiem `_KEY` (`OPENAI_KEY=`, `STRIPE_KEY=`), tylko WIELKIE litery
  { kind: "assignment", re: /(?<![A-Za-z0-9_])([A-Z][A-Z0-9_]{0,64}_KEY)(["']?\s*[:=]\s*["']?)(?!\[redacted:)(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})/g,
    replace: (_m, key, sep) => `${key}${sep}${R("assignment")}` },
  // klucze z przedrostkiem `sk_`/`rk_` (ElevenLabs `sk_` + 48 hex, Stripe `sk_live_…`): granica słowa po `_` nie działa
  { kind: "secret-key", re: /(?<![A-Za-z0-9])(?:sk|rk|pk)_(?:live_|test_)?[A-Za-z0-9]{20,}/g },
  // (telefon krok 1: nazwy ≤ 64 znaki — czas liniowy; `max_tokens=`, `= getToken()`, `= await …` to nie sekret)
  // przypisanie: nazwa z przedrostkiem lub przyrostkiem (`DB_PASSWORD=`, `ELEVENLABS_API_KEY=`, `"apiKey": "…"`, `api key: …`)
  { kind: "assignment", re: /(?<![A-Za-z0-9])([A-Za-z0-9_.-]{0,64}?(?:password|passwd|passphrase|pass|pwd|secret|token|api[ _-]?key|access[_-]?key|private[_-]?key|account[_-]?key|credentials?|auth(?!or)|cookie|session(?:id)?|hasło|haslo|klucz)[A-Za-z0-9_-]{0,64})(?<!type)(?<!name)(?<!tokens)(?<!bypass)(["']?\s*[:=]\s*["']?|\t+)(?![^\s"',;}]*\[redacted:)(?!(?:await|new)\s)(?![A-Za-z_$][\w$.]*\()(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})/gi,
    replace: (_m, key, sep) => `${key}${sep}${R("assignment")}` },
  // zdanie: „my password is …”, „hasło to …”, „the api key is …”, „klucz API to …”
  { kind: "phrase", re: /(?<![\p{L}\p{N}_])((?:password|passphrase|hasło|haslo|api[ -]?key|klucz(?: api| do [\p{L}\p{N}_.-]+)?)\s+(?:is|was|to|jest|=)\s+)(?!\[redacted:)(?![A-Za-z_$][\w$.]*\()([^\s"',;]{3,})/giu,
    replace: (_m, head) => `${head}${R("phrase")}` },
  // `pass Qw3rty!9` / `pwd: …` jako osobne słowo przed wartością z cyfrą lub znakiem
  { kind: "phrase", re: /(?<![\p{L}\p{N}_-])((?:pass|pwd|passwd)\s+)(?!\[redacted:)(?=\S*[0-9!@#$%^&*])([^\s"',;]{6,})/giu,
    replace: (_m, head) => `${head}${R("phrase")}` },
  { kind: "hex", re: /(?<![0-9a-fA-F])[0-9a-fA-F]{40,}(?![0-9a-fA-F])/g, replace: (m) => (entropy(m.toLowerCase()) >= 3 ? R("hex") : m) },
  { kind: "base64", re: /[A-Za-z0-9+/_-]{40,}={0,2}/g,
    // Ścieżki i słowa z myślnikami mają niską entropię albo brak cyfr/wielkich liter — zostają.
    replace: (m) => (m.includes("/") && !/[+=]/.test(m) ? m : entropy(m) >= 4.2 && /[0-9]/.test(m) && /[A-Z]/.test(m) && /[a-z]/.test(m) ? R("base64") : m) },
  // Telefon krok 1 (z listy strony telefonu, której tu brakowało): klucz Tailscale, nagłówek Cookie, hasło po fladze
  // `--password X` (spacja; `--password-stdin` zostaje), `Basic`/`Token` + ciąg bez nagłówka Authorization.
  { kind: "secret-key", re: /\btskey-[a-z]{2,12}-[A-Za-z0-9-]{10,}/g },
  { kind: "assignment", re: /\b((?:Set-)?Cookie:[ \t]*)([^\r\n]{1,4096})/gi,
    replace: (_m, head, rest) => head + (rest.includes("=") ? rest.replace(/=([^;\s]{1,4096})/g, (m2: string, v: string) => (v.startsWith("[redacted:") ? m2 : `=${R("assignment")}`)) : rest.startsWith("[redacted:") ? rest : R("assignment")) },
  { kind: "cli-password", re: /((?<![\w-])--(?:password|passwd|pass|token|secret|api-key|auth-token|access-token)[ \t]+)(?!\[redacted:)(?!-)(\S{3,512})/g, replace: (_m, head) => `${head}${R("cli-password")}` },
  // PEM z samym nagłówkiem (bez END): treść klucza w kolejnych wierszach też znika, także bez reguł słabych.
  { kind: "private-key", re: /(\[redacted:private-key\])[^\S\n]*\n[A-Za-z0-9+/=\s]{16,}/g, replace: (_m, head) => `${head}\n${R("private-key")}` },
  { kind: "bearer", re: /\b(Basic|Token)[ \t]+(?!\[redacted:)[A-Za-z0-9+/=._-]{20,}/g, replace: (_m, head) => `${head} ${R("bearer")}` },
];

/** Odbiór 2 #7: wiersz złamany ukośnikiem wstecznym (`DATABASE_PASSWORD=\` + wartość w następnym wierszu) skleja się
 *  przed regułami, inaczej przypisanie widzi pustą wartość. */
function joinContinued(s: string): string { return s.replace(/\\\r?\n[ \t]*/g, ""); }

/** Reguły „słabe” (sama heurystyka entropii): maskują, ale nie są pewnym sekretem (pełny hash commita, base64). */
const WEAK: ReadonlySet<MaskKind> = new Set<MaskKind>(["hex", "base64"]);

/** Rodzaje SILNYCH sekretów w tekście (bez `hex` i `base64`), w kolejności reguł, bez powtórzeń. Jak
 *  `GlaukaLookPolicy.secrets(in:)` w aplikacji: te trafienia blokują obraz zrzutu; słabe tylko maskują tekst. */
export function strongSecretKinds(text: unknown): MaskKind[] {
  if (typeof text !== "string" || !text) return [];
  const out: MaskKind[] = [];
  let cur = joinContinued(text);
  for (const rule of RULES) {
    if (WEAK.has(rule.kind)) continue;
    const next = cur.replace(rule.re, (m: string, ...g: unknown[]) => (rule.replace ? rule.replace(m, ...(g.filter((x) => typeof x === "string") as string[])) : R(rule.kind)));
    if (next !== cur && !out.includes(rule.kind)) out.push(rule.kind);
    cur = next;
  }
  return out;
}

/** Tekst po maskowaniu. Brak napisu = "". */
export function maskText(text: unknown): string {
  if (typeof text !== "string" || !text) return "";
  const joined = joinContinued(text);
  let out = joined;
  for (const rule of RULES) {
    out = out.replace(rule.re, (m: string, ...g: unknown[]) => (rule.replace ? rule.replace(m, ...(g.filter((x) => typeof x === "string") as string[])) : R(rule.kind)));
  }
  return out === joined ? text : out;
}

/** Telefon krok 1 (strona na telefon, `remote/secret-mask.ts`): te same reguły z licznikiem trafień. `weak:false` pomija
 *  reguły słabe (polecenie do zatwierdzenia: pełny skrót commita ma być widoczny). Bez trafień zwraca tekst wejściowy. */
export function maskWithRules(text: string, opts: { weak?: boolean } = {}): { text: string; strong: number; weak: number } {
  if (!text) return { text, strong: 0, weak: 0 };
  const joined = joinContinued(text);
  let out = joined, strong = 0, weak = 0;
  for (const rule of RULES) {
    const isWeak = WEAK.has(rule.kind);
    if (isWeak && opts.weak === false) continue;
    out = out.replace(rule.re, (m: string, ...g: unknown[]) => {
      const r = rule.replace ? rule.replace(m, ...(g.filter((x) => typeof x === "string") as string[])) : R(rule.kind);
      if (r !== m) { if (isWeak) weak++; else strong++; }
      return r;
    });
  }
  return { text: strong + weak === 0 ? text : out, strong, weak };
}
