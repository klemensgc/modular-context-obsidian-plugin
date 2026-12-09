/** WP1-A1 · `assets/provenance.json` (K0-12, K0-12a, D4 §5.5): każdy plik w `assets/` ma wpis z polem `license`,
 *  licencja obca ma swój tekst obok zasobów (sha256 przypięty w wpisie), a nota OFL zgadza się z krojem.
 *  Reguła dopasowania jest ta sama co w `make-app.sh` (`skladaj_thirdparty`): wpis o kluczu równym ścieżce
 *  pliku wygrywa, inaczej najdłuższy klucz zakończony `/`, który jest jej prefiksem. Brak wpisu albo licencji
 *  przerywa budowę aplikacji — ten test łapie to wcześniej, w `npm run test:daemon`.
 *  WP1-A2 (K0-12a, K0-12b): mapowanie zasób → licencja przypięte w teście (`EXPECTED`, ta sama reguła dopasowania):
 *  licencja, plik tekstu licencji (`licenseText`, `licenseTextSha256`) i właściciel praw (`copyright`) dla każdego
 *  pliku w `assets/`. Zmiana licencji zasobu albo nowy zasób poza regułami to decyzja właściciela (WP1 pkt 21):
 *  jedna linia w `provenance.json` i jedna tutaj.
 *  WP1-A6 (K0-12b, K0-05e): `copyright` jest **wymagane** w każdym wpisie z `licenseText` i równe dosłownie wierszowi
 *  praw z tego tekstu (MIT: trzeci wiersz, OFL: pierwszy) — `make-app.sh` (WP3-04) składa z niego notę `ThirdParty/`. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

type Entry = { license?: unknown; licenseText?: unknown; licenseTextSha256?: unknown; copyright?: unknown };
type Provenance = Record<string, Entry>;

/** `own` = zasób receptionOS; reszta to identyfikatory SPDX, dla których `make-app.sh` składa tekst w `ThirdParty/`. */
const LICENSES = new Set(["own", "MIT", "OFL-1.1"]);
/** Początek, który musi mieć tekst licencji danego identyfikatora (wiersz praw autorskich w środku dowolny). */
const TEXT_SHAPE: Record<string, RegExp> = {
  MIT: /^MIT License\n\nCopyright \(c\) [^\n]+\n\nPermission is hereby granted, free of charge,/,
  "OFL-1.1": /^Copyright [^\n]+\n\nThis Font Software is licensed under the SIL Open Font License, Version 1\.1\.\n[\s\S]*\nSIL OPEN FONT LICENSE Version 1\.1 - 26 February 2007\n/,
};

/** Runner demona podaje MC_DAEMON_ROOT; runner pluginu (test:dock) startuje z packages/plugin. */
function assetsDir(): string {
  const dir = [process.env.MC_DAEMON_ROOT, process.cwd(), join(process.cwd(), "../daemon")]
    .filter((d): d is string => !!d).map((d) => join(d, "src/core/assets")).find((d) => existsSync(join(d, "provenance.json")));
  assert.ok(dir, "nie znaleziono src/core/assets/provenance.json");
  return dir;
}

function loadProvenance(dir: string): Provenance {
  return JSON.parse(readFileSync(join(dir, "provenance.json"), "utf8")) as Provenance;
}

/** Pliki pod `dir` jako ścieżki względne z `/`, posortowane; bez samego `provenance.json`. */
function assetFiles(dir: string, rel = ""): string[] {
  return readdirSync(join(dir, rel), { withFileTypes: true }).flatMap((d) => {
    const path = rel ? `${rel}/${d.name}` : d.name;
    if (d.isDirectory()) return assetFiles(dir, path);
    return path === "provenance.json" || d.name === ".DS_Store" ? [] : [path];
  }).sort();
}

/** Klucz wpisu obejmującego plik `rel` (reguła D4 §5.5 pkt 2) albo null. */
function entryKey(prov: Provenance, rel: string): string | null {
  if (!rel.endsWith("/") && Object.prototype.hasOwnProperty.call(prov, rel)) return rel;
  let best: string | null = null;
  for (const key of Object.keys(prov)) {
    if (key.endsWith("/") && rel.startsWith(key) && (best === null || key.length > best.length)) best = key;
  }
  return best;
}

