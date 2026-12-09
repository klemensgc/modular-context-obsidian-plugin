// Sejf: okno „secrets” w jednej kolumnie 360 pt (kadr B8, wersja A): bez paska i trzech przycisków okna, `esc` w lewym
// górnym rogu (na liście zamyka, głębiej wraca), wysokość z treści do `WindowTokens.maxHeight`, wiersze 22 pt z fokusem,
// wartość po prawej, jedna linia klawiszy. Ekrany: lista sekretów z sekcjami (access, activity, import, settings),
// sekret, dodawanie i edycja, dostęp, dziennik, import i ustawienia. Gesty i fokus: `MOCore/Vault/VaultWindowNav.swift`.
// Okno jest poza udostępnianiem ekranu i zrzutami (`sharingType = .none`). Wartości sekretów w oknie: tylko w polu
// bezpiecznym formularza i po Touch ID przy „show value” (30 s). Zgody na prośbę agenta okno nie udziela: ta jest
// wyłącznie na karcie pod wcięciem.
import AppKit
import MOCore
import SwiftUI

/// Ekran, od którego okno startuje (menu paska, Glauka, Learn).
enum VaultTab: String, CaseIterable, Identifiable {
  case secrets, access, activity, importing, settings
  var id: String { rawValue }

  var screen: VaultScreen {
    switch self {
    case .secrets: return .list
    case .access: return .access
    case .activity: return .activity
    case .importing: return .importing
    case .settings: return .settings
    }
  }
}

/// Część ekranu w kolejności rysowania.
enum VaultPart: Equatable {
  case title(String)
  case note(String, VaultRow.Tone)
  case sign(String, String, VaultRow.Tone)
  case fact(String, String, VaultRow.Tone)
  /// Wpis dziennika: czas w kolumnie etykiet, zdanie, szczegół przygaszony.
  case entry(String, String, String)
  /// Wartość sekretu pokazana po Touch ID (30 s).
  case secret(String)
  case gap
}

enum VaultItem: Equatable {
  case part(VaultPart)
  case row(VaultRow)
}

/// Ekran ułożony w kolumnie: nagłówek, części i wiersze w kolejności, fokus domyślny.
struct VaultLayout {
  var header: WindowHeader
  var headerTone: VaultRow.Tone = .value
  var items: [VaultItem] = []
  var fallback: String?
  /// Formularz sekretu (pola tekstowe nad wierszami).
  var form = false

  var rows: [VaultRow] { items.compactMap { if case let .row(r) = $0 { return r }; return nil } }
}

/// Formularz dodawania i edycji: wartości żyją tu tylko do „save” / „cancel” (potem czyszczone).
struct VaultFormState: Equatable {
  var record: String?
  var name = ""
  var kind: VaultKind = .apiKey
  var values: [String: String] = [:]
  var labels = ""
  var agents = true
  var neverPrint = false
  var maxTtl = VaultLimits.maxGrantSec
  var error: String?
  /// Kursor w polu wartości od razu (dodawanie z Glauki z gotową nazwą).
  var focusValue = false
}

/// Import: podgląd, wybór, filtr, wynik i krok „usunąć plik eksportu?”.
struct VaultImportState {
  var preview: ImportPreview?
  var selection = ImportSelection()
  var filter: ImportFilter = .all
  var error: String?
  var result: String?
  var exportURL: URL?
  var pickedURL: URL?
}

final class VaultWindowModel: ObservableObject {
  let controller: VaultController
  @Published var screen: VaultScreen = .list {
    didSet {
      guard oldValue != screen else { return }
      // Fokus nowego ekranu: wiersz, z którego się przyszło (powrót), albo domyślny.
      nav = VaultNav(focus: returnFocus(from: oldValue, to: screen))
      note = nil
      if case .add = oldValue { form = VaultFormState() }
      if case .edit = oldValue { form = VaultFormState() }
    }
  }
  @Published var nav = VaultNav()
  @Published var tick = 0
  @Published var find = ""
  /// Zdanie wyniku pod ekranem (kopiowanie, błąd zapisu); znika przy zmianie ekranu.
  @Published var note: (text: String, tone: VaultRow.Tone)?
  /// Wartości pokazane po Touch ID (id rekordu → wartość), każda na 30 s.
  @Published var shown: [String: String] = [:]
  @Published var form = VaultFormState()
  @Published var importing = VaultImportState()
  /// Odpowiedź instalacji polecenia `mo`.
  @Published var installNote: String?

