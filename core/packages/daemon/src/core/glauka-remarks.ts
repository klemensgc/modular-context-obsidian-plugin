/** Komentarze Glauki po zdarzeniach obserwowanego agenta (WP-DESKTOP DT-12, poziom 0; K0-79).
 *
 *  Glauka mówi kilka słów, gdy obserwowany agent skończy, utknie albo czeka na właściciela: „udało się”,
 *  „nie udało się”, „pilnie odpowiedz, żeby dalej działać”. Poziom 0 to **zero wywołań modelu**: tekst
 *  powstaje z szablonu wg tonu i języka profilu, a słowa sędziego (`report.now` / `report.question`
 *  z `judge.ts`, wywołanie już opłacone przy zmianie stanu) są wplatane, jeśli werdykt dojdzie w ciągu
 *  `REMARK_VERDICT_WINDOW_MS` od alarmu. Później alarm zostaje z tym, co miał (szablon albo pierwsze scalenie).
 *
 *  Ton: `ok` (skończone), `fail` (błąd, utknięcie), `urgent` (czeka na decyzję, zgodę albo odpowiedź).
 *  Wynika z `detail.kind` wiersza, który po werdykcie sędziego już niesie jego rozstrzygnięcie
 *  (`dock-model.ts`: werdykt nadpisuje grupę i `detail`), więc ton i grupa alarmu są zawsze spójne.
 *
 *  Moduł jest czystą funkcją wiersza: bez procesów, sieci, plików i zegara. Audyt (w `focus.ts`) zapisuje
 *  wyłącznie ton i źródło (`template` | `verdict`), nigdy tekst. */
import type { Language } from "../settings-store";
import type { DockAgent, DockDetailKind } from "./dock-server";

export type GlaukaTone = "ok" | "fail" | "urgent";
export interface GlaukaRemark { tone: GlaukaTone; text: string }
/** Skąd tekst: sam szablon przejścia stanu albo szablon scalony ze słowami sędziego. */
export type GlaukaRemarkSource = "template" | "verdict";

/** Najdłuższy komentarz (znaki Unicode, nie bajty). */
export const REMARK_MAX = 120;
/** Ile po alarmie czekamy na słowa sędziego; potem komentarz jest zamrożony. */
export const REMARK_VERDICT_WINDOW_MS = 8_000;
/** Pierwszeństwo tonów w kolejce widgetu (wyżej = ważniejsze): urgent > fail > ok. */
export const GLAUKA_TONE_RANK: Record<GlaukaTone, number> = { urgent: 3, fail: 2, ok: 1 };

/** Sytuacja = rodzaj zdarzenia, z którego bierze się ton i szablon. */
type Situation = "done" | "claimed" | "decide" | "confirm" | "answer" | "asked" | "start" | "stuck" | "error";

const TONE: Record<Situation, GlaukaTone> = {
  done: "ok", claimed: "ok",
  decide: "urgent", confirm: "urgent", answer: "urgent", asked: "urgent", start: "urgent",
  stuck: "fail", error: "fail",
};

interface Phrase {
  /** Sam szablon (od razu przy alarmie, bez werdyktu). */
  template: string;
  /** Doklejka po słowach sędziego; null = bez scalania (zostaje szablon). */
  suffix: string | null;
}

const PHRASES: Record<Language, Record<Situation, Phrase>> = {
  en: {
    done: { template: "Finished — take a look.", suffix: "." },
    claimed: { template: "Says it's done — not verified.", suffix: " — not verified." },
    decide: { template: "Waiting for your decision.", suffix: " — answer to keep it going." },
    confirm: { template: "Waiting for your approval.", suffix: " — answer to keep it going." },
    answer: { template: "Has a question — answer to keep it going.", suffix: " — answer to keep it going." },
    asked: { template: "Answer to keep it going.", suffix: " — answer to keep it going." },
    start: { template: "Waiting for the first prompt.", suffix: null },
    stuck: { template: "Seems stuck — check the log.", suffix: " — seems stuck." },
    error: { template: "Stopped on an error — check the log.", suffix: " — check the log." },
  },
  pl: {
    done: { template: "Skończone — zerknij.", suffix: "." },
    claimed: { template: "Mówi, że skończone — niesprawdzone.", suffix: " — niesprawdzone." },
    decide: { template: "Czeka na Twoją decyzję.", suffix: " — odpowiedz, żeby działał dalej." },
    confirm: { template: "Czeka na Twoją zgodę.", suffix: " — odpowiedz, żeby działał dalej." },
    answer: { template: "Ma pytanie — odpowiedz, żeby działał dalej.", suffix: " — odpowiedz, żeby działał dalej." },
    asked: { template: "Odpowiedz, żeby działał dalej.", suffix: " — odpowiedz, żeby działał dalej." },
    start: { template: "Czeka na pierwsze polecenie.", suffix: null },
    stuck: { template: "Chyba utknął — zajrzyj do logu.", suffix: " — chyba utknął." },
    error: { template: "Stanął na błędzie — zajrzyj do logu.", suffix: " — zajrzyj do logu." },
  },
};

