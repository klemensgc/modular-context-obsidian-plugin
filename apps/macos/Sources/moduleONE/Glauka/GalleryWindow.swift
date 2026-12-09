// Okno Agent Gallery w stylu okien klasycznych (jak Ustawienia): standardowy pasek tytułu z czerwonym zamknięciem,
// 760 × 520 pt, wysokość zmienna, pasek boczny stron (Agents, Work) i strona z tytułem. Zdania pełne, zawijane przez
// układ; przełączniki (`SettingsSwitchStyle`) i przyciski ze słowami (`moButton`); krój systemowy, maszynowy tylko
// dla ścieżek. Strona Agents: Glauka (superagent) i doradcy jako wiersze z całą postacią i przełącznikiem „w menu”,
// karta doradcy (pierwszy prompt, kontekst, ścieżki), karta Glauki z warstwami Rules / Character / Your style, edycja
// promptu i nowy agent. Strona Work: `GalleryWorkClassicView`.
// Każda akcja ma widoczny przycisk. Klawisze działają po cichu i idą prosto z okna (`GalleryPanel.sendEvent` /
// `performKeyEquivalent`) do `GalleryKeys.route` (MOCore); legenda klawiszy tylko przy „Show keyboard hints”.
// Przyciski zgody („Allow these paths”, „Keep it”, „I read it”) i usuwania nie biorą fokusu klawiatury, a Enter
// i spacja ich nie uruchamiają; treść, której dotyczy zgoda (każda czekająca ścieżka, cały prompt), stoi nad przyciskiem
// w całości. Pierwszy klik w nieaktywne okno tylko je aktywuje. Your prompts, Vault, Sent i edycja warstw Glauki
// otwierają okno warstw (`GlaukaDeskWindow`) na właściwej zakładce. Logika, wiersze i gesty: `MOCore/Glauka/GalleryNav.swift`.
import AppKit
import Combine
import MOCore
import SwiftUI

/// Stan okna: nawigacja i wykonanie skutków przez kontroler galerii.
final class GalleryHost: ObservableObject {
  let controller: GlaukaDeskController
  @Published var nav = GalleryNav()
  /// Fokus wiersza pokazany dopiero po strzałkach; klik go chowa (myszą nie widać wypełnienia fokusu).
  @Published var keyboard = false
  var home = NSHomeDirectory()
  /// Zamknięcie okna (ustawia okno).
  var close: () -> Void = {}
  /// Your prompts, Vault, Sent i warstwy Glauki: okno warstw na zakładce (uprząż podmienia).
  static var openDesk: (GlaukaDeskTab) -> Void = { GlaukaDeskWindow.show(tab: $0) }
  /// Legenda klawiszy („Show keyboard hints” w Settings › General; uprząż podmienia).
  static var keyHints: () -> Bool = { WidgetSettingsStore.app.value.keyHints }
  private var pendingSave = false
  private var sub: AnyCancellable?