  /// Zamknięcie okna (ustawia okno).
  var close: () -> Void = {}
  /// Touch ID albo hasło konta przed pokazaniem lub skopiowaniem wartości.
  var ownerCheck: (@escaping (Bool) -> Void) -> Void = VaultOwnerCheck.confirm
  /// Wybór pliku eksportu (okno systemowe).
  var pickFile: () -> URL? = VaultImportScreen.pickFile

  init(controller: VaultController) { self.controller = controller }
  func bump() { tick &+= 1 }

  var layout: VaultLayout { VaultScreens.layout(self) }

  private func returnFocus(from old: VaultScreen, to new: VaultScreen) -> String? {
    guard new == old.parent || (new == .list && old.parent == nil) else { return nil }
    switch old {
    case let .record(id): return "rec:" + id
    case .add: return "add"
    case .access: return "sec:access"
    case .activity: return "sec:activity"
    case .importing: return "sec:import"
    case .settings: return "sec:settings"
    case .edit: return "edit"
    case .list: return nil
    }
  }

  // MARK: gesty

  /// Klawisz okna; true = obsłużony.
  @discardableResult
  func key(_ k: VaultKey, isRepeat: Bool) -> Bool {
    if k == .escape, screen == .list, !find.isEmpty {
      if !isRepeat { find = ""; nav = VaultNav() }
      return true
    }
    let l = layout
    var n = nav
    let fx = VaultKeys.route(k, isRepeat: isRepeat, nav: &n, rows: l.rows, fallback: l.fallback, atRoot: screen == .list)
    if n != nav { nav = n }
    apply(fx)
    return k != .other
  }

  func tap(_ r: VaultRow) {
    var n = nav
    let fx = VaultKeys.tap(r, nav: &n)
    if n != nav { nav = n }
    apply(fx)
  }

  /// Litera, cyfra albo `_ . -` na liście: szukanie po nazwie i etykiecie. Backspace cofa znak.
  @discardableResult
  func type(_ chars: String, backspace: Bool) -> Bool {
    guard screen == .list else { return false }
    if backspace {
      guard !find.isEmpty else { return false }
      find.removeLast(); nav = VaultNav(); return true
    }
    let ok = chars.filter(VaultFind.accepts)
    guard !ok.isEmpty, ok.count == chars.count, find.count < VaultFind.maxLength else { return false }
    find += ok.lowercased()
    nav = VaultNav()
    return true
  }

  func goTo(pathIndex i: Int) {
    switch (screen, i) {
    case (.edit(let id), 1): screen = .record(id)
    case (_, 0): screen = .list
    default: back()
    }
  }

  func back() { screen = screen.parent ?? .list }

  private func apply(_ fx: VaultWindowEffect?) {
    switch fx {
    case .close?: close()
    case .back?: back()
    case let .perform(id)?: VaultScreens.perform(id, self)
    case nil: break
    }
  }
}

/// Okno bez paska i bez przycisków, które przyjmuje klawiaturę; klawisze idą najpierw do okna Secrets. Gdy kursor
/// stoi w polu tekstowym formularza, pole dostaje klawisze; okno bierze wtedy tylko `esc` (wyjście z pola), ⌘W i ⌘↵.
final class VaultPanel: NSWindow {
  weak var model: VaultWindowModel?
  private var lastHandled: (TimeInterval, UInt16)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  var editingText: Bool { firstResponder is NSText }

  func route(_ e: NSEvent) -> Bool {
    guard e.type == .keyDown, let model else { return false }
    if let l = lastHandled, l.0 == e.timestamp, l.1 == e.keyCode { return true }
    let k = Self.key(e)
    var handled = false
    if editingText {
      switch k {
      case .escape: makeFirstResponder(nil); handled = true
      case .commandW, .commandEnter: handled = model.key(k, isRepeat: e.isARepeat)
      default: return false
      }
    } else if k == .other, !e.modifierFlags.contains(.command) {
      handled = model.type(e.characters ?? "", backspace: e.keyCode == 51)
    } else {
      handled = model.key(k, isRepeat: e.isARepeat)
    }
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

  /// „Close” z menu i ⌘W zamykają okno, choć nie ma przycisku zamknięcia.
  override func performClose(_ sender: Any?) { close() }
  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(performClose(_:)) ? true : super.validateMenuItem(item)
  }

