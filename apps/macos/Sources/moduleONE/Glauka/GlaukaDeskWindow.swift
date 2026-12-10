// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §7, §13): okno „Glauka's desk” — zwykłe okno aplikacji, tokeny
// jak okno Ustawień. Otwieranie: prawy klik w Glaukę → „Open desk” (`GlaukaPetController`), pozycja w menu paska stanu
// (zgłoszenie do integratora: `GlaukaDeskWindow.show()`). Okno staje na ekranie z kursorem (drugi ekran też);
// zapamiętana ramka zostaje, póki mieści się na obecnych ekranach. Odczyt przy otwarciu i przy każdym powrocie okna na
// wierzch (zmiany na dysku z edytora albo warsztatu). Bez `capabilities.commander.glauka.prompt` okno mówi „Needs
// a newer modularOS background service.” Zapis: lokalna walidacja → świeży `get` (konflikt z dyskiem) → `op:"save"`.
import AppKit
import Combine
import MOCore
import SwiftUI

final class GlaukaDeskController: ObservableObject {
  @Published private(set) var model = GlaukaDeskModel()
  /// Galeria 2A: zakładka Agents (doradcy).
  @Published private(set) var gallery = GalleryModel()
  @Published var now: Double = Date().timeIntervalSince1970 * 1000
  /// Integracja: zakładki Your prompts i Vault (trasy 2B).
  @Published private(set) var prompts = GalleryPromptsModel()
  /// nil = usługa bez tras 2B (zakładki pokazują „Needs a newer…”).
  @Published private(set) var promptsAvailable: Bool? = nil
  /// Zakładka Work (archiwum pracy); `workAvailable == false` = usługa bez `/api/glauka/work`.
  @Published private(set) var work = GalleryWorkModel()
  @Published private(set) var workAvailable: Bool? = nil
  /// Wpis do otwarcia po wczytaniu listy (odnośnik z rozmowy z Glauką).
  var pendingWorkEntry: String?
  let promptsClient: GalleryPromptsClient
  private var pollTimer: Timer?
  let port: Int
  private let client: GlaukaDeskClient
  let galleryClient: GalleryClient
  /// Zmiana listy doradców (włączenie, kolejność) — bęben przy sowie odświeża komory.
  static var advisorsChanged: () -> Void = {}
  /// Otwarcie notatki wpisu domyślną aplikacją (uprząż podmienia na zapis wywołania).
  var openFile: (URL) -> Void = { NSWorkspace.shared.open($0) }
  /// „Install Claude Code”: Set Up na kroku „Connect your agents” (uprząż podmienia na zapis wywołania).
  var installClaude: () -> Void = { HubWindow.show(.connect) }

  init(port: Int = AppConfig.paths.port, poster: DaemonPoster? = nil) {
    self.port = port
    let p = poster ?? LocalDaemonPoster(port: port)
    client = GlaukaDeskClient(poster: p)
    galleryClient = GalleryClient(poster: p)
    promptsClient = GalleryPromptsClient(poster: p)
  }

  private func main(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }

  /// Możliwość w usłudze, potem warstwy i dziennik wysłanych.
  func refresh(done: (() -> Void)? = nil) {
    LocalHTTP.shared.get(port: port, path: "/api/capabilities", timeoutMs: 2000) { [weak self] r in
      guard let self else { return }
      var cap: Bool?
      var gal = false
      var needs: Bool?
      if case let .response(200, body) = r {
        cap = GlaukaDeskCapability.prompt(fromCapabilities: body)
        gal = GalleryCapability.gallery(fromCapabilities: body)
        needs = NeedsClaude.fromCapabilities(body)
      }
      self.main {
        self.model.apply(promptCapability: cap)
        // nil (komendant jeszcze nie wstał albo zatrzymany) nie zmienia stanu: zostaje poprzedni fakt.
        if let needs {
          self.model.needsClaude = needs
          self.gallery.needsClaude = needs
          self.prompts.needsClaude = needs
        }
        guard cap == true else { done?(); return }
        self.loadPrompt { if gal { self.loadGallery { self.loadSent(done: done) } } else { self.loadSent(done: done) } }
      }
    }
  }

  func loadPrompt(done: (() -> Void)? = nil) {
    client.get { [weak self] r in
      self?.main {
        switch r {
        case let .success(s): self?.model.apply(snapshot: s)
        case let .failure(f): self?.model.apply(failure: f)
        }
        done?()
      }
    }
  }

