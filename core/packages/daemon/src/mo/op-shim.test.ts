// Nakładka `op` → `mo` (plan.md 2B, apps/macos/Resources/vault/op-shim.sh). Piaskownica /private/tmp/mo-sejf-shim-*
// z PATH ustawionym tylko dla testu: atrapa `mo` (zapisuje argumenty do pliku, kod zależny od odwołania), atrapa
// „prawdziwego op” w dalszym katalogu i druga kopia nakładki (sprawdza, że nakładka nie woła samej siebie).
// Żadnych prawdziwych sekretów, żadnego prawdziwego op ani mo.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = process.env.MC_DAEMON_ROOT ?? resolve(__dirname, "../..");
const shim = resolve(root, "../../../apps/macos/Resources/vault/op-shim.sh");

const FAKE_MO = `#!/bin/bash
echo "mo $*" >> "$SHIM_LOG"
for a in "$@"; do case "$a" in *unknown*) exit 124 ;; *deny*) exit 121 ;; esac; done
if [ "$1" = run ]; then
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done; shift
  exec "$@"
fi
echo "[fake value]"
`;
const FAKE_OP = `#!/bin/bash
echo "op\${*:+ $*}" >> "$SHIM_LOG"
exit 7
`;

function sandbox(withRealOp = true) {
  const dir = mkdtempSync("/private/tmp/mo-sejf-shim-");
  for (const d of ["bin", "shim2", "real", "tools"]) mkdirSync(join(dir, d));
  copyFileSync(shim, join(dir, "bin/op")); chmodSync(join(dir, "bin/op"), 0o755);
  copyFileSync(shim, join(dir, "shim2/op")); chmodSync(join(dir, "shim2/op"), 0o755);
  writeFileSync(join(dir, "tools/mo"), FAKE_MO, { mode: 0o755 });
  if (withRealOp) writeFileSync(join(dir, "real/op"), FAKE_OP, { mode: 0o755 });
  const log = join(dir, "log.txt");
  writeFileSync(log, "");
  const run = (args: string[], extra: Record<string, string> = {}) => {
    const r = spawnSync(join(dir, "bin/op"), args, {
      encoding: "utf8", timeout: 20_000, cwd: dir,
      env: { PATH: [join(dir, "bin"), join(dir, "shim2"), join(dir, "tools"), join(dir, "real"), "/usr/bin", "/bin"].join(":"), SHIM_LOG: log, HOME: dir, ...extra },
    });
    return { code: r.status, out: r.stdout, err: r.stderr, log: readFileSync(log, "utf8").trim().split("\n").filter(Boolean) };
  };
  return { dir, run, done: () => rmSync(dir, { recursive: true, force: true }) };
}

test("op-shim: plik nakładki istnieje i ma znacznik", () => {
  assert.ok(existsSync(shim), shim);
  assert.match(readFileSync(shim, "utf8").slice(0, 512), /modularOS op-shim/);
});

test("op-shim: op read → mo read --reveal, bez prawdziwego op", () => {
  const s = sandbox();
  try {
    let r = s.run(["read", "op://Agents/GitHub/token"]);
    assert.equal(r.code, 0); assert.equal(r.out, "[fake value]\n");
    assert.deepEqual(r.log, ["mo read --reveal op://Agents/GitHub/token"]);
    r = s.run(["read", "-n", "op://Agents/GitHub/token"]);
    assert.deepEqual(r.log.slice(1), ["mo read --reveal -n op://Agents/GitHub/token"]);
  } finally { s.done(); }
});

test("op-shim: odwołanie spoza spisu (124) i nieznana flaga → całe wywołanie do prawdziwego op", () => {
  const s = sandbox();
  try {
    let r = s.run(["read", "op://Private/unknown/password"]);
    assert.equal(r.code, 7);
    assert.deepEqual(r.log, ["mo read --reveal op://Private/unknown/password", "op read op://Private/unknown/password"]);
    r = s.run(["read", "--out-file", "x", "op://A/B/c"]);
    assert.deepEqual(r.log.slice(2), ["op read --out-file x op://A/B/c"]);
  } finally { s.done(); }
});

test("op-shim: odmowa (121) nie przechodzi do op", () => {
  const s = sandbox();
  try {
    const r = s.run(["read", "op://A/deny/x"]);
    assert.equal(r.code, 121);
    assert.deepEqual(r.log, ["mo read --reveal op://A/deny/x"]);
  } finally { s.done(); }
});

test("op-shim: op run → próba na /usr/bin/true, potem mo run z tym samym poleceniem", () => {
  const s = sandbox();
  try {
    writeFileSync(join(s.dir, ".env.tpl"), "TOKEN=op://Agents/GitHub/token\n");
    const r = s.run(["run", "--env-file", ".env.tpl", "--no-masking", "--", "/bin/echo", "hello world"]);
    assert.equal(r.code, 0); assert.equal(r.out, "hello world\n");
    assert.deepEqual(r.log, [
      "mo run --env-file .env.tpl --no-mask -- /usr/bin/true",
      "mo run --env-file .env.tpl --no-mask -- /bin/echo hello world",
    ]);
    const r2 = s.run(["run", "--env-file=.env.tpl", "--", "/usr/bin/true"]);
    assert.equal(r2.code, 0);
    assert.equal(r2.log[2], "mo run --env-file .env.tpl -- /usr/bin/true");
  } finally { s.done(); }
});

