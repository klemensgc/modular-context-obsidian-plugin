// Sejf (2A, projekt §d): panel pytania o sekret u wcięcia. Osobny panel (zero zmian w plikach widgetu): bez aktywacji,
// bez klawiatury (`canBecomeKey` = false), poza udostępnianiem ekranu (`sharingType = .none`), nad skorupą widgetu.
// Jedna karta naraz (kolejność zgłoszeń, licznik „1 of 3”); karta nie znika sama (prośba żyje do 30 min). Po zgodzie
// potwierdzenie „allowed for 8 h · until 07:42” przez 4 s, potem panel znika; potwierdzenie gaśnie od razu, gdy
// dzierżawy już nie ma (cofnięta z karty albo z okna). Uzbrojenie 450 ms liczone od pokazania, od każdej zmiany karty
// i od każdej zmiany tego, co znaczy „Allow” (zakres, czas); decyzję i wybór przyjmuje tylko kliknięcie myszą ze źródła
// sprzętowego (`VaultHumanClick`).
import AppKit
import MOCore
import SwiftUI

final class VaultAskHosting: NSHostingView<VaultAskView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class VaultAskPanel: NSPanel {
  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: VaultAskView.width, height: 160),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    sharingType = .none
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    isReleasedWhenClosed = false
    animationBehavior = .none
    becomesKeyOnlyIfNeeded = true
    level = NSWindow.Level(rawValue: NotchPanel.level.rawValue + 1)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Stan karty dla widoku (bez wartości sekretów — tylko nazwy i opisy).
struct VaultAskState: Equatable {
  var request: VaultRequest?
  var index = 1
  var total = 0
  var durations: [Int] = []
  var defaultTtl = 3600
  /// Czas, który niesie przycisk „Allow” (domyślny z ustawień albo najdłuższy dozwolony nie dłuższy od niego).
  var ttl = 3600
  var scope: VaultScope = .agent
  var allowed: VaultAllowed?
  var armed = false
  var error: String?
}

final class VaultAskPanelController {
  weak var controller: VaultController?
  private var panel: VaultAskPanel?
  private var hosting: VaultAskHosting?
  private var state = VaultAskState()
  private var shownMs: Int64 = 0
  private var shownId: String?
  private var confirmUntil: Date?
  private var armTimer: Timer?
  /// Zgoda, której potwierdzenie człowiek już zamknął („revoke”): nie wraca przy następnym odświeżeniu.
  private var dismissedAllowed: String?

  static func nowMs() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

