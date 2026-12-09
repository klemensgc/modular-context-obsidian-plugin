/** Backlog transkryptów: testy na atrapie gita + jeden na prawdziwym gicie w katalogu tymczasowym. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync, existsSync, mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  BACKLOG_DIR, GIT_SUBCOMMANDS, GitError, addOpened, assertBacklogPath, blobSha, countNew, dayFromText,
  downloadBacklogFile, formatDay, lastFetchAt, nodeBacklogFs, nodeGitRunner, normalizeOpened, OPENED_MAX,
  normalizeSources, panelRows, parseHeader, quotePath, resolveEntryFile, scanBacklog as scanAny, sourceListed, titleKey,
  type BacklogDeps, type GitRun,
} from "./transcripts-backlog";

/** Lista źródeł testów (jawna: wartość domyślna DEFAULT_TRANSCRIPT_SOURCES zależy od wydania). */
const SRC = ["notetaker"];
const scanBacklog = (deps: BacklogDeps, opts: Parameters<typeof scanAny>[1]) => scanAny(deps, { sources: SRC, ...opts });

// ── atrapa gita ─────────────────────────────────────────────────────────────

const noted = (title: string, date: string, body = "**Speaker 1** (0:01): treść") =>
  Buffer.from(`# ${title}\n\n**Date:** ${date}\n**Duration:** 12 minutes\n**Source:** Notetaker (bot)\n\n---\n\n${body}\n`);
const plain = (title: string, date: string) =>
  Buffer.from(`# ${title}\n\n**Date:** ${date}\n**Language:** en\n\n---\n\nx\n`);

class FakeGit {
  calls: string[][] = [];
  commits = new Map<string, Map<string, Buffer>>();
  /** refs/remotes/origin/master w lokalnym repo (null = nigdy nie pobrano). */
  ref: string | null = null;
  /** Na co wskazuje master na GitHubie (fetch przestawia ref). */
  remoteHead = "";
  fetchFails = false;

  commit(id: string, files: Record<string, Buffer>) {
    this.commits.set(id, new Map(Object.entries(files)));
    return id;
  }
  private blob(sha: string): Buffer | undefined {
    for (const files of this.commits.values()) for (const data of files.values()) if (blobSha(data) === sha) return data;
    return undefined;
  }
  run: GitRun = async (args, input) => {
    this.calls.push(args);
    const [cmd, ...rest] = args;
    if (cmd === "fetch") {
      if (this.fetchFails) throw new GitError("git fetch: exit 128: fatal: unable to access 'https://github.com/…'");
      this.ref = this.remoteHead;
      return Buffer.alloc(0);
    }
    if (cmd === "rev-parse" && rest[0] === "--git-path") return Buffer.from(".git/FETCH_HEAD\n");
    if (cmd === "rev-parse") {
      if (!this.ref) throw new GitError("git rev-parse: exit 1: ");
      return Buffer.from(this.ref + "\n");
    }
    if (cmd === "ls-tree") {
      const commit = rest[3], prefix = rest[5];
      const files = this.commits.get(commit);
      if (!files) throw new GitError("git ls-tree: exit 128: not a tree object");
      const recs = [...files].filter(([p]) => p.startsWith(prefix))
        .map(([p, d]) => `100644 blob ${blobSha(d)} ${String(d.length).padStart(7)}\t${p}\0`);
      return Buffer.from(recs.join(""));
    }
    if (cmd === "cat-file" && rest[0] === "blob") {
      const d = this.blob(rest[1]);
      if (!d) throw new GitError(`git cat-file: exit 128: fatal: Not a valid object name ${rest[1]}`);
      return d;
    }
    if (cmd === "cat-file") {
      const parts: Buffer[] = [];
      for (const sha of (input ?? Buffer.alloc(0)).toString().split("\n").filter(Boolean)) {
        const d = this.blob(sha);
        parts.push(d ? Buffer.concat([Buffer.from(`${sha} blob ${d.length}\n`), d, Buffer.from("\n")]) : Buffer.from(`${sha} missing\n`));
      }
      return Buffer.concat(parts);
    }
    if (cmd === "show") {
      const [commit, path] = [rest[0].slice(0, rest[0].indexOf(":")), rest[0].slice(rest[0].indexOf(":") + 1)];
      const d = this.commits.get(commit)?.get(path);
      if (!d) throw new GitError(`git show: exit 128: path '${path}' does not exist`);
      return d;
    }
    throw new GitError(`git ${cmd}: forbidden in test`);
  };
  subcommands() { return [...new Set(this.calls.map((c) => c[0]))]; }
}