  func loadGallery(done: (() -> Void)? = nil) {
    galleryClient.list { [weak self] r in
      self?.main {
        guard let self else { return }
        switch r {
        case let .success(l): self.gallery.apply(list: l); self.loadReport(self.gallery.selected)
        case let .failure(f): self.gallery.apply(failure: f)
        }
        done?()
      }
    }
  }

  private func loadReport(_ id: String) {
    guard id != Advisor.hostId else { return }
    galleryClient.context(id: id) { [weak self] r in
      self?.main { if case let .success(rep) = r { self?.gallery.reports[id] = rep } }
    }
  }

  private func listChanged(_ r: Result<AdvisorList, GalleryFailure>) {
    main {
      switch r {
      case let .success(l):
        self.gallery.apply(list: l)
        GlaukaDeskController.advisorsChanged()
      case let .failure(f): self.gallery.notice = f.sentence
      }
    }
  }

  private func advisorChanged(_ r: Result<Advisor, GalleryFailure>, new: Bool = false) {
    main {
      switch r {
      case let .success(a):
        if new { self.gallery.createdNew(a) } else { self.gallery.saved(a) }
        self.loadReport(a.id)
        GlaukaDeskController.advisorsChanged()
      case let .failure(f): self.gallery.saveFailed(f)
      }
    }
  }

  var galleryActions: GalleryActions {
    GalleryActions(
      select: { [weak self] id in self?.gallery.select(id); self?.loadReport(id) },
      toggle: { [weak self] id, on in
        guard let self else { return }
        log("glauka.gallery enable on=\(on ? 1 : 0)")
        self.galleryClient.enable(id: id, on: on) { self.listChanged($0) }
      },
      startEdit: { [weak self] in self?.gallery.startEdit() },
      change: { [weak self] f in self?.gallery.change(f) },
      save: { [weak self] in
        guard let self, let e = self.gallery.beginSave() else { return }
        self.galleryClient.save(e) { self.advisorChanged($0) }
      },
      cancel: { [weak self] in self?.gallery.edit = nil; self?.gallery.editProblem = nil },
      confirm: { [weak self] id, what in
        guard let self else { return }
        self.galleryClient.confirm(id: id, what: what) { self.advisorChanged($0) }
      },
      duplicate: { [weak self] id in
        guard let self else { return }
        self.galleryClient.duplicate(id: id) { self.advisorChanged($0, new: true) }
      },
      copyPath: { [weak self] path in
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(GlaukaCopyPath.full(path), forType: .string)
        self?.gallery.copied(path, at: Date().timeIntervalSince1970 * 1000)
        self?.now = Date().timeIntervalSince1970 * 1000
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { self?.now = Date().timeIntervalSince1970 * 1000 }
        log("glauka.gallery copy-path")
      },
      addPath: { [weak self] in self?.pickPath() },
      removePath: { [weak self] p in
        guard let self else { return }
        if self.gallery.edit == nil { self.gallery.startEdit() }
        self.gallery.change { $0.paths.removeAll { $0 == p } }
      },
      newAgent: { [weak self] in self?.gallery.openNew() },
      changeNew: { [weak self] f in
        guard var e = self?.gallery.newAgent else { return }
        f(&e); self?.gallery.newAgent = e
      },
      createNew: { [weak self] in
        guard let self, let e = self.gallery.newAgent, e.problem == nil else { return }
        self.gallery.saving = true
        self.galleryClient.save(e) { r in self.main { self.gallery.saving = false }; self.advisorChanged(r, new: true) }
      },
      cancelNew: { [weak self] in self?.gallery.newAgent = nil },
      installClaude: { [weak self] in self?.installClaude() })
  }

  /// „Add path…”: panel wyboru pliku albo folderu; ścieżka z okna jest od razu potwierdzona (kontrakt `save`).
  private func pickPath() {
    let p = NSOpenPanel()
    p.canChooseFiles = true
    p.canChooseDirectories = true
    p.allowsMultipleSelection = false
    p.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
    p.prompt = "Add"
    guard Modals.run(p) == .OK, let url = p.url else { return }
    if gallery.edit == nil { gallery.startEdit() }
    gallery.change { e in if !e.paths.contains(url.path) { e.paths.append(url.path) } }
  }

