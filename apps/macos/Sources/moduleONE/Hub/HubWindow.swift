// Okno „Get started”. Domyślnie klasyczne: zwykłe okno ze standardowym paskiem tytułu, lista pięciu pozycji
// (`HubClassicView`). Przełącznik `hub.classic` = false przywraca kolumnę bez paska i przycisków okna z klawiaturą okna
// (`HubPanel`, `HubWindowHost`) — jej kod zostaje. Zastępuje okno Connect, kreator „Set Up This Mac”, górę Health Check
// i przewodnik jako wejścia z menu. Samo otwiera się dwa razy w życiu instalacji (`HubStart`: pierwsze uruchomienie na
// liście, w dawnej kolumnie na Connect; raz po aktualizacji z nowościami na „What's new”).
// `HubMenuState` trzyma wiersz menu paska („Learning how you work · N%”, „Your notes are ready…”): odpytuje usługę raz
// po starcie i co 15 s tylko wtedy, gdy odczyt albo budowa trwa (plan §1).
import AppKit
import Combine
import MOCore
import SwiftUI

/// Okno bez paska i bez przycisków, które przyjmuje klawiaturę; klawisze idą najpierw do okna Set Up.
final class HubPanel: NSWindow {
  weak var host: HubWindowHost?
  private var lastHandled: (TimeInterval, UInt16)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// true = klawisz obsłużony przez okno. To samo zdarzenie (droga przez `performKeyEquivalent` i `sendEvent`) jest
  /// liczone raz. Pole tekstu (krok Connect) dostaje klawisze samo.
  func route(_ e: NSEvent) -> Bool {
    guard e.type == .keyDown, let host else { return false }
    if let l = lastHandled, l.0 == e.timestamp, l.1 == e.keyCode { return true }
    let k = HubPanel.key(e)
    guard k != .other else { return false }
    if firstResponder is NSTextView, k != .escape, k != .commandW { return false }
    let handled = host.key(k, isRepeat: e.isARepeat)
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

  static func key(_ e: NSEvent) -> HubKey {
    let cmd = e.modifierFlags.contains(.command)
    switch e.keyCode {
    case 126: return .up
    case 125: return .down
    case 36, 76: return cmd ? .commandEnter : .enter
    case 49: return cmd ? .other : .space
    case 53: return .escape
    case 48: return .tab
    case 51, 117: return cmd ? .commandDelete : .other
    default:
      return cmd && e.charactersIgnoringModifiers?.lowercased() == "w" ? .commandW : .other
    }
  }
}

final class HubWindow: NSObject, NSWindowDelegate {
  private static var current: HubWindow?
  /// Klucz przełącznika okna klasycznego (brak = włączone).
  static let classicKey = "hub.classic"
  let window: NSWindow
  let controller: HubController
  /// Stan kolumny klawiszowej; nil w oknie klasycznym.
  let host: HubWindowHost?
  private var subs: [AnyCancellable] = []

  static var isOpen: Bool { current != nil }
  /// Kontroler otwartego okna (nil = okno zamknięte); dla testów drogi z Ustawień.
  static var openController: HubController? { current?.controller }
  /// Ustawienia okna (przełącznik klasyczny, stan kroków). Testy podmieniają na pamięć.
  static var storage: FlagStorage = UserDefaults.standard
  /// Zamknięcie otwartego okna (jak krzyżyk).
  static func close() { current?.window.close() }

  /// Otwarcie (`true`) i zamknięcie (`false`) okna (kolejność okien pierwszego uruchomienia, `FirstLaunchWindow`).
  static var onOpenChange: ((Bool) -> Void)?

  /// Otwarte okno na wierzch bez zmiany ekranu (człowiek mógł już wejść w krok); zamknięte — otwiera listę.
  static func front() {
    guard let w = current else { return show(nil) }
    WindowRegistry.shared.show(w.window, kind: .wizard)
    w.syncVisible()
  }

