/** Parzystość kroku 8: DockCore.listAgents() na faktach hosta daje bajt w bajt te same
 *  wiersze co dawny klej z main.ts (wyrocznia LegacyDock), razem z efektami ubocznymi
 *  collect(): kolejka nadzorcy (judge.want z ekranem), plan nudge i pamięć sesji.
 *  Bez hooków i bez ProcTable (ok=false) — reguły (b) i (c) nie mogą niczego zmienić. */
import test from "node:test";
import assert from "node:assert/strict";
import type { DockAgent } from "./core/dock-server";
import { coreFromFixture, legacyFromFixture, matrix, scenarios } from "./testing/fixtures";
import type { DockFixture } from "./testing/legacy-collect";

const noClient = (rows: DockAgent[]): DockAgent[] => rows.map(({ client: _c, ...r }) => r as DockAgent);

async function compare(fx: DockFixture) {
  const { legacy, judge: lj, registry: lr } = legacyFromFixture(fx);
  const { core, judge: cj, registry: cr } = await coreFromFixture(fx);
  try {
    const expected = legacy.listDockAgents();
    // WP-FOLLOW-CUSTOMIZE: `client` (klient sesji) to nowe pole demona, którego dawny klej nie znał.
    const actual = noClient(core.listAgents());
    assert.deepStrictEqual(actual, expected, fx.name);
    // Kolejka nadzorcy: te same żądania, ten sam ekran (od najstarszej linii).
    const strip = (w: typeof lj.wants) => w.map(({ screen, ...rest }) => rest);
    assert.deepStrictEqual(strip(cj.wants), strip(lj.wants), `${fx.name}: judge.want`);
    for (let i = 0; i < lj.wants.length; i++) {
      assert.equal(await cj.wants[i].screen(), await lj.wants[i].screen(), `${fx.name}: ekran #${i}`);
    }
    // Drugi odczyt (stan po pierwszym: archiwum zwolnione, pamięć sesji zasilona) też zgodny.
    assert.deepStrictEqual(noClient(core.listAgents()), legacy.listDockAgents(), `${fx.name}: drugi odczyt`);
    return { rows: actual.length };
  } finally {
    core.stop();
    lr.stop();
    cr.stop();
  }
}

for (const fx of scenarios()) {
  test(`parzystość: ${fx.name}`, async () => {
    const { rows } = await compare(fx);
    assert.ok(rows > 0, "scenariusz bez wierszy niczego nie sprawdza");
  });
}

test("parzystość: scenariusze pokrywają kluczowe sytuacje", async () => {
  const all: DockAgent[] = [];
  for (const fx of scenarios()) {
    const { legacy, registry } = legacyFromFixture(fx);
    all.push(...legacy.listDockAgents());
    registry.stop();
  }
  const has = (p: (a: DockAgent) => boolean, what: string) => assert.ok(all.some(p), what);
  has((a) => a.group === "working" && a.inPlugin, "working w terminalu");
  has((a) => a.group === "needs" && a.detail.kind === "answer", "needs z pytaniem");
  has((a) => a.group === "done" && a.inPlugin, "done");
  has((a) => a.group === "terminal", "zwykły shell");
  has((a) => a.id.startsWith("c:") && a.where.startsWith("Terminal"), "sesja c: w Terminalu");
  has((a) => a.where.startsWith("Obsidian 2"), "drugi widok");
  has((a) => a.where.startsWith("background"), "sesja w tle");
  has((a) => a.where === "Obsidian · closed terminal", "zamknięty terminal");
  has((a) => !!a.closed, "zamknięty wiersz z pamięci");
  has((a) => a.detail.text.startsWith("workflow "), "workflow w toku");
  has((a) => a.detail.kind === "confirm", "czekający dialog");
  has((a) => a.networkError === true && a.canRetry === true, "błąd sieci z retry");
  has((a) => a.canPrompt === true, "gotowy do promptu");
  has((a) => !!a.nudge, "zaplanowany nudge");
});

test("parzystość: generowana macierz faktów (300 przypadków)", async () => {
  const groups = new Map<string, number>();
  let rows = 0, prompt = 0, retry = 0, nudge = 0;
  for (let seed = 1; seed <= 300; seed++) {
    const fx = matrix(seed);
    await compare(fx);
    const { legacy, registry } = legacyFromFixture(fx);
    for (const a of legacy.listDockAgents()) {
      rows++;
      groups.set(a.group, (groups.get(a.group) ?? 0) + 1);
      if (a.canPrompt) prompt++;
      if (a.canRetry) retry++;
      if (a.nudge) nudge++;
    }
    registry.stop();
  }
  // Macierz ma sens tylko, gdy naprawdę różnicuje wiersze.
  assert.ok(rows > 500, `za mało wierszy: ${rows}`);
  for (const g of ["needs", "working", "done", "idle", "terminal"]) assert.ok((groups.get(g) ?? 0) > 10, `grupa ${g}: ${groups.get(g) ?? 0}`);
  assert.ok(prompt > 0 && retry > 0 && nudge > 0, `canPrompt ${prompt}, canRetry ${retry}, nudge ${nudge}`);
});
