/** Obsidian side of the modularOS app installer: schedule, the one-time window (K-C), notices and the settings rows.
 *  The installing itself is app-install.ts; this file only wires it to Obsidian. */
import { App, Modal, Notice, Setting } from "obsidian";
import * as os from "os";
import * as path from "path";
import {
  FIRST_CHECK_DELAY_MS, autoInstallEnabled, checkPlatform, findInstalledApp, missingConfig, readState, runAppInstall,
  updateState, APP_BUNDLE_ID, TOOLS,
  type AppInstallConfig, type AppInstallEnv, type InstalledApp, type PlatformCheck, type RunResult,
} from "./app-install";
import { ensureMcpServer } from "./app-install-mcp";
import { nodeExec, nodeHttpGet } from "./app-install-node";

// Set by esbuild.config.mjs at build time (empty in tests and when the value is unknown = never install).
declare const __MC_APP_TEAM_ID__: string;
declare const __MC_SPARKLE_PUBLIC_KEY__: string;
declare const __MC_MCP_SERVER_SHA256__: string;
const BUILD_TEAM_ID: string = typeof __MC_APP_TEAM_ID__ === "string" ? __MC_APP_TEAM_ID__ : "";
const BUILD_SPARKLE_KEY: string = typeof __MC_SPARKLE_PUBLIC_KEY__ === "string" ? __MC_SPARKLE_PUBLIC_KEY__ : "";
const BUILD_MCP_SHA256: string = typeof __MC_MCP_SERVER_SHA256__ === "string" ? __MC_MCP_SERVER_SHA256__ : "";

const MCP_DELAY_MS = 5_000;
const TICK_MS = 60 * 60 * 1000;
const UNSUPPORTED_LINE = "The modularOS app is for Macs with Apple Silicon and macOS 14 or later.";

export interface AppInstallHost {
  app: App;
  manifest: { version: string; dir?: string };
  register(cb: () => unknown): void;
  registerInterval(id: number): number;
}

class InstallStartModal extends Modal {
  constructor(app: App, private readonly version: string, private readonly onDecline: () => void) { super(app); }
  onOpen() {
    this.titleEl.setText("modularOS");
    this.contentEl.createEl("p", {
      text: `The plugin and the modularOS app for Mac now share one version. Installing modularOS ${this.version}: it shows your agents, with a small service running in the background.`,
    });
    const row = this.contentEl.createDiv({ cls: "modal-button-container" });
    row.createEl("button", { text: "OK", cls: "mod-cta" }).addEventListener("click", () => this.close());
    row.createEl("button", { text: "Don't install" }).addEventListener("click", () => { this.onDecline(); this.close(); });
  }
  onClose() { this.contentEl.empty(); }
}

export class AppInstallController {
  private inFlight = false;
  private abort: AbortController | null = null;
  private platform: Promise<PlatformCheck> | null = null;

  constructor(private readonly host: AppInstallHost) {}

  private env(): AppInstallEnv {
    const home = os.homedir();
    return {
      platform: process.platform,
      home,
      systemApplications: "/Applications",
      stateDir: path.join(home, ".modular-context", "app-install"),
      requestDir: path.join(home, ".modular-context", "app"),
      backupsDir: path.join(home, "modularOS-kopie"),
      exec: nodeExec,
      httpGet: nodeHttpGet,
      now: () => Date.now(),
      pid: process.pid,
      log: (line) => console.info("[modularOS install]", line),
    };
  }

  private config(): AppInstallConfig {
    return { version: this.host.manifest.version, teamId: BUILD_TEAM_ID, sparklePublicKey: BUILD_SPARKLE_KEY };
  }

  private platformCheck(): Promise<PlatformCheck> {
    return (this.platform ??= checkPlatform(process.platform, nodeExec));
  }

  /** mcp-server.js on every platform; the app check only on macOS (first ~30 s after load, then the daily pace). */
  start(): void {
    const mcp = window.setTimeout(() => { void this.ensureMcp(); }, MCP_DELAY_MS);
    this.host.register(() => window.clearTimeout(mcp));
    this.host.register(() => this.abort?.abort());
    if (process.platform !== "darwin") return;
    const first = window.setTimeout(() => { void this.run(false); }, FIRST_CHECK_DELAY_MS);
    this.host.register(() => window.clearTimeout(first));
    this.host.registerInterval(window.setInterval(() => { void this.run(false); }, TICK_MS));
  }

  private async ensureMcp(): Promise<void> {
    const base = (this.host.app.vault.adapter as any).basePath as string | undefined;
    if (!base || !this.host.manifest.dir) return;
    const r = await ensureMcpServer({
      pluginDir: path.join(base, this.host.manifest.dir),
      version: this.host.manifest.version,
      expectedSha256: BUILD_MCP_SHA256,
      httpGet: nodeHttpGet,
    });
    if (r.status === "failed") console.warn("[modular-context] mcp-server.js:", r.message);
    else if (r.status === "updated") console.info("[modular-context] mcp-server.js fetched from the release");
  }

