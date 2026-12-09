import { Plugin, ItemView, WorkspaceLeaf, App, TFile, setIcon, getIcon, SuggestModal, Modal, Menu, addIcon, Setting, PluginSettingTab, Notice, requestUrl, MarkdownRenderer, Component } from "obsidian";
import { Terminal } from "@xterm/xterm";
import { FitAddon } from "@xterm/addon-fit";
import { WebglAddon } from "@xterm/addon-webgl";
import type { ChildProcess } from "child_process";
import {
  SESSION_GLYPHS,
  SLOT_COUNT,
  buildXtermTheme,
  BookmarkManager,
  AgentTracker,
  REVIEW_MAX_MS,
  ClaudeSessionRegistry,
  FullscreenManager,
  PTY_HELPER_SOURCE,
  spawnPtyShell,
  MIN_DWELL_MS,
  IDLE_PROMPT_MS,
  IDLE_SAFETY_MS,
  REVIVE_BYTES,
  REVIVE_WINDOW_MS,
  AUTO_DETECT_WINDOW_MS,
  EXT_WAITING_MIN_AGE_MS,
  EXT_IDLE_MIN_AGE_MS,
  emptyRestoreState,
  RESTORE_STATE_VERSION,
  SkillRegistry as SkillRegistryCore,
  sendWhenReady,
  buildOnboardingPrompt,
  type FullscreenLayout,
  type DisplayMode,
  type Bookmark,
  type TrackedSession,
  type TrackableSession,
  type ClaudeRegistryEntry,
  type SessionSnapshot,
  type RestoreState,
  type RestoreLayout,
  type SkillDef,
  type RegistrySkill,
} from "@mc/shared";
import { renderConnectedAccountCard as renderGoogleAccountCard, type ToolsReady } from "./src/google/ui/account-card";
import { ConnectGoogleModal } from "./src/google/ui/connect-google-modal";
import {
  confirmGoogleAccount,
  connectModalOptions,
  googleConnectCommands,
  multiOf,
  signInAgainNotifier,
  tokensUpdatedHandler,
} from "./src/google/plugin-google";
// Rdzeń tablicy agentów (DockCore) żyje w @mc/daemon; plugin dostarcza tylko adapter
// terminali (src/dock-host.ts) i okno Electrona (src/dock/dock-window.ts).
import {
  DockCore, DOCK_DEFAULT_PORT, isCliPlaceholder, resolveDockPaths, liveDockdLock, readDockMaster, readDockSettings, dockSettingsToData,
  type DockBoardSettings, type DockMasterSettings, type DockSettingsPatch, type DockPaths,
} from "@mc/daemon";
import { PluginDockHost } from "./src/dock-host";
// Runda nocna (WP-NOC tor C): z projektów zostaje tylko to, czego potrzebuje host demona (spawn, keys,
// projectId w faktach). Panel projektów usunięty (taby zastępują projekty); w panelu są taby.
import { buildSpawnCommand, type SpawnCommandOptions } from "./src/projects-model";
import { ANY_PROJECT_ID_RE } from "./src/projects-types";
import {
  TAB_ID_RE, createTabFor, currentAfterMove, defaultTabs, normalizeTabs, pickInTab, reconcileTabs, renameTab,
  tabHasWaiting, tabsRowVisible, type TabDef,
} from "./src/tabs-model";
import { bumpSkillUsage, normalizeSkillUsage, rankSkills, shortSkillLabel, type SkillUsage } from "./src/skills-model";
import { TranscriptsPanel } from "./src/transcripts-panel";
import { DEFAULT_TRANSCRIPT_SOURCES } from "./src/transcripts-sources";
import { quotePath } from "./src/transcripts-backlog";
import { DockHostClient, startAndAwaitDaemon } from "./src/dock-host-client";
import { dockHttp } from "./src/dock-http";
import { settingsStoreForPlugin, type SettingsStore } from "./src/settings-store";
import { AppInstallController } from "./src/app-install-obsidian";
import { externalBuckets, externalCardName, externalHasWaiting, externalNote, loadExternal, mpHttpOver, remoteKey, RemotePty, staleRemoteKeys, type ExternalList, type MpHttp, type RemoteAgent } from "./src/remote-term";
import { DockWindow } from "./src/dock/dock-window";
import { createStorageMethod } from "./src/google/tokens/storage";
import { startRefreshTimer, type RefreshTimerHandle } from "./src/google/tokens/refresh";
import type { TokenStorageMethod, OAuthConfig, StoredTokens, AccountIndex } from "@mc/shared";
import { GOOGLE_WORKSPACE_SCOPES } from "@mc/shared";

// Esbuild injects these from packages/plugin/.env.local (empty strings if file absent)
declare const process: { env: { GOOGLE_OAUTH_CLIENT_ID: string; GOOGLE_OAUTH_CLIENT_SECRET: string; PATH?: string } };

const VIEW_TYPE = "mc-terminal-view";
/** Typ danych przeciąganej karty terminala (taby, decyzja 2). Terminal go ignoruje (nie wkleja ścieżki). */
const MC_CARD_MIME = "application/x-mc-terminal-card";
/** Znacznik builda z esbuild.config.mjs („2.4.1+noc.<data>.<sha>”): wersja w manifeście nie odróżnia buildów (K0-68). */
declare const __MC_BUILD__: string;
const MC_BUILD: string = typeof __MC_BUILD__ === "string" ? __MC_BUILD__ : "";
let ptyHelperPath = "";
// PTY helper Python source now imported from @mc/shared (bundled via esbuild .py text loader).

// --- Render self-heal ---
// A GPU process restart (macOS sleep/wake, driver hiccup) drops every WebGL
// context AND wipes xterm's glyph atlas pages — GPU-backed 2D canvases shared
// by all terminals with the same font config. xterm restores the GL context on
// its own (onContextLoss never fires) but re-uploads the blank atlas: cursor and
// cell backgrounds render, text does not, in old AND newly opened terminals
// (incident 15.10.2026). Fix: after any context event, clear the shared atlas
// and redraw ALL terminals in one pass — clearing per terminal at different
// moments would wipe glyphs the other terminals have already re-rasterized.
let renderLogPath = "";
const liveSessions = new Set<TerminalSession>();
let repaintTimer: number | null = null;

/** Append one line to <plugin dir>/render-events.log (rotates at 256 KB).
 *  DevTools console dies with the plugin; this trace survives a restart. */
function renderLog(event: string, detail = "") {
  const line = `${new Date().toISOString()} ${event}${detail ? " " + detail : ""}`;
  console.info("[mc-render]", line);
  if (!renderLogPath) return;
  try {
    const fs = require("fs");
    try {
      if (fs.statSync(renderLogPath).size > 256 * 1024) fs.renameSync(renderLogPath, renderLogPath + ".1");
    } catch {}
    fs.appendFileSync(renderLogPath, line + "\n");
  } catch {}
}

/** Clear the shared glyph atlas and redraw every live terminal in one pass. */
function repaintAllTerminals(reason: string): number {
  let n = 0;
  for (const s of liveSessions) {
    if (s.destroyed) continue;
    try { s.terminal.clearTextureAtlas(); n++; } catch {}
  }
  renderLog("repaint-all", `reason=${reason} sessions=${n}`);
  return n;
}

/** Debounced repaint — a GPU restart fires one event per terminal. */
function scheduleRepaintAll(reason: string, delayMs = 300) {
  if (repaintTimer !== null) window.clearTimeout(repaintTimer);
  repaintTimer = window.setTimeout(() => {
    repaintTimer = null;
    repaintAllTerminals(reason);
  }, delayMs);
}

// --- Theme helpers ---
// Build an xterm.js ITheme from Obsidian's CSS variables at runtime.
// ANSI colors use sensible defaults that adapt to light/dark mode.

/** Check if a captured ❯ input line makes a good auto-generated session name */
function isGoodAutoName(input: string): boolean {
  if (input.length < 4) return false;
  // Claude Code's dimmed empty-prompt suggestion ('Try "fix typecheck errors"') sits after the same prompt glyph.
  if (isCliPlaceholder(input)) return false;
  if (input === "claude" || input.startsWith("claude ")) return false;
  if (/^\d+\.\s/.test(input)) return false;
  if (/^\d+$/.test(input)) return false;
  const ephemeral = new Set([
    "yes", "no", "y", "n", "ok", "okay", "sure", "done",
    "exit", "quit", "help", "retry", "skip", "cancel",
    "resume", "res", "continue", "cont",
  ]);
  if (ephemeral.has(input.toLowerCase())) return false;
  return true;
}

function getObsidianTheme() {
  const s = getComputedStyle(document.body);
  return buildXtermTheme({
    getCssVar: (v) => s.getPropertyValue(v).trim(),
    isDark: document.body.classList.contains("theme-dark"),
  });
}

// --- WikiLinkAutocomplete ---
// Simpler approach: [[ passes through to the shell normally (user sees it typed).
// Dropdown appears overlaid. On accept we write "NoteName]]" to complete the link.
// On dismiss we just close the dropdown (the [[ is already in the shell).

interface AutocompleteEntry {
  name: string;        // display name (basename for files, link text for unresolved)
  folder: string;      // folder path for files, empty for unresolved
  isFile: boolean;     // true = existing file, false = unresolved link
  mtime: number;       // for sorting (0 for unresolved)
}

class WikiLinkAutocomplete {
  private app: App;
  private terminal: Terminal;
  private writeToShell: (data: string) => void;
  private active = false;
  private query = "";
  private results: AutocompleteEntry[] = [];
  private selectedIndex = 0;
  private lastCharWasBracket = false;
  private dropdownEl: HTMLElement | null = null;
  private filterTimer: ReturnType<typeof setTimeout> | null = null;
  private containerEl: HTMLElement;
  private previewEl: HTMLElement | null = null;
  private resizeDisposable: { dispose(): void } | null = null;

  constructor(app: App, terminal: Terminal, writeToShell: (data: string) => void, containerEl: HTMLElement) {
    this.app = app;
    this.terminal = terminal;
    this.writeToShell = writeToShell;
    this.containerEl = containerEl;

    // Intercept keys when autocomplete is active.
    // Nothing echoes to shell while active - user sees their typing in the dropdown header.
    this.terminal.attachCustomKeyEventHandler((e: KeyboardEvent) => {
      // Shift+Enter: send newline instead of carriage return
      if (e.type === "keydown" && e.key === "Enter" && e.shiftKey) {
        e.preventDefault();
        this.writeToShell("\n");
        return false;
      }

      if (!this.active) return true;
      if (e.type !== "keydown") return false;

      switch (e.key) {
        case "ArrowUp":
          e.preventDefault();
          this.selectedIndex = Math.max(0, this.selectedIndex - 1);
          this.renderDropdown();
          return false;
        case "ArrowDown":
          e.preventDefault();
          this.selectedIndex = Math.min(this.results.length - 1, this.selectedIndex + 1);
          this.renderDropdown();
          return false;
        case "Enter":
        case "Tab":
          e.preventDefault();
          this.accept();
          return false;
        case "Escape":
          e.preventDefault();
          this.dismiss();
          return false;
        case "Backspace":
          e.preventDefault();
          if (this.query.length > 0) {
            this.query = this.query.slice(0, -1);
            this.filterResults();
          } else {
            this.dismiss();
          }
          return false;
        default:
          if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) {
            e.preventDefault();
            this.query += e.key;
            this.filterResults();
            return false;
          }
          if (e.metaKey || e.ctrlKey) return true;
          return false;
      }
    });

    // Reposition on resize
    this.resizeDisposable = this.terminal.onResize(() => {
      if (this.active && this.dropdownEl) this.positionDropdown();
    });
  }

  /**
   * Called for every onData event. Detects [[ by tracking consecutive brackets.
   * Never consumes data - all chars go to shell normally.
   */
  handleData(data: string): void {
    if (this.active) return;

    // Check for [[ in pasted multi-char data
    if (data.length > 1) {
      if (data.includes("[[")) {
        this.activate();
      }
      this.lastCharWasBracket = data.endsWith("[");
      return;
    }

    // Single char: detect consecutive [[
    if (data === "[") {
      if (this.lastCharWasBracket) {
        this.lastCharWasBracket = false;
        this.activate();
      } else {
        this.lastCharWasBracket = true;
      }
    } else {
      this.lastCharWasBracket = false;
    }
  }

  private activate() {
    this.active = true;
    this.query = "";
    this.results = [];
    this.selectedIndex = 0;
    this.filterResults();
  }

  private accept() {
    if (this.results.length > 0 && this.selectedIndex < this.results.length) {
      const entry = this.results[this.selectedIndex];
      this.writeToShell(`${entry.name}]]`);
    } else if (this.query.length > 0) {
      // No match but user typed something - write it + close
      this.writeToShell(`${this.query}]]`);
    } else {
      this.writeToShell("]]");
    }
    this.deactivate();
  }

  private dismiss() {
    // Write whatever the user typed so far to shell so they don't lose it
    if (this.query.length > 0) {
      this.writeToShell(this.query);
    }
    this.deactivate();
  }

  private deactivate() {
    this.active = false;
    this.query = "";
    this.results = [];
    this.selectedIndex = 0;
    this.removeDropdown();
  }

  /** Gather all entries: real files + unresolved link targets */
  private getAllEntries(): AutocompleteEntry[] {
    const entries: AutocompleteEntry[] = [];
    const seen = new Set<string>();

    // Real files
    for (const f of this.app.vault.getFiles()) {
      entries.push({
        name: f.basename,
        folder: f.parent?.path || "",
        isFile: true,
        mtime: f.stat.mtime,
      });
      seen.add(f.basename.toLowerCase());
    }

    // Unresolved links from metadata cache
    const unresolved = (this.app.metadataCache as any).unresolvedLinks as Record<string, Record<string, number>> | undefined;
    if (unresolved) {
      for (const sourceFile of Object.values(unresolved)) {
        for (const linkTarget of Object.keys(sourceFile)) {
          const key = linkTarget.toLowerCase();
          if (!seen.has(key)) {
            seen.add(key);
            entries.push({
              name: linkTarget,
              folder: "",
              isFile: false,
              mtime: 0,
            });
          }
        }
      }
    }

    return entries;
  }

  private filterResults() {
    if (this.filterTimer) clearTimeout(this.filterTimer);
    this.filterTimer = setTimeout(() => {
      const q = this.query.toLowerCase();
      const allEntries = this.getAllEntries();

      if (q.length === 0) {
        // Show recent files first, then unresolved
        this.results = allEntries
          .sort((a, b) => b.mtime - a.mtime)
          .slice(0, 10);
      } else {
        const prefix: AutocompleteEntry[] = [];
        const contains: AutocompleteEntry[] = [];
        for (const entry of allEntries) {
          const name = entry.name.toLowerCase();
          if (name.startsWith(q)) prefix.push(entry);
          else if (name.includes(q)) contains.push(entry);
        }
        this.results = [...prefix, ...contains].slice(0, 10);
      }

      this.selectedIndex = Math.min(this.selectedIndex, Math.max(0, this.results.length - 1));
      this.renderDropdown();
    }, 16);
  }

  private renderDropdown() {
    if (!this.dropdownEl) {
      this.dropdownEl = document.createElement("div");
      this.dropdownEl.className = "mc-wikilink-dropdown";
      this.containerEl.appendChild(this.dropdownEl);
    }

    this.positionDropdown();

    let html = `<div class="mc-wikilink-header">[[${this.escapeHtml(this.query)}</div>`;

    if (this.results.length === 0) {
      html += `<div class="mc-wikilink-empty">No matches</div>`;
    } else {
      html += `<div class="mc-wikilink-list">`;
      this.results.forEach((entry, i) => {
        const selected = i === this.selectedIndex ? " is-selected" : "";
        const unresolvedCls = entry.isFile ? "" : " is-unresolved";
        html += `<div class="mc-wikilink-item${selected}${unresolvedCls}" data-index="${i}">`;
        html += `<span class="mc-wikilink-name">${this.escapeHtml(entry.name)}</span>`;
        if (entry.isFile && entry.folder && entry.folder !== "/") {
          html += `<span class="mc-wikilink-path">${this.escapeHtml(entry.folder)}</span>`;
        } else if (!entry.isFile) {
          html += `<span class="mc-wikilink-path">no file yet</span>`;
        }
        html += `</div>`;
      });
      html += `</div>`;
    }

    this.dropdownEl.innerHTML = html;

    this.dropdownEl.querySelectorAll(".mc-wikilink-item").forEach((el) => {
      el.addEventListener("mousedown", (e) => {
        e.preventDefault();
        e.stopPropagation();
        const idx = parseInt((el as HTMLElement).dataset.index || "0", 10);
        this.selectedIndex = idx;
        this.accept();
      });
    });

    this.renderPreview();
  }

  private positionDropdown() {
    if (!this.dropdownEl) return;

    const buf = this.terminal.buffer.active;
    const cursorX = buf.cursorX;
    const cursorY = buf.cursorY;

    const screen = this.containerEl.querySelector(".xterm-screen");
    if (!screen) return;
    const screenRect = screen.getBoundingClientRect();
    const containerRect = this.containerEl.getBoundingClientRect();
    const cols = this.terminal.cols;
    const rows = this.terminal.rows;
    const cellW = screenRect.width / cols;
    const cellH = screenRect.height / rows;

    const offsetX = screenRect.left - containerRect.left;
    const offsetY = screenRect.top - containerRect.top;

    const dropdownWidth = 300; // approximate width to clamp against
    const dropdownHeight = 220;
    const containerWidth = containerRect.width;
    const containerHeight = containerRect.height;

    // Horizontal: clamp so dropdown stays within container
    let left = offsetX + cursorX * cellW;
    if (left + dropdownWidth > containerWidth) {
      left = Math.max(4, containerWidth - dropdownWidth - 4);
    }

    // Vertical: prefer below cursor, flip above if not enough space
    const cursorBottom = offsetY + (cursorY + 1) * cellH;
    if ((containerHeight - cursorBottom) > dropdownHeight || cursorY < rows / 2) {
      this.dropdownEl.style.top = `${cursorBottom}px`;
      this.dropdownEl.style.bottom = "";
    } else {
      this.dropdownEl.style.bottom = `${containerHeight - (offsetY + cursorY * cellH)}px`;
      this.dropdownEl.style.top = "";
    }
    this.dropdownEl.style.left = `${left}px`;
  }

  private removeDropdown() {
    this.removePreview();
    if (this.dropdownEl) {
      this.dropdownEl.remove();
      this.dropdownEl = null;
    }
  }

  private async renderPreview() {
    const entry = this.results[this.selectedIndex];
    if (!entry || !entry.isFile) {
      this.removePreview();
      return;
    }

    if (!this.previewEl) {
      this.previewEl = document.createElement("div");
      this.previewEl.className = "mc-wikilink-preview";
      this.containerEl.appendChild(this.previewEl);
    }

    this.positionPreview();

    const file = this.app.vault.getAbstractFileByPath(
      entry.folder ? `${entry.folder}/${entry.name}.md` : `${entry.name}.md`
    );
    if (!file || !(file instanceof TFile)) {
      this.previewEl.innerHTML = `<div class="mc-preview-empty">File not found</div>`;
      return;
    }

    const content = await this.app.vault.cachedRead(file);
    const lines = content.split("\n").slice(0, 10);
    const preview = lines.join("\n");

    const cache = this.app.metadataCache.getFileCache(file);
    const tags = cache?.tags?.map(t => t.tag) ?? [];
    const frontmatterTags = cache?.frontmatter?.tags ?? [];
    const allTags = [...new Set([...tags, ...frontmatterTags])];

    const resolved = (this.app.metadataCache as any).resolvedLinks ?? {};
    let backlinkCount = 0;
    for (const source of Object.keys(resolved)) {
      if (resolved[source]?.[file.path]) backlinkCount++;
    }

    const modified = new Date(file.stat.mtime);
    const dateStr = modified.toLocaleDateString("en-US", {
      month: "short", day: "numeric", year: "numeric"
    });

    let html = `<div class="mc-preview-meta">`;
    html += `<span class="mc-preview-date">${dateStr}</span>`;
    html += `<span class="mc-preview-backlinks">${backlinkCount} backlink${backlinkCount !== 1 ? "s" : ""}</span>`;
    html += `</div>`;
    if (allTags.length > 0) {
      html += `<div class="mc-preview-tags">${allTags.map(t => `<span class="mc-preview-tag">${this.escapeHtml(String(t))}</span>`).join("")}</div>`;
    }
    html += `<div class="mc-preview-content">${this.escapeHtml(preview)}</div>`;
    this.previewEl.innerHTML = html;
  }

  private positionPreview() {
    if (!this.previewEl || !this.dropdownEl) return;
    const dropRect = this.dropdownEl.getBoundingClientRect();
    const containerRect = this.containerEl.getBoundingClientRect();
    const previewWidth = 280;

    const rightSpace = containerRect.right - dropRect.right;
    if (rightSpace >= previewWidth) {
      this.previewEl.style.left = `${dropRect.right - containerRect.left + 4}px`;
    } else {
      this.previewEl.style.left = `${dropRect.left - containerRect.left - previewWidth - 4}px`;
    }
    this.previewEl.style.top = this.dropdownEl.style.top;
    this.previewEl.style.bottom = this.dropdownEl.style.bottom;
    this.previewEl.style.width = `${previewWidth}px`;
  }

  private removePreview() {
    if (this.previewEl) {
      this.previewEl.remove();
      this.previewEl = null;
    }
  }

  private escapeHtml(text: string): string {
    return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  }

  destroy() {
    if (this.filterTimer) clearTimeout(this.filterTimer);
    this.removePreview();
    this.removeDropdown();
    this.resizeDisposable?.dispose();
  }
}

// --- BookmarkManager ---
// Now imported from @mc/shared (see top of file).

// --- FileOverlay ---

/** Renders a vault file inside a terminal pane, replacing the terminal visually.
 *  Used when a file is dragged from Obsidian's file explorer onto a pane. */
class FileOverlay {
  containerEl: HTMLElement;
  filePath: string;       // absolute path
  private app: App;
  private component: Component;
  destroyed = false;

  constructor(parent: HTMLElement, filePath: string, app: App, onClose: () => void) {
    this.filePath = filePath;
    this.app = app;
    this.component = new Component();
    this.component.load();

    this.containerEl = document.createElement("div");
    this.containerEl.className = "mc-file-overlay";
    parent.appendChild(this.containerEl);

    const pathMod = require("path");
    const vaultPath = (app.vault.adapter as any).basePath as string;
    const vaultRelative = pathMod.relative(vaultPath, filePath);
    const basename = pathMod.basename(filePath);

    // Toolbar
    const toolbar = this.containerEl.createDiv({ cls: "mc-file-overlay-toolbar" });
    const fileInfo = toolbar.createDiv({ cls: "mc-file-overlay-info" });
    const iconEl = fileInfo.createDiv({ cls: "mc-file-overlay-icon" });
    setIcon(iconEl, "file-text");
    fileInfo.createSpan({ cls: "mc-file-overlay-name", text: basename });

    const actions = toolbar.createDiv({ cls: "mc-file-overlay-actions" });

    const openBtn = actions.createEl("button", { cls: "mc-file-overlay-btn" });
    setIcon(openBtn, "external-link");
    openBtn.title = "Open in editor";
    openBtn.addEventListener("click", () => {
      const file = this.app.vault.getAbstractFileByPath(vaultRelative);
      if (file instanceof TFile) {
        this.app.workspace.openLinkText(vaultRelative, "", false);
      }
    });

    const closeBtn = actions.createEl("button", { cls: "mc-file-overlay-btn mc-file-overlay-close" });
    setIcon(closeBtn, "x");
    closeBtn.title = "Close file view";
    closeBtn.addEventListener("click", () => onClose());

    // Content
    const contentEl = this.containerEl.createDiv({ cls: "mc-file-overlay-content" });
    this.renderContent(contentEl, vaultRelative, basename);
  }

