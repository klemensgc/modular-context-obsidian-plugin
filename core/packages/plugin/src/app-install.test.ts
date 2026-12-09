/** App installer: every case against fakes in a temp folder. No real hdiutil, codesign, network or /Applications:
 *  `exec` and `httpGet` are fakes, the "disk image" is a folder the fake hdiutil copies to the mount point. */
import test from "node:test";
import assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as crypto from "crypto";
import {
  ALLOWED_HOSTS, APP_BUNDLE_ID, APP_BUNDLE_NAME, CHECK_EVERY_MS, MAX_ATTEMPTS, RELEASE_BASE, TOOLS, UPDATE_REQUEST_FILE,
  acquireLock, checkPlatform, compareVersions, findAppcastEntry, isAllowedUrl, isSparkleKey, parseSha256File, readState,
  runAppInstall, teamIdFromCodesign, verifyEd25519, writeState, writeUpdateRequest,
  type AppInstallConfig, type AppInstallEnv, type ExecResult, type HttpResponse, type RunResult,
} from "./app-install";

const TEAM = "ABCDE12345";
const OTHER_TEAM = "ZZZZZ99999";
const VERSION = "2.6.0";

// ---------------------------------------------------------------- keys and release files

const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
const RAW_PUB = publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("base64");
const other = crypto.generateKeyPairSync("ed25519");

function sign(data: Buffer, key = privateKey): string { return crypto.sign(null, data, key).toString("base64"); }