  async run(manual: boolean): Promise<RunResult | null> {
    if (this.inFlight) {
      if (manual) new Notice("modularOS is already being installed.");
      return null;
    }
    if (!manual && !(await this.platformCheck()).supported) return null;
    this.inFlight = true;
    const env = this.env();
    const ac = new AbortController();
    this.abort = ac;
    let started = false;
    let declined = false;
    try {
      const r = await runAppInstall(env, this.config(), {
        manual,
        signal: ac.signal,
        onInstallStart: ({ version }) => {
          started = true;
          const shown = readState(env.stateDir).promptedFor ?? [];
          if (!manual && !shown.includes(version)) {
            updateState(env.stateDir, (s) => { s.promptedFor = [...(s.promptedFor ?? []), version].slice(-10); });
            new InstallStartModal(this.host.app, version, () => {
              declined = true;
              ac.abort();
              updateState(env.stateDir, (s) => { s.autoInstall = false; });
            }).open();
          } else if (manual) {
            new Notice(`Installing modularOS ${version}…`);
          }
        },
      });
      this.report(r, manual, started, declined, env);
      return r;
    } catch (e) {
      console.error("[modularOS install]", e);
      if (manual) new Notice("modularOS could not be installed. Details are in the developer console.");
      return null;
    } finally {
      this.inFlight = false;
      this.abort = null;
    }
  }

  private report(r: RunResult, manual: boolean, started: boolean, declined: boolean, env: AppInstallEnv): void {
    switch (r.status) {
      case "installed": {
        const frag = document.createDocumentFragment();
        frag.createSpan({ text: `modularOS ${r.version} installed ` });
        const btn = frag.createEl("button", { text: "Open" });
        btn.addEventListener("click", () => { void env.exec(TOOLS.open, [r.path]); });
        new Notice(frag, 15_000);
        return;
      }
      case "failed":
        new Notice(`modularOS ${r.version} wasn't installed: ${r.message}.${manual ? "" : " The plugin will try again tomorrow."}`, 10_000);
        return;
      case "cancelled":
        if (declined) new Notice("modularOS won't be installed. You can turn it back on in the plugin settings.");
        return;
    }
    if (!manual) return;
    const msg: Partial<Record<RunResult["status"], string>> = {
      unsupported: UNSUPPORTED_LINE,
      "not-configured": "This build of the plugin can't install the app (it was built without the modularOS signing details).",
      locked: "Another Obsidian window is installing modularOS right now.",
      "not-published": `modularOS ${this.host.manifest.version} isn't published yet.`,
      requested: `modularOS is running, so it will update itself to ${this.host.manifest.version} when your agents are done.`,
    };
    if (r.status === "nothing") {
      const v = r.installed.version ?? "?";
      new Notice(
        r.reason === "foreign" ? "The modularOS app on this Mac isn't an official build (for example built from source), so the plugin leaves it alone."
          : r.reason === "newer" ? `modularOS ${v} is newer than this plugin. Nothing to do.`
          : r.reason === "unknown-version" ? "Couldn't read the version of the installed modularOS app."
          : `modularOS ${v} is installed and up to date.`,
      );
      return;
    }
    const text = msg[r.status];
    if (text) new Notice(text);
    else if (started) new Notice(`modularOS: ${r.status}.`);
  }

  /** Settings rows. Off macOS 14+ on Apple Silicon: one line, nothing else (no programs run off macOS). */
  renderSettings(containerEl: HTMLElement, rerender: () => void): void {
    containerEl.createEl("h3", { text: "modularOS app" });
    if (process.platform !== "darwin") {
      containerEl.createDiv({ cls: "setting-item-description", text: UNSUPPORTED_LINE });
      return;
    }
    const holder = containerEl.createDiv();
    void this.platformCheck().then(async (pc) => {
      if (!pc.supported) {
        holder.createDiv({ cls: "setting-item-description", text: UNSUPPORTED_LINE });
        return;
      }
      const env = this.env();
      new Setting(holder)
        .setName("Install the modularOS app automatically")
        .setDesc("Installs the modularOS app for Mac at this plugin's version: it shows your agents, with a small service running in the background. A running app is never replaced; it updates itself.")
        .addToggle((t) => t
          .setValue(autoInstallEnabled(readState(env.stateDir)))
          .onChange((value) => { updateState(env.stateDir, (s) => { s.autoInstall = value; }); }));
      const installed = await findInstalledApp(env).catch((): InstalledApp | null => null);
      const missing = missingConfig(this.config());
      new Setting(holder)
        .setName("Installed version")
        .setDesc(describeInstalled(installed, BUILD_TEAM_ID) + (missing.length ? " This build can't install the app." : ""))
        .addButton((b) => b
          .setButtonText("Install now")
          .setDisabled(this.inFlight)
          .onClick(async () => {
            b.setDisabled(true);
            await this.run(true);
            rerender();
          }));
    });
  }
}

function describeInstalled(app: InstalledApp | null, teamId: string): string {
  if (!app) return "Not installed.";
  const where = path.dirname(app.path);
  if (app.odd || app.bundleId !== APP_BUNDLE_ID) return `Something else is at ${app.path}; the plugin leaves it alone.`;
  const v = `modularOS ${app.version ?? "?"} in ${where}.`;
  if (!app.teamId || app.teamId !== teamId) return `${v} Not an official build (for example built from source), so the plugin leaves it alone.`;
  return v;
}
