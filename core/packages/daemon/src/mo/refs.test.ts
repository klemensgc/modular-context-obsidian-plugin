import test from "node:test";
import assert from "node:assert/strict";
import { envNameFor, parseEnvTemplate, parseRef, RefError, refsInEnv } from "./refs";

test("odwołania: NAME, mo://NAME/field, @label, op://", () => {
  assert.equal(parseRef("GITHUB_TOKEN").ref, "mo://GITHUB_TOKEN");
  assert.deepEqual(parseRef("mo://db/password"), { ref: "mo://db/password", kind: "name", name: "db", field: "password" });
  assert.equal(parseRef("@deploy").kind, "label");
  assert.equal(parseRef("op://Agents/GitHub/token").kind, "op");
  for (const bad of ["", "mo://", "a/b/c", "op://x", "@", "mo://a/b c", "op://a/b\nc"]) assert.throws(() => parseRef(bad), RefError, bad);
});

test("nazwy zmiennych: value → NAME, login → NAME_USERNAME / NAME_PASSWORD", () => {
  assert.equal(envNameFor("github-token", "value"), "GITHUB_TOKEN");
  assert.equal(envNameFor("db", "password"), "DB_PASSWORD");
  assert.equal(envNameFor("db", "username"), "DB_USERNAME");
  assert.equal(envNameFor("9lives", "text"), "_9LIVES");
});

test("plik szablonu: odwołania, zwykłe wpisy, komentarze, export, cudzysłowy", () => {
  const t = parseEnvTemplate("# c\nexport A=mo://X\nB='op://V/I/f'\nC=plain value # note\n\nD=\"quoted\"\n");
  assert.deepEqual(t.refs, [{ name: "A", ref: "mo://X" }, { name: "B", ref: "op://V/I/f" }]);
  assert.deepEqual(t.plain, { C: "plain value", D: "quoted" });
  assert.throws(() => parseEnvTemplate("not a line"), RefError);
});

test("odwołania w istniejącym środowisku", () => {
  assert.deepEqual(refsInEnv({ A: "mo://X", B: "x", C: "op://V/I/f" }), [{ name: "A", ref: "mo://X" }, { name: "C", ref: "op://V/I/f" }]);
});

test("szlif A4: op:// ze spacją w środku działa; wstrzyknięcia, znaki sterujące i bardzo długie odwołania — nie", () => {
  // Spacje w nazwach sejfów i pozycji 1Password są zwykłe — import zapisuje takie odwołania (ImportNames.opRef).
  assert.equal(parseRef("op://Private/Anthropic API/credential").ref, "op://Private/Anthropic API/credential");
  // Znaki powłoki nie są groźne (odwołanie nie trafia do powłoki ani do systemu plików — usługa porównuje napis),
  // więc „;”, „$( )” i „..” zostają zwykłymi znakami nazwy; ważne, że wynik jest dosłownie tym samym napisem.
  for (const odd of ["op://V/a;rm -rf ~/f", "op://V/$(whoami)/f", "op://../../etc/passwd", "op://V/`id`/f"]) {
    assert.equal(parseRef(odd).ref, odd);
    assert.equal(parseRef(odd).kind, "op");
  }
  const bad = [
    "op://V/I\nx/f", "op://V/I\tx/f", "op://V/ I/f", "op://V/I /f", "op://V//f", "op:///I/f", "op://V/I\u0000/f",
    "op://V/I‮/f", "op://V/I /f", "op://V/I x/f", "op://V/I​x/f", "op://V/I\u007f/f",
    `op://V/${"x".repeat(600)}/f`,
  ];
  for (const b of bad) assert.throws(() => parseRef(b), RefError, JSON.stringify(b.slice(0, 40)));
  // Komunikat błędu nie powtarza 600-znakowego odwołania w całości.
  assert.throws(() => parseRef(`op://V/${"x".repeat(600)}/f`), (e: Error) => e.message.length < 140);
  // mo://: tylko nazwa sejfu (bez spacji, „;”, „$( )”, „..”).
  for (const b of ["mo://A B", "mo://A;B", "mo://$(id)", "mo://../A", "mo://A/..", `mo://${"A".repeat(200)}`]) {
    assert.throws(() => parseRef(b), RefError, b.slice(0, 40));
  }
});
