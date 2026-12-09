// Okno „Update modularOS” w prostym stylu okien (tokeny `WindowTokens.Classic`, krój systemowy): standardowy pasek
// tytułu, tytuł ekranu, pełne zdania zawijane przez układ, lista zmian jako zwykłe linie (kody zmian i dziennik
// zwinięte pod „Details”) i kapsułki akcji w stopce. Ekrany: potwierdzenie z listą zmian, postęp, błąd, gotowe po
// restarcie (opcjonalnie wtyczka Obsidiana), pytanie o restart („Restart now” / „Later”), powrót do poprzedniej wersji
// i krótki komunikat. Kapsułki nie biorą fokusu klawiatury i żadna nie jest domyślna: z klawiatury okno bierze tylko
// `esc` (wyjście z ekranu, przy pytaniu o restart „Later”) i ⌘W (`GitUpdatePanel`, `UpdateKeys.classic`). Logika
// ekranu jest w `GitUpdater` (Updates/GitUpdater.swift); kompiluje ten plik też uprząż próby aktualizacji.
import AppKit
import MOCore
import SwiftUI

/// Stan wtyczki na ekranie „gotowe”.
enum GitUpdatePluginState: Equatable {
  case offered
  case running
  case done(String)
  case failed(String)
}

enum GitUpdateScreen: Equatable {
  case confirm(GitUpdateCheck)
  /// Postęp + szacunek czasu („About 4 minutes left (1 minute so far).”).
  case progress(GitUpdateProgress, estimate: String)
  case failed(sentence: String, errorClass: String, log: String, lines: [String])
  case done(GitUpdateOutcome, plugin: GitUpdatePluginState?)
  case message(title: String, text: String)
  /// „A new version of modularOS is ready” / „Go back to the previous version?” — Restart now / Later.
  case restart(RestartPrompt)

}

enum GitUpdateAction {
  case update, notNow, hide, cancel, copy(String), showLog(String), close, updatePlugin, restartNow, later
}

final class GitUpdateModel: ObservableObject {
  @Published var screen: GitUpdateScreen
  /// Tytuły zmian gotowej wersji (pytanie o restart: „what changed”).
  @Published var changes: [String] = []
  init(_ s: GitUpdateScreen) { screen = s }

  var layout: GitUpdateLayout { GitUpdateLayout.make(screen, changes: changes) }

  /// Klawisz okna; zwraca skutek do wykonania (nil = nic), czy zamknąć okno i czy klawisz obsłużono. Okno w prostym
  /// stylu bierze z klawiatury wyłącznie `esc` (wyjście z ekranu) i ⌘W; Enter, spacja, Tab i strzałki niczego nie
  /// uruchamiają (`UpdateKeys.classic`).
  func key(_ k: UpdateKey, isRepeat: Bool) -> (GitUpdateAction?, close: Bool, handled: Bool) {
    let l = layout
    switch UpdateKeys.classic(k, isRepeat: isRepeat, escape: l.escape) {
    case .close?: return (nil, true, true)
    case let .perform(a)?: return (l.action(a), false, true)
    case nil: return (nil, false, k != .other)
    }
  }

  /// Klik w przycisk okna: jeden klik uruchamia przycisk, o ile jest aktywny (`UpdateKeys.press`).
  func press(_ r: UpdateRow) -> GitUpdateAction? {
    if case let .perform(a)? = UpdateKeys.press(r) { return layout.action(a) }
    return nil
  }
}

/// Część ekranu w kolejności rysowania.
enum GitUpdatePart: Equatable {
  case title(String)
  case lead(String)
  case note(String)
  case sign(String, String, GitUpdateTone)
  /// Zmiana: kod (widoczny tylko pod „Details”) i tytuł (zwykła linia).
  case change(sha: String, title: String)
  /// Wiersze dziennika (pod „Details”).
  case stream([String])
  case gap
}

enum GitUpdateTone: Equatable { case value, waiting, failed, text }