/** Werdykty sędziego, które mogą dać słowa dla danej grupy alarmu (spójność: werdykt „gotowe” nie
 *  opisuje alarmu `needs` i odwrotnie — np. gdy nowszy fakt z hooka ochronił grupę przed werdyktem). */
const VERDICT_GROUP: Record<string, "done" | "needs"> = {
  done_verified: "done", done_claimed: "done",
  needs_decision: "needs", needs_permission: "needs", needs_input: "needs", stuck: "needs", error: "needs",
};

function situationOf(group: DockAgent["group"], kind: DockDetailKind | undefined): Situation | null {
  if (group === "done") return kind === "claimed" ? "claimed" : "done";
  if (group !== "needs") return null;
  switch (kind) {
    case "decide": case "confirm": case "answer": case "asked": case "start": case "stuck": case "error": return kind;
    default: return "asked";
  }
}

/** Ton alarmu z wiersza (grupa + `detail.kind`); null = wiersz, który alarmu nie daje (working, idle…). */
export function glaukaTone(row: Pick<DockAgent, "group" | "detail">): GlaukaTone | null {
  const s = situationOf(row.group, row.detail?.kind);
  return s ? TONE[s] : null;
}

// Znaki sterujące, zero-width i przełączniki kierunku tekstu: tekst sędziego trafia do UI aplikacji.
const UNSAFE_RE = /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]/g;

/** Jedna linia: bez znaków sterujących, białe znaki zwinięte, bez kropki/średnika/myślnika na końcu
 *  (szablon dokleja własne zakończenie); `?` i `!` zostają. */
function cleanWords(s: unknown): string {
  if (typeof s !== "string") return "";
  return s.replace(UNSAFE_RE, " ").replace(/\s+/g, " ").trim().replace(/[\s.,;:…—–-]+$/u, "").trim();
}

/** Przycięcie do `max` znaków Unicode (bez rozcinania par zastępczych) z wielokropkiem. */
function clip(s: string, max: number): string {
  const cp = Array.from(s);
  if (cp.length <= max) return s;
  return cp.slice(0, Math.max(0, max - 1)).join("").trimEnd() + "…";
}

const len = (s: string) => Array.from(s).length;

/** Komentarz dla wiersza w chwili alarmu (albo przy jego dopowiedzeniu).
 *  `useVerdict` = jeszcze jesteśmy w oknie czekania na sędziego; poza nim zawsze sam szablon. */
export function glaukaRemark(
  row: Pick<DockAgent, "group" | "detail" | "verdict" | "report">,
  language: Language,
  useVerdict = true,
): { remark: GlaukaRemark; source: GlaukaRemarkSource } | null {
  const situation = situationOf(row.group, row.detail?.kind);
  if (!situation) return null;
  const phrase = (PHRASES[language] ?? PHRASES.en)[situation];
  const tone = TONE[situation];
  const template = { remark: { tone, text: clip(phrase.template, REMARK_MAX) }, source: "template" as const };
  if (!useVerdict || phrase.suffix === null || !row.verdict || !row.report) return template;
  if (VERDICT_GROUP[row.verdict] !== row.group) return template;
  const r = row.report;
  if (tone === "urgent") {
    // Pytanie sędziego mówi samo za siebie; bez pytania — co się dzieje + wezwanie do odpowiedzi.
    const question = cleanWords(r.question);
    if (question) return { remark: { tone, text: clip(/[?!]$/.test(question) ? question : `${question}?`, REMARK_MAX) }, source: "verdict" };
  }
  const words = cleanWords(r.now) || cleanWords(r.topic);
  if (!words) return template;
  const suffix = phrase.suffix === "." && /[?!]$/.test(words) ? "" : phrase.suffix;
  return { remark: { tone, text: clip(words, REMARK_MAX - len(suffix)) + suffix }, source: "verdict" };
}
