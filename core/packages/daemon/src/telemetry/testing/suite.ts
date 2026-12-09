/** Zestaw testów schematu, trucizny, czyściciela i filtra linii jako czysta funkcja: zwraca listę porażek.
 *  Uruchamia go zwykły test (bez wyłączonych reguł: ma być pusto) i uprząż mutacyjna (każda wyłączona reguła
 *  ma dać co najmniej jedną porażkę). Sztuczne sekrety są składane w locie, żeby skaner publikacji nie widział
 *  całych kluczy. */
import { SCHEMA, LISTS } from "../schema";
import { validateEvent, poisonRule, hostVariants, type PoisonContext } from "../validate";
import { scrubString, scrubFrames, filterLogLine, filterLogTail, type ScrubContext } from "../scrub";

export const CTX: PoisonContext = { userNames: ["test"], hostNames: hostVariants("Jans MacBook Pro") };
export const SCRUB_CTX: ScrubContext = { home: "/Users/test", userNames: ["test"], hostNames: hostVariants("Jans MacBook Pro"), names: ["Atlas Projekt", "zebra-vault"] };

const UUID = "0f8e2a4c-1b3d-4e5f-8a9b-0c1d2e3f4a5b";
const TS = "2026-01-02T03:04:05.000Z";
const KNOWN_FN = LISTS.functionNames.find((n) => n.length >= 6)!;
const ev = (event: string, properties: Record<string, unknown>) => ({ event, distinct_id: UUID, timestamp: TS, properties });

/** Korpus trucizny (ok. 200 wartości): ścieżki, e-maile, hosty, adresy, długie zdania, sekrety, nazwy. */
export function poisonCorpus(): string[] {
  const rep = (n: number, s = "Ab3") => s.repeat(n);
  const base = [
    "/Users/test/Projects/atlas", "~/Documents/notes.md", "C:\\Users\\test\\x", "./relative/file.ts", "../up/secret.txt",
    "/private/var/folders/xy/T/sock", "/Volumes/Data/client", "jan.kowalski@example.com", "a+b@mail.example.org",
    "jans-macbook-pro.tail1a2b.ts.net", "box.tailnet-x.ts.net", "100.64.12.34", "192.168.1.10", "10.0.0.1", "fe80::1",
    "2001:db8::ff00:42:8329", "https://example.com/path?q=1", "http://127.0.0.1:47823/board?token=x", "ssh://git@host/repo",
    "Jans-MacBook-Pro", "Jans-MacBook-Pro.local", "test", "login test", "Please refactor the payment module now",
    "Maximum call stack size exceeded", "ENOENT: no such file or directory, open '/Users/test/a'", "word ".repeat(30),
    "key " + "sk-" + "ant-" + "api03-" + rep(10), "sk-" + "proj-" + rep(10), "gh" + "p_" + rep(12), "xo" + "xb-" + "1234-" + rep(5),
    "AK" + "IA" + "ABCDEFGHIJKLMNOP", "AI" + "za" + "Sy" + "A".repeat(33), "ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiIxIn0." + "abcDEF123_-xyz",
    "ph" + "x_" + rep(14), "ph" + "c_" + rep(14), "f3a9" + "c2b17e5d40a8b9c1d2e3f4a5b6c7d8e9f0a1b2c3", "KANAREK-N3-projekt", "Atlas Projekt",
  ];
  const out = new Set<string>(base);
  for (const b of base) { out.add(` ${b}`); out.add(`${b} `); out.add(`x${b}`); out.add(b.toUpperCase()); }
  return [...out];
}