  func loadSent(done: (() -> Void)? = nil) {
    client.sent { [weak self] r in
      self?.main {
        switch r {
        case let .success(items): self?.model.apply(sent: items)
        case .failure: self?.model.sentFailed = true
        }
        done?()
      }
    }
  }

  var actions: GlaukaDeskActions {
    GlaukaDeskActions(
      tab: { [weak self] t in
        self?.model.tab = t
        if t == .sent { self?.loadSent() }
        if t == .prompts || t == .vault { self?.loadPrompts() }
        if t == .work { self?.loadWork() }
      },
      startEdit: { [weak self] id in self?.model.startEditing(id) },
      change: { [weak self] id, t in self?.model.edit(id, text: t) },
      save: { [weak self] id in self?.save(id) },
      cancel: { [weak self] id in self?.model.revert(id) },
      keepMine: { [weak self] id in self?.model.resolveConflict(id, keepMine: true) },
      useDisk: { [weak self] id in self?.model.resolveConflict(id, keepMine: false) },
      restore: { [weak self] v in self?.restore(v) },
      accept: { [weak self] id in self?.accept(id) },
      restorePrevious: { [weak self] id in
        guard let self, let v = self.model.latestVersion(id) else { return }
        self.restore(v)
      },
      copyPath: { [weak self] in self?.copyPath() },
      copyLayerPath: { [weak self] path in self?.copyLayerPath(path) },
      toggleSent: { [weak self] id in self?.model.toggle(id) },
      retry: { [weak self] in self?.refresh() })
  }

  func save(_ id: String, done: (() -> Void)? = nil) {
    guard model.beginSave(id) else { done?(); return }
    client.get { [weak self] r in
      self?.main {
        guard let self else { return }
        switch r {
        case let .failure(f): self.model.saveFailed(id, f); done?()
        case let .success(disk):
          guard let text = self.model.confirmSave(id, disk: disk) else { done?(); return }
          self.client.save(layer: id, text: text) { r2 in
            self.main {
              switch r2 {
              case let .success(s): self.model.saveSucceeded(id, snapshot: s); log("glauka.desk save \(id) ok")
              case let .failure(f): self.model.saveFailed(id, f); log("glauka.desk save \(id) \(f)")
              }
              done?()
            }
          }
        }
      }
    }
  }

  func restore(_ v: GlaukaPromptVersion, done: (() -> Void)? = nil) {
    client.restore(version: v.id) { [weak self] r in
      self?.main {
        switch r {
        case let .success(s): self?.model.restored(v, snapshot: s); log("glauka.desk restore \(v.layer)")
        case let .failure(f): self?.model.notice = f.sentence
        }
        done?()
      }
    }
  }

  /// Z7: „Keep it” przy warstwie zmienionej poza biurkiem.
  func accept(_ layer: String, done: (() -> Void)? = nil) {
    client.accept(layer: layer) { [weak self] r in
      self?.main {
        switch r {
        case let .success(s): self?.model.accepted(layer, snapshot: s); log("glauka.desk accept \(layer)")
        case let .failure(f): self?.model.notice = f.sentence
        }
        done?()
      }
    }
  }

  /// Galeria 1A: pełna ścieżka katalogu do schowka (Finder nie jest otwierany).
  private func copyPath() {
    guard let dir = model.snapshot?.dir, !dir.isEmpty else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(GlaukaCopyPath.full(dir), forType: .string)
    model.copiedAt = Date().timeIntervalSince1970 * 1000
    model.copiedPath = nil
    log("glauka.desk copy-path")
  }

  /// Szlif 10: pełna ścieżka pliku warstwy (Character, Your style) do schowka.
  private func copyLayerPath(_ path: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(GlaukaCopyPath.full(path), forType: .string)
    model.copiedAt = Date().timeIntervalSince1970 * 1000
    model.copiedPath = path
    log("glauka.desk copy-path layer")
  }

  // MARK: Your prompts, Recent, Vault (integracja)

  private func fail(_ f: GalleryFailure) {
    if f == .oldService { promptsAvailable = false }
    prompts.failure = f == .oldService ? nil : f.sentence
  }

