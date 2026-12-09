/** Mini-sekcja TRANSCRIPTS pod SKILLS.
 *
 *  Domyślnie zwinięta: jedna linia nagłówka z liczbą nieprzetworzonych i ⟳. Rozwinięta: najnowsze 3,
 *  reszta pod „show N more”. Wiersz = kropka (żółta: nieprzetworzony, zielona: przetworzony) + tytuł
 *  (pogrubiony, dopóki nieotwarty) + data. Tylko transkrypty ze źródłem z ustawienia „Transcripts: sources”
 *  (puste = każdy z linią `**Source:**`; reguły: transcripts-backlog.ts).
 *  Klik (jak w Finderze) zaznacza i od razu wstawia ścieżkę w apostrofach do aktywnego terminala, bez
 *  Entera; dwuklik otwiera plik w nowej karcie głównego obszaru edytora i nie zmienia zaznaczenia.
 *  Plik ściąga się z origin/master dopiero przy kliku/dwukliku (reguły: transcripts-backlog.ts).
 *  ⟳ = git fetch + lista, nic w drzewie. Zero automatycznego odświeżania: przy starcie tylko odczyt
 *  listy z ostatniego fetcha (bez sieci). */
import { Menu, Notice, setIcon, TFile, type App } from "obsidian";
import {
  BACKLOG_DIR, addOpened, countNew, formatClock, formatDay, lastFetchAt, nodeBacklogFs, nodeGitRunner,
  normalizeOpened, normalizeSources, panelRows, resolveEntryFile, scanBacklog,
  type BacklogDeps, type BacklogEntry, type BacklogReport,
} from "./transcripts-backlog";

/** Ile wierszy widać po rozwinięciu, zanim pojawi się „show N more”. */
export const TX_VISIBLE = 3;

export type TxPhase = "idle" | "checking" | "done" | "offline" | "error";

export interface TranscriptsHost {
  app: App;
  /** Wstawia ścieżki absolutne do aktywnego terminala (bez Entera); false, gdy nie ma terminala. */
  insertIntoTerminal(absPaths: string[]): boolean;
  loadOpened(): Promise<unknown>;
  saveOpened(list: string[]): Promise<void>;
  /** `transcriptSources` z data.json (napis z przecinkami); brak = lista domyślna. */
  loadSources?(): Promise<unknown>;
}

export class TranscriptsPanel {
  report: BacklogReport | null = null;
  phase: TxPhase = "idle";
  /** Wynik ostatniego ⟳: ile przybyło i kiedy. */
  lastNew = 0;
  lastCheckAt: number | null = null;
  /** mtime FETCH_HEAD (lista „z”), znany także bez ⟳. */
  fetchedAt: number | null = null;
  error: string | null = null;
  /** Vault ma backlog (lokalnie albo w origin/master); inaczej sekcja się nie pokazuje. */
  available = false;
  expanded = false;
  showAll = false;
  /** Zaznaczenie po ścieżce w repo; przeżywa przebudowę panelu (pole widoku, nie DOM). */
  selected = new Set<string>();
  /** „Otwarte” = blob otwarty w edytorze (data.json `transcriptsOpened`). */
  opened: string[] = [];
  private busy = new Set<string>();
  private el: HTMLElement | null = null;
  private deps: BacklogDeps | null = null;
  private hashCache: NonNullable<BacklogDeps["cache"]> = new Map();

  constructor(private host: TranscriptsHost) {}

  private vaultPath(): string | null {
    return ((this.host.app.vault.adapter as any)?.basePath as string | undefined) ?? null;
  }

  /** Lista źródeł z ustawień przy każdym skanie (zmiana w ustawieniach działa od następnego ⟳). */
  private async sources(): Promise<string[]> {
    try { return normalizeSources(await this.host.loadSources?.()); } catch { return normalizeSources(undefined); }
  }