/// Ekran okna: części (zdania, zmiany, dziennik), przyciski w kolejności z ekranu i akcja `esc`.
struct GitUpdateLayout: Equatable {
  var parts: [GitUpdatePart]
  var rows: [UpdateRow]
  var escape: UpdateRow.Act
  /// Dane akcji z argumentem (kopiowanie szczegółów, dziennik).
  var details = ""
  var log = ""

  /// Na ekranie postępu pod „Details” widać ostatnie wiersze dziennika.
  static let streamLines = 8

  func action(_ a: UpdateRow.Act) -> GitUpdateAction {
    switch a {
    case .update: return .update
    case .notNow: return .notNow
    case .hide: return .hide
    case .cancel: return .cancel
    case .copy: return .copy(details)
    case .showLog: return .showLog(log)
    case .close: return .close
    case .updatePlugin: return .updatePlugin
    case .restartNow: return .restartNow
    case .later: return .later
    }
  }

  /// Tytuł ekranu (pierwsza część `.title`).
  var title: String? {
    for p in parts { if case let .title(t) = p { return t } }
    return nil
  }

  /// Zwinięte pod „Details”: kody zmian, wiersze dziennika i ścieżka logu.
  var hasDetails: Bool {
    !log.isEmpty || parts.contains { p in
      switch p {
      case .stream: return true
      case let .change(sha, _): return !sha.isEmpty
      default: return false
      }
    }
  }

  /// Przycisk główny (kapsułka w kremie, skrajnie po prawej): ten, który restartuje, a bez niego ostatni.
  var primary: String? { (rows.first { $0.deliberate } ?? rows.last)?.id }

  /// Kolejność kapsułek w stopce: pozostałe w kolejności ekranu, główny na końcu.
  var footer: [UpdateRow] {
    let p = primary
    return rows.filter { $0.id != p } + rows.filter { $0.id == p }
  }