  /// Ekran z wcięciem (albo główny).
  var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main }
  var notchVisible: Bool { NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } }

  func refresh() {
    guard let c = controller else { return }
    let first = c.pending.first
    var s = state
    s.total = c.pending.count
    s.index = 1
    s.defaultTtl = c.settings.defaultTtl
    if let a = c.lastAllowed, a.requestId != state.allowed?.requestId, a.requestId == shownId, a.requestId != dismissedAllowed {
      s.allowed = a
      confirmUntil = Date().addingTimeInterval(4)
      DispatchQueue.main.asyncAfter(deadline: .now() + 4.05) { [weak self] in self?.refresh() }
    }
    if let u = confirmUntil, Date() >= u { s.allowed = nil; confirmUntil = nil }
    // Pokazany stan = stan faktyczny: dzierżawy już nie ma (cofnięta w oknie, zużyta, wygasła) — potwierdzenie gaśnie.
    if let al = s.allowed, !c.activeGrants.contains(where: { $0.id == al.leaseId }) {
      dismissedAllowed = al.requestId
      s.allowed = nil; confirmUntil = nil
    }
    if s.allowed == nil {
      if first?.id != shownId || first != state.request {
        // Nowa albo zmieniona karta: uzbrojenie od nowa.
        shownMs = Self.nowMs()
        shownId = first?.id
        s.scope = .agent
        s.armed = false
        s.error = nil
        arm()
      }
      s.request = first
      let durations = first.map { c.durations(for: $0) } ?? []
      if durations != s.durations || first?.id != state.request?.id { s.ttl = Self.initialTtl(durations, s.defaultTtl) }
      // Ta sama prośba, inne dozwolone czasy (sufit zmieniony w oknie): inny czas na „Allow” = uzbrojenie od nowa.
      if first != nil, first?.id == state.request?.id, s.ttl != state.ttl {
        s.armed = false; shownMs = Self.nowMs(); arm()
      }
      s.durations = durations
    }
    state = s
    render()
  }

  /// Czas domyślny karty: z ustawień, gdy dozwolony; inaczej najdłuższy dozwolony krótszy od niego; inaczej najkrótszy.
  static func initialTtl(_ durations: [Int], _ def: Int) -> Int {
    if durations.contains(def) { return def }
    return durations.filter { $0 < def }.max() ?? durations.min() ?? def
  }

  /// Uzbrojenie 450 ms od teraz (nowa karta albo zmiana zakresu).
  private func arm() {
    armTimer?.invalidate()
    armTimer = Timer.scheduledTimer(withTimeInterval: Double(VaultHumanClick.armMs) / 1000 + 0.01, repeats: false) { [weak self] _ in
      guard let self else { return }
      self.state.armed = true
      self.render()
    }
  }

  private func render() {
    let visible = state.request != nil || state.allowed != nil
    guard visible else { panel?.orderOut(nil); return }
    if panel == nil {
      let p = VaultAskPanel()
      let h = VaultAskHosting(rootView: view())
      p.contentView = h
      panel = p; hosting = h
    }
    hosting?.rootView = view()
    let size = hosting?.fittingSize ?? NSSize(width: VaultAskView.width, height: 160)
    if let sc = screen {
      let top = sc.frame.maxY - max(sc.safeAreaInsets.top, NSStatusBar.system.thickness) - 6
      let f = NSRect(x: sc.frame.midX - VaultAskView.width / 2, y: top - size.height, width: VaultAskView.width, height: size.height)
      if panel?.frame != f { panel?.setFrame(f, display: true) }
    }
    if panel?.isVisible == false { panel?.stageFrontRegardless() }
  }

  private func view() -> VaultAskView {
    VaultAskView(state: state, act: { [weak self] a in self?.act(a) })
  }

  /// Akcja z przycisku. Dowód kliknięcia z BIEŻĄCEGO zdarzenia aplikacji: tylko `leftMouseUp` ze źródła sprzętowego.
  private func act(_ a: VaultAskView.Action) {
    if case .revoke = a {
      // Cofnięcie zmniejsza dostęp — bez filtra kliknięcia (projekt §b: „Revoke” bez potwierdzenia).
      if let al = state.allowed { controller?.revoke(al.leaseId); dismissedAllowed = al.requestId }
      state.allowed = nil; confirmUntil = nil
      refresh()
      return
    }
    // Korekta bramki 1: zdarzenie musi być świeże (≤ 500 ms), należeć do TEGO panelu, pochodzić ze stanu HID,
    // a uzbrojenie liczy się od czasu zdarzenia, nie od chwili wywołania akcji (AXPress z cudzym kliknięciem = odmowa).
    guard let ev = NSApp.currentEvent, let p = panel, ev.window === p else { log("secrets.ask click-refused"); return }
    let evMs = Int64(ev.timestamp * 1000)
    let src = ev.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1
    let hid = ev.cgEvent?.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue)
    guard hid, Self.nowMs() - evMs <= 500,
          let click = VaultHumanClick.from(sourcePid: src, isMouseUp: ev.type == .leftMouseUp, shownMs: shownMs, nowMs: evMs),
          let c = controller, let r = state.request else {
      log("secrets.ask click-refused")
      return
    }
    switch a {
    case let .allow(ttl):
      // Przycisk niesie czas z karty; czas spoza dozwolonych (zmiana karty w locie) nie przechodzi. Zgoda tylko na to,
      // co widać: pełny opis proszącego i prośby mieści się na karcie.
      guard view().titleFits, r.reveal ? ttl == VaultLimits.revealTtl : (ttl == state.ttl && state.durations.contains(ttl)) else {
        log("secrets.ask click-refused"); return
      }
      let scope = state.scope
      let finish = { [weak self] in
        guard let self, let c = self.controller else { return }
        if case let .failure(e)? = c.allow(r.id, ttl: ttl, scope: scope, click: click) {
          self.state.error = e == .tooMany ? "Too many active grants. Revoke one in Secrets › Access." : "Couldn't allow this. Try again."
          self.render()
        }
      }
      // B-1: 8 h i 24 h zawsze z Touch ID / hasłem konta (druga bramka, dopóki dowód kliknięcia nie sprawdza punktu w przycisku).
      if c.settings.ownerCheckRequired(ttl: ttl, subject: r.subject, scope: scope) { VaultOwnerCheck.confirm { ok in if ok { finish() } } } else { finish() }
    case let .scope(sc):
      // Szlif 8: zmiana zakresu tylko po sprawdzonym kliknięciu sprzętowym i z ponownym uzbrojeniem 450 ms —
      // zgoda zaraz po przełączeniu (np. podstawionym zdarzeniem) nie przejdzie.
      guard sc != state.scope else { return }
      state.scope = sc
      rearm()
    case let .pick(d):
      // Zmiana czasu jak zmiana zakresu: tylko po sprawdzonym kliknięciu, z ponownym uzbrojeniem 450 ms.
      guard d != state.ttl, state.durations.contains(d) else { return }
      state.ttl = d
      rearm()
    case .deny: c.deny(r.id, click: click)
    default: break
    }
  }

  /// Po zmianie znaczenia „Allow” (zakres, czas): przyciski przygaszone od nowa przez 450 ms.
  private func rearm() {
    state.armed = false
    shownMs = Self.nowMs()
    arm()
    render()
  }
}