  /// Pokaz „How modularOS works” od pierwszej planszy w oknie „Get started” (menu paska, odnośniki). Niczego nie
  /// uruchamia; po „Skip” albo „Get started” okno pokazuje listę ze stanem tego Maca.
  static func showHowItWorks() {
    show(nil)
    current?.controller.showTour()
  }

  /// Settings › About › „Show first-launch again”: okno „Get started” jak przy pierwszym uruchomieniu — pokaz od planszy 1,
  /// potem lista ze stanem faktycznym tego Maca. Niczego nie kasuje, nie zatrzymuje pomocnika, nie rusza hooków ani
  /// ustawień; zamknięcie okna wraca do zwykłego stanu.
  static func showFirstLaunchAgain() { showHowItWorks() }

  /// Stan pomocnika się zmienił (koniec migawki, stan nadzorcy): krok 1 otwartego okna od razu.
  static func serviceChanged() { current?.controller.serviceChanged() }

  static func classic(_ s: FlagStorage = HubWindow.storage) -> Bool { s.object(forKey: classicKey) as? Bool ?? true }

  /// `step` nil = sama lista (okno klasyczne; żaden krok nie jest otwierany) albo krok z `HubSteps.landing` (kolumna). Ze wskazanym krokiem okno otwiera
  /// się na jego ekranie; „‹ Get started” (w kolumnie `esc`) prowadzi do listy.
  static func show(_ step: HubStepID?) {
    if let w = current {
      w.controller.show(step)
      w.host?.showStep()
      WindowRegistry.shared.show(w.window, kind: .wizard)
      w.syncVisible()
      return
    }
    let c = HubController(start: step ?? .connect, storage: storage)
    let w = classic() ? HubWindow(classic: c) : HubWindow(controller: c)
    current = w
    c.show(step)
    // Pierwsze otwarcie listy na nowej instalacji: najpierw pokaz „How modularOS works”.
    if step == nil { c.openTourIfPending() }
    w.host?.showStep()
    WindowRegistry.shared.show(w.window, kind: .wizard)
    w.window.center()
    // Dopiero okno wysunięte na ekran może zapisać „informacja pokazana” (linia na liście, wiersz w „What's new”).
    w.syncVisible()
    c.start()
    onOpenChange?(true)
  }

  /// Okno klasyczne: pasek tytułu z zamknięciem, stała szerokość listy, Tailscale sprawdzany tylko przy otwartym oknie.
  init(classic controller: HubController) {
    self.controller = controller
    host = nil
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: HubClassicView.size.width, height: 400),
                      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    super.init()
    window.title = HubCopy.windowTitle
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .windowBackgroundColor
    // Pasek tytułu zlany z treścią (ta sama czerń co lista).
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.delegate = self
    let hv = NSHostingView(rootView: HubClassicRoot(controller: controller, connect: controller.connect))
    window.contentView = hv
    // Wysokość z treści: lista tak wysoka jak jej wiersze, ekran kroku stała wysokość z przewijaniem.
    subs.append(controller.$listShown.combineLatest(controller.$checklist, controller.$first).sink { [weak self] _, _, _ in
      DispatchQueue.main.async { if let self { self.fit() } }
    })
    subs.append(controller.$tour.map { $0 != nil }.removeDuplicates().sink { [weak self] _ in
      DispatchQueue.main.async { if let self { self.fit() } }
    })
    // Ekran kroku z ramką prośby agenta jest wyższy, a krok Learn ma wysokość z treści (`HubClassicView.stepHeight`).
    subs.append(controller.$model.map { HubClassicView.stepHeight($0) }.removeDuplicates().sink { [weak self] _ in
      DispatchQueue.main.async { if let self { self.fit() } }
    })
    controller.classic = true
    controller.probesOn = true
    controller.closeWindow = { [weak self] in self?.window.close() }
    observeVisibility()
  }