function validEvents(): unknown[] {
  return [
    ev("app_launched", { first_launch: true, after_update: false, after_crash: false, launch_time: "lt_1s", has_notch: true, displays: 2, app_version: "1.0.0-beta.4", commit: "abc1234", channel: "stable", sample_rate: 1, $process_person_profile: false, $geoip_disable: true, schema_version: 1 }),
    ev("heartbeat_daily", { features_on: ["remote", "voice"], peers: 0, sessions_claude: "2_5", error_class_other: "0" }),
    ev("$exception", { origin: "route", error_class: "ENOENT", $exception_fingerprint: "0123456789abcdef", handled: true, status: 500, route_id: "api.agents", log_line: "lock.error",
      $exception_list: [{ type: "TypeError", value: "route", mechanism: { handled: true, synthetic: false }, stacktrace: { type: "raw", frames: [{ platform: "custom", lang: "javascript", function: KNOWN_FN, filename: "dockd.cjs", lineno: 10, colno: 2, in_app: true }] } }] }),
    ev("feedback_submitted", { kind: "problem", message: "It crashed when I opened the board at /Users/x", has_diagnostics: true, feedback_code: "MO-ABC234", linked_fingerprints: ["0123456789abcdef"], entry: "settings", linked_install: false,
      diagnostics: { versions: { app_version: "1.0.0", commit: "abc1234" }, service: { running: true, uptime: "gte_10m", last_update_class: "other" }, status: [{ id: "hooks", level: "ok" }], features: ["remote"],
        errors: [{ fingerprint: "0123456789abcdef", error_class: "Error", origin: "store", version: "1.0.0", at: TS }],
        log: [{ at: TS, name: "focus.close.skip", fields: { reason: "became-busy" } }, { at: TS, name: "lock.error", fields: { code: "ENOENT" } }] } }),
    ev("survey sent", { $survey_id: UUID, $survey_submission_id: UUID, $survey_completed: true, app_version: "1.0.0", [`$survey_response_${UUID.replace(/-/g, "")}`]: "good" }),
    ev("telemetry_id_reset", {}),
  ];
}

/** Przypadek: zdarzenie i reguła, która ma je odrzucić jako pierwsza. */
function typeCases(): [string, unknown, string][] {
  const exc = (item: Record<string, unknown>) => ev("$exception", { $exception_list: [item] });
  const fb = (diagnostics: Record<string, unknown>) => ev("feedback_submitted", { diagnostics });
  return [
    ["koperta: napis", "x", "type.envelope"],
    ["koperta: brak distinct_id", { event: "app_launched", properties: {} }, "type.envelope"],
    ["koperta: pole spoza koperty", { ...ev("app_launched", {}), ip: "1.2.3.4" }, "type.envelope"],
    ["nieznane zdarzenie", ev("project_opened", {}), "type.known_event"],
    ["nieznana właściwość", ev("app_launched", { cwd: "x" }), "type.known_property"],
    ["struktura: komunikat w $exception_list", exc({ type: "Error", message: "x" }), "type.shape"],
    ["struktura: za dużo ramek", exc({ stacktrace: { frames: Array.from({ length: 31 }, () => ({ function: KNOWN_FN })) } }), "type.shape"],
    ["bool jako napis", ev("app_launched", { first_launch: "true" }), "type.bool"],
    ["int poza zakresem", ev("app_launched", { displays: 7 }), "type.int"],
    ["int ułamek", ev("app_launched", { displays: 1.5 }), "type.int"],
    ["number poza zakresem", ev("app_launched", { sample_rate: 2 }), "type.number"],
    ["const", ev("app_launched", { $geoip_disable: false }), "type.const"],
    ["enum", ev("install_finished", { result: "maybe" }), "type.enum"],
    ["enum_set", ev("heartbeat_daily", { features_on: ["remote", "x"] }), "type.enum_set"],
    ["enum_set duplikat", ev("heartbeat_daily", { features_on: ["remote", "remote"] }), "type.enum_set"],
    ["przedział", ev("install_finished", { duration: "5s" }), "type.bucket"],
    ["version", ev("app_launched", { app_version: "v1" }), "type.pattern"],
    ["uuid wielkimi", ev("survey shown", { $survey_id: UUID.toUpperCase() }), "type.pattern"],
    ["pattern_set", ev("health_check_finished", { failed_rows: ["Bad Row"] }), "type.pattern_set"],
    ["pattern_set: krótkie słowo spoza zamkniętej listy", ev("health_check_finished", { failed_rows: ["hooks", "atlas"] }), "type.pattern_set"],
    ["route_id spoza listy", ev("$exception", { route_id: "api.atlas" }), "type.generated_list"],
    ["log_line spoza listy", ev("$exception", { log_line: "atlas.opened" }), "type.generated_list"],
    ["value = komunikat", exc({ value: "Maximum call stack size exceeded" }), "type.narrow_enum"],
    ["frame_file spoza listy", exc({ stacktrace: { frames: [{ filename: "secret.js" }] } }), "type.narrow_enum"],
    ["error_class spoza listy", ev("agent_started", { error_class: "AtlasProjektError" }), "type.generated_list"],
    ["frame_function spoza listy", exc({ stacktrace: { frames: [{ function: "computedAtlasName" }] } }), "type.generated_list"],
    ["user_text za długi", ev("feedback_submitted", { message: "a".repeat(4001) }), "type.text"],
    ["linia z nieznanym kluczem", fb({ log: [{ at: TS, name: "lock.error", fields: { path: 1 } }] }), "type.log_line"],
    ["linia z wartością spoza literałów", fb({ log: [{ at: TS, name: "focus.close.skip", fields: { reason: "atlas" } }] }), "type.log_line"],
    ["linia o nieznanej nazwie", fb({ log: [{ at: TS, name: "atlas.opened", fields: {} }] }), "type.log_line"],
  ];
}