  static func make(_ s: GitUpdateScreen, changes: [String]) -> GitUpdateLayout {
    switch s {
    case let .confirm(c):
      var parts: [GitUpdatePart] = [.title(GitUpdateCopy.confirmTitle),
                                    .lead(GitUpdateCopy.confirmLead(changes: c.changes, installed: c.installed, branch: c.branch))]
      parts += changeParts(c.titles)
      parts += [.gap, .note(GitUpdateCopy.timeEstimate(firstBuild: c.firstBuild) + " " + GitUpdateCopy.confirmNote)]
      let rows = [UpdateRow(.update, GitUpdateCopy.updateAndRestart, deliberate: true),
                  UpdateRow(.notNow, GitUpdateCopy.notNow)]
      return GitUpdateLayout(parts: parts, rows: rows, escape: .notNow)
    case let .progress(p, estimate):
      var rows: [UpdateRow] = []
      if p.stage.map(GitUpdateView.cancellable) ?? true { rows.append(UpdateRow(.cancel, GitUpdateCopy.cancelUpdate)) }
      rows.append(UpdateRow(.hide, GitUpdateCopy.hide))
      var parts: [GitUpdatePart] = [.title(GitUpdateCopy.progressTitle), .sign("…", GitUpdateCopy.stageText(p.stage), .text),
                                    .note(estimate)]
      if !p.lines.isEmpty { parts.append(.stream(Array(p.lines.suffix(streamLines)))) }
      return GitUpdateLayout(parts: parts, rows: rows, escape: .hide)
    case let .failed(sentence, cls, log, lines):
      var parts: [GitUpdatePart] = [.title(GitUpdateCopy.failedTitle), .sign("!", sentence, .failed)]
      if !GitUpdateCopy.saysCurrentIsSafe(sentence) { parts.append(.note(GitUpdateCopy.stillInstalled)) }
      if !lines.isEmpty { parts.append(.stream(Array(lines.suffix(streamLines)))) }
      var rows: [UpdateRow] = []
      if !log.isEmpty { rows.append(UpdateRow(.showLog, GitUpdateCopy.showLog, help: log)) }
      rows.append(UpdateRow(.copy, GitUpdateCopy.copyDetails))
      rows.append(UpdateRow(.close, GitUpdateCopy.close))
      var l = GitUpdateLayout(parts: parts, rows: rows, escape: .close)
      l.details = GitUpdateView.details(sentence, cls, log, lines)
      l.log = log
      return l
    case let .done(o, plugin):
      var parts: [GitUpdatePart] = [.title(GitUpdateCopy.doneTitle), .lead(GitUpdateCopy.doneSentence(to: o.to, changes: o.changes))]
      var rows: [UpdateRow] = []
      if let plugin {
        parts += [.gap, .sign("·", GitUpdateCopy.pluginChanged, .text)]
        if let v = o.vault, !v.isEmpty { parts.append(.note((v as NSString).abbreviatingWithTildeInPath)) }
        if plugin == .offered { parts.append(.note(GitUpdateCopy.pluginWhat)) }
        if let n = o.googleAccounts, n > 0, plugin == .offered { parts.append(.sign("!", GitUpdateCopy.pluginGoogleWarning(n), .waiting)) }
        switch plugin {
        case .offered, .running: break
        case let .done(t): parts.append(.sign("✓", t, .value))
        case let .failed(t): parts.append(.sign("!", t, .failed))
        }
        if plugin == .offered || plugin == .running {
          rows.append(UpdateRow(.updatePlugin, plugin == .running ? "Updating the plugin…" : GitUpdateCopy.updatePlugin,
                                enabled: plugin != .running))
        }
      }
      rows.append(UpdateRow(.close, GitUpdateCopy.close))
      return GitUpdateLayout(parts: parts, rows: rows, escape: .close)
    case let .message(t, x):
      return GitUpdateLayout(parts: [.title(t), .lead(x)], rows: [UpdateRow(.close, GitUpdateCopy.ok)], escape: .close)
    case let .restart(p):
      var parts: [GitUpdatePart] = [.title(p.title), .lead(p.lead), .note(p.agents)]
      if p.kind == .update, !changes.isEmpty {
        parts += [.gap, .note(UpdateCardContent.whatChanged.prefix(1).uppercased() + UpdateCardContent.whatChanged.dropFirst())]
        parts += changeParts(changes).dropFirst()
      }
      let rows = [UpdateRow(.restartNow, p.confirm, deliberate: true), UpdateRow(.later, p.cancel)]
      return GitUpdateLayout(parts: parts, rows: rows, escape: p.kind == .update ? .later : .close)
    }
  }

  /// Zmiany jako zwykłe linie (kod tylko pod „Details”); ponad 8 — „+N more”.
  static func changeParts(_ titles: [String]) -> [GitUpdatePart] {
    guard !titles.isEmpty else { return [] }
    var out: [GitUpdatePart] = [.gap]
    for t in titles.prefix(8) {
      let (sha, rest) = GitUpdateLine.splitFirst(t)
      out.append(.change(sha: sha, title: rest))
    }
    if titles.count > 8 { out.append(.note(GitUpdateCopy.moreChanges(titles.count - 8))) }
    return out
  }
}

/// Korzeń okna (bez marginesu: okno ma własny pasek tytułu i cień systemu).
struct GitUpdateRoot: View {
  @ObservedObject var model: GitUpdateModel
  let perform: (GitUpdateAction) -> Void
  var close: () -> Void = {}
  var body: some View {
    GitUpdateView(model: model, perform: perform, close: close)
  }
}

struct GitUpdateView: View {
  @ObservedObject var model: GitUpdateModel
  let perform: (GitUpdateAction) -> Void
  var close: () -> Void = {}
  @State private var contentHeight: CGFloat = 0
  @State private var showDetails = false

  init(model: GitUpdateModel, perform: @escaping (GitUpdateAction) -> Void, close: @escaping () -> Void = {}) {
    self.model = model
    self.perform = perform
    self.close = close
  }

  static let width: CGFloat = 520
  /// Najwyższa część z treścią (nad stopką); dłuższa treść przewija się w środku.
  static let maxContent: CGFloat = 460
  static let side: CGFloat = 22

