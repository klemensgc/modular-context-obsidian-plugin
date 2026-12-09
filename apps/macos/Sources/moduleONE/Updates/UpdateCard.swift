// Karta pod wcięciem z pytaniem o restart po aktualizacji przygotowanej w tle (kadr W7, forma B7): wiersz tytułu
// `modularOS` · `update ready`, dwa zdania z `RestartPrompt`, dwa przyciski 28 pt („Restart now” jasny, „Later”
// ciemny), pod nimi po prawej `what changed`. Karta przychodzi sama, więc przyjmuje TYLKO mysz: panel nigdy nie staje
// się kluczowy, na karcie nie ma skrótów klawiszy. Stoi pod skorupą widgetu (idzie za nią), nie zabiera fokusu
// i nie aktywuje aplikacji. Termin, uzbrojenie i skutki: `MOCore/Updates/UpdateCard.swift`; co robi skutek: `GitUpdater`.
import AppKit
import MOCore
import SwiftUI

final class UpdateCardModel: ObservableObject {
  @Published var content: UpdateCardContent
  @Published var armed = false
  @Published var width: CGFloat = SurfaceTokens.width
  /// Górny pas schowany pod zaokrągleniem skorupy (0, gdy pod skorupą wystaje garb Glauki).
  @Published var lift: CGFloat = UpdateCardPanel.lift
  init(_ c: UpdateCardContent) { content = c }
}

struct UpdateCardView: View {
  @ObservedObject var model: UpdateCardModel
  let choose: (UpdateCardChoice) -> Void
  let hover: (Bool) -> Void

  var body: some View {
    let c = model.content
    VStack(alignment: .leading, spacing: 0) {
      SurfaceTitleRow {
        SurfaceName(text: c.name)
      } trailing: {
        Text(verbatim: c.state).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
      }
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: c.lead).foregroundStyle(SurfaceUI.text).frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: c.agents).foregroundStyle(SurfaceUI.value).frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(SurfaceUI.body())
      .surfaceLeading()
      .fixedSize(horizontal: false, vertical: true)
      .padding(.leading, SurfaceTokens.signColumn)
      .padding(.top, SurfaceTokens.titleGap)
      HStack(spacing: SurfaceTokens.buttonGap) {
        DecisionButton(title: c.confirm, key: nil, filled: true) { choose(.restart) }
          .accessibilityLabel(c.confirm)
        DecisionButton(title: c.cancel, key: nil, filled: false) { choose(.later) }
          .accessibilityLabel(c.cancel)
      }
      .opacity(model.armed ? 1 : 0.5)
      .padding(.top, SurfaceTokens.keyLineTop)
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        Button { choose(.whatChanged) } label: {
          Text(verbatim: c.aside).font(SurfaceUI.key()).foregroundStyle(model.armed ? SurfaceUI.value : SurfaceUI.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(c.aside)
      }
      .frame(height: SurfaceTokens.keyLineHeight)
      .padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(EdgeInsets(top: model.lift, leading: SurfaceTokens.padSide, bottom: SurfaceTokens.padBottom,
                        trailing: SurfaceTokens.padSide))
    .frame(width: model.width, alignment: .leading)
    .background(UnevenRoundedRectangle(bottomLeadingRadius: SurfaceTokens.radius, bottomTrailingRadius: SurfaceTokens.radius,
                                       style: .continuous).fill(SurfaceUI.fill))
    .onHover { hover($0) }
  }
}

final class UpdateCardHostingView: NSHostingView<UpdateCardView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Panel nieaktywujący pod skorupą widgetu: nigdy kluczowy (karta przyjmuje tylko mysz).
final class UpdateCardPanel: NSPanel {
  let host: UpdateCardHostingView
  /// Karta sięga pod dolne zaokrąglenie skorupy (stoi za panelem widgetu): skorupa i karta to jeden kształt.
  static let lift = SurfaceTokens.radius