/** Osobny zestaw na każdy typ wąski: wartości tuż za granicą wzorca (każda ma być odrzucona). */
export function narrowBoundaryCases(): [string, unknown][] {
  const exc = (item: Record<string, unknown>) => ev("$exception", { $exception_list: [item] });
  const frame = (f: Record<string, unknown>) => exc({ stacktrace: { frames: [f] } });
  return [
    ...["1.2.3.4", "1.2 ", "v1.2", "1.2.3-Beta.1", "1.2.3-beta", "1.2.3-beta.1x", "1." + "2".repeat(30)].map((v): [string, unknown] => [`version ${v}`, ev("app_launched", { app_version: v })]),
    ...[UUID.toUpperCase(), UUID.replace(/-/g, ""), UUID + "0", "test"].map((v): [string, unknown] => [`uuid ${v}`, ev("survey shown", { $survey_id: v })]),
    ["distinct_id nie uuid", { ...ev("app_launched", {}), distinct_id: "test@example.com" }],
    ...["abc12", "ABCDEF1", "abcdef1234567", "abcdefg"].map((v): [string, unknown] => [`short_sha ${v}`, ev("app_launched", { commit: v })]),
    ...["0123456789abcde", "0123456789abcdef0", "0123456789ABCDEF"].map((v): [string, unknown] => [`fingerprint ${v}`, ev("$exception", { $exception_fingerprint: v })]),
    ...["MO-ABC1EF", "MO-ABCDEI", "mo-abc234", "MO-ABC2345"].map((v): [string, unknown] => [`report_code ${v}`, ev("feedback_submitted", { feedback_code: v })]),
    ["timestamp bez strefy", { ...ev("app_launched", {}), timestamp: "2026-01-02T03:04:05" }],
    ...["Error message here", "KANAREK-N12-klasa", "other_thing"].map((v): [string, unknown] => [`error_class ${v}`, ev("agent_started", { error_class: v })]),
    ["exception_value = komunikat", exc({ value: "ENOENT: no such file" })],
    ["frame_function ze spacją", frame({ function: `${KNOWN_FN} x` })],
    ["frame_function spoza listy (klucz wyliczany)", frame({ function: "KANAREK_N3_projekt" })],
    ["frame_function za długa", frame({ function: Array(12).fill(KNOWN_FN).join(".") })],
    ["frame_file ścieżką", frame({ filename: "/Users/test/x/dockd.cjs" })],
    ["status_row_id wielkimi", ev("feedback_submitted", { diagnostics: { status: [{ id: "Hooks", level: "ok" }] } })],
    ["status_row_set ze spacją", ev("health_check_finished", { failed_rows: ["has space"] })],
    ["status_row_set słowo spoza listy", ev("health_check_finished", { failed_rows: ["zebra"] })],
    ...["/api/agents", "api.agents?x=1", "API.AGENTS", "api.KANAREK"].map((v): [string, unknown] => [`route_id ${v}`, ev("$exception", { route_id: v })]),
    ...["lock error", "KANAREK.error", "lock.error.x"].map((v): [string, unknown] => [`log_line_name ${v}`, ev("$exception", { log_line: v })]),
    ["user_text nie napis", ev("feedback_submitted", { message: 12 })],
    ["log_line_filtered z nieznanym kluczem", ev("feedback_submitted", { diagnostics: { log: [{ at: TS, name: "lock.error", fields: { cwd: "<hidden>" } }] } })],
  ];
}

