// Menu perspektyw otwiera klik w postać przy widgecie. Menu 300 pt we własnym panelu, 4 pt pod postacią, prawa
// krawędź menu = prawa krawędź postaci; przy dolnej krawędzi ekranu nad postacią (`GlaukaPerspectivePicker.menuFrame`).
// Wygląd jak okna aplikacji: nagłówek z `esc`, wiersze 22 pt, zdanie podświetlonej perspektywy, jedna linia klawiszy.
// Wybór woła tę samą ścieżkę co dotąd. Menu: strzałki, Enter, Esc.
import AppKit
import MOCore
import SwiftUI

/// Ramka postaci przy widgecie w punktach ekranu (czyta ją menu perspektyw).
enum GlaukaOwlAnchor {
  static let shared = GlaukaScreenAnchor()

  /// Klik w postać: menu otwarte → zamknij; inaczej otwórz pod postacią.
  static func toggleMenu(picker: GlaukaPerspectivePicker, choose: @escaping (String) -> Void,
                         openGallery: @escaping () -> Void) {
    let menu = GlaukaPerspectiveMenuPanel.shared
    if menu.isOpen { menu.close(); return }
    guard let owl = shared.screenRect() else { return }
    menu.show(picker: picker, owl: owl,
              choose: { id in menu.close(); choose(id) },
              openGallery: { menu.close(); openGallery() })
  }
}

/// Ramka pigułki w punktach ekranu (czyta ją widok AppKit pod pigułką).
final class GlaukaScreenAnchor {
  weak var view: NSView?
  func screenRect() -> CGRect? {
    guard let v = view, let w = v.window else { return nil }
    return w.convertToScreen(v.convert(v.bounds, to: nil))
  }
}

struct GlaukaScreenAnchorView: NSViewRepresentable {
  let anchor: GlaukaScreenAnchor
  func makeNSView(context: Context) -> NSView {
    let v = NSView()
    anchor.view = v
    return v
  }
  func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}

/// Panel menu perspektywy: bez ramki, nad oknami, klucz dla klawiatury; zamyka się przy utracie fokusu.
final class GlaukaPerspectiveMenuPanel: NSObject, NSWindowDelegate {
  static let shared = GlaukaPerspectiveMenuPanel()
  private var panel: NSPanel?

  var isOpen: Bool { panel?.isVisible == true }

  private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
  }

  func show(picker: GlaukaPerspectivePicker, owl: CGRect,
            choose: @escaping (String) -> Void, openGallery: @escaping () -> Void) {
    close()
    let root = GlaukaPerspectiveMenuView(picker: picker, choose: choose, openGallery: openGallery,
                                         dismiss: { [weak self] in self?.close() })
    let host = NSHostingView(rootView: root)
    let size = host.fittingSize
    let screen = NSScreen.screens.first { $0.frame.intersects(owl) } ?? NSScreen.main
    let frame = GlaukaPerspectivePicker.menuFrame(owl: owl, size: size, visible: screen?.visibleFrame ?? .infinite)
    let p = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = .popUpMenu
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    GlaukaShareGuard.shared.register(p, as: .owl)
    p.contentView = host
    p.delegate = self
    panel = p
    p.stageKeyAndFront()
  }

  func close() {
    guard let p = panel else { return }
    panel = nil
    p.delegate = nil
    p.orderOut(nil)
  }

  func windowDidResignKey(_ notification: Notification) { close() }
}

/// Menu perspektywy w języku powierzchni: czarna kolumna 300 pt bez obrysu, nagłówek z `esc` w lewym górnym rogu,
/// wiersze 22 pt (cała postać, nazwa 600, `✓` przy wybranej), wiersz „Agent Gallery…”, pod wierszami zdanie
/// perspektywy podświetlonego wiersza i jedna linia klawiszy. Klawiatura: ↑ ↓ przesuwają podświetlenie, Enter wybiera,
/// Esc zamyka. Najechanie myszą przesuwa podświetlenie (zdanie pod wierszami idzie za kursorem). Klik w wiersz
/// wybiera, klik w `esc` zamyka, każda pozycja linii klawiszy jest przyciskiem.
struct GlaukaPerspectiveMenuView: View {
  let picker: GlaukaPerspectivePicker
  var choose: (String) -> Void = { _ in }
  var openGallery: () -> Void = {}
  var dismiss: () -> Void = {}
  @State private var highlight: Int?
  @FocusState private var focused: Bool