function appcastFor(version: string, dmg: Buffer, sig = sign(dmg), length = dmg.length): string {
  const url = `${RELEASE_BASE}/v${version}/modularOS-${version}.dmg`;
  return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>modularOS</title>
    <item>
      <title>modularOS ${version}</title>
      <sparkle:version>${version}.20</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${url}" length="${length}" type="application/octet-stream" sparkle:edSignature="${sig}"/>
    </item>
  </channel>
</rss>
<!-- sparkle-signatures:
edSignature: ignored-by-the-plugin
length: 1
-->
`;
}

// ---------------------------------------------------------------- fake world

interface Route { status: number; body?: Buffer | string; location?: string }

function writeFakeApp(dir: string, o: { id?: string; version: string; team?: string | null; unnotarized?: boolean; marker?: string }) {
  fs.mkdirSync(path.join(dir, "Contents", "MacOS"), { recursive: true });
  fs.writeFileSync(path.join(dir, "Contents", "Info.plist"), `<?xml version="1.0"?><plist><dict>
<key>CFBundleIdentifier</key><string>${o.id ?? APP_BUNDLE_ID}</string>
<key>CFBundleShortVersionString</key><string>${o.version}</string>
</dict></plist>`);
  if (o.team !== null) fs.writeFileSync(path.join(dir, "Contents", "team"), o.team ?? TEAM);
  if (o.unnotarized) fs.writeFileSync(path.join(dir, "Contents", "unnotarized"), "");
  fs.writeFileSync(path.join(dir, "Contents", "MacOS", "moduleONE"), o.marker ?? `binary ${o.version}`);
}

interface WorldOptions {
  platform?: string;
  arm64?: string;
  macos?: string;
  installed?: { where: "system" | "user"; id?: string; version: string; team?: string | null };
  running?: boolean;
  systemReadOnly?: boolean;
  image?: { id?: string; version?: string; team?: string; unnotarized?: boolean; symlink?: boolean } | null;
  dmgBytes?: Buffer;
  shaOverride?: string;
  sigOverride?: string;
  routes?: Record<string, Route>;
  failExec?: Partial<Record<string, number>>;
}

function makeWorld(o: WorldOptions = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "mc-app-install-"));
  const home = path.join(root, "home");
  const systemApplications = path.join(root, "Applications");
  fs.mkdirSync(home, { recursive: true });
  fs.mkdirSync(systemApplications, { recursive: true });
  const imageDir = path.join(root, "image");
  fs.mkdirSync(imageDir);
  if (o.image !== null) {
    const im = o.image ?? {};
    if (im.symlink) {
      const real = path.join(root, "elsewhere.app");
      writeFakeApp(real, { version: im.version ?? VERSION, id: im.id, team: im.team, unnotarized: im.unnotarized, marker: "new" });
      fs.symlinkSync(real, path.join(imageDir, APP_BUNDLE_NAME));
    } else {
      writeFakeApp(path.join(imageDir, APP_BUNDLE_NAME), { version: im.version ?? VERSION, id: im.id, team: im.team, unnotarized: im.unnotarized, marker: "new" });
    }
  }
  if (o.installed) {
    const dir = o.installed.where === "system" ? systemApplications : path.join(home, "Applications");
    writeFakeApp(path.join(dir, APP_BUNDLE_NAME), { ...o.installed, marker: "old" });
  }
  if (o.systemReadOnly) fs.chmodSync(systemApplications, 0o555);

  const dmg = o.dmgBytes ?? crypto.randomBytes(4096);
  const sha = o.shaOverride ?? crypto.createHash("sha256").update(dmg).digest("hex");
  const base = `${RELEASE_BASE}/v${VERSION}`;
  const routes: Record<string, Route> = {
    [`${base}/modularOS-${VERSION}.dmg.sha256`]: { status: 200, body: `${sha}  modularOS-${VERSION}.dmg\n` },
    [`${base}/appcast.xml`]: { status: 200, body: appcastFor(VERSION, dmg, o.sigOverride) },
    [`${base}/modularOS-${VERSION}.dmg`]: { status: 302, location: `https://release-assets.githubusercontent.com/x/modularOS-${VERSION}.dmg?sig=1` },
    [`https://release-assets.githubusercontent.com/x/modularOS-${VERSION}.dmg?sig=1`]: { status: 200, body: dmg },
    ...(o.routes ?? {}),
  };

  const calls: { file: string; args: string[] }[] = [];
  const httpCalls: string[] = [];
  const mounts = new Set<string>();

  const plistOf = (file: string, key: string): string | null => {
    try {
      const xml = fs.readFileSync(file, "utf8");
      return new RegExp(`<key>${key}</key><string>([^<]*)</string>`).exec(xml)?.[1] ?? null;
    } catch { return null; }
  };
  const teamOf = (app: string): string | null => { try { return fs.readFileSync(path.join(app, "Contents", "team"), "utf8"); } catch { return null; } };

  const exec = async (file: string, args: string[]): Promise<ExecResult> => {
    calls.push({ file, args });
    const ok = (stdout = "", stderr = ""): ExecResult => ({ code: 0, stdout, stderr });
    const no = (code = 1, stderr = ""): ExecResult => ({ code, stdout: "", stderr });
    const forced = o.failExec?.[`${path.basename(file)} ${args[0]}`];
    if (forced !== undefined) return no(forced);
    switch (file) {
      case TOOLS.sysctl: return o.arm64 === undefined ? ok("1\n") : o.arm64 === "error" ? no(1, "unknown oid") : ok(o.arm64 + "\n");
      case TOOLS.swVers: return ok((o.macos ?? "14.6.1") + "\n");
      case TOOLS.plutil: {
        const v = plistOf(args[args.length - 1], args[1]);
        return v === null ? no(1) : ok(v + "\n");
      }
      case TOOLS.codesign: {
        const app = args[args.length - 1];
        const team = teamOf(app);
        if (args[0] === "-dv") return team ? ok("", `Executable=${app}\nTeamIdentifier=${team}\n`) : no(1, "code object is not signed at all");
        const req = args[args.indexOf("-R") + 1];
        return team && req.includes(`"${team}"`) ? ok() : no(3, "test-requirement: code failed to satisfy specified code requirement(s)");
      }
      case TOOLS.spctl: return fs.existsSync(path.join(args[args.length - 1], "Contents", "unnotarized")) ? no(3, "rejected") : ok();
      case TOOLS.hdiutil: {
        if (args[0] === "attach") {
          const mount = args[args.indexOf("-mountpoint") + 1];
          fs.cpSync(imageDir, mount, { recursive: true, verbatimSymlinks: true });
          mounts.add(mount);
          return ok();
        }
        if (args[0] === "detach") {
          const mount = args[1];
          for (const e of fs.readdirSync(mount)) fs.rmSync(path.join(mount, e), { recursive: true, force: true });
          mounts.delete(mount);
          return ok();
        }
        return no();
      }
      case TOOLS.ditto: {
        const [src, dst] = args.filter((a) => !a.startsWith("--"));
        fs.cpSync(src, dst, { recursive: true });
        return ok();
      }
      case TOOLS.pgrep: return o.running ? ok("123\n") : no(1);
      case TOOLS.open: return ok();
    }
    return no(127, "unexpected tool");
  };

  const httpGet = async (url: string): Promise<HttpResponse> => {
    httpCalls.push(url);
    const r = routes[url] ?? { status: 404 };
    const buf = r.body === undefined ? Buffer.alloc(0) : Buffer.isBuffer(r.body) ? r.body : Buffer.from(r.body);
    return {
      status: r.status,
      location: r.location,
      discard() {},
      async text(max) { if (buf.length > max) throw new Error("too large"); return buf.toString("utf8"); },
      async saveTo(dest, max) { if (buf.length > max) throw new Error("too large"); fs.writeFileSync(dest, buf); return buf.length; },
    };
  };

  let clock = Date.UTC(2026, 11, 7, 12, 0, 0);
  const env: AppInstallEnv = {
    platform: o.platform ?? "darwin",
    home,
    systemApplications,
    stateDir: path.join(home, ".modular-context", "app-install"),
    requestDir: path.join(home, ".modular-context", "app"),
    backupsDir: path.join(home, "modularOS-kopie"),
    exec,
    httpGet,
    now: () => clock,
    pid: 4242,
    isPidAlive: (pid) => pid === 4242 || pid === 777,
  };
  const cfg: AppInstallConfig = { version: VERSION, teamId: TEAM, sparklePublicKey: RAW_PUB };
  return {
    root, home, systemApplications, env, cfg, calls, httpCalls, mounts, routes,
    advance(ms: number) { clock += ms; },
    tools: () => calls.map((c) => path.basename(c.file)),
    cleanup() {
      try { fs.chmodSync(systemApplications, 0o755); } catch {}
      fs.rmSync(root, { recursive: true, force: true });
    },
  };
}

