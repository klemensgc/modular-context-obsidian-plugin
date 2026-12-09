// Okno „Report a problem” w prostym stylu okien (tokeny `WindowTokens.Classic`, krój systemowy): standardowy pasek
// tytułu, tytuł, rodzaj zgłoszenia, pole opisu, przełącznik „Attach diagnostics” ze zwijanym podglądem tego, co
// zostanie wysłane, zdania o wysyłce i kapsułki w stopce („Send”, „Cancel”). Wejścia: menu prawego kliku w pas widgetu
// i wiersz `report a problem…` w Settings › About. Logika, stany i maska: `ReportFormController` / `ReportForm` (MOCore);
// widok rysuje model i oddaje kliknięcia. Wysyła wyłącznie klik w „Send” (`sendByKey = false`): kapsułki nie biorą
// fokusu klawiatury i żadna nie jest domyślna; Enter i spacja w polu piszą. Nigdy pasek akcentu z lewej.
import AppKit
import MOCore
import SwiftUI

/// Pamięć własnych numerów zgłoszeń w `UserDefaults` aplikacji.
final class ReportDefaultsStore: ReportLedgerStore {
  let d: UserDefaults
  init(_ d: UserDefaults = .standard) { self.d = d }
  func strings(_ key: String) -> [String] { d.stringArray(forKey: key) ?? [] }
  func set(_ value: [String], _ key: String) { d.set(value, forKey: key) }
}

/// Model okna dla SwiftUI (odświeża widok po każdej zmianie kontrolera).
final class ReportFormHost: ObservableObject {
  let controller: ReportFormController
  @Published private(set) var model: ReportFormModel
  @Published private(set) var state: ReportFormState

  init(controller: ReportFormController) {
    self.controller = controller
    model = controller.model
    state = controller.state
    controller.onChange = { [weak self] in
      guard let self else { return }
      self.model = self.controller.model
      self.state = self.controller.state
    }
  }
}

/// Okno z paskiem tytułu. Klawisze poza polem tekstu (pole przyjmuje je samo) idą do formularza: `esc` zamyka, `⌘C`
/// kopiuje; klawisz wysyłki nic nie robi (`sendByKey = false`).
final class ReportPanel: NSWindow {
  weak var host: ReportFormHost?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  override func sendEvent(_ e: NSEvent) {
    if e.type == .keyDown, !(firstResponder is NSTextView), let host {
      let c = e.charactersIgnoringModifiers?.first ?? " "
      let k = MPKeyEvent.from(key: c, characters: e.charactersIgnoringModifiers ?? "",
                              command: e.modifierFlags.contains(.command), shift: e.modifierFlags.contains(.shift),
                              isRepeat: e.isARepeat)
      // Klawisz bez akcji formularza (poza ⌘: menu) jest zjadany po cichu, żeby nie grał dźwięku alertu.
      if host.controller.key(k) || !e.modifierFlags.contains(.command) { return }
    }
    super.sendEvent(e)
  }

  override func performClose(_ sender: Any?) { close() }
  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(performClose(_:)) ? true : super.validateMenuItem(item)
  }
}

final class ReportWindow: NSObject, NSWindowDelegate {
  private static var current: ReportWindow?
  let window: NSWindow
  let host: ReportFormHost

  /// Pokazuje formularz (albo przywołuje otwarty). Bez klienta telemetrii (narzędzia zrzutów) nic się nie dzieje.
  static func show(entry: ReportEntry) {
    if let w = current {
      WindowRegistry.shared.show(w.window, kind: .report, place: false)
      return
    }
    guard let client = TelemetryWiring.shared.reportClient() else { return }
    guard let code = ReportCode.make() else { return }
    let c = ReportFormController(entry: entry, client: client, code: code, nowMs: { Int(ProcessInfo.processInfo.systemUptime * 1000) })
    let w = ReportWindow(controller: c)
    current = w
    Telemetry.emit(.feedbackOpened, [.entry: .literal(entry.rawValue)])
    log("report.open \(entry.rawValue)")
    w.window.center()
    WindowRegistry.shared.show(w.window, kind: .report, place: false)
    c.start()
  }

