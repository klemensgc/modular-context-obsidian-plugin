/** Rozpoznanie pytania do Glauki przed modelem (WP-GLAUKA-ROZMOWA §3.1) i język wiadomości. Czyste funkcje.
 *
 *  `classifyAsk` mówi, na jakie pytanie odpowiadamy („co zrobiliśmy” = przeszłość z dziennika, „co się dzieje” = stan
 *  teraz), których dni roboczych ono dotyczy (granica 05:00) i o których agentów chodzi. Model dostaje wynik jako `hint`
 *  i może go poprawić; dobór kontekstu idzie po `hint`. */
import { shiftDay, weekdayOf, workDay } from "./journal";

export type GlaukaIntent = "done" | "now" | "agent" | "waiting" | "command" | "chat" | "history";
export type GlaukaLang = "pl" | "en";
export interface AskHint { intent: GlaukaIntent; days: string[]; agentIds: string[]; followup: boolean; history?: HistoryHint }
/** Pytanie o historię pracy: nazwane projekty archiwum i zakres czasu (ms, `to` wyłączne); null = bez zawężenia. */
export interface HistoryHint { projects: string[]; range: { from: number; to: number } | null }
export interface AskThread { exchanges: { intent: GlaukaIntent; days: string[]; refs: string[]; at: number }[] }
export interface AskRow { id: string; name: string }

const PL_CHARS = /[ąćęłńóśźż]/i;
const PL_WORDS = new Set(["co", "czy", "jak", "jest", "nie", "tak", "się", "na", "do", "mnie", "mi", "dziś", "dzisiaj", "wczoraj", "zrobiliśmy",
  "robiliśmy", "zrobilismy", "czeka", "czekają", "otwórz", "otworz", "powiedz", "wyślij", "wyslij", "każ", "kaz", "zatrzymaj", "teraz", "dzieje",
  "agent", "jaki", "jaka", "jakie", "był", "było", "była", "a", "i", "z", "w", "o", "go", "tego", "jego", "tam", "prompt", "wysłałem", "ten", "to"]);
const EN_WORDS = new Set(["what", "the", "did", "we", "is", "are", "today", "yesterday", "to", "it", "open", "tell", "send", "now", "happening",
  "waiting", "for", "on", "do", "does", "my", "me", "i", "you", "and", "a", "an", "of", "in", "what's", "whats", "how", "which", "show", "stop",
  "ask", "answer", "follow", "push", "please", "that", "this", "with", "there", "going", "who", "need", "needs"]);

