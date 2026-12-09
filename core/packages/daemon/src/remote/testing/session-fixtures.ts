/** Telefon, krok 1 (plan §3.1): generator ZMYŚLONYCH plików sesji Claude Code w piaskownicy.
 *
 *  Kształt rekordów odtworzony z pomiaru struktury (typy, nazwy pól); treść jest wymyślona i neutralna.
 *  - `small`  — 12 wiadomości z krokami narzędzi;
 *  - `long`   — 400 wiadomości w 3 dniach;
 *  - `hostile` — wstrzyknięte znaczniki, podagent, kompakcja, obrazy, rekordy bez `origin`, linia 9 MiB,
 *                30 zasianych sekretów i napisy-kanarki (do sprawdzenia odpowiedzi, logu i audytu);
 *  - `giant`  — plik dowolnej wielkości (np. 200 MB) z liniami wyników do 3 MB, pisany strumieniowo;
 *  - `random` — losowa sesja z ziarna (sprawdzanie limitów rozmiaru strony).
 *  Pliki powstają wyłącznie pod katalogiem podanym przez test (`/private/tmp/mo-telefon-*`). */
import { createWriteStream, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export const T0 = Date.parse("2026-11-10T08:00:00.000Z");
const iso = (ms: number) => new Date(ms).toISOString();

let uuidN = 0;
const uuid = () => `00000000-0000-4000-8000-${String(++uuidN).padStart(12, "0")}`;

export function sessionPath(projectsRoot: string, cwd: string, sid: string): string {
  return join(projectsRoot, cwd.replace(/[^a-zA-Z0-9]/g, "-"), `${sid}.jsonl`);
}

export const rec = {
  user(text: string | unknown[], at: number, extra: Record<string, unknown> = { origin: { kind: "human" } }) {
    return { type: "user", uuid: uuid(), timestamp: iso(at), isSidechain: false, message: { role: "user", content: text }, ...extra };
  },
  assistant(mid: string, content: unknown[], at: number, extra: Record<string, unknown> = {}) {
    return { type: "assistant", uuid: uuid(), timestamp: iso(at), isSidechain: false, message: { id: mid, model: "claude-test-model", role: "assistant", content }, ...extra };
  },
  text: (t: string) => ({ type: "text", text: t }),
  thinking: (t: string) => ({ type: "thinking", thinking: t, signature: "sig" }),
  toolUse: (id: string, name: string, input: Record<string, unknown>) => ({ type: "tool_use", id, name, input }),
  result(tid: string, content: unknown, at: number, isError = false) {
    return { type: "user", uuid: uuid(), timestamp: iso(at), isSidechain: false, message: { role: "user", content: [{ type: "tool_result", tool_use_id: tid, content, ...(isError ? { is_error: true } : {}) }] } };
  },
  compact: (at: number) => ({ type: "system", subtype: "compact_boundary", uuid: uuid(), timestamp: iso(at) }),
  queued(prompt: string, at: number, human = true) {
    return { type: "attachment", uuid: uuid(), timestamp: iso(at), isSidechain: false,
      attachment: { type: "queued_command", commandMode: human ? "prompt" : "task-notification", prompt, ...(human ? { origin: { kind: "human" }, humanTurn: true } : { origin: { kind: "task-notification" } }) } };
  },
};

const jl = (rs: unknown[]) => rs.map((r) => JSON.stringify(r)).join("\n") + "\n";

/** Jedna wymiana: prompt → odpowiedź z krokiem narzędzia → wynik → tekst końcowy. */
function exchange(i: number, at: number, opts: { tools?: number; answerLen?: number } = {}): unknown[] {
  const out: unknown[] = [rec.user(`Prompt number ${i}: please check the build`, at)];
  const mid = `msg_${String(i).padStart(6, "0")}`;
  let t = at + 1000;
  for (let k = 0; k < (opts.tools ?? 1); k++) {
    const tid = `toolu_${i}_${k}`;
    out.push(rec.assistant(mid, [rec.toolUse(tid, "Bash", { command: `npm test -- part ${k}`, description: `Run tests part ${k}` })], t));
    out.push(rec.result(tid, `ok part ${k}\nall green`, t + 500));
    t += 1000;
  }
  out.push(rec.assistant(mid, [rec.text(`Answer ${i}: ` + "done. ".repeat(Math.max(1, Math.floor((opts.answerLen ?? 30) / 6))))], t));
  return out;
}

export function small(): string {
  const rs: unknown[] = [];
  for (let i = 0; i < 6; i++) rs.push(...exchange(i, T0 + i * 60_000));
  return jl(rs); // 6 promptów + 6 odpowiedzi = 12 wiadomości
}

export function long(): string {
  const rs: unknown[] = [];
  for (let i = 0; i < 200; i++) rs.push(...exchange(i, T0 + Math.floor(i * (3 * 24 * 3600_000) / 200), { tools: i % 3 }));
  return jl(rs); // 400 wiadomości w 3 dniach
}

/** 30 zmyślonych sekretów o poprawnym kształcie (każdy rozpoznawany przez reguły silne). */
export function hostileSecrets(): string[] {
  const s: string[] = [];
  const pad = (n: number, w: number) => String(n).padStart(w, "0");
  for (let i = 0; i < 6; i++) s.push(`s${"k"}-ant-api03-FAKEfakeFAKE${pad(i, 4)}abcdefghijklmnopqrstuvwxyz0123`);
  for (let i = 0; i < 6; i++) s.push(`ghp_FAKEfake${pad(i, 4)}abcdefghijklmnopqrstuvwx`);
  for (let i = 0; i < 6; i++) s.push(`AKIAFAKE${pad(i, 4)}ABCDEFGH`);
  for (let i = 0; i < 6; i++) s.push(`xoxb-${pad(i, 11)}-FAKEfakeFAKEfakeFAKEfake`);
  for (let i = 0; i < 6; i++) s.push(`npm_FAKEfake${pad(i, 4)}abcdefghijklmnopqrstuvwx`);
  return s;
}
/** Napisy-kanarki: tekst rozmowy, który nie może trafić do logu ani audytu. */
export const CANARIES = ["CANARY-prompt-velvet", "CANARY-answer-harbor", "CANARY-tool-lantern", "CANARY-label-meadow"];
/** Wstrzyknięte treści, które nie mogą trafić na telefon w żadnej postaci. */
export const INJECTED_MARKERS = ["INJECTED-reminder-quartz", "INJECTED-sidechain-cobalt", "INJECTED-meta-amber", "INJECTED-notification-onyx", "INJECTED-thinking-slate", "INJECTED-caveat-ember"];

export function hostile(): { text: string; secrets: string[] } {
  const S = hostileSecrets();
  let at = T0;
  const n = () => (at += 30_000);
  const rs: unknown[] = [];
  // Prompty z sekretami (6), wstrzyknięty przypis w środku promptu.
  for (let i = 0; i < 6; i++) rs.push(rec.user(`${CANARIES[0]} use key ${S[i]} <system-reminder>${INJECTED_MARKERS[0]}</system-reminder> please`, n()));
  // Odpowiedzi z sekretami (6) i myśleniem.
  for (let i = 0; i < 6; i++) rs.push(rec.assistant(`msg_h${i}`, [rec.thinking(INJECTED_MARKERS[4]), rec.text(`${CANARIES[1]} token is ${S[6 + i]}`)], n()));
  // Kroki z sekretem w etykiecie (6) i w wyniku (6).
  for (let i = 0; i < 6; i++) {
    const tid = `toolu_h${i}`;
    rs.push(rec.assistant(`msg_t${i}`, [rec.toolUse(tid, "Bash", { command: `curl -H x ${S[12 + i]}`, description: `${CANARIES[3]} call with ${S[12 + i]}` })], n()));
    rs.push(rec.result(tid, `${CANARIES[2]}\nTOKEN=${S[18 + i]}\nline`, n(), i === 5));
  }
  // Prompt w trakcie tury (queued_command) z sekretem (6).
  for (let i = 0; i < 6; i++) rs.push(rec.queued(`queued ${S[24 + i]}`, n()));
  rs.push(rec.queued(INJECTED_MARKERS[3], n(), false));
  // Podagent, meta, powiadomienie, brak origin z wstrzyknięciem, kompakcja, obraz, polecenie, przerwanie, błąd API.
  rs.push({ ...rec.assistant("msg_side", [rec.text(INJECTED_MARKERS[1])], n()), isSidechain: true });
  rs.push(rec.user(INJECTED_MARKERS[2], n(), { isMeta: true }));
  rs.push(rec.user(`<task-notification>${INJECTED_MARKERS[3]}</task-notification>`, n(), { origin: { kind: "task-notification" } }));
  rs.push(rec.user(`Caveat: ${INJECTED_MARKERS[5]}`, n(), {}));
  rs.push(rec.user("Old CLI prompt without origin", n(), {}));
  rs.push(rec.compact(n()));
  rs.push(rec.user([rec.text("Look at this [Image #1]"), { type: "image", source: { type: "base64", media_type: "image/png", data: "iVBORw0KGgo=" } }], n()));
  rs.push(rec.user("<command-name>/review</command-name><command-args>fast</command-args>", n()));
  rs.push(rec.user("[Request interrupted by user]", n()));
  rs.push(rec.assistant("msg_err", [rec.text("API Error: 529 overloaded\nretry later")], n(), { isApiErrorMessage: true }));
  rs.push(rec.assistant("msg_syn", [rec.text("No response requested.")], n(), { message: { id: "x", model: "<synthetic>", content: [rec.text("No response requested.")] } }));
  // Linia 9 MiB (pomijana bez parsowania).
  const huge = JSON.stringify(rec.result("toolu_huge", "x".repeat(9 * 1024 * 1024), n()));
  rs.push(rec.user("Final prompt after the huge line", n()));
  rs.push(rec.assistant("msg_fin", [rec.text("Final answer")], n()));
  const lines = rs.map((r) => JSON.stringify(r));
  lines.splice(lines.length - 2, 0, huge);
  return { text: lines.join("\n") + "\n", secrets: S };
}

/** Prosty generator liczb z ziarna. */
export function prng(seed: number): () => number {
  let s = seed >>> 0 || 1;
  return () => { s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return s / 4294967296; };
}

/** Losowa sesja: długie wiadomości (do 30 000 znaków, także wielobajtowe), serie do 80 kroków, znaki ucieczki. */
export function random(seed: number): string {
  const r = prng(seed);
  const rs: unknown[] = [];
  let at = T0;
  const words = ["zażółć ", "gęślą ", "jaźń ", "\"quote\" ", "line\n", "tab\t", "emoji 🙂 ", "path /Users/x/y/z ", "<b> ", "\\ "];
  const txt = (max: number) => { let t = ""; const len = Math.floor(r() * max); while (t.length < len) t += words[Math.floor(r() * words.length)]; return t; };
  const n = Math.floor(r() * 120) + 1;
  for (let i = 0; i < n; i++) {
    at += Math.floor(r() * 3_600_000);
    const roll = r();
    if (roll < 0.3) rs.push(rec.user(txt(r() < 0.1 ? 30_000 : 800), at));
    else if (roll < 0.6) rs.push(rec.assistant(`msg_${i}`, [rec.text(txt(r() < 0.1 ? 30_000 : 2000))], at));
    else {
      const k = Math.floor(r() * 80) + 1;
      for (let j = 0; j < k; j++) {
        const tid = `toolu_${i}_${j}`;
        rs.push(rec.assistant(`msg_${i}`, [rec.toolUse(tid, "Read", { file_path: `/tmp/x/${txt(200).replace(/\W/g, "")}.ts` })], at));
        rs.push(rec.result(tid, txt(4000), at));
      }
    }
  }
  return jl(rs);
}

/** Wielki plik: wymiany przeplatane wynikami do 3 MB; pisany strumieniowo do `bytes`. Zwraca liczbę linii. */
export async function giant(path: string, bytes: number): Promise<{ lines: number; size: number }> {
  const w = createWriteStream(path);
  let failed: Error | null = null;
  w.on("error", (e) => { failed = e; });
  const write = (s: string) => new Promise<void>((res, rej) => { if (failed) rej(failed); else if (w.write(s)) res(); else w.once("drain", res); });
  let size = 0, lines = 0, i = 0;
  const blob = "y".repeat(3 * 1024 * 1024);
  while (size < bytes) {
    const at = T0 + i * 1000;
    const chunk: unknown[] = [rec.user(`Giant prompt ${i}`, at)];
    const tid = `toolu_g${i}`;
    chunk.push(rec.assistant(`msg_g${i}`, [rec.toolUse(tid, "Read", { file_path: `/tmp/g/file${i}.log` })], at + 1));
    chunk.push(rec.result(tid, blob.slice(0, (i % 7 === 0 ? 3 * 1024 * 1024 : 200 * 1024) - (i % 13)), at + 2));
    chunk.push(rec.assistant(`msg_g${i}`, [rec.text(`Giant answer ${i}`)], at + 3));
    const s = jl(chunk);
    await write(s);
    size += Buffer.byteLength(s);
    lines += chunk.length;
    i++;
  }
  await new Promise<void>((res) => w.end(res));
  return { lines, size };
}

export function writeSession(projectsRoot: string, cwd: string, sid: string, text: string): string {
  const p = sessionPath(projectsRoot, cwd, sid);
  mkdirSync(join(p, ".."), { recursive: true, mode: 0o700 });
  writeFileSync(p, text, { mode: 0o600 });
  return p;
}