  /// Stan zbioru; po zgodzie także okno Recent i vault. Podczas zbierania albo budowy odpytuje co 1 s.
  func loadPrompts() {
    promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "status"]) { [weak self] r in
      self?.main {
        guard let self else { return }
        switch r {
        case let .success(o):
          self.promptsAvailable = true
          self.prompts.status = PromptsStatus.decode(o)
          self.prompts.failure = nil
          if self.prompts.status?.consented == true { self.loadRecent(); self.loadVault() }
          self.schedulePoll()
        case let .failure(f): self.fail(f)
        }
      }
    }
  }

  private func schedulePoll() {
    pollTimer?.invalidate(); pollTimer = nil
    let busy = prompts.status?.job.running == true || prompts.vault?.job.running == true
    guard busy else { return }
    pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.loadPrompts() }
  }

  private func loadRecent(n: Int? = nil) {
    var body: [String: Any] = ["op": "get"]
    if let n { body["n"] = n }
    promptsClient.call(GalleryPromptsClient.recentPath, body) { [weak self] r in
      self?.main { if case let .success(o) = r { self?.prompts.recent = RecentWindowInfo.decode(o) } }
    }
  }

  private func loadVault() {
    promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "status"]) { [weak self] r in
      self?.main { if case let .success(o) = r { self?.prompts.vault = VaultInfo.decode(o); self?.schedulePoll() } }
    }
    promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "list"]) { [weak self] r in
      self?.main { if case let .success(o) = r { self?.prompts.files = GalleryPromptsModel.decodeFiles(o) ?? [] } }
    }
  }

  private func after(_ r: Result<[String: Any], GalleryFailure>) {
    main { if case let .failure(f) = r { self.fail(f) }; self.loadPrompts() }
  }

  var promptsActions: GalleryPromptsActions {
    GalleryPromptsActions(
      allow: { [weak self] excluded in
        guard let self else { return }
        log("glauka.prompts consent click excluded=\(excluded.count)")
        self.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "consent", "excluded": Array(excluded).sorted()]) { r in
          if case .success = r {
            self.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "start", "mode": "all"]) { self.after($0) }
          } else { self.after(r) }
        }
      },
      collect: { [weak self] mode in
        self?.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "start", "mode": mode]) { self?.after($0) }
      },
      cancel: { [weak self] in self?.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "cancel"]) { self?.after($0) } },
      deleteAll: { [weak self] in
        let a = NSAlert()
        a.messageText = "Delete your collected prompts?"
        a.informativeText = "Removes the collection from Glauka's folder and switches Recent off. Your sessions are not touched."
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        guard Modals.run(a, .glaukaDeletePrompts) == .alertFirstButtonReturn else { return }
        self?.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "delete", "confirm": true]) { self?.after($0) }
      },
      setRecent: { [weak self] n in
        log("glauka.recent set n=\(n)")
        self?.promptsClient.call(GalleryPromptsClient.recentPath, ["op": "set", "n": n]) { r in
          self?.main { if case let .failure(f) = r { self?.fail(f) } else { self?.loadRecent() } }
        }
      },
      search: { [weak self] q, src in
        guard let self else { return }
        self.prompts.query = q; self.prompts.source = src
        var body: [String: Any] = ["op": "search", "q": q, "limit": 50]
        if let src { body["src"] = src }
        self.promptsClient.call(GalleryPromptsClient.promptsPath, body) { r in
          self.main {
            if case let .success(o) = r, let (items, total) = GalleryPromptsModel.decodeSearch(o) {
              self.prompts.results = items; self.prompts.total = total
            } else if case let .failure(f) = r { self.fail(f) }
          }
        }
      },
      copyPath: { [weak self] path in
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(GlaukaCopyPath.full(path), forType: .string)
        self?.prompts.copiedPath = path; self?.prompts.copiedAt = Date().timeIntervalSince1970 * 1000
        self?.now = Date().timeIntervalSince1970 * 1000
        log("glauka.prompts copy-path")
      },
      preview: { [weak self] in
        log("glauka.prompts preview click")
        self?.promptsClient.call(GalleryPromptsClient.promptsPath, ["op": "preview", "limit": 20]) { r in
          self?.main { if case let .success(o) = r { self?.prompts.preview = GalleryPromptsModel.decodePreview(o) ?? [] } else if case let .failure(f) = r { self?.fail(f) } }
        }
      },
      notNow: { [weak self] in
        guard let self else { return }
        self.prompts.consentDeferred.toggle(); self.prompts.preview = nil
        log("glauka.prompts not-now=\(self.prompts.consentDeferred ? 1 : 0)")
      },
      planVault: { [weak self] in
        guard let scope = self?.prompts.vaultScope else { return }
        self?.promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "plan", "scope": scope]) { r in
          self?.main { if case let .success(o) = r { self?.prompts.plan = VaultPlan.decode(o) } else if case let .failure(f) = r { self?.fail(f) } }
        }
      },
      setScope: { [weak self] scope in self?.prompts.vaultScope = scope; self?.prompts.plan = nil },
      openFile: { [weak self] rel in
        self?.promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "read", "rel": rel]) { r in
          self?.main {
            if case let .success(o) = r, let t = o["text"] as? String { let x = VaultTree.sections(t); self?.prompts.openFile = (rel, x.state, x.log) }
            else if case let .failure(f) = r { self?.fail(f) }
          }
        }
      },
      closeFile: { [weak self] in self?.prompts.openFile = nil },
      pause: { [weak self] in
        log("glauka.vault pause click")
        self?.promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "cancel"]) { self?.after($0) }
      },
      build: { [weak self] op in
        log("glauka.vault \(op) click")
        let scope = self?.prompts.vaultScope ?? "30d"
        self?.prompts.plan = nil
        self?.promptsClient.call(GalleryPromptsClient.vaultPath, ["op": op, "scope": scope]) { self?.after($0) }
      },
      apply: { [weak self] in self?.promptsClient.call(GalleryPromptsClient.vaultPath, ["op": "apply"]) { self?.after($0) } },
      notes: { [weak self] a in
        guard let self else { return }
        guard let p = self.prompts.notesPaths else { self.prompts.notesNote = .oldService; return }
        self.prompts.notesNote = NotesTerminal.run(a, p) == .failed ? .failed : (a == .open ? .opened : .copied)
      })
  }

  func set(prompts p: GalleryPromptsModel, available: Bool = true) { prompts = p; promptsAvailable = available }
  func set(work w: GalleryWorkModel, available: Bool = true) { work = w; workAvailable = available }

  // MARK: Work (archiwum pracy)

  static let workPath = "/api/glauka/work"

  func loadWork(notice: String? = nil) {
    promptsClient.call(Self.workPath, ["op": "list"]) { [weak self] r in
      self?.main {
        guard let self else { return }
        switch r {
        case let .success(o):
          self.workAvailable = true; self.work.apply(list: o); self.work.failure = notice
          if let id = self.pendingWorkEntry { self.work.open(entry: id) }
          self.pendingWorkEntry = nil
        case .failure(.oldService): self.workAvailable = false
        case let .failure(f): self.workAvailable = true; self.work.failure = f.sentence
        }
      }
    }
  }

  var workActions: GalleryWorkActions {
    GalleryWorkActions(
      key: { [weak self] k, rep in
        guard let self else { return }
        self.runWork(self.work.key(k, isRepeat: rep))
      },
      open: { [weak self] i in
        guard let self else { return }
        self.work.focus = i
        self.work.move(0)
        self.runWork(self.work.key(.enter, isRepeat: false))
      },
      filter: { [weak self] f in self?.work.select(filter: f) },
      scope: { [weak self] i in
        guard let self else { return }
        self.work.scopeFocus = i
        self.runWork(self.work.key(.enter, isRepeat: false))
      },
      confirm: { [weak self] in guard let self else { return }; self.runWork(self.work.confirmClick()) },
      askDelete: { [weak self] in
        guard let self else { return }
        if case let .entry(id) = self.work.screen { self.work.askDelete(from: id) } else { self.work.askDelete(from: self.work.focused?.id) }
      },
      retry: { [weak self] in self?.loadWork() })
  }

  private func runWork(_ fx: WorkEffect?) {
    guard let fx else { return }
    switch fx {
    case let .openNote(path):
      // Plik wpisu z usługi: tylko notatka `.md` w archiwum `work/`; otwiera ją domyślna aplikacja.
      guard path.hasSuffix(".md"), path.contains("/vault/work/"), !path.contains("/../") else { return }
      openFile(URL(fileURLWithPath: path))
      log("glauka.work open-note")
    case let .resume(sid):
      let id = work.screen
      promptsClient.call("/api/resume", ["id": "c:\(sid)"]) { [weak self] r in
        self?.main {
          guard let self, case let .entry(eid) = id else { return }
          if case .failure = r { self.work.resumeBlocked[eid] = "This session cannot be resumed: it is still open or its transcript is gone." }
        }
      }
      log("glauka.work resume")
    case let .delete(req):
      log("glauka.work delete scope=\(req.scope)")
      promptsClient.call(Self.workPath, req.json) { [weak self] r in
        self?.main {
          guard let self else { return }
          switch r {
          case let .success(o): self.work.deleted(req, list: o)
          case let .failure(f):
            self.work.deleting = false
            self.work.screen = .list
            self.loadWork(notice: f == .bad("count-changed") ? "The list changed. Look at it again before you delete." : f.sentence)
          }
        }
      }
    }
  }

  /// Uprząż i testy: stan wstrzyknięty.
  func set(_ m: GlaukaDeskModel) { model = m }
  func set(gallery g: GalleryModel) { gallery = g }
}

