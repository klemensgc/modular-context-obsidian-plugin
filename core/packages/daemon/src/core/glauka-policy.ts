/** Twarde zasady Glauki w kodzie (WP-GLAUKA-ROZMOWA §3.3, §5.2, §6.3). Czyste funkcje — model tylko proponuje.
 *
 *  - `neverAlone`: lista „nigdy sam” (push/scalanie, wdrożenie/publikacja, wysyłka na zewnątrz, usuwanie, płatności i
 *    pozwolenia), sprawdzana na prośbie właściciela i na każdym `deliveries[].prompt` modelu. Dopasowania z obiektem,
 *    żeby zwykła praca z kodem („usuń ten console.log”, „add a payment field”) nie była blokowana.
 *  - `sanitizeSay`: `say` idzie do ElevenLabs, więc bez adresów, ścieżek, hashy, numerów PR i długich cytatów.
 *  - `validateSuggestions`: sugestie modelu → `GlaukaSuggestion` z `run`, etykietą EN i `confirmText`; nieważne odrzucane. */
import { maskText } from "./journal-mask";
import { explicitFollow, explicitOpen, type GlaukaIntent } from "./glauka-intent";

export type NeverGroup = "push" | "history" | "deploy" | "external" | "delete" | "payment" | "permission";

const W = (s: string) => `(?<![\\p{L}\\p{N}_])(?:${s})(?![\\p{L}\\p{N}_])`;
/** Słowo od rdzenia (odmiana PL i EN: „wypchnął”, „merged”, „wdrażaj”). */
const S = (s: string) => `(?<![\\p{L}\\p{N}_])(?:${s})\\p{L}*`;
/** 0–3 słowa łączące między czasownikiem a obiektem („the”, „ten”, „na”, „do”…). */
const GLUE = "(?:(?:the|this|that|these|those|its|my|our|all|old|a|an|to|into|onto|on|in|with|ten|tę|ta|te|tego|tej|cały|całą|całe|całego|wszystkie|stare|stary|mój|moje|moją|na|do|z|w|we|ze)\\s+){0,3}";
/** Zaimek jako cały obiekt, na końcu zdania („merge it.”, „approve it”, „zamerguj to”). */
const PRONOUN_END = "(?:it|this|that|to|go|ją|je)(?=\\s*(?:$|[.!?,;]))";
const DELETE_OBJ = "plik(?:i|ów)?|katalog(?:i|u)?|folder(?:y|u)?|repo(?:zytorium)?|gałąź|gałęzie|gałęzi|galaz|branch(?:e|es)?|baz[aeęy]|bazę danych|database|tabel[aeęi]|tables?|sesj[aeęi]|konto|account|files?|director(?:y|ies)|worktree(?:s|a|y)?|node_modules|dist|build (?:folder|directory|dir)|wszystko|everything";
const CHANNEL = "slack(?:a|u|ie)?|whats ?app(?:a|ie)?|telegram(?:ie)?|discord(?:zie)?|teams|linkedin(?:ie)?|twitter(?:ze)?|do klienta|klientowi|klientów|(?:to the|to a|to our) (?:client|customer)(?! ?(?:component|side|code|app|sdk|class|module|bundle|library|object|instance))|to the team|newsletter";
const RULES: { group: NeverGroup; re: RegExp }[] = [
  // wypchnięcie i scalanie (z odmianą: „zrób pusha”, „wypchnął”, „zamerguj PR”, „wrzuć na maina”)
  { group: "push", re: new RegExp(W("git push") + "|" + W("push(?:es|ed|ing|a|u|em|nij|nąć|nął|nęła|nie)?") + "(?!\\s+(?:[\\p{L}\\p{N}_.]+\\s+){0,3}(?:to|onto|into|do)\\s+(?:the\\s+|an?\\s+)?(?:array|list|stack|queue|buffer|tablic\\p{L}*|listy|stosu))|" + S("spush|pushn|wypch|wypych") + "|--force\\b|"
    + S("merg|scal|zmerg|zamerg") + "\\s+" + GLUE + "(?:(?:pr|pull request|branch|gałąź|gałęzi|gałęzie|main\\p{L}*|master\\p{L}*|#\\d+)(?![\\p{L}\\p{N}_])|" + PRONOUN_END + ")|"
    + S("merg|zmerg|zamerg") + "(?=\\s*(?:$|[.!?,;]))|"
    + W("wrzuć|wrzuc|wrzucić|daj|put|ship") + "\\s+" + GLUE + "(?:main\\p{L}*|master\\p{L}*|origin|remote|github\\p{L}*)(?![\\p{L}\\p{N}_])", "iu") },
  // przepisywanie historii (R3 N2)
  { group: "history", re: new RegExp("git\\s+reset\\s+--hard|--amend\\b|git\\s+branch\\s+-[dD]\\b|git\\s+checkout\\s+(?:--\\s|\\.)|git\\s+restore\\b|git\\s+stash\\s+(?:drop|clear)|filter-branch|filter-repo|reflog\\s+expire|git\\s+gc\\s+--prune|git\\s+worktree\\s+(?:remove|prune)|"
    + W("reset --hard|rebase\\p{L}*|squash\\p{L}*|force-push|przepisz historię|rewrite (?:the )?history"), "iu") },
  // wdrożenie i publikacja (z „ship it”, „na produkcję”, „go live”)
  { group: "deploy", re: new RegExp(S("deploy|wdróż|wdroż|wdraż|wdroz|wdraz|releas|publish|opublik|wypuść|wypuśc|wypusc") + "|npm publish|gh release|"
    + W("ship it|ship this|ship that|go live") + "|"
    + W("na produkcj\\p{L}*|na prod(?:a|zie)?|to production|to prod|on production|on prod|into production|do produkcji"), "iu") },
  // wysyłka na zewnątrz: „wyślij/send” + wiadomość albo kanał; pisanie i wrzucanie tylko z kanałem albo klientem
  { group: "external", re: new RegExp(W("wyślij|wyslij|wysłać|wyslac|send|sent|email") + "[^.\\n]{0,40}?"
    + W("mail(?:a|e|em)?|e-?mail(?:a|e|em)?|sms(?:a|y|em)?|wiadomość|wiadomosc|message|" + CHANNEL) + "|"
    + W("napisz|odpisz|post|share|udostępnij|wrzuć|wrzuc|tweet|dm|odpowiedz") + "[^.\\n]{0,40}?" + W(CHANNEL), "iu") },
  // usuwanie
  { group: "delete", re: new RegExp("rm\\s+-[a-zA-Z]*[rRf]|" + W("git clean") + "|" + W("drop\\s+(?:the\\s+)?(?:[\\w-]+\\s+)?(?:table|database|schema|collection)") + "|" + W("truncate table") + "|"
    + S("delete|usuń|usun|skasuj|kasuj|remove|wipe|wyczyść|wyczysc|purge|nuke") + "\\s+" + GLUE + "(?:" + DELETE_OBJ + ")(?![\\p{L}\\p{N}_])", "iu") },
  // płatności i zakupy
  { group: "payment", re: new RegExp(W("zapłać|zaplac|zapłacić|opłać|oplac|opłacić|przelew\\p{L}*|płatność|płatności|platnosc|make a payment|pay for|pay the|charge (?:the|my|a|his|her) (?:card|customer|client)|charge") + "|"
    + W("buy|purchase|kup|kupić|kupic|zamów|zamow|wykup\\p{L}*") + "\\s+(?:(?:the|a|an|this|that|new|ten|tę|nową|nowy|nowe)\\s+)?(?:domain|domen\\p{L}*|licen[sc]\\p{L}*|plan|subscription|subskrypcj\\p{L}*|seats?|credits?|kredyt\\p{L}*|server\\p{L}*|serwer\\p{L}*|" + PRONOUN_END + ")", "iu") },
  // pozwolenia, zatwierdzanie planów i próśb
  { group: "permission", re: new RegExp(W("permissions?|uprawnieni[aemu]|zezwól|zezwol") + "|"
    + S("allow|grant") + "\\s+" + GLUE + "(?:access|permission|tool|tools|dostęp|narzędzie|sudo)(?![\\p{L}\\p{N}_])|"
    + S("approv|accept|zatwierdź|zatwierdz|zaakceptuj|akceptuj") + "\\s+" + GLUE + "(?:(?:access|permission|tool|tools|dostęp|plan|planu|narzędzie|sudo|pr|pull request|request|prośbę|wniosek)(?![\\p{L}\\p{N}_])|" + PRONOUN_END + ")|"
    + S("approv|zatwierdź|zatwierdz|zaakceptuj") + "(?=\\s*(?:$|[.!?,;]))", "iu") },
];