  private async renderContent(contentEl: HTMLElement, vaultRelative: string, basename: string) {
    const pathMod = require("path");
    const ext = pathMod.extname(basename).toLowerCase();
    const IMAGE_EXTS = new Set([".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".svg"]);

    if (IMAGE_EXTS.has(ext)) {
      const img = contentEl.createEl("img", { cls: "mc-file-overlay-image" });
      img.src = `file://${this.filePath}`;
      img.alt = basename;
      return;
    }

    const file = this.app.vault.getAbstractFileByPath(vaultRelative);
    if (!(file instanceof TFile)) {
      // Try reading from filesystem directly (external file)
      try {
        const fs = require("fs");
        const raw = fs.readFileSync(this.filePath, "utf-8");
        const pre = contentEl.createEl("pre", { cls: "mc-file-overlay-raw" });
        pre.createEl("code", { text: raw });
      } catch {
        contentEl.createSpan({ cls: "mc-file-overlay-error", text: "Cannot read file" });
      }
      return;
    }

    const content = await this.app.vault.read(file);

    if ([".md", ".markdown"].includes(ext)) {
      const wrapper = contentEl.createDiv({ cls: "mc-file-overlay-markdown markdown-rendered" });
      await MarkdownRenderer.render(this.app, content, wrapper, vaultRelative, this.component);
    } else {
      const pre = contentEl.createEl("pre", { cls: "mc-file-overlay-raw" });
      pre.createEl("code", { text: content });
    }
  }

  destroy() {
    if (this.destroyed) return;
    this.destroyed = true;
    this.component.unload();
    this.containerEl.remove();
  }
}

// --- TerminalSession ---

class TerminalSession {
  terminal: Terminal;
  fitAddon: FitAddon;
  process: ChildProcess;
  containerEl: HTMLElement;
  /** Body wrapper hosting the xterm element. FitAddon sizes the terminal from
   *  the xterm element's PARENT box — the 24px session toolbar must live
   *  outside that box or every fit() overshoots and clips the bottom row. */
  bodyEl: HTMLElement;
  id: number;
  name: string;
  app: App;
  textareaEl: HTMLTextAreaElement | null = null;
  private autocomplete: WikiLinkAutocomplete | null = null;
  private bookmarkManager: BookmarkManager | null = null;
  hasActivity = false;
  destroyed = false;
  fileOverlay: FileOverlay | null = null;
  /** Visual glyph for compact sidebar. Glyph id (e.g. "circle") or skill icon name (e.g. "rocket"). */
  glyph = "";
  _lastStdoutAt = 0;
  /** Changes on every user keystroke/paste, including cursor movement. */
  _dockInputRevision = 0;
  /** MC_TERMINAL_ID tego PTY ("obsidian:<instance>:<viewNo>:<id>") — wiąże hooki agentów z terminalem. */
  mcTerminalId = "";
  /** Skill id/label if session was launched from a skill (set by launchSkill). Null otherwise. */
  skillName: string | null = null;
  /** Cached cwd for snapshot restore. Not updated live — set on creation, restored on replay. */
  cwd: string | null = null;
  /** Claude Code session UUID bound to this terminal (transcript file in
   *  ~/.claude/projects/<munged-cwd>/). Set by TerminalView.bindClaudeSessions(). */
  claudeSessionId: string | null = null;
  /** Project the terminal was started in (moduleONE board project id, WP-NOC K.6) — sent in host
   *  facts so the daemon files the agent under it; survives a view reload via the snapshot. */
  projectId: string | null = null;
  /** Tab panelu (ręczna grupa terminali tego okna). Przeżywa restart w migawce. */
  tabId: string | null = null;
  /** Epoch ms when a `claude` launch command was typed into this session.
   *  While set, the binder looks for a transcript file created after it. */
  _claudeLaunchAt: number | null = null;
  /** External tab: agent on another Mac of this person (stand-in process, no shell, no hooks, not in snapshots). */
  remote = false;
  private _activityCallback: ((session: TerminalSession) => void) | null = null;
  setActivityCallback(cb: ((session: TerminalSession) => void) | null) {
    this._activityCallback = cb;
  }

  constructor(
    parent: HTMLElement,
    id: number,
    cwd: string,
    app: App,
    opts: { env?: Record<string, string>; mcTerminalId?: string; source?: () => ChildProcess } = {},
  ) {
    this.id = id;
    this.remote = !!opts.source;
    this.mcTerminalId = opts.mcTerminalId ?? "";
    this.name = `zsh ${id}`;
    this.app = app;
    this.cwd = cwd;

    this.containerEl = parent.createDiv({ cls: "mc-terminal-session" });
    // Dedicated xterm host. FitAddon measures the xterm element's parent, so
    // this wrapper must contain ONLY the terminal (toolbar/overlays go to
    // containerEl). See "terminal clipped at bottom" fix.
    this.bodyEl = this.containerEl.createDiv({ cls: "mc-terminal-body" });

    this.terminal = new Terminal({
      cursorBlink: true,
      fontSize: 13.5,
      lineHeight: 1.4,
      letterSpacing: 0.3,
      fontFamily: "'SF Mono', 'IBM Plex Mono', ui-monospace, 'Cascadia Code', monospace",
      fontWeight: "400",
      fontWeightBold: "600",
      theme: getObsidianTheme(),
      allowProposedApi: true,
      macOptionIsMeta: false,
      macOptionClickForcesSelection: false,
    });

    this.fitAddon = new FitAddon();
    this.terminal.loadAddon(this.fitAddon);
    this.terminal.open(this.bodyEl);

    // WebGL renderer — eliminates DOM-renderer scroll artefacts (residual chars,
    // colour bleed). Falls back to the DOM renderer if WebGL2 is unavailable or
    // the GPU context is lost for good. Context events fire on xterm's own
    // canvas; capture listeners on bodyEl see them without touching xterm
    // internals. See "Render self-heal" at the top of the file.
    this.bodyEl.addEventListener("webglcontextlost", () => {
      renderLog("webgl-context-lost", `session=${this.id}`);
    }, true);
    this.bodyEl.addEventListener("webglcontextrestored", () => {
      // Runs before xterm's own restore handler — the debounce lets it finish.
      renderLog("webgl-context-restored", `session=${this.id}`);
      scheduleRepaintAll("context-restored");
    }, true);
    try {
      const webgl = new WebglAddon();
      webgl.onContextLoss(() => {
        renderLog("webgl-fallback-dom", `session=${this.id}`);
        webgl.dispose();
        scheduleRepaintAll("fallback-dom");
      });
      this.terminal.loadAddon(webgl);
    } catch (e) {
      renderLog("webgl-unavailable", `session=${this.id} ${String(e)}`);
    }
    liveSessions.add(this);

    // Grab the hidden textarea xterm.js creates for input
    this.textareaEl = this.containerEl.querySelector(".xterm-helper-textarea");

    // Spawn zsh inside a real PTY via shared spawnPtyShell helper (uses Python PTY helper).
    // External tab: `opts.source` gives a stand-in process (remote agent), no local shell.
    this.process = opts.source ? opts.source() : spawnPtyShell({
      helperPath: ptyHelperPath,
      cwd,
      cols: 80,
      rows: 24,
      env: opts.env,
      mcTerminalId: opts.mcTerminalId,
    }).process;

    this.process.on("error", (err: Error) => {
      console.error("[modular-context] Failed to spawn python3:", err);
      this.terminal.write("\r\n\x1b[31m[Error] python3 not found. Install Python 3 to use the terminal.\x1b[0m\r\n");
    });

    // Wiki-link autocomplete (not for a remote agent: vault links mean nothing on the other Mac)
    if (!this.remote) this.autocomplete = new WikiLinkAutocomplete(
      app, this.terminal, (data: string) => this.process.stdin?.write(data), this.containerEl
    );

    // Bookmark manager
    this.bookmarkManager = new BookmarkManager(this.terminal, this.containerEl);

    // Wire I/O
    this.terminal.onData((data) => {
      this._dockInputRevision++;
      this.autocomplete?.handleData(data);
      this.process.stdin?.write(data);
    });

    this.process.stdout?.on("data", (data: Buffer) => {
      this.terminal.write(data);
      this._lastStdoutAt = Date.now();
      if (this._activityCallback) this._activityCallback(this);
    });

    this.process.stderr?.on("data", (data: Buffer) => {
      this.terminal.write(data);
    });

    this.process.on("exit", () => {
      this.terminal.write("\r\n[Process exited]\r\n");
    });

    // When xterm.js changes cols/rows after a fit, tell the PTY
    this.terminal.onResize(({ cols, rows }) => {
      this.process.stdin?.write(`\x1b]R;${cols};${rows}\x07`);
    });

    // Initial fit after a tick (container needs to be laid out)
    setTimeout(() => this.fit(), 50);

    // Drag-and-drop: accept files dragged onto the terminal and paste their paths.
    // Use capture phase so events reach the terminal before Obsidian's workspace
    // handlers can intercept them.
    const captureOpt = { capture: true };
    let dragCounter = 0;
    // Capture Obsidian's internal drag info (tab/file-explorer drags) early —
    // dragManager.draggable may be cleared by the time the drop event fires.
    let savedDraggable: any = null;
    this.containerEl.addEventListener("dragover", (e) => {
      if (e.dataTransfer?.types?.includes(MC_CARD_MIME)) return; // karta terminala z panelu (taby)
      e.preventDefault();
      e.stopPropagation();
      if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
      // Highlight active drop zone half based on cursor position
      if (this.dropZoneEl) {
        const rect = this.dropZoneEl.getBoundingClientRect();
        const midX = rect.left + rect.width / 2;
        const leftHalf = this.dropZoneEl.querySelector(".mc-dropzone-paste");
        const rightHalf = this.dropZoneEl.querySelector(".mc-dropzone-open");
        if (leftHalf && rightHalf) {
          leftHalf.classList.toggle("is-active", e.clientX <= midX);
          rightHalf.classList.toggle("is-active", e.clientX > midX);
        }
      }
    }, captureOpt);

    this.containerEl.addEventListener("dragenter", (e) => {
      if (e.dataTransfer?.types?.includes(MC_CARD_MIME)) return; // karta terminala z panelu (taby)
      e.preventDefault();
      e.stopPropagation();
      dragCounter++;
      if (dragCounter === 1) {
        this.showDropZone();
        // Snapshot Obsidian's internal draggable (set by tab / file-explorer drags)
        const dm = (this.app as any).dragManager;
        savedDraggable = dm?.draggable ?? dm?.currentDraggable ?? null;
      }
    }, captureOpt);

    this.containerEl.addEventListener("dragleave", (e) => {
      if (e.dataTransfer?.types?.includes(MC_CARD_MIME)) return; // karta terminala z panelu (taby)
      e.preventDefault();
      e.stopPropagation();
      dragCounter--;
      if (dragCounter <= 0) {
        dragCounter = 0;
        this.hideDropZone();
        savedDraggable = null;
      }
    }, captureOpt);

    this.containerEl.addEventListener("drop", (e) => {
      if (e.dataTransfer?.types?.includes(MC_CARD_MIME)) return; // karta terminala z panelu (taby)
      e.preventDefault();
      e.stopPropagation();
      // Detect which drop zone half was targeted
      const dzRect = this.dropZoneEl?.getBoundingClientRect();
      const wantOpen = dzRect ? e.clientX > dzRect.left + dzRect.width / 2 : false;
      dragCounter = 0;
      this.hideDropZone();
      this.handleDrop(e, wantOpen, savedDraggable);
      savedDraggable = null;
    }, captureOpt);
  }

  private dropZoneEl: HTMLElement | null = null;
  private dropBadgeTimer: ReturnType<typeof setTimeout> | null = null;

  private showDropZone() {
    if (this.dropZoneEl) return;
    this.dropZoneEl = document.createElement("div");
    this.dropZoneEl.className = "mc-terminal-dropzone";
    this.dropZoneEl.innerHTML = `
      <div class="mc-dropzone-half mc-dropzone-paste">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M17 10H3"/><path d="M21 6H3"/><path d="M21 14H3"/><path d="M17 18H3"/></svg>
        <span class="mc-dropzone-label">Paste path</span>
      </div>
      <div class="mc-dropzone-half mc-dropzone-open">
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><polyline points="14 2 14 8 20 8"/><line x1="16" y1="13" x2="8" y2="13"/><line x1="16" y1="17" x2="8" y2="17"/><polyline points="10 9 9 9 8 9"/></svg>
        <span class="mc-dropzone-label">Open here</span>
      </div>`;
    this.containerEl.appendChild(this.dropZoneEl);
    // Trigger animation on next frame
    requestAnimationFrame(() => this.dropZoneEl?.addClass("is-visible"));
  }

  private hideDropZone() {
    if (!this.dropZoneEl) return;
    this.dropZoneEl.remove();
    this.dropZoneEl = null;
  }

  private showDropBadge(filePaths: string[]) {
    // Clear any existing badge
    if (this.dropBadgeTimer) clearTimeout(this.dropBadgeTimer);
    this.containerEl.querySelector(".mc-drop-badge")?.remove();

    const pathMod = require("path");
    const badge = document.createElement("div");
    badge.className = "mc-drop-badge";

    const IMAGE_EXTS = new Set([".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".svg"]);

    for (const fp of filePaths) {
      const item = document.createElement("div");
      item.className = "mc-drop-badge-item";

      const ext = pathMod.extname(fp).toLowerCase();
      const basename = pathMod.basename(fp);

      if (IMAGE_EXTS.has(ext)) {
        const thumb = document.createElement("img");
        thumb.className = "mc-drop-badge-thumb";
        thumb.src = `file://${fp}`;
        item.appendChild(thumb);
      }

      const nameEl = document.createElement("span");
      nameEl.className = "mc-drop-badge-name";
      nameEl.textContent = basename;
      item.appendChild(nameEl);

      badge.appendChild(item);
    }

    this.containerEl.appendChild(badge);
    requestAnimationFrame(() => badge.addClass("is-visible"));

    this.dropBadgeTimer = setTimeout(() => {
      badge.removeClass("is-visible");
      setTimeout(() => badge.remove(), 300);
    }, 3000);
  }

  /** Handle a drop event: extract file paths and write them to the shell,
   *  or open the file as a file overlay if wantOpen is true.
   *  @param draggable Obsidian's internal drag info (from dragManager), captured during dragenter */
  private handleDrop(e: DragEvent, wantOpen = false, draggable?: any) {
    if (this.remote) return; // local paths mean nothing on the other Mac
    const paths: string[] = [];
    const vaultPath = (this.app.vault.adapter as any).basePath as string;
    const pathMod = require("path");

    // 1. Native filesystem files (dragged from Finder, desktop, etc.)
    if (e.dataTransfer?.files && e.dataTransfer.files.length > 0) {
      for (let i = 0; i < e.dataTransfer.files.length; i++) {
        const file = e.dataTransfer.files[i];
        if ((file as any).path) {
          paths.push((file as any).path);
        }
      }
    }

    // 2. Files without .path (e.g. macOS screenshot thumbnails, or files from
    //    some apps that don't expose the filesystem path). Save blob to tmp,
    //    then paste that path. Works for any file type, not just images.
    if (paths.length === 0 && e.dataTransfer?.files && e.dataTransfer.files.length > 0) {
      const blobFiles: File[] = [];
      for (let i = 0; i < e.dataTransfer.files.length; i++) {
        blobFiles.push(e.dataTransfer.files[i]);
      }
      if (blobFiles.length > 0) {
        this.saveDroppedFiles(blobFiles);
        return; // async path handles writing to shell
      }
    }

    // 3. Obsidian internal files (dragged from the file explorer sidebar).
    //    Obsidian sets multiple data types; try them in order of specificity.
    if (paths.length === 0 && e.dataTransfer) {
      let relativePath = "";

      // Obsidian may set the vault-relative path in text/plain
      const plain = e.dataTransfer.getData("text/plain")?.trim();
      if (plain && !plain.startsWith("http") && !plain.startsWith("data:")) {
        relativePath = plain;
      }

      // Also check text/uri-list (Obsidian sometimes uses file:// URIs)
      if (!relativePath) {
        const uriList = e.dataTransfer.getData("text/uri-list")?.trim();
        if (uriList) {
          for (const uri of uriList.split("\n")) {
            const trimmed = uri.trim();
            if (trimmed.startsWith("file://")) {
              try {
                paths.push(decodeURIComponent(trimmed.replace("file://", "")));
              } catch { /* skip malformed URIs */ }
            } else if (trimmed.startsWith("app://")) {
              // Obsidian app:// URIs encode vault-relative paths
              const match = trimmed.match(/app:\/\/[^/]+\/(.+)/);
              if (match) {
                paths.push(pathMod.join(vaultPath, decodeURIComponent(match[1])));
              }
            }
          }
        }
      }

      if (relativePath && paths.length === 0) {
        paths.push(pathMod.join(vaultPath, relativePath));
      }
    }

    // 4. Obsidian internal drag (tab drags, file-explorer drags via dragManager).
    //    dragManager.draggable is set by Obsidian when dragging tabs or files
    //    but doesn't populate the standard dataTransfer with file paths.
    if (paths.length === 0 && draggable) {
      const file = draggable.file ?? draggable.files?.[0];
      if (file instanceof TFile) {
        paths.push(pathMod.join(vaultPath, file.path));
      }
    }

    if (paths.length === 0) return;

    // "Open here" mode: render the file in an overlay, hiding the terminal
    if (wantOpen) {
      this.openFileOverlay(paths[0]);
      return;
    }

    this.pastePaths(paths);
  }

  /** Wkleja ścieżki do powłoki jak upuszczenie pliku: bez Entera, z plakietką potwierdzenia.
   *  Domyślnie apostrofy tylko przy znakach specjalnych (shellEscape); TRANSCRIPTS (decyzja 11)
   *  podaje własny zapis (zawsze w apostrofach) i spację na końcu. */
  pastePaths(paths: string[], quote: (p: string) => string = (p) => this.shellEscape(p), suffix = ""): boolean {
    if (paths.length === 0 || !this.process?.stdin || this.destroyed || this.remote) return false;
    this.process.stdin.write(paths.map(quote).join(" ") + suffix);
    this.showDropBadge(paths);
    return true;
  }

  /** Save dropped file blobs to tmp files, then paste paths into the shell.
   *  Works for any file type — images, PDFs, docs, etc. */
  private async saveDroppedFiles(files: File[]) {
    const os = require("os");
    const fs = require("fs");
    const pathMod = require("path");
    const saved: string[] = [];

    for (const file of files) {
      // Derive extension from MIME type or filename
      let ext = "bin";
      if (file.name && file.name.includes(".")) {
        ext = file.name.split(".").pop() || "bin";
      } else if (file.type) {
        ext = file.type.split("/")[1]?.replace("jpeg", "jpg") || "bin";
      }
      const ts = new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19);
      const safeName = file.name
        ? file.name.replace(/[^a-zA-Z0-9._-]/g, "_")
        : `drop-${ts}-${Math.random().toString(36).slice(2, 6)}.${ext}`;
      const tmpPath = pathMod.join(os.tmpdir(), safeName);

      try {
        const buf = Buffer.from(await file.arrayBuffer());
        fs.writeFileSync(tmpPath, buf);
        saved.push(tmpPath);
      } catch (err) {
        console.error("[modular-context] failed to save dropped file:", err);
      }
    }

    if (saved.length === 0) return;

    this.pastePaths(saved);
  }

  /** Escape a file path for safe insertion into a shell command */
  private shellEscape(p: string): string {
    if (/^[a-zA-Z0-9_.\/\-]+$/.test(p)) return p;
    return "'" + p.replace(/'/g, "'\\''") + "'";
  }

  captureOutput(): string {
    const sel = this.terminal.getSelection();
    if (sel && sel.trim().length > 0) return sel;
    const buf = this.terminal.buffer.active;
    const lines: string[] = [];
    const start = Math.max(0, buf.length - 50);
    for (let i = start; i < buf.length; i++) {
      const line = buf.getLine(i)?.translateToString(true);
      if (line !== undefined) lines.push(line);
    }
    return lines.join("\n").trimEnd();
  }

  /** Read last N non-empty lines from terminal buffer (oldest first). */
  readTail(count: number): string[] {
    const buf = this.terminal.buffer.active;
    const collected: string[] = [];
    const start = Math.max(0, buf.length - 80);
    for (let i = buf.length - 1; i >= start && collected.length < count; i--) {
      const line = buf.getLine(i)?.translateToString(true)?.trimEnd();
      if (line && line.trim().length > 0) collected.push(line);
    }
    return collected.reverse();
  }

  /** Capture a SessionSnapshot from this session's current state.
   *  Called on view close / plugin unload for the restore picker.
   *  tracker may be null if session was never tracked (plain zsh session). */
  captureSnapshot(tracker: AgentTracker | null): SessionSnapshot {
    const trackedSkill = tracker?.getTracked(this.id)?.skillName;
    const snap: SessionSnapshot & { projectId?: string; tabId?: string } = {
      id: this.id,
      name: this.name,
      glyph: this.glyph,
      skillName: this.skillName ?? trackedSkill ?? undefined,
      agentStatus: tracker?.getStatus(this.id),
      claudeSessionId: this.claudeSessionId ?? undefined,
      bufferTail: this.readTail(30),
      cwd: this.cwd ?? undefined,
      lastActivityAt: this._lastStdoutAt || Date.now(),
      archived: false,
      savedAt: Date.now(),
    };
    if (this.projectId) snap.projectId = this.projectId;
    if (this.tabId) snap.tabId = this.tabId;
    return snap;
  }

  /** Write a read-only preamble showing the previous session's last output into xterm.
   *  Does NOT send any input to the PTY. Used when materializing a restored session. */
  replayTail(lines: string[]) {
    if (!lines || lines.length === 0) return;
    const dim = "\x1b[2m";
    const reset = "\x1b[0m";
    const header = `${dim}─── previous session tail (read-only) ───${reset}`;
    const footer = `${dim}─── end of tail — fresh shell below ───${reset}`;
    const body = lines.map((l) => `${dim}│${reset} ${l}`).join("\r\n");
    this.terminal.write(`${header}\r\n${body}\r\n${footer}\r\n\r\n`);
  }

  fit() {
    try {
      this.fitAddon.fit();
    } catch {
      // Container may not be visible yet
    }
  }

  focus() {
    // Retry focus until it actually takes (container may not be laid out yet)
    const attempt = (retries: number) => {
      if (this.textareaEl) {
        this.textareaEl.focus({ preventScroll: true });
      } else {
        this.terminal.focus();
      }
      if (document.activeElement !== this.textareaEl && retries > 0) {
        requestAnimationFrame(() => attempt(retries - 1));
      }
    };
    attempt(10);
  }

  show(skipFocus = false) {
    this.containerEl.addClass("is-active");
    requestAnimationFrame(() => {
      this.fit();
      if (!skipFocus) this.focus();
    });
  }

  hide() {
    this.containerEl.removeClass("is-active");
  }

  updateTheme() {
    this.terminal.options.theme = getObsidianTheme();
  }

  addBookmark(label?: string) { this.bookmarkManager?.addBookmark(label); }
  nextBookmark() { this.bookmarkManager?.jumpNext(); }
  prevBookmark() { this.bookmarkManager?.jumpPrev(); }
  clearBookmarks() { this.bookmarkManager?.clearAll(); }

  /** Open a file overlay, hiding the terminal. The file is rendered as
   *  markdown (for .md) or raw text. Close button restores the terminal. */
  openFileOverlay(filePath: string) {
    this.closeFileOverlay();
    this.containerEl.classList.add("has-file-overlay");
    this.fileOverlay = new FileOverlay(this.containerEl, filePath, this.app, () => {
      this.closeFileOverlay();
    });
  }

  closeFileOverlay() {
    if (this.fileOverlay) {
      this.fileOverlay.destroy();
      this.fileOverlay = null;
    }
    this.containerEl.classList.remove("has-file-overlay");
    // Re-fit and focus terminal after revealing it
    requestAnimationFrame(() => {
      this.fit();
      this.focus();
    });
  }

  destroy() {
    // Mark destroyed FIRST so any callback that slips through bails out
    this.destroyed = true;
    liveSessions.delete(this);

    // Detach all process listeners BEFORE kill+dispose. process.kill() is
    // async — without this, the exit/data events fire after terminal.dispose()
    // and `terminal.write()` throws on a disposed terminal, crashing Obsidian.
    try { this.process.stdout?.removeAllListeners("data"); } catch {}
    try { this.process.stderr?.removeAllListeners("data"); } catch {}
    try { this.process.removeAllListeners("exit"); } catch {}
    try { this.process.removeAllListeners("error"); } catch {}

    this.bookmarkManager?.destroy();
    this.autocomplete?.destroy();
    if (this.fileOverlay) { this.fileOverlay.destroy(); this.fileOverlay = null; }
    try {
      this.process.kill("SIGTERM");
    } catch {
      // Already dead
    }
    try { this.terminal.dispose(); } catch {}
    this.containerEl.remove();
  }
}

// --- TerminalView ---

/** Licznik widoków terminali w tej instancji pluginu (MC_TERMINAL_ID = obsidian:<instance>:<viewNo>:<id>). */
let nextTerminalViewNo = 1;
/** Losowy znacznik tej instancji pluginu (to okno vaulta, to załadowanie). Licznik widoków i
 *  numery sesji wracają po restarcie i są niezależne w każdym oknie, więc bez znacznika nowy
 *  terminal dostałby MC_TERMINAL_ID terminala sprzed restartu albo z drugiego okna. */
const TERMINAL_INSTANCE = Math.random().toString(36).slice(2, 10);

class TerminalView extends ItemView {
  /** Stały przez życie widoku numer — część MC_TERMINAL_ID jego terminali. */
  readonly viewNo = nextTerminalViewNo++;
  sessions: TerminalSession[] = [];
  activeSession: TerminalSession | null = null;
  nextId = 1;
  tabBarEl!: HTMLElement;
  sessionsEl!: HTMLElement;
  sidebarEl!: HTMLElement;
  workingEl!: HTMLElement;
  reviewEl!: HTMLElement;
  waitingEl!: HTMLElement;
  /** Waiting section wrapper — hidden entirely when no session is blocked on input.
   *  null in compact mode (glyphs share one container). */
  private waitingSectionEl: HTMLElement | null = null;
  /** Workflows section (multi-agent runs under this vault's transcript dir).
   *  Expanded sidebar only — null in compact mode; hidden entirely when empty. */
  private workflowSectionEl: HTMLElement | null = null;
  private workflowListEl: HTMLElement | null = null;
  /** Recently-active workflow runs (newest first, capped) — refreshed every 10s
   *  from journal.jsonl files; pure fs reads, kept across failures. */
  private workflowRuns: Array<{ runId: string; sessionId: string; name: string; done: number; started: number; mtime: number }> = [];
  private workflowRefreshInterval: ReturnType<typeof setInterval> | null = null;
  resizeObserver: ResizeObserver | null = null;
  fullscreenManager: FullscreenManager | null = null;
  private resizeTimer: ReturnType<typeof setTimeout> | null = null;
  private isRenaming = false;
  private sidebarTimerInterval: ReturnType<typeof setInterval> | null = null;
  private sidebarPollInterval: ReturnType<typeof setInterval> | null = null;
  /** Periodic snapshot persist — crash-safe restore (not only graceful close). */
  private snapshotInterval: ReturnType<typeof setInterval> | null = null;
  /** Periodic Claude session UUID binder (transcript file ↔ terminal). */
  private claudeBindInterval: ReturnType<typeof setInterval> | null = null;
  tracker: AgentTracker | null = null;
  /** Live Claude Code session registry (~/.claude/sessions/) — injected by
   *  TerminalPlugin, shared across views. Consumed by registry-driven status. */
  registry: ClaudeSessionRegistry | null = null;
  autoMode = false;
  aiProvider: "claude" | "codex" = "claude";
  /** CLAUDE_CODE_NO_FLICKER — enables alt screen buffer rendering to fix scroll-jump / flicker bugs. */
  antiFlicker = false;
  /** Session IDs already claimed by open terminals (prevents round-robin collisions). */
  private usedSessionIds = new Set<string>();
  private sidebarDirty = true;
  /** @deprecated Use displayMode.layout. Kept until full Iter 10 cleanup. */
  inlineLayout: FullscreenLayout = "single";
  customSkills: SkillDef[] = [];
  standbyEl!: HTMLElement;
  // --- External tab (Multiplayer "Your Macs"): agents on other Macs of this person, in-memory only ---
  /** The service has Multiplayer on and at least one own Mac (no entry otherwise). */
  externalAvailable = false;
  /** External is the current tab (local tabs keep their own `currentTab`). */
  externalActive = false;
  externalList: ExternalList = { enabled: false, macs: [] };
  externalLoading = false;
  /** Open remote terminals, key = Mac/agent; never saved, never in `sessions`. */
  externalSessions = new Map<string, TerminalSession>();
  externalCurrent: TerminalSession | null = null;
  private externalNextId = -1;
  /** Compact sidebar mode — icon-only 48px. Starts expanded (false), not persisted. */
  sidebarCompact = false;

  // --- Taby panelu: ręczne grupy terminali tego okna ---
  /** Taby w kolejności rzędu; zawsze co najmniej jeden. Zapis: data.json `terminalTabs`. */
  tabs: TabDef[] = defaultTabs().tabs;
  /** Bieżący tab: panel i układ pokazują tylko jego terminale, reszta działa w tle. */
  currentTab: string = defaultTabs().current;
  /** Nazwy tabów znanych w tym uruchomieniu (przywraca tab, gdy sesja z migawki wraca po przycięciu). */
  private tabMemory = new Map<string, string>();
  /** Ostatnio aktywny terminal każdego taba (powrót do taba pokazuje ten sam terminal). */
  private tabLastActive = new Map<string, number>();
  private tabsRowEl: HTMLElement | null = null;
  /** Trwa przeciąganie karty: przerysowanie kart wstrzymane (jak isRenaming), rząd tabów widoczny. */
  private isDragging = false;
  private dragSessionId: number | null = null;
  /** Tab, którego nazwa jest właśnie edytowana w miejscu (dwuklik / „Rename tab…”). */
  private tabRenameId: string | null = null;
  /** Zapisy tabów do data.json po kolei (odczyt-zmiana-zapis bez wyścigu między sobą). */
  private tabsSaveChain: Promise<void> = Promise.resolve();
  /** Licznik uruchomień skilli (data.json `skillUsage`, decyzja 7): górne 3 = najczęściej używane. */
  skillUsage: SkillUsage = {};
  /** „show N hidden” w SKILLS rozwinięte (pamięć widoku, nie data.json). */
  private skillsExpanded = false;
  /** Mini-sekcja TRANSCRIPTS (decyzje 9–14); stan (lista, zaznaczenie, zwinięcie) przeżywa buildSidebar(). */
  private transcripts: TranscriptsPanel | null = null;

  // --- New unified state (Iter 1) — single source of truth ---
  /** Display mode + layout. Replaces inlineLayout + FullscreenManager.layout. */
  displayMode: DisplayMode = { kind: "inline", layout: "single" };
  /** Parking zone for sessions not currently in any visible pane.
   *  Sessions stay attached to the DOM here so xterm/listeners survive. */
  parkingEl!: HTMLElement;
  /** Reference to active FullscreenManager when fullscreen is open. null otherwise.
   *  Allows renderLayout() to know if it should render into fs.gridEl or sessionsEl. */
  fs: FullscreenManager | null = null;
  /** Persistent pane→session assignment for multi-pane layouts.
   *  paneSlots[i] = session rendered in slot i. Preserved across switchTo()
   *  so swapping sessions replaces the currently FOCUSED slot, not always the last.
   *  Kept in sync by syncPaneSlots(). */
  paneSlots: TerminalSession[] = [];

  getViewType() { return VIEW_TYPE; }
  getDisplayText() { return "Terminal"; }
  getIcon() { return "ros-signet"; }

  getState() {
    return {
      sessions: this.sessions.map((s) => ({ id: s.id, name: s.name, glyph: s.glyph })),
      activeId: this.activeSession?.id ?? null,
      nextId: this.nextId,
      layout: this.displayMode.layout,
    };
  }

  /** Legacy session descriptors stashed by setState — resolved in onOpen against
   *  the saveData snapshots. Used only for migration fallback when plugin was
   *  upgraded from a pre-picker version (snapshots don't exist yet). */
  _pendingLegacySessions: Array<{ id: number; name: string; glyph: string }> | null = null;
  /** Guards against multiple picker invocations if Obsidian calls setState() twice */
  _pickerHandled = false;

  async setState(state: any, result: any) {
    if (state?.sessions?.length > 0) {
      // Do NOT spawn TerminalSession objects here anymore. The restore picker
      // (opened from onOpen) will materialize only user-selected sessions from
      // saveData snapshots. We just stash metadata for migration fallback
      // (pre-picker upgrade: snapshots missing but view state has sessions).
      this._pendingLegacySessions = state.sessions.map((s: any) => ({
        id: s.id,
        name: s.name ?? `zsh ${s.id}`,
        glyph: s.glyph ?? "",
      }));
      this.nextId = state.nextId ?? 1;

      // Restore layout immediately — picker respects it
      if (state.layout) {
        this.displayMode.layout = state.layout as FullscreenLayout;
        this.inlineLayout = state.layout as FullscreenLayout;
      }
    }
    return super.setState(state, result);
  }

  async onOpen() {
    const container = this.containerEl.children[1] as HTMLElement;
    container.empty();
    container.addClass("mc-terminal-container");

    // Stop keyboard events from bubbling to Obsidian hotkeys while typing
    container.addEventListener("keydown", (e) => {
      if (!e.metaKey) {
        e.stopPropagation();
      }
    });

    // Capture all wheel/scroll events so Obsidian doesn't intercept them.
    container.addEventListener("wheel", (e) => {
      e.stopPropagation();
    });

    // Click to focus the terminal textarea.
    container.addEventListener("mousedown", (e) => {
      if ((e.target as HTMLElement).closest(".mc-terminal-sidebar")) return;
      setTimeout(() => this.activeSession?.focus(), 0);
    });

    // Main area: terminal sessions (left)
    this.sessionsEl = container.createDiv({ cls: "mc-terminal-sessions" });

    // Parking zone — sessions live here when not visible in any pane.
    // Stays in DOM so xterm renderer + event listeners remain alive.
    // CSS hides it via display:none.
    this.parkingEl = container.createDiv({ cls: "mc-parking" });

    // Sidebar (right): dashboard + standby + working + to review
    this.sidebarEl = container.createDiv({ cls: "mc-terminal-sidebar" });
    await this.loadCustomSkills();
    this.buildSidebar();
    // TRANSCRIPTS: przy starcie tylko odczyt listy z ostatniego fetcha (bez sieci, bez zapisu).
    void this.getTranscripts().loadInitial();
    this.registerEvent(
      this.app.workspace.on("file-open", (file: TFile | null) => this.transcripts?.noteFileOpened(file?.path))
    );

    // Hidden tab bar (still needed for fullscreen manager compatibility)
    this.tabBarEl = document.createElement("div");

    // Resize observer to refit terminals (debounced for smooth dragging).
    // Only active in inline mode — fullscreen has its own resize observer
    // on gridEl, set up by FullscreenManager.enter().
    this.resizeObserver = new ResizeObserver(() => {
      if (this.resizeTimer) clearTimeout(this.resizeTimer);
      this.resizeTimer = setTimeout(() => {
        if (this.displayMode.kind !== "inline") return;
        for (const s of this.computeVisible(this.displayMode.layout)) s.fit();
      }, 60);
    });
    this.resizeObserver.observe(this.sessionsEl);

    // Fullscreen manager
    this.fullscreenManager = new FullscreenManager(this, {
      setIcon: (el, iconName) => setIcon(el, iconName),
      showContextMenu: (items, ev) => {
        const menu = new Menu();
        for (const it of items) {
          menu.addItem((mi) => {
            mi.setTitle(it.title);
            if (it.icon) mi.setIcon(it.icon);
            mi.onClick(it.onClick);
          });
        }
        menu.showAtMouseEvent(ev);
      },
    });

    // Re-apply terminal theme when Obsidian theme changes
    this.registerEvent(
      this.app.workspace.on("css-change", () => {
        for (const s of this.sessions) s.updateTheme();
      })
    );

    // Smart restore picker: if saveData has snapshots, let user choose which
    // to restore. Otherwise (first run / cleared data) create a default shell.
    await this.handleRestoreFlow();
    // External tab: one check at start (Multiplayer off or no service = no entry, panel as before).
    void this.refreshExternal();

    // Sidebar timers — render only when dirty, poll every 5s
    this.sidebarTimerInterval = setInterval(() => {
      if (this.sidebarDirty) {
        this.renderSidebarCards();
        this.sidebarDirty = false;
      }
      // Update elapsed time text for working cards (lightweight, no DOM rebuild)
      this.updateWorkingTimers();
    }, 1000);
    this.sidebarPollInterval = setInterval(() => {
      // Registry-backed sessions get authoritative CLI status; the rest
      // (Codex, old CLI, manual shells) fall through to buffer heuristics.
      const heuristic = this.applyRegistryStatus();
      this.tracker?.pollWithSessions(heuristic);
    }, 5000);

    // Crash-safe persistence: snapshot all sessions every 30s, not only on
    // graceful close. A force-quit/crash now loses at most 30s of metadata.
    this.snapshotInterval = setInterval(() => {
      const plugin = (this as any).plugin as TerminalPlugin | undefined;
      if (!plugin?.persistSnapshots || this.sessions.length === 0) return;
      plugin
        .persistSnapshots(this.sessions, this.tracker, this.currentRestoreLayout())
        .catch((e: unknown) => console.warn("[mc] periodic snapshot failed:", e));
    }, 30000);

    // Bind Claude Code session UUIDs to terminals (enables auto-resume).
    this.claudeBindInterval = setInterval(() => this.bindClaudeSessions(), 15000);

    // Workflows panel — journal.jsonl scan every 10s. Pure fs reads; the
    // callback bails while the view is hidden.
    this.workflowRefreshInterval = setInterval(() => this.refreshWorkflows(), 10000);
    this.refreshWorkflows();
  }

  buildSidebar() {
    // Przebudowa w trakcie edycji nazwy taba: zatwierdź (jak wyjście z pola), żeby nie zawiesić isRenaming.
    if (this.tabRenameId) {
      (this.tabsRowEl?.querySelector(".mc-sidebar-tab-rename") as HTMLInputElement | null)?.blur();
      if (this.tabRenameId) { this.tabRenameId = null; this.isRenaming = false; }
    }
    this.sidebarEl.empty();
    this.tabsRowEl = null; // tryb zwinięty nie ma rzędu tabów (karty wszystkich tabów, klik przełącza tab)
    this.sidebarEl.classList.toggle("is-compact", this.sidebarCompact);

    // --- Toolbar: collapse (left) | info (center) | fullscreen (right) ---
    const toolbar = this.sidebarEl.createDiv({ cls: "mc-sidebar-toolbar" });
    const collapseBtn = toolbar.createDiv({ cls: "mc-sidebar-toolbar-btn" });
    setIcon(collapseBtn, this.sidebarCompact ? "chevron-left" : "chevron-right");
    collapseBtn.title = this.sidebarCompact ? "Expand sidebar" : "Collapse sidebar";
    collapseBtn.addEventListener("click", () => {
      this.sidebarCompact = !this.sidebarCompact;
      this.buildSidebar();
      requestAnimationFrame(() => {
        for (const s of this.computeVisible(this.displayMode.layout)) s.fit();
      });
    });

    if (!this.sidebarCompact) {
      const infoBtn = toolbar.createDiv({ cls: "mc-sidebar-toolbar-btn" });
      setIcon(infoBtn, "info");
      infoBtn.title = "About this plugin";
      infoBtn.addEventListener("click", () => new OnboardingModal(this.app, this).open());

      const flickerBtn = toolbar.createDiv({ cls: "mc-sidebar-toolbar-btn mc-sidebar-flicker-btn" });
      flickerBtn.classList.toggle("is-active", this.antiFlicker);
      setIcon(flickerBtn, this.antiFlicker ? "monitor-check" : "monitor");
      flickerBtn.title = this.antiFlicker
        ? "Anti-flicker ON — CLAUDE_CODE_NO_FLICKER=1 (click to disable)"
        : "Anti-flicker OFF — click to enable fullscreen rendering (fixes scroll jumps)";
      flickerBtn.addEventListener("click", () => this.toggleAntiFlicker());

      const fsBtn = toolbar.createDiv({ cls: "mc-sidebar-toolbar-btn mc-sidebar-fs-btn" });
      this.updateFsIcon();
      fsBtn.addEventListener("click", () => {
        this.fullscreenManager?.toggle();
        this.updateFsIcon();
      });
    }

    if (this.sidebarCompact) {
      this.buildCompactSidebar();
      return;
    }

    // --- EXPANDED MODE ---

    // --- Layout controls (5 main layouts, one row) ---
    const layoutSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section" });
    const layoutGroup = layoutSection.createDiv({ cls: "mc-sidebar-layout-group" });
    const layouts: { key: string; label: string; svg: string }[] = [
      { key: "single", label: "Single", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/></svg>' },
      { key: "split-h", label: "Side by side", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="6" y1="1" x2="6" y2="11"/></svg>' },
      { key: "split-v", label: "Stacked", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="1" y1="6" x2="11" y2="6"/></svg>' },
      { key: "grid", label: "Grid 2×2", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="6" y1="1" x2="6" y2="11"/><line x1="1" y1="6" x2="11" y2="6"/></svg>' },
      { key: "grid-12", label: "Grid 3×4", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="4" y1="1" x2="4" y2="11"/><line x1="8" y1="1" x2="8" y2="11"/><line x1="1" y1="3.5" x2="11" y2="3.5"/><line x1="1" y1="6" x2="11" y2="6"/><line x1="1" y1="8.5" x2="11" y2="8.5"/></svg>' },
    ];
    for (const l of layouts) {
      const btn = layoutGroup.createEl("button", { cls: "mc-sidebar-layout-btn" });
      btn.innerHTML = l.svg;
      btn.title = l.label;
      if (l.key === this.displayMode.layout) btn.addClass("is-active");
      btn.addEventListener("click", () => {
        if (l.key === "grid-12" && !this.fullscreenManager?.isOpen) {
          this.fullscreenManager?.enter(l.key as any);
          this.updateFsIcon();
        } else {
          this.setLayout(l.key as any);
        }
        layoutGroup.querySelectorAll(".mc-sidebar-layout-btn").forEach((b, i) => {
          b.classList.toggle("is-active", layouts[i].key === l.key);
        });
      });
    }

    // --- Skills section (decyzja 7): 3 najczęściej używane w JEDNEJ linii, reszta pod „show N hidden” ---
    const dashSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section" });
    dashSection.createDiv({ cls: "mc-sidebar-section-header", text: "Skills" });

    const allSkills = this.getVisibleSkills();
    // Obecna kolejność (jak przed rundą): główne, potem pozostałe. Licznik uruchomień ją nadpisuje.
    const ordered = [...allSkills.filter((s: any) => s.primary), ...allSkills.filter((s: any) => !s.primary)];
    const { top, rest } = rankSkills(ordered, this.skillUsage);
    const topRow = dashSection.createDiv({ cls: "mc-sidebar-skill-top" });
    for (const skill of top) {
      // Trzy w jednej linii 220 px: bez ikony, pierwsze słowo nazwy; pełna nazwa w podpowiedzi.
      const btn = topRow.createDiv({ cls: "mc-sidebar-skill-btn is-secondary is-top" });
      btn.title = skill.description ? `${skill.label} — ${skill.description}` : skill.label;
      btn.createSpan({ cls: "mc-sidebar-skill-label", text: shortSkillLabel(skill.label) });
      btn.addEventListener("click", () => this.launchSkill(skill));
      btn.addEventListener("contextmenu", (e: MouseEvent) => this.showSkillMenu(e, skill));
    }

    // Reszta: pozostałe skille, „+”, Library i skille ukryte ręcznie (z „restore”) pod jednym przełącznikiem.
    const hiddenIds: string[] = (this as any).hiddenSkills ?? [];
    const hiddenCount = rest.length + hiddenIds.length;
    const hiddenToggle = dashSection.createDiv({ cls: "mc-sidebar-hidden-toggle mc-sidebar-skill-toggle" });
    const toggleText = () => hiddenCount > 0
      ? `${this.skillsExpanded ? "hide" : "show"} ${hiddenCount} hidden`
      : (this.skillsExpanded ? "less" : "more");
    const toggleLabel = hiddenToggle.createSpan({ text: toggleText() });
    const moreEl = dashSection.createDiv({ cls: "mc-sidebar-skill-more" });
    moreEl.style.display = this.skillsExpanded ? "" : "none";
    hiddenToggle.addEventListener("click", () => {
      this.skillsExpanded = !this.skillsExpanded;
      moreEl.style.display = this.skillsExpanded ? "" : "none";
      toggleLabel.textContent = toggleText();
    });

    const secondaryGrid = moreEl.createDiv({ cls: "mc-sidebar-skill-grid" });
    for (const skill of rest) {
      const btn = secondaryGrid.createDiv({ cls: "mc-sidebar-skill-btn is-secondary" });
      if (skill.description) btn.title = skill.description;
      const btnIcon = btn.createDiv({ cls: "mc-sidebar-skill-icon" });
      setIcon(btnIcon, this.getSkillIcon(skill.id));
      btn.createSpan({ cls: "mc-sidebar-skill-label", text: skill.label });
      btn.addEventListener("click", () => this.launchSkill(skill));
      btn.addEventListener("contextmenu", (e: MouseEvent) => this.showSkillMenu(e, skill));
    }
    const addBtn = secondaryGrid.createDiv({ cls: "mc-sidebar-skill-btn is-secondary mc-sidebar-add-skill" });
    addBtn.createSpan({ text: "+" });
    addBtn.addEventListener("click", () => {
      this.showAddSkillInput(secondaryGrid, addBtn);
    });
    const libraryBtn = secondaryGrid.createDiv({ cls: "mc-sidebar-skill-btn is-secondary mc-sidebar-library-btn" });
    const libIcon = libraryBtn.createDiv({ cls: "mc-sidebar-skill-icon" });
    setIcon(libIcon, "package");
    libraryBtn.createSpan({ cls: "mc-sidebar-skill-label", text: "Library" });
    libraryBtn.addEventListener("click", () => {
      new SkillMarketplaceModal(this.app, this).open();
    });
    if (hiddenIds.length > 0) {
      const hiddenList = moreEl.createDiv({ cls: "mc-sidebar-hidden-list" });
      for (const id of hiddenIds) {
        const def = SKILLS.find((s) => s.id === id);
        const cust = this.customSkills.find((s) => s.id === id);
        const label = def?.label ?? cust?.label ?? id;
        const row = hiddenList.createDiv({ cls: "mc-sidebar-hidden-row" });
        row.createSpan({ text: label, cls: "mc-sidebar-hidden-name" });
        const restoreLink = row.createSpan({ text: "restore", cls: "mc-sidebar-hidden-restore" });
        restoreLink.addEventListener("click", (e: MouseEvent) => {
          e.stopPropagation();
          (this as any).hiddenSkills = (this as any).hiddenSkills.filter((h: string) => h !== id);
          this.saveCustomSkills();
          this.buildSidebar();
        });
      }
    }
    // --- TRANSCRIPTS (decyzje 9–14): mini-sekcja pod SKILLS, domyślnie zwinięta ---
    this.getTranscripts().mount(this.sidebarEl);

    // --- BOTTOM SECTION: pinned to bottom via spacer ---
    const spacer = this.sidebarEl.createDiv({ cls: "mc-sidebar-spacer" });

    // Workflows — recently-active multi-agent runs for this vault.
    // Hidden entirely while empty (registry-era CLI feature; Codex users never see it).
    const wfSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section mc-wf-section" });
    wfSection.createDiv({ cls: "mc-sidebar-section-header", text: "Workflows" });
    this.workflowListEl = wfSection.createDiv({ cls: "mc-sidebar-cards" });
    this.workflowSectionEl = wfSection;

    // Standby (top of bottom group)
    const standbySection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section" });
    standbySection.createDiv({ cls: "mc-sidebar-section-header", text: "Standby" });
    this.standbyEl = standbySection.createDiv({ cls: "mc-sidebar-cards" });

    // Waiting — Claude blocked on user input (registry-driven status)
    const waitSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section mc-waiting-section" });
    waitSection.createDiv({ cls: "mc-sidebar-section-header", text: "Waiting" });
    this.waitingEl = waitSection.createDiv({ cls: "mc-sidebar-cards" });
    this.waitingSectionEl = waitSection;

    // To Review
    const revSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section" });
    revSection.createDiv({ cls: "mc-sidebar-section-header", text: "To Review" });
    this.reviewEl = revSection.createDiv({ cls: "mc-sidebar-cards" });

    // Working
    const workSection = this.sidebarEl.createDiv({ cls: "mc-sidebar-section" });
    workSection.createDiv({ cls: "mc-sidebar-section-header", text: "Working" });
    this.workingEl = workSection.createDiv({ cls: "mc-sidebar-cards" });

    // --- Taby (taby na dole): cienki rząd nazw tuż nad „+ New / Auto”,
    //     blisko przeciąganych kart; widoczny od 2 tabów (i w trakcie przeciągania, ze strefą „+ New tab”) ---
    this.tabsRowEl = this.sidebarEl.createDiv({ cls: "mc-sidebar-tabs" });
    this.renderTabsRow();

    // + New + Auto-mode (bottom row)
    const bottomRow = this.sidebarEl.createDiv({ cls: "mc-sidebar-bottom-row" });
    const newBtn = bottomRow.createDiv({ cls: "mc-sidebar-new-session-btn" });
    const newBtnIcon = newBtn.createDiv({ cls: "mc-sidebar-new-session-icon" });
    setIcon(newBtnIcon, "plus");
    newBtn.createSpan({ text: "New" });
    newBtn.addEventListener("click", () => this.createSession());

    const autoRow = bottomRow.createDiv({ cls: "mc-sidebar-auto-mode" });
    const checkbox = autoRow.createEl("input", { type: "checkbox" }) as HTMLInputElement;
    checkbox.checked = this.autoMode;
    checkbox.addEventListener("change", () => {
      this.autoMode = checkbox.checked;
      this.saveCustomSkills();
    });
    autoRow.createSpan({ text: "Auto", cls: "mc-sidebar-auto-label" });

    // Footer: publisher logo centered
    const footer = this.sidebarEl.createDiv({ cls: "mc-sidebar-footer" });
    footer.createDiv({ cls: "mc-sidebar-footer-divider" });
    const logo = footer.createDiv({ cls: "mc-sidebar-logo" });
    setIcon(logo, "ros-signet");
    logo.title = "modularOS";
    logo.addEventListener("click", () => window.open("https://github.com/klemensgc/modular-os", "_blank"));

    this.renderWorkflows();
    this.renderSidebarCards();
  }

  /** Panel TRANSCRIPTS widoku (leniwie): wstawia do aktywnego terminala, „otwarte” w data.json. */
  private getTranscripts(): TranscriptsPanel {
    if (this.transcripts) return this.transcripts;
    const pluginSrc = () => (this as any).plugin ?? (this.app as any).plugins?.plugins?.["modular-context"];
    this.transcripts = new TranscriptsPanel({
      app: this.app,
      insertIntoTerminal: (paths) => {
        const s = this.activeSession;
        if (!s || !s.pastePaths(paths, quotePath, " ")) return false;
        s.focus();
        return true;
      },
      loadOpened: async () => (await pluginSrc()?.settings.read())?.transcriptsOpened,
      loadSources: async () => (await pluginSrc()?.settings.read())?.transcriptSources,
      saveOpened: async (list) => {
        await pluginSrc()?.settings.patch({ transcriptsOpened: list });
      },
    });
    return this.transcripts;
  }

  private showAddSkillInput(container: HTMLElement, addBtn: HTMLElement) {
    addBtn.style.display = "none";
    const inputWrap = container.createDiv({ cls: "mc-sidebar-skill-input-wrap" });
    const input = inputWrap.createEl("input", { type: "text", placeholder: "/skill-name" }) as HTMLInputElement;
    input.className = "mc-sidebar-skill-input";

    let finished = false;
    const finish = (save: boolean) => {
      if (finished) return;
      finished = true;
      if (save && input.value.trim()) {
        let id = input.value.trim();
        if (id.startsWith("/")) id = id.slice(1);
        if (id && !this.customSkills.find((s) => s.id === id) && !SKILLS.find((s) => s.id === id)) {
          this.customSkills.push({ id, label: id, description: "" });
          this.saveCustomSkills();
        }
      }
      inputWrap.remove();
      addBtn.style.display = "";
      this.buildSidebar();
    };

    input.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.key === "Enter") finish(true);
      if (e.key === "Escape") finish(false);
    });
    input.addEventListener("blur", () => finish(true));
    input.focus();
  }

  async saveCustomSkills() {
    const src = (this as any).plugin ?? (this.app as any).plugins?.plugins?.["modular-context"];
    if (!src) return;
    await (src.settings as SettingsStore).patch({
      customSkills: this.customSkills,
      hiddenSkills: (this as any).hiddenSkills ?? [],
      skillConfig: (this as any).skillConfig ?? {},
      autoMode: this.autoMode ?? false,
      aiProvider: this.aiProvider ?? "claude",
      antiFlicker: this.antiFlicker ?? false,
      layout: this.displayMode.layout,
      skillUsage: this.skillUsage,
    });
  }

  async loadCustomSkills() {
    const src = (this as any).plugin ?? (this.app as any).plugins?.plugins?.["modular-context"];
    if (!src) return;
    const pluginData = await (src.settings as SettingsStore).read();
    this.customSkills = pluginData.customSkills ?? [];
    (this as any).hiddenSkills = pluginData.hiddenSkills ?? [];
    (this as any).skillConfig = pluginData.skillConfig ?? {};
    this.autoMode = pluginData.autoMode ?? false;
    this.aiProvider = pluginData.aiProvider ?? "claude";
    this.antiFlicker = pluginData.antiFlicker ?? false;
    this.displayMode.layout = pluginData.layout ?? "single";
    this.inlineLayout = this.displayMode.layout; // legacy mirror
    (this as any).maxSessions = pluginData.maxSessions ?? 12;
    this.skillUsage = normalizeSkillUsage(pluginData.skillUsage);
    const tabs = normalizeTabs(pluginData.terminalTabs);
    this.tabs = tabs.tabs;
    this.currentTab = tabs.current;
    for (const t of tabs.tabs) this.tabMemory.set(t.id, t.name);
  }

  private getVisibleSkills(): any[] {
    const hidden = new Set((this as any).hiddenSkills ?? []);
    const cfg = (this as any).skillConfig ?? {};
    const builtIn = SKILLS.filter((s) => !hidden.has(s.id)).map((s) => ({ ...s, ...(cfg[s.id] ?? {}), builtIn: true }));
    const custom = (this.customSkills ?? []).filter((s) => !hidden.has(s.id)).map((s) => ({ ...s, builtIn: false }));
    return [...builtIn, ...custom];
  }

  private showSkillMenu(e: MouseEvent, skill: any) {
    e.preventDefault();
    const menu = new Menu();
    menu.addItem((item) => item.setTitle("Edit").setIcon("pencil").onClick(() => this.showSkillEditModal(skill)));
    menu.addItem((item) => item
      .setTitle(skill.primary ? "Move to secondary" : "Move to primary")
      .setIcon(skill.primary ? "arrow-down" : "arrow-up")
      .onClick(() => {
        if (skill.builtIn) {
          const cfg = (this as any).skillConfig;
          cfg[skill.id] = { ...(cfg[skill.id] ?? {}), primary: !skill.primary };
        } else {
          const cs = this.customSkills.find((s) => s.id === skill.id);
          if (cs) (cs as any).primary = !(cs as any).primary;
        }
        this.saveCustomSkills();
        this.buildSidebar();
      })
    );
    menu.addItem((item) => item.setTitle("Hide").setIcon("eye-off").onClick(() => {
      (this as any).hiddenSkills = [...((this as any).hiddenSkills ?? []), skill.id];
      this.saveCustomSkills();
      this.buildSidebar();
    }));
    if (!skill.builtIn) {
      menu.addSeparator();
      menu.addItem((item) => item.setTitle("Remove").setIcon("trash-2").onClick(() => {
        this.customSkills = this.customSkills.filter((s) => s.id !== skill.id);
        this.saveCustomSkills();
        this.buildSidebar();
      }));
    }
    if (skill.builtIn && (this as any).skillConfig[skill.id]) {
      menu.addSeparator();
      menu.addItem((item) => item.setTitle("Reset to default").setIcon("rotate-ccw").onClick(() => {
        delete (this as any).skillConfig[skill.id];
        (this as any).hiddenSkills = ((this as any).hiddenSkills ?? []).filter((id: string) => id !== skill.id);
        this.saveCustomSkills();
        this.buildSidebar();
      }));
    }
    menu.showAtMouseEvent(e);
  }

  private showSkillEditModal(skill: any) {
    const editModal = new Modal(this.app);
    editModal.titleEl.setText("Edit Skill");
    const form = editModal.contentEl.createDiv({ cls: "mc-skill-edit-form" });
    form.createEl("label", { text: "Skill ID", cls: "mc-skill-edit-label" });
    form.createEl("div", { text: "/" + skill.id, cls: "mc-skill-edit-id" });
    form.createEl("label", { text: "Label", cls: "mc-skill-edit-label" });
    const labelInput = form.createEl("input", { type: "text" }) as HTMLInputElement;
    labelInput.value = skill.label;
    labelInput.className = "mc-skill-edit-input";
    form.createEl("label", { text: "Description", cls: "mc-skill-edit-label" });
    const descInput = form.createEl("input", { type: "text" }) as HTMLInputElement;
    descInput.value = skill.description || "";
    descInput.className = "mc-skill-edit-input";
    const btnRow = form.createDiv({ cls: "mc-skill-edit-actions" });
    const saveBtn = btnRow.createEl("button", { text: "Save", cls: "mod-cta" });
    saveBtn.addEventListener("click", () => {
      const newLabel = labelInput.value.trim() || skill.id;
      const newDesc = descInput.value.trim();
      if (skill.builtIn) {
        const cfg = (this as any).skillConfig;
        cfg[skill.id] = { ...(cfg[skill.id] ?? {}), label: newLabel, description: newDesc };
      } else {
        const cs = this.customSkills.find((s) => s.id === skill.id);
        if (cs) { cs.label = newLabel; cs.description = newDesc; }
      }
      this.saveCustomSkills();
      this.buildSidebar();
      editModal.close();
    });
    editModal.open();
    labelInput.focus();
  }

  /** Keep the fullscreen toggle button icon in sync with actual state.
   *  Called from buildSidebar, toggle click, enter(), and exit(). */
  /** Build the compact (icon-only) sidebar variant. */
  private buildCompactSidebar() {
    // --- TOP: Layout controls (vertical) + fullscreen ---
    const layoutArea = this.sidebarEl.createDiv({ cls: "mc-compact-layouts" });
    const layouts: { key: string; label: string; svg: string }[] = [
      { key: "single", label: "Single", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/></svg>' },
      { key: "split-h", label: "Side by side", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="6" y1="1" x2="6" y2="11"/></svg>' },
      { key: "split-v", label: "Stacked", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="1" y1="6" x2="11" y2="6"/></svg>' },
      { key: "grid", label: "Grid 2×2", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="6" y1="1" x2="6" y2="11"/><line x1="1" y1="6" x2="11" y2="6"/></svg>' },
      { key: "grid-12", label: "Grid 3×4", svg: '<svg width="14" height="14" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.2"><rect x="1" y="1" width="10" height="10" rx="1"/><line x1="4" y1="1" x2="4" y2="11"/><line x1="8" y1="1" x2="8" y2="11"/><line x1="1" y1="3.5" x2="11" y2="3.5"/><line x1="1" y1="6" x2="11" y2="6"/><line x1="1" y1="8.5" x2="11" y2="8.5"/></svg>' },
    ];
    for (const l of layouts) {
      const btn = layoutArea.createEl("button", { cls: "mc-compact-layout-btn" });
      btn.innerHTML = l.svg;
      btn.title = l.label;
      if (l.key === this.displayMode.layout) btn.addClass("is-active");
      btn.addEventListener("click", () => {
        if (l.key === "grid-12" && !this.fullscreenManager?.isOpen) {
          this.fullscreenManager?.enter(l.key as any);
          this.updateFsIcon();
        } else {
          this.setLayout(l.key as any);
        }
        layoutArea.querySelectorAll(".mc-compact-layout-btn").forEach((b, i) => {
          b.classList.toggle("is-active", layouts[i].key === l.key);
        });
      });
    }
    const fsBtn = layoutArea.createEl("button", { cls: "mc-compact-layout-btn mc-sidebar-fs-btn" });
    this.updateFsIcon();
    fsBtn.addEventListener("click", () => {
      this.fullscreenManager?.toggle();
      this.updateFsIcon();
    });

    // Divider
    this.sidebarEl.createDiv({ cls: "mc-compact-divider" });

    // --- Skills: the same top 3 as the expanded panel (decyzja 7), as icon buttons ---
    const skillsArea = this.sidebarEl.createDiv({ cls: "mc-compact-skills" });
    const allSkills = this.getVisibleSkills();
    const ordered = [...allSkills.filter((s: any) => s.primary), ...allSkills.filter((s: any) => !s.primary)];
    const primarySkills = rankSkills(ordered, this.skillUsage).top;
    for (const skill of primarySkills) {
      const btn = skillsArea.createDiv({ cls: "mc-compact-icon-btn" });
      setIcon(btn, this.getSkillIcon(skill.id));
      btn.title = skill.label;
      btn.addEventListener("click", () => this.launchSkill(skill));
      btn.addEventListener("contextmenu", (e: MouseEvent) => this.showSkillMenu(e, skill));
    }
    const infoBtn = skillsArea.createDiv({ cls: "mc-compact-icon-btn" });
    setIcon(infoBtn, "info");
    infoBtn.title = "About this plugin";
    infoBtn.addEventListener("click", () => new OnboardingModal(this.app, this).open());

    // --- SPACER: pushes sessions + new to bottom ---
    this.sidebarEl.createDiv({ cls: "mc-sidebar-spacer" });

    // --- Sessions: glyph icons (bottom-anchored) ---
    const sessionsArea = this.sidebarEl.createDiv({ cls: "mc-compact-sessions" });
    this.standbyEl = sessionsArea;
    this.workingEl = sessionsArea;
    this.reviewEl = sessionsArea;
    this.waitingEl = sessionsArea;
    this.waitingSectionEl = null;
    this.workflowSectionEl = null;
    this.workflowListEl = null;

    // "+" new session button (very bottom)
    const newBtn = this.sidebarEl.createDiv({ cls: "mc-compact-icon-btn mc-compact-new" });
    setIcon(newBtn, "plus");
    newBtn.title = "New session";
    newBtn.addEventListener("click", () => this.createSession());

    this.renderSidebarCards();
  }

  updateFsIcon() {
    const btn = this.sidebarEl?.querySelector(".mc-sidebar-fs-btn") as HTMLElement | null;
    if (!btn) return;
    const isFs = this.fullscreenManager?.isOpen ?? false;
    btn.empty();
    setIcon(btn, isFs ? "minimize-2" : "maximize-2");
    btn.title = isFs ? "Exit fullscreen" : "Fullscreen";
  }

  renderSidebarCards() {
    this.sidebarDirty = true;
    // Przeciąganie karty (taby): przerysowanie podmieniłoby przeciągany element i urwało drag.
    if (this.isRenaming || this.isDragging) return;
    if (!this.standbyEl || !this.workingEl || !this.reviewEl || !this.waitingEl) return;
    const savedScroll = this.sidebarEl?.scrollTop ?? 0;
    this.renderTabsRow();

    // --- Compact mode: unified glyph list ---
    if (this.sidebarCompact) {
      this.standbyEl.empty();
      // Insert glyph icons BEFORE the "+" button
      const newBtnEl = this.standbyEl.querySelector(".mc-compact-new");
      for (const session of this.sessions) {
        const tracked = this.tracker?.tracked.find((t) => t.sessionId === session.id);
        const isWorking = tracked && tracked.status === "working";
        const isWaiting = tracked && tracked.status === "waiting";

        const btn = document.createElement("div");
        btn.className = "mc-compact-icon-btn mc-compact-session";
        if (session === this.activeSession) btn.classList.add("is-active");
        if (isWorking) btn.classList.add("is-working");
        if (isWaiting) btn.classList.add("is-waiting");
        btn.title = session.name;
        btn.dataset.sessionId = String(session.id);

        // Render glyph
        if (session.glyph.startsWith("skill:")) {
          setIcon(btn, this.getSkillIcon(session.glyph.slice(6)));
        } else {
          const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
          btn.innerHTML = g?.svg ?? SESSION_GLYPHS[0].svg;
        }

        btn.addEventListener("click", () => this.switchTo(session));
        btn.addEventListener("contextmenu", (e) => {
          e.preventDefault();
          const menu = new Menu();
          menu.addItem((item) => item.setTitle("Close").setIcon("x").onClick(() => this.closeSession(session)));
          menu.showAtMouseEvent(e);
        });

        if (newBtnEl) this.standbyEl.insertBefore(btn, newBtnEl);
        else this.standbyEl.appendChild(btn);
      }
      this.renderCompactRemoteIcons(newBtnEl);
      if (this.sidebarEl) this.sidebarEl.scrollTop = savedScroll;
      return;
    }

    // --- EXPANDED MODE ---
    if (this.externalActive) {
      this.renderExternalCards();
      if (this.sidebarEl) this.sidebarEl.scrollTop = savedScroll;
      return;
    }

    // --- Standby: sessions without active tracking (regular terminals + dismissed) ---
    this.standbyEl.empty();
    const reviewNow = Date.now();
    for (const session of this.sessions) {
      const tracked = this.tracker?.tracked.find((t) => t.sessionId === session.id);
      // Only show untracked or dismissed sessions in Standby — and (tidy model 16.11) a TO REVIEW card unseen for 2 h
      if (tracked && tracked.status !== "dismissed" && !this.tracker?.isReviewExpired(tracked, reviewNow)) continue;
      if (!this.inCurrentTab(session)) continue;

      const card = this.standbyEl.createDiv({ cls: "mc-sidebar-card" });
      if (session === this.activeSession) card.addClass("is-active");
      const cardHeader = card.createDiv({ cls: "mc-sidebar-card-header" });
      // Glyph icon before name
      const glyphEl = cardHeader.createDiv({ cls: "mc-sidebar-card-glyph" });
      if (session.glyph.startsWith("skill:")) {
        setIcon(glyphEl, this.getSkillIcon(session.glyph.slice(6)));
      } else {
        const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
        glyphEl.innerHTML = g?.svg ?? SESSION_GLYPHS[0].svg;
      }
      cardHeader.createSpan({ cls: "mc-sidebar-card-name", text: session.name });
      if (this.sessions.length > 1) {
        const closeBtn = cardHeader.createDiv({ cls: "mc-sidebar-card-close" });
        setIcon(closeBtn, "x");
        closeBtn.title = "Close";
        closeBtn.addEventListener("click", (e) => {
          e.stopPropagation();
          this.closeSession(session);
        });
      }

      card.addEventListener("click", () => this.switchTo(session));
      card.dataset.sessionId = String(session.id);
      this.makeCardDraggable(card, session);
      card.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        this.isRenaming = true; // block re-renders while menu is open
        const menu = new Menu();
        menu.addItem((item) =>
          item.setTitle("Rename").setIcon("pencil").onClick(() => {
            // Find fresh card from DOM (the 1s interval may have replaced it)
            const freshCard = this.standbyEl?.querySelector(`[data-session-id="${session.id}"]`) as HTMLElement;
            if (freshCard) {
              this.startSidebarRename(freshCard, session);
            } else {
              this.isRenaming = false;
            }
          })
        );
        this.addMoveToTabItem(menu, session);
        menu.addItem((item) =>
          item.setTitle("Close").setIcon("x").onClick(() => {
            this.isRenaming = false;
            this.closeSession(session);
          })
        );
        (menu as any).onHide?.(() => {
          // If menu was closed without picking an item, unblock re-renders
          setTimeout(() => {
            if (this.isRenaming && !this.standbyEl?.querySelector(".mc-sidebar-rename-input")) {
              this.isRenaming = false;
            }
          }, 100);
        });
        menu.showAtMouseEvent(e);
      });
    }

    // --- Working: tracked sessions with status "working" ---
    this.workingEl.empty();
    const working = this.tracker?.getWorking() ?? [];
    for (const t of working) {
      const session = this.sessions.find((s) => s.id === t.sessionId);
      if (!session) continue;
      if (!this.inCurrentTab(session)) continue;

      const card = this.workingEl.createDiv({ cls: "mc-sidebar-card" });
      if (session === this.activeSession) card.addClass("is-active");
      const cardHeader = card.createDiv({ cls: "mc-sidebar-card-header" });
      // Glyph icon before name
      const wGlyphEl = cardHeader.createDiv({ cls: "mc-sidebar-card-glyph is-working" });
      if (session.glyph.startsWith("skill:")) {
        setIcon(wGlyphEl, this.getSkillIcon(session.glyph.slice(6)));
      } else {
        const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
        wGlyphEl.innerHTML = g?.svg ?? SESSION_GLYPHS[0].svg;
      }
      cardHeader.createSpan({ cls: "mc-sidebar-card-name", text: session.name });
      const elapsed = this.formatElapsed(Date.now() - t.startedAt);
      cardHeader.createSpan({ cls: "mc-sidebar-card-time", text: elapsed });
      if (this.sessions.length > 1) {
        const closeBtn = cardHeader.createDiv({ cls: "mc-sidebar-card-close" });
        setIcon(closeBtn, "x");
        closeBtn.title = "Close";
        closeBtn.addEventListener("click", (e) => {
          e.stopPropagation();
          this.closeSession(session);
        });
      }
      card.addEventListener("click", () => this.switchTo(session));
      card.dataset.sessionId = String(session.id);
      this.makeCardDraggable(card, session);
      card.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        this.isRenaming = true;
        const menu = new Menu();
        menu.addItem((item) =>
          item.setTitle("Rename").setIcon("pencil").onClick(() => {
            const freshCard = this.workingEl?.querySelector(`[data-session-id="${session.id}"]`) as HTMLElement;
            if (freshCard) {
              this.startSidebarRename(freshCard, session);
            } else {
              this.isRenaming = false;
            }
          })
        );
        this.addMoveToTabItem(menu, session);
        menu.addItem((item) =>
          item.setTitle("Close").setIcon("x").onClick(() => {
            this.isRenaming = false;
            this.closeSession(session);
          })
        );
        (menu as any).onHide?.(() => {
          setTimeout(() => {
            if (this.isRenaming && !this.workingEl?.querySelector(".mc-sidebar-rename-input")) {
              this.isRenaming = false;
            }
          }, 100);
        });
        menu.showAtMouseEvent(e);
      });
    }

    // --- Waiting: tracked sessions blocked on user input (status "waiting") ---
    this.waitingEl.empty();
    const waiting = this.tracker?.getWaiting() ?? [];
    for (const t of waiting) {
      const session = this.sessions.find((s) => s.id === t.sessionId);
      if (!session) continue;
      if (!this.inCurrentTab(session)) continue;

      const card = this.waitingEl.createDiv({ cls: "mc-sidebar-card mc-waiting-card" });
      if (session === this.activeSession) card.addClass("is-active");
      const cardHeader = card.createDiv({ cls: "mc-sidebar-card-header" });
      // Glyph icon before name (amber — session needs the user's input)
      const wtGlyphEl = cardHeader.createDiv({ cls: "mc-sidebar-card-glyph is-waiting" });
      if (session.glyph.startsWith("skill:")) {
        setIcon(wtGlyphEl, this.getSkillIcon(session.glyph.slice(6)));
      } else {
        const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
        wtGlyphEl.innerHTML = g?.svg ?? SESSION_GLYPHS[0].svg;
      }
      cardHeader.createSpan({ cls: "mc-sidebar-card-name", text: session.name });
      if (this.sessions.length > 1) {
        const closeBtn = cardHeader.createDiv({ cls: "mc-sidebar-card-close" });
        setIcon(closeBtn, "x");
        closeBtn.title = "Close";
        closeBtn.addEventListener("click", (e) => {
          e.stopPropagation();
          this.closeSession(session);
        });
      }

      // Click = focus the session so the user can answer (same as working cards)
      card.addEventListener("click", () => this.switchTo(session));
      card.dataset.sessionId = String(session.id);
      this.makeCardDraggable(card, session);
      card.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        this.isRenaming = true;
        const menu = new Menu();
        menu.addItem((item) =>
          item.setTitle("Rename").setIcon("pencil").onClick(() => {
            const freshCard = this.waitingEl?.querySelector(`[data-session-id="${session.id}"]`) as HTMLElement;
            if (freshCard) {
              this.startSidebarRename(freshCard, session);
            } else {
              this.isRenaming = false;
            }
          })
        );
        this.addMoveToTabItem(menu, session);
        menu.addItem((item) =>
          item.setTitle("Close").setIcon("x").onClick(() => {
            this.isRenaming = false;
            this.closeSession(session);
          })
        );
        (menu as any).onHide?.(() => {
          setTimeout(() => {
            if (this.isRenaming && !this.waitingEl?.querySelector(".mc-sidebar-rename-input")) {
              this.isRenaming = false;
            }
          }, 100);
        });
        menu.showAtMouseEvent(e);
      });
    }
    // Hide the whole section when nothing is waiting (registry-only feature —
    // stays invisible for Codex / old-CLI users)
    this.waitingSectionEl?.toggleClass("mc-waiting-empty", this.waitingEl.childElementCount === 0);

    // --- To Review: tracked sessions with status "to-review" ---
    this.reviewEl.empty();
    const toReview = (this.tracker?.getToReview() ?? []).filter((t) => !this.tracker?.isReviewExpired(t, reviewNow));
    for (const t of toReview) {
      const session = this.sessions.find((s) => s.id === t.sessionId);
      if (session && !this.inCurrentTab(session)) continue;
      const card = this.reviewEl.createDiv({ cls: "mc-sidebar-card is-review" });
      if (session && session === this.activeSession) card.addClass("is-active");
      const cardHeader = card.createDiv({ cls: "mc-sidebar-card-header" });
      // Glyph icon before name (same style as working)
      if (session) {
        const rGlyphEl = cardHeader.createDiv({ cls: "mc-sidebar-card-glyph is-review" });
        if (session.glyph.startsWith("skill:")) {
          setIcon(rGlyphEl, this.getSkillIcon(session.glyph.slice(6)));
        } else {
          const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
          rGlyphEl.innerHTML = g?.svg ?? SESSION_GLYPHS[0].svg;
        }
      }
      cardHeader.createSpan({
        cls: "mc-sidebar-card-name",
        text: session?.name ?? t.skillName,
      });
      if (this.sessions.length > 1 && session) {
        const closeBtn = cardHeader.createDiv({ cls: "mc-sidebar-card-close" });
        setIcon(closeBtn, "x");
        closeBtn.title = "Close";
        closeBtn.addEventListener("click", (e) => {
          e.stopPropagation();
          this.closeSession(session);
        });
      }
      // Click = mark as reviewed (dismiss) + switch to session
      card.addEventListener("click", () => {
        this.tracker?.dismiss(t.sessionId);
        if (session) this.switchTo(session);
      });
      if (session) {
        card.dataset.sessionId = String(session.id);
        this.makeCardDraggable(card, session);
      }
    }
    if (this.sidebarEl) this.sidebarEl.scrollTop = savedScroll;
  }

  getSkillIcon(skillId: string): string {
    const icons: Record<string, string> = {
      "start-here": "rocket",
      "process-transcripts": "file-text",
      "pulse": "activity",
      "brief": "file-output",
      "log": "book-open",
      "ideas": "lightbulb",
      "reweave": "link",
      "vault-audit": "shield-check",
      "graph": "git-fork",
      "graduate": "graduation-cap",
    };
    return icons[skillId] || "terminal";
  }

  private formatElapsed(ms: number): string {
    const s = Math.floor(ms / 1000);
    if (s < 60) return `${s}s`;
    const m = Math.floor(s / 60);
    const rs = s % 60;
    if (m < 60) return `${m}m ${rs}s`;
    const h = Math.floor(m / 60);
    return `${h}h ${m % 60}m`;
  }

  /** Unified layout setter — works in both inline and fullscreen modes.
   *  Updates displayMode.layout and triggers a full render. */
  setLayout(layout: FullscreenLayout) {
    if (this.displayMode.layout === layout) return;
    this.displayMode.layout = layout;
    // Keep legacy field in sync until Iter 10 cleanup
    this.inlineLayout = layout;
    this.renderLayout();
    this.renderSidebarCards();
    this.saveState();
  }

  /** Lightweight timer update — only touches time text elements, no DOM rebuild */
  private updateWorkingTimers() {
    const working = this.tracker?.getWorking() ?? [];
    const timeEls = this.workingEl?.querySelectorAll(".mc-sidebar-card-time");
    if (!timeEls) return;
    timeEls.forEach((el, i) => {
      if (i < working.length) {
        el.textContent = this.formatElapsed(Date.now() - working[i].startedAt);
      }
    });
  }

  async launchSkill(skill: SkillDef) {
    if (skill.id === "start-here") {
      new OnboardingModal(this.app, this).open();
      return;
    }

    // Auto-provision: install skill from registry if missing
    const plugin = (this as any).plugin as TerminalPlugin | undefined;
    if (plugin?.skillRegistry) {
      const status = await plugin.skillRegistry.getSkillStatus(skill.id);
      if (status === "not-installed") {
        new Notice(`Installing skill: ${skill.label}...`);
        const ok = await plugin.skillRegistry.installSkill(skill.id);
        if (ok) {
          new Notice(`Installed: ${skill.label}`);
        }
      }
    }

    const session = this.createSession(skill.label);
    if (!session) return;
    // Licznik uruchomień (decyzja 7). Kolejność górnych 3 zmienia się przy następnym przebudowaniu
    // panelu, nie pod kursorem.
    this.skillUsage = bumpSkillUsage(this.skillUsage, skill.id);
    void this.saveCustomSkills();
    // Tag session with skill id so snapshot capture can attribute it even
    // after tracker state resets (e.g., after to-review dismissed).
    session.skillName = skill.id;
    // Override glyph with skill icon
    this.assignGlyph(session, skill.id);
    this.tracker?.track(session, skill.id);
    // Skills always launch fresh (no session resume) — pre-assign the Claude uuid
    const agentCmd = this.applyFreshClaudeIdentity(session, this.buildAgentCmd());
    setTimeout(() => {
      session.process.stdin?.write(agentCmd + "\r");
    }, 300);
    // Listen to raw stdout for ❯ prompt — much more reliable than polling terminal buffer
    (session as any)._skillCleanup = sendWhenReady(session.process, `/${skill.id}\r`);
  }

  private startSidebarRename(card: HTMLElement, session: TerminalSession) {
    const nameEl = card.querySelector(".mc-sidebar-card-name") as HTMLElement;
    if (!nameEl) return;
    this.isRenaming = true;

    const input = document.createElement("input");
    input.type = "text";
    input.value = session.name;
    input.className = "mc-sidebar-rename-input";
    input.style.width = `${session.name.length + 2}ch`;
    nameEl.replaceWith(input);

    input.addEventListener("input", () => {
      input.style.width = `${input.value.length + 2}ch`;
    });

    const finish = (save: boolean) => {
      if (!this.isRenaming) return;
      this.isRenaming = false;
      if (save) {
        const name = input.value.trim();
        if (name) {
          session.name = name;
          (session as any)._autoNameLocked = true;
          if ((session as any)._autoNameInterval) {
            clearInterval((session as any)._autoNameInterval);
            (session as any)._autoNameInterval = null;
          }
        }
        if ((session as any)._toolbarNameEl) (session as any)._toolbarNameEl.textContent = name;
      }
      this.renderSidebarCards();
      this.saveState();
    };

    input.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.key === "Enter") finish(true);
      if (e.key === "Escape") finish(false);
    });
    input.addEventListener("blur", () => finish(true));
    input.focus();
    input.select();
  }

  private setupAutoName(session: TerminalSession) {
    if ((session as any)._autoNameLocked) return;
    let done = false;
    const check = () => {
      if (done) return;
      if ((session as any)._autoNameLocked) {
        done = true; clearInterval(interval); return;
      }
      const buf = session.terminal.buffer.active;
      for (let i = buf.length - 1; i >= Math.max(0, buf.length - 40); i--) {
        const line = buf.getLine(i)?.translateToString(true)?.trim();
        if (!line) continue;
        if (/^❯\s+.+/.test(line)) {
          const input = line.replace(/^❯\s+/, "").trim();
          if (!isGoodAutoName(input)) continue;
          done = true;
          clearInterval(interval);
          const newName = input.startsWith("/") ? input.slice(1) : (input.length > 35 ? input.slice(0, 35) + "…" : input);
          session.name = newName;
          if ((session as any)._toolbarNameEl) (session as any)._toolbarNameEl.textContent = newName;
          this.renderSidebarCards();
          this.saveState();
          return;
        }
      }
    };
    const interval = setInterval(check, 2000);
    (session as any)._autoNameInterval = interval;
    setTimeout(() => { if (!done) { clearInterval(interval); done = true; } }, 60000);
  }

  private addSessionToolbar(session: TerminalSession) {
    const bar = document.createElement("div");
    bar.className = "mc-session-toolbar";
    const nameEl = document.createElement("span");
    nameEl.className = "mc-session-toolbar-name";
    nameEl.textContent = session.name;
    nameEl.addEventListener("click", (e) => {
      e.stopPropagation();
      const input = document.createElement("input");
      input.type = "text";
      input.value = session.name;
      input.className = "mc-session-toolbar-rename";
      nameEl.replaceWith(input);
      input.focus();
      input.select();
      const finish = (save: boolean) => {
        if (save) {
          const val = input.value.trim();
          if (val) {
            session.name = val;
            nameEl.textContent = val;
            (session as any)._autoNameLocked = true;
            if ((session as any)._autoNameInterval) {
              clearInterval((session as any)._autoNameInterval);
              (session as any)._autoNameInterval = null;
            }
          }
        }
        input.replaceWith(nameEl);
        this.renderSidebarCards();
        this.saveState();
        setTimeout(() => session.focus(), 0);
      };
      input.addEventListener("keydown", (ev) => {
        ev.stopPropagation();
        if (ev.key === "Enter") finish(true);
        if (ev.key === "Escape") finish(false);
      });
      input.addEventListener("blur", () => finish(true));
    });
    bar.appendChild(nameEl);
    const closeBtn = document.createElement("button");
    closeBtn.className = "mc-session-toolbar-close";
    closeBtn.innerHTML = "\u00D7";
    closeBtn.title = "Close session";
    closeBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      this.closeSession(session);
    });
    bar.appendChild(closeBtn);
    session.containerEl.insertBefore(bar, session.containerEl.firstChild);
    (session as any)._toolbarNameEl = nameEl;
  }

  /** Build env overrides for new PTY sessions based on current view settings. */
  private getSessionEnv(): Record<string, string> {
    const env: Record<string, string> = {};
    if (this.antiFlicker) env.CLAUDE_CODE_NO_FLICKER = "1";
    return env;
  }

  /** MC_TERMINAL_ID nowego PTY: stabilny uchwyt terminala dla hooków agentów i tablicy. */
  private terminalIdFor(sessionId: number): string {
    return `obsidian:${TERMINAL_INSTANCE}:${this.viewNo}:${sessionId}`;
  }

  /** Toggle anti-flicker mode. New sessions inherit env; running shells receive
   *  an inline export/unset so the next `claude` invocation picks up the change.
   *  (Running Claude TUIs won't re-read env — user must restart `claude` to apply.) */
  private toggleAntiFlicker() {
    this.antiFlicker = !this.antiFlicker;
    const line = this.antiFlicker
      ? `export CLAUDE_CODE_NO_FLICKER=1\r`
      : `unset CLAUDE_CODE_NO_FLICKER\r`;
    for (const s of this.sessions) {
      try {
        s.process?.stdin?.write(line);
      } catch {
        // ignore — closed process
      }
    }
    new Notice(
      this.antiFlicker
        ? "Anti-flicker ON. Restart `claude` in active shells to apply."
        : "Anti-flicker OFF. Restart `claude` in active shells to apply.",
    );
    void this.saveCustomSkills();
    this.buildSidebar();
  }

  /** `opts.cwd` starts the shell in that folder (default: the vault); `opts.launch`
   *  overrides the fresh agent launch (default: only when no name is given). */
  createSession(name?: string, opts: { cwd?: string; launch?: boolean } = {}): TerminalSession | null {
    try {
      const max = (this as any).maxSessions ?? 12;
      if (this.sessions.length >= max) {
        new Notice(`Max ${max} sessions. Close one first.`);
        return null;
      }
      const id = this.nextId++;
      const vaultPath = (this.app.vault.adapter as any).basePath as string;
      // Spawn into parking — renderLayout() will move it into the right pane.
      // No more direct parent = sessionsEl + then immediate reparent by switchTo.
      const session = new TerminalSession(this.parkingEl, id, opts.cwd || vaultPath, this.app, {
        env: this.getSessionEnv(),
        mcTerminalId: this.terminalIdFor(id),
      });
      if (name) {
        session.name = name;
        (session as any)._autoNameLocked = true;
      }
      this.addSessionToolbar(session);
      this.setupAutoName(session);
      // Nowy terminal (także „+ New”, skill i start z tablicy) ląduje w bieżącym tabie.
      session.tabId = this.currentTab;
      this.sessions.push(session);
      // Assign a visual glyph — skill name for skill-launched, geometric shape for "+"
      this.assignGlyph(session);
      // In multi-pane mode, replace the currently focused slot with the new
      // session (same policy as switchTo), so create-in-split feels consistent
      // with sidebar-click-in-split.
      const slots = SLOT_COUNT[this.displayMode.layout] ?? 1;
      if (slots > 1) {
        this.syncPaneSlots();
        const focusedIdx = this.activeSession
          ? this.paneSlots.indexOf(this.activeSession)
          : -1;
        if (focusedIdx >= 0) {
          this.paneSlots[focusedIdx] = session;
        }
      }
      // I6: focus the new session, but DO NOT auto-flip layout. switchTo()
      // is replaced by direct state mutation + renderLayout() to avoid the
      // legacy auto-split side effect (Iter 6 will simplify switchTo itself).
      this.activeSession = session;
      this.externalActive = false; // a new local terminal is shown even when External was open
      if (this.reconcileTabsNow()) void this.persistTabs(false);
      this.renderLayout();
      this.renderSidebarCards();
      this.saveState();

      // Auto-launch AI agent (fresh session, no history resume).
      // Skip if name was provided (= skill launch, handled by launchSkill).
      if (opts.launch ?? !name) {
        // Fresh launch — pre-assign the Claude session uuid (--session-id)
        const cmd = this.applyFreshClaudeIdentity(session, this.buildAgentCmd());
        setTimeout(() => session.process.stdin?.write(cmd + "\r"), 300);
        // Track as working so it appears in Working section immediately
        this.tracker?.track(session, session.name);
      }

      return session;
    } catch (e) {
      console.error("[mc] createSession error:", e);
      return null;
    }
  }

  saveState() {
    this.app.workspace.requestSaveLayout();
  }

  /** Command that starts a new agent (K.5 pt 6). The dock host always passes auto: false. */
  buildSpawnCmd(opts: SpawnCommandOptions): string {
    return buildSpawnCommand(opts);
  }

  // --- Taby panelu -----------------------------------------------------------------------
  // Tab = ręczna grupa terminali tego okna. Panel i układ pokazują bieżący tab, reszta działa w tle.
  // Przy jednym tabie rząd nazw jest ukryty, filtr niczego nie ukrywa: panel jak przed wprowadzeniem tabów.

  /** Karta należy do bieżącego taba (sesja bez taba albo z nieznanym tabem: zawsze widoczna). */
  inCurrentTab(session: TerminalSession): boolean {
    return !session.tabId || session.tabId === this.currentTab || !this.tabs.some((t) => t.id === session.tabId);
  }

  /** Terminale bieżącego taba (pula układu); pusta pula → wszystkie (nigdy pusty obszar główny). */
  tabSessions(): TerminalSession[] {
    const inTab = this.sessions.filter((s) => this.inCurrentTab(s));
    return inTab.length > 0 ? inTab : this.sessions;
  }

  /** Uzgadnia taby z sesjami (sieroty → bieżący, puste taby znikają) i pilnuje, żeby aktywny
   *  terminal był w bieżącym tabie. Zwraca true, gdy zmieniła się lista tabów albo bieżący tab. */
  private reconcileTabsNow(): boolean {
    const before = JSON.stringify([this.tabs, this.currentTab]);
    const r = reconcileTabs({ tabs: this.tabs, current: this.currentTab }, this.sessions.map((s) => s.tabId), this.tabMemory);
    this.sessions.forEach((s, i) => { s.tabId = r.resolved[i]; });
    this.tabs = r.tabs;
    this.currentTab = r.current;
    for (const t of r.tabs) this.tabMemory.set(t.id, t.name);
    if (this.activeSession && this.activeSession.tabId !== this.currentTab) {
      this.activeSession = pickInTab(this.sessions, this.currentTab, this.tabLastActive.get(this.currentTab)) ?? this.activeSession;
    }
    return JSON.stringify([this.tabs, this.currentTab]) !== before;
  }

  /** Zapis tabów do data.json (`terminalTabs`), po kolei; z migawkami sesji, gdy zmieniło się
   *  przypisanie terminala (migawka co 30 s nie wystarcza: restart w tym oknie zgubiłby przeniesienie). */
  private persistTabs(withSnapshots: boolean): Promise<void> {
    const plugin = (this as any).plugin as TerminalPlugin | undefined;
    // Fakty dla demona niosą tab terminala (kontrakt tabów widgetu, 14.11): każda zmiana tabów przechodzi
    // tędy, więc tu zgłaszamy ją hostowi — widget przy wcięciu dostaje nowe taby od razu, nie po ≤ 1 s.
    plugin?.dockFactsChanged();
    const terminalTabs = { tabs: this.tabs.map((t) => ({ id: t.id, name: t.name })), current: this.currentTab };
    this.tabsSaveChain = this.tabsSaveChain.then(async () => {
      if (!plugin) return;
      await plugin.settings.patch({ terminalTabs });
      if (withSnapshots && this.sessions.length > 0) {
        await plugin.persistSnapshots(this.sessions, this.tracker, this.currentRestoreLayout());
      }
    }).catch((e: unknown) => console.warn("[mc] saving tabs failed:", e));
    return this.tabsSaveChain;
  }

  /** Po zmianie przypisań: uzgodnij, przerysuj, zapisz. */
  private afterTabsChange(withSnapshots: boolean) {
    this.reconcileTabsNow();
    this.renderLayout();
    this.renderSidebarCards();
    this.saveState();
    void this.persistTabs(withSnapshots);
  }

  /** Przełączenie taba: karty i terminale tylko tego taba; pozostałe działają w tle. */
  switchTab(tabId: string) {
    if (this.externalActive && this.tabs.some((t) => t.id === tabId)) {
      this.externalActive = false;
      if (tabId === this.currentTab) { this.renderLayout(); this.renderSidebarCards(); return; }
    }
    if (tabId === this.currentTab || !this.tabs.some((t) => t.id === tabId)) return;
    if (this.activeSession) this.tabLastActive.set(this.currentTab, this.activeSession.id);
    this.currentTab = tabId;
    const target = pickInTab(this.sessions, tabId, this.tabLastActive.get(tabId));
    if (target) this.activeSession = target;
    this.renderLayout();
    this.renderSidebarCards();
    this.saveState();
    void this.persistTabs(false);
  }

  /** Przeniesienie terminala do istniejącego taba (przeciągnięcie na nazwę albo „Move to tab ›”). */
  moveSessionToTab(session: TerminalSession, tabId: string) {
    if (!this.sessions.includes(session) || !this.tabs.some((t) => t.id === tabId)) return;
    const from = session.tabId ?? this.currentTab;
    if (from === tabId) return;
    const membersOfFrom = this.sessions.filter((s) => (s.tabId ?? this.currentTab) === from).length;
    const nextCurrent = currentAfterMove(this.currentTab, from, tabId, membersOfFrom);
    session.tabId = tabId;
    this.tabLastActive.set(tabId, session.id);
    if (nextCurrent !== this.currentTab) {
      this.currentTab = nextCurrent;
      this.activeSession = session;
    }
    this.afterTabsChange(true);
  }

  /** Strefa „+ New tab” (albo pozycja menu): nowy tab nazwany jak terminal, terminal w nim. */
  moveSessionToNewTab(session: TerminalSession) {
    if (!this.sessions.includes(session)) return;
    const created = createTabFor({ tabs: this.tabs, current: this.currentTab }, session.name);
    if (!created) { new Notice("Too many tabs. Close one first."); return; }
    this.tabs = created.state.tabs;
    this.tabMemory.set(created.tab.id, created.tab.name);
    this.moveSessionToTab(session, created.tab.id);
  }

  /** Cienki rząd nazw tabów na dole panelu, nad „+ New / Auto”: od 2 tabów; w trakcie przeciągania
   *  karty zawsze, ze strefą „+ New tab”. Bursztynowa kropka na nieaktywnym tabie, w którym ktoś czeka.
   *  Dwuklik w nazwę albo „Rename tab…” (prawy przycisk) zmienia nazwę w miejscu. */
  renderTabsRow() {
    const row = this.tabsRowEl;
    if (!row) return;
    // Trwa edycja nazwy taba: przerysowanie zabrałoby pole (renderSidebarCards blokuje isRenaming,
    // ale rząd przerysowuje też start przeciągania).
    if (this.tabRenameId && row.querySelector(".mc-sidebar-tab-rename")) return;
    row.empty();
    const ext = this.externalAvailable && !this.sidebarCompact;
    const show = tabsRowVisible(this.tabs.length + (ext ? 1 : 0), this.isDragging);
    row.toggleClass("is-hidden", !show);
    if (!show) return;
    const statuses = this.sessions.map((s) => ({ tabId: s.tabId, status: this.tracker?.getStatus(s.id) }));
    for (const tab of this.tabs) {
      const chip = row.createDiv({ cls: "mc-sidebar-tab" });
      chip.dataset.tabId = tab.id;
      chip.createSpan({ cls: "mc-sidebar-tab-name", text: tab.name });
      chip.title = tab.name;
      if (tab.id === this.currentTab && !this.externalActive) chip.addClass("is-active");
      else if (tabHasWaiting(tab.id, statuses)) {
        chip.createSpan({ cls: "mc-sidebar-tab-dot" });
        chip.title = `${tab.name} · waiting for you`;
      }
      // Drugi klik dwukliku (detail ≥ 2) = zmiana nazwy. Nie osobny „dblclick”: pierwszy klik
      // przełącza tab i przerysowuje rząd, więc dwuklik trafiłby w nowy element.
      chip.addEventListener("click", (e: MouseEvent) => {
        if (e.detail >= 2) this.startTabRename(tab.id);
        else this.switchTab(tab.id);
      });
      chip.addEventListener("contextmenu", (e: MouseEvent) => {
        e.preventDefault();
        e.stopPropagation();
        const menu = new Menu();
        menu.addItem((item) => item.setTitle("Rename tab…").setIcon("pencil").onClick(() => this.startTabRename(tab.id)));
        menu.showAtMouseEvent(e);
      });
      this.acceptCardDrop(chip, (session) => this.moveSessionToTab(session, tab.id));
    }
    if (ext && !this.isDragging) this.renderExternalChip(row);
    if (this.isDragging) {
      const add = row.createDiv({ cls: "mc-sidebar-tab is-new" });
      add.createSpan({ cls: "mc-sidebar-tab-name", text: "+ New tab" });
      this.acceptCardDrop(add, (session) => this.moveSessionToNewTab(session));
    }
  }

  // --- External tab (Multiplayer "Your Macs") ------------------------------------------------
  // The last chip of the tabs row, shown only when the service has Multiplayer on and an own Mac. Its cards are the
  // agents of the other Macs (same card classes), grouped by Mac; a click opens the agent in the ordinary terminal
  // view (stand-in process from src/remote-term.ts). Nothing is saved; no polling in the background.

  private mpHttp(): MpHttp {
    const plugin = ((this as any).plugin ?? (this.app as any).plugins?.plugins?.["modular-context"]) as TerminalPlugin | undefined;
    return mpHttpOver(dockHttp, () => plugin?.dockPort ?? DOCK_DEFAULT_PORT);
  }

  /** Reads the list again (opening External, Refresh, view start). Off/no service = no entry. */
  async refreshExternal(): Promise<void> {
    if (this.externalLoading) return;
    this.externalLoading = true;
    try {
      this.externalList = await loadExternal(this.mpHttp());
    } catch {
      this.externalList = { enabled: false, macs: [] };
    } finally { this.externalLoading = false; }
    this.externalAvailable = this.externalList.enabled;
    // Off, Mac unpaired or role taken back: its open terminals (and what they showed) go away.
    const stale = staleRemoteKeys(this.externalList, this.externalSessions.keys());
    for (const key of stale) {
      const s = this.externalSessions.get(key)!;
      this.externalSessions.delete(key);
      if (this.externalCurrent === s) this.externalCurrent = null;
      s.destroy();
    }
    const leave = !this.externalAvailable && this.externalActive;
    if (leave) this.externalActive = false;
    if (stale.length || leave) this.renderLayout();
    this.renderSidebarCards();
  }

  private renderExternalChip(row: HTMLElement) {
    const chip = row.createDiv({ cls: "mc-sidebar-tab" });
    chip.dataset.tabId = "external";
    chip.createSpan({ cls: "mc-sidebar-tab-name", text: "External" });
    const note = externalNote(this.externalList);
    chip.title = note ? `Agents on your other Macs\n${note}` : "Agents on your other Macs";
    if (this.externalActive) chip.addClass("is-active");
    else if (externalHasWaiting(this.externalList)) {
      chip.createSpan({ cls: "mc-sidebar-tab-dot" });
      chip.title = `External · waiting for you${note ? `\n${note}` : ""}`;
    }
    chip.addEventListener("click", () => this.openExternal());
    chip.addEventListener("contextmenu", (e: MouseEvent) => {
      e.preventDefault();
      e.stopPropagation();
      const menu = new Menu();
      menu.addItem((item) => item.setTitle("Refresh").setIcon("refresh-cw").onClick(() => void this.refreshExternal()));
      menu.showAtMouseEvent(e);
    });
  }

  openExternal() {
    if (!this.externalActive) {
      this.externalActive = true;
      this.renderLayout();
    }
    this.renderSidebarCards();
    void this.refreshExternal();
  }

  /** Expanded panel while External is open: remote agents in the same Standby / Working / Waiting sections and with
   *  the same card markup as local sessions. A Mac without cards adds no row; its reason is in the chip's tooltip. */
  private renderExternalCards() {
    this.standbyEl.empty();
    this.workingEl.empty();
    this.reviewEl.empty();
    this.waitingEl.empty();
    const b = externalBuckets(this.externalList);
    for (const a of b.standby) this.renderExternalCard(this.standbyEl, a, "", "mc-sidebar-card");
    for (const a of b.working) this.renderExternalCard(this.workingEl, a, "is-working", "mc-sidebar-card");
    for (const a of b.waiting) this.renderExternalCard(this.waitingEl, a, "is-waiting", "mc-sidebar-card mc-waiting-card");
    this.waitingSectionEl?.toggleClass("mc-waiting-empty", this.waitingEl.childElementCount === 0);
  }

  private renderExternalCard(el: HTMLElement, a: RemoteAgent, glyphState: string, cls: string) {
    const key = remoteKey(a);
    const open = this.externalSessions.get(key);
    const card = el.createDiv({ cls });
    if (open && open === this.externalCurrent) card.addClass("is-active");
    const header = card.createDiv({ cls: "mc-sidebar-card-header" });
    const glyph = header.createDiv({ cls: glyphState ? `mc-sidebar-card-glyph ${glyphState}` : "mc-sidebar-card-glyph" });
    glyph.innerHTML = SESSION_GLYPHS[0].svg;
    header.createSpan({ cls: "mc-sidebar-card-name", text: externalCardName(a) });
    if (open) {
      const closeBtn = header.createDiv({ cls: "mc-sidebar-card-close" });
      setIcon(closeBtn, "x");
      closeBtn.title = "Close";
      closeBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        this.closeRemoteAgent(key);
      });
    }
    card.title = [externalCardName(a), a.project, a.pending ? "needs approval" : a.state, a.line].filter(Boolean).join(" · ");
    card.addEventListener("click", () => this.openRemoteAgent(a));
    card.addEventListener("contextmenu", (e) => {
      e.preventDefault();
      if (!this.externalSessions.get(key)) return;
      const menu = new Menu();
      menu.addItem((item) => item.setTitle("Close").setIcon("x").onClick(() => this.closeRemoteAgent(key)));
      menu.showAtMouseEvent(e);
    });
  }

  /** Compact panel: open remote terminals stand in the icon row like local ones (the External chip is not shown there). */
  private renderCompactRemoteIcons(before: Element | null) {
    const agents = new Map<string, RemoteAgent>();
    for (const m of this.externalList.macs) for (const a of m.agents) agents.set(remoteKey(a), a);
    for (const [key, session] of this.externalSessions) {
      const a = agents.get(key);
      const btn = document.createElement("div");
      btn.className = "mc-compact-icon-btn mc-compact-session";
      if (this.externalActive && session === this.externalCurrent) btn.classList.add("is-active");
      if (a?.pending) btn.classList.add("is-waiting");
      else if (a?.state === "working") btn.classList.add("is-working");
      btn.title = session.name;
      btn.innerHTML = SESSION_GLYPHS[0].svg;
      btn.addEventListener("click", () => {
        this.externalActive = true;
        this.externalCurrent = session;
        this.renderLayout();
        this.renderSidebarCards();
      });
      btn.addEventListener("contextmenu", (e) => {
        e.preventDefault();
        const menu = new Menu();
        menu.addItem((item) => item.setTitle("Close").setIcon("x").onClick(() => this.closeRemoteAgent(key)));
        menu.showAtMouseEvent(e);
      });
      if (before) this.standbyEl.insertBefore(btn, before);
      else this.standbyEl.appendChild(btn);
    }
  }

  /** The agent in the ordinary terminal view; one terminal per agent, kept while the view lives. */
  openRemoteAgent(a: RemoteAgent) {
    const key = remoteKey(a);
    let session = this.externalSessions.get(key);
    if (!session || session.destroyed) {
      const http = this.mpHttp();
      session = new TerminalSession(this.parkingEl, this.externalNextId--, "", this.app, {
        source: () => new RemotePty(http, a) as unknown as ChildProcess,
      });
      session.name = externalCardName(a);
      this.externalSessions.set(key, session);
    }
    this.externalActive = true;
    this.externalCurrent = session;
    this.renderLayout();
    this.renderSidebarCards();
  }

  private closeRemoteAgent(key: string) {
    const s = this.externalSessions.get(key);
    if (!s) return;
    this.externalSessions.delete(key);
    if (this.externalCurrent === s) this.externalCurrent = null;
    s.destroy();
    this.renderLayout();
    this.renderSidebarCards();
  }

  /** Edycja nazwy taba w miejscu: Enter i wyjście z pola zatwierdzają, Esc anuluje, puste = bez zmian.
   *  Nazwa ręczna nie jest cięta do 15 znaków (w rzędzie ucina ją CSS, pełna w podpowiedzi). */
  startTabRename(tabId: string) {
    if (this.isDragging || (this.isRenaming && !this.tabRenameId)) return;
    const tab = this.tabs.find((t) => t.id === tabId);
    const chip = this.tabsRowEl?.querySelector(`.mc-sidebar-tab[data-tab-id="${tabId}"]`) as HTMLElement | null;
    const nameEl = chip?.querySelector(".mc-sidebar-tab-name") as HTMLElement | null;
    if (!tab || !chip || !nameEl) return;
    this.isRenaming = true;
    this.tabRenameId = tabId;
    chip.addClass("is-renaming");
    const input = document.createElement("input");
    input.type = "text";
    input.value = tab.name;
    input.className = "mc-sidebar-rename-input mc-sidebar-tab-rename";
    input.spellcheck = false;
    nameEl.replaceWith(input);
    // Szerokość pola = szerokość tekstu (pomiar fontem pola), żeby rząd nie skakał; limit w CSS.
    const ctx = document.createElement("canvas").getContext("2d");
    const fit = () => {
      if (ctx) {
        const cs = getComputedStyle(input);
        ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
        input.style.width = `${Math.ceil(ctx.measureText(input.value || "M").width) + 6}px`;
      } else {
        input.style.width = `${Math.max(3, Array.from(input.value).length + 1)}ch`;
      }
    };
    fit();
    input.addEventListener("input", fit);
    // Klik w polu nie przełącza taba i nie zaczyna kolejnej edycji.
    input.addEventListener("click", (e) => e.stopPropagation());
    input.addEventListener("mousedown", (e) => e.stopPropagation());
    let done = false;
    const finish = (save: boolean) => {
      if (done) return;
      done = true;
      this.isRenaming = false;
      this.tabRenameId = null;
      const next = save ? renameTab({ tabs: this.tabs, current: this.currentTab }, tabId, input.value) : null;
      if (next) {
        this.tabs = next.tabs;
        const renamed = next.tabs.find((t) => t.id === tabId);
        if (renamed) this.tabMemory.set(tabId, renamed.name);
        void this.persistTabs(false);
      }
      this.renderSidebarCards();
    };
    input.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.key === "Enter") { e.preventDefault(); finish(true); }
      else if (e.key === "Escape") { e.preventDefault(); finish(false); }
    });
    input.addEventListener("blur", () => finish(true));
    input.focus();
    input.select();
  }

  private isCardDrag(e: DragEvent): boolean {
    return this.isDragging && !!e.dataTransfer?.types?.includes(MC_CARD_MIME);
  }

  /** Cel upuszczenia karty terminala (nazwa taba albo „+ New tab”). */
  private acceptCardDrop(el: HTMLElement, onDrop: (session: TerminalSession) => void) {
    el.addEventListener("dragenter", (e) => { if (!this.isCardDrag(e)) return; e.preventDefault(); el.addClass("is-drop"); });
    el.addEventListener("dragover", (e) => {
      if (!this.isCardDrag(e)) return;
      e.preventDefault();
      if (e.dataTransfer) e.dataTransfer.dropEffect = "move";
      el.addClass("is-drop");
    });
    el.addEventListener("dragleave", (e) => {
      if (e.relatedTarget instanceof Node && el.contains(e.relatedTarget)) return;
      el.removeClass("is-drop");
    });
    el.addEventListener("drop", (e) => {
      if (!this.isCardDrag(e)) return;
      e.preventDefault();
      e.stopPropagation();
      const id = Number(e.dataTransfer?.getData(MC_CARD_MIME) || this.dragSessionId);
      const session = this.sessions.find((s) => s.id === id);
      this.endCardDrag(false);
      if (session) onDrop(session);
      else this.renderSidebarCards();
    });
  }

  /** Karta terminala (STANDBY / Waiting / TO REVIEW / WORKING) da się przeciągnąć na nazwę taba. */
  private makeCardDraggable(card: HTMLElement, session: TerminalSession) {
    card.draggable = true;
    card.addEventListener("dragstart", (e) => {
      if (this.isRenaming || !e.dataTransfer) { e.preventDefault(); return; }
      e.dataTransfer.setData(MC_CARD_MIME, String(session.id));
      e.dataTransfer.effectAllowed = "move";
      this.isDragging = true;
      this.dragSessionId = session.id;
      // Zmiana DOM dopiero po zrobieniu obrazu przeciągania (inaczej Chromium przerywa drag).
      requestAnimationFrame(() => {
        if (!this.isDragging) return;
        card.addClass("is-dragging");
        this.renderTabsRow();
      });
      // Zabezpieczenie: drag zakończony poza kartą (np. karta zniknęła) też odblokowuje panel.
      const done = () => this.endCardDrag(true);
      document.addEventListener("dragend", done, { once: true, capture: true });
      document.addEventListener("drop", () => setTimeout(done, 0), { once: true, capture: true });
    });
    card.addEventListener("dragend", () => this.endCardDrag(true));
  }

  private endCardDrag(render: boolean) {
    if (!this.isDragging) return;
    this.isDragging = false;
    this.dragSessionId = null;
    this.sidebarEl?.querySelectorAll(".mc-sidebar-card.is-dragging").forEach((el) => el.removeClass("is-dragging"));
    if (render) this.renderSidebarCards();
  }

  /** Zapas dla przeciągania (decyzja 2): „Move to tab ›” w menu karty. */
  private addMoveToTabItem(menu: Menu, session: TerminalSession) {
    const move = (fn: () => void) => () => { this.isRenaming = false; fn(); };
    let flat = false;
    menu.addItem((item) => {
      item.setTitle("Move to tab").setIcon("folder-input");
      const sub = (item as any).setSubmenu?.() as Menu | undefined;
      if (sub) {
        for (const tab of this.tabs) {
          sub.addItem((si) => {
            si.setTitle(tab.name);
            if (tab.id === session.tabId) si.setChecked(true);
            else si.onClick(move(() => this.moveSessionToTab(session, tab.id)));
          });
        }
        sub.addSeparator();
        sub.addItem((si) => si.setTitle("New tab").setIcon("plus").onClick(move(() => this.moveSessionToNewTab(session))));
      } else {
        // Starszy Obsidian bez podmenu: „Move to new tab”, a istniejące taby płasko pod spodem.
        flat = true;
        item.setTitle("Move to new tab").onClick(move(() => this.moveSessionToNewTab(session)));
      }
    });
    if (flat) {
      for (const tab of this.tabs) {
        if (tab.id === session.tabId) continue;
        menu.addItem((item) => item.setTitle(`Move to tab › ${tab.name}`).setIcon("folder-input")
          .onClick(move(() => this.moveSessionToTab(session, tab.id))));
      }
    }
  }

  // --- Claude session binding (auto-resume support) ---

  /** Transcript dir Claude Code uses for a given cwd:
   *  ~/.claude/projects/<cwd with all non-alphanumerics replaced by "-">. */
  private claudeProjectDir(cwd: string): string {
    const path = require("path");
    const os = require("os");
    const munged = cwd.replace(/[^A-Za-z0-9]/g, "-");
    return path.join(os.homedir(), ".claude", "projects", munged);
  }

  /** True if the transcript file for a Claude session still exists on disk. */
  private claudeTranscriptExists(cwd: string, sessionId: string): boolean {
    try {
      const fs = require("fs");
      const path = require("path");
      return fs.existsSync(path.join(this.claudeProjectDir(cwd), `${sessionId}.jsonl`));
    } catch {
      return false;
    }
  }

  /** Bind Claude Code session UUIDs to terminals. For every session where the
   *  plugin typed a `claude` launch command (_claudeLaunchAt set), find the
   *  earliest unclaimed transcript file created after that moment in the
   *  session's project dir and adopt its UUID. Runs on a 15s interval —
   *  heuristic, but launches are plugin-driven and thus timestamped exactly. */
  private bindClaudeSessions() {
    if (this.aiProvider === "codex") return;
    const fs = require("fs");
    const path = require("path");
    const claimed = new Set<string>();
    for (const s of this.sessions) {
      if (s.claudeSessionId) claimed.add(s.claudeSessionId);
    }
    const pending = this.sessions
      .filter((s) => !s.destroyed && s._claudeLaunchAt && s.cwd)
      .sort((a, b) => (a._claudeLaunchAt! - b._claudeLaunchAt!));
    for (const session of pending) {
      const dir = this.claudeProjectDir(session.cwd!);
      let entries: string[] = [];
      try { entries = fs.readdirSync(dir); } catch { continue; }
      let best: { id: string; born: number } | null = null;
      for (const f of entries) {
        if (!f.endsWith(".jsonl")) continue;
        const id = f.slice(0, -".jsonl".length);
        if (claimed.has(id)) continue;
        let st: any;
        try { st = fs.statSync(path.join(dir, f)); } catch { continue; }
        const born = (st.birthtimeMs && st.birthtimeMs > 0) ? st.birthtimeMs : st.ctimeMs;
        // Allow 2s clock slack — transcript may be created just before our stamp
        if (born < session._claudeLaunchAt! - 2000) continue;
        if (!best || born < best.born) best = { id, born };
      }
      if (best) {
        session.claudeSessionId = best.id;
        claimed.add(best.id);
        session._claudeLaunchAt = null;
      } else if (Date.now() - session._claudeLaunchAt! > 10 * 60 * 1000) {
        // Claude never started (or transcript dir unknown) — stop looking
        session._claudeLaunchAt = null;
      }
    }
  }

  /** Snapshot of the current inline layout + slot order for persistence. */
  currentRestoreLayout(): RestoreLayout {
    this.syncPaneSlots();
    return {
      layout: this.displayMode.layout,
      slotIds: this.paneSlots.map((s) => s.id),
      activeId: this.activeSession?.id ?? null,
    };
  }

  // --- Smart restore flow ---

  /** Called from onOpen after all UI containers are set up. Decides whether to
   *  show the RestorePickerModal or just spawn a default shell. */
  private async handleRestoreFlow() {
    if (this._pickerHandled) {
      this.createSession();
      return;
    }
    this._pickerHandled = true;

    const plugin = (this as any).plugin as TerminalPlugin | undefined;
    if (!plugin?.loadSnapshots) {
      this.createSession();
      return;
    }

    const state = await plugin.loadSnapshots();
    const hasSnapshots = state.snapshots.length > 0;
    const hasLegacy = (this._pendingLegacySessions?.length ?? 0) > 0;

    if (!hasSnapshots && !hasLegacy) {
      // Truly fresh install or cleared data
      this.createSession();
      return;
    }

    if (!hasSnapshots && hasLegacy) {
      // Pre-picker upgrade migration: view state has sessions but no snapshots.
      // Spawn minimal restore (no agent auto-write — that's what the user
      // wanted fixed anyway). Sessions are empty fresh PTYs.
      for (const legacy of this._pendingLegacySessions!) {
        if (legacy.id >= this.nextId) this.nextId = legacy.id + 1;
        const vaultPath = (this.app.vault.adapter as any).basePath as string;
        const session = new TerminalSession(this.parkingEl, legacy.id, vaultPath, this.app, {
          env: this.getSessionEnv(),
          mcTerminalId: this.terminalIdFor(legacy.id),
        });
        session.name = legacy.name;
        session.glyph = legacy.glyph;
        (session as any)._autoNameLocked = true;
        this.addSessionToolbar(session);
        this.sessions.push(session);
        if (!session.glyph) this.assignGlyph(session);
      }
      this.activeSession = this.sessions[0] ?? null;
      this.reconcileTabsNow();
      this.renderLayout();
      this.renderTabs();
      this._pendingLegacySessions = null;
      return;
    }

    // Snapshots exist → show picker
    let resolved = false;
    const modal = new RestorePickerModal(this.app, state.snapshots, async (result) => {
      resolved = true;
      await this.applyPickerResult(state.snapshots, result, state.layout);
    });
    // Wrap onClose to catch ESC/dismiss case (user bailed without deciding)
    const origClose = modal.onClose.bind(modal);
    modal.onClose = () => {
      origClose();
      setTimeout(() => {
        if (!resolved && this.sessions.length === 0) {
          // User dismissed picker — spawn a default shell so view isn't empty
          this.createSession();
        }
      }, 150);
    };
    modal.open();
  }

  /** Execute picker decisions: materialize restored, archive skipped. */
  private async applyPickerResult(
    allSnapshots: SessionSnapshot[],
    result: PickerResult,
    savedLayout?: RestoreLayout,
  ) {
    const plugin = (this as any).plugin as TerminalPlugin | undefined;

    // Materialize selected snapshots as real sessions
    for (const snap of allSnapshots) {
      if (result.restoreIds.has(snap.id)) {
        this.materializeFromSnapshot(snap);
      }
    }

    // Update archived flags
    if (plugin?.setSnapshotsArchived) {
      const updates: Array<{ id: number; archived: boolean }> = [];
      for (const snap of allSnapshots) {
        updates.push({ id: snap.id, archived: result.archiveIds.has(snap.id) });
      }
      await plugin.setSnapshotsArchived(updates);
    }

    // If nothing was restored, give the user a default shell
    if (this.sessions.length === 0) {
      this.createSession();
    } else {
      // Best-effort layout restore: same split, same slot order, same focus.
      const byId = new Map(this.sessions.map((s) => [s.id, s]));
      if (savedLayout && SLOT_COUNT[savedLayout.layout as FullscreenLayout] !== undefined) {
        this.displayMode = { kind: "inline", layout: savedLayout.layout as FullscreenLayout };
        this.inlineLayout = savedLayout.layout as FullscreenLayout;
        this.paneSlots = savedLayout.slotIds
          .map((id) => byId.get(id))
          .filter((s): s is TerminalSession => !!s);
        this.activeSession =
          (savedLayout.activeId != null ? byId.get(savedLayout.activeId) : undefined)
          ?? this.sessions[0];
      } else {
        this.activeSession = this.sessions[0];
      }
      // Taby wracają (decyzja 3): bieżący = tab przywróconego aktywnego terminala; taby bez
      // przywróconych terminali znikają.
      const activeTab = this.activeSession?.tabId;
      if (activeTab && (this.tabs.some((t) => t.id === activeTab) || this.tabMemory.has(activeTab))) this.currentTab = activeTab;
      if (this.reconcileTabsNow()) void this.persistTabs(false);
      this.renderLayout();
      this.renderTabs();
      this.renderSidebarCards();
    }
    this._pendingLegacySessions = null;
  }

  /** Create a fresh TerminalSession, write the snapshot's tail as a read-only
   *  preamble, then — if the snapshot carries a Claude session UUID whose
   *  transcript still exists — auto-resume it with `claude -r <id>`. */
  private materializeFromSnapshot(snap: SessionSnapshot): TerminalSession | null {
    try {
      if (snap.id >= this.nextId) this.nextId = snap.id + 1;
      const vaultPath = (this.app.vault.adapter as any).basePath as string;
      const cwd = snap.cwd || vaultPath;
      const session = new TerminalSession(this.parkingEl, snap.id, cwd, this.app, {
        env: this.getSessionEnv(),
        mcTerminalId: this.terminalIdFor(snap.id),
      });
      session.name = snap.name || `zsh ${snap.id}`;
      session.glyph = snap.glyph;
      session.skillName = snap.skillName ?? null;
      session.claudeSessionId = snap.claudeSessionId ?? null;
      const snapProject = (snap as SessionSnapshot & { projectId?: unknown }).projectId;
      session.projectId = typeof snapProject === "string" && ANY_PROJECT_ID_RE.test(snapProject) ? snapProject : null;
      const snapTab = (snap as SessionSnapshot & { tabId?: unknown }).tabId;
      session.tabId = typeof snapTab === "string" && TAB_ID_RE.test(snapTab) ? snapTab : null;
      (session as any)._autoNameLocked = true;
      this.addSessionToolbar(session);
      this.sessions.push(session);
      if (!session.glyph) this.assignGlyph(session);
      // Replay tail once PTY is ready enough to render (~150ms)
      setTimeout(() => {
        session.replayTail(snap.bufferTail);
      }, 150);
      // Auto-resume the Claude session this terminal was running. `claude -r`
      // forks into a NEW session id, so re-arm the binder to adopt it.
      if (
        this.aiProvider !== "codex"
        && snap.claudeSessionId
        && this.claudeTranscriptExists(cwd, snap.claudeSessionId)
      ) {
        const cmd = this.buildAgentCmd(snap.claudeSessionId);
        setTimeout(() => {
          if (session.destroyed) return;
          session.process.stdin?.write(cmd + "\r");
          session._claudeLaunchAt = Date.now();
          this.tracker?.track(session, session.skillName ?? session.name);
        }, 700);
      }
      return session;
    } catch (e) {
      console.error("[mc] materializeFromSnapshot failed:", e);
      return null;
    }
  }

  switchTo(session: TerminalSession) {
    if (!this.sessions.includes(session)) return;
    // A local terminal opened from elsewhere (board, compact panel) leaves External.
    if (this.externalActive) { this.externalActive = false; this.renderLayout(); this.renderSidebarCards(); }
    // Terminal z innego taba (tablica, pełny ekran, kompaktowy panel): przejdź do jego taba.
    if (session.tabId && session.tabId !== this.currentTab && this.tabs.some((t) => t.id === session.tabId)) {
      if (this.activeSession) this.tabLastActive.set(this.currentTab, this.activeSession.id);
      this.currentTab = session.tabId;
      void this.persistTabs(false);
    }
    if (session === this.activeSession) {
      // Already focused — re-focus the input element in case focus was lost
      session.focus();
      return;
    }

    const slots = SLOT_COUNT[this.displayMode.layout] ?? 1;

    if (slots > 1) {
      // Multi-pane: if target is already visible, just move focus (no swap).
      // If not visible, replace the CURRENTLY FOCUSED slot (not always the last).
      this.syncPaneSlots();
      if (!this.paneSlots.includes(session)) {
        const focusedIdx = this.activeSession
          ? this.paneSlots.indexOf(this.activeSession)
          : -1;
        const replaceIdx = focusedIdx >= 0 ? focusedIdx : this.paneSlots.length - 1;
        this.paneSlots[replaceIdx] = session;
      }
    }

    // I6: switchTo only changes focus + re-renders. No auto-split, no
    // direct DOM mutation. renderLayout() is the single source of DOM truth.
    this.activeSession = session;
    this.renderLayout();
    this.renderSidebarCards();
    this.saveState();
  }

  // --- Iter 2: Unified render path ---

  /** Single source of truth for DOM layout. Idempotent. Called after every
   *  state change (close/create/switch/setLayout/enterFs/exitFs).
   *  Reads: this.displayMode, this.activeSession, this.sessions, this.fs
   *  Writes: target.children (panes), parkingEl (parked sessions). */
  renderLayout() {
    const { kind, layout } = this.displayMode;
    const target: HTMLElement = (kind === "fullscreen" && this.fs?.gridEl)
      ? this.fs.gridEl
      : this.sessionsEl;

    // Set data attributes for CSS layout grids
    if (kind === "inline") {
      this.sessionsEl.dataset.mode = "inline";
      this.sessionsEl.dataset.layout = layout;
      // Strip legacy class from old rebuildInlinePanes path (transitional)
      this.sessionsEl.classList.remove("mc-multi-pane");
    }
    if (kind === "fullscreen" && this.fs?.gridEl) {
      this.fs.gridEl.dataset.mode = "fullscreen";
      this.fs.gridEl.dataset.layout = layout;
    }

    // External tab: the open remote terminal alone (local terminals parked, they keep running).
    const visible = this.externalActive ? (this.externalCurrent ? [this.externalCurrent] : []) : this.computeVisible(layout);
    const visibleSet = new Set(visible);
    for (const s of this.externalSessions.values()) {
      if (!visibleSet.has(s) && s.containerEl.parentElement !== this.parkingEl) this.parkingEl.appendChild(s.containerEl);
    }

    // 1. Park non-visible sessions in parkingEl (single deterministic place)
    for (const s of this.sessions) {
      if (!visibleSet.has(s)) {
        if (s.containerEl.parentElement !== this.parkingEl) {
          this.parkingEl.appendChild(s.containerEl);
        }
        s.containerEl.classList.remove("is-active");
      }
    }

    // 1b. Clean up empty pane wrappers in the OTHER container (the one we're
    //     not rendering into). This prevents leaks when toggling display mode.
    const legacySelectors = ":scope > .mc-pane, :scope > .mc-inline-pane, :scope > .mc-fullscreen-pane";
    const otherTarget: HTMLElement | null = (kind === "fullscreen")
      ? this.sessionsEl
      : (this.fs?.gridEl ?? null);
    if (otherTarget && otherTarget !== target) {
      const stalePanes = Array.from(otherTarget.querySelectorAll(legacySelectors)) as HTMLElement[];
      for (const pane of stalePanes) {
        const inner = pane.querySelector(".mc-terminal-session") as HTMLElement | null;
        if (inner) this.parkingEl.appendChild(inner);
        pane.remove();
      }
    }

    // 2. Diff existing .mc-pane wrappers against desired visible[].
    //    If they match in order AND target match, just update focus classes
    //    (avoids reparenting xterm containers which can cause flicker).
    const existingPanes = Array.from(target.querySelectorAll(legacySelectors)) as HTMLElement[];

    const sameSet = existingPanes.length === visible.length
      && existingPanes.every((pane, i) =>
        pane.classList.contains("mc-pane") &&
        pane.dataset.sessionId === String(visible[i].id)
      );

    if (sameSet) {
      // Fast path: just refresh focus class
      for (let i = 0; i < existingPanes.length; i++) {
        existingPanes[i].classList.toggle("is-focused", visible[i] === this.activeSession || visible[i] === this.externalCurrent);
      }
    } else {
      // Slow path: rebuild panes from scratch
      for (const pane of existingPanes) {
        const inner = pane.querySelector(".mc-terminal-session") as HTMLElement | null;
        if (inner) this.parkingEl.appendChild(inner);
        pane.remove();
      }

      for (const session of visible) {
        const pane = document.createElement("div");
        pane.className = "mc-pane";
        pane.dataset.sessionId = String(session.id);
        if (session === this.activeSession) pane.classList.add("is-focused");

        session.containerEl.style.display = "";
        session.containerEl.classList.add("is-active");
        pane.appendChild(session.containerEl);

        pane.addEventListener("mousedown", () => {
          if (this.activeSession !== session) {
            this.switchTo(session);
          } else {
            session.focus();
          }
        });

        target.appendChild(pane);
      }
    }

    // 4. Fit + focus after layout settles. Skip destroyed sessions in case
    //    closeSession ran between this frame and the next (race safety).
    requestAnimationFrame(() => {
      for (const s of visible) {
        if (s.destroyed) continue;
        s.fit();
      }
      if (this.externalActive) this.externalCurrent?.focus();
      else if (this.activeSession && !this.activeSession.destroyed && visibleSet.has(this.activeSession)) {
        this.activeSession.focus();
      }
    });

    // 5. Re-render fullscreen tabs if FS is active
    if (kind === "fullscreen") this.fs?.renderFsTabs();
  }

  // --- Iter 1: Helpers for new bulletproof flow (not yet wired) ---

  /** Pick a neighbor session to focus when `closing` is being removed.
   *  Strategy: prefer the next session in the array, fall back to previous,
   *  null if `closing` was the only session. */
  pickNeighbor(closing: TerminalSession): TerminalSession | null {
    // Najpierw sąsiad z tego samego taba; ostatni w tabie → sąsiad z całej listy (tab zaraz zniknie).
    const sameTab = this.sessions.filter((s) => s.tabId === closing.tabId);
    const tabIdx = sameTab.indexOf(closing);
    if (tabIdx >= 0 && sameTab.length > 1) return sameTab[tabIdx + 1] ?? sameTab[tabIdx - 1];
    const idx = this.sessions.indexOf(closing);
    if (idx < 0) return this.activeSession;
    if (idx + 1 < this.sessions.length) return this.sessions[idx + 1];
    if (idx - 1 >= 0) return this.sessions[idx - 1];
    return null;
  }

  /** Reconcile this.paneSlots with the current layout's slot count and
   *  sessions list. Preserves existing assignments where possible so swapping
   *  focus doesn't reshuffle panes. Called from computeVisible() and switchTo(). */
  syncPaneSlots() {
    const slots = SLOT_COUNT[this.displayMode.layout] ?? 1;
    // Pula = terminale bieżącego taba (taby); przy jednym tabie = wszystkie.
    const pool = this.tabSessions();
    // 1. Drop destroyed/removed sessions (and sessions of other tabs)
    this.paneSlots = this.paneSlots.filter((s) => pool.includes(s));
    // 2. Trim if shrinking — but ensure focused stays visible (invariant I4)
    if (this.paneSlots.length > slots) {
      const focused = this.activeSession;
      this.paneSlots = this.paneSlots.slice(0, slots);
      if (focused && pool.includes(focused) && !this.paneSlots.includes(focused)) {
        this.paneSlots[slots - 1] = focused;
      }
    }
    // 3. Fill empty slots with unused sessions (stable order from the pool)
    if (this.paneSlots.length < slots) {
      for (const s of pool) {
        if (this.paneSlots.length >= slots) break;
        if (!this.paneSlots.includes(s)) this.paneSlots.push(s);
      }
    }
  }

  /** Compute which sessions should be visible for the given layout.
   *  Invariant I4: focused session MUST be in the result if it exists in `sessions`.
   *  For multi-pane: reads persistent this.paneSlots so focus changes don't
   *  reshuffle panes and swaps target the focused slot (set by switchTo). */
  computeVisible(layout: FullscreenLayout): TerminalSession[] {
    const all = this.tabSessions();
    if (all.length === 0) return [];
    const slots = SLOT_COUNT[layout] ?? 1;
    // Defensive: if activeSession is stale (not in sessions), fall back to first
    const focused = (this.activeSession && all.includes(this.activeSession))
      ? this.activeSession
      : all[0];

    if (slots === 1) {
      return [focused];
    }

    // Multi-pane: use persistent paneSlots, synced against current state.
    // Ensures focused is visible (I4) without shuffling other slots.
    this.syncPaneSlots();
    if (!this.paneSlots.includes(focused)) {
      // Focused isn't in any slot — place it into the previously-focused slot
      // if we can detect one; otherwise fall back to the last slot.
      const fallbackIdx = this.paneSlots.length - 1;
      this.paneSlots[fallbackIdx >= 0 ? fallbackIdx : 0] = focused;
    }
    return [...this.paneSlots];
  }

  /** Assign a unique glyph to a session. Skill-launched sessions get the skill icon,
   *  manual "+" sessions get the next unused geometric shape. */
  assignGlyph(session: TerminalSession, skillId?: string) {
    if (skillId) {
      session.glyph = `skill:${skillId}`;
      return;
    }
    const usedGlyphs = new Set(this.sessions.map((s) => s.glyph));
    const available = SESSION_GLYPHS.find((g) => !usedGlyphs.has(g.id));
    session.glyph = available?.id ?? SESSION_GLYPHS[session.id % SESSION_GLYPHS.length].id;
  }

  /** Render a session's glyph as HTML (SVG for shapes, Lucide icon name for skills). */
  getGlyphHtml(session: TerminalSession): string {
    if (session.glyph.startsWith("skill:")) {
      const skillId = session.glyph.slice(6);
      const iconName = this.getSkillIcon(skillId);
      // Return empty — caller will use setIcon() with this name
      return iconName;
    }
    const g = SESSION_GLYPHS.find((g) => g.id === session.glyph);
    return g?.svg ?? SESSION_GLYPHS[0].svg;
  }

  // --- Session state memory: round-robin resume ---

  /** Compute the Claude project dir path for session file lookups. */
  private getClaudeProjectDir(): string {
    const vaultPath = (this.app.vault.adapter as any).basePath as string;
    const homedir = require("os").homedir();
    const encoded = vaultPath.replace(/\//g, "-");
    return require("path").join(homedir, ".claude", "projects", encoded);
  }

  /** Find the next unclaimed session ID for round-robin resume.
   *  Returns null if no sessions available (= launch fresh). */
  getNextSessionId(): string | null {
    if (this.aiProvider !== "claude") return null; // Codex uses its own mechanism
    try {
      const fs = require("fs");
      const path = require("path");
      const projectDir = this.getClaudeProjectDir();
      if (!fs.existsSync(projectDir)) return null;

      const files: { id: string; mtime: number }[] = [];
      for (const name of fs.readdirSync(projectDir)) {
        if (!name.endsWith(".jsonl")) continue;
        const id = name.replace(".jsonl", "");
        const stat = fs.statSync(path.join(projectDir, name));
        files.push({ id, mtime: stat.mtimeMs });
      }
      files.sort((a, b) => b.mtime - a.mtime);

      for (const f of files) {
        if (!this.usedSessionIds.has(f.id)) {
          this.usedSessionIds.add(f.id);
          return f.id;
        }
      }
      return null; // All sessions claimed → launch fresh
    } catch {
      return null;
    }
  }

  /** Build the shell command to launch the AI agent. */
  buildAgentCmd(sessionId?: string): string {
    if (this.aiProvider === "codex") {
      let cmd = "codex";
      if (this.autoMode) cmd += " --full-auto";
      if (sessionId) cmd += ` resume ${sessionId}`;
      return cmd;
    }
    // Default: Claude Code
    let cmd = "claude";
    if (this.autoMode) cmd += " --dangerously-skip-permissions";
    if (sessionId) cmd += ` -r ${sessionId}`;
    return cmd;
  }

  /** Pre-assign a Claude session UUID at FRESH launch (`--session-id`) so the
   *  terminal ↔ Claude binding is deterministic and the live registry
   *  (~/.claude/sessions/) can be matched by id immediately. User-locked custom
   *  names travel into Claude via `-n` (shown in prompt box / resume picker).
   *  Never applied to resume commands (`claude -r` keeps its own id) — resume
   *  and manually-typed launches still go through bindClaudeSessions(). */
  applyFreshClaudeIdentity(session: TerminalSession, cmd: string): string {
    if (this.aiProvider === "codex") return cmd;
    let uuid: string | null = null;
    try { uuid = require("crypto").randomUUID(); } catch {}
    if (!uuid) {
      // Couldn't mint a uuid — fall back to the transcript-file binder heuristic.
      session._claudeLaunchAt = Date.now();
      return cmd;
    }
    session.claudeSessionId = uuid;
    // _claudeLaunchAt stays null — the binder must not re-adopt a different id.
    cmd += ` --session-id ${uuid}`;
    if ((session as any)._autoNameLocked && session.name) {
      const escaped = session.name.replace(/(["\\$`])/g, "\\$1");
      cmd += ` -n "${escaped}"`;
    }
    return cmd;
  }

  /** Push authoritative CLI status (busy/idle/waiting) from the live registry
   *  into the tracker for every session bound to a Claude session UUID.
   *  Returns the sessions WITHOUT a live registry entry — the caller feeds
   *  those to the buffer-heuristic poll so the two paths never double-drive
   *  one session. Also invoked on registry onChange for snappy transitions. */
  applyRegistryStatus(): TerminalSession[] {
    if (!this.registry) return this.sessions;
    const heuristic: TerminalSession[] = [];
    const now = Date.now();
    for (const session of this.sessions) {
      const entry = session.claudeSessionId
        ? this.registry.getBySessionId(session.claudeSessionId)
        : undefined;
      if (entry) {
        // Entry existence implies freshness — the registry pid-verifies on scan.
        this.tracker?.applyExternalStatus(session, entry.status, now - entry.statusUpdatedAt);
        this.maybeAdoptRegistryName(session, entry);
      } else {
        heuristic.push(session);
      }
    }
    return heuristic;
  }

  /** Adopt the CLI's display name for a session the user hasn't renamed.
   *  Skips generic dir-derived fallbacks ("modular-context-7d"-style / the
   *  vault dir name) — they carry no signal the card doesn't already show. */
  private maybeAdoptRegistryName(session: TerminalSession, entry: ClaudeRegistryEntry) {
    if ((session as any)._autoNameLocked) return; // user-set names are sacred
    const raw = entry.name?.trim();
    if (!raw) return;
    if (isCliPlaceholder(raw) || this.isGenericRegistryName(raw, entry)) return;
    const display = raw.length > 35 ? raw.slice(0, 35) + "…" : raw;
    if (display === session.name) return; // already adopted
    session.name = display;
    if ((session as any)._autoNameInterval) {
      clearInterval((session as any)._autoNameInterval);
      (session as any)._autoNameInterval = null;
    }
    if ((session as any)._toolbarNameEl) (session as any)._toolbarNameEl.textContent = display;
    this.fs?.renderFsTabs();
    this.renderSidebarCards();
    this.saveState();
  }

  /** True when a registry name is just the CLI's directory-derived fallback
   *  ("<dir>" or "<dir>-7d") rather than a user/task-set name. */
  private isGenericRegistryName(name: string, entry: ClaudeRegistryEntry): boolean {
    // nameSource "derived" = the CLI auto-named from the cwd — always generic.
    if (entry.nameSource === "derived") return true;
    if (/^modular-context(-[a-z0-9]+)?$/.test(name)) return true;
    const path = require("path");
    const bases: string[] = [];
    try { bases.push(path.basename((this.app.vault.adapter as any).basePath ?? "")); } catch {}
    try { if (entry.cwd) bases.push(path.basename(entry.cwd)); } catch {}
    for (const base of bases) {
      if (!base) continue;
      const esc = base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      if (new RegExp(`^${esc}(-[a-z0-9]+)?$`, "i").test(name)) return true;
    }
    return false;
  }

  // --- Workflows (journal.jsonl progress under the vault's transcript dir) ---

  /** Scan for recently-active multi-agent workflow runs. Layout (internal CLI
   *  schema, parsed defensively): <projectDir>/<sessionId>/subagents/workflows/
   *  <runId>/journal.jsonl with one `started` line per spawned agent and one
   *  `result` line per finished agent. Pure fs reads — journals are small
   *  (one line per agent), and only runs touched in the last 30 min qualify. */
  private refreshWorkflows() {
    if (this.aiProvider === "codex") return;
    if (!this.containerEl.isShown()) return;
    const runs: typeof this.workflowRuns = [];
    try {
      const fs = require("fs");
      const path = require("path");
      const vaultPath = (this.app.vault.adapter as any).basePath as string;
      const projectDir = this.claudeProjectDir(vaultPath);
      const cutoff = Date.now() - 30 * 60 * 1000;
      for (const entry of fs.readdirSync(projectDir)) {
        if (entry.endsWith(".jsonl")) continue; // transcript files, not session dirs
        const wfDir = path.join(projectDir, entry, "subagents", "workflows");
        let runIds: string[] = [];
        try { runIds = fs.readdirSync(wfDir); } catch { continue; } // session has no workflows
        for (const runId of runIds) {
          const journal = path.join(wfDir, runId, "journal.jsonl");
          let st: any;
          try { st = fs.statSync(journal); } catch { continue; }
          if (st.mtimeMs < cutoff) continue;
          let started = 0, done = 0;
          try {
            for (const line of fs.readFileSync(journal, "utf8").split("\n")) {
              if (!line.trim()) continue;
              try {
                const rec = JSON.parse(line);
                if (rec?.type === "started") started++;
                else if (rec?.type === "result") done++;
              } catch {} // partial write — skip the line
            }
          } catch { continue; }
          runs.push({
            runId,
            sessionId: entry,
            name: this.workflowRunName(path.join(projectDir, entry), runId),
            done,
            started,
            mtime: st.mtimeMs,
          });
        }
      }
    } catch { return; } // project dir missing (no Claude run yet) — keep last list
    // The same runId can surface under several session dirs (resumed/forked
    // sessions) — keep one row per run, preferring the copy whose script name
    // resolved, then the freshest journal.
    const byRun = new Map<string, (typeof runs)[number]>();
    for (const run of runs) {
      const prev = byRun.get(run.runId);
      if (!prev) { byRun.set(run.runId, run); continue; }
      const prevNamed = prev.name !== prev.runId.replace(/^wf_/, "");
      const runNamed = run.name !== run.runId.replace(/^wf_/, "");
      if ((runNamed && !prevNamed) || (runNamed === prevNamed && run.mtime > prev.mtime)) {
        byRun.set(run.runId, run);
      }
    }
    this.workflowRuns = [...byRun.values()].sort((a, b) => b.mtime - a.mtime).slice(0, 4);
    this.renderWorkflows();
  }

  /** Workflow display name from its persisted script: <sessionDir>/workflows/
   *  scripts/<name>-<runId>.js. Falls back to the runId prefix. */
  private workflowRunName(sessionDir: string, runId: string): string {
    try {
      const fs = require("fs");
      const path = require("path");
      const scripts = fs.readdirSync(path.join(sessionDir, "workflows", "scripts"));
      const suffix = `-${runId}.js`;
      for (const f of scripts) {
        if (f.endsWith(suffix)) return f.slice(0, -suffix.length);
      }
    } catch {} // scripts dir absent — named workflows launched by name
    return runId.replace(/^wf_/, "");
  }

  /** Render Workflows rows from the cache. Separate from renderSidebarCards —
   *  the list only changes on the 10s refresh, not on every card re-render.
   *  A run still short of its started count shows live progress; a fully
   *  drained journal reads as done. Click focuses the owning terminal when
   *  one of our sessions is bound to the parent Claude session. */
  private renderWorkflows() {
    if (!this.workflowListEl || !this.workflowSectionEl) return;
    this.workflowListEl.empty();
    for (const run of this.workflowRuns) {
      const row = this.workflowListEl.createDiv({ cls: "mc-sidebar-card mc-wf-card" });
      const header = row.createDiv({ cls: "mc-sidebar-card-header" });
      header.createSpan({ cls: "mc-sidebar-card-name", text: run.name });
      const running = run.started > run.done;
      header.createSpan({
        cls: "mc-sidebar-card-time" + (running ? " mc-wf-running" : ""),
        text: `${run.done}/${run.started}`,
      });
      const owner = this.sessions.find((s) => !s.destroyed && s.claudeSessionId === run.sessionId);
      if (owner) {
        row.title = "Focus the session running this workflow";
        row.addEventListener("click", () => this.switchTo(owner));
      } else {
        row.addClass("mc-wf-detached");
      }
    }
    this.workflowSectionEl.toggleClass("mc-wf-empty", this.workflowRuns.length === 0);
  }

  /** Fast-path status from a deep-integration hook event (claude-events.jsonl,
   *  tailed by TerminalPlugin). Stop = the turn finished → to-review;
   *  Notification = Claude needs input → waiting. Reuses applyExternalStatus
   *  with the age threshold pre-satisfied so the hook beats the registry poll. */
  applyHookEvent(claudeSessionId: string, event: "Stop" | "Notification") {
    const session = this.sessions.find((s) => s.claudeSessionId === claudeSessionId);
    if (!session || !this.tracker) return;
    if (event === "Stop") {
      this.tracker.applyExternalStatus(session, "idle", EXT_IDLE_MIN_AGE_MS, "hook");
    } else {
      this.tracker.applyExternalStatus(session, "waiting", EXT_WAITING_MIN_AGE_MS, "hook");
    }
  }

  closeSession(session: TerminalSession) {
    if ((session as any)._autoNameInterval) clearInterval((session as any)._autoNameInterval);
    if ((session as any)._skillCleanup) (session as any)._skillCleanup();
    // Untrack BEFORE destroy so the tracker can detach its own process listeners
    // while the process reference is still valid.
    this.tracker?.untrack(session);

    // I7: pick neighbor BEFORE destroy so we still have valid index
    const wasFocused = this.activeSession === session;
    const newFocused = wasFocused ? this.pickNeighbor(session) : this.activeSession;

    session.destroy();
    this.sessions = this.sessions.filter((s) => s !== session);
    this.activeSession = newFocused && this.sessions.includes(newFocused)
      ? newFocused
      : (this.sessions[0] ?? null);
    // Tab znika, gdy opustoszeje (decyzja 3).
    if (this.reconcileTabsNow()) void this.persistTabs(false);

    // Single render path — handles both inline and fullscreen targets
    this.renderLayout();
    this.renderSidebarCards();
    this.saveState();
  }

  renderTabs() {
    // Legacy — sidebar replaces tab bar. Only re-render sidebar cards.
    if (this.isRenaming) return;
    this.renderSidebarCards();
  }

  async onClose() {
    // Capture snapshots before destroying PTYs so next reopen can show picker.
    const plugin = (this as any).plugin as TerminalPlugin | undefined;
    if (plugin?.persistSnapshots) {
      try { await plugin.persistSnapshots(this.sessions, this.tracker, this.currentRestoreLayout()); } catch (e) {
        console.error("[mc] persistSnapshots on close failed:", e);
      }
    }
    if (this.sidebarTimerInterval) clearInterval(this.sidebarTimerInterval);
    if (this.sidebarPollInterval) clearInterval(this.sidebarPollInterval);
    if (this.snapshotInterval) clearInterval(this.snapshotInterval);
    if (this.claudeBindInterval) clearInterval(this.claudeBindInterval);
    if (this.workflowRefreshInterval) clearInterval(this.workflowRefreshInterval);
    this.fullscreenManager?.destroy();
    this.fullscreenManager = null;
    this.resizeObserver?.disconnect();
    for (const session of this.sessions) {
      session.destroy();
    }
    this.sessions = [];
    this.activeSession = null;
    for (const s of this.externalSessions.values()) s.destroy();
    this.externalSessions.clear();
    this.externalCurrent = null;
  }
}

// --- ShortcutsModal ---

class ShortcutsModal extends Modal {
  onOpen() {
    const { contentEl } = this;
    contentEl.addClass("mc-shortcuts-modal");
    contentEl.createEl("h3", { text: "Terminal Shortcuts" });

    const shortcuts: [string, string][] = [
      ["Cmd+Shift+S", "Capture output to note"],
      ["Cmd+Shift+M", "Add bookmark"],
      ["Cmd+Shift+]", "Next bookmark"],
      ["Cmd+Shift+[", "Previous bookmark"],
      ["Escape", "Exit fullscreen"],
      ["[[ ...", "Wiki-link autocomplete"],
    ];

    const table = contentEl.createEl("table");
    for (const [key, desc] of shortcuts) {
      const row = table.createEl("tr");
      const keyCell = row.createEl("td");
      keyCell.createEl("kbd", { text: key });
      row.createEl("td", { text: desc });
    }

    contentEl.createEl("p", {
      text: "Open, fullscreen, and tab commands have no default hotkeys. Assign them in Settings > Hotkeys.",
      cls: "mc-shortcuts-hint",
    });
  }

  onClose() {
    this.contentEl.empty();
  }
}

// --- RestorePickerModal ---
//
// Shown on plugin open when saveData contains SessionSnapshots from a prior
// run. Classifies each snapshot into Attention / Idle / Archive buckets based
// on agent state + recency + buffer tail heuristics, and lets the user pick
// which ones to restore. Unselected sessions are marked archived (kept for
// future picker openings) — never silently deleted.

type RestoreBucket = "attention" | "idle" | "archive";

interface ClassifiedSnapshot {
  snap: SessionSnapshot;
  bucket: RestoreBucket;
  reason: string;
  score: number;
}

function hasClaudeTuiMarkers(lines: string[]): boolean {
  for (const line of lines) {
    if (/^[╭╰│]/.test(line)) return true;
    if (/^❯\s/.test(line) || /^❯\s*$/.test(line)) return true;
    if (/✻\s/.test(line)) return true;
    if (/Welcome to Claude/.test(line)) return true;
  }
  return false;
}

function classifySnapshot(s: SessionSnapshot): ClassifiedSnapshot {
  const now = Date.now();
  if (s.archived) {
    return { snap: s, bucket: "archive", reason: "Previously skipped", score: 0 };
  }
  if (s.agentStatus === "working") {
    return { snap: s, bucket: "attention", reason: "Agent was working", score: 100 };
  }
  if (s.agentStatus === "waiting") {
    return { snap: s, bucket: "attention", reason: "Agent was waiting for input", score: 95 };
  }
  if (s.agentStatus === "to-review") {
    return { snap: s, bucket: "attention", reason: "Awaiting your review", score: 90 };
  }
  const recentLines = s.bufferTail.slice(-8);
  if (hasClaudeTuiMarkers(recentLines)) {
    return { snap: s, bucket: "attention", reason: "Claude session active", score: 70 };
  }
  const ageMs = now - (s.lastActivityAt || 0);
  if (ageMs < 30 * 60 * 1000) {
    return { snap: s, bucket: "attention", reason: "Recent activity", score: 50 };
  }
  return { snap: s, bucket: "idle", reason: "Clean prompt", score: 0 };
}

function formatRelativeTime(epochMs: number): string {
  if (!epochMs) return "unknown";
  const diff = Date.now() - epochMs;
  if (diff < 60_000) return "just now";
  if (diff < 3600_000) return `${Math.floor(diff / 60_000)}m ago`;
  if (diff < 86_400_000) return `${Math.floor(diff / 3600_000)}h ago`;
  return `${Math.floor(diff / 86_400_000)}d ago`;
}

interface PickerResult {
  restoreIds: Set<number>;
  archiveIds: Set<number>;
}

class RestorePickerModal extends Modal {
  private snapshots: SessionSnapshot[];
  private onResolve: (r: PickerResult) => void;
  private selected: Set<number> = new Set();
  private archiveExpanded = false;

  constructor(app: App, snapshots: SessionSnapshot[], onResolve: (r: PickerResult) => void) {
    super(app);
    this.snapshots = snapshots;
    this.onResolve = onResolve;
    // Default: pre-check attention bucket
    for (const s of snapshots) {
      const c = classifySnapshot(s);
      if (c.bucket === "attention") this.selected.add(s.id);
    }
  }

  onOpen() {
    const { contentEl } = this;
    contentEl.empty();
    contentEl.addClass("mc-restore-picker-modal");

    // --- Header ---
    const header = contentEl.createDiv({ cls: "mc-restore-header" });
    header.createEl("h2", { text: "Welcome back" });
    const nonArchived = this.snapshots.filter((s) => !s.archived).length;
    const archivedCount = this.snapshots.length - nonArchived;
    const sub = nonArchived === 0
      ? `No active sessions. ${archivedCount} archived.`
      : `${nonArchived} previous session${nonArchived === 1 ? "" : "s"}. Pick what to continue.`;
    header.createEl("p", { text: sub, cls: "mc-restore-subtitle" });

    // --- Classify + group ---
    const classified = this.snapshots.map(classifySnapshot);
    const attention = classified
      .filter((c) => c.bucket === "attention")
      .sort((a, b) => b.score - a.score || b.snap.lastActivityAt - a.snap.lastActivityAt);
    const idle = classified
      .filter((c) => c.bucket === "idle")
      .sort((a, b) => b.snap.lastActivityAt - a.snap.lastActivityAt);
    const archive = classified
      .filter((c) => c.bucket === "archive")
      .sort((a, b) => b.snap.lastActivityAt - a.snap.lastActivityAt);

    // --- Render buckets ---
    if (attention.length > 0) {
      this.renderBucket(contentEl, "Needs attention", attention, true, "attention");
    }
    if (idle.length > 0) {
      this.renderBucket(contentEl, "Idle", idle, true, "idle");
    }
    if (archive.length > 0) {
      this.renderBucket(contentEl, `Archive (${archive.length})`, archive, false, "archive");
    }

    if (this.snapshots.length === 0) {
      contentEl.createEl("p", {
        text: "No previous sessions. This modal shouldn't appear — opening a fresh shell.",
        cls: "mc-restore-empty",
      });
    }

    // --- Action buttons ---
    const actions = contentEl.createDiv({ cls: "mc-restore-actions" });
    const skipBtn = actions.createEl("button", {
      text: "Skip all",
      cls: "mc-restore-btn mc-restore-btn-secondary",
    });
    skipBtn.addEventListener("click", () => {
      // Nothing selected → archive everything (non-archived); keep archive as-is
      this.confirm();
    });

    const restoreBtn = actions.createEl("button", {
      text: "Restore selected",
      cls: "mc-restore-btn mc-restore-btn-primary",
    });
    restoreBtn.addEventListener("click", () => {
      this.confirm();
    });
  }

  private renderBucket(
    parent: HTMLElement,
    title: string,
    items: ClassifiedSnapshot[],
    expandedDefault: boolean,
    kind: RestoreBucket,
  ) {
    const section = parent.createDiv({ cls: `mc-restore-bucket mc-restore-bucket-${kind}` });
    const headerEl = section.createDiv({ cls: "mc-restore-bucket-header" });
    const chevron = headerEl.createSpan({ cls: "mc-restore-chevron" });
    chevron.textContent = expandedDefault ? "▾" : "▸";
    headerEl.createSpan({ cls: "mc-restore-bucket-title", text: title });
    headerEl.createSpan({ cls: "mc-restore-bucket-count", text: `${items.length}` });

    const body = section.createDiv({ cls: "mc-restore-bucket-body" });
    if (!expandedDefault) body.style.display = "none";

    headerEl.addEventListener("click", () => {
      const isHidden = body.style.display === "none";
      body.style.display = isHidden ? "" : "none";
      chevron.textContent = isHidden ? "▾" : "▸";
      if (kind === "archive") this.archiveExpanded = isHidden;
    });

    for (const c of items) {
      this.renderSnapshotRow(body, c);
    }
  }

  private renderSnapshotRow(parent: HTMLElement, c: ClassifiedSnapshot) {
    const row = parent.createDiv({ cls: "mc-restore-row" });
    if (this.selected.has(c.snap.id)) row.addClass("is-selected");

    // Checkbox
    const checkbox = row.createEl("input", { type: "checkbox" });
    checkbox.checked = this.selected.has(c.snap.id);
    checkbox.addClass("mc-restore-checkbox");
    checkbox.addEventListener("change", () => {
      if (checkbox.checked) this.selected.add(c.snap.id);
      else this.selected.delete(c.snap.id);
      row.toggleClass("is-selected", checkbox.checked);
    });

    // Content column
    const content = row.createDiv({ cls: "mc-restore-row-content" });

    // Top line: glyph + name + reason badge + time
    const topLine = content.createDiv({ cls: "mc-restore-row-top" });
    const glyphEl = topLine.createSpan({ cls: "mc-restore-glyph" });
    glyphEl.textContent = this.renderGlyphChar(c.snap.glyph);
    topLine.createSpan({ cls: "mc-restore-name", text: c.snap.name || `zsh ${c.snap.id}` });
    if (c.snap.skillName && c.snap.skillName !== c.snap.name) {
      topLine.createSpan({ cls: "mc-restore-skill", text: `/${c.snap.skillName}` });
    }
    const badge = topLine.createSpan({ cls: `mc-restore-badge mc-restore-badge-${c.bucket}` });
    badge.textContent = c.reason;
    topLine.createSpan({
      cls: "mc-restore-time",
      text: formatRelativeTime(c.snap.lastActivityAt),
    });

    // Preview: last few tail lines
    const tail = c.snap.bufferTail.slice(-4);
    if (tail.length > 0) {
      const preview = content.createDiv({ cls: "mc-restore-preview" });
      for (const line of tail) {
        const truncated = line.length > 120 ? line.slice(0, 117) + "…" : line;
        preview.createDiv({ cls: "mc-restore-preview-line", text: truncated });
      }
    }

    // Whole row clickable toggles checkbox
    row.addEventListener("click", (e) => {
      if ((e.target as HTMLElement).tagName === "INPUT") return;
      checkbox.checked = !checkbox.checked;
      checkbox.dispatchEvent(new Event("change"));
    });
  }

  /** Glyph-to-unicode mapping for picker preview. Falls back to • */
  private renderGlyphChar(glyph: string): string {
    const map: Record<string, string> = {
      "circle": "●",
      "ring": "○",
      "square": "■",
      "square-outline": "□",
      "triangle": "▲",
      "triangle-outline": "△",
      "diamond": "◆",
      "diamond-outline": "◇",
      "hex": "⬢",
      "hex-outline": "⬡",
      "star": "★",
      "cross": "✕",
    };
    return map[glyph] || "•";
  }

  private confirm() {
    const restoreIds = new Set(this.selected);
    const archiveIds = new Set<number>();
    for (const s of this.snapshots) {
      if (!restoreIds.has(s.id)) archiveIds.add(s.id);
    }
    this.onResolve({ restoreIds, archiveIds });
    this.close();
  }

  onClose() {
    this.contentEl.empty();
  }
}

// --- OnboardingModal ---

const GOOGLE_ICON_SVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48" width="18" height="18" aria-hidden="true"><path fill="#FFC107" d="M43.611 20.083H42V20H24v8h11.303c-1.649 4.657-6.08 8-11.303 8-6.627 0-12-5.373-12-12s5.373-12 12-12c3.059 0 5.842 1.154 7.961 3.039l5.657-5.657C34.046 6.053 29.268 4 24 4 12.955 4 4 12.955 4 24s8.955 20 20 20 20-8.955 20-20c0-1.341-.138-2.65-.389-3.917z"/><path fill="#FF3D00" d="M6.306 14.691l6.571 4.819C14.655 15.108 18.961 12 24 12c3.059 0 5.842 1.154 7.961 3.039l5.657-5.657C34.046 6.053 29.268 4 24 4 16.318 4 9.656 8.337 6.306 14.691z"/><path fill="#4CAF50" d="M24 44c5.166 0 9.86-1.977 13.409-5.192l-6.19-5.238A11.91 11.91 0 0 1 24 36c-5.202 0-9.619-3.317-11.283-7.946l-6.522 5.025C9.505 39.556 16.227 44 24 44z"/><path fill="#1976D2" d="M43.611 20.083H42V20H24v8h11.303a12.04 12.04 0 0 1-4.087 5.571l.003-.002 6.19 5.238C36.971 39.205 44 34 44 24c0-1.341-.138-2.65-.389-3.917z"/></svg>`;

type OnboardingTabId = "overview" | "accounts" | "skills";

const ONBOARDING_TABS: Array<{ id: OnboardingTabId; label: string; icon: string }> = [
  { id: "overview", label: "Overview", icon: "book-open" },
  { id: "accounts", label: "Accounts", icon: "user-circle-2" },
  { id: "skills", label: "Skills", icon: "sparkles" },
];

class OnboardingModal extends Modal {
  private view: TerminalView;
  private activeTab: OnboardingTabId = "overview";
  private panels: Map<OnboardingTabId, HTMLElement> = new Map();
  private tabButtons: Map<OnboardingTabId, HTMLElement> = new Map();

  constructor(app: App, view: TerminalView) {
    super(app);
    this.view = view;
  }

  onOpen() {
    const { contentEl, modalEl } = this;
    contentEl.addClass("mc-onboarding-modal");
    modalEl.addClass("mc-onboarding-modal-container");

    this.renderHeader(contentEl);

    const body = contentEl.createDiv({ cls: "mc-onboarding-body-wrap" });
    const nav = body.createDiv({ cls: "mc-onboarding-tabs" });
    const content = body.createDiv({ cls: "mc-onboarding-content" });

    this.renderTabNav(nav);
    this.renderProviderDock(nav);
    this.renderAllPanels(content);
    this.switchTab(this.activeTab);
  }

  private renderHeader(container: HTMLElement): void {
    const header = container.createDiv({ cls: "mc-onboarding-header" });
    const headerIcon = header.createDiv({ cls: "mc-onboarding-header-icon" });
    setIcon(headerIcon, "ros-signet");
    const headerText = header.createDiv();
    headerText.createEl("h3", { text: "Modular Context" });
    headerText.createEl("p", {
      text: "Your AI-native second brain — structured knowledge base in Obsidian, powered by Claude Code.",
      cls: "mc-onboarding-subtitle",
    });
  }

  private renderTabNav(container: HTMLElement): void {
    for (const tab of ONBOARDING_TABS) {
      const btn = container.createDiv({ cls: "mc-onboarding-tab" });
      const iconWrap = btn.createSpan({ cls: "mc-onboarding-tab-icon" });
      setIcon(iconWrap, tab.icon);
      btn.createSpan({ cls: "mc-onboarding-tab-label", text: tab.label });
      btn.addEventListener("click", () => this.switchTab(tab.id));
      this.tabButtons.set(tab.id, btn);
    }
  }

  private renderAllPanels(container: HTMLElement): void {
    for (const tab of ONBOARDING_TABS) {
      const panel = container.createDiv({ cls: "mc-onboarding-panel" });
      this.panels.set(tab.id, panel);
      switch (tab.id) {
        case "overview":
          this.renderOverviewPanel(panel);
          break;
        case "accounts":
          void this.renderAccountsPanel(panel);
          break;
        case "skills":
          this.renderSkillsPanel(panel);
          break;
      }
    }
  }

  private switchTab(tabId: OnboardingTabId): void {
    this.activeTab = tabId;
    for (const [id, btn] of this.tabButtons) {
      btn.classList.toggle("is-active", id === tabId);
    }
    for (const [id, panel] of this.panels) {
      panel.classList.toggle("is-active", id === tabId);
    }
  }

  // ─────────────────────────── Overview tab ───────────────────────────

  private renderOverviewPanel(container: HTMLElement): void {
    this.renderHowItWorks(container);
    this.renderBuildVault(container);
    this.renderDashboardGuide(container);
    this.renderCTA(container);
  }

  private renderHowItWorks(container: HTMLElement): void {
    container.createEl("h4", { text: "How it works" });
    const steps: [string, string][] = [
      ["Capture", "Record conversations, meetings, ideas — drop raw transcripts into the vault"],
      ["Process", "AI agents categorize, extract insights, and update knowledge modules automatically"],
      ["Connect", "Wiki-links and cross-references build a living knowledge graph across all your projects"],
      ["Act", "Skills turn vault knowledge into deliverables — briefs, audits, strategic pulses, syncs"],
    ];
    const stepsEl = container.createDiv({ cls: "mc-onboarding-steps" });
    steps.forEach(([title, desc], i) => {
      const step = stepsEl.createDiv({ cls: "mc-onboarding-step" });
      step.createDiv({ cls: "mc-onboarding-step-num", text: `${i + 1}` });
      const stepText = step.createDiv({ cls: "mc-onboarding-step-text" });
      stepText.createEl("strong", { text: title });
      stepText.createSpan({ text: ` — ${desc}` });
    });
  }

  private renderBuildVault(container: HTMLElement): void {
    container.createEl("h4", { text: "Build your own vault" });
    const vaultSteps: string[] = [
      "Start with CLAUDE.md — it teaches Claude how to navigate your vault",
      "Create project folders with index files as entry points",
      "Add _transcripts/ for raw material and _culture/ for your principles",
      "Define skills in .claude/skills/ to automate recurring workflows",
      "Use frontmatter (type, status) — freshness is read from git history, not from a date you type by hand",
    ];
    const vaultList = container.createEl("ol", { cls: "mc-onboarding-vault-list" });
    for (const step of vaultSteps) {
      vaultList.createEl("li", { text: step });
    }
  }

  private renderDashboardGuide(container: HTMLElement): void {
    container.createEl("h4", { text: "Dashboard" });
    container.createEl("p", {
      text: "The sidebar is your command center. Primary skills at the top are your daily drivers. Click any skill to launch a Claude Code session that executes it. Working shows running agents. To Review surfaces completed work awaiting your approval.",
      cls: "mc-onboarding-body",
    });
  }

  private renderCTA(container: HTMLElement): void {
    const cta = container.createDiv({ cls: "mc-onboarding-cta" });
    const ctaBtn = cta.createEl("button", {
      cls: "mc-onboarding-cta-btn",
      text: "Start Here →",
    });
    cta.createEl("p", {
      text: "An AI agent will scan your vault and guide you through setting up the modular-context methodology.",
      cls: "mc-onboarding-cta-desc",
    });
    ctaBtn.addEventListener("click", () => {
      this.close();
      this.launchOnboardingAgent();
    });
  }

  // ─────────────────────────── Accounts tab ───────────────────────────

  private async renderAccountsPanel(container: HTMLElement): Promise<void> {
    container.createEl("h4", { text: "Connected accounts" });
    container.createEl("p", {
      text: "Link Google Workspace so Claude Code can read Gmail, create drafts, and manage your calendar — all from inside your vault.",
      cls: "mc-onboarding-body",
    });

    const cardHost = container.createDiv({ cls: "mc-account-card-host" });
    await this.refreshAccountCard(cardHost);
  }

  private async refreshAccountCard(host: HTMLElement): Promise<void> {
    host.empty();
    const gwPlugin = (this.view as any).plugin as TerminalPlugin | undefined;
    if (!gwPlugin) {
      host.createEl("p", {
        text: "Google Workspace integration unavailable in this build.",
        cls: "mc-onboarding-body",
      });
      return;
    }

    const account = await this.loadPrimaryAccount(gwPlugin);
    if (account) {
      const ready = await gwPlugin.googleToolsReady(account.id);
      this.renderConnectedAccountCard(host, gwPlugin, account, ready);
    } else {
      this.renderDisconnectedAccountCard(host, gwPlugin);
    }
  }

  private async loadPrimaryAccount(
    gwPlugin: TerminalPlugin,
  ): Promise<AccountIndex | null> {
    const storage = gwPlugin.getGoogleStorage() as any;
    const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
    if (multi) {
      try {
        const accounts = (await multi.listAccounts()) as AccountIndex[];
        if (accounts.length === 0) return null;
        return accounts.find((a) => a.isPrimary) ?? accounts[0];
      } catch {
        return null;
      }
    }
    // Legacy fallback — synthesize minimal AccountIndex from StoredTokens
    try {
      const tokens = await storage.loadTokens();
      if (!tokens) return null;
      return {
        id: tokens.accountEmail.toLowerCase(),
        email: tokens.accountEmail,
        filename: "",
        scope: tokens.scope,
        connectedAt: new Date().toISOString(),
        isPrimary: true,
      };
    } catch {
      return null;
    }
  }

  private renderConnectedAccountCard(
    host: HTMLElement,
    gwPlugin: TerminalPlugin,
    account: AccountIndex,
    ready: ToolsReady,
  ): void {
    renderGoogleAccountCard(host, {
      account,
      ready,
      iconSvg: GOOGLE_ICON_SVG,
      relativeTime: (iso) => this.formatRelativeTime(iso),
      onManage: () => this.openConnectModal(gwPlugin, host),
    });
  }


  private renderDisconnectedAccountCard(
    host: HTMLElement,
    gwPlugin: TerminalPlugin,
  ): void {
    const card = host.createDiv({ cls: "mc-account-card is-disconnected" });

    const body = card.createDiv({ cls: "mc-account-card-header" });
    const avatar = body.createDiv({ cls: "mc-account-avatar" });
    avatar.innerHTML = GOOGLE_ICON_SVG;
    const text = body.createDiv({ cls: "mc-account-body" });
    text.createEl("strong", { text: "Google Workspace" });
    text.createEl("div", {
      text: "Gmail + Calendar as tools for Claude Code",
      cls: "mc-account-email",
    });

    const connectBtn = card.createEl("button", {
      cls: "mc-oauth-button-google",
      text: "Connect with Google",
    });
    const iconSpan = document.createElement("span");
    iconSpan.className = "mc-oauth-button-google-icon";
    iconSpan.innerHTML = GOOGLE_ICON_SVG;
    connectBtn.prepend(iconSpan);
    connectBtn.addEventListener("click", () => {
      this.openConnectModal(gwPlugin, host);
    });
  }

  private openConnectModal(
    gwPlugin: TerminalPlugin,
    host: HTMLElement,
  ): void {
    const storage = gwPlugin.getGoogleStorage() as any;
    const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
    if (!multi) {
      new Notice("Google Workspace: multi-account storage unavailable");
      return;
    }
    new ConnectGoogleModal(
      this.app,
      connectModalOptions({
        ...gwPlugin.googleConnectDeps(),
        multiStorage: multi,
        afterConfirm: () => void this.refreshAccountCard(host),
        onAccountChanged: (id) => {
          void gwPlugin.syncMcpOnConnect(id);
          void this.refreshAccountCard(host);
        },
        onAllDisconnected: () => {
          void gwPlugin.syncMcpOnDisconnect();
          void this.refreshAccountCard(host);
        },
      }),
    ).open();
  }

  private formatRelativeTime(iso: string): string {
    const then = new Date(iso).getTime();
    if (Number.isNaN(then)) return "recently";
    const diff = Date.now() - then;
    if (diff < 0) return "just now";
    const sec = Math.floor(diff / 1000);
    if (sec < 30) return "just now";
    if (sec < 60) return `${sec}s ago`;
    const min = Math.floor(sec / 60);
    if (min < 60) return `${min} min ago`;
    const hr = Math.floor(min / 60);
    if (hr < 24) return `${hr}h ago`;
    const day = Math.floor(hr / 24);
    if (day < 30) return `${day}d ago`;
    const month = Math.floor(day / 30);
    if (month < 12) return `${month}mo ago`;
    const year = Math.floor(day / 365);
    return `${year}y ago`;
  }

  // ─────────────────────────── Skills tab ───────────────────────────

  private renderSkillsPanel(container: HTMLElement): void {
    container.createEl("h4", { text: "Install skills" });
    container.createEl("p", {
      text: "Skills are AI workflows launched from the sidebar. Select which to install:",
      cls: "mc-onboarding-body",
    });

    const selectedSkills = new Set<string>();
    const plugin = (this.view as any).plugin as TerminalPlugin | undefined;

    // Top control bar — master checkbox + install button (pinned, not scrolling)
    const controlBar = container.createDiv({ cls: "mc-onboarding-skill-controls" });
    const masterRow = controlBar.createDiv({ cls: "mc-onboarding-skill-row is-master" });
    const masterCb = masterRow.createEl("input", { type: "checkbox" }) as HTMLInputElement;
    masterCb.id = "mc-skill-master";
    const masterLabel = masterRow.createEl("label");
    masterLabel.htmlFor = "mc-skill-master";
    masterLabel.createEl("strong", { text: "Full Library" });
    masterLabel.createSpan({ text: " — install all" });

    const installBtn = controlBar.createEl("button", {
      cls: "mc-onboarding-install-btn",
      text: "Install Selected",
    });
    const installStatus = controlBar.createSpan({ cls: "mc-onboarding-install-status" });

    // Scrollable skills list
    const pickerEl = container.createDiv({ cls: "mc-onboarding-skill-picker" });
    const skillCheckboxes: HTMLInputElement[] = [];

    const buildPicker = async () => {
      const registry = await plugin?.skillRegistry?.fetchRegistry();
      if (!registry) {
        pickerEl.createEl("p", {
          text: "Could not load skill library. Check your internet connection.",
          cls: "mc-onboarding-error",
        });
        return;
      }

      const categories = new Map<string, RegistrySkill[]>();
      for (const skill of registry.skills) {
        const cat = skill.category;
        if (!categories.has(cat)) categories.set(cat, []);
        categories.get(cat)!.push(skill);
      }

      for (const [category, skills] of categories) {
        const catLabel = category.charAt(0).toUpperCase() + category.slice(1);
        const catHeader = pickerEl.createDiv({ cls: "mc-onboarding-skill-category" });
        catHeader.createSpan({ text: catLabel });

        for (const skill of skills) {
          const row = pickerEl.createDiv({ cls: "mc-onboarding-skill-row" });
          const cb = row.createEl("input", { type: "checkbox" }) as HTMLInputElement;
          cb.id = `mc-skill-${skill.id}`;
          cb.dataset.skillId = skill.id;
          if (skill.primary) {
            cb.checked = true;
            selectedSkills.add(skill.id);
          }
          const label = row.createEl("label");
          label.htmlFor = cb.id;
          label.createEl("strong", { text: skill.label });
          label.createSpan({ text: ` — ${skill.description.split(".")[0]}` });
          label.createSpan({ cls: "mc-onboarding-skill-size", text: skill.size });

          cb.addEventListener("change", () => {
            if (cb.checked) selectedSkills.add(skill.id);
            else selectedSkills.delete(skill.id);
            masterCb.checked = selectedSkills.size === registry.skills.length;
          });

          skillCheckboxes.push(cb);
        }
      }
    };
    void buildPicker();

    masterCb.addEventListener("change", () => {
      for (const cb of skillCheckboxes) {
        cb.checked = masterCb.checked;
        const id = cb.dataset.skillId;
        if (id) {
          if (masterCb.checked) selectedSkills.add(id);
          else selectedSkills.delete(id);
        }
      }
    });

    installBtn.addEventListener("click", async () => {
      if (selectedSkills.size === 0) {
        new Notice("No skills selected.");
        return;
      }
      installBtn.disabled = true;
      installBtn.textContent = "Installing...";
      const ids = [...selectedSkills];
      const count = await plugin?.skillRegistry?.installMultiple(ids, (done, total) => {
        installStatus.textContent = `${done}/${total}`;
      }) ?? 0;
      installBtn.textContent = `Installed ${count} ✓`;
      installStatus.textContent = "";
      new Notice(`Installed ${count} skills.`);
      this.view.buildSidebar();
    });
  }

  // ─────────────────────────── Provider dock (sidebar footer) ───────────────────────────

  private renderProviderDock(container: HTMLElement): void {
    const dock = container.createDiv({ cls: "mc-onboarding-dock" });
    dock.createDiv({ cls: "mc-onboarding-dock-label", text: "AI PROVIDER" });

    const segment = dock.createDiv({ cls: "mc-provider-segment is-compact" });
    const claudeBtn = segment.createEl("button", {
      cls: "mc-provider-segment-btn",
      text: "Claude",
    });
    const codexBtn = segment.createEl("button", {
      cls: "mc-provider-segment-btn",
      text: "Codex",
    });

    const updateActive = () => {
      claudeBtn.classList.toggle("is-active", this.view.aiProvider === "claude");
      codexBtn.classList.toggle("is-active", this.view.aiProvider === "codex");
    };
    updateActive();

    claudeBtn.addEventListener("click", () => {
      this.view.aiProvider = "claude";
      updateActive();
      this.view.saveCustomSkills();
    });
    codexBtn.addEventListener("click", () => {
      this.view.aiProvider = "codex";
      updateActive();
      this.view.saveCustomSkills();
    });
  }

  private launchOnboardingAgent() {
    const view = this.view;
    view.createSession("onboard");
    const session = view.sessions[view.sessions.length - 1];
    if (!session) return;

    view.tracker?.track(session, "onboard");

    // Fresh launch — pre-assign the Claude session uuid (--session-id / -n)
    const claudeCmd = view.applyFreshClaudeIdentity(
      session,
      view.autoMode ? `claude --dangerously-skip-permissions` : `claude`,
    ) + `\r`;

    // Prompt lives in @mc/shared (skills/onboarding-prompt) — "scan" = plugin mission.
    const onboardPrompt = buildOnboardingPrompt("scan");

    // Wait for shell to be ready, then launch Claude Code
    setTimeout(() => {
      session.process.stdin?.write(claudeCmd);
    }, 300);

    // Listen to raw stdout for ❯ prompt — reliable across TUI modes
    sendWhenReady(session.process, onboardPrompt + `\r`);
  }

  onClose() {
    this.contentEl.empty();
  }
}

// --- OutputCaptureModal ---

interface CaptureOption {
  label: string;
  action: string;
}

class OutputCaptureModal extends SuggestModal<CaptureOption> {
  private capturedText: string;

  constructor(app: App, capturedText: string) {
    super(app);
    this.capturedText = capturedText;
    this.setPlaceholder("Choose where to save terminal output...");
  }

  getSuggestions(): CaptureOption[] {
    return [
      { label: "Today's daily note", action: "daily" },
      { label: "Current open note", action: "current" },
      { label: "New note", action: "new" },
    ];
  }

  renderSuggestion(option: CaptureOption, el: HTMLElement) {
    el.createEl("div", { text: option.label });
  }

  async onChooseSuggestion(option: CaptureOption) {
    const now = new Date();
    const hh = String(now.getHours()).padStart(2, "0");
    const mm = String(now.getMinutes()).padStart(2, "0");
    const block = `\n**Terminal Capture — ${hh}:${mm}**\n\n${this.capturedText}\n`;

    if (option.action === "daily") {
      const yyyy = now.getFullYear();
      const mo = String(now.getMonth() + 1).padStart(2, "0");
      const dd = String(now.getDate()).padStart(2, "0");
      const dailyPath = `Daily Notes/${yyyy}-${mo}-${dd}.md`;

      const exists = await this.app.vault.adapter.exists(dailyPath);
      if (exists) {
        await this.app.vault.adapter.append(dailyPath, block);
      } else {
        await this.app.vault.create(dailyPath, block.trimStart());
      }
    } else if (option.action === "current") {
      const activeFile = this.app.workspace.getActiveFile();
      if (activeFile) {
        await this.app.vault.adapter.append(activeFile.path, block);
      }
    } else if (option.action === "new") {
      const ss = String(now.getSeconds()).padStart(2, "0");
      const yyyy = now.getFullYear();
      const mo = String(now.getMonth() + 1).padStart(2, "0");
      const dd = String(now.getDate()).padStart(2, "0");
      const newPath = `Terminal Captures/${yyyy}-${mo}-${dd}-${hh}${mm}${ss}.md`;

      const folderExists = await this.app.vault.adapter.exists("Terminal Captures");
      if (!folderExists) {
        await this.app.vault.createFolder("Terminal Captures");
      }
      await this.app.vault.create(newPath, block.trimStart());
    }
  }
}

// --- Skill Marketplace Modal ---

class SkillMarketplaceModal extends Modal {
  private view: TerminalView;

  constructor(app: App, view: TerminalView) {
    super(app);
    this.view = view;
  }

  async onOpen() {
    const { contentEl } = this;
    contentEl.addClass("mc-marketplace-modal");

    const header = contentEl.createDiv({ cls: "mc-marketplace-header" });
    header.createEl("h3", { text: "Skill Library" });

    const plugin = (this.view as any).plugin as TerminalPlugin | undefined;
    const registry = await plugin?.skillRegistry?.fetchRegistry();

    if (!registry) {
      contentEl.createEl("p", { text: "Could not load skill library. Check your internet connection." });
      return;
    }

    header.createSpan({ cls: "mc-marketplace-updated", text: `Updated: ${registry.updated}` });

    // Category filter
    const allCategories = [...new Set(registry.skills.map(s => s.category))];
    const filterRow = contentEl.createDiv({ cls: "mc-marketplace-filters" });
    let activeFilter = "all";

    const allBtn = filterRow.createEl("button", { cls: "mc-marketplace-filter is-active", text: "All" });
    allBtn.addEventListener("click", () => { activeFilter = "all"; renderSkills(); setActiveFilter(allBtn); });

    const filterBtns = [allBtn];
    for (const cat of allCategories) {
      const btn = filterRow.createEl("button", {
        cls: "mc-marketplace-filter",
        text: cat.charAt(0).toUpperCase() + cat.slice(1),
      });
      btn.addEventListener("click", () => { activeFilter = cat; renderSkills(); setActiveFilter(btn); });
      filterBtns.push(btn);
    }

    const setActiveFilter = (active: HTMLElement) => {
      filterBtns.forEach(b => b.classList.remove("is-active"));
      active.classList.add("is-active");
    };

    // Skill grid
    const gridEl = contentEl.createDiv({ cls: "mc-marketplace-grid" });

    const renderSkills = async () => {
      gridEl.empty();
      const filtered = activeFilter === "all"
        ? registry.skills
        : registry.skills.filter(s => s.category === activeFilter);

      for (const skill of filtered) {
        const card = gridEl.createDiv({ cls: "mc-marketplace-card" });
        const cardHeader = card.createDiv({ cls: "mc-marketplace-card-header" });
        cardHeader.createEl("strong", { text: skill.label });
        cardHeader.createSpan({ cls: "mc-marketplace-card-size", text: skill.size });

        const catBadge = card.createSpan({ cls: `mc-marketplace-badge mc-cat-${skill.category}` });
        catBadge.textContent = skill.category;

        card.createEl("p", { cls: "mc-marketplace-card-desc", text: skill.description.split(".")[0] + "." });

        const actions = card.createDiv({ cls: "mc-marketplace-card-actions" });
        const status = await plugin?.skillRegistry?.getSkillStatus(skill.id) ?? "not-installed";

        if (status === "installed") {
          const btn = actions.createEl("button", { cls: "mc-marketplace-btn is-installed", text: "Installed ✓" });
          btn.disabled = true;
        } else if (status === "update-available") {
          const btn = actions.createEl("button", { cls: "mc-marketplace-btn is-update", text: "Update" });
          btn.addEventListener("click", async () => {
            const modified = await plugin?.skillRegistry?.isModifiedLocally(skill.id);
            if (modified) {
              new Notice(`"${skill.label}" has local changes. Update skipped to protect your edits.`);
              return;
            }
            btn.disabled = true;
            btn.textContent = "Updating...";
            const ok = await plugin?.skillRegistry?.installSkill(skill.id);
            btn.textContent = ok ? "Updated ✓" : "Failed";
          });
        } else {
          const btn = actions.createEl("button", { cls: "mc-marketplace-btn is-install", text: "Install" });
          btn.addEventListener("click", async () => {
            btn.disabled = true;
            btn.textContent = "Installing...";
            const ok = await plugin?.skillRegistry?.installSkill(skill.id);
            btn.textContent = ok ? "Installed ✓" : "Failed";
            if (ok) {
              new Notice(`Installed: ${skill.label}`);
              this.view.buildSidebar();
            }
          });
        }
      }
    };

    renderSkills();

    // Install All button
    const footer = contentEl.createDiv({ cls: "mc-marketplace-footer" });
    const installAllBtn = footer.createEl("button", { cls: "mc-marketplace-install-all", text: "Install All" });
    installAllBtn.addEventListener("click", async () => {
      installAllBtn.disabled = true;
      installAllBtn.textContent = "Installing...";
      const ids = registry.skills.map(s => s.id);
      const count = await plugin?.skillRegistry?.installMultiple(ids) ?? 0;
      installAllBtn.textContent = `Installed ${count} skills ✓`;
      new Notice(`Installed ${count} skills.`);
      this.view.buildSidebar();
      renderSkills(); // Refresh status
    });
  }
}

// --- Skill definitions for Kanban Dashboard ---
// SkillDef type + CATEGORY_META now live in @mc/shared (skills/types).

const SKILLS: SkillDef[] = [
  // Primary — 3 daily drivers (pre-checked in onboarding + full-width in sidebar)
  { id: "process-transcripts", label: "Synthesise Files", description: "Synthesise raw files (transcripts, notes, backlog) into vault modules", primary: true, stars: 5, difficulty: "operator", value: "high", scope: "native-mc", requires: ["vault-structure"], category: "capture" },
  { id: "whatsapp-digest", label: "WhatsApp Digest", description: "Analyze WhatsApp groups — action items, blindspots, vault staleness", primary: true, stars: 4, difficulty: "expert", value: "high", scope: "native-mc", requires: ["vault-structure", "whatsapp-macos"], category: "capture" },
  { id: "gsuite-analysis", label: "Gmail + G-Suite", description: "Full Google Workspace playbook — 25 MCP tools across Gmail, Calendar, Drive, Docs, Sheets, Slides", primary: true, stars: 4, difficulty: "expert", value: "high", scope: "universal", requires: ["gsuite-connected"], category: "analyze" },
  // Secondary — available but not pre-checked
  { id: "start-here", label: "Start Here", description: "Onboarding agent — scan vault, build modular-context structure", category: "maintain" },
  { id: "pulse", label: "Pulse", description: "Vault health check — staleness radar, strategic questions, next steps", stars: 5, difficulty: "operator", value: "high", scope: "native-mc", requires: ["vault-structure"], category: "analyze" },
  { id: "brief", label: "Brief", description: "Generate PDF brief or one-pager from vault knowledge", stars: 5, difficulty: "operator", value: "high", scope: "universal", requires: ["python3"], category: "create" },
  { id: "log", label: "Log", description: "Close session — generate session log, commit changes", stars: 4, difficulty: "learner", value: "medium", scope: "universal", requires: ["git-initialized"], category: "maintain" },
  { id: "ideas", label: "Ideas", description: "Generate new ideas from vault context using creative triggers", stars: 4, difficulty: "learner", value: "medium", scope: "universal", category: "create" },
  { id: "reweave", label: "Reweave", description: "Cascade-update stale or disconnected modules", stars: 4, difficulty: "expert", value: "high", scope: "native-mc", requires: ["vault-structure", "process-transcripts"], category: "maintain" },
  { id: "vault-audit", label: "Vault Audit", description: "Audit vault structure — broken links, orphans, naming issues", stars: 4, difficulty: "operator", value: "medium", scope: "universal", category: "analyze" },
  { id: "graph", label: "Graph", description: "Analyze knowledge graph — clusters, bridges, dependency depth", stars: 4, difficulty: "expert", value: "medium", scope: "universal", requires: ["python3"], category: "analyze" },
  { id: "graduate", label: "Graduate", description: "Promote buried transcript insights into standalone modules", stars: 4, difficulty: "operator", value: "high", scope: "native-mc", requires: ["vault-structure", "process-transcripts"], category: "maintain" },
  { id: "skills-audit", label: "Skills Audit", description: "Scan your library → 4-bucket report + contribution motivators", stars: 4, difficulty: "learner", value: "medium", scope: "universal", category: "analyze" },
  // AI Company Stack — *-review family (v2.1.4)
  { id: "clickup-review", label: "ClickUp Review", description: "Review a CRM/sales-funnel list in ClickUp — stages, deals near close, stale leads, value sums", stars: 4, difficulty: "operator", value: "high", scope: "universal", requires: ["clickup-connected", "python3", "review-core"], category: "analyze" },
  { id: "comms-review", label: "Comms Review", description: "Cross-channel owner overview — ClickUp + WhatsApp + Gmail in one report", stars: 5, difficulty: "expert", value: "high", scope: "universal", requires: ["clickup-connected", "whatsapp-macos", "gsuite-connected", "python3", "review-core"], category: "analyze" },
  { id: "review-core", label: "Review Core (lib)", description: "Shared ClickUp client + normalized model for the *-review family. Internal dependency.", stars: 3, difficulty: "expert", value: "medium", scope: "universal", requires: ["clickup-connected", "python3"], category: "automate" },
  // Orchestration — deterministic multi-agent graphs (replaces the loop-based trio)
  { id: "workflow-design", label: "Workflow Design", description: "Interactive designer for multi-agent workflows — topology pick, per-stage casting, adversarial gates, runnable script", primary: true, stars: 5, difficulty: "operator", value: "high", scope: "universal", requires: ["python3"], category: "automate" },
];

// Setup-flag evaluation + prereq checks now live in @mc/shared (skills/setup-flags):
// evaluateSetupFlag(flag, vaultBase) / checkSkillPrereqs(skill, knownIds, installedIds, vaultBase).


// (KanbanView removed — kanban is now integrated into TerminalView sidebar)

// --- Settings Tab ---

class MCSettingTab extends PluginSettingTab {
  plugin: TerminalPlugin;
  /** Ostatnie odbicie ustawień z demona (tryb daemon) — raz na otwarcie zakładki. */
  private dockSyncedAt = 0;
  constructor(app: App, plugin: TerminalPlugin) {
    super(app, plugin);
    this.plugin = plugin;
  }
  async display() {
    const { containerEl } = this;
    containerEl.empty();
    containerEl.createEl("h2", { text: "Modular Context" });
    const data = await this.plugin.settings.read();
    new Setting(containerEl)
      .setName("AI Provider")
      .setDesc("Which AI coding agent to launch in new terminals")
      .addDropdown((dropdown) => dropdown
        .addOption("claude", "Claude Code")
        .addOption("codex", "OpenAI Codex")
        .setValue(data.aiProvider ?? "claude")
        .onChange(async (value) => {
          data.aiProvider = value;
          await this.plugin.settings.patch({ aiProvider: data.aiProvider });
        })
      );
    new Setting(containerEl)
      .setName("Auto-mode")
      .setDesc((data.aiProvider ?? "claude") === "codex"
        ? "Launch Codex with --full-auto by default"
        : "Launch Claude Code with --dangerously-skip-permissions by default")
      .addToggle((toggle) => toggle
        .setValue(data.autoMode ?? false)
        .onChange(async (value) => {
          data.autoMode = value;
          await this.plugin.settings.patch({ autoMode: data.autoMode });
        })
      );
    new Setting(containerEl)
      .setName("Max sessions")
      .setDesc("Maximum concurrent terminal sessions (1–20)")
      .addText((text) => text
        .setValue(String(data.maxSessions ?? 12))
        .onChange(async (value) => {
          const num = parseInt(value, 10);
          if (!isNaN(num) && num >= 1 && num <= 20) {
            data.maxSessions = num;
            await this.plugin.settings.patch({ maxSessions: data.maxSessions });
          }
        })
      );
    new Setting(containerEl)
      .setName("Font size")
      .setDesc("Terminal font size in pixels (8–24)")
      .addText((text) => text
        .setValue(String(data.fontSize ?? 13.5))
        .onChange(async (value) => {
          const num = parseFloat(value);
          if (!isNaN(num) && num >= 8 && num <= 24) {
            data.fontSize = num;
            await this.plugin.settings.patch({ fontSize: data.fontSize });
          }
        })
      );
    new Setting(containerEl)
      .setName("Default layout")
      .setDesc("Terminal pane layout")
      .addDropdown((dropdown) => dropdown
        .addOption("single", "Single")
        .addOption("split-h", "Side by side")
        .addOption("split-v", "Stacked")
        .addOption("grid", "Grid (2×2)")
        .setValue(data.layout ?? "single")
        .onChange(async (value) => {
          data.layout = value;
          await this.plugin.settings.patch({ layout: data.layout });
        })
      );
    new Setting(containerEl)
      .setName("Transcripts: sources")
      .setDesc("Which backlog transcripts the TRANSCRIPTS section lists, by the **Source:** line in their header. Comma-separated words; a transcript is listed when its Source contains one of them (case-insensitive). Empty: every transcript with a Source line. Applies from the next ⟳.")
      .addText((text) => text
        .setPlaceholder(DEFAULT_TRANSCRIPT_SOURCES.length ? DEFAULT_TRANSCRIPT_SOURCES.join(", ") : "any source")
        .setValue(typeof data.transcriptSources === "string" ? data.transcriptSources : DEFAULT_TRANSCRIPT_SOURCES.join(", "))
        .onChange(async (value) => {
          data.transcriptSources = value;
          await this.plugin.settings.patch({ transcriptSources: data.transcriptSources });
        })
      );
    new Setting(containerEl)
      .setName("Deep integration hooks (experimental)")
      .setDesc("Add Stop + Notification hooks to this vault's .claude/settings.json so terminal status updates instantly. Merges with existing hooks; disabling removes only the plugin's entries.")
      .addToggle((toggle) => toggle
        .setValue(data.deepHooks ?? false)
        .onChange(async (value) => {
          const ok = value
            ? this.plugin.enableDeepHooks()
            : this.plugin.disableDeepHooks();
          data.deepHooks = ok ? value : false;
          await this.plugin.settings.patch({ deepHooks: data.deepHooks });
          // Failed merge/removal — re-render so the toggle reflects reality
          // (setValue here would re-trigger onChange and risk a loop).
          if (!ok) void this.display();
        })
      );
    const dockPort = this.plugin.dockPort ?? data.dockPort ?? TerminalPlugin.DOCK_DEFAULT_PORT;
    // Tryb daemon: ustawienia tablicy żyją w demonie — raz na otwarcie zakładki odbij je do data.json.
    if (data.dockBackend === "daemon" && data.dockServer && Date.now() - this.dockSyncedAt > 3000) {
      this.dockSyncedAt = Date.now();
      void this.plugin.syncDockSettingsFromDaemon().then((changed) => { if (changed) void this.display(); });
    }
    new Setting(containerEl)
      .setName("Desk screen: agent board (experimental)")
      .setDesc(`Serve a touch-friendly board of agent sessions on http://127.0.0.1:${dockPort}/ for a small desk display. Lists every Claude Code agent the way Claude Code's agent view does (needs input / working / completed), with live workflow progress; tapping a card opens that terminal here. Tap a row to focus it, hold for a transcript preview, swipe it away to archive it until its state changes; after 30 idle minutes (default; 1 min to 24 h or never, set in the board's settings tab) the board dims into an ambient timeline of the agents. Local only.`)
      .addToggle((toggle) => toggle
        .setValue(data.dockServer ?? false)
        .onChange(async (value) => {
          const ok = value ? await this.plugin.startDock(data.dockPort, { stopOnFail: true }) : (this.plugin.stopDock(), true);
          data.dockServer = ok ? value : false;
          await this.plugin.settings.patch({ dockServer: data.dockServer });
          void this.display();
        })
      );
    new Setting(containerEl)
      .setName("Agent board: backend")
      .setDesc("embedded: the board runs inside Obsidian (default). daemon: the board runs in the dockd background process (install it once with `node packages/daemon/dist/dockd.cjs install`); Obsidian only reports its terminals to it, and the board keeps running when Obsidian is closed.")
      .addDropdown((dd) => dd
        .addOption("embedded", "embedded")
        .addOption("daemon", "daemon")
        .setValue(data.dockBackend === "daemon" ? "daemon" : "embedded")
        .onChange(async (value) => {
          await this.plugin.setDockBackend(value === "daemon" ? "daemon" : "embedded");
          void this.display();
        })
      );
    if (data.dockServer) {
      new Setting(containerEl)
        .setName("Agent board: supervisor")
        .setDesc("When an agent finishes, waits or stalls, a short headless Claude call (Sonnet, no tools, at most 60 an hour) reads its conversation and terminal screen and says what really happened and what it needs from you. Uses your Claude plan.")
        .addToggle((toggle) => toggle
          .setValue(data.dockJudge !== false)
          .onChange(async (value) => { await this.plugin.setDockMaster({ judge: value }); })
        );
      new Setting(containerEl)
        .setName("Agent board: supervisor may type go-aheads")
        .setDesc("Only into terminals in Obsidian, only for a bare \"continue?\" with nothing outward-facing or irreversible (no push, release, sending, deleting, payments), after a 15 s countdown you can stop on the board. Also switchable on the board itself.")
        .addToggle((toggle) => toggle
          .setValue(data.dockNudges === true)
          .onChange(async (value) => { await this.plugin.setDockMaster({ nudges: value }); })
        );
      new Setting(containerEl)
        .setName("Agent board: Flux ambient (GPU)")
        .setDesc("Offer the Flux fluid simulation (GPU, embedded in the plugin, no network) as an optional ambient on the board next to the default ribbons. Off hides the Flux choices on the board.")
        .addToggle((toggle) => toggle
          .setValue(data.dockFluxAmbient !== false)
          .onChange(async (value) => { await this.plugin.setDockSettings({ fluxAmbient: value }); })
        );
    }

    this.plugin.appInstaller?.renderSettings(containerEl, () => { void this.display(); });

    // Build tag (WP-NOC, K0-68): the manifest version (2.4.1) does not tell builds apart.
    containerEl.createDiv({ cls: "mc-settings-build", text: `Build ${MC_BUILD || this.plugin.manifest.version}` });
  }
}

// --- Skill Registry ---

// Registry URLs + RegistrySkill/RegistryData/InstalledSkillInfo types now live in
// @mc/shared (skills/types) — one source of truth for plugin and app.

/** Thin Obsidian host over the shared SkillRegistry core (@mc/shared).
 *  Same public API as before (fetchRegistry/getSkillStatus/installSkill/
 *  installMultiple/isModifiedLocally) — implementation moved to shared so the
 *  Electron app consumes the identical install logic. */
class SkillRegistry extends SkillRegistryCore {
  constructor(app: App, plugin: TerminalPlugin) {
    super({
      fetchText: async (url: string) => {
        const resp = await requestUrl({ url });
        return { status: resp.status, text: resp.text };
      },
      readFile: (path: string) => app.vault.adapter.read(path),
      writeFile: (path: string, content: string) => app.vault.adapter.write(path, content),
      exists: (path: string) => app.vault.adapter.exists(path),
      mkdir: (path: string) => app.vault.adapter.mkdir(path),
      // Rejestr skilli pracuje na całym obiekcie; gospodarz magazynu zapisuje tylko klucze, które zmienił.
      ...plugin.settings.legacyHost(),
      notify: (message: string) => { new Notice(message); },
    });
  }
}

// --- Plugin ---

export default class TerminalPlugin extends Plugin {
  agentTracker!: AgentTracker;
  sessionRegistry!: ClaudeSessionRegistry;
  skillRegistry!: SkillRegistry;
  googleStorage: TokenStorageMethod | null = null;
  googleRefreshTimer: RefreshTimerHandle | null = null;
  /** Installs the modularOS app for Mac and fetches mcp-server.js from this version's release. */
  appInstaller: AppInstallController | null = null;
  /** Deep-integration events tailer (claude-events.jsonl) — fs.FSWatcher when active. */
  private eventsWatcher: any = null;
  /** Byte offset of the last consumed event — the tailer only reads appended bytes. */
  private eventsOffset = 0;
  /** Trailing partial line carried between reads (`cat >>` writes aren't line-atomic). */
  private eventsPartial = "";
  /** Set on unload — blocks startEventsTailer if onload's async loadData resolves late. */
  private _unloaded = false;
  private _settings: SettingsStore | null = null;
  /** Jedyny dostęp do data.json: odczyty i zapisy ustawień idą przez magazyn (kolejka, łatki, bez zapisu
   *  po nieudanym odczycie, kopia przy utracie wielu kluczy). */
  get settings(): SettingsStore {
    return (this._settings ??= settingsStoreForPlugin(this, (message) => { new Notice(message); }));
  }
  /** Obsidian: data.json zmieniony z zewnątrz (np. synchronizacja) — magazyn wczytuje go ponownie. */
  onExternalSettingsChange() { void this.settings.reloadFromDisk(); }
  /** R3 S7: próg krótkiej tury dla karty TO REVIEW (ms) — `attentionMinTurnMs` demona; brak odczytu = 60 s. */
  dockMinTurnMs = 60_000;
  /** Tidy model (16.11): how long an unseen TO REVIEW card stays before the panel shows it in STANDBY — the daemon's
   *  `settings.tidy.unseenDoneMs` override when set, otherwise REVIEW_MAX_MS (2 h, the daemon's default). */
  dockReviewMaxMs = REVIEW_MAX_MS;

  getGoogleOAuthConfig(): OAuthConfig {
    return {
      clientId: process.env.GOOGLE_OAUTH_CLIENT_ID || "",
      clientSecret: process.env.GOOGLE_OAUTH_CLIENT_SECRET || "",
      scopes: [...GOOGLE_WORKSPACE_SCOPES],
      mode: "quick-connect",
    };
  }

  getGoogleStorage(): TokenStorageMethod {
    if (!this.googleStorage) {
      const vaultRoot = (this.app.vault.adapter as any).basePath as string;
      const vaultId = (this.app as any).appId ?? "default";
      this.googleStorage = createStorageMethod({ vaultRoot, vaultId });
    }
    return this.googleStorage;
  }

  getMcpSyncOptions() {
    const vaultRoot = (this.app.vault.adapter as any).basePath as string;
    const path = require("path");
    const sourceServerPath = path.join(vaultRoot, this.manifest.dir, "mcp-server.js");
    const config = this.getGoogleOAuthConfig();
    return {
      vaultRoot,
      sourceServerPath,
      clientId: config.clientId,
      clientSecret: config.clientSecret,
      pluginVersion: this.manifest.version,
    };
  }

  /**
   * Sync MCP after a successful connect and check that the tools accept the account. If accountId omitted,
   * reads primary account's tokens (legacy single-account flow). `quiet` leaves the message to the caller.
   */
  async syncMcpOnConnect(
    accountId?: string,
    opts: { quiet?: boolean } = {},
  ): Promise<{ ok: boolean; message?: string }> {
    return confirmGoogleAccount(this.getGoogleStorage(), this.getMcpSyncOptions(), accountId, opts);
  }

  /** What the Google connect commands and modals need from the plugin. */
  googleConnectDeps() {
    return {
      storage: this.getGoogleStorage(),
      quickConnect: {
        clientId: process.env.GOOGLE_OAUTH_CLIENT_ID || "",
        clientSecret: process.env.GOOGLE_OAUTH_CLIENT_SECRET || "",
      },
      confirm: (accountId: string) => this.syncMcpOnConnect(accountId, { quiet: true }),
      onAccountChanged: (accountId: string) => void this.syncMcpOnConnect(accountId),
      onAllDisconnected: () => void this.syncMcpOnDisconnect(),
    };
  }

  /**
   * Sync MCP after a disconnect. accountId required for specific account removal.
   * If omitted, disconnects ALL accounts (full cleanup).
   */
  async syncMcpOnDisconnect(accountId?: string): Promise<void> {
    if (accountId) {
      const { syncOnDisconnect } = await import("./src/google/mcp-config/mcp-sync");
      const result = syncOnDisconnect(accountId, {
        vaultRoot: this.getMcpSyncOptions().vaultRoot,
      });
      if (result.message) new Notice(`Modular Context: ${result.message}`);
      if (!result.ok) console.error("[mc] MCP disconnect cleanup failed:", result.error);
    } else {
      const { syncDisconnectAll } = await import("./src/google/mcp-config/mcp-sync");
      const result = syncDisconnectAll({ vaultRoot: this.getMcpSyncOptions().vaultRoot });
      if (result.message) new Notice(`Modular Context: ${result.message}`);
      if (!result.ok) console.error("[mc] MCP disconnect-all failed:", result.error);
    }
  }

  /** Whether Claude Code tools in this vault accept the account (same lookup as the MCP server). */
  async googleToolsReady(accountId: string): Promise<{ ok: true } | { ok: false; reason: string }> {
    try {
      const { checkToolsReady } = await import("./src/google/mcp-config/mcp-sync");
      const r = checkToolsReady(this.getMcpSyncOptions().vaultRoot, accountId);
      return r.ok ? { ok: true } : { ok: false, reason: r.reason };
    } catch (err) {
      return { ok: false, reason: err instanceof Error ? err.message : "check failed" };
    }
  }

  private googleSignInAgain: ReturnType<typeof signInAgainNotifier> | null = null;

  /** Request to sign in again (once per account per session): the account is in this vault, its tool credentials are not. */
  noticeGoogleSignInAgain(accountIds: string[], opts: { always?: boolean } = {}): void {
    const multi = multiOf(this.getGoogleStorage());
    if (!multi) return;
    this.googleSignInAgain ??= signInAgainNotifier({
      multiStorage: multi,
      quickConnectAvailable: !!(process.env.GOOGLE_OAUTH_CLIENT_ID && process.env.GOOGLE_OAUTH_CLIENT_SECRET),
    });
    void this.googleSignInAgain(accountIds, opts);
  }

  async onload() {
    // Ensure pty-helper.py exists in the plugin directory.
    // BRAT and Obsidian's plugin installer only copy main.js, manifest.json,
    // and styles.css, so we write it ourselves on every load.
    const fs = require("fs");
    const path = require("path");
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    const helperPath = path.join(vaultBase, this.manifest.dir, "pty-helper.py");
    try {
      fs.writeFileSync(helperPath, PTY_HELPER_SOURCE, { mode: 0o755 });
      ptyHelperPath = helperPath;
    } catch (e) {
      console.error("[modular-context] Failed to write pty-helper.py:", e);
      new Notice("Modular Context: Failed to write terminal helper. Check console.");
    }
    renderLogPath = path.join(vaultBase, this.manifest.dir, "render-events.log");
    renderLog("plugin-load", MC_BUILD || `v${this.manifest.version}`);

    // Skill registry — fetches and installs skills from GitHub
    this.skillRegistry = new SkillRegistry(this.app, this);

    // Agent tracker — notifies terminal views to re-render sidebar
    this.agentTracker = new AgentTracker(() => {
      for (const leaf of this.app.workspace.getLeavesOfType(VIEW_TYPE)) {
        (leaf.view as TerminalView).renderSidebarCards();
      }
    }, { minTurnMs: () => this.dockMinTurnMs, reviewMaxMs: () => this.dockReviewMaxMs });
    // R3 S7: próg z ustawień tablicy przy starcie i co 60 s (demon: GET /api/settings; embedded: data.json).
    this.registerInterval(window.setInterval(() => { void this.refreshDockMinTurnMs(); }, 60_000));

    // Claude session registry — mirrors ~/.claude/sessions/ live state so
    // terminal status can be driven by the CLI's own reporting instead of
    // buffer heuristics. onChange applies the fresh statuses immediately
    // (faster than the 5s poll) and re-renders sidebars (same as the tracker).
    this.sessionRegistry = new ClaudeSessionRegistry(() => {
      for (const leaf of this.app.workspace.getLeavesOfType(VIEW_TYPE)) {
        const view = leaf.view as TerminalView;
        view.applyRegistryStatus();
        view.renderSidebarCards();
      }
    });
    this.sessionRegistry.start();

    // Deep-integration hooks (opt-in): resume tailing the events file the
    // vault hooks append to. The settings.json merge happened at toggle time.
    void (async () => {
      const data = await this.settings.read();
      if (data.deepHooks) this.startEventsTailer();
      this.dockMode = data.dockBackend === "daemon" ? "daemon" : "embedded";
      if (data.dockServer) await this.startDock(data.dockPort, { boot: true });
      void this.refreshDockMinTurnMs();
    })();

    this.registerView(VIEW_TYPE, (leaf) => {
      const view = new TerminalView(leaf);
      view.tracker = this.agentTracker;
      view.registry = this.sessionRegistry;
      (view as any).plugin = this;
      return view;
    });

    this.addSettingTab(new MCSettingTab(this.app, this));
    this.appInstaller = new AppInstallController(this);
    this.appInstaller.start();

    this.addCommand({
      id: "open-agent-board",
      name: "Tablica agentów: otwórz w przeglądarce",
      callback: async () => {
        if (await this.startDock()) await require("electron").shell.openExternal(`http://127.0.0.1:${this.dockPort}/`);
      },
    });
    this.addCommand({
      id: "open-agent-board-window",
      name: "Tablica agentów: pływające okienko",
      callback: () => { void this.openDockWindow(); },
    });
    this.addCommand({
      id: "dock-backend-toggle",
      name: "Dock: backend embedded/daemon",
      callback: async () => {
        const next = this.dockMode === "daemon" ? "embedded" : "daemon";
        await this.setDockBackend(next);
        new Notice(`Modular Context: tablica agentów — backend ${next}.`);
      },
    });

    const layoutCmd = (id: string, name: string, layout: string) => {
      this.addCommand({
        id,
        name,
        callback: () => {
          const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
          if (leaves.length === 0) return;
          const view = leaves[0].view as TerminalView;
          // setLayout works the same in inline and fullscreen
          view.setLayout(layout as any);
          view.buildSidebar();
        },
      });
    };
    layoutCmd("layout-single", "Terminal: Single Pane", "single");
    layoutCmd("layout-split-h", "Terminal: Side by Side", "split-h");
    layoutCmd("layout-split-v", "Terminal: Stacked", "split-v");
    layoutCmd("layout-grid", "Terminal: Grid (2x2)", "grid");

    // Register the publisher's signet as custom icon
    addIcon("ros-signet", `<g transform="translate(25,0) scale(1.942)"><path fill="currentColor" d="M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z"/></g>`);

    this.addRibbonIcon("ros-signet", "Modular Context", () => {
      this.toggleTerminalSide();
    });

    this.addCommand({
      id: "open-terminal",
      name: "Open Terminal",
      callback: () => this.toggleTerminalSide(),
    });

    this.addCommand({
      id: "open-terminal-tab",
      name: "Open Terminal in Tab",
      callback: () => this.openTerminalTab(),
    });

    this.addCommand({
      id: "toggle-fullscreen",
      name: "Toggle Fullscreen Terminal",
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length > 0) {
          const view = leaves[0].view as TerminalView;
          view.fullscreenManager?.toggle();
        }
      },
    });

    // Manual escape hatch for blank terminals — no restart, PTYs keep running.
    this.addCommand({
      id: "repaint-terminals",
      name: "Terminal: Repaint All (fix blank text)",
      callback: () => {
        const n = repaintAllTerminals("command");
        new Notice(`Modular Context: repainted ${n} terminal(s)`);
      },
    });

    this.addCommand({
      id: "capture-terminal-output",
      name: "Capture Terminal Output to Note",
      hotkeys: [{ modifiers: ["Mod", "Shift"], key: "s" }],
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length === 0) return;
        const view = leaves[0].view as TerminalView;
        const session = view.activeSession;
        if (!session) return;
        const text = session.captureOutput();
        if (!text.trim()) return;
        new OutputCaptureModal(this.app, text).open();
      },
    });

    this.addCommand({
      id: "add-bookmark",
      name: "Add Terminal Bookmark",
      hotkeys: [{ modifiers: ["Mod", "Shift"], key: "m" }],
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length === 0) return;
        const view = leaves[0].view as TerminalView;
        view.activeSession?.addBookmark();
      },
    });

    this.addCommand({
      id: "next-bookmark",
      name: "Next Terminal Bookmark",
      hotkeys: [{ modifiers: ["Mod", "Shift"], key: "]" }],
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length === 0) return;
        const view = leaves[0].view as TerminalView;
        view.activeSession?.nextBookmark();
      },
    });

    this.addCommand({
      id: "prev-bookmark",
      name: "Previous Terminal Bookmark",
      hotkeys: [{ modifiers: ["Mod", "Shift"], key: "[" }],
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length === 0) return;
        const view = leaves[0].view as TerminalView;
        view.activeSession?.prevBookmark();
      },
    });

    this.addCommand({
      id: "clear-bookmarks",
      name: "Clear Terminal Bookmarks",
      callback: () => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length === 0) return;
        const view = leaves[0].view as TerminalView;
        view.activeSession?.clearBookmarks();
      },
    });

    this.addCommand({
      id: "show-shortcuts",
      name: "Show Terminal Shortcuts",
      callback: () => new ShortcutsModal(this.app).open(),
    });

    // --- Google Workspace commands ---

    for (const command of googleConnectCommands({
      ...this.googleConnectDeps(),
      open: (options) => new ConnectGoogleModal(this.app, options).open(),
    })) {
      this.addCommand(command);
    }

    this.addCommand({
      id: "google-workspace-repair",
      name: "Google Workspace: Repair MCP sidecar (reconcile)",
      callback: async () => {
        const storage = this.getGoogleStorage() as any;
        const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
        if (!multi) {
          new Notice("Google Workspace: no multi-account storage available");
          return;
        }
        const accounts = await multi.listAccounts();
        const primary = await multi.getPrimaryAccountId();
        const { prepareVaultSidecar } = await import("./src/google/mcp-config/mcp-sync");
        const result = await prepareVaultSidecar({
          ...this.getMcpSyncOptions(),
          accounts,
          primary,
          loadTokens: (id) => multi.loadTokens(id),
          updateConfig: "always",
        });
        new Notice(`Modular Context: ${result.message ?? (result.ok ? "reconciled" : "failed")}`);
        if (!result.ok) console.error("[mc] sidecar reconcile failed:", result.error);
        if (result.missing.length > 0) this.noticeGoogleSignInAgain(result.missing, { always: true });
      },
    });

    this.addCommand({
      id: "google-workspace-disconnect",
      name: "Google Workspace: Disconnect all accounts",
      callback: async () => {
        const storage = this.getGoogleStorage() as any;
        const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
        if (multi) {
          const accounts = await multi.listAccounts();
          for (const a of accounts) await multi.removeAccount(a.id).catch(() => undefined);
        } else {
          await this.getGoogleStorage().clearTokens().catch(() => undefined);
        }
        await this.syncMcpOnDisconnect();
        new Notice("All Google Workspace accounts disconnected");
      },
    });

    this.addCommand({
      id: "google-workspace-status",
      name: "Google Workspace: Status",
      callback: async () => {
        const storage = this.getGoogleStorage() as any;
        const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
        if (!multi) {
          new Notice("Google Workspace: not connected");
          return;
        }
        const accounts = await multi.listAccounts();
        if (accounts.length === 0) {
          new Notice("Google Workspace: no accounts connected");
          return;
        }
        const { computeMissingScopes } = await import("@mc/shared");
        const lines: string[] = [`Google Workspace: ${accounts.length} account(s)`];
        for (const a of accounts) {
          const tokens = await multi.loadTokens(a.id).catch(() => null);
          const remainingMin = tokens
            ? Math.max(0, Math.floor((tokens.expiresAt - Date.now()) / 60000))
            : 0;
          const missing = computeMissingScopes(a.scope);
          const scopeStatus = missing.length === 0 ? "ok" : `needs reconnect (missing ${missing.length} scopes)`;
          const primary = a.isPrimary ? " [primary]" : "";
          lines.push(`  • ${a.email}${primary} — expires ~${remainingMin}min, scopes: ${scopeStatus}`);
        }
        new Notice(lines.join("\n"), 15_000);
      },
    });

    this.addCommand({
      id: "google-workspace-show-logs",
      name: "Google Workspace: Show MCP server logs",
      callback: () => {
        const path = require("path");
        const os = require("os");
        const fs = require("fs");
        const logPath = path.join(os.homedir(), ".modular-context", "mcp-google", "logs", "server.log");
        if (!fs.existsSync(logPath)) {
          new Notice("No MCP logs yet. Server runs when Claude Code calls a tool.");
          return;
        }
        const { shell } = require("electron");
        shell.openPath(logPath).catch(() => undefined);
      },
    });

    // Start Google multi-account refresh timer. Refreshes ALL connected accounts
    // and re-syncs sidecar per account on success.
    void (async () => {
      const { startMultiRefreshTimer } = await import("./src/google/tokens/refresh");
      const storage = this.getGoogleStorage() as any;
      const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
      if (!multi) return;
      this.googleRefreshTimer = startMultiRefreshTimer({
        multiStorage: multi,
        config: this.getGoogleOAuthConfig(),
        onTokensUpdated: tokensUpdatedHandler({ syncOptions: () => this.getMcpSyncOptions() }),
      });
    })();

    // Point this vault's tools at its own Google accounts (migrates the older shared account list).
    void (async () => {
      try {
        const storage = this.getGoogleStorage() as any;
        const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
        if (!multi) return;
        const accounts = await multi.listAccounts();
        if (accounts.length === 0) return;
        const { prepareVaultSidecar } = await import("./src/google/mcp-config/mcp-sync");
        const result = await prepareVaultSidecar({
          ...this.getMcpSyncOptions(),
          accounts,
          primary: await multi.getPrimaryAccountId(),
          loadTokens: (id) => multi.loadTokens(id),
          updateConfig: "if-present",
        });
        if (!result.ok) console.error("[mc] Google sidecar preparation failed:", result.error);
        if (result.missing.length > 0) this.noticeGoogleSignInAgain(result.missing);
      } catch (e) {
        console.warn("[mc] Google sidecar preparation failed:", e);
      }
    })();

    // Startup scope coverage check — warn user if any account has outdated scopes.
    void (async () => {
      try {
        const { findAccountsNeedingReconnect } = await import("./src/google/tokens/refresh");
        const storage = this.getGoogleStorage() as any;
        const multi = typeof storage.getMulti === "function" ? storage.getMulti() : null;
        if (!multi) return;
        const needing = await findAccountsNeedingReconnect(multi);
        if (needing.length > 0) {
          const emails = needing.map((n: { email: string }) => n.email).join(", ");
          new Notice(
            `Google Workspace: OAuth scopes upgraded. Reconnect required for: ${emails}. ` +
              `Run "Google Workspace: Reconnect" command.`,
            15_000,
          );
        }
      } catch (e) {
        console.warn("[mc] Scope coverage check failed:", e);
      }
    })();

    // Ensure terminal leaf exists in the right sidebar on startup
    this.app.workspace.onLayoutReady(async () => {
      await this.ensureLeaf();

      // First-run: auto-trigger onboarding
      const data = await this.settings.read();
      if (!data.onboardingComplete) {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length > 0) {
          new OnboardingModal(this.app, leaves[0].view as TerminalView).open();
        }
        await this.settings.patch({ onboardingComplete: true });
      }
    });
  }

  private async ensureLeaf() {
    if (this.app.workspace.getLeavesOfType(VIEW_TYPE).length > 0) return;
    const leaf = this.app.workspace.getRightLeaf(false);
    if (leaf) {
      await leaf.setViewState({ type: VIEW_TYPE, active: true });
      // Expand right sidebar so terminal is visible and properly sized
      this.app.workspace.rightSplit.expand();
      // Delayed fit to ensure the container has been laid out
      setTimeout(() => {
        const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
        if (leaves.length > 0) {
          const view = leaves[0].view as TerminalView;
          view.activeSession?.fit();
        }
      }, 300);
    }
  }

  async toggleTerminalSide() {
    const existing = this.app.workspace.getLeavesOfType(VIEW_TYPE);
    if (existing.length > 0) {
      const leaf = existing[0];
      const isVisible = leaf.view.containerEl.isShown();
      if (isVisible) {
        const parent = leaf.view.containerEl.closest(".workspace-split");
        if (parent && !parent.classList.contains("is-collapsed")) {
          this.app.workspace.rightSplit.collapse();
          return;
        }
      }
      this.app.workspace.revealLeaf(leaf);
      return;
    }
    await this.ensureLeaf();
    const leaves = this.app.workspace.getLeavesOfType(VIEW_TYPE);
    if (leaves.length > 0) {
      this.app.workspace.revealLeaf(leaves[0]);
    }
  }

  async openTerminalTab() {
    const leaf = this.app.workspace.getLeaf("tab");
    await leaf.setViewState({ type: VIEW_TYPE, active: true });
    this.app.workspace.revealLeaf(leaf);
  }

  async onunload() {
    this._unloaded = true;
    // Capture snapshots of any live sessions before detaching leaves.
    // detachLeavesOfType would destroy them and lose tail buffers.
    for (const leaf of this.app.workspace.getLeavesOfType(VIEW_TYPE)) {
      const view = leaf.view as TerminalView;
      try {
        await this.persistSnapshots(
          view.sessions ?? [],
          view.tracker ?? null,
          view.currentRestoreLayout?.(),
        );
      } catch (e) {
        console.error("[mc] persistSnapshots on unload failed:", e);
      }
    }
    this.agentTracker.stop();
    this.sessionRegistry.stop();
    this.stopEventsTailer();
    this.stopDock();
    this.dockHost?.dispose();
    this.googleRefreshTimer?.cancel();
    this.googleRefreshTimer = null;
    this.app.workspace.detachLeavesOfType(VIEW_TYPE);
    this._settings?.close();
  }

  // --- Desk-screen agent board (opt-in) ---
  // A small touch display (e.g. a USB desk dock) shows every agent the way
  // Claude Code's own agent view does — Needs input / Working / Completed —
  // fed by `claude agents --json` plus each session's transcript, merged with
  // this plugin's terminals. A supervisor (judge.ts) reads the whole
  // conversation when an agent finishes, waits or stalls and words the row; it
  // may type a short go-ahead into an Obsidian terminal after a countdown the
  // board can stop. Tapping a card switches to that terminal — here, in
  // Terminal/iTerm, or attached to a background session. Served on 127.0.0.1 only.

  static readonly DOCK_DEFAULT_PORT = DOCK_DEFAULT_PORT;
  /** Rdzeń tablicy (embedded): cała logika wierszy, nadzorcy, nudge, Glauki, wznawiania i ustawień. */
  private dockCore: DockCore | null = null;
  /** Adapter terminali tego pluginu dla rdzenia (embedded wprost, daemon przez DockHostClient). */
  private dockHost: PluginDockHost<TerminalSession, TerminalView, WorkspaceLeaf> | null = null;
  /** Tryb daemon (krok 9): połączenie hosta z dockd przez host.sock. */
  private dockClient: DockHostClient | null = null;
  private dockPathsCache: DockPaths | null = null;
  /** dockBackend z data.json (ustawiany przy ładowaniu i przez setDockBackend). */
  private dockMode: "embedded" | "daemon" = "embedded";
  /** Klucze dock* z data.json dla hello (zasianie settings.json demona). */
  private dockSeed: Record<string, unknown> = {};
  private dockWindow = new DockWindow();
  private dockStarting: { generation: number; promise: Promise<boolean> } | null = null;

  get dockPort(): number | null {
    if (this.dockMode === "daemon") return this.dockClient ? this.dockClient.httpPort ?? this.dockPaths()?.port ?? DOCK_DEFAULT_PORT : null;
    return this.dockCore?.port ?? null;
  }

  /** Ścieżki demona (MC_DOCK_DIR/MC_DOCK_PORT jak w dockd); null = zła konfiguracja env. */
  private dockPaths(): DockPaths | null {
    if (this.dockPathsCache) return this.dockPathsCache;
    try {
      const env = (require("process") as { env: Record<string, string | undefined> }).env;
      this.dockPathsCache = resolveDockPaths({ env });
    } catch (e) {
      console.error("[mc dock] bad dockd configuration:", e);
      return null;
    }
    return this.dockPathsCache;
  }

  /** Taby widoku zmieniły się (przełączenie, przeniesienie, nowa nazwa): fakty dla demona od razu. */
  dockFactsChanged(): void {
    this.dockHost?.notifyChanged();
  }

  /** Host terminali powstaje raz i żyje do wyładowania pluginu (wspólny dla obu backendów). */
  private ensureDockHost(): PluginDockHost<TerminalSession, TerminalView, WorkspaceLeaf> {
    if (this.dockHost) return this.dockHost;
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    this.dockHost = new PluginDockHost<TerminalSession, TerminalView, WorkspaceLeaf>({
      vaultPath: vaultBase,
      leaves: () => this.app.workspace.getLeavesOfType(VIEW_TYPE).map((leaf) => ({ leaf, view: leaf.view as TerminalView })),
      ensureLeaf: () => this.ensureLeaf(),
      revealLeaf: (leaf) => { void this.app.workspace.revealLeaf(leaf); },
      tracker: () => this.agentTracker,
      glyph: (view, glyph) => this.dockGlyph(view, glyph),
      bringAppToFront: (leaf) => this.bringAppToFront(leaf),
      instanceId: TERMINAL_INSTANCE,
    });
    return this.dockHost;
  }

  /** Rdzeń powstaje leniwie i żyje do wyładowania pluginu (archiwum, „widziane", log nudge
   *  przetrwają wyłączenie i włączenie tablicy — jak dawniej pola pluginu). */
  private ensureDockCore(): DockCore {
    if (this.dockCore) return this.dockCore;
    const path = require("path");
    const os = require("os");
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    this.dockCore = new DockCore({
      host: this.ensureDockHost(),
      // data.json pluginu: klucze dock* zostają tam, gdzie były; zapis tylko podanych kluczy.
      persistence: {
        load: () => this.settings.read(),
        save: (fields) => this.settings.patch(fields),
      },
      judgeCacheFile: path.join(vaultBase, this.manifest.dir, "dock-judge.json"),
      sessionStatePath: path.join(os.homedir(), ".modular-context", "dock", "state.json"),
      // Audyt wysyłek do terminali (krok 11): input-YYYY-MM.jsonl, katalog 0700, pliki 0600, bez treści.
      auditDir: path.join(os.homedir(), ".modular-context", "dock", "audit"),
      onStartError: (port, e, { stopped }) => {
        // Jak dawny stopDock() w ścieżce błędu: serwer już działał → zamknij też okno tablicy.
        if (stopped) this.dockWindow.close();
        console.error("[mc dock] cannot start server:", e);
        new Notice(`Modular Context: desk screen server could not start on port ${port}.`);
      },
    });
    return this.dockCore;
  }

  /** Klient hosta dla dockd (tryb daemon); null przy złej konfiguracji MC_DOCK_*. */
  private ensureDockClient(): DockHostClient | null {
    if (this.dockClient) return this.dockClient;
    const paths = this.dockPaths();
    if (!paths) return null;
    const path = require("path");
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    this.dockClient = new DockHostClient({
      host: this.ensureDockHost(),
      paths,
      pluginDir: path.join(vaultBase, this.manifest.dir),
      seed: () => this.dockSeed,
      notice: (message) => new Notice(message),
    });
    return this.dockClient;
  }

  /** opts.stopOnFail: tylko przełącznik w ustawieniach (zapisuje dockServer=false przy porażce). */
  async startDock(port?: number, opts: { boot?: boolean; stopOnFail?: boolean } = {}): Promise<boolean> {
    if (this._unloaded) return false;
    if (this.dockMode === "daemon") return this.startDockClient(opts.boot === true, opts.stopOnFail === true);
    const core = this.ensureDockCore();
    if (core.running) return true;
    const generation = core.generation;
    const existing = this.dockStarting;
    if (existing) {
      if (existing.generation === generation) return existing.promise;
      // An earlier generation may still be binding its port. Let it close the
      // cancelled handle before attempting a restart.
      await existing.promise;
      if (generation !== core.generation || this._unloaded) return false;
      return this.startDock(port);
    }
    const entry = { generation, promise: this.guardedCoreStart(core, generation, port) };
    this.dockStarting = entry;
    try { return await entry.promise; }
    finally { if (this.dockStarting === entry) this.dockStarting = null; }
  }

  /** Embedded nie startuje obok żywego dockd: oba pisałyby state.json i rejestr sesji.
   *  Bez demona (brak locka) zachowanie jak dawniej — od razu core.start(). */
  private async guardedCoreStart(core: DockCore, generation: number, port?: number): Promise<boolean> {
    const paths = this.dockPaths();
    const holder = paths ? await liveDockdLock(paths.lock).catch(() => null) : null;
    if (holder) {
      new Notice(`Modular Context: działa demon tablicy dockd (pid ${holder.pid}). Przełącz „Dock: backend daemon” albo wyłącz demona (dockd uninstall).`);
      return false;
    }
    if (generation !== core.generation || this._unloaded) return false;
    return core.start(port);
  }

  /** Tryb daemon: podłącz host do dockd. Przy starcie pluginu bez czekania na tablicę (demon może
   *  wstać później — klient sam się połączy); z UI: czekamy do 3 s na /api/health demona. Przy
   *  porażce klient dalej próbuje (backoff 1→30 s); zatrzymuje go tylko stopOnFail, czyli
   *  przełącznik w ustawieniach, który jednocześnie zapisuje dockServer=false. */
  private async startDockClient(boot: boolean, stopOnFail: boolean): Promise<boolean> {
    const client = this.ensureDockClient();
    if (!client) {
      new Notice("Modular Context: zła konfiguracja demona tablicy (MC_DOCK_DIR / MC_DOCK_PORT).");
      return false;
    }
    this.dockSeed = this.pickDockSeed(await this.settings.read());
    if (boot) { client.start(); return true; }
    return startAndAwaitDaemon(client, {
      health: (port) => dockHttp.health(port, 1500),
      port: () => client.httpPort ?? this.dockPaths()?.port ?? DOCK_DEFAULT_PORT,
      stopOnFail,
      cancelled: () => this._unloaded,
      notice: (message) => new Notice(message),
    });
  }

  /** Klucze dock* z data.json, które demon przyjmuje w hello (bez dockServer/dockPort/dockBackend). */
  private pickDockSeed(data: Record<string, any>): Record<string, unknown> {
    const keys = ["dockAmbientAfterMs", "dockFluxAmbient", "dockTheme", "dockAccent", "dockTone", "dockWatermark",
      "dockCompanion", "dockPet", "dockList", "dockLaneWindow", "dockClock", "dockJudge", "dockNudges", "dockNotify"];
    const out: Record<string, unknown> = {};
    for (const k of keys) if (data[k] !== undefined) out[k] = data[k];
    return out;
  }

  stopDock() {
    this.dockCore?.stop();
    this.dockClient?.stop();
    this.dockWindow.close();
  }

  /** Przełączenie backendu tablicy. Przy włączonej tablicy: embedded→daemon zatrzymuje rdzeń
   *  (oczekujące decyzje dostają {}) i podłącza host do demona; daemon→embedded odwrotnie. */
  async setDockBackend(next: "embedded" | "daemon"): Promise<void> {
    await this.settings.patch({ dockBackend: next });
    const data = await this.settings.read();
    const prev = this.dockMode;
    this.dockMode = next;
    if (prev === next || !data.dockServer || this._unloaded) return;
    if (next === "daemon") {
      this.dockCore?.stop();
      this.dockWindow.close();
      await this.startDock();
    } else {
      this.dockClient?.stop();
      this.dockWindow.close();
      await this.startDock(data.dockPort);
    }
  }

  async openDockWindow() {
    if (!(await this.startDock())) return;
    if (!(await this.dockWindow.open(this.dockPort!))) {
      new Notice("Pływające okno jest niedostępne w tej wersji Obsidiana. Tablicę można otworzyć w przeglądarce.");
    }
  }

  async setDockMaster(patch: Partial<DockMasterSettings>): Promise<DockMasterSettings> {
    if (this.dockMode !== "daemon") return this.ensureDockCore().setMaster(patch);
    const r = await dockHttp.post(this.dockPort ?? DOCK_DEFAULT_PORT, "/api/master", patch);
    if (r?.status !== 200 || !r.json?.master) {
      new Notice("Modular Context: demon tablicy nie odpowiada.");
      return readDockMaster(await this.settings.read());
    }
    const master = r.json.master as DockMasterSettings;
    await this.settings.patch({ dockJudge: master.judge, dockNudges: master.nudges });
    return master;
  }

  async setDockSettings(patch: DockSettingsPatch): Promise<DockBoardSettings> {
    if (this.dockMode !== "daemon") return this.ensureDockCore().setSettings(patch);
    const r = await dockHttp.post(this.dockPort ?? DOCK_DEFAULT_PORT, "/api/settings", patch);
    if (r?.status !== 200 || !r.json?.settings) {
      new Notice("Modular Context: demon tablicy nie odpowiada.");
      return readDockSettings(await this.settings.read());
    }
    const settings = r.json.settings as DockBoardSettings;
    await this.settings.patch(dockSettingsToData(settings));
    return settings;
  }

  /** R3 S7: `attentionMinTurnMs` dla AgentTrackera (TO REVIEW tylko po turze ≥ progu). Demon: GET /api/settings;
   *  embedded: `data.dockAttentionMinTurnMs`; brak / zła wartość = 60 000 (0 = reguła wyłączona). */
  async refreshDockMinTurnMs(): Promise<void> {
    const valid = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= 30 * 60_000;
    try {
      if (this.dockMode === "daemon") {
        const r = await dockHttp.get(this.dockPort ?? this.dockPaths()?.port ?? DOCK_DEFAULT_PORT, "/api/settings", 1500);
        const v = r?.status === 200 ? r.json?.settings?.attentionMinTurnMs : undefined;
        if (valid(v)) this.dockMinTurnMs = v;
        const rv = r?.status === 200 ? r.json?.settings?.tidy?.unseenDoneMs : undefined;
        this.dockReviewMaxMs = typeof rv === "number" && Number.isInteger(rv) && rv >= 60_000 ? rv : REVIEW_MAX_MS;
        return;
      }
      const v = (await this.settings.read()).dockAttentionMinTurnMs;
      this.dockMinTurnMs = valid(v) ? v : 60_000;
    } catch { /* zostaje ostatnia wartość */ }
  }

  /** Tryb daemon: GET /api/settings → klucze dock* w data.json (zakładka ustawień i przyszły seed).
   *  true = coś się zmieniło (zakładka renderuje się ponownie). */
  async syncDockSettingsFromDaemon(): Promise<boolean> {
    if (this.dockMode !== "daemon") return false;
    const r = await dockHttp.get(this.dockPort ?? this.dockPaths()?.port ?? DOCK_DEFAULT_PORT, "/api/settings", 1500);
    if (r?.status !== 200 || !r.json?.settings || !r.json?.master) return false;
    const fields: Record<string, unknown> = { ...dockSettingsToData(r.json.settings), dockJudge: r.json.master.judge === true, dockNudges: r.json.master.nudges === true };
    let changed = false;
    await this.settings.update((data) => {
      const next = { ...data, ...fields };
      const keys = Object.keys(this.pickDockSeed(next));
      if (keys.every((k) => JSON.stringify(data[k]) === JSON.stringify((next as Record<string, unknown>)[k]))) return;
      changed = true;
      return fields;
    });
    return changed;
  }

  private dockGlyph(view: TerminalView, glyph: string): string {
    if (glyph.startsWith("skill:")) {
      return getIcon(view.getSkillIcon(glyph.slice(6)))?.outerHTML ?? SESSION_GLYPHS[0].svg;
    }
    return (SESSION_GLYPHS.find((g) => g.id === glyph) ?? SESSION_GLYPHS[0]).svg;
  }

  /** Okno Obsidiana na pierwszy plan (fokus z tablicy i z widgetu przy wcięciu, UX1 P1). Samo `win.focus()` na macOS
   *  nie aktywuje aplikacji, gdy na wierzchu jest inna — stąd `app.focus({ steal: true })`. KLIK (16.11): terminal
   *  w oknie wyskakującym (popout) — po aktywacji fokus dostaje okno tego liścia, nie główne. Zminimalizowane główne
   *  okno wraca (`restore`), `show()` + aktywacja przenosi na pulpit z oknem (macOS przełącza Spaces). */
  private bringAppToFront(leaf?: WorkspaceLeaf) {
    try {
      const remote = require("electron")?.remote;
      const win = remote?.getCurrentWindow?.();
      if (win) {
        const leafWin: Window | null = (leaf?.view?.containerEl as HTMLElement | undefined)?.ownerDocument?.defaultView ?? null;
        const popout = !!leafWin && leafWin !== window;
        if (!popout) {
          if (win.isMinimized?.()) win.restore();
          win.show?.();
        }
        try { remote?.app?.focus?.({ steal: true }); } catch {}
        if (popout) { try { leafWin!.focus(); } catch {} } else win.focus?.();
        return;
      }
    } catch {}
    if (require("os").platform() === "darwin") {
      try {
        require("child_process").execFile("open", ["-a", "Obsidian"]);
      } catch {}
    }
  }

  // --- Deep integration hooks (opt-in, experimental) ---
  // The vault's .claude/settings.json gets Stop + Notification hooks whose
  // command appends the hook's stdin JSON to claude-events.jsonl in the plugin
  // dir. The tailer below turns those events into instant status transitions —
  // faster than the sessions-registry poll. Merge is surgical: existing hook
  // entries are never touched, disable removes exactly our command string.

  /** Absolute path to the events file the hooks append to. */
  private claudeEventsPath(): string {
    const path = require("path");
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    return path.join(vaultBase, this.manifest.dir, "claude-events.jsonl");
  }

  /** The exact hook command we install — also the removal matcher on disable. */
  private deepHookCommand(): string {
    return `cat >> "${this.claudeEventsPath()}"`;
  }

  /** Absolute path to the vault's Claude Code settings file. */
  private vaultClaudeSettingsPath(): string {
    const path = require("path");
    const vaultBase = (this.app.vault.adapter as any).basePath as string;
    return path.join(vaultBase, ".claude", "settings.json");
  }

  /** Enable deep hooks: merge Stop + Notification entries into the vault's
   *  .claude/settings.json (never clobbering existing hooks) and start the
   *  tailer. Returns false — with a Notice — when the file can't be edited
   *  safely (unparseable JSON, unexpected shapes). */
  enableDeepHooks(): boolean {
    const fs = require("fs");
    const path = require("path");
    const file = this.vaultClaudeSettingsPath();
    const cmd = this.deepHookCommand();
    let settings: any = {};
    try {
      if (fs.existsSync(file)) settings = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch {
      new Notice("Modular Context: .claude/settings.json is not valid JSON — hooks not installed.");
      return false;
    }
    if (settings === null || typeof settings !== "object" || Array.isArray(settings)) {
      new Notice("Modular Context: unexpected .claude/settings.json shape — hooks not installed.");
      return false;
    }
    if (settings.hooks == null) settings.hooks = {};
    if (typeof settings.hooks !== "object" || Array.isArray(settings.hooks)) {
      new Notice("Modular Context: unexpected hooks shape in .claude/settings.json — hooks not installed.");
      return false;
    }
    for (const event of ["Stop", "Notification"]) {
      if (settings.hooks[event] == null) settings.hooks[event] = [];
      const groups = settings.hooks[event];
      if (!Array.isArray(groups)) {
        new Notice(`Modular Context: unexpected ${event} hooks shape — hooks not installed.`);
        return false;
      }
      const present = groups.some((g: any) =>
        Array.isArray(g?.hooks) && g.hooks.some((h: any) => h?.command === cmd));
      if (!present) groups.push({ hooks: [{ type: "command", command: cmd }] });
    }
    try {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, JSON.stringify(settings, null, 2) + "\n");
    } catch (e) {
      console.error("[mc] failed to write .claude/settings.json:", e);
      new Notice("Modular Context: failed to write .claude/settings.json — hooks not installed.");
      return false;
    }
    this.startEventsTailer();
    return true;
  }

  /** Disable deep hooks: stop the tailer and remove exactly the entries we
   *  added (matched by command string) from Stop + Notification. */
  disableDeepHooks(): boolean {
    this.stopEventsTailer();
    const fs = require("fs");
    const file = this.vaultClaudeSettingsPath();
    const cmd = this.deepHookCommand();
    let settings: any;
    try {
      if (!fs.existsSync(file)) return true; // nothing to remove
      settings = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch {
      new Notice("Modular Context: .claude/settings.json is not valid JSON — remove the plugin hooks manually.");
      return false;
    }
    const hooks = settings?.hooks;
    if (hooks == null || typeof hooks !== "object") return true;
    for (const event of ["Stop", "Notification"]) {
      const groups = hooks[event];
      if (!Array.isArray(groups)) continue;
      hooks[event] = groups
        .map((g: any) => {
          if (!Array.isArray(g?.hooks)) return g; // not ours — untouched
          return { ...g, hooks: g.hooks.filter((h: any) => h?.command !== cmd) };
        })
        // Drop groups our removal emptied; foreign groups keep their entries.
        .filter((g: any) => !Array.isArray(g?.hooks) || g.hooks.length > 0);
      if (hooks[event].length === 0) delete hooks[event];
    }
    try {
      fs.writeFileSync(file, JSON.stringify(settings, null, 2) + "\n");
    } catch (e) {
      console.error("[mc] failed to write .claude/settings.json:", e);
      new Notice("Modular Context: failed to update .claude/settings.json — remove the plugin hooks manually.");
      return false;
    }
    return true;
  }

  /** Start tailing claude-events.jsonl. Watches the plugin dir (the file may
   *  not exist yet and truncation replaces the inode) and starts at EOF so
   *  stale events from previous runs never flip live sessions. */
  startEventsTailer() {
    if (this.eventsWatcher || this._unloaded) return; // _unloaded: onload's async loadData may resolve after onunload
    const fs = require("fs");
    const path = require("path");
    const file = this.claudeEventsPath();
    try { this.eventsOffset = fs.statSync(file).size; } catch { this.eventsOffset = 0; }
    this.eventsPartial = "";
    try {
      this.eventsWatcher = fs.watch(path.dirname(file), (_ev: string, filename: string | null) => {
        if (filename && filename !== path.basename(file)) return;
        this.consumeEventsFile();
      });
    } catch (e) {
      console.warn("[mc] events tailer failed to start:", e);
      this.eventsWatcher = null;
    }
  }

  stopEventsTailer() {
    try { this.eventsWatcher?.close(); } catch {}
    this.eventsWatcher = null;
    this.eventsPartial = "";
  }

  /** Read bytes appended since the last consume and dispatch Stop/Notification
   *  events to the views. Defensive throughout — the file is written by `cat`
   *  from hook stdin, so lines can be partial, interleaved, or malformed. */
  private consumeEventsFile() {
    const fs = require("fs");
    const file = this.claudeEventsPath();
    let size: number;
    try { size = fs.statSync(file).size; } catch { return; } // deleted — next append recreates it
    if (size < this.eventsOffset) {
      // Truncated (by us below or externally) — restart from the top
      this.eventsOffset = 0;
      this.eventsPartial = "";
    }
    if (size === this.eventsOffset) return;
    let chunk: string;
    try {
      const buf = Buffer.alloc(size - this.eventsOffset);
      const fd = fs.openSync(file, "r");
      try { fs.readSync(fd, buf, 0, buf.length, this.eventsOffset); } finally { fs.closeSync(fd); }
      chunk = buf.toString("utf8");
    } catch { return; }
    this.eventsOffset = size;
    const lines = (this.eventsPartial + chunk).split("\n");
    this.eventsPartial = lines.pop() ?? "";
    for (const line of lines) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      let entry: any;
      try { entry = JSON.parse(trimmed); } catch { continue; } // partial/garbled line
      const sid = typeof entry?.session_id === "string"
        ? entry.session_id
        : (typeof entry?.sessionId === "string" ? entry.sessionId : null);
      const event = entry?.hook_event_name;
      if (!sid || (event !== "Stop" && event !== "Notification")) continue;
      for (const leaf of this.app.workspace.getLeavesOfType(VIEW_TYPE)) {
        (leaf.view as TerminalView).applyHookEvent(sid, event);
      }
    }
    // Cap the append-only file at 1MB — we are its only consumer. Re-stat
    // first: hooks may have appended since our read, and truncating would
    // drop those events unread. If it grew, skip — the next watch event
    // consumes the new bytes and retries the cap.
    if (size > 1024 * 1024) {
      try {
        if (fs.statSync(file).size === this.eventsOffset) {
          fs.truncateSync(file, 0);
          this.eventsOffset = 0;
          this.eventsPartial = "";
        }
      } catch {}
    }
  }

  // --- Session snapshot persistence (smart restore picker) ---

  /** Persist snapshots of all live sessions to plugin saveData.
   *  Merges with existing archived snapshots so user's "skipped" history
   *  is preserved across restarts. */
  async persistSnapshots(
    sessions: TerminalSession[],
    tracker: AgentTracker | null,
    layout?: RestoreLayout,
  ) {
    // Ustawienia jeszcze nieczytelne: migawki nie czekają w kolejce (następna przyjdzie za 30 s, a zamykanie
    // widoku i wyładowanie wtyczki nie może na nie wisieć).
    if (!this.settings.loaded) return;
    const fresh: SessionSnapshot[] = [];
    // Capture fresh snapshots for live sessions
    for (const session of sessions) {
      try {
        fresh.push(session.captureSnapshot(tracker));
      } catch (e) {
        console.warn(`[mc] captureSnapshot failed for session ${session.id}:`, e);
      }
    }
    await this.settings.update((data) => {
      const prev: RestoreState = data.restoreState ?? emptyRestoreState();
      // Keep existing archived snapshots (user marked them "don't restore")
      const archived = prev.snapshots.filter((s) => s.archived);
      // Deduplicate: if a live session's id matches an archived one, live wins
      const freshIds = new Set(fresh.map((s) => s.id));
      const merged = [...fresh, ...archived.filter((s) => !freshIds.has(s.id))];
      const nextState: RestoreState = {
        version: RESTORE_STATE_VERSION,
        snapshots: merged,
        layout: layout ?? prev.layout,
      };
      return { restoreState: nextState };
    });
  }

  /** Load snapshots from plugin saveData. Returns empty state if none exist. */
  async loadSnapshots(): Promise<RestoreState> {
    const data = await this.settings.read();
    const raw = data.restoreState;
    if (!raw || raw.version !== RESTORE_STATE_VERSION || !Array.isArray(raw.snapshots)) {
      return emptyRestoreState();
    }
    return raw as RestoreState;
  }

  /** Update snapshot archived flag for a set of ids. Used by picker "Skip". */
  async setSnapshotsArchived(updates: Array<{ id: number; archived: boolean }>) {
    await this.settings.update((data) => {
      const state: RestoreState = data.restoreState ?? emptyRestoreState();
      const byId = new Map(updates.map((u) => [u.id, u.archived]));
      state.snapshots = state.snapshots.map((s) =>
        byId.has(s.id) ? { ...s, archived: byId.get(s.id)! } : s,
      );
      return { restoreState: state };
    });
  }

  /** Remove snapshots matching given ids. Used when picker materializes them. */
  async removeSnapshots(ids: number[]) {
    await this.settings.update((data) => {
      const state: RestoreState = data.restoreState ?? emptyRestoreState();
      const toRemove = new Set(ids);
      state.snapshots = state.snapshots.filter((s) => !toRemove.has(s.id));
      return { restoreState: state };
    });
  }
}