/** Pole `name` ID 0 (copyright) kroju TrueType/OpenType, rekord Windows (platforma 3, UTF-16BE). */
function fontCopyright(font: Buffer): string | null {
  const tables = font.readUInt16BE(4);
  for (let i = 0; i < tables; i++) {
    const record = 12 + 16 * i;
    if (font.toString("latin1", record, record + 4) !== "name") continue;
    const table = font.readUInt32BE(record + 8);
    const count = font.readUInt16BE(table + 2);
    const strings = table + font.readUInt16BE(table + 4);
    for (let j = 0; j < count; j++) {
      const name = table + 6 + 12 * j;
      if (font.readUInt16BE(name) !== 3 || font.readUInt16BE(name + 6) !== 0) continue;
      const start = strings + font.readUInt16BE(name + 10);
      return Buffer.from(font.subarray(start, start + font.readUInt16BE(name + 8))).swap16().toString("utf16le");
    }
  }
  return null;
}

test("provenance: reguła dopasowania — dokładna ścieżka wygrywa z najdłuższym prefiksem katalogu", () => {
  const prov: Provenance = { "a/": { license: "MIT" }, "a/b/": { license: "MIT" }, "a/b/c.png": { license: "own" }, "x.ttf": { license: "OFL-1.1" } };
  assert.equal(entryKey(prov, "a/b/c.png"), "a/b/c.png");
  assert.equal(entryKey(prov, "a/b/d.png"), "a/b/");
  assert.equal(entryKey(prov, "a/e.js.txt"), "a/");
  assert.equal(entryKey(prov, "x.ttf"), "x.ttf");
  assert.equal(entryKey(prov, "ab/c.png"), null, "prefiks to katalog z `/`, nie początek nazwy");
  assert.equal(entryKey(prov, "y.png"), null);
});

test("provenance: każdy plik assets/ ma wpis z license", () => {
  const dir = assetsDir();
  const prov = loadProvenance(dir);
  const files = assetFiles(dir);
  assert.ok(files.length > 0);
  const problems = files.flatMap((rel) => {
    const key = entryKey(prov, rel);
    if (key === null) return [`${rel}: brak wpisu`];
    const license = prov[key]!.license;
    return typeof license === "string" && LICENSES.has(license) ? [] : [`${rel}: wpis „${key}” ma license=${JSON.stringify(license)}, dozwolone: ${[...LICENSES].join(", ")}`];
  });
  assert.deepEqual(problems, []);
});

test("provenance: każdy klucz wskazuje istniejące pliki (bez martwych wpisów)", () => {
  const dir = assetsDir();
  const prov = loadProvenance(dir);
  const files = assetFiles(dir);
  const problems = Object.keys(prov).flatMap((key) => {
    if (key.endsWith("/")) {
      if (!existsSync(join(dir, key)) || !statSync(join(dir, key)).isDirectory()) return [`${key}: nie ma takiego katalogu`];
      return files.some((rel) => entryKey(prov, rel) === key) ? [] : [`${key}: żaden plik nie korzysta z tego wpisu`];
    }
    return files.includes(key) ? [] : [`${key}: nie ma takiego pliku`];
  });
  assert.deepEqual(problems, []);
});

test("provenance: licencja obca ma tekst obok zasobów z przypiętym sha256, own nie ma tekstu", () => {
  const dir = assetsDir();
  const prov = loadProvenance(dir);
  const problems = Object.entries(prov).flatMap(([key, entry]) => {
    if (entry.license === "own") return entry.licenseText === undefined ? [] : [`${key}: own z licenseText`];
    const text = entry.licenseText;
    if (typeof text !== "string" || !text) return [`${key}: licencja ${String(entry.license)} bez licenseText`];
    const path = join(dir, text);
    if (!existsSync(path)) return [`${key}: brak pliku ${text}`];
    const out: string[] = [];
    const cover = entryKey(prov, text);
    if (cover === null || prov[cover]!.license !== entry.license) out.push(`${key}: ${text} nie jest objęty wpisem z licencją ${String(entry.license)}`);
    const bytes = readFileSync(path);
    const sha = createHash("sha256").update(bytes).digest("hex");
    if (entry.licenseTextSha256 !== sha) out.push(`${key}: sha256 ${text} = ${sha}, wpis ma ${String(entry.licenseTextSha256)}`);
    const shape = TEXT_SHAPE[String(entry.license)];
    if (!shape) out.push(`${key}: brak wzorca tekstu dla ${String(entry.license)}`);
    else if (!shape.test(bytes.toString("utf8"))) out.push(`${key}: ${text} nie wygląda na tekst ${String(entry.license)}`);
    // K0-12b (WP1-A6): wpis z `licenseText` niesie `copyright` = wiersz praw z tego tekstu, dosłownie.
    const line = entry.license === "MIT" || entry.license === "OFL-1.1" ? copyrightLine(entry.license, bytes.toString("utf8")) : null;
    if (typeof entry.copyright !== "string" || !entry.copyright) out.push(`${key}: brak pola copyright (K0-12b) — wiersz praw z ${text}: ${JSON.stringify(line)}`);
    else if (entry.copyright !== line) out.push(`${key}: copyright=${JSON.stringify(entry.copyright)}, wiersz praw w ${text} = ${JSON.stringify(line)}`);
    return out;
  });
  assert.deepEqual(problems, []);
});