  static func key(_ e: NSEvent) -> VaultKey {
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

final class VaultWindow: NSObject, NSWindowDelegate {
  let model: VaultWindowModel
  private(set) var window: VaultPanel?
  private let observe: (@escaping () -> Void) -> (() -> Void)
  private var stopObserving: (() -> Void)?
  private var timer: Timer?

  /// `observe`: zapis na zmiany sejfu (aplikacja: `VaultWiring`); zwraca wypisanie.
  init(controller: VaultController, observe: @escaping (@escaping () -> Void) -> (() -> Void) = VaultWindow.wiring) {
    model = VaultWindowModel(controller: controller)
    self.observe = observe
  }

  static func wiring(_ f: @escaping () -> Void) -> () -> Void {
    let id = VaultWiring.shared.observe(f)
    return { VaultWiring.shared.removeObserver(id) }
  }

  func show(tab: VaultTab, addName: String?) {
    if let addName {
      model.form = VaultFormState()
      model.form.name = addName
      model.form.focusValue = !addName.isEmpty
      model.screen = .add
    } else {
      model.screen = tab.screen
    }
    if window == nil {
      let w = VaultPanel(contentRect: NSRect(x: 0, y: 0, width: WindowTokens.frameWidth, height: 300),
                         styleMask: [.borderless], backing: .buffered, defer: false)
      w.title = VaultCopy.windowTitle
      w.sharingType = .none
      w.isOpaque = false
      w.backgroundColor = .clear
      w.hasShadow = false
      w.isMovableByWindowBackground = true
      w.appearance = NSAppearance(named: .darkAqua)
      w.isReleasedWhenClosed = false
      w.model = model
      w.delegate = self
      model.close = { [weak w] in w?.close() }
      let host = GalleryHostingView(rootView: VaultRootView(model: model))
      host.sizingOptions = [.intrinsicContentSize]
      w.contentView = host
      w.center()
      window = w
    }
    if stopObserving == nil { stopObserving = observe { [weak self] in self?.model.bump() } }
    if timer == nil {
      let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.model.bump() }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    }
    if let w = window { WindowRegistry.shared.show(w, kind: .vault, place: false) }
  }

  func windowWillClose(_ notification: Notification) {
    timer?.invalidate(); timer = nil
    stopObserving?(); stopObserving = nil
    // Nic z formularza ani pokazanych wartości nie zostaje po zamknięciu.
    model.form = VaultFormState()
    model.shown = [:]
    model.find = ""
    model.screen = .list
  }
}

/// Korzeń okna: kolumna z marginesem na cień.
struct VaultRootView: View {
  @ObservedObject var model: VaultWindowModel
  var body: some View { VaultColumn(model: model).padding(WindowTokens.frameMargin) }
}

struct VaultColumn: View {
  @ObservedObject var model: VaultWindowModel
  @State private var contentHeight: CGFloat = 0

  /// Pułap treści między nagłówkiem a linią klawiszy.
  private var cap: CGFloat {
    WindowTokens.maxHeight - WindowTokens.insetTop - WindowTokens.insetBottom - WindowTokens.rowHeight
      - SurfaceTokens.titleGap - WindowTokens.keyLineTop - WindowTokens.keyLineHeight
  }

  var body: some View {
    let _ = model.tick
    let l = model.layout
    let focus = model.nav.focused(in: l.rows, fallback: l.fallback)?.id
    VStack(alignment: .leading, spacing: 0) {
      WindowHeaderRow(header: l.header, esc: { _ in model.key(.escape, isRepeat: false) },
                      path: { i in model.goTo(pathIndex: i) }) {
        if !l.header.value.isEmpty {
          Text(verbatim: l.header.value).font(SurfaceUI.body()).foregroundStyle(Self.color(l.headerTone)).lineLimit(1)
        }
      }
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: contentHeight > cap) {
          VStack(alignment: .leading, spacing: 0) {
            if l.form { VaultEditForm(model: model) }
            ForEach(Array(l.items.enumerated()), id: \.offset) { _, it in
              switch it {
              case let .part(p): part(p)
              case let .row(r):
                row(r, on: focus == r.id).id(r.id)
                if focus == r.id, !r.help.isEmpty {
                  Text(verbatim: r.help).foregroundStyle(SurfaceUI.muted).surfaceLeading()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, SurfaceTokens.signColumn)
                }
              }
            }
            if let n = model.note {
              Color.clear.frame(height: SurfaceTokens.partGap)
              SurfaceSignRow(sign: n.tone == .failed ? "!" : "·", text: n.text, tone: SurfaceUI.text,
                             signTone: Self.color(n.tone), signWeight: n.tone == .failed ? .bold : .regular)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(GeometryReader { g in Color.clear.preference(key: VaultContentHeight.self, value: g.size.height) })
        }
        .frame(height: min(max(contentHeight, 1), cap))
        .onPreferenceChange(VaultContentHeight.self) { contentHeight = $0 }
        .onChange(of: focus) { _, f in if let f { DispatchQueue.main.async { proxy.scrollTo(f) } } }
      }
      .padding(.top, SurfaceTokens.titleGap)
      SurfaceKeyLine(line: SurfaceYield.keyLine(VaultKeys.line(nav: model.nav, rows: l.rows, fallback: l.fallback),
                                                width: WindowTokens.column), singleGap: true) { k in tapKey(k) }
        .padding(.top, WindowTokens.keyLineTop)
    }
    .windowChrome()
    .font(SurfaceUI.body())
    .environment(\.colorScheme, .dark)
  }