function vaultDir(): string {
  return mkdtempSync(join(process.env.TMPDIR || tmpdir(), "mc-tx-"));
}
function put(root: string, rel: string, data: Buffer | string) {
  const p = join(root, ...rel.split("/"));
  mkdirSync(join(p, ".."), { recursive: true });
  writeFileSync(p, data);
}

/** Przykładowy stan: na GitHubie backlog z przetworzonymi i nowymi, lokalnie pusty backlog. */
function scenario() {
  const git = new FakeGit();
  const files: Record<string, Buffer> = {
    [`${BACKLOG_DIR}/.gitkeep`]: Buffer.from(""),
    [`${BACKLOG_DIR}/Corner Bistro.md`]: noted("Corner Bistro", "2030-03-14T12:20:00.000Z"),
    [`${BACKLOG_DIR}/Demo x Northwind.md`]: noted("Demo x Northwind", "2030-03-12T14:00:00.000Z"),
    [`${BACKLOG_DIR}/Quarterly.md`]: noted("Quarterly", "2030-03-11T09:00:00.000Z"),
    [`${BACKLOG_DIR}/standup.md`]: noted("standup", "2030-03-13T08:00:00.000Z", "nowa treść"),
    [`${BACKLOG_DIR}/Vendor Update 13 03 2030.md`]: Buffer.from("# Vendor Update 13 03 2030\n\n**Source:** Notetaker (bot)\n\n---\nx\n"),
    [`${BACKLOG_DIR}/Old note.md`]: plain("Old note", "2030-03-14T10:00:00Z"),
    // Quarterly przetworzony na GitHubie (ta sama treść pod inną nazwą).
    "_transcripts/sales/Quarterly 2030-03-11.md": noted("Quarterly", "2030-03-11T09:00:00.000Z"),
  };
  git.remoteHead = git.commit("c2", files);
  git.ref = git.commit("c1", { [`${BACKLOG_DIR}/Quarterly.md`]: files[`${BACKLOG_DIR}/Quarterly.md`] });
  const root = vaultDir();
  // standup przetworzony lokalnie (edytowany po przetworzeniu: inna treść, ten sam tytuł i dzień).
  put(root, "_transcripts/meetings/standup 2030-03-13.md", noted("standup", "2030-03-13T09:30:00.000Z", "edytowany lokalnie"));
  put(root, "_transcripts/meetings/inny.md", noted("inny", "2030-02-01T00:00:00Z"));
  const deps: BacklogDeps = { git: git.run, fs: nodeBacklogFs(root), cache: new Map() };
  return { git, root, deps, files };
}

// ── nagłówek ────────────────────────────────────────────────────────────────

test("nagłówek: tytuł, dzień z Date, źródło z linii Source; bez Source → źródło null", () => {
  const h = parseHeader(noted("Demo x Northwind", "2030-03-12T14:00:00.000Z"), "_transcripts-backlog/Demo x Northwind.md");
  assert.deepEqual(h, {
    title: "Demo x Northwind", day: "2030-03-12", dayFrom: "naglowek", dateRaw: "2030-03-12T14:00:00.000Z",
    duration: "12 minutes", source: "Notetaker (bot)",
  });
  assert.equal(parseHeader(plain("x", "2030-03-14"), "x.md").source, null);
  assert.equal(parseHeader(Buffer.from("# a\n**Source:** Recorder\n"), "a.md").source, "Recorder");
});

