// „Delete everything…” w kroku Learn, w prostym stylu okien (tokeny `WindowTokens.Classic`, krój systemowy): tytuł,
// dwa przełączniki zakresu („Notes” domyślnie włączone, „Work history” domyślnie wyłączone) z pełnymi zdaniami pod
// nazwą, jedno zdanie skutku i dwie kapsułki: „Cancel” i przycisk usuwania, który nazywa to, co zniknie. Usuwa
// wyłącznie klik w ten przycisk: nie bierze fokusu klawiatury, nie jest przyciskiem domyślnym, a okno z klawiatury
// bierze tylko `esc` (zamknięcie bez usuwania, `LearnDelete.windowKey`). Logika i zdania: `MOCore/Hub/LearnDelete.swift`.
import AppKit
import MOCore
import SwiftUI

struct LearnDeleteView: View {
  @State var model: LearnDelete
  let done: (LearnDelete.Outcome) -> Void
  typealias T = WindowTokens.Classic

  static let width: CGFloat = 460

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: LearnDelete.windowTitle).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 10)
      row(0, LearnDelete.notesLabel, model.notesHelp, model.notes)
      Rectangle().fill(ClassicUI.line).frame(height: 1)
      row(1, LearnDelete.workLabel, model.workHelp, model.work)
      Text(verbatim: model.effect).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 12)
      HStack(spacing: 10) {
        Spacer(minLength: 0)
        Button { LearnDeleteView.press(.cancel, model, done) } label: { Text(verbatim: LearnDelete.cancelTitle) }
          .moButton(.secondary, size: .small, arrow: false)
          .fullOutline()
          .focusable(false)
        Button { LearnDeleteView.press(.delete, model, done) } label: {
          Text(verbatim: model.deleteTitle ?? "Delete")
        }
        .moButton(.primary, size: .small, arrow: false)
        .disabled(model.deleteTitle == nil)
        .focusable(false)
        .accessibilityLabel(model.deleteTitle ?? "Delete")
      }
      .padding(.top, 18)
    }
    .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 18)
    .frame(width: Self.width, alignment: .leading)
    .background(ClassicUI.fill)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(LearnDelete.windowTitle)
  }

  /// Wiersz z przełącznikiem: nazwa, pełne zdanie pod nią, przełącznik po prawej (klik zmienia tylko wybór).
  private func row(_ i: Int, _ label: String, _ help: String, _ on: Bool) -> some View {
    HStack(alignment: .center, spacing: T.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: label).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        Text(verbatim: help).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Toggle(isOn: Binding(get: { on }, set: { model.set(i, $0) })) { Text(verbatim: label) }
        .toggleStyle(SettingsSwitchStyle())
        .accessibilityLabel(label)
    }
    .padding(.vertical, T.rowPad)
  }

  enum Press: Equatable { case cancel, delete }

  /// To samo, co robią przyciski okna (uprząż i testy klikają prawdziwym zdarzeniem myszy; ta funkcja jest ich celem).
  static func press(_ p: Press, _ m: LearnDelete, _ done: (LearnDelete.Outcome) -> Void) {
    switch p {
    case .cancel: done(.cancel)
    case .delete:
      let out = m.confirm()
      if out != .none { done(out) }
    }
  }
}

/// Okno arkusza z widokiem „Delete everything…”: z klawiatury tylko `esc` (zamknięcie bez usuwania); `↵`, spacja,
/// `⌘⌫` i reszta klawiszy nic nie robią i nie grają dźwięku.
final class LearnDeletePanel: NSWindow {
  var onEscape: () -> Void = {}
  /// Wybór już zapadł (klik albo `esc`): kolejne gesty nic nie robią.
  var finished = false

  override var canBecomeKey: Bool { true }

  override func sendEvent(_ e: NSEvent) {
    if e.type == .keyDown, route(e) { return }
    super.sendEvent(e)
  }

  /// `⌘⌫` (dawny skrót usuwania) jest zjadany bez skutku, zanim zobaczy go menu; reszta skrótów z ⌘ idzie dalej.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    if e.type == .keyDown, e.modifierFlags.contains(.command), e.keyCode == 51 || e.keyCode == 117 { return true }
    return super.performKeyEquivalent(with: e)
  }

  /// Okno bierze klawisze bez ⌘ (i `⌘⌫`), zanim zobaczy je widok; reszta z ⌘ (np. ⌘Q) idzie dalej do menu.
  private func route(_ e: NSEvent) -> Bool {
    let cmd = e.modifierFlags.contains(.command)
    let key: LearnDelete.Key
    switch e.keyCode {
    case 53: key = .escape
    case 36, 76: key = .enter
    case 49: key = .space
    case 51, 117: key = cmd ? .commandDelete : .other
    default:
      if cmd { return false }
      key = .other
    }
    if LearnDelete.windowKey(key, isRepeat: e.isARepeat) == .cancel { onEscape() }
    return true
  }
}

/// Arkusz „Delete everything…” nad oknem Get started (bez przycisków okna).
enum LearnDeleteSheet {
  static func present(over parent: NSWindow?, model: LearnDelete, done: @escaping (LearnDelete.Outcome) -> Void) {
    let sheet = makeWindow(model: model, done: done)
    if let parent { Modals.sheet(sheet, on: parent, .learnDelete) } else {
      sheet.center()
      WindowRegistry.shared.show(sheet, kind: .learnDelete, place: false)
    }
  }

  /// Okno arkusza w domyślnym rozmiarze (wysokość z treści); uprząż kadrów i testy klików biorą to samo okno.
  static func makeWindow(model: LearnDelete, done: @escaping (LearnDelete.Outcome) -> Void) -> NSWindow {
    let sheet = LearnDeletePanel(contentRect: NSRect(x: 0, y: 0, width: LearnDeleteView.width, height: 200),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    sheet.title = LearnDelete.windowTitle
    sheet.titleVisibility = .hidden
    sheet.titlebarAppearsTransparent = true
    sheet.appearance = NSAppearance(named: .darkAqua)
    sheet.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .black
    sheet.isReleasedWhenClosed = false
    for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { sheet.standardWindowButton(b)?.isHidden = true }
    let finish: (LearnDelete.Outcome) -> Void = { [weak sheet] out in
      guard let sheet, !sheet.finished else { return }
      sheet.finished = true
      if let p = sheet.sheetParent { p.endSheet(sheet) } else { sheet.orderOut(nil) }
      done(out)
    }
    sheet.onEscape = { finish(.cancel) }
    let host = NSHostingView(rootView: LearnDeleteView(model: model, done: finish).fixedSize(horizontal: false, vertical: true))
    host.safeAreaRegions = []
    sheet.contentView = host
    // Treść na całą wysokość arkusza (pasek tytułu arkusza nie jest rysowany).
    sheet.setFrame(NSRect(x: 0, y: 0, width: LearnDeleteView.width, height: ceil(host.fittingSize.height)), display: false)
    return sheet
  }
}