  private getDeps(): BacklogDeps | null {
    if (this.deps) return this.deps;
    const vault = this.vaultPath();
    if (!vault) return null;
    this.deps = { git: nodeGitRunner(vault), fs: nodeBacklogFs(vault), cache: this.hashCache };
    return this.deps;
  }

  mount(parent: HTMLElement): void {
    this.el = parent.createDiv({ cls: "mc-sidebar-section mc-tx-section" });
    this.render();
  }

  /** Start widoku: odczyt listy z ostatniego fetcha (bez sieci) i zbioru otwartych. */
  async loadInitial(): Promise<void> {
    try { this.opened = normalizeOpened(await this.host.loadOpened()); } catch { /* domyślnie pusto */ }
    const deps = this.getDeps();
    if (!deps) return;
    this.available = await deps.fs.lexists(BACKLOG_DIR);
    try {
      this.report = await scanBacklog(deps, { fetch: false, sources: await this.sources() });
      this.available = true;
    } catch { /* brak origin/master: lista po pierwszym ⟳ */ }
    this.fetchedAt = await lastFetchAt(deps);
    this.render();
  }

  /** ⟳: git fetch origin master + lista z origin/master. Niczego nie zapisuje w drzewie. */
  async refresh(): Promise<void> {
    const deps = this.getDeps();
    if (!deps || this.phase === "checking") return;
    this.phase = "checking";
    this.error = null;
    this.render();
    const prev = this.report;
    try {
      const r = await scanBacklog(deps, { fetch: true, sources: await this.sources() });
      this.report = r;
      this.available = true;
      this.fetchedAt = await lastFetchAt(deps);
      if (r.fetch?.ok) {
        this.phase = "done";
        this.lastNew = countNew(prev, r);
        this.lastCheckAt = Date.now();
      } else {
        this.phase = "offline";
        this.error = r.fetch?.error ?? null;
      }
    } catch (e) {
      this.phase = "error";
      this.error = e instanceof Error ? e.message : String(e);
    }
    this.render();
  }

  rows(): BacklogEntry[] {
    return panelRows(this.report);
  }

  unprocessedCount(): number {
    return this.rows().filter((e) => !e.processed).length;
  }

  statusText(): { text: string; cls: string; title: string } {
    const from = this.fetchedAt ? formatClock(this.fetchedAt) : null;
    switch (this.phase) {
      case "checking":
        return { text: "checking GitHub…", cls: "", title: "git fetch origin master" };
      case "done":
        return {
          text: `${this.lastNew > 0 ? `+${this.lastNew} new` : "no new"} · ${formatClock(this.lastCheckAt ?? Date.now())}`,
          cls: "", title: "Checked GitHub (origin/master). Nothing was written to the vault.",
        };
      case "offline":
        return {
          text: from ? `offline · list from ${from}` : "offline", cls: "is-offline",
          title: `GitHub unreachable${from ? ` — list from ${from}` : ""}${this.error ? `\n${this.error}` : ""}`,
        };
      case "error":
        return { text: "error", cls: "is-offline", title: this.error ?? "" };
      default:
        return { text: "", cls: "", title: from ? `List from last fetch ${from}` : "Not checked yet" };
    }
  }