  init(controller: GlaukaDeskController) {
    self.controller = controller
    sub = controller.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.sync() } }
  }

  var gallery: GalleryModel { controller.gallery }

  /// Wiersze bieżącego ekranu.
  var rows: [GalleryRow] {
    switch nav.screen {
    case .list: return GalleryRows.list(gallery, work: controller.work, workAvailable: controller.workAvailable)
    case let .agent(id):
      guard let a = gallery.list.advisors.first(where: { $0.id == id }) ?? (id == Advisor.hostId ? Advisor.host : nil) else { return [] }
      return a.isHost ? GalleryRows.host(controller.model) : GalleryRows.card(a, gallery, home: home)
    case .edit, .newAgent, .work: return []
    }
  }

  var keyLine: GlaukaKeyLine { GalleryKeys.line(nav: nav, rows: rows, gallery: gallery) }

  /// Droga ekranu i wartość po prawej (dziennik i uprzęże; okno rysuje tytuł strony).
  var header: WindowHeader {
    let name = GalleryNav.windowName
    switch nav.screen {
    case .list:
      return WindowHeader(path: [name], value: gallery.availability == .ready ? "\(gallery.enabledCount) of \(gallery.list.maxEnabled) in menu" : "")
    case let .agent(id):
      let a = gallery.list.advisors.first { $0.id == id } ?? Advisor.host
      return WindowHeader(path: [name, a.name], value: GalleryRows.headerValue(a, gallery))
    case let .edit(id):
      let a = gallery.list.advisors.first { $0.id == id }
      return WindowHeader(path: [name, a?.name ?? "", "prompt"])
    case .newAgent:
      return WindowHeader(path: [name, "new agent"])
    case .work:
      let w = controller.work
      switch w.screen {
      case .list: return WindowHeader(path: [name, "work"], value: w.loaded && !w.isEmpty ? w.countLabel : "")
      case let .entry(id): return WindowHeader(path: [name, "work", w.entry(id)?.title ?? ""], value: w.entry(id)?.outcome.word ?? "")
      case .scope, .confirm: return WindowHeader(path: [name, "work", "delete"])
      }
    }
  }

  // MARK: gesty

  /// Klawisz z okna. true = obsłużony (nie idzie dalej do widoków).
  @discardableResult
  func key(_ k: GalleryKey, isRepeat: Bool, editing: Bool) -> Bool {
    if k == .up || k == .down { keyboard = true }
    let r = rows
    var n = nav
    let fx = GalleryKeys.route(k, isRepeat: isRepeat, nav: &n, rows: r, gallery: gallery, editing: editing)
    if n != nav {
      // Powrót na listę: zdanie o wyniku gestu w karcie zostaje w karcie.
      if n.screen == .list, nav.screen != .list, gallery.notice != nil { var g = gallery; g.notice = nil; controller.set(gallery: g) }
      nav = n
    }
    if let fx { perform(fx); return true }
    if editing { return false }
    switch nav.screen {
    case .list, .agent: return k != .other && k != .commandC
    case .work: return k != .other
    case .edit, .newAgent: return false
    }
  }

  /// Klik w przycisk albo wiersz: skutek od razu (każdy przycisk mówi, co zrobi; treść zgody stoi nad nim w całości).
  func click(_ fx: GalleryEffect) {
    keyboard = false
    perform(fx)
  }

  /// Wiersz z dawną drogą klawiatury (Enter albo klik w wiersz z fokusem). Wiersz zgody nie idzie tędy: ma przycisk.
  func tap(_ row: GalleryRow) {
    let focused = nav.focused(in: rows)?.id == row.id
    if nav.screen != .list && !focused { nav.focus = row.id; return }
    nav.focus = row.id
    if let fx = GalleryKeys.activate(row, nav: nav, gallery: gallery, click: true) { perform(fx) }
  }

  /// Klik w pozycję linii klawiszy (widocznej tylko przy „Show keyboard hints”).
  func tapKey(_ k: GlaukaSurface.Key) {
    switch k.key {
    case "↑↓": key(.down, isRepeat: false, editing: false)
    case "↵": key(.enter, isRepeat: false, editing: false)
    case "space": key(.space, isRepeat: false, editing: false)
    case "⌘↵": key(.commandEnter, isRepeat: false, editing: false)
    case "⌘⌫": key(.commandDelete, isRepeat: false, editing: false)
    case "⌘C": key(.commandC, isRepeat: false, editing: false)
    case "⌘S": perform(.save)
    case "esc": key(.escape, isRepeat: false, editing: false)
    default: break
    }
  }

  /// „‹ …” nad tytułem strony: to samo co `esc` (szkic w karcie najpierw odrzucony, potem poziom wyżej).
  func escape() {
    keyboard = false
    key(.escape, isRepeat: false, editing: false)
  }

  /// Pasek boczny. Z edycji i nowego agenta tylko „‹ …” i Cancel (szkic nie znika po cichu).
  func select(_ p: GalleryPage) {
    keyboard = false
    guard canSelect(p), nav.page != p else { return }
    switch p {
    case .work: perform(.openSection(.work))
    case .agents: _ = nav.back()
    }
  }

  func canSelect(_ p: GalleryPage) -> Bool {
    switch nav.screen {
    case .edit, .newAgent: return p == .agents
    default: return true
    }
  }

  func perform(_ fx: GalleryEffect) {
    let a = controller.galleryActions
    switch fx {
    case .close: close()
    case let .openAgent(id):
      a.select(id)
      nav.open(.agent(id))
      nav.focus = rows.first?.id
    case .openSection(.work):
      nav.open(.work)
      controller.loadWork()
    case let .openSection(t): Self.openDesk(t)
    case .newAgent:
      a.newAgent()
      nav.open(.newAgent)
    case .install: controller.installClaude()
    case .retry: controller.refresh()
    case let .confirm(id, what): a.confirm(id, what)
    case let .toggleMenu(id, on): a.toggle(id, on)
    case let .editPrompt(id):
      a.startEdit()
      nav.screen = .edit(id)
    case let .setVault(v):
      if gallery.edit == nil { a.startEdit() }
      a.change { $0.vault = v }
    case let .setRecent(v):
      if gallery.edit == nil { a.startEdit() }
      a.change { $0.recent = v }
    case let .removePath(p): a.removePath(p)
    case .addPath: a.addPath()
    case let .duplicate(id): a.duplicate(id)
    case let .copyPath(p): a.copyPath(p)
    case .editLayer: Self.openDesk(.agents)
    case .save:
      pendingSave = true
      if nav.screen == .newAgent { a.createNew() } else { a.save() }
    case .discard:
      switch nav.screen {
      case .newAgent: a.cancelNew(); _ = nav.back()
      case .edit: a.cancel(); _ = nav.back()
      default: a.cancel()
      }
    case let .work(k, rep):
      if k == .escape, controller.work.screen == .list { _ = nav.back(); return }
      controller.workActions.key(k, rep)
    }
  }

  /// Po zmianie stanu kontrolera: zapis zakończony → ekran wyżej; doradca zniknął → lista.
  func sync() {
    let g = gallery
    if pendingSave, !g.saving {
      switch nav.screen {
      case .newAgent where g.newAgent == nil:
        pendingSave = false
        nav.screen = .agent(g.selected)
        nav.focus = rows.first?.id
      case .edit where g.edit == nil:
        pendingSave = false
        _ = nav.back()
      case .agent where g.edit == nil:
        pendingSave = false
      default:
        if g.editProblem != nil { pendingSave = false }
      }
    }
    if case let .agent(id) = nav.screen, g.availability == .ready, id != Advisor.hostId,
       !g.list.advisors.contains(where: { $0.id == id }) {
      nav.screen = .list
      nav.focus = nav.listFocus
    }
  }
}