  init(root: UpdateCardView) {
    host = UpdateCardHostingView(rootView: root)
    super.init(contentRect: NSRect(x: 0, y: 0, width: SurfaceTokens.width, height: 120),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    acceptsMouseMovedEvents = true
    contentView = host
    level = NotchPanel.level
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  /// Pod skorupą `shell` (punkty ekranu): środek na wcięciu, szerokość skorupy (najmniej 360 pt). Karta stoi za panelem
  /// widgetu, więc jej górny pas (`lift`) chowa się pod dolnym zaokrągleniem skorupy: skorupa i karta to jeden kształt.
  /// Gdy pod skorupą wystaje garb Glauki (`below`), karta staje pod nim, bez pasa (przycisk zostaje widoczny).
  func place(under shell: CGRect, below: CGFloat, lift: CGFloat) {
    host.layoutSubtreeIfNeeded()
    let size = host.fittingSize
    let top = below > 0 ? WidgetGlaukaYield.cardTop(shellMinY: shell.minY, below: below) : shell.minY + lift
    let target = NSRect(x: shell.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    if frame != target { setFrame(target, display: true) }
  }
}

/// Pokazuje kartę, pilnuje terminu i oddaje jeden skutek. Tylko wątek główny.
final class UpdateCardPresenter {
  /// Źródła spoza karty (widget, zegar), wstrzykiwane przez uprząż. Domyślnie widget pod wcięciem i zegar `GitUpdater`.
  struct Sources {
    /// Karta może stanąć teraz (widget w spoczynku, bez linii samoczynnej i karty Glauki).
    var allowed: () -> Bool = { WidgetController.shared.updateCardAllowed }
    /// Skorupa widgetu i wystająca pod nią część garbu.
    var anchor: () -> (shell: CGRect, below: CGFloat)? = { WidgetController.shared.updateCardAnchor }
    /// Widget ustępuje karcie (linie samoczynne czekają, jak pod kartą Glauki).
    var yield: (Bool) -> Void = { WidgetController.shared.updateCardChanged($0) }
    var nowMs: () -> Int = { Int((GitUpdater.sources.now().timeIntervalSince1970 * 1000).rounded()) }
  }
  static var sources = Sources()
  static let shared = UpdateCardPresenter()

  private var panel: UpdateCardPanel?
  private var model: UpdateCardModel?
  private var session: UpdateCardSession?
  private var timer: Timer?
  private var done: ((UpdateCardEffect) -> Void)?

  var isShown: Bool { session != nil }
  static func lift(_ below: CGFloat) -> CGFloat { below > 0 ? 0 : UpdateCardPanel.lift }
  /// Okno karty (uprząż: zdarzenia i kadry).
  var window: NSWindow? { panel }

  /// false = karta nie może stanąć (wołający idzie dawną drogą: powiadomienie, ciche okno).
  @discardableResult
  func show(_ c: UpdateCardContent, then: @escaping (UpdateCardEffect) -> Void) -> Bool {
    let s = UpdateCardPresenter.sources
    guard session == nil, s.allowed(), let a = s.anchor() else { return false }
    let m = UpdateCardModel(c)
    m.width = max(SurfaceTokens.width, a.shell.width)
    model = m
    let root = UpdateCardView(model: m, choose: { [weak self] in self?.choose($0) }, hover: { [weak self] in self?.hover($0) })
    let p = panel ?? UpdateCardPanel(root: root)
    p.host.rootView = root
    panel = p
    session = UpdateCardSession(shownAt: s.nowMs())
    done = then
    m.lift = UpdateCardPresenter.lift(a.below)
    p.place(under: a.shell, below: a.below, lift: m.lift)
    // Za panelem widgetu (górny pas karty chowa się pod zaokrągleniem skorupy); bez widgetu — na wierzch.
    if let notch = NSApp.windows.first(where: { $0 is NotchPanel && $0.isVisible }) {
      p.order(.below, relativeTo: notch.windowNumber)
    } else {
      p.stageFrontRegardless()
    }
    s.yield(true)
    let t = Timer(timeInterval: Double(UpdateCardTiming.tickMs) / 1000, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    log("aktualizacje-git: karta pod wcięciem")
    return true
  }

  /// Skorupa widgetu się zmieniła (rozwinięta lista, garb): karta idzie za nią.
  func follow() {
    guard session != nil, let p = panel, let a = UpdateCardPresenter.sources.anchor() else { return }
    model?.width = max(SurfaceTokens.width, a.shell.width)
    model?.lift = UpdateCardPresenter.lift(a.below)
    p.place(under: a.shell, below: a.below, lift: UpdateCardPresenter.lift(a.below))
  }

  /// Karta znika bez skutku (restart z innego miejsca).
  func dismiss() {
    guard session != nil else { return }
    finish(nil)
  }

  func tick() {
    guard var s = session else { return }
    let now = UpdateCardPresenter.sources.nowMs()
    model.map { if !$0.armed && s.armed(now: now) { $0.armed = true } }
    let e = s.tick(now: now)
    session = s
    if let e { finish(e) }
  }

  private func hover(_ inside: Bool) {
    guard var s = session else { return }
    s.hover(inside, now: UpdateCardPresenter.sources.nowMs())
    session = s
  }

  private func choose(_ c: UpdateCardChoice) {
    guard var s = session else { return }
    let e = s.choose(c, now: UpdateCardPresenter.sources.nowMs())
    session = s
    guard let e else { log("aktualizacje-git: karta nieuzbrojona"); return }
    finish(e)
  }

  private func finish(_ e: UpdateCardEffect?) {
    timer?.invalidate()
    timer = nil
    session = nil
    panel?.orderOut(nil)
    UpdateCardPresenter.sources.yield(false)
    let d = done
    done = nil
    if let e { d?(e) }
  }
}