  render(): void {
    const el = this.el;
    if (!el) return;
    el.empty();
    el.toggleClass("is-hidden", !this.available);
    el.toggleClass("is-expanded", this.expanded);

    const header = el.createDiv({ cls: "mc-sidebar-section-header mc-tx-header" });
    const left = header.createDiv({ cls: "mc-tx-head-left" });
    left.createSpan({ text: "Transcripts" });
    if (this.report) {
      const n = this.unprocessedCount();
      const count = left.createSpan({ cls: "mc-tx-count", text: String(n) });
      count.toggleClass("is-zero", n === 0);
      count.title = `${n} not processed yet`;
    }
    const right = header.createDiv({ cls: "mc-tx-head-right" });
    const st = this.statusText();
    const refresh = right.createDiv({ cls: "mc-tx-refresh" });
    setIcon(refresh, "refresh-cw");
    refresh.toggleClass("is-spinning", this.phase === "checking");
    refresh.title = st.title ? `Check GitHub for new transcripts\n${st.title}` : "Check GitHub for new transcripts";
    refresh.addEventListener("click", (e) => {
      e.stopPropagation();
      void this.refresh();
    });
    const chev = right.createDiv({ cls: "mc-tx-chevron" });
    setIcon(chev, this.expanded ? "chevron-down" : "chevron-right");
    header.addEventListener("click", () => {
      this.expanded = !this.expanded;
      this.render();
    });
    // Stan ⟳ (w trakcie / po / bez sieci) w cienkiej linii pod nagłówkiem — tylko po kliknięciu ⟳,
    // więc nieruszana sekcja zostaje jedną linią.
    if (st.text) {
      const s = el.createDiv({ cls: "mc-tx-status", text: st.text });
      if (st.cls) s.addClass(st.cls);
      s.title = st.title;
    }

    if (!this.expanded) return;
    const rows = this.rows();
    if (!rows.length) {
      el.createDiv({ cls: "mc-tx-empty", text: this.report ? "No transcripts in backlog" : "Press ⟳ to check GitHub" });
      return;
    }
    const list = el.createDiv({ cls: "mc-tx-list" });
    const shown = this.showAll ? rows : rows.slice(0, TX_VISIBLE);
    for (const e of shown) this.renderRow(list, e);
    if (rows.length > TX_VISIBLE) {
      const more = el.createDiv({ cls: "mc-sidebar-hidden-toggle mc-tx-more" });
      more.setText(this.showAll ? "show less" : `show ${rows.length - TX_VISIBLE} more`);
      more.addEventListener("click", () => {
        this.showAll = !this.showAll;
        this.render();
      });
    }
  }

  /** Zaznaczenie, pogrubienie i „w trakcie” bez przebudowy wierszy (przebudowa między klikami zerwałaby dwuklik). */
  syncRows(): void {
    if (!this.el) return;
    const byPath = new Map(this.rows().map((e) => [e.path, e]));
    this.el.querySelectorAll<HTMLElement>(".mc-tx-row").forEach((row) => {
      const e = byPath.get(row.dataset.path ?? "");
      if (e) this.applyRowState(row, e);
    });
  }

  private applyRowState(row: HTMLElement, e: BacklogEntry): void {
    row.toggleClass("is-selected", this.selected.has(e.path));
    row.toggleClass("is-unopened", !this.opened.includes(e.blob));
    row.toggleClass("is-busy", this.busy.has(e.path));
  }

  private renderRow(list: HTMLElement, e: BacklogEntry): void {
    const row = list.createDiv({ cls: "mc-tx-row" });
    row.dataset.path = e.path;
    this.applyRowState(row, e);
    const dot = row.createSpan({ cls: `mc-tx-dot ${e.processed ? "is-done" : "is-new"}` });
    dot.setAttr?.("aria-label", e.processed ? "processed" : "not processed");
    row.createSpan({ cls: "mc-tx-name", text: e.title });
    row.createSpan({ cls: "mc-tx-date", text: formatDay(e.day) });
    const lines = [e.title, [e.dateRaw ?? e.day, e.duration].filter(Boolean).join(" · ")];
    lines.push(e.processed ? `Processed → ${e.processedAs}` : "Not processed yet (/process-transcripts)");
    lines.push("Click: insert path into terminal · Double-click: open");
    row.title = lines.filter(Boolean).join("\n");

    row.addEventListener("click", (ev: MouseEvent) => {
      if (ev.detail > 1) return; // drugi klik dwukliku nie zmienia zaznaczenia
      const additive = ev.metaKey || ev.ctrlKey || ev.shiftKey;
      const was = this.selected.has(e.path);
      if (additive) {
        if (was) this.selected.delete(e.path);
        else this.selected.add(e.path);
      } else {
        this.selected = new Set([e.path]);
      }
      this.syncRows();
      if (!was && this.selected.has(e.path)) void this.insert(e);
    });
    row.addEventListener("dblclick", (ev: MouseEvent) => {
      ev.preventDefault();
      void this.open(e);
    });
    row.addEventListener("contextmenu", (ev: MouseEvent) => {
      ev.preventDefault();
      const menu = new Menu();
      menu.addItem((i: any) => i.setTitle("Insert path in terminal").setIcon("terminal").onClick(() => void this.insert(e)));
      menu.addItem((i: any) => i.setTitle("Open in new tab").setIcon("file-text").onClick(() => void this.open(e)));
      menu.showAtMouseEvent(ev);
    });
  }

