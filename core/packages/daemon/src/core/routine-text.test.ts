/** WP1-E1 (spec D2 v2 R-a1, §10.1): czyste funkcje tekstu rutyn. Bez I/O, bez zegara, bez `claude`.
 *  Wartości „sekretów” w korpusie są syntetyczne (pasują do wzorców, niczego nie otwierają). */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { validCommanderPrompt } from "@mc/shared";
import {
  BUILTIN_COMMANDS,
  FP_LENGTH,
  HISTORY_TEXT_MAX_CHARS,
  MAX_PLACEHOLDERS,
  MODEL_TEXT_MAX_CHARS,
  PLACEHOLDER_VALUE_MAX_CHARS,
  TRIVIAL_STOPLIST,
  checkPlaceholders,
  clip,
  commandKind,
  fill,
  fingerprint,
  historyText,
  isTrivial,
  line,
  looksSecret,
  normalize,
  parsePlaceholders,
  redactForModel,
  sha1Hex,
  templateRev,
  validPlaceholderName,
  validPlaceholderValue,
} from "./routine-text";

const sha1 = (s: string) => createHash("sha1").update(s, "utf8").digest("hex");

// ── normalize / fingerprint ─────────────────────────────────────────────────────────────────

test("normalize: wielkość liter, spacje, polskie znaki i interpunkcja na brzegach nie zmieniają wyniku", () => {
  const base = normalize("Zrób przegląd zgłoszeń w Acme");
  assert.equal(base, "zrob przeglad zgloszen w acme");
  for (const v of ["  zrob   PRZEGLAD zgloszen\tw acme  ", "Zrób przegląd zgłoszeń w Acme.", "„Zrób przegląd zgłoszeń w Acme!”", "- zrób przegląd zgłoszeń w Acme…", "Ｚrób przegląd zgłoszeń w Acme"]) {
    assert.equal(normalize(v), base, v);
  }
  assert.equal(normalize("Wyślij zespołowi źródła"), "wyslij zespolowi zrodla");
  assert.equal(normalize(""), "");
});

test("normalize: daty (liczbowe i z nazwą miesiąca) → <d>, liczby → #", () => {
  const want = "raport za <d>";
  for (const v of ["Raport za 25.10.2026", "raport za 2026-11-02", "Raport za 3 listopada 2026", "raport za październik", "Raport za 25/10/2026", "raport za 1 March 2026", "raport za 12.10"]) {
    assert.equal(normalize(v), want, v);
  }
  assert.equal(normalize("w maju i w październiku"), "w <d> i w <d>");
  assert.equal(normalize("Wypisz zgłoszenia bez odpowiedzi od 14 dni"), "wypisz zgloszenia bez odpowiedzi od # dni");
  assert.equal(normalize("Wypisz zgłoszenia bez odpowiedzi od 30 dni"), normalize("Wypisz zgłoszenia bez odpowiedzi od 14 dni"));
  assert.equal(normalize("spotkanie o 14:30, sala 204"), "spotkanie o #:#, sala #");
  // „maj” jako miesiąc, ale nie wewnątrz słowa
  assert.equal(normalize("policz majątek"), "policz majatek");
});

test("normalize: ścieżki → <p>, URL-e → <u>; komenda na początku zostaje słowem", () => {
  for (const v of ["przeczytaj /Users/demo/Desktop/a/b.md", "przeczytaj ~/notes/c.ts", "przeczytaj ./x/y", "przeczytaj ../x", "przeczytaj src/core/x.ts", "przeczytaj a/b/c", "przeczytaj ~/x/y.", "przeczytaj ~"]) {
    assert.equal(normalize(v), "przeczytaj <p>", v);
  }
  // nawiasy wokół ścieżki w środku tekstu zostają; obcinane są tylko brzegi całego tekstu
  assert.equal(normalize("przeczytaj (~/x/y) teraz"), "przeczytaj (<p>) teraz");
  for (const v of ["streść https://example.com/methodology", "streść www.example.com/a?b=1", "streść https://x.y/z."]) {
    assert.equal(normalize(v), "stresc <u>", v);
  }
  assert.equal(normalize("streść (https://x.y/z) teraz"), "stresc (<u>) teraz");
  assert.equal(normalize("/daily-review"), "/daily-review");
  assert.equal(normalize("/Standup jutro"), "/standup jutro");
  assert.notEqual(normalize("/standup"), normalize("/daily-review"));
  assert.equal(normalize("zrób A i/lub B"), "zrob a i/lub b");
  assert.equal(normalize("użyj /standup dla /Users/x/y"), "uzyj /standup dla <p>");
});