/** `pl` przy polskich znakach albo przewadze słów z listy PL; `en` przy przewadze EN; remis = `fallback`. */
export function detectLang(text: string, fallback: GlaukaLang = "en"): GlaukaLang {
  if (typeof text !== "string" || !text.trim()) return fallback;
  if (PL_CHARS.test(text)) return "pl";
  const words = text.toLowerCase().match(/[a-ząćęłńóśźż']+/g) ?? [];
  let pl = 0, en = 0;
  for (const w of words) {
    const inPl = PL_WORDS.has(w), inEn = EN_WORDS.has(w);
    if (inPl && !inEn) pl++;
    else if (inEn && !inPl) en++;
  }
  return pl > en ? "pl" : en > pl ? "en" : fallback;
}

const PL_ASCII: Record<string, string> = { ą: "a", ć: "c", ę: "e", ł: "l", ń: "n", ó: "o", ś: "s", ź: "z", ż: "z" };
/** Polskie znaki → ASCII: `\b` w wyrażeniach działa wtedy także na końcu słów („dziś”, „niedzielę”). */
const ascii = (s: string) => s.replace(/[ąćęłńóśźż]/g, (c) => PL_ASCII[c] ?? c);
const A = (list: RegExp[]) => list.map((re) => new RegExp(ascii(re.source), re.flags));
const norm = (s: string) => ascii(s.toLowerCase().replace(/['’]/g, "").replace(/[“”„".,!?;:()]+/g, " ").replace(/\s+/g, " ").trim());
const has = (text: string, list: RegExp[]) => list.some((re) => re.test(text));

const DONE_RE = A([
  /\bco (my )?(zrobili[sś]my|robili[sś]my|zrobi[lł]e[mś]|robi[lł]e[mś]|by[lł]o|si[eę] (dzia[lł]o|wydarzy[lł]o))\b/, /\bco (zrobi[lł]|robi[lł]|zrobi[lł]a|robi[lł]a|zrobili|robili)\b/,
  /\bjaki (prompt|polecenie)\b/, /\bco (wys[lł]a[lł]e[mś]|napisa[lł]e[mś])\b/, /\bpodsumowanie (dnia|dzisiaj|dnia pracy)\b/, /\bpodsumuj\b/,
  /\bwhat did (we|i|you|it|they)\b/, /\bwhat (have|has) (we|i|it|they) (done|been doing)\b/, /\bwhat did\b/, /\bwhat prompt\b/,
  /\bsummary of (today|the day|yesterday)\b/, /\bsummari[sz]e (today|the day|yesterday|my day)\b/, /\bwhat was (done|shipped)\b/,
  /\bco (posz[lł]o|wysz[lł]o)\b/, /\bwhat got done\b/, /\bwhat happened (today|yesterday)\b/, /\bco by[lł]o (dzi[sś]|wczoraj|dzisiaj)\b/,
]);
const NOW_RE = A([/\bco si[eę] dzieje\b/, /\bco teraz\b/, /\bstatus\b/, /\bwhat'?s happening\b/, /\bwhat is happening\b/, /\bwhat'?s going on\b/,
  /\bwhat is going on\b/, /\bco s[lł]ycha[cć]\b/, /\bjak idzie\b/, /\bhow (is|are) (it|things) going\b/, /\bright now\b/, /\bkto pracuje\b/, /\bwho is working\b/]);
const WAIT_RE = A([/\bco czeka\b/, /\bna co czekaj[aą]\b/, /\bco mam zrobi[cć]\b/, /\bczeka na mnie\b/, /\bczekaj[aą] na mnie\b/, /\bwhat'?s waiting\b/,
  /\bwhat is waiting\b/, /\bwhat needs me\b/, /\bwhat do i need to\b/, /\bwaiting (for|on) me\b/, /\bwhat needs (my )?(attention|input)\b/, /\bco wymaga\b/]);
const COMMAND_VERBS = new Set<string>(["wyślij", "wyslij", "powiedz", "każ", "kaz", "odpowiedz", "zatrzymaj", "przerwij", "otwórz", "otworz", "obserwuj", "śledź",
  "sledz", "poproś", "popros", "napisz", "zrób", "zrob", "wypchnij", "wdróż", "wdroz", "usuń", "usun", "skasuj", "scal", "pokaż", "pokaz", "przekaż",
  "przekaz", "zapytaj", "uruchom", "opublikuj", "zapłać", "zaplac",
  "tell", "send", "ask", "answer", "stop", "open", "follow", "push", "deploy", "delete", "merge", "show", "run", "write", "make", "release",
  "publish", "remove", "interrupt", "cancel", "reply", "pay", "watch", "unfollow"].map(ascii));
const POLITE = /^(?:(?:hej|hey|ok|okay|glauka|please|prosze|pls|can you|could you|would you|mozesz|czy mozesz|i want you to|chce,? ?zebys|daj)\s*,?\s*)+/;
const PRONOUN_RE = /\b(go|tego|jego|ja|jej|tam|tamtego|tamten|it|him|her|that one|this one|them|them both|ich)\b/;
const FOLLOWUP_START = /^(a|and|i|oraz|a co|what about|how about|a jak|a teraz)\b/;

/** Dni robocze z wiadomości (granica 05:00): dziś/wczoraj/przedwczoraj, nazwa dnia tygodnia PL/EN (≤ 7 dni wstecz). */
export function askDays(text: string, now: number, tz?: string): string[] | null {
  const t = norm(text);
  const today = workDay(now, tz);
  if (/\bprzedwczoraj\b|\bday before yesterday\b/.test(t)) return [shiftDay(today, -2)];
  if (/\bwczoraj\b|\byesterday\b/.test(t)) return [shiftDay(today, -1)];
  if (/\bdzis\b|\bdzisiaj\b|\btoday\b|\btonight\b|\bthis morning\b|\brano\b/.test(t)) return [today];
  const names: [RegExp, number][] = ([
    [/\b(niedziel[aęi]|sunday)\b/, 0], [/\b(poniedzia[lł]ek|monday)\b/, 1], [/\b(wtor(ek|ku)|tuesday)\b/, 2], [/\b([sś]rod[aęy]|wednesday)\b/, 3],
    [/\b(czwart(ek|ku)|thursday)\b/, 4], [/\b(pi[aą]t(ek|ku)|friday)\b/, 5], [/\b(sobot[aęy]|saturday)\b/, 6],
  ] as [RegExp, number][]).map(([re, wd]) => [new RegExp(ascii(re.source), re.flags), wd] as [RegExp, number]);
  for (const [re, wd] of names) {
    if (!re.test(t)) continue;
    const cur = weekdayOf(today);
    const back = (cur - wd + 7) % 7;
    return [shiftDay(today, -back)];
  }
  return null;
}

/** Wiersze, których nazwa (≥ 4 znaki) pada w wiadomości (bez wielkości liter, po granicy słowa). */
export function namedRows(text: string, rows: readonly AskRow[]): string[] {
  const t = " " + norm(text) + " ";
  const out: string[] = [];
  for (const r of rows) {
    const n = norm(r.name);
    if (n.length < 4) continue;
    const esc = n.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    if (new RegExp(`(^|[^\\p{L}\\p{N}])${esc}([^\\p{L}\\p{N}]|$)`, "u").test(t)) out.push(r.id);
  }
  return out;
}

export function isCommandText(text: string): boolean {
  const t = norm(text).replace(POLITE, "");
  const first = t.split(" ")[0] ?? "";
  return COMMAND_VERBS.has(first);
}

/** Słowa wprost o historii („work history”, „last week”, „historia”, „w zeszłym tygodniu”, „wcześniej”). */
const HISTORY_RE = A([/\bwork history\b/, /\bhistor(y|ia|ii|ie)\b/, /\bearlier\b/, /\bpreviously\b/, /\blast (week|month)\b/, /\bbefore that\b/,
  /\bw (zesz[lł]ym|poprzednim) (tygodniu|miesi[aą]cu)\b/, /\bostatnio\b/, /\bkiedy[sś]\b/, /\bwcze[sś]niej\b/, /\barchiw/, /\barchive\b/]);
/** Pytanie o przeszłość, także „co się działo”, „kiedy”, „what happened”. */
const PAST_RE = A([/\bwhat happened\b/, /\bwhen did\b/, /\bco si[eę] dzia[lł]o\b/, /\bkiedy (zrobili|robili|by[lł])/, /\bwhat (was|were) (done|we doing)\b/]);
/** Miesiące EN i PL (po `ascii`), od stycznia. */
const MONTHS: string[] = ["jan|january|stycz\\w*", "feb|february|lut\\w*", "mar|march|mar[cz]\\w*", "apr|april|kwie\\w*", "may|maj\\w*",
  "jun|june|czerw\\w*", "jul|july|lip\\w*", "aug|august|sierp\\w*", "sep|sept|september|wrze\\w*", "oct|october|pazdziern\\w*",
  "nov|november|listopad\\w*", "dec|december|grud\\w*"];

/** Zakres czasu pytania o historię: dzień z `askDays` (dziś, wczoraj, dzień tygodnia), „last week” (7 dni przed dziś),
 *  data „Nov 9” / „9 listopada” (ostatnia taka data nie później niż dziś). Doba kalendarzowa w strefie Maca. */
export function historyRange(message: string, now: number, tz?: string): { from: number; to: number } | null {
  const t = norm(message);
  const startOf = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const today = startOf(new Date(now));
  const DAY = 24 * 3600_000;
  if (/\blast week\b|\bw (zeszlym|poprzednim) tygodniu\b/.test(t)) return { from: today - 7 * DAY, to: today + DAY };
  if (/\blast month\b|\bw (zeszlym|poprzednim) miesiacu\b/.test(t)) return { from: today - 31 * DAY, to: today + DAY };
  for (const [month, alt] of MONTHS.entries()) {
    const m = new RegExp(`\\b(\\d{1,2}) (?:${alt})\\b|\\b(?:${alt}) (\\d{1,2})\\b`).exec(t);
    const day = m ? Number(m[1] ?? m[2]) : NaN;
    if (!m || !(day >= 1 && day <= 31)) continue;
    const y = new Date(now).getFullYear();
    let at = new Date(y, month, day).getTime();
    if (at > today) at = new Date(y - 1, month, day).getTime();
    return { from: at, to: at + DAY };
  }
  const days = askDays(message, now, tz);
  if (days) {
    const [yy, mm, dd] = days[0]!.split("-").map(Number);
    const at = new Date(yy!, mm! - 1, dd!).getTime();
    return { from: at, to: at + DAY };
  }
  return null;
}

/** Pytanie o historię pracy: o przeszłość (jak `done`, „what happened”) z nazwanym projektem archiwum albo z czasem dalej
 *  niż wczoraj, albo wprost o historię. Polecenie i pytanie o nazwanego agenta zostają sobą. Bez listy projektów
 *  archiwum (`projects` puste) projekt nie wskazuje historii. */
export function historyAsk(message: string, projects: string[], now: number, tz?: string): HistoryHint | null {
  const t = norm(message);
  const range = historyRange(message, now, tz);
  const past = has(t, DONE_RE) || has(t, PAST_RE);
  const today = workDay(now, tz);
  const recent = askDays(message, now, tz);
  const beyondJournal = !!range && !(recent && (recent[0] === today || recent[0] === shiftDay(today, -1)));
  if (has(t, HISTORY_RE) || (past && (projects.length > 0 || beyondJournal))) return { projects, range };
  return null;
}

export function classifyAsk(message: string, thread: AskThread | null, rows: readonly AskRow[], now: number, tz?: string, archive?: readonly string[]): AskHint {
  const t = norm(message);
  const today = workDay(now, tz);
  const prev = thread?.exchanges.length ? thread.exchanges[thread.exchanges.length - 1] : null;
  const named = namedRows(message, rows);
  const pronoun = PRONOUN_RE.test(t);
  const refs = prev?.refs ?? [];
  const byPronoun = !named.length && pronoun && refs.length ? refs : [];
  const agentIds = [...new Set([...named, ...byPronoun])];
  const days = askDays(message, now, tz);
  const followupLike = !!prev && (FOLLOWUP_START.test(t) || (t.split(" ").length <= 4 && (pronoun || !!days)));

  let intent: GlaukaIntent;
  const hist = archive ? historyAsk(message, [...archive], now, tz) : null;
  if (isCommandText(message)) intent = "command";
  else if (named.length) intent = "agent";
  else if (hist) intent = "history";
  else if (has(t, DONE_RE)) intent = "done";
  else if (has(t, WAIT_RE)) intent = "waiting";
  else if (has(t, NOW_RE)) intent = "now";
  else if (byPronoun.length) intent = "agent";
  else if (followupLike && prev) intent = prev.intent;
  else intent = "chat";

  let outDays: string[];
  if (days) outDays = days;
  else if (followupLike && prev && intent === prev.intent && prev.days.length) outDays = prev.days;
  else if (intent === "done" || intent === "waiting" || intent === "agent" || intent === "chat") outDays = [today];
  else outDays = [];
  return { intent, days: outDays.slice(0, 2), agentIds, followup: !!prev && (followupLike || byPronoun.length > 0), ...(intent === "history" && hist ? { history: hist } : {}) };
}

/** Wprost wydane polecenie otwarcia albo śledzenia (sugestia `run:"now"`, §5.2). */
export function explicitOpen(text: string): boolean { return /^(otworz|pokaz|open|show|jump to|przejdz do|switch to)\b/.test(norm(text).replace(POLITE, "")); }
export function explicitFollow(text: string): boolean { return /^(obserwuj|sledz|follow|watch)\b/.test(norm(text).replace(POLITE, "")); }

const START_EN = /\b(start|launch|spawn|spin up|kick off|open|create|run|fire up)\s+(up\s+)?(a |an |the |me a |me an )?(new |another |fresh |second |separate )?(claude code |claude |codex )?(agent|agents|session|sessions)\b/;
const START_PL = /\b(uruchom|odpal|wystartuj|otworz|zaloz|stworz|postaw|wlacz)\w*\s+(mi\s+)?(nowego |nowa |nowy |nowe |kolejnego |kolejna |drugiego |druga |osobnego |osobna )?(claude code |claude |codex |codexa )?(agenta|agentow|agent|sesje|sesja|sesji)\b/;
/** Prośba o uruchomienie nowego agenta albo sesji („start a new agent”, „spawn a Codex session”, „uruchom nowego agenta”). */
export function asksToStartAgent(text: string): boolean {
  const t = norm(text);
  return /\bspawn\b/.test(t) || START_EN.test(t) || START_PL.test(t);
}

/** Prośba o model albo wysiłek na jedną rozmowę, rozpoznana kodem (bez wywołania modelu). Tylko cała wiadomość:
 *  „use opus”, „use opus and think hard”, „think hard”, „back to the usual model”, „użyj opusa”, „zrób to dokładnie”.
 *  `invalid` = jednoznaczna prośba o model albo poziom spoza listy (nic się nie zmienia): słowo „model” albo „effort”
 *  w prośbie, albo nazwa innej rodziny modeli. Wiadomość z dalszą treścią („use opus and tell me…”) nie jest prośbą
 *  o model. Słowo, które jest nazwą agenta z listy („switch to codex”, „switch to api2”), ani nieznane słowo bez „model”
 *  („use v2”) nie są prośbą o model: idą dalej jako polecenie otwarcia albo zwykła wiadomość. */
export type ModelAsk =
  | { kind: "set"; model?: "haiku" | "sonnet" | "opus"; effort?: "low" | "medium" | "high" }
  | { kind: "reset" }
  | { kind: "invalid" };

const MODEL_WORDS: [RegExp, "haiku" | "sonnet" | "opus"][] = [[/^haiku$/, "haiku"], [/^sonnet(a|em|cie)?$/, "sonnet"], [/^opus(a|em|ie)?$/, "opus"]];
/** Nazwy innych rodzin modeli. Bez „codex” i „claude” (to też rodzaje agentów) i bez samego numeru wersji („v2”). */
const FOREIGN_MODEL = /^(gpt\S*|o\d\S*|gemini\S*|llama\S*|mistral\S*|grok\S*|deepseek\S*|fable\S*)$/;
const EFFORT_PHRASES: [RegExp, "low" | "medium" | "high"][] = [
  [/^(think (hard|harder|longer|carefully|deeply)|take your time|high effort|more effort|be thorough|effort high)$/, "high"],
  [/^(pomysl (dluzej|dokladnie|glebiej)|mysl dluzej|zrob to dokladnie|wysoki wysilek)$/, "high"],
  [/^(medium effort|normal effort|effort medium|sredni wysilek)$/, "medium"],
  [/^(low effort|less effort|think less|be quick|quick answers?|effort low|niski wysilek)$/, "low"],
];
const BAD_EFFORT = /^((x ?high|extra high|max|maximum|minimal|none|ultra) effort|effort (x ?high|max|maximum|minimal|none|ultra)|think (max|maximum|ultra)|ultrathink)$/;
const RESET_RE = /^((go |get )?back to (the |my )?(usual|default|normal)( model| settings)?|(use )?(the |my )?(usual|default) model|reset (the )?model|(wroc|wracaj) do (zwyklego|domyslnego) modelu|zwykly model)$/;
const USE_RE = /^(use|switch to|try|uzyj|przelacz (sie )?na)( the)? (\S+)( model)?(?: (?:and|i) (.+))?$/;

function effortOf(phrase: string): "low" | "medium" | "high" | "bad" | null {
  if (BAD_EFFORT.test(phrase)) return "bad";
  for (const [re, e] of EFFORT_PHRASES) if (re.test(phrase)) return e;
  return null;
}

/** Czy słowo z prośby to nazwa agenta z listy: cała nazwa, nazwa z łącznikami zamiast spacji albo jej człon. */
function namesAgent(word: string, agentNames: readonly string[]): boolean {
  for (const raw of agentNames) {
    if (typeof raw !== "string") continue;
    const n = norm(raw);
    if (!n) continue;
    if (n === word || n.replace(/ /g, "-") === word || n.split(/[ \-_/]+/).includes(word)) return true;
  }
  return false;
}

export function parseModelAsk(message: string, agentNames: readonly string[] = []): ModelAsk | null {
  if (typeof message !== "string" || message.length > 120) return null;
  const t = norm(message).replace(POLITE, "").trim()
    .replace(/^(switch|change|set) (the )?model to (\S+)/, "switch to $3 model")
    .replace(/^(use|switch to|try|uzyj) (the )?model (\S+)/, "$1 $3 model");
  if (!t) return null;
  if (RESET_RE.test(t)) return { kind: "reset" };
  const m = USE_RE.exec(t);
  if (m) {
    const word = m[4];
    const explicit = !!m[5] || word === "model";
    // Bez słowa „model” nazwa agenta wygrywa: „switch to codex” otwiera agenta, nie zmienia modelu.
    if (!explicit && namesAgent(word, agentNames)) return null;
    const model = MODEL_WORDS.find(([re]) => re.test(word))?.[1];
    if (!model) {
      // „use model X” albo „use X model” z nieznanym X, albo nazwa innej rodziny modeli: prośba spoza listy.
      if (explicit || FOREIGN_MODEL.test(word)) return { kind: "invalid" };
      return null;
    }
    if (!m[6]) return { kind: "set", model };
    const e = effortOf(m[6].trim());
    if (e === "bad") return { kind: "invalid" };
    return e ? { kind: "set", model, effort: e } : null;
  }
  const e = effortOf(t.replace(/^(use|uzyj) /, ""));
  if (e === "bad") return { kind: "invalid" };
  if (e) return { kind: "set", effort: e };
  // Krótka prośba o model albo wysiłek, którego nie ma na liście („use the biggest model there is and max effort”).
  if (/^(use|switch to|uzyj|przelacz) /.test(t) && /\b(model|modelu|effort|wysilek)\b/.test(t) && t.split(" ").length <= 10) return { kind: "invalid" };
  return null;
}

/** Prośba o model jako cała wiadomość (`rest: null`) albo na początku, przed dwukropkiem, z dalszą treścią
 *  („use Opus and think hard: draft the release note”). Prośba spoza listy z dalszą treścią to zwykła wiadomość. */
export function splitModelAsk(message: string, agentNames: readonly string[] = []): { ask: ModelAsk; rest: string | null } | null {
  const whole = parseModelAsk(message, agentNames);
  if (whole) return { ask: whole, rest: null };
  const m = /^([^:\n]{2,60}):\s*(\S[\s\S]*)$/.exec(String(message ?? "").trim());
  if (!m) return null;
  const head = parseModelAsk(m[1], agentNames);
  return head && head.kind !== "invalid" ? { ask: head, rest: m[2].trim() } : null;
}