  var body: some View {
    let l = model.layout
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical, showsIndicators: contentHeight > Self.maxContent) {
        VStack(alignment: .leading, spacing: 0) {
          if let t = l.title {
            Text(verbatim: t).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
              .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
          }
          ForEach(Array(l.parts.enumerated()), id: \.offset) { _, p in part(p) }
          if l.hasDetails { details(l) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.side).padding(.top, 14).padding(.bottom, 4)
        .background(GeometryReader { g in Color.clear.preference(key: GitUpdateContentHeight.self, value: g.size.height) })
      }
      .frame(height: min(max(contentHeight, 1), Self.maxContent))
      .onPreferenceChange(GitUpdateContentHeight.self) { contentHeight = $0 }
      HStack(spacing: 10) {
        Spacer(minLength: 0)
        ForEach(l.footer) { r in button(r, primary: r.id == l.primary) }
      }
      .padding(.horizontal, Self.side).padding(.top, 14).padding(.bottom, 18)
    }
    .frame(width: Self.width, alignment: .leading)
    .background(ClassicUI.fill)
    .onChange(of: GitUpdateView.kind(model.screen)) { _, _ in showDetails = false }
  }

  // MARK: części

  @ViewBuilder private func part(_ p: GitUpdatePart) -> some View {
    switch p {
    case .title: EmptyView()
    case let .lead(t):
      paragraph(t, ClassicUI.text)
    case let .note(t):
      paragraph(t, ClassicUI.muted)
    case let .sign(s, t, tone):
      paragraph(t, s == "!" ? color(tone) : ClassicUI.text)
    case let .change(_, title):
      Text(verbatim: title).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .padding(.top, 2)
    case .stream:
      EmptyView()
    case .gap:
      Color.clear.frame(height: 8)
    }
  }

  private func paragraph(_ t: String, _ c: Color) -> some View {
    Text(verbatim: t).font(ClassicUI.body()).foregroundStyle(c)
      .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      .padding(.top, 4)
  }

  /// „Details”: kody zmian, ostatnie wiersze dziennika i ścieżka logu; zwinięte, rozwija je klik.
  private func details(_ l: GitUpdateLayout) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Button { showDetails.toggle() } label: {
        HStack(spacing: 5) {
          Image(systemName: showDetails ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
          Text(verbatim: GitUpdateView.detailsWord)
        }
      }
      .moButton(.quiet, size: .small, arrow: false)
      .focusable(false)
      if showDetails {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(Array(GitUpdateView.detailLines(l).enumerated()), id: \.offset) { _, line in
            Text(verbatim: line).font(ClassicUI.command()).foregroundStyle(ClassicUI.muted)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          }
        }
        .padding(.leading, 14)
      }
    }
    .padding(.top, 10)
  }

  /// Kapsułka akcji: jeden klik uruchamia; bez fokusu klawiatury i bez skrótu (Enter i spacja nic nie robią).
  private func button(_ r: UpdateRow, primary: Bool) -> some View {
    Button { if let a = model.press(r) { perform(a) } } label: { Text(verbatim: r.label) }
      .moButton(primary ? .primary : .secondary, size: .small, arrow: false)
      .fullOutline(!primary)
      .disabled(!r.enabled)
      .focusable(false)
      .help(r.help)
      .accessibilityLabel(r.label)
  }

  private func color(_ t: GitUpdateTone) -> Color {
    switch t {
    case .value: return ClassicUI.muted
    case .waiting: return ClassicUI.amber
    case .failed: return ClassicUI.red
    case .text: return ClassicUI.text
    }
  }

  static let detailsWord = "Details"

  /// Linie pod „Details”: zmiany z kodem, ostatnie wiersze dziennika, ścieżka logu.
  static func detailLines(_ l: GitUpdateLayout) -> [String] {
    var out: [String] = []
    for p in l.parts {
      switch p {
      case let .change(sha, title) where !sha.isEmpty: out.append(sha + "  " + title)
      case let .stream(lines): out += lines
      default: break
      }
    }
    if !l.log.isEmpty { out.append("log: " + (l.log as NSString).abbreviatingWithTildeInPath) }
    return out
  }

  /// Rodzaj ekranu (nowy rodzaj zwija „Details”; odświeżenie postępu nie).
  static func kind(_ s: GitUpdateScreen) -> Int {
    switch s {
    case .confirm: return 0
    case .progress: return 1
    case .failed: return 2
    case .done: return 3
    case .message: return 4
    case .restart: return 5
    }
  }

  // MARK: logika pomocnicza

  /// Do etapu „zamykam” można jeszcze przerwać (skrypt czyta plik `anuluj`).
  static func cancellable(_ s: GitUpdateStage) -> Bool {
    switch s {
    case .checking, .fetching, .building, .verifying, .storing: return true
    case .closing, .swapping, .launching: return false
    }
  }

  /// Treść „Copy details”: zdanie, klasa, log i ostatnie 40 wierszy.
  static func details(_ s: String, _ cls: String, _ log: String, _ lines: [String]) -> String {
    var out = [s, "class: \(cls)"]
    if !log.isEmpty { out.append("log: \(log)") }
    if !lines.isEmpty { out.append(""); out += lines.suffix(40) }
    return out.joined(separator: "\n")
  }
}