type World = ReturnType<typeof makeWorld>;
async function inWorld(o: WorldOptions, fn: (w: World) => Promise<void>) {
  const w = makeWorld(o);
  try { await fn(w); } finally { w.cleanup(); }
}

const appVersionAt = (app: string) => /<string>([^<]*)<\/string>\s*<\/dict>/.exec(fs.readFileSync(path.join(app, "Contents", "Info.plist"), "utf8"))?.[1];
const markerAt = (app: string) => fs.readFileSync(path.join(app, "Contents", "MacOS", "moduleONE"), "utf8");
const expectStatus = (r: RunResult, status: RunResult["status"]) => assert.equal(r.status, status, JSON.stringify(r));

// ---------------------------------------------------------------- pure helpers

test("compareVersions: semver order, prerelease below release", () => {
  assert.equal(compareVersions("2.6.0", "2.6.0"), 0);
  assert.equal(compareVersions("1.1.0-beta.7", "2.6.0"), -1);
  assert.equal(compareVersions("2.6.1", "2.6.0"), 1);
  assert.equal(compareVersions("2.6.0-beta.2", "2.6.0"), -1);
  assert.equal(compareVersions("2.6.0-beta.10", "2.6.0-beta.9"), 1);
  assert.equal(compareVersions("2.10.0", "2.9.9"), 1);
  assert.equal(compareVersions("2.6", "2.6.0"), null);
});