test("fingerprint: sha1(normalize + \\0 + projectId), 12 hex; stabilny wobec wariantów, różny dla projektów", () => {
  const t = "Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia bez odpowiedzi od 14 dni";
  const fp = fingerprint(t, "p_9c1e7a20");
  assert.match(fp, /^[0-9a-f]{12}$/);
  assert.equal(fp.length, FP_LENGTH);
  assert.equal(fp, sha1(normalize(t) + "\u0000" + "p_9c1e7a20").slice(0, 12));
  assert.equal(fingerprint("zrob PRZEGLAD zgloszen w acme i wypisz zgłoszenia bez odpowiedzi od 30 dni.", "p_9c1e7a20"), fp);
  assert.notEqual(fingerprint(t, "p_00000000"), fp);
  assert.notEqual(fingerprint("Zrób przegląd zgłoszeń w Trello i wypisz zgłoszenia bez odpowiedzi od 14 dni", "p_9c1e7a20"), fp);
  // separator \0: sklejenie tekstu z identyfikatorem nie daje kolizji przesunięcia
  assert.notEqual(fingerprint("ab", "c"), fingerprint("a", "bc"));
});

// ── looksSecret: korpus 20 + 20 i przypadki kosztu ───────────────────────────────────────────

const POSITIVE: readonly string[] = [
  "użyj klucza sk-" + "ant-api03-Xy7Qw2Er5Ty8Ui1Op4As6Df9Gh3Jk0Lz do testu API",       // Anthropic
  "OpenAI: sk-Ab12Cd34Ef56Gh78Ij90Kl12Mn34 wklej do .env",                          // OpenAI (stary format)
  "nowy klucz sk-" + "proj-Q8wErT5yUi2oPa7sDf4gHj1kLz9xCv6bNm3QwErTy8 działa?",        // OpenAI sk-" + "proj- (przez regułę base64)
  "token GitHub gh" + "p_aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6 do CI",                   // GitHub ghp_
  "gh" + "o_16C7e42F292c6912E7710c838347Ae178B4a w nagłówku",                            // GitHub gho_
  "github" + "_pat_11AAAAAAA0xyzXYZ_abcdefghijklmnop wstaw do sekretów repo",            // GitHub PAT
  "bot Slacka: xo" + "xb-123456789012-1234567890123-AbCdEfGhIjKlMnOpQrStUvWx",            // Slack xoxb-
  "user token xo" + "xp-1111-2222-3333-abcd",                                            // Slack xoxp-
  "stary xo" + "xa-2-abc123 do usunięcia",                                               // Slack xoxa-
  "AWS AK" + "IAIOSFODNN7EXAMPLE i region eu-central-1",                                 // AWS access key id
  "AWS secret wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY w pliku credentials",         // AWS secret (base64 ze /)
  "-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA\n-----END RSA PRIVATE KEY-----", // PEM RSA
  "klucz SSH: -----BEGIN OPENSSH PRIVATE KEY----- b3BlbnNzaC1rZXk",                  // PEM OpenSSH
  "-----BEGIN PRIVATE KEY----- wklej do pliku",                                     // PEM PKCS#8
  "JWT eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc sprawdź", // JWT
  "hasło: Tajne123! do panelu",                                                     // hasło:
  "Haslo=qwerty12 do wifi w biurze",                                                // haslo=
  "DB password: hunter2hunter2",                                                    // password:
  "ustaw TOKEN = abcdef123456 w configu",                                           // token =
  "client secret: s3cr3tV4lu3 do OAuth",                                            // secret:
  "API-KEY: 8f2b1c9d7e do Acme API",                                                    // api-key:
  "klucz dGhpcyBpcyBhIHZlcnkgbG9uZyBzZWNyZXQgc3RyaW5nIDEyMw== zakoduj",            // base64 ≥40
];