  /// Okno formularza w domyślnym rozmiarze (szerokość `ReportFormView.width`, wysokość z treści); uprząż kadrów i testy
  /// klików biorą to samo okno.
  init(controller: ReportFormController) {
    controller.sendByKey = false
    host = ReportFormHost(controller: controller)
    let panel = ReportPanel(contentRect: NSRect(x: 0, y: 0, width: ReportFormView.width, height: 300),
                            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    panel.host = host
    window = panel
    super.init()
    window.title = ReportFormView.title
    // Tytuł stoi raz, w treści (jak w arkuszu Learn); nazwa okna zostaje dla menu Window i VoiceOver.
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .black
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.tabbingMode = .disallowed
    window.delegate = self
    let view = ClassicFitHostingView(rootView: ReportFormView(host: host))
    view.sizingOptions = [.intrinsicContentSize]
    window.contentView = view
    window.setContentSize(view.fittingSize)
    controller.close = { [weak self] in self?.window.close() }
    controller.copyText = { s in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(s, forType: .string)
    }
    controller.openURL = { s in if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
  }

  func windowWillClose(_ notification: Notification) {
    if ReportWindow.current === self { ReportWindow.current = nil }
  }
}

// MARK: widok

struct ReportFormView: View {
  @ObservedObject var host: ReportFormHost
  typealias T = WindowTokens.Classic

  static let width: CGFloat = 520
  static let title = "Report a problem"
  static let side: CGFloat = 22

  private var model: ReportFormModel { host.model }
  private var state: ReportFormState { host.state }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: Self.title).font(ClassicUI.title()).foregroundStyle(ClassicUI.text)
        Spacer(minLength: 8)
        if !model.titleRight.isEmpty {
          Text(verbatim: model.titleRight).font(ClassicUI.help()).foregroundStyle(color(model.titleRightTone)).lineLimit(1)
        }
      }
      .padding(.bottom, 10)
      ForEach(Array(model.rows.enumerated()), id: \.offset) { _, r in row(r) }
      footer.padding(.top, 16)
    }
    .padding(.horizontal, Self.side).padding(.top, 14).padding(.bottom, 18)
    .frame(width: Self.width, alignment: .leading)
    .background(ClassicUI.fill)
  }

  @ViewBuilder private func row(_ r: ReportRow) -> some View {
    switch r {
    case let .kind(k, _):
      HStack(spacing: T.rowGap) {
        Text(verbatim: ReportFormView.cap(ReportCopy.kind)).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        Spacer(minLength: 0)
        kindButton(.problem, selected: k == .problem)
        kindButton(.idea, selected: k == .idea)
      }
      .padding(.vertical, T.rowPad)
    case let .field(text, placeholder, focused, readOnly):
      Group {
        if readOnly {
          Text(verbatim: text).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ReportTextView(text: text, placeholder: placeholder, focused: focused, host: host)
            .frame(height: ReportFormView.fieldHeight(text))
        }
      }
      .padding(10)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ClassicUI.control))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
      .padding(.vertical, 6)
    case let .attach(on, _):
      Rectangle().fill(ClassicUI.line).frame(height: 1).padding(.top, 6)
      switchRow(ReportCopy.attach, on: on) { host.controller.perform(.toggleAttach) }
    case let .summary(text, link):
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: ReportFormView.cap(text)).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
          .fixedSize(horizontal: false, vertical: true)
        if let link {
          Button { host.controller.perform(.togglePreview) } label: {
            HStack(spacing: 5) {
              Image(systemName: link == "hide" ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
              Text(verbatim: ReportFormView.previewWord(link))
            }
          }
          .moButton(.quiet, size: .small, arrow: false)
          .disabled(!state.canType)
          .focusable(false)
        }
      }
      .padding(.bottom, 4)
    case let .preview(lines):
      ReportPreviewArea(lines: lines).padding(.vertical, 4)
    case let .link(on, _):
      switchRow(ReportCopy.link, on: on) { host.controller.perform(.toggleLink) }
    case let .note(sign, text, tone):
      Text(verbatim: text).font(ClassicUI.body()).foregroundStyle(sign == "?" ? ClassicUI.amber : color(tone))
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
    }
  }

  /// Wiersz z przełącznikiem: nazwa po lewej, przełącznik po prawej; klik zmienia tylko wybór (nic nie wysyła).
  private func switchRow(_ label: String, on: Bool, toggle: @escaping () -> Void) -> some View {
    HStack(spacing: T.rowGap) {
      Text(verbatim: ReportFormView.cap(label)).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Toggle(isOn: Binding(get: { on }, set: { _ in toggle() })) { Text(verbatim: label) }
        .toggleStyle(SettingsSwitchStyle())
        .disabled(!state.canType)
        .accessibilityLabel(label)
    }
    .padding(.vertical, T.rowPad)
  }

  private func kindButton(_ k: ReportKind, selected: Bool) -> some View {
    Button { host.controller.perform(.setKind(k)) } label: { Text(verbatim: ReportFormView.cap(k.rawValue)) }
      .moButton(selected ? .primary : .secondary, size: .small, arrow: false)
      .fullOutline(!selected)
      .disabled(!state.canType)
      .focusable(false)
  }

  /// Stopka: odnośnik „what we collect” po lewej, kapsułki akcji po prawej (wysyłka skrajnie po prawej).
  private var footer: some View {
    HStack(spacing: 10) {
      ForEach(Array(model.keys.filter(\.side).enumerated()), id: \.offset) { _, k in
        Button { host.controller.perform(k.action) } label: { Text(verbatim: ReportFormView.cap(k.word)) }
          .moButton(.quiet, size: .small, arrow: false)
          .focusable(false)
      }
      Spacer(minLength: 0)
      ForEach(Array(ReportFormView.footer(model, state).enumerated()), id: \.offset) { _, k in
        Button { host.controller.perform(k.action) } label: { Text(verbatim: ReportFormView.word(k, state)) }
          .moButton(k.action == .send ? .primary : .secondary, size: .small, arrow: false)
          .fullOutline(k.action != .send)
          .disabled(k.dim)
          .focusable(false)
          .accessibilityLabel(ReportFormView.word(k, state))
      }
    }
  }

  private func color(_ t: MPTone) -> Color {
    switch t {
    case .tx: return ClassicUI.text
    case .tx2, .dim: return ClassicUI.muted
    case .amber: return ClassicUI.amber
    case .red: return ClassicUI.red
    case .copper: return ClassicUI.amber
    }
  }

  // MARK: słowa i układ (czyste funkcje)

  /// Kapsułki stopki: przyciski formularza bez odnośnika z boku i bez przełącznika powiązania (ma swój wiersz);
  /// wysyłka na końcu.
  static func footer(_ m: ReportFormModel, _ s: ReportFormState) -> [ReportKey] {
    let keys = m.keys.filter { !$0.side && $0.action != .toggleLink }
    return keys.filter { $0.action != .send } + keys.filter { $0.action == .send }
  }

  /// Słowo kapsułki: słowo formularza wielką literą; zamknięcie w trakcie pisania to „Cancel”.
  static func word(_ k: ReportKey, _ s: ReportFormState) -> String {
    if k.action == .close {
      let confirming: Bool = { if case .confirm = s.phase { return true }; return false }()
      return s.canType || confirming ? "Cancel" : "Close"
    }
    return cap(k.word)
  }

  static func previewWord(_ link: String) -> String { link == "hide" ? "Hide what will be sent" : "Show what will be sent" }

  static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

  /// Pole rośnie z tekstem od 4 do 9 linii.
  static func fieldHeight(_ text: String) -> CGFloat {
    CGFloat(min(ReportForm.fieldMaxLines, max(4, ReportForm.fieldLines(text)))) * ReportTextView.lineHeight
  }
}