test("isAllowedUrl: https, listed host, no credentials or odd port, release path", () => {
  const prefix = "/klemensgc/modular-os/releases/download/";
  assert.ok(isAllowedUrl(`${RELEASE_BASE}/v2.6.0/appcast.xml`, prefix));
  assert.ok(!isAllowedUrl(`http://github.com${prefix}v2.6.0/appcast.xml`, prefix));
  assert.ok(!isAllowedUrl(`https://evil.example${prefix}v2.6.0/appcast.xml`, prefix));
  assert.ok(!isAllowedUrl(`https://user:pw@github.com${prefix}x`, prefix));
  assert.ok(!isAllowedUrl(`https://github.com:8443${prefix}x`, prefix));
  assert.ok(!isAllowedUrl("https://github.com/someone/else/releases/download/v1/x", prefix));
  assert.ok(!isAllowedUrl(`https://github.com${prefix}../../../other/x`, prefix));
  for (const h of ALLOWED_HOSTS) assert.ok(isAllowedUrl(`https://${h}/anything`));
});

test("appcast entry, SHA-256 file, team ID and signature parsing", () => {
  const dmg = Buffer.from("image bytes");
  const e = findAppcastEntry(appcastFor("2.6.0", dmg), "2.6.0");
  assert.ok(e);
  assert.equal(e!.length, dmg.length);
  assert.ok(verifyEd25519(dmg, e!.edSignature, RAW_PUB));
  assert.ok(!verifyEd25519(Buffer.from("other bytes"), e!.edSignature, RAW_PUB));
  assert.ok(!verifyEd25519(dmg, sign(dmg, other.privateKey), RAW_PUB));
  assert.ok(!verifyEd25519(dmg, e!.edSignature, "SET-KEY-FROM-generate_keys"));
  assert.equal(findAppcastEntry(appcastFor("2.5.9", dmg), "2.6.0"), null);
  const mixed = appcastFor("2.6.0", dmg).replace("<sparkle:shortVersionString>2.6.0<", "<sparkle:shortVersionString>2.6.1<");
  assert.equal(findAppcastEntry(mixed, "2.6.0"), null, "version and file name must agree");
  assert.ok(isSparkleKey(RAW_PUB));
  assert.ok(!isSparkleKey(""));
  assert.equal(parseSha256File(`${"a".repeat(64)}  modularOS-2.6.0.dmg\n`), "a".repeat(64));
  assert.equal(parseSha256File("nope"), null);
  assert.equal(teamIdFromCodesign("Authority=Developer ID Application: X (ABCDE12345)\nTeamIdentifier=ABCDE12345\n"), "ABCDE12345");
  assert.equal(teamIdFromCodesign("TeamIdentifier=not set\n"), null);
});

test("checkPlatform: off macOS no program runs; Intel and macOS 13 refused", async () => {
  let ran = 0;
  const exec = async () => { ran++; return { code: 0, stdout: "", stderr: "" }; };
  assert.deepEqual(await checkPlatform("win32", exec), { supported: false, reason: "not-mac" });
  assert.deepEqual(await checkPlatform("linux", exec), { supported: false, reason: "not-mac" });
  assert.equal(ran, 0);
  await inWorld({ arm64: "error" }, async (w) => assert.deepEqual(await checkPlatform("darwin", w.env.exec), { supported: false, reason: "intel" }));
  await inWorld({ arm64: "0" }, async (w) => assert.deepEqual(await checkPlatform("darwin", w.env.exec), { supported: false, reason: "intel" }));
  await inWorld({ macos: "13.6.7" }, async (w) => assert.deepEqual(await checkPlatform("darwin", w.env.exec), { supported: false, reason: "old-macos" }));
  await inWorld({ macos: "15.1" }, async (w) => assert.deepEqual(await checkPlatform("darwin", w.env.exec), { supported: true }));
});

// ---------------------------------------------------------------- gates

for (const [name, o] of [
  ["Windows", { platform: "win32" }], ["Linux", { platform: "linux" }], ["Intel Mac", { arm64: "error" }], ["macOS 13", { macos: "13.7" }],
] as const) {
  test(`unsupported (${name}): no network, nothing written`, async () => {
    await inWorld(o, async (w) => {
      const r = await runAppInstall(w.env, w.cfg);
      expectStatus(r, "unsupported");
      assert.equal(w.httpCalls.length, 0);
      assert.ok(!fs.existsSync(w.env.stateDir));
      if (o.platform) assert.equal(w.calls.length, 0);
    });
  });
}