const NEGATIVE: readonly string[] = [
  "Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia bez odpowiedzi od 14 dni",
  "Pokaż zmiany w commicie 3f2a9c1 i napisz podsumowanie",                          // skrót commita 7
  "zrób cherry-pick a1b2c3d4e5f6 na gałąź moduleone/v1",                           // skrót commita 12
  "porównaj 84b72dd z d7b040d i wypisz różnice",
  "Przeczytaj https://example.com/methodology i streść w 5 punktach"   ,           // krótki URL
  "otwórz https://github.com/example-org/widgets-app/pull/12 i zrób review",
  "sprawdź https://docs.google.com/document/d/1AbC2dEf/edit — ma 3 sekcje",
  "Napisz maila do Jana o spotkaniu 25.10 o 14:30, sala 204",
  "Policz zamówienia z października 2026 powyżej 1750 sztuk i zrób tabelę",
  "Zadzwoń do biura pod 600 000 000 i potwierdź spotkanie na 9:00",
  "Wygeneruj raport Q3 2026 dla 12 oddziałów i porównaj z 2025",
  "przeczytaj /Users/demo/Desktop/sample-project-workspace/docs/specs/contracts-v1.md i wypisz decyzje", // długa ścieżka
  "uporządkuj notes/q4-review/decisions.md według dat",
  "przejrzyj /Users/demo/Documents/notebook/2026-Q4/report-draft-v2 i streść",
  "napraw test_should_return_404_when_user_is_missing_in_db w routine-text.test.ts",
  "Hasło do wifi zmienię jutro, przypomnij mi o 18",                                // słowo bez separatora
  "Zaktualizuj secret w GitHub Actions i odpal workflow build.yml",
  "wyjaśnij, czym jest JWT (eyJ…) i prefiks AKIA w kluczach AWS",
  "-----BEGIN CERTIFICATE----- wklej certyfikat do pliku ca.pem",                   // nie klucz prywatny
  "porównaj wersje 2.1.303 i 2.1.310 Claude Code, zrób listę zmian",
  "dodaj zadanie task-1234567890abcdefghijk do listy",                              // „sk-” w środku słowa
  "token: abc",                                                                     // za krótka wartość
];

test("looksSecret: korpus 20+ dodatnich (Anthropic/OpenAI/GitHub/Slack/AWS, JWT, PEM, hasło: …, base64)", () => {
  assert.ok(POSITIVE.length >= 20);
  POSITIVE.forEach((t, i) => assert.equal(looksSecret(t), true, `dodatni #${i + 1}: ${t}`));
});

test("looksSecret: korpus 20+ ujemnych (polecenia PL z liczbami, skróty commitów 7–12, krótkie URL-e, długie ścieżki)", () => {
  assert.ok(NEGATIVE.length >= 20);
  NEGATIVE.forEach((t, i) => assert.equal(looksSecret(t), false, `ujemny #${i + 1}: ${t}`));
});

test("looksSecret: przypadki kosztu — pełne SHA-40 i URL z identyfikatorem ≥40 znaków dają true (koszt przyjęty w K0-25)", () => {
  // Koszt przyjęty w K0-25 („filtr sekretów bez zmian (koszt: pełne SHA odpadają)”): takie polecenia
  // nie trafiają do historii wcale. Test pilnuje, że to świadoma decyzja, a nie przypadek.
  const sha40 = sha1("commit");
  const sha256 = createHash("sha256").update("commit").digest("hex");
  const docId = "1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms";
  const shareTok = "Zm9vYmFyLWJhei1xdXV4LXRva2VuLTEyMzQ1Njc4OTA";
  assert.equal(sha40.length, 40);
  assert.ok(docId.length >= 40 && shareTok.length >= 40);
  const cost = [
    `pokaż git show ${sha40} i opisz zmianę`,
    `otwórz https://github.com/example/repo/commit/${sha40}`,
    `sprawdź sumę ${sha256} pliku DMG`,
    `przeczytaj https://docs.google.com/document/d/${docId}/edit i streść`,
    `pobierz https://example.com/share?t=${shareTok} na dysk`,
    `zobacz /Users/demo/Desktop/notatki/bardzo/dluga/sciezka/z/podkatalogami/${docId}`,
  ];
  cost.forEach((t, i) => assert.equal(looksSecret(t), true, `koszt #${i + 1}: ${t}`));
});