private struct GitUpdateContentHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Okno aktualizacji: standardowy pasek tytułu; z klawiatury bierze wyłącznie `esc` i ⌘W (`GitUpdateModel.key`).
/// Enter, spacja, Tab i strzałki są zjadane bez skutku i bez dźwięku.
final class GitUpdatePanel: NSWindow {
  weak var model: GitUpdateModel?
  var perform: (GitUpdateAction) -> Void = { _ in }
  private var lastHandled: (TimeInterval, UInt16)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// true = klawisz obsłużony przez okno. To samo zdarzenie (droga przez `performKeyEquivalent` i `sendEvent`) jest
  /// liczone raz.
  func route(_ e: NSEvent) -> Bool {
    guard e.type == .keyDown, let model else { return false }
    if let l = lastHandled, l.0 == e.timestamp, l.1 == e.keyCode { return true }
    let k = GitUpdatePanel.key(e)
    guard k != .other else { return false }
    let r = model.key(k, isRepeat: e.isARepeat)
    if r.handled { lastHandled = (e.timestamp, e.keyCode) }
    if r.close { close() }
    if let a = r.0 { perform(a) }
    return r.handled
  }

  override func sendEvent(_ e: NSEvent) {
    if route(e) { return }
    super.sendEvent(e)
  }

  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    if route(e) { return true }
    return super.performKeyEquivalent(with: e)
  }

  override func performClose(_ sender: Any?) { close() }
  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(performClose(_:)) ? true : super.validateMenuItem(item)
  }

  static func key(_ e: NSEvent) -> UpdateKey {
    let cmd = e.modifierFlags.contains(.command)
    switch e.keyCode {
    case 126: return .up
    case 125: return .down
    case 36, 76: return cmd ? .commandEnter : .enter
    case 49: return cmd ? .other : .space
    case 53: return .escape
    case 48: return .tab
    default:
      return cmd && e.charactersIgnoringModifiers?.lowercased() == "w" ? .commandW : .other
    }
  }
}

/// Gospodarz widoku okna z paskiem tytułu: pierwsze kliknięcie w nieaktywne okno trafia w przycisk; obszar treści ma
/// rozmiar widoku, a przy zmianie wysokości górna krawędź okna stoi.
final class ClassicFitHostingView<V: View>: NSHostingView<V> {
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
    guard size.width > 1, size.height > 1 else { return }
    let frame = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
    guard abs(w.frame.height - frame.height) > 0.5 || abs(w.frame.width - frame.width) > 0.5 else { return }
    let top = w.frame.maxY
    w.setFrame(NSRect(x: w.frame.minX, y: top - frame.height, width: frame.width, height: frame.height), display: true)
  }
}