test("switch off: nothing happens; Install now still works", async () => {
  await inWorld({}, async (w) => {
    writeState(w.env.stateDir, { autoInstall: false });
    expectStatus(await runAppInstall(w.env, w.cfg), "disabled");
    assert.equal(w.httpCalls.length, 0);
    expectStatus(await runAppInstall(w.env, w.cfg, { manual: true }), "installed");
  });
});

test("no team ID or Sparkle key built in: installs nothing, no network", async () => {
  await inWorld({}, async (w) => {
    const r1 = await runAppInstall(w.env, { ...w.cfg, teamId: "" });
    expectStatus(r1, "not-configured");
    assert.deepEqual((r1 as any).missing, ["team ID"]);
    const r2 = await runAppInstall(w.env, { ...w.cfg, sparklePublicKey: "SET-KEY-FROM-generate_keys" }, { manual: true });
    expectStatus(r2, "not-configured");
    assert.equal(w.httpCalls.length, 0);
    assert.ok(!fs.existsSync(path.join(w.systemApplications, APP_BUNDLE_NAME)));
  });
});

// ---------------------------------------------------------------- the four cases

test("no app: verified, copied to /Applications, opened once, image detached", async () => {
  await inWorld({}, async (w) => {
    const starts: unknown[] = [];
    const r = await runAppInstall(w.env, w.cfg, { onInstallStart: (i) => starts.push(i) });
    expectStatus(r, "installed");
    const dest = path.join(w.systemApplications, APP_BUNDLE_NAME);
    assert.equal((r as any).path, dest);
    assert.equal((r as any).kind, "fresh");
    assert.deepEqual(starts, [{ version: VERSION, kind: "fresh" }]);
    assert.equal(markerAt(dest), "new");
    const attach = w.calls.find((c) => c.file === TOOLS.hdiutil && c.args[0] === "attach")!;
    for (const f of ["-nobrowse", "-readonly", "-noverify"]) assert.ok(attach.args.includes(f), f);
    const verify = w.calls.find((c) => c.file === TOOLS.codesign && c.args[0] === "--verify")!;
    assert.deepEqual(verify.args.slice(0, 4), ["--verify", "--deep", "--strict", "-R"]);
    assert.ok(verify.args[4].includes(`"${TEAM}"`));
    assert.ok(w.calls.some((c) => c.file === TOOLS.spctl && c.args.join(" ") === `--assess --type execute ${attach.args[attach.args.indexOf("-mountpoint") + 1]}/${APP_BUNDLE_NAME}`));
    assert.ok(w.calls.find((c) => c.file === TOOLS.ditto)!.args.includes("--noqtn"));
    assert.deepEqual(w.calls.filter((c) => c.file === TOOLS.open).map((c) => c.args), [[dest]]);
    assert.equal(w.mounts.size, 0, "image detached");
    assert.ok(w.httpCalls.includes(`https://release-assets.githubusercontent.com/x/modularOS-${VERSION}.dmg?sig=1`));
    assert.ok(!w.calls.some((c) => c.args.includes("sudo") || c.file.includes("sudo")));
    assert.equal(readState(w.env.stateDir).attempts?.[VERSION], undefined);
    assert.deepEqual(fs.readdirSync(w.systemApplications), [APP_BUNDLE_NAME], "no temporary copy left");
  });
});

test("no app, /Applications not writable: goes to ~/Applications", async (t) => {
  if (process.getuid?.() === 0) return t.skip("root can write anywhere");
  await inWorld({ systemReadOnly: true }, async (w) => {
    const r = await runAppInstall(w.env, w.cfg);
    expectStatus(r, "installed");
    assert.equal((r as any).path, path.join(w.home, "Applications", APP_BUNDLE_NAME));
    assert.ok(!fs.existsSync(path.join(w.systemApplications, APP_BUNDLE_NAME)));
  });
});