test("looksSecret: JWT liniowo = /eyJ[A-Za-z0-9_-]{20,}\\./ ze spec (granice 19/20 znaków, bez granicy słowa)", () => {
  const spec = /eyJ[A-Za-z0-9_-]{20,}\./;
  const cases = [
    `eyJ${"a".repeat(20)}.x`, `eyJ${"a".repeat(19)}.x`, `xeyJ${"b".repeat(25)}.`, `eyJ${"c".repeat(30)}`,
    `eyJeyJ${"d".repeat(17)}.`, `a eyJ${"e".repeat(10)} eyJ${"f".repeat(21)}.`, `eyJ${"g".repeat(10)}.eyJ${"h".repeat(5)}.`,
  ];
  for (const c of cases) assert.equal(looksSecret(c), spec.test(c), c);
});

test("czas liniowy: wejścia ~200 KB bez kwadratowych nawrotów (normalize, looksSecret, redactForModel, placeholdery, isTrivial)", () => {
  const n = 200_000;
  const inputs = [
    "!".repeat(n) + "a", "(".repeat(n) + "a", "a" + ".".repeat(n) + "b", "a.".repeat(n / 2), "eyJ".repeat(n / 3),
    "1 " + " ".repeat(n) + "x", "a".repeat(n) + "g", "aA1".repeat(n / 3), "{{" + " ".repeat(n) + "x", "token:a ".repeat(n / 8),
    "/" + "a".repeat(n), "x/".repeat(n / 2),
  ];
  const t0 = Date.now();
  for (const s of inputs) {
    normalize(s);
    looksSecret(s);
    redactForModel(s, { home: "/Users/demo" });
    parsePlaceholders(s);
    fill(s, {});
    isTrivial(s);
    commandKind(s);
    line(s, 60);
    historyText(s);
  }
  // Wariant kwadratowy dla n = 200 000 to ~10^10 kroków (minuty); liniowy mieści się w ułamku sekundy.
  assert.ok(Date.now() - t0 < 5_000, `${Date.now() - t0} ms`);
});

// ── isTrivial i komendy ─────────────────────────────────────────────────────────────────────

test("isTrivial: <12 znaków po trim albo cały tekst bez interpunkcji ze stoplisty", () => {
  assert.deepEqual([...TRIVIAL_STOPLIST], ["tak", "ok", "dalej", "kontynuuj", "continue", "yes", "go", "jedź", "popraw", "zrób to"]);
  for (const t of ["ok", "Tak!", "popraw błąd", "   dalej   ", "", "zrób to"]) assert.equal(isTrivial(t), true, t);
  for (const t of ["Kontynuuj!!!!!!", "  ZRÓB TO !!!!!!  ", "Continue......", "jedz.........", "OK 👍👍👍👍👍👍👍👍👍👍", "Popraw……………………"]) {
    assert.ok(Array.from(t.trim()).length >= 12, t);
    assert.equal(isTrivial(t), true, t);
  }
  for (const t of ["Napraw testy", "kontynuuj pracę nad raportem Q3", "tak, zrób przegląd zgłoszeń", "/daily-review"]) assert.equal(isTrivial(t), false, t);
});