function poisonCases(): [string, string, string | null, { narrow?: string; spacedName?: boolean }?][] {
  return [
    ["schemat adresu", "a://b", "poison.scheme"],
    ["tailnet", "box.tail1a2b.ts.net", "poison.tailnet"],
    ["e-mail", "a.b@c.de", "poison.email"],
    ["ipv4", "100.64.0.1", "poison.ipv4"],
    ["ipv6", "fe80::1", "poison.ipv6"],
    ["login", "test", "poison.user"],
    ["nazwa komputera", "Jans-MacBook-Pro", "poison.host"],
    ["ukośnik", "a/b", "poison.slash"],
    ["ukośnik wsteczny", "a\\b", "poison.backslash"],
    ["tylda", "~x", "poison.tilde"],
    ["małpa", "a@b", "poison.at"],
    ["spacja", "a b", "poison.space"],
    ["długi tekst", "x".repeat(81), "poison.long"],
    ["sekret", "AK" + "IA" + "ABCDEFGHIJKLMNOP", "poison.secret"],
    ["entropia", "aB3dE5gH7jK9mN1pQ3rS", "poison.entropy"],
    ["sztywny wzorzec bez entropii", "0f8e2a4c1b3d4e5f8a9b", null, { narrow: "uuid" }],
    ["nazwa ankiety ze spacją", "survey sent", null, { spacedName: true }],
    ["czas nie jest ipv6", TS, null, { narrow: "timestamp" }],
  ];
}

function scrubCases(): [string, string, (out: string) => boolean][] {
  return [
    ["sekret", "key " + "sk-" + "ant-" + "api03-" + "Ab3".repeat(10), (o) => o === "key [redacted:anthropic-key]"],
    ["e-mail", "mail jan.k@example.com", (o) => !o.includes("@example.com")],
    ["adres URL", "see https://example.com/a?b=1 now", (o) => o === "see <url> now"],
    ["katalog domowy", "/Users/test", (o) => o === "~"],
    ["ścieżka", "open /opt/data/file.txt failed", (o) => o === "open <path> failed"],
    ["ścieżka w domu", "/Users/test/Projects/atlas", (o) => o === "<path>"],
    ["login", "login test denied", (o) => o === "login <user> denied"],
    ["tailnet", "mac.tail1a2b.ts.net", (o) => o === "<tailnet-host>"],
    ["ipv4", "peer 100.64.0.7 down", (o) => o === "peer <ip> down"],
    ["ipv6", "peer fe80::1 down", (o) => o === "peer <ip> down"],
    ["nazwa komputera", "on Jans-MacBook-Pro today", (o) => o === "on <host> today"],
    ["słownik nazw", "project Atlas Projekt done", (o) => o === "project <name> done"],
    ["obcięcie", "a".repeat(9000), (o) => o.length === 8192],
  ];
}

const KAN = (k: string) => `KANAREK-T1-${k}`;

