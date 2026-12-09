// Wydruki polecenia `modularos` jako czyste funkcje: instrukcja dla agenta (`guide`, ten sam tekst co
// apps/macos/Resources/agent/AGENTS.md, bez linii wersji i budowy) oraz `status`, `list`, `get`, `log` i linie po
// zmianie (`applied:`, `undo:`). Wartość `secret` nigdy nie wychodzi; wartość `personal` wychodzi tylko przez `get`.
import { GUIDE_STEPS, shownWhenText, TAILSCALE_CHECKED, type AgentCause, type AgentChangePair, type AgentLogEntry, type AgentOp, type AgentOpsList, type AgentPage, type AgentStateResponse, type TailscaleChecked } from "./wire";

/** Wartość do wydruku poza `get`: `secret` i `personal` jako `set` / `not set`. */
export function shownValue(op: AgentOp | undefined, raw: string | undefined, explicitGet = false): string {
  if (raw === undefined) return "unknown";
  if (!op) return "unknown";
  if (op.value === "secret") return raw === "set" || raw === "not set" ? raw : raw ? "set" : "not set";
  if (op.value === "personal" && !explicitGet) return raw ? "set" : "not set";
  return raw;
}

function valuesText(op: AgentOp): string {
  if (op.kind === "do") return "action";
  if (op.type === "enum") return (op.values ?? []).join(" | ");
  if (op.type === "int") return `number${op.min !== undefined ? ` from ${op.min}` : ""}${op.max !== undefined ? ` to ${op.max}` : ""}`;
  if (op.type === "text") return `text up to ${op.max ?? 200} characters`;
  return "";
}

function classNote(op: AgentOp): string {
  switch (op.class) {
    case "exposes":
      return op.exposesWhen ? ` The app asks the person first when set to ${op.exposesWhen.join(" or ")}.`
        : " The app asks the person first.";
    case "secret": return " Only set or not set is shown.";
    case "person-only": return ` Only the person changes it: modularos show ${op.show}.`;
    default: return op.agentValues ? ` An agent may only set ${op.agentValues.join(" or ")}.` : "";
  }
}

/** Droga do strony z listy: `Settings… > Plugins > Phone` (strony paska bocznego i dodatków pilnuje test zgodności
 *  listy z oknem, T/AppTests/AgentOpsWindowTests.swift). */
export function pagePath(list: AgentOpsList, id: string): string {
  return (list.pages.find((p) => p.id === id)?.path ?? ["Settings…"]).join(" > ");
}

/** Droga wiersza: `Settings… > Notch > "sound when an agent needs you"`, z warunkiem widoczności strony i operacji
 *  (`(shown when the Voice plugin is on)`) albo z ekranem, który otwiera stronę spoza paska bocznego. */
export function rowPath(list: AgentOpsList, op: AgentOp): string {
  const page = list.pages.find((p) => p.id === op.page);
  const notes: string[] = [];
  if (page?.opens) notes.push(`only modularos show ${page.opens} opens it`);
  const when = shownWhenText([...(page?.shownWhen ?? []), ...(op.shownWhen ?? [])]);
  if (when) notes.push(when);
  return `${pagePath(list, op.page)} > "${op.label}"${notes.length ? ` (${notes.join("; ")})` : ""}`;
}

/** Ta sama droga w zdaniu dla człowieka, tak jak ją pisze aplikacja: `Settings › Plugins › Voice › "keep a work
 *  journal"` (bez warunku widoczności; zdanie pada wtedy, gdy wiersz jest na ekranie). */
export function personRowPath(list: AgentOpsList, op: AgentOp): string {
  const path = list.pages.find((p) => p.id === op.page)?.path ?? ["Settings…"];
  return [...path.map((n) => n.replace(/…$/, "")), `"${op.label}"`].join(" › ");
}