test("commandKind: ! → shell, wbudowane / → builtin, /skill args → cmd, ścieżka i tekst → text", () => {
  assert.deepEqual(commandKind("!ls -la"), { kind: "shell", name: null });
  assert.deepEqual(commandKind("/model sonnet"), { kind: "builtin", name: "/model" });
  assert.deepEqual(commandKind("/Clear"), { kind: "builtin", name: "/clear" });
  assert.deepEqual(commandKind("  /help"), { kind: "builtin", name: "/help" });
  assert.deepEqual(commandKind("/daily-review"), { kind: "cmd", name: "/daily-review" });
  assert.deepEqual(commandKind("/standup jutro rano"), { kind: "cmd", name: "/standup" });
  assert.deepEqual(commandKind("/cloudflare:wrangler deploy"), { kind: "cmd", name: "/cloudflare:wrangler" });
  for (const t of ["/Users/demo/plik.md przeczytaj", "zrób przegląd /standup", "/", "//x", "/ model"]) assert.deepEqual(commandKind(t), { kind: "text", name: null }, t);
  for (const c of BUILTIN_COMMANDS) {
    assert.equal(commandKind(c).kind, "builtin", c);
    assert.equal(commandKind(`${c} argument`).kind, "builtin", c);
  }
});

test("BUILTIN_COMMANDS: dosłownie lista spec D2 v2 §3.2 pkt 8", () => {
  assert.deepEqual([...BUILTIN_COMMANDS], [
    "/model", "/clear", "/compact", "/config", "/login", "/logout", "/resume", "/cost", "/help", "/exit",
    "/status", "/permissions", "/hooks", "/mcp", "/memory", "/init", "/doctor", "/effort", "/agents",
    "/bashes", "/rewind", "/add-dir", "/ide", "/vim", "/theme", "/terminal-setup", "/upgrade", "/usage",
    "/context", "/export", "/review", "/security-review", "/statusline",
  ]);
  assert.ok(Object.isFrozen(BUILTIN_COMMANDS) && Object.isFrozen(TRIVIAL_STOPLIST));
});

// ── redactForModel ──────────────────────────────────────────────────────────────────────────

test("redactForModel: katalog domowy → ~, e-mail → <email>, ≥6 cyfr → <liczba>, ≤400 znaków", () => {
  assert.equal(redactForModel("przeczytaj /Users/demo/Desktop/x.md", { home: "/Users/demo" }), "przeczytaj ~/Desktop/x.md");
  assert.equal(redactForModel("przeczytaj /Users/demo/Desktop/x.md", { home: "/Users/demo/" }), "przeczytaj ~/Desktop/x.md");
  assert.equal(redactForModel("zobacz /Users/anna/Projects/a i /home/jan/x"), "zobacz ~/Projects/a i ~/x");
  assert.equal(redactForModel("file:///Users/demo/a.html"), "file://~/a.html");
  // granica nazwy katalogu: /Users/dem nie zjada „o” z /Users/demo
  assert.equal(redactForModel("cd /Users/demo/x", { home: "/Users/dem" }), "cd ~/x");
  assert.equal(redactForModel("/opt/demo/home/x", { home: "/opt/demo" }), "~/home/x");
  assert.equal(redactForModel("/Users/demo/home/x", { home: "/Users/demo" }), "~/home/x");
  // /Users w środku URL-a to nie katalog domowy
  assert.equal(redactForModel("https://example.com/Users/42/profile"), "https://example.com/Users/42/profile");
  assert.equal(redactForModel("napisz do jan.kowalski+test@acme.com.pl i anna@x.io"), "napisz do <email> i <email>");
  assert.equal(redactForModel("zamówienie 1234567 i kod 12345, tel. 600 000 000"), "zamówienie <liczba> i kod 12345, tel. 600 000 000");
  const long = redactForModel("a".repeat(1000));
  assert.equal(Array.from(long).length, MODEL_TEXT_MAX_CHARS);
  assert.ok(long.endsWith("…"));
  assert.equal(redactForModel("abcdef", { max: 4 }), "abc…");
  const mixed = redactForModel(`raport dla /Users/demo/Desktop/klienci/acme, NIP 1234567890, kontakt biuro@acme.pl`, { home: "/Users/demo" });
  assert.equal(mixed, "raport dla ~/Desktop/klienci/acme, NIP <liczba>, kontakt <email>");
  assert.ok(!mixed.includes("/Users/"));
});

// ── Placeholdery i fill ─────────────────────────────────────────────────────────────────────