final class GlaukaDeskWindow: NSObject, NSWindowDelegate {
  private static var current: GlaukaDeskWindow?
  let window: NSWindow
  let controller: GlaukaDeskController

  /// Pokazuje (albo przywołuje) okno na ekranie z kursorem.
  @discardableResult
  static func show(port: Int = AppConfig.paths.port) -> GlaukaDeskWindow {
    let w = current ?? GlaukaDeskWindow(controller: GlaukaDeskController(port: port))
    let fresh = current == nil
    current = w
    if fresh {
      let screens = NSScreen.screens.map(\.visibleFrame)
      let f = GlaukaDeskPlacement.frame(size: GlaukaDeskView.size, saved: GlaukaDeskPrefs.shared.deskFrame,
                                        screens: screens, mouse: NSEvent.mouseLocation)
      w.window.setFrame(f, display: false)
    }
    // Okno stoi na ekranie z kursorem (`GlaukaDeskPlacement`), więc bez przenoszenia na ekran główny.
    WindowRegistry.shared.show(w.window, kind: .desk, place: false)
    w.controller.refresh()
    log("glauka.desk show")
    return w
  }

  /// „Agent Gallery…” (menu perspektywy, menu paska, prawy klik w Glaukę): okno galerii w jednej kolumnie.
  static func showAgents() { GalleryWindow.show() }