/// Okno klasyczne, które przyjmuje klawiaturę; klawisze idą najpierw do galerii.
final class GalleryPanel: NSWindow {
  weak var host: GalleryHost?
  private var lastHandled: (TimeInterval, UInt16)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// Okno macOS jak Ustawienia: pasek tytułu zlany z czernią treści, czerwone zamknięcie i minimalizacja, bez
  /// powiększania; szerokość stała, wysokość zmienna (treść przewija się w środku).
  static func classic(size: NSSize, title: String, minHeight: CGFloat = 360) -> GalleryPanel {
    let w = GalleryPanel(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    w.title = title
    w.isReleasedWhenClosed = false
    w.appearance = NSAppearance(named: .darkAqua)
    w.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .windowBackgroundColor
    w.titlebarAppearsTransparent = true
    w.contentMinSize = NSSize(width: size.width, height: min(minHeight, size.height))
    w.contentMaxSize = NSSize(width: size.width, height: 10_000)
    w.standardWindowButton(.zoomButton)?.isEnabled = false
    w.tabbingMode = .disallowed
    return w
  }

  /// Pole tekstu (pole jednowierszowe albo edytor promptu) ma klawiaturę.
  var editing: Bool { firstResponder is NSTextView }

  /// true = klawisz obsłużony przez galerię. To samo zdarzenie (droga przez `performKeyEquivalent` i `sendEvent`)
  /// jest liczone raz.
  func route(_ e: NSEvent) -> Bool {
    guard e.type == .keyDown, let host else { return false }
    if let l = lastHandled, l.0 == e.timestamp, l.1 == e.keyCode { return true }
    let k = GalleryPanel.key(e)
    guard k != .other else { return false }
    let handled = host.key(k, isRepeat: e.isARepeat, editing: editing)
    if handled { lastHandled = (e.timestamp, e.keyCode) }
    return handled
  }

  override func sendEvent(_ e: NSEvent) {
    if route(e) { return }
    super.sendEvent(e)
  }

  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    if route(e) { return true }
    return super.performKeyEquivalent(with: e)
  }

  /// Czerwony przycisk, „Close” z menu i ⌘W zamykają okno.
  override func performClose(_ sender: Any?) { close() }
  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(performClose(_:)) ? true : super.validateMenuItem(item)
  }

  static func key(_ e: NSEvent) -> GalleryKey {
    let cmd = e.modifierFlags.contains(.command)
    switch e.keyCode {
    case 126: return .up
    case 125: return .down
    case 123: return .left
    case 124: return .right
    case 36, 76: return cmd ? .commandEnter : .enter
    case 49: return cmd ? .other : .space
    case 53: return .escape
    case 48: return .tab
    case 51, 117: return cmd ? .commandDelete : .other
    default:
      guard cmd, let c = e.charactersIgnoringModifiers?.lowercased() else { return .other }
      switch c {
      case "r": return .commandR
      case "c": return .commandC
      case "s": return .commandS
      case "w": return .commandW
      default: return .other
      }
    }
  }
}

/// Gospodarz widoku: okno ma rozmiar treści z marginesem na cień, przy zmianie wysokości górna krawędź stoi (okna
/// bez paska: aktualizacje, Get started, Sejf). Pierwsze kliknięcie w nieaktywne okno już trafia w wiersz.
final class GalleryHostingView<V: View>: NSHostingView<V> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func invalidateIntrinsicContentSize() {
    super.invalidateIntrinsicContentSize()
    DispatchQueue.main.async { [weak self] in self?.fit() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    fit()
  }