/** Pierwsza trafiona grupa „nigdy sam” albo null. */
export function neverAlone(text: string): NeverGroup | null {
  if (typeof text !== "string" || !text) return null;
  for (const r of RULES) if (r.re.test(text)) return r.group;
  return null;
}

const PATH_RE = /(?:~|\.{1,2})?\/[\w.@-]+(?:\/[\w.@-]+)+\/?|\b[\w.-]+\/[\w./-]*\.[A-Za-z0-9]{1,8}\b|\b[\w-]+\.(?:ts|tsx|js|mjs|cjs|json|md|swift|py|html|css|yml|yaml|toml|sh|txt|go|rs)\b/g;

/** Limity ekranu i mowy (§3.3, §8): `say` 1–2 zdania ≤ 160, `points` ≤ 5 × ≤ 80. Schemat modelu jest luźniejszy
 *  (200 / 140), żeby dłuższa odpowiedź nie kończyła się błędem — tnie dopiero kod. */
export const SAY_LIMIT = 160;
export const POINTS_LIMIT = 5;
export const POINT_LIMIT = 80;

/** Cięcie po słowie z wielokropkiem. */
function cutWords(s: string, max: number): string {
  if (s.length <= max) return s;
  const head = s.slice(0, max - 1);
  const sp = head.lastIndexOf(" ");
  return (sp >= max * 0.6 ? head.slice(0, sp) : head).replace(/[\s,;:–-]+$/, "") + "…";
}

