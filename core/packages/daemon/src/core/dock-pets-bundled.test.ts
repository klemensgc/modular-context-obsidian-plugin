import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { listPets, petSheet, readPetSheet, resetPetCache } from "./dock-pets";

/** The app's real Resources folder in the repo: the same files make-app.sh copies into the bundle. */
function findResources(): string {
  let d = process.cwd();
  for (let i = 0; i < 8; i++) {
    const r = join(d, "apps", "macos", "Resources");
    if (existsSync(join(r, "Pets"))) return r;
    d = dirname(d);
  }
  throw new Error("apps/macos/Resources not found above the working directory");
}
const RESOURCES = findResources();
const BUILTIN = ["first-principles", "glauka", "leverage", "offer", "understanding"];

function freshHome(): string {
  return mkdtempSync(join(tmpdir(), "mo-pets-bundled-"));
}

test("bundled pets: an empty home gets Glauka and the four advisors from the app resources", () => {
  const home = freshHome();
  try {
    resetPetCache();
    const pets = listPets(0, home, RESOURCES);
    assert.deepEqual(pets.map((p) => p.id).sort(), BUILTIN);
    const names = Object.fromEntries(pets.map((p) => [p.id, p.displayName]));
    assert.deepEqual(names, { "first-principles": "The Builder", glauka: "Glauka", leverage: "The Strategist", offer: "The Closer", understanding: "The Physicist" });
    for (const p of pets) {
      assert.equal(p.version, 2);
      assert.equal(p.sheet, `/assets/pet/${p.id}/sheet`);
      const s = petSheet(p.id, 0, home, RESOURCES);
      assert.ok(s && s.size > 1_000_000, `${p.id}: full sheet`);
      assert.equal(s?.contentType, "image/webp");
    }
    const owl = readPetSheet("glauka", 8 * 1024 * 1024, 0, home, RESOURCES);
    assert.ok(owl && owl.subarray(8, 12).toString("latin1") === "WEBP", "the phone gets the same Glauka sheet");
    assert.deepEqual(readPetSheet("glauka", 8 * 1024 * 1024, 0, home, RESOURCES), readFileSync(join(RESOURCES, "Pets/glauka/spritesheet.webp")));
    // An empty pets folder behaves like a missing one.
    mkdirSync(join(home, "pets"));
    resetPetCache();
    assert.deepEqual(listPets(0, home, RESOURCES).map((p) => p.id).sort(), BUILTIN);
  } finally {
    rmSync(home, { recursive: true, force: true });
    resetPetCache();
  }
});

test("bundled pets: the owner's own pet with the same id wins and their folder is not touched", () => {
  const home = freshHome();
  try {
    const dir = join(home, "pets", "my-owl");
    mkdirSync(dir, { recursive: true });
    const json = JSON.stringify({ id: "glauka", displayName: "My owl", spriteVersionNumber: 2, spritesheetPath: "s.webp" });
    writeFileSync(join(dir, "pet.json"), json);
    writeFileSync(join(dir, "s.webp"), "RIFF0000WEBPmine");
    resetPetCache();
    const pets = listPets(0, home, RESOURCES);
    assert.deepEqual(pets.map((p) => p.id).sort(), BUILTIN);
    assert.equal(pets.find((p) => p.id === "glauka")?.displayName, "My owl");
    assert.equal(petSheet("glauka", 0, home, RESOURCES)?.size, 16);
    assert.equal(readFileSync(join(dir, "pet.json"), "utf8"), json);
    assert.deepEqual(readdirSync(join(home, "pets")), ["my-owl"]);
  } finally {
    rmSync(home, { recursive: true, force: true });
    resetPetCache();
  }
});

test("bundled pets: outside the app (no resources) only the owner's folder counts", () => {
  const home = freshHome();
  try {
    resetPetCache();
    assert.deepEqual(listPets(0, home, ""), []);
    assert.equal(petSheet("glauka", 0, home, ""), null);
  } finally {
    rmSync(home, { recursive: true, force: true });
    resetPetCache();
  }
});