test("older and not running: old copy to ~/modularOS-kopie/<date>/, new in place, not opened", async () => {
  await inWorld({ installed: { where: "system", version: "1.1.0-beta.7" } }, async (w) => {
    const starts: unknown[] = [];
    const r = await runAppInstall(w.env, w.cfg, { onInstallStart: (i) => starts.push(i) });
    expectStatus(r, "installed");
    const dest = path.join(w.systemApplications, APP_BUNDLE_NAME);
    assert.equal(markerAt(dest), "new");
    assert.equal(appVersionAt(dest), VERSION);
    const backup = (r as any).backup as string;
    assert.ok(backup.startsWith(path.join(w.home, "modularOS-kopie") + path.sep));
    assert.match(path.basename(path.dirname(backup)), /^\d{4}-\d{2}-\d{2}-\d{6}$/);
    assert.equal(markerAt(backup), "old");
    assert.equal(w.calls.filter((c) => c.file === TOOLS.open).length, 0);
    assert.deepEqual(starts, [{ version: VERSION, kind: "replace" }]);
    assert.equal(w.mounts.size, 0);
  });
});

test("older in ~/Applications: replaced there", async () => {
  await inWorld({ installed: { where: "user", version: "2.5.0" } }, async (w) => {
    const r = await runAppInstall(w.env, w.cfg);
    expectStatus(r, "installed");
    assert.equal((r as any).path, path.join(w.home, "Applications", APP_BUNDLE_NAME));
    assert.ok(!fs.existsSync(path.join(w.systemApplications, APP_BUNDLE_NAME)));
  });
});

test("older and running: only the update request (K-B), no download, bundle untouched", async () => {
  await inWorld({ installed: { where: "system", version: "2.5.0" }, running: true }, async (w) => {
    const r = await runAppInstall(w.env, w.cfg);
    expectStatus(r, "requested");
    assert.equal(w.httpCalls.length, 0);
    assert.equal(markerAt(path.join(w.systemApplications, APP_BUNDLE_NAME)), "old");
    const file = path.join(w.env.requestDir, UPDATE_REQUEST_FILE);
    const req = JSON.parse(fs.readFileSync(file, "utf8"));
    assert.deepEqual(Object.keys(req), ["version", "from", "at"]);
    assert.equal(req.version, VERSION);
    assert.equal(req.from, "obsidian-plugin");
    assert.equal(req.at, new Date(w.env.now()).toISOString());
    assert.equal(fs.statSync(w.env.requestDir).mode & 0o777, 0o700);
    assert.deepEqual(fs.readdirSync(w.env.requestDir), [UPDATE_REQUEST_FILE], "no temporary file left");
  });
});

test("same version or newer: nothing, never a downgrade", async () => {
  for (const version of [VERSION, "2.7.0", "3.0.0-beta.1"]) {
    await inWorld({ installed: { where: "system", version } }, async (w) => {
      const r = await runAppInstall(w.env, w.cfg);
      expectStatus(r, "nothing");
      assert.equal(w.httpCalls.length, 0);
      assert.equal(markerAt(path.join(w.systemApplications, APP_BUNDLE_NAME)), "old");
    });
  }
});

test("copy built from source (other team or unsigned) or another bundle: never touched", async () => {
  for (const installed of [
    { where: "system" as const, version: "1.0.0", team: OTHER_TEAM },
    { where: "system" as const, version: "1.0.0", team: null },
    { where: "system" as const, version: "1.0.0", id: "com.example.other" },
  ]) {
    for (const running of [false, true]) {
      await inWorld({ installed, running }, async (w) => {
        const r = await runAppInstall(w.env, w.cfg);
        expectStatus(r, "nothing");
        assert.equal((r as any).reason, "foreign");
        assert.equal(w.httpCalls.length, 0);
        assert.ok(!fs.existsSync(w.env.requestDir));
        assert.equal(markerAt(path.join(w.systemApplications, APP_BUNDLE_NAME)), "old");
      });
    }
  }
});