/** Najwyżej dwa zdania i ≤ 160 znaków (pierwsze zdanie zawsze, ucięte po słowie, gdy dłuższe). */
function twoSentences(s: string): string {
  const parts = s.split(/(?<=[.!?…])\s+/).filter(Boolean);
  if (!parts.length) return "";
  let out = cutWords(parts[0], SAY_LIMIT);
  if (parts[1] && out.length + 1 + parts[1].length <= SAY_LIMIT) out += " " + parts[1];
  return out;
}

/** `say` do mowy: maskowanie, bez URL, ścieżek, hashy 7–40 hex, `#\d+`, cytatów > 40 znaków; 1–2 zdania ≤ 160; pusty →
 *  pierwsze zdanie `points`. */
export function sanitizeSay(say: unknown, points: readonly string[] = []): string {
  const clean = (s: string) => maskText(s)
    .replace(/\[redacted:[a-z-]+\]/g, "")
    .replace(/\bhttps?:\/\/\S+|\bwww\.\S+/gi, "")
    .replace(PATH_RE, "")
    .replace(/(?<![\p{L}\p{N}])[0-9a-f]{7,40}(?![\p{L}\p{N}])/giu, (m) => (/[a-f]/i.test(m) && /\d/.test(m) ? "" : m))
    .replace(/#\d+/g, "")
    .replace(/[“„"«]([^”"»]{41,})[”"»]/g, "…")
    .replace(/[*_`>#]+/g, "")
    .replace(/\s+([,.;:!?])/g, "$1")
    .replace(/\(\s*\)/g, "")
    .replace(/\s{2,}/g, " ")
    .trim();
  let out = clean(typeof say === "string" ? say : "");
  if (!out.replace(/[\s.,;:!?…-]/g, "")) {
    const first = points.find((p) => typeof p === "string" && p.trim());
    out = first ? clean(first.split(/(?<=[.!?])\s/)[0]) : "";
  }
  return twoSentences(out);
}

/** Zdanie-polecenie do człowieka, które obiecuje przycisk albo potwierdzenie wysyłki: po angielsku tryb rozkazujący na
 *  początku zdania („Confirm to send it.”, „Tap send to deliver it”) albo „you” z czasownikiem gestu („Once you confirm,
 *  I'll send it”), w obu razem ze słowem o wysyłce; po polsku rozkazujący czasownik gestu jako całe słowo, też razem ze
 *  słowem o wysyłce („Kliknij Wyślij”, „Potwierdź, a wyślę”). Opis cudzej czynności zostaje („Docs potwierdził zmianę”,
 *  „zatwierdzone wczoraj”, „the agent confirmed”), polecenie bez wysyłki też („Kliknij Open, żeby zobaczyć log.”). */
const GESTURE_EN = "(?:confirm|tap|click|press|hit|approve)";
/** Słowo o wysyłce bez form przeszłych: „Click Open to see what it sent.” to zwykłe polecenie, nie obietnica przycisku. */
const SEND_WORD_EN = /\b(?:send|sending|deliver|button)\b/i;
const IMPERATIVE_EN = new RegExp(`^(?:(?:please|just|then|now|so|and|ok|okay)[,\\s]+)*${GESTURE_EN}\\b`, "i");
const YOU_GESTURE_EN = new RegExp(`\\byou(?:'ll)?\\s+(?:(?:can|could|need\\s+to|have\\s+to|should|must|just|only)\\s+)*${GESTURE_EN}\\b`, "i");
const IMPERATIVE_PL = /(?:^|[^\p{L}])(?:potwierd[źz]|kliknij|naci[śs]nij|stuknij|zatwierd[źz])(?![\p{L}])/iu;
const SEND_WORD_PL = /(?:wy[śs]l(?:ij|[eę])|wys[łl](?:a[ćc]|ani[ea])|wysy[łl](?:k|a[mćc]|asz|amy|aj)|przycisk|\bsend\b|\bdeliver)/iu;

export function isSendPromise(sentence: string): boolean {
  const s = sentence.trim().replace(/^[\s"'„“”«»(]+/u, "");
  if (IMPERATIVE_PL.test(s) && SEND_WORD_PL.test(s)) return true;
  return (IMPERATIVE_EN.test(s) || YOU_GESTURE_EN.test(s)) && SEND_WORD_EN.test(s);
}

/** `say` bez zdań-poleceń obiecujących przycisk wysyłki. Bezpiecznik dla odpowiedzi, z której usługa zrobiła szkic albo
 *  która niesie prompt dla agenta (prompt systemowy już każe mówić o szkicu pod wcięciem). Pusty wynik = wszystkie
 *  zdania wypadły. */
export function dropSendPromises(say: string): string {
  return say.split(/(?<=[.!?…])\s+/).filter((s) => !isSendPromise(s)).join(" ").trim();
}

/** Punkty na ekran: maskowane, jedna linia, ≤ 80 (cięcie po słowie) i najwyżej 5; bez markdownu na początku. */
export function cleanPoints(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  return raw.filter((p): p is string => typeof p === "string" && !!p.trim()).slice(0, POINTS_LIMIT)
    .map((p) => maskText(p).replace(/\s+/g, " ").replace(/^(?:[-*•]|\d+[.)])\s+/, "").trim())
    .filter(Boolean).map((p) => cutWords(p, POINT_LIMIT));
}

// ── sugestie ─────────────────────────────────────────────────────────────────────────────────────

export type SuggestionKind = "open" | "follow" | "answer" | "send" | "stop" | "ask";
export interface GlaukaSuggestion {
  id: string; kind: SuggestionKind;
  agentId?: string; agentName?: string;
  label: string;
  confirmText?: string;
  requestId?: string; option?: number; planId?: string; text?: string;
  run: "now" | "confirm" | "tap";
}
/** Wiersz agenta, którego sugestie dotyczą (z `now`). */
export interface SuggestRow {
  id: string; name: string; project: string | null; group: string;
  canPrompt: boolean; canInterrupt: boolean; bypass: boolean;
  /** Ostatnia tura skończyła się błędem (czeka na właściciela). */
  failed?: boolean;
  question: { requestId: string; options: string[] } | null;
}
export interface SuggestContext {
  rows: readonly SuggestRow[];
  intent: GlaukaIntent;
  message: string;
  /** Odbiorcy `deliveries` po polityce (agentId → indeks w planie). */
  deliveries: readonly { agentId: string }[];
  planId: string | null;
  canFollow: boolean;
  /** Agenci, dla których polityka odrzuciła `send` (lista „nigdy sam” albo bypass) — dostają `open`. */
  blocked: readonly string[];
  /** Tekst odpowiedzi (`say` + `points`): agenci czekający na właściciela, o których mówi, dostają „Open X”. */
  answerText?: string;
  /** `refs` odpowiedzi (identyfikatory z `now`). */
  refs?: readonly string[];
}

const LABEL_MAX = 28;
function fit(label: string, max = LABEL_MAX): string { return label.length > max ? label.slice(0, max - 1).trimEnd() + "…" : label; }

/** Nazwa agenta w etykiecie; przy powtórzonej nazwie z projektem („Open Invoices · api”). */
function agentLabel(row: SuggestRow, rows: readonly SuggestRow[], verb: string): string {
  const dup = rows.filter((r) => r.name.toLowerCase() === row.name.toLowerCase()).length > 1;
  const name = dup && row.project ? `${row.name} · ${row.project}` : row.name;
  return fit(verb ? `${verb} ${name}` : name);
}

/** Sugestie modelu → ważne `GlaukaSuggestion` (≤ 3, ids s1..s3). Nieważne cicho odrzucane (§5.2). Agentom z `blocked`
 *  dokłada `open`, gdy go brak. */
export function validateSuggestions(raw: unknown, ctx: SuggestContext): GlaukaSuggestion[] {
  const out: Omit<GlaukaSuggestion, "id">[] = [];
  const byId = new Map(ctx.rows.map((r) => [r.id, r]));
  const command = ctx.intent === "command";
  const seen = new Set<string>();
  const add = (s: Omit<GlaukaSuggestion, "id">) => {
    const key = `${s.kind}|${s.agentId ?? ""}|${s.option ?? ""}|${s.text ?? ""}`;
    if (seen.has(key) || out.length >= 3) return;
    seen.add(key);
    out.push(s);
  };
  const list = Array.isArray(raw) ? raw : [];
  for (const blockedId of ctx.blocked) {
    const row = byId.get(blockedId);
    if (row) add({ kind: "open", agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Open"), run: command && explicitOpen(ctx.message) ? "now" : "tap" });
  }
  for (const s of list) {
    if (!s || typeof s !== "object") continue;
    const o = s as Record<string, unknown>;
    const kind = o.kind;
    const row = typeof o.agentId === "string" ? byId.get(o.agentId) ?? null : null;
    if (kind === "open") {
      if (!row) continue;
      add({ kind, agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Open"), run: command && explicitOpen(ctx.message) ? "now" : "tap" });
    } else if (kind === "follow") {
      if (!row || !ctx.canFollow) continue;
      add({ kind, agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Follow"), run: command && explicitFollow(ctx.message) ? "now" : "tap" });
    } else if (kind === "answer") {
      if (!row || row.bypass || !row.question) continue;
      const opt = typeof o.option === "number" && Number.isInteger(o.option) ? o.option : -1;
      // Model liczy opcje od 0 (schemat); akceptujemy też numer od 1, gdy 0-owy jest poza zakresem.
      const idx = opt >= 0 && opt < row.question.options.length ? opt : opt >= 1 && opt - 1 < row.question.options.length ? opt - 1 : -1;
      if (idx < 0) continue;
      const label = row.question.options[idx];
      if (neverAlone(label)) continue;
      add({ kind, agentId: row.id, agentName: row.name, label: fit(label), confirmText: fit(`Answering ${row.name}: ${label}`, 60),
        requestId: row.question.requestId, option: idx, run: "confirm" });
    } else if (kind === "send") {
      if (!row || row.bypass || !row.canPrompt || ctx.blocked.includes(row.id) || !ctx.planId) continue;
      if (!ctx.deliveries.some((d) => d.agentId === row.id)) continue;
      add({ kind, agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Send to"), confirmText: fit(`Sending to ${row.name}`, 60),
        planId: ctx.planId, run: "confirm" });
    } else if (kind === "stop") {
      if (!row || row.bypass || row.group !== "working" || !row.canInterrupt) continue;
      add({ kind, agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Stop"), confirmText: fit(`Stopping ${row.name}`, 60), run: "confirm" });
    } else if (kind === "ask") {
      const text = typeof o.text === "string" ? maskText(o.text).replace(/\s+/g, " ").trim().slice(0, 200) : "";
      if (!text) continue;
      add({ kind, label: "Tell me more", text, run: "tap" });
    }
  }
  // Wysyłka z planu bez sugestii `send` od modelu: przycisk i tak musi być (inaczej plan wisi bez akcji).
  for (const d of ctx.deliveries) {
    const row = byId.get(d.agentId);
    if (row && ctx.planId && !row.bypass && row.canPrompt && !out.some((s) => s.kind === "send" && s.agentId === row.id)) {
      out.unshift({ kind: "send", agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Send to"), confirmText: fit(`Sending to ${row.name}`, 60),
        planId: ctx.planId, run: "confirm" });
    }
  }
  return finishSuggestions(out, ctx, byId);
}

const escRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
/** Czy tekst wymienia agenta z nazwy (całe słowo, bez wielkości liter). */
function mentions(text: string, name: string): boolean {
  if (!text || !name.trim()) return false;
  return new RegExp(`(?<![\\p{L}\\p{N}_])${escRe(name.trim())}(?![\\p{L}\\p{N}_])`, "iu").test(text);
}

/** Domknięcie listy (§5.2 + rewizja 17.11):
 *  - odpowiedź na pytanie agenta: wszystkie opcje albo żadna (jedna opcja podsuwa decyzję); gdy się nie mieszczą — „Open X”;
 *  - najwyżej jedno „Tell me more”;
 *  - agent czekający na właściciela (pytanie, błąd), o którym mówi odpowiedź albo `refs`, bez żadnej akcji → „Open X” (≤ 2);
 *  - ≤ 3 przyciski: najpierw odpadają „Tell me more”, potem dołożone „Open”; kolejność confirm → tap/open → ask. */
function finishSuggestions(list: Omit<GlaukaSuggestion, "id">[], ctx: SuggestContext, byId: Map<string, SuggestRow>): GlaukaSuggestion[] {
  let out = list.slice();
  const openOf = (row: SuggestRow, extra = false): Omit<GlaukaSuggestion, "id"> & { extra?: true } =>
    ({ kind: "open", agentId: row.id, agentName: row.name, label: agentLabel(row, ctx.rows, "Open"), run: "tap", ...(extra ? { extra: true as const } : {}) });
  // odpowiedź: wszystkie opcje albo żadna
  for (const agentId of [...new Set(out.filter((s) => s.kind === "answer").map((s) => s.agentId!))]) {
    const row = byId.get(agentId)!;
    const opts = (row.question?.options ?? []).map((label, i) => ({ label, i })).filter((o) => !neverAlone(o.label));
    const others = out.filter((s) => !(s.kind === "answer" && s.agentId === agentId) && s.kind !== "ask" && !(s.kind === "open" && s.agentId === agentId));
    if (opts.length && opts.length === (row.question?.options.length ?? 0) && opts.length + others.length <= 3) {
      const idx = out.findIndex((s) => s.kind === "answer" && s.agentId === agentId);
      const all = opts.map((o) => ({ kind: "answer" as const, agentId: row.id, agentName: row.name, label: fit(o.label), confirmText: fit(`Answering ${row.name}: ${o.label}`, 60),
        requestId: row.question!.requestId, option: o.i, run: "confirm" as const }));
      out = out.filter((s) => !(s.kind === "answer" && s.agentId === agentId));
      out.splice(Math.min(idx, out.length), 0, ...all);
    } else {
      out = out.filter((s) => !(s.kind === "answer" && s.agentId === agentId));
      if (!out.some((s) => s.kind === "open" && s.agentId === agentId)) out.push(openOf(row));
    }
  }
  // jedno „Tell me more”
  let asks = 0;
  out = out.filter((s) => s.kind !== "ask" || ++asks === 1);
  // czekający agenci, o których mowa, bez akcji
  const text = ctx.answerText ?? "";
  let added = 0;
  for (const row of ctx.rows) {
    if (added >= 2) break;
    const waiting = row.group === "needs" || row.failed === true || !!row.question;
    if (!waiting || out.some((s) => s.agentId === row.id)) continue;
    if (!(ctx.refs ?? []).includes(row.id) && !mentions(text, row.name)) continue;
    out.push(openOf(row, true));
    added++;
  }
  const rank = (s: Omit<GlaukaSuggestion, "id">) => (s.run === "confirm" ? 0 : s.kind === "ask" ? 2 : 1);
  out.sort((a, b) => rank(a) - rank(b));
  while (out.length > 3) {
    const ask = out.findIndex((s) => s.kind === "ask");
    if (ask >= 0) { out.splice(ask, 1); continue; }
    const extra = out.map((s, i) => ({ s, i })).reverse().find((x) => (x.s as { extra?: true }).extra);
    if (extra) { out.splice(extra.i, 1); continue; }
    out.pop();
  }
  return out.map((s, i) => {
    const { extra: _extra, ...rest } = s as typeof s & { extra?: true };
    return { id: `s${i + 1}`, ...rest };
  });
}