  func fit() {
    guard let w = window else { return }
    let size = fittingSize
    guard size.width > 1, size.height > 1, abs(w.frame.height - size.height) > 0.5 || abs(w.frame.width - size.width) > 0.5 else { return }
    let top = w.frame.maxY
    w.setFrame(NSRect(x: w.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
  }
}

/// Gospodarz widoku okna galerii: rozmiar daje okno. Pierwszy klik w nieaktywne okno tylko je aktywuje (nie trafia
/// w przełącznik ani w przycisk zgody); uprząż kadrów, która nie aktywuje aplikacji, włącza `firstClick`.
final class GalleryClassicHost: NSHostingView<GalleryWindowRoot> {
  static var firstClick = false
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { Self.firstClick }
}

final class GalleryWindow: NSObject, NSWindowDelegate {
  private static var current: GalleryWindow?
  let window: GalleryPanel
  let host: GalleryHost

  @discardableResult
  static func show(port: Int = AppConfig.paths.port) -> GalleryWindow {
    let w = current ?? GalleryWindow(controller: GlaukaDeskController(port: port))
    let fresh = current == nil
    current = w
    if fresh {
      let screens = NSScreen.screens.map(\.visibleFrame)
      let f = GlaukaDeskPlacement.frame(size: w.window.frame.size, saved: nil, screens: screens, mouse: NSEvent.mouseLocation)
      w.window.setFrameTopLeftPoint(NSPoint(x: f.minX, y: f.maxY))
    }
    // Okno stoi na ekranie z kursorem (`GlaukaDeskPlacement`), więc bez przenoszenia na ekran główny.
    WindowRegistry.shared.show(w.window, kind: .gallery, place: false)
    w.host.controller.refresh()
    log("glauka.gallery show")
    return w
  }

  /// Galeria na Work, na wpisie `entry` (odnośnik pod odpowiedzią Glauki o historii); nil = lista wpisów.
  static func showWork(entry: String?) {
    let w = show()
    w.host.controller.pendingWorkEntry = entry
    w.host.perform(.openSection(.work))
  }

  init(controller: GlaukaDeskController) {
    host = GalleryHost(controller: controller)
    window = GalleryPanel.classic(size: WindowTokens.Classic.size, title: GlaukaDeskText.title)
    super.init()
    window.host = host
    window.sharingType = .readOnly
    window.delegate = self
    window.contentView = GalleryClassicHost(rootView: GalleryWindowRoot(host: host))
    host.close = { [weak self] in self?.window.close() }
    GlaukaShareGuard.shared.register(window, as: .desk)
  }

  func windowDidBecomeKey(_ notification: Notification) { host.controller.refresh() }

  func windowWillClose(_ notification: Notification) {
    if GalleryWindow.current === self { GalleryWindow.current = nil }
  }
}

// MARK: widok

/// Korzeń okna.
struct GalleryWindowRoot: View {
  @ObservedObject var host: GalleryHost
  var body: some View { GalleryWindowView(host: host, controller: host.controller) }
}

struct GalleryWindowView: View {
  @ObservedObject var host: GalleryHost
  @ObservedObject var controller: GlaukaDeskController
  typealias T = WindowTokens.Classic

  private var gallery: GalleryModel { controller.gallery }

  var body: some View {
    let hints = GalleryHost.keyHints()
    VStack(spacing: 0) {
      Rectangle().fill(ClassicUI.line).frame(height: 1)
      HStack(spacing: 0) {
        sidebar
        Rectangle().fill(ClassicUI.line).frame(width: 1)
        VStack(alignment: .leading, spacing: 0) {
          ScrollViewReader { proxy in
            ScrollView(.vertical) {
              page
                .padding(.top, T.pageTop)
                .padding(.horizontal, T.pageSide)
                .padding(.bottom, T.pageTop)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: host.nav.focus) { _, f in
              guard host.keyboard, let f else { return }
              DispatchQueue.main.async { proxy.scrollTo(f) }
            }
          }
          unsavedBar
          if hints { keyLine.padding(.horizontal, T.pageSide).padding(.vertical, 8) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .frame(minWidth: T.size.width, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    .background(ClassicUI.fill)
    .environment(\.surfaceKeyHints, hints)
  }

  /// Karta doradcy ze szkicem (przełącznik kontekstu, usunięta ścieżka): pasek pod stroną, zawsze widoczny.
  @ViewBuilder private var unsavedBar: some View {
    if case .agent = host.nav.screen, gallery.edit != nil {
      Rectangle().fill(ClassicUI.line).frame(height: 1)
      HStack(spacing: 10) {
        Text(verbatim: "Not saved yet.").font(ClassicUI.body()).foregroundStyle(ClassicUI.amber)
        Spacer(minLength: 0)
        button("Discard", .quiet) { host.click(.discard) }
        button(gallery.saving ? "Saving…" : "Save", .primary, disabled: gallery.saving) { host.click(.save) }
      }
      .padding(.horizontal, T.pageSide).padding(.vertical, 10)
    }
  }

  // MARK: pasek boczny

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(GalleryPage.allCases, id: \.self) { p in
        let on = host.nav.page == p
        Button { host.select(p) } label: {
          HStack(spacing: 0) {
            Text(verbatim: p.title).font(ClassicUI.body(on ? .semibold : .regular))
              .foregroundStyle(on ? ClassicUI.text : ClassicUI.sideText)
            Spacer(minLength: 0)
          }
          .padding(.vertical, 7).padding(.horizontal, 10)
          .background(RoundedRectangle(cornerRadius: T.sideRadius, style: .continuous).fill(on ? ClassicUI.sideOn : Color.clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!host.canSelect(p))
        .opacity(host.canSelect(p) ? 1 : 0.45)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 10).padding(.horizontal, 8)
    .frame(width: T.sidebarWidth)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(ClassicUI.side)
  }

  // MARK: strona

  /// Powrót nad tytułem („‹ Agents”), tytuł strony, wartość po prawej.
  private var heading: (back: String?, title: String, value: String) {
    switch host.nav.screen {
    case .list: return (nil, GalleryPage.agents.title, "")
    case let .agent(id):
      let a = gallery.list.advisors.first { $0.id == id } ?? Advisor.host
      return (GalleryPage.agents.title, a.name, GalleryClassic.capitalized(GalleryRows.headerValue(a, gallery)))
    case let .edit(id):
      return (gallery.list.advisors.first { $0.id == id }?.name ?? GalleryPage.agents.title, "First prompt", "")
    case .newAgent: return (GalleryPage.agents.title, "New agent", "")
    case .work:
      let w = controller.work
      switch w.screen {
      case .list: return (nil, GalleryPage.work.title, w.loaded && !w.isEmpty ? w.countLabel : "")
      case let .entry(id): return (GalleryPage.work.title, w.entry(id)?.title ?? "", GalleryClassic.capitalized(w.entry(id)?.outcome.word ?? ""))
      case .scope, .confirm: return (GalleryPage.work.title, "Delete work history", "")
      }
    }
  }

  private var page: some View {
    let h = heading
    return VStack(alignment: .leading, spacing: 0) {
      if let back = h.back {
        Button { host.escape() } label: {
          Text(verbatim: "‹ " + back).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .padding(.bottom, 6)
      }
      HStack(alignment: .firstTextBaseline, spacing: T.rowGap) {
        Text(verbatim: h.title).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if !h.value.isEmpty { Text(verbatim: h.value).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted).fixedSize() }
      }
      content(host.rows).padding(.top, 6)
    }
  }

  @ViewBuilder private func content(_ rows: [GalleryRow]) -> some View {
    switch host.nav.screen {
    case .list: list(rows)
    case let .agent(id): card(id, rows)
    case .edit: edit
    case .newAgent: newAgent
    case .work:
      if let w = controller.workAvailable == false ? nil : controller.work {
        GalleryWorkClassicView(model: w, actions: controller.workActions, now: controller.now, showFocus: host.keyboard)
      } else {
        sentence(GlaukaDeskTab.work.emptyNote ?? "")
      }
    }
  }

  // MARK: lista

  @ViewBuilder private func list(_ rows: [GalleryRow]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      switch gallery.availability {
      case .unreachable: sentence(GalleryFailure.unreachable.sentence)
      case .oldService: sentence(GlaukaDeskText.oldService)
      case .loading: sentence("Asking the background service…")
      case .ready: sentence(GalleryClassic.inMenuSentence(gallery))
      }
      let agents = rows.filter { if case .agent = $0.kind { return true }; return false }
      ForEach(rows) { r in
        if case .agent = r.kind, r.id == agents.first?.id { groupTitle(GalleryClassic.hostSection) }
        if agents.count > 1, r.id == agents.dropFirst().first?.id { groupTitle(GalleryClassic.advisorsSection) }
        rowView(r)
      }
      if gallery.availability == .ready, gallery.rows.count == 1 {
        sentence("No advisors yet. An advisor gives you a second opinion; add one with New agent.").padding(.top, 4)
      }
      notice
    }
  }

  private func groupTitle(_ t: String) -> some View {
    Text(verbatim: t).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.muted)
      .padding(.top, 18).padding(.bottom, 2)
  }

  private func sentence(_ t: String, tone: ClassicLine.Tone = .muted) -> some View {
    ClassicLines(lines: [ClassicLine(t, tone)], font: ClassicUI.body()).padding(.top, 4)
  }

  private func advisor(_ id: String) -> Advisor? {
    gallery.list.advisors.first { $0.id == id } ?? (id == Advisor.hostId ? Advisor.host : nil)
  }

  /// Wiersz okna: wygląd zależny od rodzaju (te same wiersze i skutki co klawiatura). Wypełnienie fokusu tylko po
  /// strzałkach.
  private func rowView(_ r: GalleryRow) -> some View {
    let on = host.keyboard && host.nav.focused(in: host.rows)?.id == r.id
    return rowBody(r)
      .padding(.horizontal, 8)
      .background(RoundedRectangle(cornerRadius: T.sideRadius, style: .continuous).fill(on ? ClassicUI.sideOn : Color.clear))
      .padding(.horizontal, -8)
      .padding(.top, r.groupStart && r.kind != .vault ? 10 : 0)
      .id(r.id)
  }

  @ViewBuilder private func rowBody(_ r: GalleryRow) -> some View {
    switch r.kind {
    case let .agent(id):
      if let a = advisor(id) { agentRow(a) }
    case .newAgent:
      ClassicRow(title: "Add an advisor", lines: [ClassicLine(r.help)]) { button("New agent", .secondary) { host.click(.newAgent) } }
    case let .section(t):
      // Work stoi w pasku bocznym; Your prompts, Vault i Sent (gdy włączone) otwierają okno warstw.
      if t != .work {
        ClassicRow(title: GalleryClassic.title(r), lines: [ClassicLine(r.help)]) { button("Open", .secondary) { host.click(.openSection(t)) } }
      }
    case .install:
      ClassicRow(mark: .attention, title: GalleryClassic.capitalized(NeedsClaude.label), lines: [ClassicLine(r.help)]) {
        button(NeedsClaude.install, .secondary) { host.click(.install) }
      }
    case .retry:
      // Zdanie o usłudze stoi nad listą; tu sam przycisk.
      HStack(spacing: 0) { button("Try again", .secondary) { host.click(.retry) }; Spacer(minLength: 0) }
        .padding(.vertical, T.rowPad)
    case let .confirm(what): confirmRow(r, what: what)
    case .inMenu: inMenuRow(r)
    case .prompt: promptRow(r)
    case .vault: switchRow(r, on: r.value == "on") { host.click(.setVault($0)) }
    case .recent: switchRow(r, on: r.value == "on") { host.click(.setRecent($0)) }
    case let .path(p): pathRow(r, path: p)
    case .addPath: addPathRow(r)
    case .duplicate:
      ClassicRow(title: "Duplicate", lines: [ClassicLine(r.help)]) {
        button("Duplicate", .secondary) { if case let .agent(id) = host.nav.screen { host.click(.duplicate(id)) } }
      }
    case let .layer(id): layerRow(r, id: id)
    }
  }

  private func button(_ word: String, _ role: MOButtonRole, disabled: Bool = false, run: @escaping () -> Void) -> some View {
    Button(action: run) { Text(verbatim: word) }
      .moButton(role, size: .small, arrow: false)
      .fixedSize()
      .fullOutline(role == .secondary)
      .focusable(false)
      .disabled(disabled)
  }

  /// Glauka i doradcy: cała postać, nazwa, pełne zdania, przełącznik „w menu” (Glauka zawsze włączona), „›” otwiera kartę.
  private func agentRow(_ a: Advisor) -> some View {
    let block = gallery.toggleBlock(a)
    var lines = [ClassicLine(a.perspective)]
    if a.state != .ready { lines.append(ClassicLine(GalleryRows.warning(a), .amber)) }
    if !a.isHost, !a.enabled, a.state == .ready, let block { lines.append(ClassicLine(block)) }
    if gallery.needsClaude, a.enabled, !a.isHost { lines.append(ClassicLine(NeedsClaude.advisorsShort)) }
    return HStack(alignment: .center, spacing: T.rowGap) {
      Button { host.click(.openAgent(a.id)) } label: {
        HStack(alignment: .center, spacing: T.rowGap) {
          // Cała postać; bez obrazu puste miejsce, nigdy znak zastępczy.
          GlaukaAdvisorHead(advisor: a, size: GalleryFigure.listWidth)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: a.name).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
            ClassicLines(lines: lines)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .accessibilityLabel(([a.name] + lines.map(\.text)).joined(separator: ", "))
      if a.isHost {
        Text(verbatim: "Always on").font(ClassicUI.help()).foregroundStyle(ClassicUI.muted).fixedSize()
      } else {
        Toggle(isOn: Binding(get: { a.enabled }, set: { v in host.click(.toggleMenu(a.id, on: v)) })) { Text(verbatim: a.name) }
          .toggleStyle(SettingsSwitchStyle())
          .disabled(!a.enabled && block != nil)
          .accessibilityLabel("\(a.name) in the menu")
      }
      Button { host.click(.openAgent(a.id)) } label: {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(ClassicUI.muted)
          .frame(width: 14, height: 28).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .accessibilityLabel("Open \(a.name)")
    }
    .padding(.vertical, T.rowPad)
  }

  // MARK: karta

  @ViewBuilder private func card(_ id: String, _ rows: [GalleryRow]) -> some View {
    let a = advisor(id) ?? Advisor.host
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 16) {
        // Cała postać (arkusz albo karta); bez obrazu nic, nigdy znak zastępczy.
        if GlaukaAdvisorHead.figure(a) != nil { GlaukaAdvisorHead(advisor: a, size: GalleryFigure.cardClassicWidth) }
        VStack(alignment: .leading, spacing: 4) {
          Text(verbatim: a.perspective).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          if a.isHost {
            Text(verbatim: "Writes your prompts. Never sends without you. Its prompt has three parts; open one to read or change it.")
              .font(ClassicUI.help()).foregroundStyle(ClassicUI.muted).fixedSize(horizontal: false, vertical: true)
          }
          if !a.unknownFields.isEmpty {
            Text(verbatim: "\(a.unknownFields.count) unknown field\(a.unknownFields.count == 1 ? "" : "s") in persona.md: " + a.unknownFields.joined(separator: ", "))
              .font(ClassicUI.help()).foregroundStyle(ClassicUI.muted).fixedSize(horizontal: false, vertical: true)
          }
          if gallery.needsClaude, a.enabled, !a.isHost {
            Text(verbatim: NeedsClaude.advisorsShort).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.top, 8).padding(.bottom, 6)
      if a.state == .broken { sentence(GalleryRows.warning(a), tone: .amber) }
      ForEach(rows) { r in
        if r.kind == .vault { groupTitle("Context") }
        rowView(r)
      }
      if let w = gallery.clipWarning(id) { sentence(w, tone: .amber) }
      notice
    }
  }

  /// Wyjście ze stanu ochronnego: zdanie, cała treść, której dotyczy zgoda, i jeden przycisk bez fokusu klawiatury.
  private func confirmRow(_ r: GalleryRow, what: String) -> some View {
    let a = host.nav.screen.agentId.flatMap(advisor)
    let content = r.help.components(separatedBy: "\n").map { ClassicLine($0, .text) }
    return VStack(alignment: .leading, spacing: 6) {
      ClassicRow(mark: .attention, title: a.map(GalleryRows.warning) ?? "", lines: []) {
        button(GalleryClassic.capitalized(r.label), .secondary) {
          if case let .agent(id) = host.nav.screen { host.click(.confirm(id: id, what: what)) }
        }
      }
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(content.enumerated()), id: \.offset) { _, l in
          Text(verbatim: l.text).font(what == "paths" ? GalleryClassicFont.path : ClassicUI.help()).foregroundStyle(l.color)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
      }
      .padding(.leading, 32).padding(.bottom, 6)
    }
  }

  private func inMenuRow(_ r: GalleryRow) -> some View {
    let a = host.nav.screen.agentId.flatMap(advisor)
    let blocked = a.map { !$0.enabled && gallery.toggleBlock($0) != nil } ?? true
    return ClassicRow(title: GalleryClassic.title(r), lines: [ClassicLine(r.help)]) {
      Toggle(isOn: Binding(get: { a?.enabled ?? false }, set: { v in if let a { host.click(.toggleMenu(a.id, on: v)) } })) {
        Text(verbatim: GalleryClassic.title(r))
      }
      .toggleStyle(SettingsSwitchStyle())
      .disabled(blocked)
      .accessibilityLabel(GalleryClassic.title(r))
    }
  }

  private func switchRow(_ r: GalleryRow, on: Bool, set: @escaping (Bool) -> Void) -> some View {
    ClassicRow(title: GalleryClassic.title(r), lines: [ClassicLine(r.help)]) {
      Toggle(isOn: Binding(get: { on }, set: set)) { Text(verbatim: GalleryClassic.title(r)) }
        .toggleStyle(SettingsSwitchStyle())
        .accessibilityLabel(GalleryClassic.title(r))
    }
  }

  /// Pierwszy prompt: rozmiar, sześć wierszy treści (nieprzeczytany cały), „Copy path” i „Edit”.
  private func promptRow(_ r: GalleryRow) -> some View {
    let a = host.nav.screen.agentId.flatMap(advisor)
    let text = (a?.promptText ?? "").isEmpty ? "Empty prompt." : (a?.promptText ?? "")
    return HStack(alignment: .top, spacing: T.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: GalleryClassic.title(r)).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        Text(verbatim: "persona.md · " + r.value).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
        Text(verbatim: text).font(ClassicUI.help()).foregroundStyle(ClassicUI.sideText)
          .lineSpacing(2)
          .lineLimit(a?.state == .pausedUnread ? nil : GalleryFigure.promptLines)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let p = a?.promptPath { copyButton(p) }
      if let a { button("Edit", .secondary) { host.click(.editPrompt(a.id)) } }
    }
    .padding(.vertical, T.rowPad)
  }

  private func copyButton(_ path: String) -> some View {
    let label = gallery.copyLabel(path, now: controller.now)
    return button(label, .secondary) { host.click(.copyPath(path)) }
  }

  /// Ścieżka kontekstu: cała ścieżka (zawijana, nigdy ucięta), stan, „Copy path” i „Remove”.
  private func pathRow(_ r: GalleryRow, path: String) -> some View {
    let tone: ClassicLine.Tone = r.tone == .failed ? .red : (r.tone == .waiting ? .amber : .muted)
    return HStack(alignment: .center, spacing: T.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: path).font(GalleryClassicFont.path).foregroundStyle(ClassicUI.text)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if !r.value.isEmpty { ClassicLines(lines: [ClassicLine(GalleryClassic.capitalized(r.value), tone)]) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      copyButton(path)
      button("Remove", .quiet) { host.click(.removePath(path)) }
    }
    .padding(.vertical, T.rowPad)
  }

  private func addPathRow(_ r: GalleryRow) -> some View {
    let a = host.nav.screen.agentId.flatMap(advisor)
    let full = (gallery.edit?.paths.count ?? a?.paths.count ?? 0) >= AdvisorEdit.maxPaths
    return ClassicRow(title: "Files and folders", lines: [ClassicLine(r.help)]) {
      button("Add path…", .secondary, disabled: full) { host.click(.addPath) }
    }
  }

  /// Warstwa promptu Glauki (Rules, Character, Your style): plik i rozmiar, pierwsze trzy wiersze, „Edit” albo „View”.
  private func layerRow(_ r: GalleryRow, id: String) -> some View {
    let l = controller.model.snapshot?.layers.first { $0.id == id }
    let editable = l?.editable ?? false
    let note = editable ? (l.map { "\($0.note) · \(GlaukaDeskText.grouped($0.bytes)) of \(GlaukaDeskText.grouped($0.max)) bytes" } ?? r.value)
      : "Built into modularOS. Read only."
    return HStack(alignment: .top, spacing: T.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: GalleryClassic.title(r)).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        Text(verbatim: note).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
        Text(verbatim: r.help).font(ClassicUI.help()).foregroundStyle(ClassicUI.sideText)
          .lineSpacing(2).lineLimit(GalleryFigure.helpLines).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      button(GalleryClassic.layerButton(editable: editable), .secondary) { host.click(.editLayer(id)) }
    }
    .padding(.vertical, T.rowPad)
  }

  @ViewBuilder private var notice: some View {
    if let n = gallery.notice { sentence(n).padding(.top, 8) }
    if let p = gallery.editProblem { sentence(p, tone: .red).padding(.top, 8) }
  }

  // MARK: edycja i nowy agent

  @ViewBuilder private var edit: some View {
    if let e = gallery.edit {
      VStack(alignment: .leading, spacing: 14) {
        field("Perspective", text: e.perspective, placeholder: "One sentence") { v in controller.galleryActions.change { $0.perspective = v } }
        promptEditor("First prompt", e.prompt) { v in controller.galleryActions.change { $0.prompt = v } }
        HStack(spacing: 10) {
          Text(verbatim: "\(GlaukaDeskText.grouped(GlaukaDeskText.bytes(e.prompt))) of \(GlaukaDeskText.grouped(AdvisorEdit.maxPromptBytes)) bytes")
            .font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
          Spacer(minLength: 0)
          button("Cancel", .quiet) { host.click(.discard) }
          button(gallery.saving ? "Saving…" : "Save", .primary, disabled: gallery.saving) { host.click(.save) }
        }
        notice
      }
      .padding(.top, 8)
    } else {
      sentence("Saved.")
    }
  }

  @ViewBuilder private var newAgent: some View {
    if let e = gallery.newAgent {
      let act = controller.galleryActions
      VStack(alignment: .leading, spacing: 14) {
        sentence("An advisor gives you a second opinion. It never sends anything; Glauka writes and you send.")
        field("Name", text: e.name, placeholder: "e.g. Skeptic") { v in act.changeNew { $0.name = v } }
        field("Perspective", text: e.perspective, placeholder: "One sentence") { v in act.changeNew { $0.perspective = v } }
        promptEditor("First prompt", e.prompt) { v in act.changeNew { $0.prompt = v } }
        VStack(alignment: .leading, spacing: 6) {
          Text(verbatim: "Color").font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
          HStack(spacing: 8) {
            ForEach(AdvisorColor.allCases, id: \.rawValue) { c in
              let on = e.color == c
              Button { act.changeNew { $0.color = c } } label: {
                Text(verbatim: GalleryClassic.capitalized(c.rawValue)).font(ClassicUI.body(on ? .semibold : .regular))
                  .foregroundStyle(on ? ClassicUI.text : ClassicUI.sideText)
                  .padding(.horizontal, 10).frame(height: 26)
                  .background(Capsule().fill(on ? ClassicUI.sideOn : Color.clear))
                  .overlay(Capsule().strokeBorder(ClassicUI.controlLine, lineWidth: 1))
                  .contentShape(Capsule())
              }
              .buttonStyle(.plain)
              .fullOutline()
              .focusable(false)
              .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
          }
        }
        HStack(spacing: 10) {
          Text(verbatim: e.problem ?? "Starts off. Turn it on to put it in the menu. It never sends anything.")
            .font(ClassicUI.help()).foregroundStyle(e.problem == nil ? ClassicUI.muted : ClassicUI.amber)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          button("Cancel", .quiet) { host.click(.discard) }
          button(gallery.saving ? "Creating…" : "Create", .primary, disabled: e.problem != nil || gallery.saving) { host.click(.save) }
        }
        notice
      }
      .padding(.top, 4)
    }
  }

  /// Pole jednowierszowe: podpis nad polem, pole na tle kontrolki z obrysem.
  private func field(_ label: String, text: String, placeholder: String, set: @escaping (String) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: label).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
      TextField(placeholder, text: Binding(get: { text }, set: set))
        .textFieldStyle(.plain).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
        .padding(.horizontal, 10).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
    }
  }

  private func promptEditor(_ label: String, _ text: String, set: @escaping (String) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: label).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
      TextEditor(text: Binding(get: { text }, set: set))
        .font(ClassicUI.body()).scrollContentBackground(.hidden).foregroundStyle(ClassicUI.text)
        .padding(8)
        .frame(height: CGFloat(GalleryFigure.editorLines) * 18 + 16)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
    }
  }

  // MARK: legenda klawiszy

  @ViewBuilder private var keyLine: some View {
    if host.nav.screen == .work {
      SurfaceKeyLine(line: SurfaceYield.keyLine(workKeys, width: T.pageColumn), singleGap: true) { k in tapWorkKey(k) }
    } else {
      SurfaceKeyLine(line: SurfaceYield.keyLine(host.keyLine, width: T.pageColumn), singleGap: true) { k in host.tapKey(k) }
    }
  }

  /// Linia klawiszy Work bez pozycji, które tylko wracały (`esc`, `esc back`): wraca „‹ Work”.
  private var workKeys: GlaukaKeyLine {
    let k = controller.work.keys
    let drop: (GlaukaSurface.Key) -> Bool = { $0.key == "esc" && ($0.word.isEmpty || $0.word == "back") }
    return GlaukaKeyLine(k.left.filter { !drop($0) }, k.right.filter { !drop($0) })
  }

  private func tapWorkKey(_ k: GlaukaSurface.Key) {
    let a = controller.workActions
    switch k.key {
    case "⌘⌫": if case .confirm = controller.work.screen { a.confirm() } else { a.askDelete() }
    case "↵": a.key(.enter, false)
    case "esc": host.escape()
    case "⌘R": a.key(.commandR, false)
    case "←→": a.key(.right, false)
    case "↑↓": a.key(.down, false)
    default: break
    }
  }
}

/// Pismo ścieżek w oknie klasycznym (maszynowe tylko dla ścieżek).
enum GalleryClassicFont {
  static let path: Font = .system(size: WindowTokens.Classic.helpSize, design: .monospaced)
}

private extension GalleryScreen {
  var agentId: String? { if case let .agent(id) = self { return id }; return nil }
}

/// Wymiary postaci z tokenów: w wierszu wysokość wiersza, w karcie cztery wiersze treści (proporcja komórki 192 × 208).
enum GalleryFigure {
  static let aspect: CGFloat = 192.0 / 208.0
  static var rowWidth: CGFloat { WindowTokens.rowHeight * aspect }
  static var cardWidth: CGFloat { SurfaceTokens.bodyLeading * 4 * aspect }
  /// Okno klasyczne: postać w wierszu listy i w karcie.
  static let listWidth: CGFloat = 34
  static let cardClassicWidth: CGFloat = 84
  /// Pomoc zwykłego wiersza: najwyżej trzy wiersze; pomoc zgody i promptu bez limitu.
  static let helpLines = 3
  static let promptLines = 6
  static let editorLines = 8
}