test("app started during the copy: no swap, request written instead", async () => {
  await inWorld({ installed: { where: "system", version: "2.5.0" } }, async (w) => {
    const exec = w.env.exec;
    let pgreps = 0;
    w.env.exec = async (file, args) => {
      if (file === TOOLS.pgrep) { pgreps++; if (pgreps > 2) return { code: 0, stdout: "9\n", stderr: "" }; }
      return exec(file, args);
    };
    const r = await runAppInstall(w.env, w.cfg);
    expectStatus(r, "requested");
    assert.equal(markerAt(path.join(w.systemApplications, APP_BUNDLE_NAME)), "old");
    assert.ok(fs.existsSync(path.join(w.env.requestDir, UPDATE_REQUEST_FILE)));
    assert.deepEqual(fs.readdirSync(w.systemApplications), [APP_BUNDLE_NAME]);
  });
});

// ---------------------------------------------------------------- failed checks

const failures: [string, WorldOptions, string][] = [
  ["SHA-256 mismatch", { shaOverride: "0".repeat(64) }, "sha256"],
  ["signature by another key", { sigOverride: sign(Buffer.from("x"), other.privateKey) }, "signature"],
  ["codesign by another team", { image: { team: OTHER_TEAM } }, "codesign"],
  ["not notarized", { image: { unnotarized: true } }, "gatekeeper"],
  ["wrong version in the image", { image: { version: "2.5.9" } }, "bundle"],
  ["wrong identifier in the image", { image: { id: "com.example.evil" } }, "bundle"],
  ["app in the image is a symlink", { image: { symlink: true } }, "bundle"],
  ["image does not mount", { failExec: { "hdiutil attach": 1 } }, "mount"],
  ["redirect to a foreign host", { routes: { [`${RELEASE_BASE}/v${VERSION}/modularOS-${VERSION}.dmg`]: { status: 302, location: "https://evil.example/x.dmg" } } }, "url"],
  ["redirect to plain http", { routes: { [`${RELEASE_BASE}/v${VERSION}/modularOS-${VERSION}.dmg`]: { status: 302, location: "http://release-assets.githubusercontent.com/x.dmg" } } }, "url"],
  ["server error", { routes: { [`${RELEASE_BASE}/v${VERSION}/appcast.xml`]: { status: 500 } } }, "network"],
];
for (const [name, o, code] of failures) {
  test(`check fails (${name}): nothing installed, attempt counted, image detached`, async () => {
    await inWorld(o, async (w) => {
      const r = await runAppInstall(w.env, w.cfg);
      expectStatus(r, "failed");
      assert.equal((r as any).code, code);
      assert.ok(!fs.existsSync(path.join(w.systemApplications, APP_BUNDLE_NAME)));
      assert.deepEqual(fs.readdirSync(w.systemApplications), []);
      assert.equal(w.mounts.size, 0);
      assert.equal(w.calls.filter((c) => c.file === TOOLS.open).length, 0);
      assert.equal(w.calls.filter((c) => c.file === TOOLS.ditto).length, 0);
      assert.equal(readState(w.env.stateDir).attempts?.[VERSION], 1);
      if (code === "mount" || code === "url" || code === "sha256" || code === "signature" || code === "network") {
        assert.ok(!w.calls.some((c) => c.file === TOOLS.hdiutil && c.args[0] === "detach") || code === "mount");
      } else {
        assert.ok(w.calls.some((c) => c.file === TOOLS.hdiutil && c.args[0] === "detach"), "detached");
      }
    });
  });
}

test("release not published (404): quiet, attempt not counted, retried after a day", async () => {
  await inWorld({ routes: { [`${RELEASE_BASE}/v${VERSION}/modularOS-${VERSION}.dmg.sha256`]: { status: 404 } } }, async (w) => {
    const starts: unknown[] = [];
    expectStatus(await runAppInstall(w.env, w.cfg, { onInstallStart: (i) => starts.push(i) }), "not-published");
    assert.deepEqual(starts, [], "the window does not show for an unpublished release");
    assert.equal(readState(w.env.stateDir).attempts?.[VERSION], undefined);
    const n = w.httpCalls.length;
    expectStatus(await runAppInstall(w.env, w.cfg), "not-due");
    assert.equal(w.httpCalls.length, n);
    w.advance(CHECK_EVERY_MS + 1);
    expectStatus(await runAppInstall(w.env, w.cfg), "not-published");
  });
});

