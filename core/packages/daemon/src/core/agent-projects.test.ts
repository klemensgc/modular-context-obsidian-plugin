/** Runda nocna (WP-NOC K.1, K.2, K.8): wyliczanie projektu z `cwd` na prawdziwym fs w tymczasowym `$HOME`
 *  (/private/tmp/mo-noc-demon-*), przypisania, etykiety, grupy, rollup, kolejność i limit, magazyn
 *  agent-projects.json. Bez procesu git — repozytoria to same pliki `.git`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  AGENT_ASSIGN_MAX, AgentProjectStore, AgentProjects, ProjectError, buildProjectRows, branchFromHead, projectLabelMap, rowProjectState,
  type ProjectCandidate, type ProjectMember,
} from "./agent-projects";
import { ProjectRegistry, projectIdFor } from "./projects";
import type { DockAgent, DockGroup } from "./dock-server";

function sandbox(t: { after(fn: () => void): void }) {
  const H = mkdtempSync("/private/tmp/mo-noc-demon-ap-");
  t.after(() => rmSync(H, { recursive: true, force: true }));
  const mk = (p: string) => { mkdirSync(join(H, p), { recursive: true }); return join(H, p); };
  const put = (p: string, text: string) => { mkdirSync(join(H, p, ".."), { recursive: true }); writeFileSync(join(H, p), text); };
  // repo z .git/ (gałąź main)
  mk("Desktop/repo/src/a");
  put("Desktop/repo/.git/HEAD", "ref: refs/heads/main\n");
  // worktree: plik .git → .git/worktrees/wt z commondir → repo główne (gałąź feature)
  mk("Desktop/wt/lib");
  put("Desktop/wt/.git", `gitdir: ${join(H, "Desktop/repo/.git/worktrees/wt")}\n`);
  put("Desktop/repo/.git/worktrees/wt/commondir", "../..\n");
  put("Desktop/repo/.git/worktrees/wt/HEAD", "ref: refs/heads/feature\n");
  // submoduł: gitdir w .git/modules bez commondir → własny korzeń (odłączony HEAD)
  mk("Desktop/repo/sub/x");
  put("Desktop/repo/sub/.git", "gitdir: ../.git/modules/sub\n");
  put("Desktop/repo/.git/modules/sub/HEAD", "0123456789abcdef0123456789abcdef01234567\n");
  // folder na Pulpicie bez gita
  mk("Desktop/Big/a/b");
  // szum, wrażliwe, sam folder
  mk(".config/one/x");
  mk("Library/x");
  mk("proj/x");
  mk("judge");
  mk("dock");
  return { H, mk, put };
}

function service(H: string, over: Partial<ConstructorParameters<typeof AgentProjects>[0]> = {}) {
  const registry = new ProjectRegistry(join(H, "dock/projects.json"), { home: H, exclude: [join(H, "dock")] });
  return new AgentProjects({ file: join(H, "dock/agent-projects.json"), home: H, exclude: [join(H, "dock")], registry,
    neutral: () => [join(H, "judge")], ...over });
}

let n = 0;
function row(cwd: string, group: DockGroup = "idle", over: Partial<DockAgent> = {}): DockAgent {
  n++;
  return { id: `c:aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`, sessionId: `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`,
    name: `r${n}`, glyphSvg: "", group, kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 0,
    elapsedMs: null, inPlugin: false, active: false, workflows: [], where: "test", verdict: null, judging: false, empty: false, nudge: null,
    lastNudge: null, cwd, lastActive: 1000, closed: false, ...over };
}

test("resolver: repo z .git/, worktree przez commondir, submoduł, Pulpit, szum, poza $HOME, $HOME, wrażliwe, sam folder, sędzia", async (t) => {
  const { H } = sandbox(t);
  const p = service(H);
  await p.load();
  const r = (rel: string) => p.resolver.resolve(rel.startsWith("/") ? rel : join(H, rel));
  const repo = join(H, "Desktop/repo");
  const a = await r("Desktop/repo/src/a");
  assert.deepEqual([a?.id, a?.root, a?.kind], [projectIdFor(repo), repo, "repo"]);
  assert.equal(await p.resolver.branch(a!.checkoutGitDir), "main");
  const wt = await r("Desktop/wt/lib");
  assert.deepEqual([wt?.root, wt?.kind], [repo, "repo"], "worktree należy do repo głównego");
  assert.equal(await p.resolver.branch(wt!.checkoutGitDir), "feature", "gałąź własnego checkoutu");
  const sub = await r("Desktop/repo/sub/x");
  assert.equal(sub?.root, join(H, "Desktop/repo/sub"), "submoduł bez commondir = własny korzeń");
  assert.equal(await p.resolver.branch(sub!.checkoutGitDir), "@0123456");
  const big = await r("Desktop/Big/a/b");
  assert.deepEqual([big?.root, big?.kind], [join(H, "Desktop/Big"), "folder"], "folder na Pulpicie");
  assert.equal(big?.checkoutGitDir, null);
  assert.equal((await r("proj/x"))?.root, join(H, "proj/x"), "sam folder");
  for (const bad of [".config/one/x", "Library/x", "judge", "dock", "/private/tmp", H, "nie/ma"]) assert.equal(await r(bad), null, bad);
});

test("resolver: rejestr (najdłuższy prefiks) wygrywa z gitem; peek = pudło, potem trafienie", async (t) => {
  const { H } = sandbox(t);
  const p = service(H);
  await p.load();
  const src = join(H, "Desktop/repo/src");
  assert.equal(p.resolver.peek(join(src, "a")), undefined, "pudło przy pierwszym odczycie");
  await p.resolver.idle();
  assert.equal(p.resolver.peek(join(src, "a"))?.root, join(H, "Desktop/repo"));
  assert.equal((await p.registry!.add(src)).ok, true);
  p.resolver.invalidate();
  const hit = await p.resolver.resolve(join(src, "a"));
  assert.deepEqual([hit?.id, hit?.root, hit?.kind], [projectIdFor(src), src, "folder"]);
});

test("przypisanie > fact.projectId > cwd; znacznik hosta zapisany jako przypisanie sesji", async (t) => {
  const { H, mk } = sandbox(t);
  const p = service(H);
  await p.load();
  mk("vault");
  const g = await p.group({ name: "Quarterly", cwd: join(H, "vault") }, () => []);
  const big = await p.resolver.resolve(join(H, "Desktop/Big"));
  const r1 = row(join(H, "Desktop/repo"));
  const r2 = row(join(H, "Desktop/repo"), "idle", { id: "p:0:2" });
  const r3 = row(join(H, "Desktop/repo"));
  await p.store.setAssign(r1.sessionId!, g.id);
  const facts = new Map([[r1.id, big!.id], [r2.id, g.id]]);
  const v = await p.view([r1, r2, r3], facts);
  assert.deepEqual(v.rows.map((a) => a.project?.id), [g.id, g.id, projectIdFor(join(H, "Desktop/repo"))]);
  assert.equal(v.rows[0].project?.label, "Quarterly");
  assert.equal(v.rows[2].branch, "main");
  await p.store.flush();
  assert.equal(p.store.assignment(r2.sessionId)?.project, g.id, "krok 1 zapisuje przypisanie");
  // Nieznany projekt w przypisaniu nie wygrywa.
  await p.store.setAssign(r3.sessionId!, "g_00000000");
  assert.equal(p.decorate([r3]).rows[0].project?.id, projectIdFor(join(H, "Desktop/repo")));
});

test("etykiety: kolizje nazw katalogów → rodzic/nazwa; rename i reset; grupa zawsze z nazwą", async (t) => {
  const c = (id: string, cwd: string, name: string | null = null): ProjectCandidate =>
    ({ id, kind: "folder", cwd, name, pinned: true, branch: null, canSpawn: true, registry: null });
  const labels = projectLabelMap([c("p_00000001", "/u/a/x"), c("p_00000002", "/u/b/x"), c("p_00000003", "/u/c/y"), c("g_00000004", "/u/a/x", "Grupa")]);
  assert.deepEqual([...labels.values()], ["a/x", "b/x", "y", "Grupa"]);

  const { H } = sandbox(t);
  const p = service(H);
  await p.load();
  const rows = [row(join(H, "Desktop/Big/a"), "working")];
  const id = projectIdFor(join(H, "Desktop/Big"));
  assert.equal((await p.rename({ id, name: "  Kampania  " }, () => rows)).label, "Kampania");
  assert.equal((await p.rename({ id, name: null }, () => rows)).label, "Big", "null = etykieta automatyczna");
  assert.equal((await p.rename({ id, name: "" }, () => rows)).name, null);
  for (const [body, code] of [[{ id: "x", name: "a" }, 400], [{ id, name: "a\nb" }, 400], [{ id, name: "x".repeat(49) }, 400], [{ id: "p_ffffffff", name: "a" }, 404]] as const) {
    await assert.rejects(p.rename(body as Record<string, unknown>, () => rows), (e: unknown) => e instanceof ProjectError && e.status === code, JSON.stringify(body));
  }
  const g = await p.group({ name: "G", cwd: join(H, "proj/x") }, () => rows);
  await assert.rejects(p.rename({ id: g.id, name: null }, () => rows), (e: unknown) => e instanceof ProjectError && e.body.error === "bad-name");
  assert.equal((await p.rename({ id: g.id, name: "G2" }, () => rows)).label, "G2");
});

test("grupy: walidacja cwd i nazwy, limit 32 (409), usunięcie kasuje przypisania", async (t) => {
  const { H } = sandbox(t);
  const p = service(H);
  await p.load();
  for (const [body, err] of [[{ name: "A", cwd: join(H, "Library/x") }, "bad-path"], [{ name: "A", cwd: "/private/tmp" }, "bad-path"], [{ name: "A", cwd: "rel" }, "bad-path"],
    [{ name: "", cwd: join(H, "proj/x") }, "bad-name"], [{ cwd: join(H, "proj/x") }, "bad-name"]] as const) {
    await assert.rejects(p.group(body as Record<string, unknown>, () => []), (e: unknown) => e instanceof ProjectError && e.body.error === err, JSON.stringify(body));
  }
  const first = await p.group({ name: "G0", cwd: join(H, "proj/x") }, () => []);
  assert.equal(first.kind, "group");
  assert.equal(first.pinned, true);
  assert.match(first.id, /^g_[0-9a-f]{8}$/);
  for (let i = 1; i < 32; i++) await p.store.addGroup(`G${i}`, join(H, "proj/x"));
  await assert.rejects(p.group({ name: "G32", cwd: join(H, "proj/x") }, () => []), (e: unknown) => e instanceof ProjectError && e.status === 409 && e.body.error === "limit");
  await p.store.setAssign("s1", first.id);
  await p.remove({ id: first.id });
  assert.equal(p.store.assignment("s1"), null);
  await assert.rejects(p.remove({ id: first.id }), (e: unknown) => e instanceof ProjectError && e.status === 404);
  await assert.rejects(p.remove({ id: "zzz" }), (e: unknown) => e instanceof ProjectError && e.status === 400);
});

test("rollup: needs > stuck (reguła strony) > working > done > idle (+ terminal) > empty; zamknięte i puste się nie liczą", () => {
  const base = { verdict: null, detail: { kind: "doing" as const, text: "" }, empty: false, closed: false, lastActive: 1 };
  assert.equal(rowProjectState({ ...base, group: "needs" }), "needs");
  assert.equal(rowProjectState({ ...base, group: "working", verdict: "stuck" }), "stuck");
  assert.equal(rowProjectState({ ...base, group: "idle", detail: { kind: "error", text: "" } }), "stuck");
  assert.equal(rowProjectState({ ...base, group: "terminal" }), "idle");
  assert.equal(rowProjectState({ ...base, group: "working", closed: true }), null);
  assert.equal(rowProjectState({ ...base, group: "working", empty: true }), null);
  const c = (id: string): ProjectCandidate => ({ id, kind: "folder", cwd: `/u/${id}`, name: null, pinned: false, branch: null, canSpawn: true, registry: null });
  const cands = new Map(["p_00000001", "p_00000002", "p_00000003", "p_00000004", "p_00000005"].map((id) => [id, c(id)]));
  cands.get("p_00000005")!.pinned = true;
  const m = (id: string, group: DockGroup, over: Partial<ProjectMember["row"]> = {}): ProjectMember =>
    ({ projectId: id, row: { ...base, group, ...over } });
  const rows = buildProjectRows(cands, [
    m("p_00000001", "idle"), m("p_00000001", "working"),
    m("p_00000002", "done"), m("p_00000002", "needs", { lastActive: 5 }),
    m("p_00000003", "working", { detail: { kind: "stuck", text: "" } }),
    m("p_00000004", "working", { closed: true, lastActive: 0 }),
  ], 10 * 24 * 3600_000);
  assert.deepEqual(rows.map((r) => [r.id, r.state]), [["p_00000002", "needs"], ["p_00000003", "stuck"], ["p_00000001", "working"], ["p_00000005", "empty"]],
    "zamknięty sprzed doby i bez przypięcia wypada");
  assert.deepEqual(rows[0].counts, { needs: 1, stuck: 0, working: 0, done: 1, idle: 0, open: 2 });
  assert.equal(rows[0].lastActive, 5);
  assert.equal(rows[3].lastUsedAt, 0);
});

test("kolejność: ranga → lastActive malejąco → etykieta; najwyżej 40; zamknięte z ostatniej doby trzymają projekt", () => {
  const now = 100 * 3600_000;
  const cands = new Map<string, ProjectCandidate>();
  const members: ProjectMember[] = [];
  for (let i = 0; i < 45; i++) {
    const id = `p_${String(i).padStart(8, "0")}`;
    cands.set(id, { id, kind: "folder", cwd: `/u/z${String(i).padStart(2, "0")}`, name: null, pinned: false, branch: null, canSpawn: true, registry: null });
    members.push({ projectId: id, row: { group: "idle", verdict: null, detail: { kind: "doing", text: "" }, empty: false, closed: i >= 40, lastActive: i >= 40 ? now - 3600_000 : (i % 3) } });
  }
  const rows = buildProjectRows(cands, members, now);
  assert.equal(rows.length, 40);
  assert.equal(rows[0].state, "idle");
  assert.equal(rows.filter((r) => r.state === "empty").length, 0, "zamknięte z doby wchodzą, ale jako empty spadają za idle i odpadają przez limit");
  const all = buildProjectRows(cands, members, now, undefined, 100);
  assert.equal(all.length, 45);
  assert.deepEqual(all.slice(40).map((r) => r.state), ["empty", "empty", "empty", "empty", "empty"]);
  const idle = all.filter((r) => r.state === "idle");
  for (let i = 1; i < idle.length; i++) {
    const a = idle[i - 1], b = idle[i];
    assert.ok(a.lastActive! > b.lastActive! || (a.lastActive === b.lastActive && a.label < b.label), `${a.label} przed ${b.label}`);
  }
});

test("magazyn: 0600, version 1, nieznane pola zachowane, uszkodzony → .bad-*, przycinanie do 2000 przypisań (najstarsze wypadają)", async (t) => {
  const { H } = sandbox(t);
  const file = join(H, "dock/agent-projects.json");
  const assign: Record<string, { project: string; at: number }> = {};
  for (let i = 0; i < AGENT_ASSIGN_MAX + 100; i++) assign[`s${i}`] = { project: "g_0000000a", at: i };
  writeFileSync(file, JSON.stringify({ version: 1, future: { x: 1 }, names: { p_00000001: "N", bad: "x" }, groups: [{ id: "g_0000000a", name: "A", cwd: join(H, "proj/x"), createdAt: 1, extra: true }], assign }));
  const s = new AgentProjectStore(file, { now: () => 5_000_000 });
  await s.load();
  assert.equal(s.assignCount, AGENT_ASSIGN_MAX);
  assert.equal(s.assignment("s0"), null, "najstarsze wypadły");
  assert.equal(s.assignment(`s${AGENT_ASSIGN_MAX + 99}`)?.project, "g_0000000a");
  await s.setAssign("nowy", "g_0000000a");
  await s.flush();
  assert.equal(s.assignCount, AGENT_ASSIGN_MAX);
  assert.equal(s.assignment("s100"), null);
  const disk = JSON.parse(readFileSync(file, "utf8"));
  assert.equal(disk.version, 1);
  assert.deepEqual(disk.future, { x: 1 }, "nieznane pole pliku zachowane");
  assert.equal(disk.groups[0].extra, true, "nieznane pole wpisu zachowane");
  assert.deepEqual(disk.names, { p_00000001: "N" });
  assert.equal(statSync(file).mode & 0o777, 0o600);
  writeFileSync(file, "{nie json");
  await s.load();
  assert.equal(s.assignCount, 0);
  assert.ok(readdirSync(join(H, "dock")).some((f) => f.startsWith("agent-projects.json.bad-")));
  assert.equal(existsSync(file), false);
});

test("gałąź z HEAD: ref → nazwa, sha → @7, śmieci → null", () => {
  assert.equal(branchFromHead("ref: refs/heads/feature/x\n"), "feature/x");
  assert.equal(branchFromHead("ref: refs/remotes/o/m"), "remotes/o/m");
  assert.equal(branchFromHead("0123456789abcdef0123456789abcdef01234567"), "@0123456");
  assert.equal(branchFromHead("garbage"), null);
  assert.equal(branchFromHead(null), null);
});

test("add (przypięcie) jak D1 §7.3: nadzbiór ProjectView, existed, bad-path z reason, bad-name; remove nieprzypiętego p_ → 404", async (t) => {
  const { H } = sandbox(t);
  const p = service(H);
  await p.load();
  const r = await p.add({ cwd: join(H, "Desktop/repo"), name: "Repo" }, () => []);
  assert.equal(r.existed, false);
  for (const k of ["id", "label", "cwd", "lastUsedAt", "mode", "trusted"]) assert.ok(k in r.project, k);
  assert.deepEqual([r.project.label, r.project.kind, r.project.pinned, r.project.branch, r.project.canSpawn, r.project.state], ["Repo", "repo", true, "main", true, "empty"]);
  assert.equal((await p.add({ cwd: join(H, "Desktop/repo") }, () => [])).existed, true);
  await assert.rejects(p.add({ cwd: join(H, "Library/x") }, () => []), (e: unknown) => e instanceof ProjectError && e.body.error === "bad-path" && e.body.reason === "sensitive");
  await assert.rejects(p.add({ cwd: H }, () => []), (e: unknown) => e instanceof ProjectError && e.body.reason === "home-root");
  await assert.rejects(p.add({ cwd: join(H, "proj/x"), name: "a\u0007" }, () => []), (e: unknown) => e instanceof ProjectError && e.body.error === "bad-name");
  await assert.rejects(p.remove({ id: projectIdFor(join(H, "proj/x")) }), (e: unknown) => e instanceof ProjectError && e.status === 404);
  await p.remove({ id: r.project.id });
});

test("magazyn grup: plik nieczytelny (brak uprawnień) → log, zapis zablokowany, automatyczne przypisanie nie nadpisuje grup", async () => {
  const { chmod, mkdtemp, readFile, writeFile } = await import("node:fs/promises");
  const d = await mkdtemp("/private/tmp/mo-ap-nieczytelny-");
  const file = join(d, "agent-projects.json");
  const body = JSON.stringify({ version: 1, names: {}, assign: {},
    groups: [{ id: "g_0000aaaa", name: "Stara", cwd: "/Users/x/a", createdAt: 1, paths: ["/Users/x/a", "/Users/x/b"] }] });
  await writeFile(file, body);
  await chmod(file, 0o000);
  const logs: string[] = [];
  const s = new AgentProjectStore(file, { log: (e: string) => logs.push(e) });
  try {
    await s.load();
    assert.equal(s.unreadableCode, "EACCES");
    // To samo wywołanie, które dekoracja wiersza robi w tle (bez gestu).
    await assert.rejects(s.setAssign("sess-12345678", "g_0000aaaa"), (e: unknown) => e instanceof ProjectError && e.status === 503);
    await assert.rejects(s.addGroup("Nowa", "/Users/x/c"), (e: unknown) => e instanceof ProjectError && e.status === 503);
    assert.equal(s.groups().length, 0, "zmiana odrzucona nie zostaje w pamięci");
    assert.equal(s.assignment("sess-12345678"), null);
  } finally {
    await chmod(file, 0o600);
  }
  assert.equal(await readFile(file, "utf8"), body, "plik nietknięty");
  assert.ok(logs.includes("agent-projects.read-error"), JSON.stringify(logs));
});

test("magazyn grup: nieudany zapis → błąd 503 do wywołującego i zmiana cofnięta w pamięci; po restarcie bez zmian", async () => {
  const { chmod, mkdtemp } = await import("node:fs/promises");
  const d = await mkdtemp("/private/tmp/mo-ap-zapis-");
  const file = join(d, "agent-projects.json");
  const s = new AgentProjectStore(file);
  await s.load();
  const kept = await s.addGroup("Zostaje", "/Users/x/a");
  await chmod(d, 0o555);
  try {
    await assert.rejects(s.addGroup("Nowa", "/Users/x/b"), (e: unknown) => e instanceof ProjectError && e.status === 503 && e.body.error === "save-failed");
    await assert.rejects(s.renameGroup(kept.id, "Inna"), (e: unknown) => e instanceof ProjectError && e.status === 503);
    await assert.rejects(s.setName("p_0123abcd", "Etykieta"), (e: unknown) => e instanceof ProjectError && e.status === 503);
    await assert.rejects(s.removeGroup(kept.id), (e: unknown) => e instanceof ProjectError && e.status === 503);
  } finally {
    await chmod(d, 0o755);
  }
  assert.deepEqual(s.groups().map((g) => g.name), ["Zostaje"]);
  assert.equal(s.names().size, 0);
  const again = new AgentProjectStore(file);
  await again.load();
  assert.deepEqual(again.groups().map((g) => g.name), ["Zostaje"]);
  // Po ustąpieniu awarii zapis działa jak zwykle.
  await s.addGroup("Nowa", "/Users/x/b");
  const third = new AgentProjectStore(file);
  await third.load();
  assert.deepEqual(third.groups().map((g) => g.name), ["Zostaje", "Nowa"]);
});

test("plik grup nieczytelny albo niezapisywalny: rev stały w kolejnych odczytach, przypisanie w tle bez ponowień, jeden wpis w dzienniku", async (t) => {
  const { chmodSync } = await import("node:fs");
  for (const mode of ["nieczytelny", "niezapisywalny"] as const) {
    const { H } = sandbox(t);
    const file = join(H, "dock/agent-projects.json");
    writeFileSync(file, JSON.stringify({ version: 1, names: {}, groups: [], assign: {} }));
    const logs: string[] = [];
    let clock = 1_000_000;
    const p = service(H, { log: (e: string) => logs.push(e), now: () => clock });
    if (mode === "nieczytelny") chmodSync(file, 0o000);
    try {
      await p.load();
      if (mode === "niezapisywalny") chmodSync(join(H, "dock"), 0o555);
      const repo = await p.resolver.resolve(join(H, "Desktop/repo"));
      const r = row(join(H, "Desktop/repo"));
      const facts = new Map([[r.id, repo!.id]]);
      assert.equal(p.decorate([r], facts).rows[0].project?.id, repo!.id, `${mode}: wiersz ma projekt znacznika`);
      await p.store.flush();
      const rev = p.store.rev;
      for (let i = 0; i < 5; i++) {
        clock += 1000;
        assert.equal(p.decorate([r], facts).rows[0].project?.id, repo!.id);
        await p.store.flush();
        assert.equal(p.store.rev, rev, `${mode}: rev bez zmian przy odczycie ${i}`);
      }
      assert.ok(logs.filter((e) => e === "agent-projects.write-error").length <= 1, `${mode}: ${JSON.stringify(logs)}`);
      assert.equal(p.store.assignment(r.sessionId), null);
      if (mode === "niezapisywalny") {
        // Po ustąpieniu awarii i przerwie przypisanie w tle wraca.
        chmodSync(join(H, "dock"), 0o755);
        clock += 61_000;
        p.decorate([r], facts);
        await p.store.flush();
        assert.equal(p.store.assignment(r.sessionId)?.project, repo!.id);
      }
    } finally {
      chmodSync(join(H, "dock"), 0o755);
      chmodSync(file, 0o600);
    }
  }
});