/// Podgląd paczki: wiersze etykieta + wartość (etykieta przygaszona w kolumnie 110 pt), linie błędów i dziennika
/// wcięte, `<hidden>` przygaszone. Najwyżej 12 wierszy widocznych, reszta się przewija. Nic nie jest skracane.
struct ReportPreviewArea: View {
  let lines: [ReportPreviewLine]

  private var maxHeight: CGFloat { ReportTextView.lineHeight * CGFloat(ReportForm.previewRows) }
  private var content: CGFloat { ReportTextView.lineHeight * CGFloat(ReportPreviewLines.rows(lines)) }

  var body: some View {
    ScrollView(.vertical, showsIndicators: content > maxHeight) {
      VStack(alignment: .leading, spacing: 1) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
    }
    .frame(height: min(maxHeight, max(ReportTextView.lineHeight, content)) + 20)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ClassicUI.control))
    .font(ClassicUI.help())
  }

  @ViewBuilder private func line(_ l: ReportPreviewLine) -> some View {
    if l.indent {
      styled(l.value, tone: l.tone).padding(.leading, 14).fixedSize(horizontal: false, vertical: true)
    } else if l.label.isEmpty {
      styled(l.value, tone: l.tone).fixedSize(horizontal: false, vertical: true)
    } else {
      HStack(alignment: .top, spacing: 0) {
        Text(verbatim: l.label).foregroundStyle(ClassicUI.muted).frame(width: 110, alignment: .leading)
        styled(l.value, tone: l.tone).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
    }
  }

  /// `<hidden>` przygaszone, reszta w barwie wiersza.
  private func styled(_ s: String, tone: MPTone) -> Text {
    let base: Color = tone == .tx2 ? ClassicUI.muted : ClassicUI.text
    let parts = s.components(separatedBy: "<hidden>")
    var t = Text(verbatim: "")
    for (i, p) in parts.enumerated() {
      if i > 0 { t = t + Text(verbatim: "<hidden>").foregroundColor(ClassicUI.muted) }
      t = t + Text(verbatim: p).foregroundColor(base)
    }
    return t
  }
}