/** Wszystkie przypadki; zwraca porażki (pusta lista = zielono). */
export function runSuite(disabled: ReadonlySet<string> = new Set()): string[] {
  const fails: string[] = [];
  const v = (e: unknown) => validateEvent(e, { ctx: CTX, disabled });

  for (const e of validEvents()) { const r = v(e); if (!r.ok) fails.push(`poprawne zdarzenie odrzucone: ${(e as { event: string }).event} ${r.rule} ${r.path}`); }
  for (const [name, e, rule] of typeCases()) { const r = v(e); if (r.ok || r.rule !== rule) fails.push(`typ: ${name}: oczekiwano ${rule}, jest ${r.ok ? "ok" : r.rule}`); }
  for (const [name, e] of narrowBoundaryCases()) if (v(e).ok) fails.push(`typ wąski przepuścił: ${name}`);
  for (const [name, s, rule, o] of poisonCases()) {
    const got = poisonRule(s, { ctx: CTX, disabled, ...o });
    if (got !== rule) fails.push(`trucizna: ${name}: oczekiwano ${rule}, jest ${got}`);
  }
  const corpus = poisonCorpus();
  for (const def of SCHEMA.events) {
    for (const prop of [...Object.keys(def.properties), ...Object.keys(SCHEMA.common)]) {
      if (prop === "message") continue;
      for (const p of corpus) if (v(ev(def.name, { [prop]: p })).ok) { fails.push(`korpus przeszedł: ${def.name}.${prop} = ${p.slice(0, 30)}`); break; }
    }
  }
  for (const p of corpus) if (!p.includes("KANAREK") && !/atlas/i.test(p) && poisonRule(p, { ctx: CTX, disabled }) === null) fails.push(`warstwa trucizny przepuściła: ${p.slice(0, 30)}`);

  for (const [name, input, ok] of scrubCases()) { const o = scrubString(input, SCRUB_CTX, disabled); if (!ok(o)) fails.push(`czyściciel: ${name}: ${o.slice(0, 60)}`); }

  const fr = scrubFrames([
    { function: "KANAREK_N3_projekt", filename: "/Users/test/proj/dockd.cjs", lineno: 12, colno: 3 },
    { function: Array(12).fill(KNOWN_FN).join("."), filename: "http://127.0.0.1:1/board.js?token=" + KAN("url"), lineno: "12" as unknown as number },
    { function: `async ${KNOWN_FN}`, filename: "/x/secret.js", lineno: -1 },
    ...Array.from({ length: 40 }, () => ({ function: KNOWN_FN, filename: "dockd.cjs" })),
  ], "javascript", disabled);
  if (fr.length !== 30) fails.push(`ramki: limit ${fr.length}`);
  if (fr[0]?.function !== "<fn>") fails.push("ramki: funkcja spoza listy przeszła");
  if (fr[1]?.function !== "<fn>") fails.push("ramki: funkcja ponad 80 znaków przeszła");
  if (fr[2]?.function !== KNOWN_FN) fails.push("ramki: znana funkcja zgubiona");
  if (fr[0]?.filename !== "dockd.cjs" || fr[1]?.filename !== "board.js" || fr[2]?.filename !== "other") fails.push("ramki: plik");
  if (fr[0]?.lineno !== 12 || fr[1]?.lineno !== undefined || fr[2]?.lineno !== undefined || fr[0]?.in_app !== true) fails.push("ramki: liczby");
  if (JSON.stringify(fr).includes("KANAREK")) fails.push("ramki: kanarek wyszedł");

  const L = (rest: string) => `${TS} ${rest}`;
  const line = (rest: string) => filterLogLine(L(rest), disabled);
  const eq = (name: string, got: unknown, want: unknown) => { if (JSON.stringify(got) !== JSON.stringify(want)) fails.push(`linia: ${name}: ${JSON.stringify(got)}`); };
  eq("null", line("lock.busy holder=-")?.fields, { holder: null });
  eq("liczba", line("lock.busy holder=123")?.fields, { holder: 123 });
  eq("bool", line("lock.busy holder=true")?.fields, { holder: true });
  eq("literał", line("focus.close.skip reason=became-busy")?.fields, { reason: "became-busy" });
  eq("wersja", line("daemon.start version=1.2.3")?.fields, { version: "1.2.3" });
  eq("klasa błędu", line("lock.error code=ENOENT")?.fields, { code: "ENOENT" });
  eq("nieznana linia", line(`atlas.opened name=${KAN("x")}`), null);
  eq("nieznany klucz", line(`lock.error code=ENOENT cwd=${KAN("cwd")}`)?.fields, { code: "ENOENT" });
  eq("wartość dynamiczna", line(`daemon.start custom=${KAN("custom")}`)?.fields, { custom: "<hidden>" });
  const canary = filterLogTail([
    L(`focus.close.skip reason=${KAN("reason")}`), L(`console.warn tag=${KAN("tag")}`), L(`secrets.request state=${KAN("state")}`),
    L(`terminal-app.failure error=${KAN("error")}`), L(`focus.close.skip reason=Atlas_Projekt`),
  ], SCRUB_CTX, disabled);
  if (canary.length !== 5) fails.push(`linia: kanarki: ${canary.length} linii`);
  if (JSON.stringify(canary).includes("KANAREK")) fails.push("linia: kanarek w reason/tag/state/error wyszedł");
  if (!canary.every((c) => Object.values(c.fields).every((x) => x === "<hidden>"))) fails.push("linia: kanarek nie stał się <hidden>");
  for (const c of canary) { const r = v(ev("feedback_submitted", { diagnostics: { log: [c] } })); if (!r.ok) fails.push(`linia po filtrze odrzucona: ${r.rule}`); }
  return fails;
}