test("provenance: nota OFL zaczyna się od copyright z tabeli name kroju", () => {
  const dir = assetsDir();
  const prov = loadProvenance(dir);
  const fonts = assetFiles(dir).filter((rel) => /\.(ttf|otf)$/i.test(rel));
  assert.ok(fonts.length > 0);
  for (const rel of fonts) {
    const entry = prov[entryKey(prov, rel) ?? ""];
    assert.ok(entry, rel);
    if (entry.license !== "OFL-1.1") continue;
    const copyright = fontCopyright(readFileSync(join(dir, rel)));
    assert.ok(copyright, `${rel}: brak pola copyright (name ID 0)`);
    assert.equal(entry.copyright, copyright, `${rel}: pole copyright w provenance.json`);
    const notice = readFileSync(join(dir, String(entry.licenseText)), "utf8").split("\n", 1)[0];
    assert.equal(notice, copyright, `${rel}: pierwszy wiersz ${String(entry.licenseText)}`);
  }
});

// ── Mapowanie zasób → licencja (K0-12a, K0-12b; WP1-A2) ─────────────────────────────────────────────────────

interface Foreign { license: "MIT" | "OFL-1.1"; licenseText: string; copyright: string }
type Expected = { license: "own" } | Foreign;

const OWN: Expected = { license: "own" };
const FLUX_MIT: Foreign = { license: "MIT", licenseText: "flux/flux-MIT.txt", copyright: "Copyright (c) 2021 Sander Melnikov" };
const INTER_OFL: Foreign = {
  license: "OFL-1.1", licenseText: "inter-tight-OFL.txt",
  copyright: "Copyright 2022 The Inter Project Authors (https://github.com/rsms/inter-tight)",
};

/** K0-12a: `own` — `flux/colors/copper.png`; `MIT` — `flux/`
 *  (opublikowany bundel Fluxa: `index.js` i dwa `.module.wasm`); `OFL-1.1` — `inter-tight.ttf`. Teksty licencji
 *  (`flux/flux-MIT.txt`, `inter-tight-OFL.txt`) mają licencję zasobu, którego dotyczą, i trafiają do `ThirdParty/`.
 *  Klucze jak w `provenance.json`: dokładna ścieżka wygrywa z najdłuższym prefiksem katalogu (`entryKey`). */
const EXPECTED: Record<string, Expected> = {
  "flux/colors/copper.png": OWN,
  "flux/": FLUX_MIT,
  "inter-tight.ttf": INTER_OFL,
  "inter-tight-OFL.txt": INTER_OFL,
};

/** Wiersz praw autorskich tekstu licencji: MIT — trzeci wiersz (`MIT License`, pusty, `Copyright (c) …`), OFL —
 *  pierwszy (kształt obu sprawdza `TEXT_SHAPE`). */
function copyrightLine(license: Foreign["license"], text: string): string | null {
  return text.split("\n")[license === "MIT" ? 2 : 0] ?? null;
}

/** Odstępstwa manifestu od `EXPECTED` dla plików `files` (puste = zgodny). Teksty licencji czytane z `dir`. */
function mappingProblems(dir: string, prov: Provenance, files: string[]): string[] {
  return files.flatMap((rel) => {
    const want = entryKey(EXPECTED, rel);
    if (want === null) return [`${rel}: nowy zasób bez decyzji o licencji (dopisz do EXPECTED i provenance.json)`];
    const expected = EXPECTED[want]!;
    const key = entryKey(prov, rel);
    if (key === null) return [`${rel}: brak wpisu w provenance.json`];
    const entry = prov[key]!;
    const out: string[] = [];
    if (entry.license !== expected.license) out.push(`${rel}: license=${JSON.stringify(entry.license)} (wpis „${key}”), oczekiwane ${expected.license}`);
    if (expected.license === "own") {
      if (entry.licenseText !== undefined || entry.licenseTextSha256 !== undefined) out.push(`${rel}: zasób własny z tekstem licencji obcej (wpis „${key}”)`);
      return out;
    }
    if (entry.licenseText !== expected.licenseText) out.push(`${rel}: licenseText=${JSON.stringify(entry.licenseText)}, oczekiwane ${expected.licenseText}`);
    const textPath = join(dir, expected.licenseText);
    if (!existsSync(textPath)) return [...out, `${rel}: brak pliku ${expected.licenseText}`];
    const bytes = readFileSync(textPath);
    const sha = createHash("sha256").update(bytes).digest("hex");
    if (entry.licenseTextSha256 !== sha) out.push(`${rel}: licenseTextSha256=${String(entry.licenseTextSha256)}, plik ${expected.licenseText} ma ${sha}`);
    const line = copyrightLine(expected.license, bytes.toString("utf8"));
    if (line !== expected.copyright) out.push(`${rel}: wiersz praw w ${expected.licenseText} = ${JSON.stringify(line)}, oczekiwane ${JSON.stringify(expected.copyright)}`);
    // Pole `copyright` (rozszerzenie schematu K0-12b) — od WP1-A6 wymagane i zgodne z tekstem licencji.
    if (entry.copyright === undefined) out.push(`${rel}: brak pola copyright (wpis „${key}”, K0-12b), oczekiwane ${JSON.stringify(expected.copyright)}`);
    else if (entry.copyright !== expected.copyright) out.push(`${rel}: copyright=${JSON.stringify(entry.copyright)}, oczekiwane ${JSON.stringify(expected.copyright)}`);
    return out;
  });
}