test("validPlaceholderName: ^[a-z][a-z0-9_]{0,23}$", () => {
  for (const n of ["klient", "dni_2", "a", "a".repeat(24)]) assert.equal(validPlaceholderName(n), true, n);
  for (const n of ["a".repeat(25), "Klient", "1dni", "a-b", "", "_x", "ą", " klient", 7, null, undefined]) assert.equal(validPlaceholderName(n), false, String(n));
});

test("parsePlaceholders: poprawne nazwy bez powtórzeń w kolejności, złe osobno", () => {
  assert.deepEqual(parsePlaceholders("Raport dla {{klient}} za {{dni}} dni, znowu {{klient}}"), { names: ["klient", "dni"], invalid: [] });
  assert.deepEqual(parsePlaceholders("Zrób {{ klient }} i {{\tdni}}"), { names: ["klient", "dni"], invalid: [] });
  assert.deepEqual(parsePlaceholders("{{Klient}} i {{a-b}} i {{}} i {{1x}} i {{Klient}}"), { names: [], invalid: ["Klient", "a-b", "", "1x"] });
  assert.deepEqual(parsePlaceholders("bez placeholderów, {pojedyncze} i {{niedomknięte"), { names: [], invalid: [] });
  assert.deepEqual(parsePlaceholders("{{a\nb}}"), { names: [], invalid: [] });
});

test("checkPlaceholders: nieznany, nieużyty, zduplikowany, zła nazwa, limit 4", () => {
  const tpl = "Raport dla {{klient}} za {{dni}} dni";
  assert.deepEqual(checkPlaceholders(tpl, ["klient", "dni"]), { used: ["klient", "dni"], invalid: [], undeclared: [], unused: [], duplicates: [], ok: true });
  const unknown = checkPlaceholders(tpl, ["klient"]);
  assert.deepEqual([unknown.undeclared, unknown.ok], [["dni"], false]);
  const unused = checkPlaceholders(tpl, ["klient", "dni", "extra"]);
  assert.deepEqual([unused.unused, unused.ok], [["extra"], true]);
  const dup = checkPlaceholders(tpl, ["klient", "klient", "dni"]);
  assert.deepEqual([dup.duplicates, dup.ok], [["klient"], false]);
  const badDeclared = checkPlaceholders(tpl, ["klient", "dni", "Zly", 5]);
  assert.deepEqual([badDeclared.invalid, badDeclared.ok], [["Zly", "?"], false]);
  const badInTemplate = checkPlaceholders("Zrób {{Klient}}", []);
  assert.deepEqual([badInTemplate.invalid, badInTemplate.ok], [["Klient"], false]);
  const five = "{{a}} {{b}} {{c}} {{d}} {{e}}";
  assert.equal(checkPlaceholders(five, ["a", "b", "c", "d", "e"]).ok, false);
  assert.equal(checkPlaceholders("{{a}} {{b}} {{c}} {{d}}", ["a", "b", "c", "d"]).ok, true);
  assert.equal(MAX_PLACEHOLDERS, 4);
});

test("fill: podstawienie wszystkich wystąpień, wartości nieużyte pomijane, wynik przechodzi validCommanderPrompt", () => {
  const tpl = "Zrób przegląd zgłoszeń dla {{klient}} i wypisz zgłoszenia bez odpowiedzi od {{dni}} dni ({{klient}}).";
  const r = fill(tpl, { klient: "  ACME  ", dni: "14", nieuzyty: "x" });
  assert.deepEqual(r, { ok: true, text: "Zrób przegląd zgłoszeń dla ACME i wypisz zgłoszenia bez odpowiedzi od 14 dni (ACME)." });
  assert.ok(r.ok && validCommanderPrompt(r.text));
  assert.deepEqual(fill("Bez placeholderów.", {}), { ok: true, text: "Bez placeholderów." });
  const nullProto = Object.assign(Object.create(null) as Record<string, unknown>, { x: "1" });
  assert.deepEqual(fill("a {{x}}", nullProto), { ok: true, text: "a 1" });
  // Wypełniony prompt sprawdza wołający: wartość „/model” na początku szablonu daje prompt odrzucany przez validCommanderPrompt.
  const cmd = fill("{{polecenie}} teraz", { polecenie: "/model" });
  assert.ok(cmd.ok && !validCommanderPrompt(cmd.text));
});

