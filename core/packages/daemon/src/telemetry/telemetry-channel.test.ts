/** Kanał raportów usługi z budowy: reguła `scripts/telemetry-channel.mjs` (adres `origin` klonu → kanał), jej odczyt
 *  z prawdziwego gita i stała wpisana w bundel (`SERVICE_CHANNEL`). Wysyłają tylko stable i candidate; dev tylko
 *  z tokenem deweloperskim; fork, kopia bez gita i każde inne źródło = other. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { buildChannel, channelForRemote, releaseChannel, repoFromRemote } from "../../scripts/telemetry-channel.mjs";
import { decide, type Channel } from "./gate";
import { channelFromBuild, SERVICE_CHANNEL } from "./service";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
// Sklejane: eksport publiczny przepina pełną nazwę repo prywatnego na repo wydania.
const PRIVATE = ["klemensgc", "modularos"].join("/");

test("reguła kanału: oficjalne repo publiczne = stable, oficjalne repo bet = candidate, prywatne = dev", () => {
  const table: [string, Channel][] = [
    ["https://github.com/klemensgc/modular-os-beta.git", "candidate"],
    ["https://github.com/klemensgc/modular-os-beta", "candidate"],
    ["git@github.com:klemensgc/modular-os-beta.git", "candidate"],
    ["ssh://git@github.com/klemensgc/modular-os-beta.git", "candidate"],
    ["https://github.com/KlemensGC/Modular-OS-Beta.git/", "candidate"],
    ["https://github.com/klemensgc/modular-os.git", "stable"],
    ["git@github.com:klemensgc/modular-os", "stable"],
    [`https://github.com/${PRIVATE}.git`, "dev"],
  ];
  for (const [url, ch] of table) assert.equal(channelForRemote(`${url}\n`), ch, url);
});

test("reguła kanału: fork, podobna nazwa, inny serwer, adres z loginem i śmieci = other", () => {
  for (const url of [
    "https://github.com/nora/modular-os-beta.git",
    "https://github.com/sam/modular-os.git",
    "https://github.com/klemensgc/modular-os-beta-fork.git",
    "https://github.com/klemensgc/modular-os-beta.git.bak",
    "https://github.com/klemensgc/modular-os-betax",
    "https://gitlab.com/klemensgc/modular-os-beta.git",
    "http://github.com/klemensgc/modular-os-beta.git",
    "https://nora@github.com/klemensgc/modular-os-beta.git",
    "https://github.com.example.org/klemensgc/modular-os-beta.git",
    "https://github.com/klemensgc/modular-os-beta/extra",
    "/tmp/modular-os-beta",
    "file:///tmp/klemensgc/modular-os-beta.git",
    "https://github.com/klemensgc/modular-os-beta.git https://github.com/x/y",
    "",
    "x".repeat(400),
  ]) assert.equal(channelForRemote(url), "other", url);
  assert.equal(channelForRemote(undefined), "other");
  assert.equal(channelForRemote(42), "other");
  assert.equal(repoFromRemote("https://github.com/klemensgc/.."), null);
  for (const bad of ["https://github.com/klemensgc/modular-os-beta/extra", "https://github.com/-x/modular-os-beta", "git@github.com:klemensgc/modular os"]) {
    assert.equal(repoFromRemote(bad), null, bad);
  }
  assert.equal(repoFromRemote("git@github.com:KlemensGC/Modular-OS-Beta.git"), "klemensgc/modular-os-beta");
});

function git(dir: string, ...args: string[]): void {
  execFileSync("git", ["-C", dir, ...args], { stdio: "ignore", env: { ...process.env, GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null" } });
}

test("kanał budowy z prawdziwego klonu: origin repo bet = candidate, fork = other, bez origin i bez gita = other", () => {
  const base = mkdtempSync(join(tmpdir(), "mo-tel-kanal-"));
  try {
    const clone = (name: string, origin: string | null) => {
      const d = join(base, name);
      mkdirSync(d);
      git(d, "init", "-q");
      if (origin !== null) git(d, "remote", "add", "origin", origin);
      return d;
    };
    assert.equal(buildChannel(clone("beta", "https://github.com/klemensgc/modular-os-beta.git")), "candidate");
    assert.equal(buildChannel(clone("public", "https://github.com/klemensgc/modular-os.git")), "stable");
    assert.equal(buildChannel(clone("private", `git@github.com:${PRIVATE}.git`)), "dev");
    assert.equal(buildChannel(clone("fork", "https://github.com/nora/modular-os-beta.git")), "other");
    // Inny zdalny niż origin wskazujący oficjalne repo nie zmienia kanału.
    const upstream = clone("upstream", "https://github.com/nora/modular-os-beta.git");
    git(upstream, "remote", "add", "upstream", "https://github.com/klemensgc/modular-os-beta.git");
    assert.equal(buildChannel(upstream), "other");
    assert.equal(buildChannel(clone("bez-origin", null)), "other");
    const plain = join(base, "bez-gita");
    mkdirSync(plain);
    assert.equal(buildChannel(plain, () => { throw new Error("not a git repository"); }), "other");
    assert.equal(buildChannel(join(base, "nie-ma")), "other");
  } finally { rmSync(base, { recursive: true, force: true }); }
});

test("stała w bundlu: ta budowa ma kanał z reguły; repo prywatne nigdy nie dostaje kanału, który wysyła", () => {
  const origin = (() => { try { return execFileSync("git", ["-C", root, "remote", "get-url", "origin"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }); } catch { return ""; } })();
  assert.equal(SERVICE_CHANNEL, channelForRemote(origin), "esbuild wpisał kanał z reguły");
  if (repoFromRemote(origin) === PRIVATE) assert.equal(SERVICE_CHANNEL, "dev");
  for (const v of [undefined, "", "Stable", "prod", 1]) assert.equal(channelFromBuild(v), "other", String(v));
  // Z tokenem, ramką aplikacji i pokazaną informacją: dev bez tokenu deweloperskiego i other są zamknięte.
  const open = (channel: Channel) => decide({
    token: "x", channel, devToken: false, sandbox: false, lockFile: false, envOff: false, fileOff: false, offSeen: false,
    remote: null, app: { enabled: true, noticeShown: true, noticeVersion: 1, usage: null }, noticeVersionRequired: 1,
  }).errors.open;
  assert.equal(open("candidate"), true);
  assert.equal(open("stable"), true);
  assert.equal(open("dev"), false);
  assert.equal(open("other"), false);
});

test("kanał gotowej aplikacji (.dmg): jawnie tylko stable albo candidate, brak zmiennej = reguła z origin, reszta przerywa", () => {
  assert.equal(releaseChannel({}), null);
  assert.equal(releaseChannel({ MO_RELEASE_CHANNEL: undefined }), null);
  assert.equal(releaseChannel({ MO_RELEASE_CHANNEL: "stable" }), "stable");
  assert.equal(releaseChannel({ MO_RELEASE_CHANNEL: "candidate" }), "candidate");
  for (const bad of ["", "dev", "other", "Stable", " candidate", "candidate\n", "beta", "prod"]) {
    assert.throws(() => releaseChannel({ MO_RELEASE_CHANNEL: bad }), /MO_RELEASE_CHANNEL must be stable or candidate/, JSON.stringify(bad));
  }
});

test("kanał gotowej aplikacji przez prawdziwą konfigurację esbuild: zmienna wygrywa z origin, zła wartość przerywa budowę", () => {
  const cfg = pathToFileURL(join(root, "esbuild.config.mjs")).href;
  const code = `const m = await import(${JSON.stringify(cfg)}); console.log(m.TELEMETRY_BUILD_CHANNEL + " " + m.DOCKD_BUILD.define.MO_TELEMETRY_BUILD_CHANNEL);`;
  const home = mkdtempSync(join(tmpdir(), "mo-tel-wydanie-"));
  try {
    const run = (extra: Record<string, string>) => spawnSync(process.execPath, ["--input-type=module", "-e", code], {
      cwd: root, encoding: "utf8", timeout: 60_000,
      env: { PATH: "/usr/bin:/bin", HOME: home, GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null", ...extra },
    });
    const origin = (() => { try { return execFileSync("git", ["-C", root, "remote", "get-url", "origin"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }); } catch { return ""; } })();
    const rule = channelForRemote(origin);
    const plain = run({});
    assert.equal(plain.status, 0, plain.stderr);
    assert.equal(plain.stdout.trim(), `${rule} "${rule}"`, "bez zmiennej: reguła z origin");
    for (const ch of ["candidate", "stable"]) {
      const r = run({ MO_RELEASE_CHANNEL: ch });
      assert.equal(r.status, 0, r.stderr);
      assert.equal(r.stdout.trim(), `${ch} "${ch}"`, `jawny kanał ${ch} trafia do define bundla`);
    }
    for (const bad of ["dev", "", "Candidate"]) {
      const r = run({ MO_RELEASE_CHANNEL: bad });
      assert.notEqual(r.status, 0, `MO_RELEASE_CHANNEL=${JSON.stringify(bad)} musi przerwać budowę`);
      assert.match(r.stderr, /MO_RELEASE_CHANNEL must be stable or candidate/);
      assert.equal(r.stdout, "");
    }
  } finally { rmSync(home, { recursive: true, force: true }); }
});
