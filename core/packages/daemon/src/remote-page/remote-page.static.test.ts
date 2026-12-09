/** WP-REMOTE 2B (plan §4 CSP, §8, §9): testy statyczne plików strony telefonu — bez przeglądarki.
 *  Przebieg w headless Chrome: `node src/remote-page/testing/t-remote-page.mjs`. */
import { test } from "node:test";
import assert from "node:assert/strict";
import { Script } from "node:vm";
import { getRemoteAsset, REMOTE_PAGE_BUILD, REMOTE_PAGE_PATHS } from "./index";

const EXPECTED: Record<string, string> = {
  "/r/": "text/html; charset=utf-8",
  "/r/app.css": "text/css; charset=utf-8",
  "/r/app.js": "text/javascript; charset=utf-8",
  "/r/glauka.js": "text/javascript; charset=utf-8",
  "/r/sw.js": "text/javascript; charset=utf-8",
  "/r/manifest.webmanifest": "application/manifest+json; charset=utf-8",
  "/r/icon-180.png": "image/png",
  "/r/icon-192.png": "image/png",
  "/r/icon-512.png": "image/png",
  "/r/inter-tight.ttf": "font/ttf",
};

const asText = (p: string): string => getRemoteAsset(p)!.body.toString("utf8");

test("getRemoteAsset: każda ścieżka strony z poprawnym Content-Type i etag; inne = null", () => {
  assert.deepEqual([...REMOTE_PAGE_PATHS].sort(), Object.keys(EXPECTED).sort());
  const etags = new Set<string>();
  for (const [path, type] of Object.entries(EXPECTED)) {
    const a = getRemoteAsset(path);
    assert.ok(a, path);
    assert.equal(a.contentType, type, path);
    assert.ok(a.body.length > 0, path);
    assert.match(a.etag, /^"[A-Za-z0-9_-]{16}"$/, path);
    etags.add(a.etag);
  }
  assert.equal(etags.size, Object.keys(EXPECTED).length, "etag = skrót treści, różny dla różnych plików");
  for (const p of ["/r", "/r/index.html", "/r/app.js.txt", "/r/../r/app.js", "/r/%61pp.js", "/r/api/hello", "/", "/r/files/app.js.txt", "/r/icon-1.png"]) {
    assert.equal(getRemoteAsset(p), null, p);
  }
  assert.match(REMOTE_PAGE_BUILD, /^[0-9a-f]{12}$/);
});

test("HTML: zero skryptów i stylów w treści, zero atrybutów style= i on*= (CSP plan §4)", () => {
  const html = asText("/r/");
  for (const m of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)) {
    assert.match(m[1], /\bsrc=/, "skrypt tylko z src");
    assert.equal(m[2].trim(), "", "skrypt bez treści");
  }
  assert.doesNotMatch(html, /<style\b/i);
  assert.doesNotMatch(html, /\sstyle\s*=/i);
  assert.doesNotMatch(html, /\son[a-z]+\s*=/i);
  assert.match(html, /viewport-fit=cover/);
  assert.match(html, /rel="apple-touch-icon" href="icon-180.png"/);
  assert.match(html, /rel="manifest" href="manifest.webmanifest"/);
  assert.match(html, /apple-mobile-web-app-capable/);
});