test("provenance: mapowanie zasób → licencja (K0-12a) — każdy plik assets/ ma oczekiwaną licencję, tekst i copyright (K0-12b)", () => {
  const dir = assetsDir();
  const prov = loadProvenance(dir);
  const files = assetFiles(dir);
  assert.deepEqual(mappingProblems(dir, prov, files), []);
  // Każda reguła EXPECTED obejmuje co najmniej jeden plik (bez martwych reguł po usunięciu zasobu).
  assert.deepEqual(Object.keys(EXPECTED).filter((k) => !files.some((rel) => entryKey(EXPECTED, rel) === k)), []);
  // Krój OFL niesie `copyright` w samym wpisie (z tabeli name, test wyżej) — ten wiersz otwiera notę w ThirdParty/.
  assert.equal(prov["inter-tight.ttf"]?.copyright, INTER_OFL.copyright);
  // K0-05e (WP1-A6): `flux/` niesie wiersz praw z nagłówka `flux/flux-MIT.txt`.
  assert.equal(prov["flux/"]?.copyright, FLUX_MIT.copyright);
});

test("provenance: mapowanie łapie odstępstwa od K0-12a (mutacje kopii manifestu w pamięci)", () => {
  const dir = assetsDir();
  const files = assetFiles(dir);
  const base = loadProvenance(dir);
  const mutated = (change: (p: Provenance) => void): string[] => {
    const copy = JSON.parse(JSON.stringify(base)) as Provenance;
    change(copy);
    return [...new Set(mappingProblems(dir, copy, files).map((m) => m.slice(0, m.indexOf(":"))))];
  };
  // Przykład z weryfikacji WP1-A1 (pkt 2): `flux/` jako własny przechodził wszystkie dotychczasowe testy.
  assert.ok(mutated((p) => { p["flux/"] = { license: "own" }; }).includes("flux/flux-index.js.txt"));
  // Usunięty wpis `flux/colors/copper.png` spada na MIT z `flux/` — teraz to błąd (zasób własny).
  assert.deepEqual(mutated((p) => { delete p["flux/colors/copper.png"]; }), ["flux/colors/copper.png"]);
  // Tekst licencji innego zasobu, zła suma, zły copyright.
  assert.deepEqual(mutated((p) => { p["inter-tight.ttf"] = { ...p["inter-tight.ttf"], licenseText: "flux/flux-MIT.txt" }; }), ["inter-tight.ttf"]);
  assert.deepEqual(mutated((p) => { p["flux/"] = { ...p["flux/"], licenseTextSha256: "0".repeat(64) }; }).length, files.filter((f) => entryKey(EXPECTED, f) === "flux/").length);
  assert.deepEqual(mutated((p) => { p["inter-tight.ttf"] = { ...p["inter-tight.ttf"], copyright: "Copyright 2022 Ktoś inny" }; }), ["inter-tight.ttf"]);
  // K0-12b (WP1-A6): brak `copyright` we wpisie z tekstem licencji — błąd dla każdego pliku tego wpisu.
  assert.deepEqual(mutated((p) => { delete p["flux/"]!.copyright; }).length, files.filter((f) => entryKey(EXPECTED, f) === "flux/").length);
  assert.deepEqual(mutated((p) => { delete p["inter-tight-OFL.txt"]!.copyright; }), ["inter-tight-OFL.txt"]);
  // Nowy plik bez reguły (np. drugi krój w korzeniu assets/).
  assert.deepEqual(mappingProblems(dir, base, [...files, "inny-krój.ttf"]).filter((m) => m.startsWith("inny-krój.ttf")).length, 1);
});