test("at most three attempts per version; Install now still tries", async () => {
  await inWorld({ shaOverride: "0".repeat(64) }, async (w) => {
    for (let i = 1; i <= MAX_ATTEMPTS; i++) {
      expectStatus(await runAppInstall(w.env, w.cfg), "failed");
      w.advance(CHECK_EVERY_MS + 1);
    }
    const n = w.httpCalls.length;
    const r = await runAppInstall(w.env, w.cfg);
    expectStatus(r, "gave-up");
    assert.equal(w.httpCalls.length, n);
    expectStatus(await runAppInstall(w.env, w.cfg, { manual: true }), "failed");
  });
});

test("lock: another live vault holds it → locked; a stale lock is taken over", async () => {
  await inWorld({}, async (w) => {
    fs.mkdirSync(w.env.stateDir, { recursive: true });
    const lock = path.join(w.env.stateDir, "install.lock");
    fs.writeFileSync(lock, JSON.stringify({ pid: 777, at: w.env.now() }));
    expectStatus(await runAppInstall(w.env, w.cfg), "locked");
    assert.equal(w.httpCalls.length, 0);
    fs.writeFileSync(lock, JSON.stringify({ pid: 31337, at: w.env.now() }));
    expectStatus(await runAppInstall(w.env, w.cfg), "installed");
    assert.ok(!fs.existsSync(lock), "lock released");
  });
});

test("acquireLock: second holder refused until released", async () => {
  await inWorld({}, async (w) => {
    const release = acquireLock(w.env)!;
    assert.ok(release);
    assert.equal(acquireLock({ ...w.env, pid: 777 }), null);
    release();
    const again = acquireLock({ ...w.env, pid: 777 });
    assert.ok(again);
    again!();
  });
});

test("daily pace: a second automatic run within 24 h does nothing", async () => {
  await inWorld({ installed: { where: "system", version: VERSION } }, async (w) => {
    expectStatus(await runAppInstall(w.env, w.cfg), "nothing");
    expectStatus(await runAppInstall(w.env, w.cfg), "not-due");
    expectStatus(await runAppInstall(w.env, w.cfg, { manual: true }), "nothing");
  });
});

test("Don't install: cancel after start leaves nothing and does not count an attempt", async () => {
  await inWorld({}, async (w) => {
    const ac = new AbortController();
    const r = await runAppInstall(w.env, w.cfg, { signal: ac.signal, onInstallStart: () => ac.abort() });
    expectStatus(r, "cancelled");
    assert.deepEqual(fs.readdirSync(w.systemApplications), []);
    assert.equal(w.calls.filter((c) => c.file === TOOLS.open).length, 0);
    assert.equal(readState(w.env.stateDir).attempts?.[VERSION], undefined);
  });
});

test("a verified earlier download is reused (no second image download)", async () => {
  await inWorld({ failExec: { "hdiutil attach": 1 } }, async (w) => {
    expectStatus(await runAppInstall(w.env, w.cfg), "failed");
    const dmgUrl = `https://release-assets.githubusercontent.com/x/modularOS-${VERSION}.dmg?sig=1`;
    assert.equal(w.httpCalls.filter((u) => u === dmgUrl).length, 1);
    expectStatus(await runAppInstall(w.env, w.cfg, { manual: true }), "failed");
    assert.equal(w.httpCalls.filter((u) => u === dmgUrl).length, 1);
  });
});

test("writeUpdateRequest: atomic, folder 0700, overwrites an older request", async () => {
  const dir = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mc-req-")), "app");
  try {
    writeUpdateRequest(dir, "2.6.0", Date.UTC(2026, 11, 7), 1);
    writeUpdateRequest(dir, "2.6.1", Date.UTC(2026, 11, 8), 1);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, UPDATE_REQUEST_FILE), "utf8")),
      { version: "2.6.1", from: "obsidian-plugin", at: "2026-12-08T00:00:00.000Z" });
    assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  } finally {
    fs.rmSync(path.dirname(dir), { recursive: true, force: true });
  }
});