test("fill: brak wartości, wartość z \\n i inne złe wartości, zła nazwa w szablonie", () => {
  const tpl = "Raport dla {{klient}} za {{dni}} dni";
  assert.deepEqual(fill(tpl, { klient: "ACME" }), { ok: false, error: "missing-value", name: "dni" });
  assert.deepEqual(fill("{{constructor}} i {{tostring}}", {}), { ok: false, error: "missing-value", name: "constructor" });
  for (const bad of ["ACME\nDROP", "a\tb", "", "   ", "x".repeat(PLACEHOLDER_VALUE_MAX_CHARS + 1), "abc‮def", "\u0007", 14, null]) {
    assert.deepEqual(fill(tpl, { klient: bad, dni: "14" }), { ok: false, error: "bad-value", name: "klient" }, JSON.stringify(bad));
  }
  assert.equal(fill(tpl, { klient: "x".repeat(PLACEHOLDER_VALUE_MAX_CHARS), dni: "1" }).ok, true);
  assert.equal(fill(tpl, { klient: "😀".repeat(PLACEHOLDER_VALUE_MAX_CHARS), dni: "1" }).ok, true);
  assert.deepEqual(fill("Zrób {{Klient}} dla {{dni}}", { Klient: "x", dni: "1" }), { ok: false, error: "bad-placeholder", name: "Klient" });
  assert.equal(validPlaceholderValue("ACME sp. z o.o."), true);
  assert.equal(validPlaceholderValue("a\nb"), false);
});

test("fill: podstawienie dosłowne i jednoprzebiegowe — wartość z {{x}} albo $& nie jest rozwijana", () => {
  assert.deepEqual(fill("A {{x}} B {{dni}}", { x: "$& {{dni}} $1 $$", dni: "7" }), { ok: true, text: "A $& {{dni}} $1 $$ B 7" });
});

// ── templateRev, sha1Hex, line, clip, historyText ───────────────────────────────────────────

test("templateRev: sha1(template).slice(0,12), stabilny, czuły na każdy znak", () => {
  const tpl = "Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia bez odpowiedzi od {{dni}} dni.";
  assert.equal(templateRev(tpl), templateRev(tpl));
  assert.equal(templateRev(tpl), sha1(tpl).slice(0, 12));
  assert.match(templateRev(tpl), /^[0-9a-f]{12}$/);
  assert.notEqual(templateRev(tpl), templateRev(tpl.replace("{{dni}}", "{{dni }}")));
  assert.notEqual(templateRev(tpl), templateRev(tpl + " "));
  assert.equal(sha1Hex("abc"), sha1("abc"));
});

test("line: jedna linia, znaki sterujące i kierunku tekstu → spacja, przycięcie z …", () => {
  assert.equal(line("  Przegląd\n\tzgłoszeń  Acme  ", 60), "Przegląd zgłoszeń Acme");
  assert.equal(line("a‮b\u0007c", 60), "a b c");
  const cut = line("a".repeat(70), 60);
  assert.equal(cut.length, 60);
  assert.ok(cut.endsWith("…"));
});

test("clip: punkty kodowe — bez rozcinania par surogatów", () => {
  assert.equal(clip("😀😀😀😀😀", 3), "😀😀…");
  assert.equal(clip("😀😀😀", 3), "😀😀😀");
  assert.equal(clip("abc", 3), "abc");
  assert.equal(clip("abcd", 1), "…");
  assert.equal(clip("abcd", 0), "");
});

test("historyText: \\n zostaje, inne znaki sterujące → spacja, trim, ≤1000 z …", () => {
  assert.equal(historyText("  a\tb\r\nc\u0007d e  "), "a b \nc d e");
  const long = historyText("x".repeat(1500));
  assert.equal(Array.from(long).length, HISTORY_TEXT_MAX_CHARS);
  assert.ok(long.endsWith("…"));
});