  /// Work, na wpisie `entry` (odnośnik pod odpowiedzią Glauki o historii); nil = lista. Work żyje w oknie galerii.
  static func showWork(entry: String?) { GalleryWindow.showWork(entry: entry) }

  /// Okno warstw na zakładce (z galerii: your prompts, vault, sent, warstwy Glauki).
  static func show(tab: GlaukaDeskTab) { show().controller.actions.tab(tab) }

  init(controller: GlaukaDeskController) {
    self.controller = controller
    window = NSWindow(contentRect: NSRect(origin: .zero, size: GlaukaDeskView.size),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                      backing: .buffered, defer: false)
    super.init()
    window.title = GlaukaDeskView.title
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.minSize = NSSize(width: 560, height: 420)
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x13 / 255, blue: 0x12 / 255, alpha: 1)
    window.isReleasedWhenClosed = false
    // Z1 (2026-11-18): biurko widoczne na zrzutach jak panele sowy, karta i narożniki; ustawienie prywatności
    // („Hide Glauka from screenshots and screen sharing”) przywraca `.none` przez `GlaukaShareGuard`.
    window.sharingType = .readOnly
    window.delegate = self
    window.contentView = NSHostingView(rootView: GlaukaDeskRoot(controller: controller))
    GlaukaShareGuard.shared.register(window, as: .desk)
  }

  func windowDidBecomeKey(_ notification: Notification) { controller.refresh() }
  func windowDidMove(_ notification: Notification) { GlaukaDeskPrefs.shared.deskFrame = window.frame }
  func windowDidEndLiveResize(_ notification: Notification) { GlaukaDeskPrefs.shared.deskFrame = window.frame }

  func windowWillClose(_ notification: Notification) {
    GlaukaDeskPrefs.shared.deskFrame = window.frame
    if GlaukaDeskWindow.current === self { GlaukaDeskWindow.current = nil }
  }
}

struct GlaukaDeskRoot: View {
  @ObservedObject var controller: GlaukaDeskController
  var body: some View {
    GlaukaDeskView(model: controller.model, actions: controller.actions, gallery: controller.gallery,
                   galleryActions: controller.galleryActions, prompts: controller.promptsAvailable == true ? controller.prompts : nil,
                   promptsActions: controller.promptsActions, work: controller.workAvailable == false ? nil : controller.work,
                   workActions: controller.workActions, now: controller.now)
  }
}