/** Nawias nagłówka strony: id, strona spoza paska bocznego (otwiera ją tylko `show`), warunek widoczności. */
function pageNote(page: AgentPage): string {
  const out = [`page ${page.id}`];
  if (page.opens) out.push(`not in the Settings sidebar, modularos show ${page.opens} opens it`);
  const when = shownWhenText(page.shownWhen);
  if (when) out.push(when);
  return out.join("; ");
}

/** Gdzie człowiek widzi wiersz operacji: warunek widoczności albo brak wiersza z prawdziwą drogą. */
function rowNote(op: AgentOp): string {
  if (op.noRow) return ` Not in the Settings window. ${op.noRow}`;
  const when = shownWhenText(op.shownWhen);
  return when ? ` The row is ${when}.` : "";
}

/** Tekst `modularos guide` = R/agent/AGENTS.md. Bez wersji, budowy, dat i ścieżek. */
export function renderGuide(list: AgentOpsList, facts: string): string {
  const out: string[] = ["# modularOS for agents", ""];
  for (const line of facts.split("\n").map((l) => l.trim()).filter(Boolean)) out.push(line);
  out.push("", "## Commands", "");
  out.push("modularos status: whether modularOS answers and whether agents may change it.");
  out.push("modularos list [PAGE]: keys and current values, all pages or one.");
  out.push("modularos get KEY...: the value of each key.");
  out.push("modularos set KEY=VALUE...: change up to five keys at once, all or none.");
  out.push("modularos do ACTION: run one action.");
  out.push("modularos show SCREEN: open a screen for the person.");
  out.push("modularos log: recent changes by agents, and reports they sent.");
  out.push("modularos report [--kind problem|idea|setup-note] \"TEXT\": send a report to the modularOS team, only after the person said yes to the text you showed them. Prints the report number, never the text.");
  out.push("modularos mark STEP: note a step of the guide's conversation; STEP is one of the list below. Sends only the step name, and only when usage reports are on.");
  out.push("modularos guide: this text.");
  out.push("", "## Exit codes", "");
  out.push("0 done. 2 wrong use. 3 refused. 4 no one answered. 5 the person said no. 6 modularOS or its service is not available. 69 modularOS is not on this Mac. 1 other error.");
  for (const page of list.pages) {
    const ops = list.operations.filter((o) => o.page === page.id);
    if (!ops.length) continue;
    out.push("", `## ${page.path.join(" > ")} (${pageNote(page)})`, "");
    for (const o of ops) {
      out.push(`- ${o.key} (${o.kind === "status" ? "read only" : o.kind}): ${valuesText(o)}. "${o.label}". ${o.what}${classNote(o)}${rowNote(o)}`);
    }
  }
  out.push("", "## Screens", "");
  for (const s of list.screens) out.push(`- ${s.id}: ${s.what}`);
  out.push("", "## Guide steps", "");
  out.push(GUIDE_STEPS.join(", ") + ".");
  return out.join("\n") + "\n";
}

/** `modularos status`: wersja, przełącznik, problemy. Wartości ustawień tu nie wychodzą. */
export function renderStatus(state: AgentStateResponse): string {
  const out = [`modularOS ${state.version} (build ${state.build})`, `agents may change: ${state.switch ? "on" : "off"}`];
  if (!state.problems.length) out.push("problems: none");
  for (const p of state.problems) out.push(`problem: ${p.id}`, `fix: ${p.fix}`);
  return out.join("\n") + "\n";
}

/** `modularos list [PAGE]`: `klucz: wartość` dla każdej operacji strony (albo wszystkich). */
export function renderList(list: AgentOpsList, values: Record<string, string>, page?: string): string {
  const ops = list.operations.filter((o) => page === undefined || o.page === page);
  return ops.map((o) => `${o.key}: ${o.kind === "do" ? "action" : shownValue(o, values[o.key])}`).join("\n") + "\n";
}