  typealias P = GlaukaPerspectivePicker
  /// Cała postać wypełnia wysokość wiersza (komórka 192 × 208).
  static let figure: CGFloat = SurfaceTokens.rowHeight * 192 / 208

  private var h: Int { highlight ?? picker.initialHighlight }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      WindowHeaderRow(header: WindowHeader(path: ["perspective"]), esc: { _ in dismiss() })
        .padding(.bottom, SurfaceTokens.titleGap)
      ForEach(Array(picker.menuRows.enumerated()), id: \.offset) { _, row in
        switch row {
        case let .perspective(item, checked):
          let idx = picker.items.firstIndex(of: item) ?? 0
          Button { choose(item.id) } label: {
            SurfaceTitleRow(spacing: SurfaceTokens.dotToName) {
              GlaukaAdvisorHead(advisor: item.advisor, size: Self.figure)
              SurfaceName(text: P.menuName(item.name))
            } trailing: {
              if checked { Text(verbatim: "✓").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.confirmation) }
            }
            .background(highlightFill(idx == h))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .onHover { if $0 { highlight = idx } }
          .accessibilityLabel(item.name)
          .accessibilityAddTraits(checked ? .isSelected : [])
        case .separator:
          Color.clear.frame(height: SurfaceTokens.partGap)
        case .gallery:
          Button(action: openGallery) {
            SurfaceTitleRow {
              Text(verbatim: P.galleryTitle).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1)
            } trailing: {
              EmptyView()
            }
            .background(highlightFill(h == picker.selectableCount - 1))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .onHover { if $0 { highlight = picker.selectableCount - 1 } }
        }
      }
      // Zdanie perspektywy podświetlonego wiersza: zawsze dwa wiersze miejsca, więc menu nie zmienia wysokości.
      Text(verbatim: picker.help(h)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        .lineLimit(P.menuDescriptionLines).truncationMode(.tail)
        .surfaceLeading()
        .frame(maxWidth: .infinity, minHeight: CGFloat(P.menuDescriptionLines) * SurfaceTokens.bodyLeading,
               maxHeight: CGFloat(P.menuDescriptionLines) * SurfaceTokens.bodyLeading, alignment: .topLeading)
        .padding(.top, SurfaceTokens.partGap)
      SurfaceKeyLine(line: SurfaceYield.keyLine(picker.keyLine, width: P.menuWidth), singleGap: true) { k in
        switch k.key {
        case "↑↓": highlight = picker.moveHighlight(h, by: 1)
        case "↵": activate()
        default: if let id = picker.nextId { choose(id) }
        }
      }
      .padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(EdgeInsets(top: SurfaceTokens.titleTop, leading: SurfaceTokens.padSide,
                        bottom: SurfaceTokens.padBottom, trailing: SurfaceTokens.padSide))
    .frame(width: P.menuWidth, alignment: .leading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill))
    .environment(\.colorScheme, .dark)
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear { focused = true }
    .onKeyPress(.upArrow) { highlight = picker.moveHighlight(h, by: -1); return .handled }
    .onKeyPress(.downArrow) { highlight = picker.moveHighlight(h, by: 1); return .handled }
    .onKeyPress(.return) { activate(); return .handled }
    .onKeyPress(.escape) { dismiss(); return .handled }
  }

  private func activate() {
    if let id = picker.activate(h) { choose(id) } else { openGallery() }
  }

  /// Podświetlony wiersz: jedyne wypełnienie w środku, promień 5, wystaje 6 pt poza kolumnę treści.
  private func highlightFill(_ on: Bool) -> some View {
    RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius)
      .fill(on ? SurfaceUI.highlight : .clear)
      .padding(.horizontal, -SurfaceTokens.highlightOutset)
  }
}