  private func tapKey(_ k: GlaukaSurface.Key) {
    switch k.key {
    case "↑↓": model.key(.down, isRepeat: false)
    case "↵": model.key(.enter, isRepeat: false)
    case "⌘↵": model.key(.commandEnter, isRepeat: false)
    default: break
    }
  }

  @ViewBuilder private func part(_ p: VaultPart) -> some View {
    switch p {
    case let .title(t):
      paragraph(t, SurfaceUI.text).fontWeight(.semibold)
    case let .note(t, tone):
      paragraph(t, Self.color(tone))
    case let .sign(s, t, tone):
      SurfaceSignRow(sign: s, text: t, tone: SurfaceUI.text, signTone: Self.color(tone), signWeight: s == "!" ? .bold : .regular)
    case let .fact(label, value, tone):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
          .frame(width: SurfaceTokens.labelCol - SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: value).foregroundStyle(Self.color(tone)).surfaceLeading().fixedSize(horizontal: false, vertical: true)
      }
      .padding(.leading, SurfaceTokens.signColumn)
    case let .entry(time, sentence, detail):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: time).foregroundStyle(SurfaceUI.muted).lineLimit(1)
          .frame(width: SurfaceTokens.labelCol - SurfaceTokens.signColumn, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: sentence).foregroundStyle(SurfaceUI.text).surfaceLeading().fixedSize(horizontal: false, vertical: true)
          if !detail.isEmpty {
            Text(verbatim: detail).foregroundStyle(SurfaceUI.muted).surfaceLeading().fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(.leading, SurfaceTokens.signColumn)
    case let .secret(v):
      Text(verbatim: v).foregroundStyle(SurfaceUI.text).surfaceLeading().fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled).padding(.leading, SurfaceTokens.labelCol)
    case .gap:
      Color.clear.frame(height: SurfaceTokens.partGap)
    }
  }

  private func paragraph(_ t: String, _ c: Color) -> some View {
    Text(verbatim: t).foregroundStyle(c).surfaceLeading().fixedSize(horizontal: false, vertical: true)
      .padding(.leading, SurfaceTokens.signColumn)
  }

  /// Wiersz 22 pt: znak w kolumnie 14, nazwa (nazwa sekretu 600), wartość po prawej; z fokusem jedyne wypełnienie.
  private func row(_ r: VaultRow, on: Bool) -> some View {
    Button { model.tap(r) } label: {
      HStack(spacing: 0) {
        Text(verbatim: r.mark).foregroundStyle(SurfaceUI.muted).frame(width: SurfaceTokens.signColumn, alignment: .leading)
        // Długa nazwa ma pierwszeństwo: wartość po prawej ustępuje w całości (bez resztki jednej litery).
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 0) {
            label(r).fixedSize()
            Spacer(minLength: SurfaceTokens.dotToName)
            if !r.value.isEmpty {
              Text(verbatim: r.value).foregroundStyle(Self.color(r.tone)).lineLimit(1).fixedSize()
            }
          }
          HStack(spacing: 0) {
            label(r).truncationMode(.middle)
            Spacer(minLength: 0)
          }
        }
      }
      .frame(height: WindowTokens.rowHeight)
      .padding(.horizontal, WindowTokens.focusOutset)
      .background(RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(on ? SurfaceUI.highlight : .clear))
      .padding(.horizontal, -WindowTokens.focusOutset)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .accessibilityLabel(r.label)
  }

  private func label(_ r: VaultRow) -> some View {
    Text(verbatim: r.label).font(SurfaceUI.body(r.name ? .semibold : .regular))
      .foregroundStyle(r.enabled ? SurfaceUI.text : SurfaceUI.muted).lineLimit(1)
  }

  static func color(_ t: VaultRow.Tone) -> Color {
    switch t {
    case .value: return SurfaceUI.value
    case .waiting: return SurfaceUI.waiting
    case .failed: return SurfaceUI.failed
    case .muted: return SurfaceUI.muted
    }
  }
}

private struct VaultContentHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