test("źródła: pusta lista = każde źródło; lista słów = zawiera jedno z nich (bez wielkości liter)", () => {
  assert.equal(sourceListed("Notetaker (bot)", []), true);
  assert.equal(sourceListed("Recorder", []), true);
  assert.equal(sourceListed(null, []), false, "bez linii Source nie ma wiersza");
  assert.equal(sourceListed("   ", []), false);
  assert.equal(sourceListed("Notetaker (bot)", ["notetaker"]), true);
  assert.equal(sourceListed("NOTETAKER", ["notetaker"]), true);
  assert.equal(sourceListed("Recorder", ["notetaker"]), false);
  assert.equal(sourceListed("Recorder", ["notetaker", "record"]), true);
  // Ustawienie z data.json: napis z przecinkami, tablica albo brak (→ lista domyślna podana jako zapas).
  assert.deepEqual(normalizeSources(" Notetaker, ,RECORDER,notetaker ", ["x"]), ["notetaker", "recorder"]);
  assert.deepEqual(normalizeSources("", ["x"]), [], "pusty napis = każde źródło");
  assert.deepEqual(normalizeSources(["A", 3, " b "], ["x"]), ["a", "b"]);
  assert.deepEqual(normalizeSources(undefined, ["x"]), ["x"]);
  assert.deepEqual(normalizeSources(42, ["x"]), ["x"]);
});

test("nagłówek: Source po `---` się nie liczy; data z tytułu, potem z nazwy; tytuł z nazwy pliku", () => {
  assert.equal(parseHeader(Buffer.from("# a\n\n---\n**Source:** Notetaker (bot)\n"), "a.md").source, null);
  const t = parseHeader(Buffer.from("# Vendor Update 13 03 2030\n**Source:** Notetaker\n"), "x.md");
  assert.equal(t.day, "2030-03-13");
  assert.equal(t.dayFrom, "tytul");
  const n = parseHeader(Buffer.from("treść bez nagłówka\n"), "_transcripts-backlog/daily 9-03-2030.md");
  assert.equal(n.title, "daily 9-03-2030");
  assert.equal(n.day, "2030-03-09");
  assert.equal(n.dayFrom, "tytul");
  assert.equal(parseHeader(Buffer.from("# Planning\n**Date:** nieznana\n"), "Planning 2030-02-02.md").day, "2030-02-02");
  assert.equal(dayFromText("31.02.2026"), null);
  assert.equal(dayFromText("29.2.2028"), "2028-02-29");
  assert.equal(dayFromText("x12030-03-14"), "2030-03-14");
  assert.equal(titleKey("  Demo   X Northwind ", "2030-03-12"), titleKey("demo x northwind", "2030-03-12"));
  assert.equal(titleKey("a", null), null);
});