/** `modularos get KEY...`: jedyny wydruk z wartością `personal`. */
export function renderGet(list: AgentOpsList, values: Record<string, string>, keys: string[], checked: Record<string, TailscaleChecked> = {}): string {
  return keys.map((k) => {
    const o = list.operations.find((x) => x.key === k);
    const line = `${k}: ${o?.kind === "do" ? "action" : shownValue(o, values[k], true)}`;
    // Wartość, którą aplikacja sprawdza z pamięcią (Tailscale): zaraz pod nią linia, kiedy była sprawdzona.
    const c = values[k] !== undefined ? checked[k] : undefined;
    return c ? `${line}\n${CHECKED_LINE[c]}` : line;
  }).join("\n") + "\n";
}

/** Linia pod wartością sprawdzaną z pamięcią aplikacji (`TAILSCALE_CHECKED`). */
export const CHECKED_LINE: Readonly<Record<TailscaleChecked, string>> = Object.freeze({
  now: "checked: a moment ago",
  earlier: "checked: earlier, so it may have changed since",
});

/** `checked` z odpowiedzi usługi: wyłącznie podane klucze i wartości z `TAILSCALE_CHECKED`. */
export function cleanChecked(raw: unknown, keys: string[]): Record<string, TailscaleChecked> {
  const out: Record<string, TailscaleChecked> = {};
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  for (const k of keys) {
    const v = (raw as Record<string, unknown>)[k];
    if (typeof v === "string" && (TAILSCALE_CHECKED as readonly string[]).includes(v)) out[k] = v as TailscaleChecked;
  }
  return out;
}

/** `modularos log`: czas, wołający, klucz i wartość (`personal` i `secret` jako `set`). */
export function renderLog(list: AgentOpsList, entries: AgentLogEntry[]): string {
  if (!entries.length) return "log: no changes by agents yet\n";
  return entries.map((e) => {
    if (e.key === "about.report") return `${e.at}: ${e.agent} sent report ${e.value || "(no number)"} ${e.result}`;
    const o = list.operations.find((x) => x.key === e.key);
    const v = o?.kind === "do" ? "" : `=${shownValue(o, e.value)}`;
    const why = e.result === "failed" ? ` (${e.cause ? LOG_CAUSE[e.cause] : "no reason recorded"})` : "";
    return `${e.at}: ${e.agent} ${e.key}${v} ${e.result}${why}`;
  }).join("\n") + "\n";
}

/** Przyczyna `failed` w wierszu `modularos log`: krótkie zdanie, to samo co w Settings › Agents. */
export const LOG_CAUSE: Readonly<Record<AgentCause, string>> = Object.freeze({
  "not-confirmed": "made, but modularOS could not confirm it, so it was undone",
  "apply-error": "modularOS hit an error, nothing changed",
  "keychain-waiting": "waiting for the person's answer in the macOS keychain window",
  "keychain-denied": "the macOS keychain said no, not on yet; it turns on once modularOS can read it",
  "service-refused": "the modularOS service did not accept it, nothing changed",
  "plugin-off": "its plugin is off, nothing changed",
  "not-available": "not available right now, nothing changed",
  "no-reading": "modularOS could not read the current setting, nothing changed",
  "deadline": "took too long, nothing changed",
  "no-link": "no invite link on the clipboard, nothing was sent",
  "not-ready": "Multiplayer is not ready on this Mac, nothing was sent",
});

/** Linie po zastosowanej paczce: `applied:` dla każdej pary i jedna linia `undo:` z poprzednimi wartościami.
 *  Para `personal` nie pokazuje wartości i nie wchodzi do `undo:`. */
export function renderApplied(list: AgentOpsList, changes: AgentChangePair[], before: Record<string, string>): string {
  const out: string[] = [];
  const undo: string[] = [];
  for (const c of changes) {
    const o = list.operations.find((x) => x.key === c.key);
    const personal = o?.value === "personal" || o?.value === "secret";
    out.push(personal ? `applied: ${c.key}` : `applied: ${c.key}=${c.value}`);
    const prev = before[c.key];
    if (!personal && prev !== undefined && prev !== c.value) undo.push(`${c.key}=${prev}`);
  }
  if (undo.length) out.push(`undo: modularos set ${undo.join(" ")}`);
  return out.join("\n") + "\n";
}
