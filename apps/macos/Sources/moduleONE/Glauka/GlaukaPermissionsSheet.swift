// Arkusz zgód Glauki: przy pierwszym Talk prośba o Microphone i Speech Recognition, przy pierwszym Look o Screen
// Recording. Wygląd ze wspólnego wzoru prośby o uprawnienie (`PermissionSheetView`): okno klasyczne z paskiem tytułu,
// wiersz ze zdaniem celu i przyciskiem, „Not now” i „Done” na dole. Prośba systemowa pada WYŁĄCZNIE po kliknięciu
// „Allow” w wierszu; odmowa = „Open Settings” na stronie Prywatności tej zgody. Przy nagrywaniu ekranu wiersz mówi, że
// zgoda działa po ponownym otwarciu aplikacji, i ma przycisk, który to robi (istniejący `Relaunch`).
// Pętla Look nigdy nie woła tego arkusza ani prośby systemowej sama: wpięcie w pierwsze Talk/Look robi integrator
// (`GlaukaPermissionsSheet.ifNeeded(_:then:)`), a gdy arkusz już był, pętla mówi tylko swoje zdanie o braku zgody.
import AppKit
import MOCore
import SwiftUI

struct GlaukaPermissionsActions {
  var allow: (GlaukaConsentItem) -> Void = { _ in }
  var openSettings: (GlaukaConsentItem) -> Void = { _ in }
  var restartNow: () -> Void = {}
  var done: () -> Void = {}
}

struct GlaukaPermissionsView: View {
  /// Arkusz jednego użycia: Talk (mikrofon i mowa) albo Look (nagrywanie ekranu).
  let sheet: GlaukaConsentSheet
  let actions: GlaukaPermissionsActions
  static let size = CGSize(width: PermissionSheetView.width, height: 320)

  var body: some View {
    PermissionSheetView(sheet: sheet.model, actions: rowActions, notNow: actions.done, done: actions.done)
  }

  var rowActions: PermissionRowActions {
    let item = { (id: String) in GlaukaConsentItem(rawValue: id) }
    return PermissionRowActions(
      allow: { id in if let i = item(id) { actions.allow(i) } },
      openSettings: { id in if let i = item(id) { actions.openSettings(i) } },
      reopen: { _ in actions.restartNow() })
  }
}

final class GlaukaPermissionsSheet: NSObject, NSWindowDelegate {
  private static var current: GlaukaPermissionsSheet?
  private let window: NSWindow
  private let host: NSHostingView<GlaukaPermissionsView>
  private var then: (() -> Void)?
  private var use: GlaukaConsentUse = .talk

  /// Stan trzech zgód bez monitu systemowego.
  static func statuses(_ p: Permissions = .shared) -> [GlaukaConsentItem: GlaukaConsentStatus] {
    func plain(_ s: PermissionStatus) -> GlaukaConsentStatus {
      switch s {
      case .allowed: return .allowed
      case .notDetermined, .unknown: return .notAsked
      default: return .denied
      }
    }
    let screen: GlaukaConsentStatus
    if p.screenRelaunchNeeded { screen = .needsRelaunch }
    else if p.status(.screenRecording).isAllowed { screen = .allowed }
    else { screen = p.screenCapture() == .denied ? .denied : .notAsked }
    return [.microphone: plain(p.status(.microphone)), .speech: plain(p.status(.speechRecognition)), .screen: screen]
  }

  /// Pierwsze Talk albo pierwsze Look: arkusz TEGO użycia raz (gdy czegoś brakuje), potem `then`. Osobne „pokazano”
  /// dla Talk i Look (onboarding 2, projekt §4.2); kolejne razy od razu `then`.
  static func ifNeeded(_ use: GlaukaConsentUse, then: @escaping () -> Void) {
    let s = statuses()
    let key = use == .talk ? HubFlags.talkSheetShown : HubFlags.lookSheetShown
    let shown = UserDefaults.standard.bool(forKey: key)
    guard GlaukaConsent.needsSheet(use, s, shownBefore: shown) else { then(); return }
    UserDefaults.standard.set(true, forKey: key)
    log("glauka.consent sheet \(use.rawValue)")
    show(use, then: then)
  }

  static func show(_ use: GlaukaConsentUse = .talk, then: (() -> Void)? = nil) {
    let w = current ?? GlaukaPermissionsSheet()
    current = w
    w.use = use
    w.then = then
    w.reload()
    w.window.center()
    WindowRegistry.shared.show(w.window, kind: .glaukaPermissions, place: false)
  }

  private override init() {
    host = NSHostingView(rootView: GlaukaPermissionsView(sheet: GlaukaConsentSheet.make(.talk, [:]), actions: GlaukaPermissionsActions()))
    window = NSWindow(contentRect: NSRect(origin: .zero, size: GlaukaPermissionsView.size),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    super.init()
    window.title = PermissionCopy.windowTitle
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .black
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentView = host
  }

  private func reload() {
    let s = GlaukaPermissionsSheet.statuses()
    host.rootView = GlaukaPermissionsView(sheet: GlaukaConsentSheet.make(use, s), actions: actions)
    window.setContentSize(NSSize(width: GlaukaPermissionsView.size.width, height: ceil(host.fittingSize.height)))
  }

  private var actions: GlaukaPermissionsActions {
    GlaukaPermissionsActions(
      allow: { [weak self] item in
        let p = GlaukaPermissionsSheet.permission(item)
        Permissions.shared.request(p) { st in                          // prośba systemowa tylko po kliknięciu „Allow”
          if item == .screen && !st.isAllowed { Permissions.shared.markScreenRelaunchNeeded() }
          log("glauka.consent \(item.rawValue) \(st.rawValue)")
          self?.reload()
        }
      },
      openSettings: { [weak self] item in
        Permissions.shared.openSettings(GlaukaPermissionsSheet.permission(item))
        if item == .screen { Permissions.shared.markScreenRelaunchNeeded() }
        self?.reload()
      },
      restartNow: { Relaunch.now(reason: .screenRecording) },
      done: { [weak self] in self?.window.close() })
  }

  static func permission(_ i: GlaukaConsentItem) -> Permission {
    switch i {
    case .microphone: return .microphone
    case .speech: return .speechRecognition
    case .screen: return .screenRecording
    }
  }

  func windowDidBecomeKey(_ notification: Notification) { reload() }

  func windowWillClose(_ notification: Notification) {
    let t = then
    then = nil
    if GlaukaPermissionsSheet.current === self { GlaukaPermissionsSheet.current = nil }
    t?()
  }
}