test("hash blobu = git hash-object", () => {
  assert.equal(blobSha(Buffer.from("hello\n")), "ce013625030ba8dba906f756967f9e9ca394464a");
  assert.equal(blobSha(Buffer.alloc(0)), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391");
});

// ── skan ────────────────────────────────────────────────────────────────────

test("⟳: fetch + lista z origin/master; przetworzone po treści i po tytule+dacie; tylko źródła z listy; najnowsze na górze", async () => {
  const { git, root, deps } = scenario();
  try {
    const r = await scanBacklog(deps, { fetch: true, now: () => 1000 });
    assert.equal(git.calls[0][0], "fetch");
    assert.deepEqual(r.fetch, { ok: true, error: null });
    assert.equal(r.commit, "c2");
    const rows = panelRows(r);
    assert.deepEqual(rows.map((e) => e.name), [
      // Vendor Update ma dzień tylko z tytułu (bez godziny) → za standupem z tego samego dnia.
      "Corner Bistro.md", "standup.md", "Vendor Update 13 03 2030.md", "Demo x Northwind.md", "Quarterly.md",
    ]);
    assert.ok(!r.entries.some((e) => e.name === ".gitkeep"));
    assert.equal(r.entries.find((e) => e.name === "Old note.md")?.listed, false);
    const by = (n: string) => r.entries.find((e) => e.name === n)!;
    assert.deepEqual([by("Quarterly.md").processed, by("Quarterly.md").match, by("Quarterly.md").processedAs],
      [true, "tresc", "_transcripts/sales/Quarterly 2030-03-11.md"]);
    assert.deepEqual([by("standup.md").processed, by("standup.md").match, by("standup.md").processedAs],
      [true, "tytul+data", "_transcripts/meetings/standup 2030-03-13.md"]);
    assert.equal(by("Corner Bistro.md").processed, false);
    assert.equal(by("Corner Bistro.md").local, false);
    assert.deepEqual(r.summary, { all: 6, listed: 5, listedProcessed: 2, listedUnprocessed: 3 });
    assert.deepEqual(r.sources, SRC);
    // Pusta lista = każde źródło (Old note nie ma linii Source, więc dalej poza listą); inne słowo = pusto.
    const any = await scanAny(deps, { fetch: false, sources: [] });
    assert.deepEqual(panelRows(any).map((e) => e.name), rows.map((e) => e.name));
    const other = await scanAny(deps, { fetch: true, sources: ["recorder"] });
    assert.deepEqual([panelRows(other).length, other.summary.listed, other.summary.all], [0, 0, 6]);
    // Nic poza odczytem: tylko dozwolone podkomendy gita, backlog na dysku pusty.
    for (const c of git.subcommands()) assert.ok((GIT_SUBCOMMANDS as readonly string[]).includes(c), c);
    assert.equal(existsSync(join(root, BACKLOG_DIR)), false);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("start: odczyt listy z ostatniego fetcha — bez fetcha, bez sieci", async () => {
  const { git, root, deps } = scenario();
  try {
    const r = await scanBacklog(deps, { fetch: false });
    assert.equal(r.fetch, null);
    assert.equal(r.commit, "c1");
    assert.ok(!git.calls.some((c) => c[0] === "fetch"));
    assert.deepEqual(panelRows(r).map((e) => [e.name, e.processed]), [["Quarterly.md", false]]);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("bez sieci: fetch nieudany → lista z ostatniego znanego origin/master i błąd w raporcie; brak refa → GitError", async () => {
  const { git, root, deps } = scenario();
  try {
    git.fetchFails = true;
    const r = await scanBacklog(deps, { fetch: true });
    assert.equal(r.fetch?.ok, false);
    assert.match(r.fetch?.error ?? "", /unable to access/);
    assert.equal(r.commit, "c1");
    git.ref = null;
    await assert.rejects(scanBacklog(deps, { fetch: true }), GitError);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("lokalnie: plik leżący w backlogu = local, localSame po treści; zmieniony na GitHubie → localSame false", async () => {
  const { root, deps, files } = scenario();
  try {
    put(root, `${BACKLOG_DIR}/Demo x Northwind.md`, files[`${BACKLOG_DIR}/Demo x Northwind.md`]);
    put(root, `${BACKLOG_DIR}/Corner Bistro.md`, "moja edycja\n");
    const r = await scanBacklog(deps, { fetch: true });
    const by = (n: string) => r.entries.find((e) => e.name === n)!;
    assert.deepEqual([by("Demo x Northwind.md").local, by("Demo x Northwind.md").localSame], [true, true]);
    assert.deepEqual([by("Corner Bistro.md").local, by("Corner Bistro.md").localSame], [true, false]);
    // Identyczna treść w backlogu lokalnym to nie „przetworzony” (liczy się tylko _transcripts/**).
    assert.equal(by("Demo x Northwind.md").processed, false);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

// ── pobranie ────────────────────────────────────────────────────────────────

test("pobranie: git cat-file blob → zwykły plik w backlogu; istniejący plik nigdy nie nadpisany; zła ścieżka i zła treść odrzucone", async () => {
  const { git, root, deps, files } = scenario();
  try {
    const r = await scanBacklog(deps, { fetch: true });
    const e = r.entries.find((x) => x.name === "Corner Bistro.md")!;
    assert.equal(await downloadBacklogFile(deps, r.commit, e.path, e.blob), true);
    const p = join(root, BACKLOG_DIR, "Corner Bistro.md");
    assert.deepEqual(readFileSync(p), files[e.path]);
    writeFileSync(p, "edytowany\n");
    assert.equal(await downloadBacklogFile(deps, r.commit, e.path, e.blob), false);
    assert.equal(readFileSync(p, "utf8"), "edytowany\n");
    for (const bad of ["_transcripts-backlog/../x.md", "_transcripts/x.md", "_transcripts-backlog/", "_transcripts-backlog/a//b.md"]) {
      assert.throws(() => assertBacklogPath(bad), GitError, bad);
    }
    const t = r.entries.find((x) => x.name === "Demo x Northwind.md")!;
    await assert.rejects(downloadBacklogFile(deps, r.commit, t.path, "0".repeat(40)), /Not a valid object/);
    await assert.rejects(downloadBacklogFile(deps, r.commit, t.path, "--batch"), /does not match/);
    // Blob istnieje, ale nie pasuje do ścieżki z wiersza: odrzucony po hashu treści.
    const other = r.entries.find((x) => x.name === "Corner Bistro.md")!;
    const fake = { ...deps, git: async () => Buffer.from("podmieniona treść\n") };
    await assert.rejects(downloadBacklogFile(fake, r.commit, t.path, other.blob), /does not match/);
    assert.equal(existsSync(join(root, BACKLOG_DIR, "Demo x Northwind.md")), false);
    for (const c of git.subcommands()) assert.ok((GIT_SUBCOMMANDS as readonly string[]).includes(c), c);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("klik/dwuklik: przetworzony z lokalną kopią → ta kopia (nic nie zapisane); nowy → ściągnięty; istniejący → bez nadpisania", async () => {
  const { root, deps } = scenario();
  try {
    const r = await scanBacklog(deps, { fetch: true });
    const by = (n: string) => r.entries.find((e) => e.name === n)!;
    assert.deepEqual(await resolveEntryFile(deps, r.commit, by("standup.md")),
      { rel: "_transcripts/meetings/standup 2030-03-13.md", downloaded: false });
    assert.equal(existsSync(join(root, BACKLOG_DIR, "standup.md")), false);
    // Przetworzony tylko na GitHubie (brak kopii lokalnej) → plik backlogu wg reguły pobrania.
    assert.deepEqual(await resolveEntryFile(deps, r.commit, by("Quarterly.md")), { rel: `${BACKLOG_DIR}/Quarterly.md`, downloaded: true });
    assert.deepEqual(await resolveEntryFile(deps, r.commit, by("Corner Bistro.md")), { rel: `${BACKLOG_DIR}/Corner Bistro.md`, downloaded: true });
    assert.deepEqual(await resolveEntryFile(deps, r.commit, by("Corner Bistro.md")), { rel: `${BACKLOG_DIR}/Corner Bistro.md`, downloaded: false });
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("czas ostatniego fetcha = mtime FETCH_HEAD; brak pliku → null", async () => {
  const { root, deps } = scenario();
  try {
    assert.equal(await lastFetchAt(deps), null);
    put(root, ".git/FETCH_HEAD", "x\n");
    assert.equal(typeof await lastFetchAt(deps), "number");
  } finally { rmSync(root, { recursive: true, force: true }); }
});

// ── pomocnicze panelu ───────────────────────────────────────────────────────

test("panel: „+N new” po treści, data dd.mm, ścieżka w apostrofach, zbiór otwartych", async () => {
  const { git, root, deps } = scenario();
  try {
    const before = await scanBacklog(deps, { fetch: false });
    const after = await scanBacklog(deps, { fetch: true });
    assert.equal(countNew(before, after), 3); // Corner Bistro, Vendor Update, Demo (Quarterly i standup przetworzone)
    assert.equal(countNew(after, after), 0);
    assert.equal(countNew(null, after), 3);
    git.fetchFails = true;
  } finally { rmSync(root, { recursive: true, force: true }); }
  const now = new Date(2030, 2, 14);
  assert.equal(formatDay("2030-03-04", now), "04.03");
  assert.equal(formatDay("2025-12-31", now), "31.12.25");
  assert.equal(formatDay(null, now), "");
  assert.equal(quotePath("/v/_transcripts-backlog/Corner Bistro.md"), "'/v/_transcripts-backlog/Corner Bistro.md'");
  assert.equal(quotePath("/v/standup.md"), "'/v/standup.md'");
  assert.equal(quotePath("/v/it's.md"), "'/v/it'\\''s.md'");
  const sha = "a".repeat(40);
  assert.deepEqual(normalizeOpened([sha, sha, "x", 3, "B".repeat(40)]), [sha]);
  assert.deepEqual(normalizeOpened("nope"), []);
  assert.deepEqual(addOpened([sha], sha), [sha]);
  const many = Array.from({ length: OPENED_MAX }, (_, i) => i.toString(16).padStart(40, "0"));
  const added = addOpened(many, "f".repeat(40));
  assert.equal(added.length, OPENED_MAX);
  assert.equal(added[added.length - 1], "f".repeat(40));
});

// ── prawdziwy git (katalog tymczasowy, zdalne repo lokalne, bez sieci) ──────

const hasGit = (() => { try { execFileSync("git", ["--version"], { stdio: "ignore" }); return true; } catch { return false; } })();

test("limit czasu: zawieszony proces → GitError po limicie", async () => {
  const run = nodeGitRunner(process.cwd(), 150, "/bin/sleep");
  const t0 = Date.now();
  await assert.rejects(run(["5"]), /timed out/);
  assert.ok(Date.now() - t0 < 3000);
});

test("prawdziwy git: nazwa z polskimi znakami w NFD (zapis z Linuksa) pobiera się na macOS z core.precomposeunicode", { skip: !hasGit }, async () => {
  const base = vaultDir();
  const env = { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t" };
  const g = (cwd: string, ...a: string[]) => execFileSync("git", a, { cwd, env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  const saved = { GIT_CONFIG_GLOBAL: process.env.GIT_CONFIG_GLOBAL, GIT_CONFIG_NOSYSTEM: process.env.GIT_CONFIG_NOSYSTEM };
  process.env.GIT_CONFIG_GLOBAL = "/dev/null";
  process.env.GIT_CONFIG_NOSYSTEM = "1";
  try {
    const origin = join(base, "origin.git"), writer = join(base, "writer"), vault = join(base, "vault");
    const nfd = "Rozmowa z Violą omówienie OKR ów".normalize("NFD") + ".md";
    assert.notEqual(nfd, nfd.normalize("NFC"));
    g(base, "init", "-q", "--bare", "-b", "master", origin);
    g(base, "clone", "-q", origin, writer);
    put(writer, `${BACKLOG_DIR}/.gitkeep`, "");
    g(writer, "add", "."); g(writer, "commit", "-qm", "init"); g(writer, "push", "-q", "origin", "HEAD:master");
    g(base, "clone", "-q", origin, vault);
    g(vault, "config", "core.precomposeunicode", "true");
    // Pisarz jak puller na Linuksie: nazwa trafia do drzewa w NFD (bez precompose).
    g(writer, "config", "core.precomposeunicode", "false");
    put(writer, `${BACKLOG_DIR}/${nfd}`, noted("Rozmowa z Violą", "2030-12-08T08:00:00.000Z"));
    g(writer, "add", "."); g(writer, "commit", "-qm", "Add"); g(writer, "push", "-q", "origin", "HEAD:master");
    const deps: BacklogDeps = { git: nodeGitRunner(vault, 20_000), fs: nodeBacklogFs(vault), cache: new Map() };
    const r = await scanBacklog(deps, { fetch: true });
    const e = r.entries.find((x) => x.name.normalize("NFC") === nfd.normalize("NFC"))!;
    assert.ok(e, r.entries.map((x) => x.name).join("|"));
    const got = await resolveEntryFile(deps, r.commit, e);
    assert.equal(got.downloaded, true);
    assert.equal(blobSha(readFileSync(join(vault, ...got.rel.split("/")))), e.blob);
  } finally {
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    rmSync(base, { recursive: true, force: true });
  }
});

test("prawdziwy git: ⟳ i pobranie nie ruszają HEAD, indeksu ani zmian w drzewie (rozjechana, brudna gałąź)", { skip: !hasGit }, async () => {
  const base = vaultDir();
  const env = { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t" };
  const g = (cwd: string, ...a: string[]) => execFileSync("git", a, { cwd, env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  const saved = { GIT_CONFIG_GLOBAL: process.env.GIT_CONFIG_GLOBAL, GIT_CONFIG_NOSYSTEM: process.env.GIT_CONFIG_NOSYSTEM };
  process.env.GIT_CONFIG_GLOBAL = "/dev/null";
  process.env.GIT_CONFIG_NOSYSTEM = "1";
  try {
    const origin = join(base, "origin.git"), writer = join(base, "writer"), vault = join(base, "vault");
    g(base, "init", "-q", "--bare", "-b", "master", origin);
    g(base, "clone", "-q", origin, writer);
    put(writer, `${BACKLOG_DIR}/.gitkeep`, "");
    put(writer, `${BACKLOG_DIR}/Book Club.md`, noted("Book Club", "2030-02-27T17:00:00.000Z"));
    put(writer, "README.md", "v1\n");
    g(writer, "add", "."); g(writer, "commit", "-qm", "init"); g(writer, "push", "-q", "origin", "HEAD:master");
    g(base, "clone", "-q", origin, vault);
    // Vault: przetworzenie lokalne (niewypchnięte), cudza zmiana w drzewie, coś w indeksie.
    mkdirSync(join(vault, "_transcripts", "meetings"), { recursive: true });
    g(vault, "mv", `${BACKLOG_DIR}/Book Club.md`, "_transcripts/meetings/Book Club 2030-02-27.md");
    g(vault, "commit", "-qm", "process");
    put(vault, "README.md", "lokalna zmiana\n");
    put(vault, "notes.md", "staged\n"); g(vault, "add", "notes.md");
    // GitHub dostaje nowy plik (z linią Source).
    put(writer, `${BACKLOG_DIR}/Corner Bistro 2.md`, noted("Corner Bistro 2", "2030-03-14T12:30:00.000Z"));
    g(writer, "add", "."); g(writer, "commit", "-qm", "Add: Corner Bistro 2.md"); g(writer, "push", "-q", "origin", "HEAD:master");

    const head0 = g(vault, "rev-parse", "HEAD"), status0 = g(vault, "status", "--porcelain"), index0 = g(vault, "diff", "--cached", "--name-status");
    const deps: BacklogDeps = { git: nodeGitRunner(vault, 20_000), fs: nodeBacklogFs(vault), cache: new Map() };
    const r = await scanBacklog(deps, { fetch: true });
    assert.equal(r.fetch?.ok, true);
    assert.equal(r.commit, g(vault, "rev-parse", "origin/master").trim());
    assert.deepEqual(panelRows(r).map((e) => [e.name, e.processed, e.match]), [
      ["Corner Bistro 2.md", false, null], ["Book Club.md", true, "tresc"],
    ]);
    assert.equal(g(vault, "rev-parse", "HEAD"), head0);
    assert.equal(g(vault, "status", "--porcelain"), status0);
    assert.equal(g(vault, "diff", "--cached", "--name-status"), index0);
    assert.equal(typeof await lastFetchAt(deps), "number");

    const e = panelRows(r)[0];
    assert.deepEqual(await resolveEntryFile(deps, r.commit, e), { rel: e.path, downloaded: true });
    assert.equal(g(vault, "rev-parse", "HEAD"), head0);
    assert.equal(g(vault, "diff", "--cached", "--name-status"), index0);
    const status1 = g(vault, "status", "--porcelain", "-uall").split("\n").filter(Boolean);
    assert.ok(status1.includes(`?? "${BACKLOG_DIR}/Corner Bistro 2.md"`) || status1.includes(`?? ${BACKLOG_DIR}/Corner Bistro 2.md`), status1.join("|"));
    assert.equal(g(vault, "show", `HEAD:README.md`), "v1\n");
    assert.equal(readFileSync(join(vault, "README.md"), "utf8"), "lokalna zmiana\n");
  } finally {
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    rmSync(base, { recursive: true, force: true });
  }
});