test("żaden plik tekstowy nie odwołuje się do obcych hostów", () => {
  for (const p of ["/r/", "/r/app.css", "/r/app.js", "/r/glauka.js", "/r/sw.js", "/r/manifest.webmanifest"]) {
    // TELEFON-K1: znaki i sowa to obrazy data: SVG w CSS; ich `xmlns` to nazwa przestrzeni, nie żądanie — tylko ten jeden napis.
    const t = asText(p).split("http://www.w3.org/2000/svg").join("");
    const urls = [...t.matchAll(/https?:\/\/[^\s"'`)<>]+/g)].map((m) => m[0]);
    assert.deepEqual(urls, [], p);
    assert.doesNotMatch(t, /\/\/[a-z0-9.-]+\.(?:com|net|org|io|dev|app)\b/i, p);
    assert.doesNotMatch(t, /@import/i, p);
  }
});

test("app.js i glauka.js parsują się, bez eval / new Function / innerHTML / setAttribute('style'); sw.js parsuje się", () => {
  for (const name of ["app.js", "glauka.js"]) {
    const js = asText(`/r/${name}`);
    assert.doesNotThrow(() => new Script(js, { filename: name }));
    assert.doesNotMatch(js, /\beval\s*\(/, name);
    assert.doesNotMatch(js, /new\s+Function\b/, name);
    assert.doesNotMatch(js, /\b(?:innerHTML|outerHTML|insertAdjacentHTML)\b/, name);
    assert.doesNotMatch(js, /document\.write/, name);
    assert.doesNotMatch(js, /setAttribute\(\s*["']style/, name);
    assert.doesNotMatch(js, /setTimeout\(\s*["'`]/, name);
  }
  assert.doesNotThrow(() => new Script(asText("/r/sw.js"), { filename: "sw.js" }));
  assert.match(asText("/r/app.js"), /function call\(kind, body/);
  // Glauka ładuje się przed app.js (oba `defer`, kolejność wykonania = kolejność w HTML).
  const html = asText("/r/");
  assert.ok(html.indexOf('src="glauka.js"') >= 0 && html.indexOf('src="glauka.js"') < html.indexOf('src="app.js"'));
});

test("manifest: start_url i scope /r/, standalone, kolory #000000, ikony 192 i 512", () => {
  const m = JSON.parse(asText("/r/manifest.webmanifest"));
  assert.equal(m.start_url, "/r/");
  assert.equal(m.scope, "/r/");
  assert.equal(m.display, "standalone");
  assert.equal(m.background_color, "#000000");
  assert.equal(m.theme_color, "#000000");
  assert.equal(m.name, "modularOS");
  const sizes = m.icons.map((i: { sizes: string }) => i.sizes).sort();
  assert.deepEqual(sizes, ["192x192", "512x512"]);
  for (const i of m.icons) assert.ok(getRemoteAsset(`/r/${i.src}`), i.src);
});

test("PNG: deklarowane wymiary z nagłówka IHDR", () => {
  for (const s of [180, 192, 512]) {
    const b = getRemoteAsset(`/r/icon-${s}.png`)!.body;
    assert.deepEqual([...b.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
    assert.equal(b.toString("ascii", 12, 16), "IHDR");
    assert.equal(b.readUInt32BE(16), s, `szerokość icon-${s}`);
    assert.equal(b.readUInt32BE(20), s, `wysokość icon-${s}`);
  }
});

/** Kody błędów z planu: §4 (furtka), §6 (logowanie), §7 (koperta), §8.2 (rodzaje). */
const CODES = [
  "wrong-host", "bad-origin", "unsupported-media-type", "too-large", "not-tailnet", "rate-limited",
  "bad-request", "bad-proof", "nonce-expired", "bad-credentials", "no-password", "locked", "busy", "device-revoked", "too-many-devices", "no-passkey",
  "bad-envelope", "unsupported-enc", "wrong-mac", "unknown-device", "bad-signature", "clock-skew", "replay", "no-session", "unknown-kind",
  "unknown", "changed", "not-waiting", "plan-in-terminal", "not-a-question", "multi-part", "bad-option", "bad-answer", "not-multi",
  "truncated", "pending-question", "cant-reach", "queue-full", "bad-text", "too-long", "multiline-unsupported", "already-sent",
  "not-working", "no-terminal", "host-error", "too-many", "bad-credential", "push-off", "bad-endpoint", "no-subscription", "push-failed",
  "unavailable", "internal",
  // TELEFON-K1 (kontrakt §7)
  "transcript-unavailable", "cursor-stale", "unknown-item", "masked",
  // Etap I (kontrakt §9): Hide, Close, „Close all done”, Undo
  "needs-confirm", "no-process", "unsupported", "already-closing", "nothing-to-close", "too-late", "followed", "working", "needs-you", "cant-hide",
];
/** Powody z planu §8.5 z własnym zdaniem (reszta = „Can’t reach this agent right now.” + kod). */
const REASONS = ["not-idle", "pending", "unstable", "busy", "rate-limited", "stale-cli", "not-ready", "draft", "unsupported",
  "unsupported-terminal", "no-session", "terminal-app-disabled", "too-long", "multiline-unsupported", "not-submitted"];

function table(js: string, start: string, end: string): Set<string> {
  const a = js.indexOf(start), b = js.indexOf(end);
  assert.ok(a >= 0 && b > a, `${start}…${end}`);
  return new Set([...js.slice(a, b).matchAll(/"([a-z0-9-]+)":/g)].map((m) => m[1]));
}

test("tabela tekstów zawiera każdy kod błędu z planu §4, §6–§8 i każdy powód z §8.5", () => {
  const js = asText("/r/app.js");
  const errors = table(js, "/*ERRORS*/", "/*END-ERRORS*/");
  for (const c of CODES) assert.ok(errors.has(c), `brak tekstu dla kodu ${c}`);
  const reasons = table(js, "/*REASONS*/", "/*END-REASONS*/");
  for (const r of REASONS) assert.ok(reasons.has(r), `brak zdania dla powodu ${r}`);
  assert.match(js, /Codex doesn’t take prompts from outside yet\./);
  assert.match(js, /Too long to review here\. Answer this one on your Mac\./);
  assert.match(js, /Showing the last known state\./);
});

test("CSS: tylko tokeny produktu, bez błękitów, gradientów i lewych pasków akcentu; pola ≥ 16 px, reszta ≥ 13 px", () => {
  const css = asText("/r/app.css");
  for (const t of ["--mo-shell: #000", "--mo-screen: #141312", "--mo-line: #2a2825", "--mo-tx: #f2ece5", "--mo-tx2: #b9b1a8", "--mo-dim: #948e86",
    "--mo-work: #eb670f", "--mo-wait: #f3bb52", "--mo-done: #78c985", "--mo-err: #f26b5e"]) assert.ok(css.includes(t), t);
  assert.doesNotMatch(css, /gradient\(/);
  assert.doesNotMatch(css, /border-left\s*:/);
  assert.doesNotMatch(css, /box-shadow:\s*-?\d+px\s+\d+px\s+\d+px/, "bez cieni-ozdobników (tylko inset)");
  const colors = new Set([...css.matchAll(/#[0-9a-f]{3,6}\b/gi)].map((m) => m[0].toLowerCase()));
  for (const c of colors) {
    const h = c.length === 4 ? c.slice(1).split("").map((x) => x + x).join("") : c.slice(1);
    const [r, g, b] = [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
    assert.ok(!(b > r + 24 && b > g), `błękit ${c}`);
  }
  // TELEFON-K1 (plan §3.2): dane w kroju o stałej szerokości mają 13 px przy kontraście ≥ 4,7:1; pola wpisywania ≥ 16 px (iOS nie powiększa).
  for (const m of css.matchAll(/font(?:-size)?:[^;]*?(\d+)px/g)) assert.ok(Number(m[1]) >= 13, `czcionka ${m[0]}`);
  for (const sel of [".field", ".input"]) {
    const rule = new RegExp(`(?:^|\\n)\\${sel} \\{([^}]*)\\}`).exec(css);
    assert.ok(rule, `reguła ${sel}`);
    const px = /font(?:-size)?:[^;]*?(\d+)px/.exec(rule[1]);
    assert.ok(px && Number(px[1]) >= 16, `pole ${sel} ≥ 16 px`);
  }
  assert.match(css, /100dvh/);
  assert.match(css, /env\(safe-area-inset-top\)/);
});

test("TELEFON-K1: zgoda zwykłym przyciskiem, Codex bez transkryptu, „Soon” w arkuszu plusa", () => {
  const js = asText("/r/app.js");
  assert.doesNotMatch(js, /HOLD_MS/);
  assert.doesNotMatch(js, /Hold to allow/);
  assert.doesNotMatch(js, /wireHold|holdHint/);
  assert.match(js, /Transcript isn’t available for Codex yet\./);
  assert.match(js, /"Soon"/);
  assert.match(js, /ARM_MS = 600/);
});

/** Zdanie startowe (kontrakt §2.4): czysta funkcja z app.js, wyjęta między znacznikami i uruchomiona w vm. */
test("TELEFON-K1: sentence(state) — 12 przypadków z tabeli kontraktu", () => {
  const js = asText("/r/app.js");
  const a = js.indexOf("/*SENTENCE*/"), b = js.indexOf("/*END-SENTENCE*/");
  assert.ok(a >= 0 && b > a);
  const sentence = new Script(`(function(){${js.slice(a, b)}; return sentence; })()`).runInNewContext({ Date }) as
    (st: unknown, link: string, last?: number) => { text: string; sub: string | null };
  const ag = (group: string, name = "Agent") => ({ group, name });
  const at = new Date(2026, 10, 17, 16, 51).getTime();
  const cases: Array<[unknown, string, number | undefined, string, string | null]> = [
    [{ agents: [] }, "online", undefined, "No agents are running.", null],
    [{ agents: [ag("idle")] }, "online", undefined, "All quiet.", null],
    [{ agents: [ag("done"), ag("done"), ag("idle")] }, "online", undefined, "All quiet.", "2 done"],
    [{ agents: [ag("working"), ag("done")] }, "online", undefined, "All quiet. One is working.", null],
    [{ agents: [ag("working"), ag("working"), ag("done")] }, "online", undefined, "All quiet. Two are working.", null],
    [{ agents: [ag("needs", "Docs"), ag("working"), ag("working"), ag("done")] }, "online", undefined, "Docs is waiting for you.", "2 working · 1 done"],
    [{ agents: [ag("needs", "A very long agent name over 24")] }, "online", undefined, "One is waiting for you.", null],
    [{ agents: [ag("needs", "Docs"), ag("needs", "Landing"), ag("working")] }, "online", undefined, "Two are waiting for you.", "1 working"],
    [{ agents: Array.from({ length: 12 }, () => ag("needs")) }, "online", undefined, "Twelve are waiting for you.", null],
    [{ agents: Array.from({ length: 13 }, () => ag("needs")) }, "online", undefined, "13 are waiting for you.", null],
    [{ agents: [ag("needs"), ag("needs"), ag("working")] }, "asleep", at, "Two were waiting at 16:51.", null],
    [{ agents: [ag("working")] }, "offline", at, "All was quiet at 16:51.", null],
  ];
  for (const [st, link, last, text, sub] of cases) {
    const r = sentence(st, link, last);
    assert.equal(r.text, text, JSON.stringify(st));
    assert.equal(r.sub, sub, `linia pod zdaniem: ${text}`);
  }
});

/** Prośba od osoby (Multiplayer): czysta funkcja zdania z app.js, wyjęta między znacznikami i uruchomiona w vm. */
test("osoba: peopleLine — zdanie, „Answer on your Mac.”, czas do wygaśnięcia; bez przycisków i bez żadnego wywołania", () => {
  const js = asText("/r/app.js");
  const a = js.indexOf("/*PEOPLE*/"), b = js.indexOf("/*END-PEOPLE*/");
  assert.ok(a >= 0 && b > a);
  const block = js.slice(a, b);
  assert.doesNotMatch(block, /\bcall\(|button\(|fetch\(|"allow"|"decline"|"answer"/, "blok osoby niczego nie rozstrzyga");
  const peopleLine = new Script(`(function(){${block}; return peopleLine; })()`).runInNewContext({}) as
    (st: unknown, now: number) => { text: string; sub: string; expires: string } | null;
  const T = 1_000_000;
  const p = (over: Record<string, unknown>) => ({ peerId: "peer_00000000000000a1", name: "Nora", kind: "agent", expiresAt: T + 9 * 60_000 - 1, ...over });
  assert.equal(peopleLine({ agents: [] }, T), null);
  assert.equal(peopleLine({ people: [] }, T), null);
  assert.deepEqual({ ...peopleLine({ people: [p({})] }, T) }, { text: "Nora asks your agent.", sub: "Answer on your Mac.", expires: "expires in 9 min", left: 9 * 60_000 - 1 });
  assert.equal(peopleLine({ people: [p({ kind: "question" })] }, T)!.text, "Nora asks you.");
  assert.equal(peopleLine({ people: [p({ name: "" })] }, T)!.text, "Someone asks your agent.");
  assert.equal(peopleLine({ people: [p({ expiresAt: T + 1 })] }, T)!.expires, "expires in 1 min");
  assert.equal(peopleLine({ people: [p({ expiresAt: T })] }, T), null, "wygasła: strona wraca do zwykłego widoku");
  assert.equal(peopleLine({ people: [p({ kind: "review" }), p({ name: "Sam", kind: "question" })] }, T)!.text, "Sam asks you.");
});

test("osoba: renderHome pokazuje zdanie osoby tylko przy świeżym stanie; świeży stan zdejmuje powiadomienia o osobach, które już nie czekają", () => {
  const js = asText("/r/app.js");
  assert.match(js, /var pl = st && online\(\) \? peopleLine\(st, now\(\) \+ S\.skew\) : null;/);
  assert.match(js, /S\.state = b\.state; kset\("state", b\.state\);\s+withdrawPeerNotices\(b\.state\);/);
  assert.match(js, /t\.indexOf\("peer-"\) === 0 && !keep\[t\]\) n\.close\(\)/);
});

/** Service worker w vm: powiadomienie osoby ma tag pary, stuknięcie otwiera /r/, `open` zdejmuje powiadomienia par, od których nic nie czeka. */
test("sw.js: prośba od osoby — tag pary, bez agenta; wycofanie powiadomień par spoza `open`", async () => {
  const handlers: Record<string, (e: any) => void> = {};
  const shown: { title: string; opts: any }[] = [];
  const notices: { tag: string; closed: boolean; close(): void }[] = [];
  const notice = (tag: string) => { const n = { tag, closed: false, close() { n.closed = true; } }; notices.push(n); return n; };
  const self: any = {
    addEventListener: (k: string, f: (e: any) => void) => { handlers[k] = f; },
    registration: {
      showNotification: async (title: string, opts: any) => { shown.push({ title, opts }); notice(opts.tag); },
      getNotifications: async () => notices.filter((n) => !n.closed),
    },
    location: { origin: "https://mac.example.test" },
  };
  new Script(asText("/r/sw.js")).runInNewContext({ self, URL, Promise });
  const push = async (d: unknown) => { let p: Promise<unknown> = Promise.resolve(); handlers.push({ data: { json: () => d }, waitUntil: (x: Promise<unknown>) => { p = x; } }); await p; };
  const A = "peer_00000000000000a1", B = "peer_00000000000000b2";
  await push({ v: 1, agentId: "", kind: "peer-agent", title: "Nora asks your agent", body: "Answer on your Mac", peer: A, open: [A] });
  await push({ v: 1, agentId: "", kind: "peer-question", title: "Sam asks you", body: "Answer on your Mac", peer: B, open: [A, B] });
  assert.deepEqual(shown.map((x) => [x.title, x.opts.tag, x.opts.data.agentId, x.opts.data.peer]),
    [["Nora asks your agent", `peer-${A}`, "", A], ["Sam asks you", `peer-${B}`, "", B]]);
  // Nora's request no longer waits: the next push (any kind) lists only Sam.
  await push({ v: 1, agentId: "p:1:1", kind: "question", title: "Docs needs you", body: "A question is waiting.", open: [B] });
  assert.deepEqual(notices.filter((n) => !n.closed).map((n) => n.tag), [`peer-${B}`, "p:1:1"]);
  // Nobody waits: a push without `open` takes down every person's notice and leaves the agents'.
  await push({ v: 1, agentId: "p:1:2", kind: "done", title: "Deck finished", body: "Open to see how it went." });
  assert.deepEqual(notices.filter((n) => !n.closed).map((n) => n.tag), ["p:1:1", "p:1:2"]);
  // A peer id that is not one is never a tag.
  await push({ v: 1, agentId: "", kind: "peer-agent", title: "x", body: "y", peer: "../evil" });
  assert.equal(shown[shown.length - 1].opts.tag, "modularos");
});

// Etap I (zamykanie, zwijanie, przerysowanie w miejscu): CSS 40 → 48 KB (gest wiersza, dwa arkusze, pasek Undo, zwijanie).
test("budżet: app.js ≤ 150 KB, glauka.js ≤ 24 KB, app.css ≤ 48 KB", () => {
  assert.ok(getRemoteAsset("/r/app.js")!.body.length <= 150 * 1024);
  assert.ok(getRemoteAsset("/r/glauka.js")!.body.length <= 24 * 1024);
  assert.ok(getRemoteAsset("/r/app.css")!.body.length <= 48 * 1024);
});

test("fala 2: zdanie zastępcze transkryptu zniknęło, lista transkryptu jest spięta z usługą", () => {
  const js = getRemoteAsset("/r/app.js")!.body.toString();
  assert.equal(js.split("Transcript loads here in the next build.").length - 1, 0);
  for (const k of ['"transcript.get"', '"transcript.tool"', '"transcript.item"', '"history.get"']) assert.ok(js.includes(k), k);
});

// Glauka na telefonie: ta sama sowa co w aplikacji (klatka z arkusza peta), uproszczony rysunek zniknął na dobre.
test("Glauka: strona rysuje wycinek arkusza z furtki; uproszczonej sowy (SVG, maska, powieka) nie ma w żadnym pliku strony", () => {
  const css = asText("/r/app.css"), js = asText("/r/app.js"), html = asText("/r/");
  for (const [name, t] of [["app.css", css], ["app.js", js], ["app.html", html]] as const) {
    // Stary rysunek: klasa .owl / funkcja owl(), znak .mark (głowa sowy jako maska), SVG 40×43 i 16×14, powieka ::after.
    assert.doesNotMatch(t, /\.owl\b|\bowl\(|"owl"|login-icon/, `${name}: klasa albo funkcja starej sowy`);
    assert.doesNotMatch(t, /viewBox=%220 0 40 43%22|viewBox=%220 0 16 14%22|viewBox="0 0 40 43"/, `${name}: rysunek SVG starej sowy`);
    assert.doesNotMatch(t, /"mark"\)|\.mark\s*\{/, `${name}: znak .mark (maska głowy sowy)`);
  }
  // Nowa: klatka arkusza (8 kolumn → 800%), wiersz 0 z mrugnięciem, bez ruchu przy prefers-reduced-motion.
  assert.match(css, /\.glauka \{[^}]*background: no-repeat 0 0 \/ 800% auto/);
  assert.match(css, /@keyframes glauka-calm/);
  assert.match(css, /prefers-reduced-motion: reduce\) \{ \.glauka \{ animation: none; \} \}/);
  assert.match(js, /call\("pet\.get"/);
  assert.match(js, /\/r\/pet\/glauka\?/);
  // Żadnego zastępczego rysunku: element sowy powstaje tylko, gdy arkusz się wczytał.
  assert.match(js, /if \(S\.pet\) hero\.appendChild\(glauka\(\)\)/);
});