test("op-shim: kod 124 samego polecenia nie uruchamia go drugi raz przez op", () => {
  const s = sandbox();
  try {
    const r = s.run(["run", "--", "/bin/sh", "-c", "exit 124"]);
    assert.equal(r.code, 124);
    assert.deepEqual(r.log, ["mo run -- /usr/bin/true", "mo run -- /bin/sh -c exit 124"]);
  } finally { s.done(); }
});

test("op-shim: op run z nieznanym odwołaniem albo nieznaną flagą → prawdziwy op, polecenie nie startuje w mo", () => {
  const s = sandbox();
  try {
    let r = s.run(["run", "--env-file", "unknown.env", "--", "/bin/echo", "x"]);
    assert.equal(r.code, 7); assert.equal(r.out, "");
    assert.deepEqual(r.log, ["mo run --env-file unknown.env -- /usr/bin/true", "op run --env-file unknown.env -- /bin/echo x"]);
    r = s.run(["run", "--account", "me", "--", "/bin/echo", "x"]);
    assert.deepEqual(r.log.slice(2), ["op run --account me -- /bin/echo x"]);
  } finally { s.done(); }
});

test("op-shim: inject, whoami, flagi globalne → prawdziwy op bez mo", () => {
  const s = sandbox();
  try {
    s.run(["inject", "-i", "a.tpl", "-o", "a.env"]);
    s.run(["whoami"]);
    s.run(["--account", "me", "read", "op://A/B/c"]);
    s.run([]);
    assert.deepEqual(s.run(["--version"]).log, ["op inject -i a.tpl -o a.env", "op whoami", "op --account me read op://A/B/c", "op", "op --version"]);
  } finally { s.done(); }
});

test("op-shim: bez prawdziwego op — 127 i komunikat, bez pętli przez drugą kopię nakładki", () => {
  const s = sandbox(false);
  try {
    const r = s.run(["inject", "-i", "a.tpl"]);
    assert.equal(r.code, 127);
    assert.match(r.err, /1Password CLI \(op\) was not found/);
    assert.deepEqual(r.log, []);
  } finally { s.done(); }
});

test("op-shim: bez mo w PATH wszystko idzie do prawdziwego op", () => {
  const s = sandbox();
  try {
    rmSync(join(s.dir, "tools/mo"));
    const r = s.run(["read", "op://A/B/c"]);
    assert.equal(r.code, 7);
    assert.deepEqual(r.log, ["op read op://A/B/c"]);
  } finally { s.done(); }
});

const launcher = resolve(root, "../../../apps/macos/Resources/vault/mo-launcher.sh");

test("mo-launcher: znajduje node i mo.cjs w pakiecie (MO_APP i dowiązanie z pakietu), bez pakietu → 123", () => {
  const dir = mkdtempSync("/private/tmp/mo-sejf-launch-");
  try {
    const app = join(dir, "Fake.app");
    for (const d of ["Contents/Helpers", "Contents/Resources/daemon", "Contents/Resources/vault", "bin"]) mkdirSync(join(app, d), { recursive: true });
    symlinkSync(process.execPath, join(app, "Contents/Helpers/node"));
    writeFileSync(join(app, "Contents/Resources/daemon/mo.cjs"), "process.stdout.write('fake-mo ' + process.argv.slice(2).join(' '))");
    copyFileSync(launcher, join(app, "Contents/Resources/vault/mo-launcher.sh")); chmodSync(join(app, "Contents/Resources/vault/mo-launcher.sh"), 0o755);
    symlinkSync(join(app, "Contents/Resources/vault/mo-launcher.sh"), join(dir, "mo"));
    const env = { PATH: "/usr/bin:/bin", HOME: dir };
    let r = spawnSync(launcher, ["list", "--json"], { encoding: "utf8", env: { ...env, MO_APP: app }, timeout: 20_000 });
    assert.equal(r.status, 0); assert.equal(r.stdout, "fake-mo list --json");
    r = spawnSync(join(dir, "mo"), ["whoami"], { encoding: "utf8", env, timeout: 20_000 });
    assert.equal(r.status, 0); assert.equal(r.stdout, "fake-mo whoami");
    r = spawnSync(launcher, ["whoami"], { encoding: "utf8", env, timeout: 20_000 });
    if (!existsSync("/Applications/moduleONE.app/Contents/Resources/daemon/mo.cjs")) {
      assert.equal(r.status, 123); assert.match(r.stderr, /was not found/);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