// MARK: pole tekstu

/// Pole tekstu (`NSTextView`, krój systemowy): klawisze formularza (`esc`, `⇥`, `⌘1`/`⌘2`; klawisz wysyłki w tym oknie
/// nic nie robi) idą najpierw do `ReportFormController.key`; reszta pisze. Wklejanie tylko jako zwykły tekst.
struct ReportTextView: NSViewRepresentable {
  let text: String
  let placeholder: String
  let focused: Bool
  let host: ReportFormHost

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.borderType = .noBorder
    let tv = ReportNSTextView()
    tv.host = host
    tv.isRichText = false
    tv.importsGraphics = false
    tv.allowsUndo = true
    tv.drawsBackground = false
    tv.textContainerInset = .zero
    tv.textContainer?.lineFragmentPadding = 0
    tv.textContainer?.widthTracksTextView = true
    tv.isVerticallyResizable = true
    tv.autoresizingMask = [.width]
    tv.font = Self.font
    tv.textColor = NSColor(ClassicUI.text)
    tv.insertionPointColor = NSColor(ClassicUI.text)
    tv.isAutomaticQuoteSubstitutionEnabled = false
    tv.isAutomaticDashSubstitutionEnabled = false
    tv.isAutomaticTextReplacementEnabled = false
    tv.isAutomaticSpellingCorrectionEnabled = false
    let p = NSMutableParagraphStyle()
    p.minimumLineHeight = Self.lineHeight
    p.maximumLineHeight = Self.lineHeight
    tv.defaultParagraphStyle = p
    tv.typingAttributes = [.font: Self.font, .foregroundColor: NSColor(ClassicUI.text), .paragraphStyle: p]
    tv.delegate = context.coordinator
    tv.string = text
    tv.placeholder = placeholder
    scroll.documentView = tv
    DispatchQueue.main.async { if focused { tv.window?.makeFirstResponder(tv) } }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let tv = scroll.documentView as? ReportNSTextView else { return }
    if tv.string != text { tv.string = text }
    if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
    if focused, tv.window?.firstResponder !== tv { DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) } }
  }

  func makeCoordinator() -> Coordinator { Coordinator(host: host) }

  final class Coordinator: NSObject, NSTextViewDelegate {
    let host: ReportFormHost
    init(host: ReportFormHost) { self.host = host }
    func textDidChange(_ n: Notification) {
      guard let tv = n.object as? NSTextView else { return }
      if host.controller.state.focus != .text { host.controller.setFocus(.text) }
      host.controller.setText(tv.string)
      if tv.string != host.controller.state.text { tv.string = host.controller.state.text }
    }
    func textDidBeginEditing(_ n: Notification) { if host.controller.state.focus != .text { host.controller.setFocus(.text) } }
  }

  static var font: NSFont { .systemFont(ofSize: WindowTokens.Classic.bodySize) }
  static let lineHeight: CGFloat = 18
}

final class ReportNSTextView: NSTextView {
  weak var host: ReportFormHost?
  var placeholder = ""

  override func keyDown(with event: NSEvent) {
    let c = event.charactersIgnoringModifiers?.first ?? " "
    let e = MPKeyEvent.from(key: c, characters: event.charactersIgnoringModifiers ?? "",
                            command: event.modifierFlags.contains(.command), shift: event.modifierFlags.contains(.shift),
                            isRepeat: event.isARepeat)
    if host?.controller.key(e) == true { return }
    super.keyDown(with: event)
  }

  override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !placeholder.isEmpty else { return }
    let attrs: [NSAttributedString.Key: Any] = [.font: ReportTextView.font, .foregroundColor: NSColor(ClassicUI.muted)]
    let x: CGFloat = 1
    NSAttributedString(string: placeholder, attributes: attrs).draw(at: NSPoint(x: x, y: 0))
  }
}