  /** Plik na dysku dla wiersza (ściąga z origin/master, nigdy nie nadpisuje); ścieżka względna. */
  private async fileFor(e: BacklogEntry): Promise<string | null> {
    const deps = this.getDeps();
    if (!deps || !this.report) return null;
    this.busy.add(e.path);
    this.syncRows();
    try {
      const { rel } = await resolveEntryFile(deps, this.report.commit, e);
      if (rel === e.path) { e.local = true; e.localSame = e.localSame ?? true; }
      return rel;
    } catch (err) {
      new Notice(`Transcripts: ${err instanceof Error ? err.message : String(err)}`);
      return null;
    } finally {
      this.busy.delete(e.path);
      this.syncRows();
    }
  }

  /** Klik: ścieżka w apostrofach do aktywnego terminala, bez Entera (jak przeciągnięcie pliku). */
  async insert(e: BacklogEntry): Promise<void> {
    const rel = await this.fileFor(e);
    const vault = this.vaultPath();
    if (!rel || !vault) return;
    const abs = vault.replace(/\/+$/, "") + "/" + rel;
    if (!this.host.insertIntoTerminal([abs])) new Notice("No open terminal to insert the path into.");
  }

  /** Dwuklik: nowa karta w głównym obszarze edytora (getLeaf("tab")), nie podmienia karty terminala. */
  async open(e: BacklogEntry): Promise<void> {
    const rel = await this.fileFor(e);
    if (!rel) return;
    const ws: any = this.host.app.workspace;
    const file = await this.waitForFile(rel);
    let leaf: any = ws.getLeaf("tab");
    if (ws.rootSplit && typeof leaf?.getRoot === "function" && leaf.getRoot() !== ws.rootSplit) {
      // Aktywny liść w panelu bocznym: karta ma powstać w obszarze głównym, nie obok terminala.
      leaf.detach?.();
      const recent = ws.getMostRecentLeaf?.(ws.rootSplit);
      if (recent) ws.setActiveLeaf?.(recent, { focus: false });
      leaf = ws.getLeaf("tab");
    }
    if (file) await leaf.openFile(file, { active: true });
    else await ws.openLinkText(rel, "", "tab");
    this.markOpened(e);
  }

  /** Obsidian indeksuje nowo zapisany plik z opóźnieniem. */
  private async waitForFile(rel: string): Promise<TFile | null> {
    const vault: any = this.host.app.vault;
    for (let i = 0; i < 30; i++) {
      const f = vault.getAbstractFileByPath?.(rel);
      if (f instanceof TFile) return f;
      await new Promise((r) => setTimeout(r, 100));
    }
    return null;
  }

  private markOpened(e: BacklogEntry): void {
    const next = addOpened(this.opened, e.blob);
    if (next === this.opened) return;
    this.opened = next;
    void this.host.saveOpened(next).catch(() => { /* następny zapis spróbuje znowu */ });
    this.syncRows();
  }

  /** Otwarcie pliku w Obsidianie inną drogą (eksplorator, link) też zdejmuje pogrubienie. */
  noteFileOpened(path: string | null | undefined): void {
    if (!path) return;
    const e = this.rows().find((r) => r.path === path || r.processedAs === path);
    if (e) this.markOpened(e);
  }
}