  /// Widoczność okna dla kontrolera z prawdziwego stanu okna: zegar pokazu stoi, a informacja o raportach nie jest
  /// zapisywana, gdy okna nie widać (zasłonięte w całości, zminimalizowane, jeszcze niewysunięte).
  private func observeVisibility() {
    for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
              NSWindow.didDeminiaturizeNotification] {
      subs.append(NotificationCenter.default.publisher(for: n, object: window).sink { [weak self] _ in
        self?.syncVisible()
      })
    }
  }

  /// Stan widoczności okna do kontrolera (po wysunięciu przez `WindowRegistry` i z powiadomień okna). System może
  /// podać „widoczne” dopiero po chwili; wtedy przychodzi powiadomienie o zmianie zasłonięcia.
  func syncVisible() { controller.windowVisible = HubWindow.visible(window) }

  private func fit() {
    HubWindow.fitClassic(window, list: controller.listShown, step: HubClassicView.stepHeight(controller.model))
  }

  /// Okno widać: nie jest zminimalizowane, a system mówi, że choć jego część jest na ekranie.
  static func visible(_ w: NSWindow) -> Bool { !w.isMiniaturized && w.occlusionState.contains(.visible) }

  /// Okno klasyczne: lista o wysokości z treści, ekran kroku o stałej wysokości (wyższej przy ramce prośby agenta);
  /// górna krawędź okna zostaje na miejscu.
  static func fitClassic(_ w: NSWindow, list: Bool, step: CGFloat = HubClassicView.size.height) {
    guard let v = w.contentView else { return }
    v.layoutSubtreeIfNeeded()
    let h = list ? ceil(v.fittingSize.height) : step
    let size = NSSize(width: HubClassicView.size.width, height: max(h, 200))
    guard w.contentLayoutRect.size != size else { return }
    var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
    f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)
    w.setFrame(f, display: true)
  }

  init(controller: HubController) {
    self.controller = controller
    let host = HubWindowHost(controller: controller)
    self.host = host
    let window = HubPanel(contentRect: NSRect(x: 0, y: 0, width: WindowTokens.frameWidth, height: 300),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    self.window = window
    super.init()
    window.host = host
    window.title = HubCopy.windowTitle
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.delegate = self
    let hv = GalleryHostingView(rootView: HubWindowRoot(host: host))
    hv.sizingOptions = [.intrinsicContentSize]
    window.contentView = hv
    host.close = { [weak self] in self?.window.close() }
    controller.closeWindow = { [weak self] in self?.window.close() }
    observeVisibility()
  }

  func windowWillClose(_ notification: Notification) {
    controller.probesOn = false
    controller.windowClosing()
    controller.stop()
    if HubWindow.current === self {
      HubWindow.current = nil
      HubWindow.onOpenChange?(false)
    }
  }
}

// MARK: - wiersz menu paska

final class HubMenuState {
  static let shared = HubMenuState()
  private(set) var learnPercent: Int?
  private(set) var notesReady = false
  /// Ostatni stan nauki (zgoda i ścieżki notatek dla pola przewodnika z menu paska).
  private(set) var status: LearnStatus?
  private var timer: Timer?
  var port: () -> Int = { AppConfig.paths.port }

  /// Raz po starcie aplikacji (status nie dotyka ~/.claude ani ~/.codex przed zgodą — kontrakt §1).
  func start() {
    poll()
  }

  func update(_ s: LearnStatus) {
    status = s
    switch s.phase {
    case .reading:
      let d = s.reading?.done ?? 0, t = max(s.reading?.total ?? 1, 1)
      learnPercent = min(99, d * 100 / t)
      notesReady = false
    case .building, .paused:
      let d = s.building?.done ?? 0, t = max(s.building?.total ?? 1, 1)
      learnPercent = min(99, d * 100 / t)
      notesReady = false
    case .learned:
      learnPercent = nil
      notesReady = s.learned?.seen == false
    default:
      learnPercent = nil
      notesReady = false
    }
    let active = [LearnPhase.reading, .building, .paused].contains(s.phase)
    if active, timer == nil {
      let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.poll() }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    } else if !active {
      timer?.invalidate()
      timer = nil
    }
  }

  private func poll() {
    OnboardingClient(poster: LocalDaemonPoster(port: port())).status { [weak self] r in
      DispatchQueue.main.async { if case let .success(s) = r { self?.update(s.learn) } }
    }
  }
}
