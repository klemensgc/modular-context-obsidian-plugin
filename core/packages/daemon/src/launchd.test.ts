/** Krok 9: plist LaunchAgenta, stabilna ścieżka node, odczyt launchctl print. */
import test from "node:test";
import assert from "node:assert/strict";
import { buildPlist, parseLaunchctlPrint, stableNodePath, xmlEscape } from "./launchd";
import { resolveDockPaths } from "./paths";

test("buildPlist: klucze launchd, escape XML, env (MC_DOCK_* tylko gdy podane)", () => {
  const paths = resolveDockPaths({ env: {}, home: "/Users/a&b" });
  const plist = buildPlist({ paths, nodePath: "/opt/homebrew/bin/node", lang: "pl_PL.UTF-8", extraEnv: { MC_DOCK_PORT: "47898", EVIL: "x" } });
  assert.match(plist, /<key>Label<\/key><string>com\.modular-context\.dock<\/string>/);
  assert.match(plist, /<key>ProgramArguments<\/key><array><string>\/opt\/homebrew\/bin\/node<\/string><string>\/Users\/a&amp;b\/\.modular-context\/dock\/daemon\/dockd\.cjs<\/string><string>run<\/string><\/array>/);
  assert.match(plist, /<key>RunAtLoad<\/key><true\/>/);
  assert.match(plist, /<key>KeepAlive<\/key><dict><key>SuccessfulExit<\/key><false\/><\/dict>/);
  assert.match(plist, /<key>ThrottleInterval<\/key><integer>10<\/integer>/);
  assert.match(plist, /<key>LimitLoadToSessionType<\/key><string>Aqua<\/string>/);
  assert.match(plist, /<key>PATH<\/key><string>\/Users\/a&amp;b\/\.local\/bin:\/opt\/homebrew\/bin:\/usr\/local\/bin:\/usr\/bin:\/bin<\/string>/);
  assert.match(plist, /<key>LANG<\/key><string>pl_PL\.UTF-8<\/string>/);
  assert.match(plist, /<key>MC_DOCK_PORT<\/key><string>47898<\/string>/);
  assert.doesNotMatch(plist, /EVIL|MC_DOCK_DIR/);
  assert.match(plist, /<key>StandardErrorPath<\/key><string>\/Users\/a&amp;b\/Library\/Logs\/modular-context\/dockd\.stderr\.log<\/string>/);
  assert.equal(xmlEscape(`<a href="x">'&'</a>`), "&lt;a href=&quot;x&quot;&gt;&apos;&amp;&apos;&lt;/a&gt;");
  assert.match(buildPlist({ paths, nodePath: "/n" }), /<key>LANG<\/key><string>en_US\.UTF-8<\/string>/);
});

test("stableNodePath: ścieżka z Cellar → /opt/homebrew/bin/node, gdy wskazuje ten sam plik", async () => {
  const cellar = "/opt/homebrew/Cellar/node/26.5.0/bin/node";
  const map: Record<string, string> = { [cellar]: cellar, "/opt/homebrew/bin/node": cellar };
  const rp = async (p: string) => { if (map[p]) return map[p]; throw new Error("ENOENT"); };
  assert.equal(await stableNodePath(cellar, rp), "/opt/homebrew/bin/node");
  const other = async (p: string) => (p === cellar ? cellar : "/elsewhere/node");
  assert.equal(await stableNodePath(cellar, other), cellar);
  assert.equal(await stableNodePath("/x/node", async () => { throw new Error("x"); }), "/x/node");
});

test("parseLaunchctlPrint: state, pid, last exit code", () => {
  const text = [
    "gui/501/com.modular-context.dock = {",
    "\tactive count = 1",
    "\tpath = /Users/x/Library/LaunchAgents/com.modular-context.dock.plist",
    "\tstate = running",
    "",
    "\tprogram = /opt/homebrew/bin/node",
    "\tpid = 81573",
    "\tlast exit code = 0",
    "}",
  ].join("\n");
  assert.deepEqual(parseLaunchctlPrint(text), { state: "running", pid: 81573, lastExit: "0" });
  assert.deepEqual(parseLaunchctlPrint("\tstate = not running\n\tlast exit code = (never exited)\n"), { state: "not running", pid: null, lastExit: "(never exited)" });
});
