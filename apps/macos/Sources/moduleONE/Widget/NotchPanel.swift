// Natywny panel widgetu przy wcięciu (WP-DESKTOP DT-4; K0-76, K0-78): nieaktywujący, bez ramki, nad paskiem menu,
// na wszystkich Spaces i obok aplikacji pełnoekranowych; nigdy nie bierze klawiatury (nie kradnie fokusu) i nie
// jest w `WindowRegistry` (rejestracja przestawiłaby aplikację na `.regular`; DT-zwiad §2.1). Bez treści
// `NotchShellView` rysuje sam kształt skorupy (czerń makiet `#000`, uszy 9 pt, zaokrąglone dolne rogi); z treścią
// (DT-6: `install(content:)`, host SwiftUI na całą ramkę panelu) kształt i jego animację rysuje SwiftUI, a widok
// AppKit zostaje warstwą myszy: pole kliknięcia i śledzenia = skorupa docelowa (`shellRect`), reszta panelu
// (uszy, zapas na czas zwijania) przepuszcza kliknięcia.
//
// Mysz: obszar śledzenia = skorupa (bez uszu), `.activeAlways` (aplikacja jest `.accessory` i prawie nigdy
// aktywna); zgłoszenia wejścia/wyjścia są odszumiane (`reportedInside`) i po każdej zmianie ramki sprawdzane
// z prawdziwą pozycją kursora, bo AppKit przy zmianie rozmiaru okna pod kursorem nie zawsze wysyła parę
// entered/exited. Klik = `.click` (pierwszy klik działa bez aktywacji: `acceptsFirstMouse`). Przezroczyste uszy nie
// mają obszaru śledzenia; poza ramką panelu kliknięcia trafiają do aplikacji pod spodem.
//
// Poziom: `mainMenu + 3` (= 27, `NotchWindowLevel.panel`; nad paskiem menu i ikonami paska, pod rozwijanymi menu
// `popUpMenu` = 101 i pod monitami systemu; DT-zwiad §2.8). Zachowanie przy pełnym ekranie, Spaces, blokadzie
// i udostępnianiu ekranu: H-D12.
//
// Pozycja (NOTCH-pozycja, 14.11): skorupa zaczyna się na y = 0 ekranu i obejmuje wcięcie. Dwie rzeczy psuły to
// w DT-4: (1) `isFloatingPanel = true` ustawione PO `level` przestawia poziom na `.floating` (3), więc okno było pod
// paskiem menu; (2) AppKit przy pokazaniu i zmianie ramki woła `constrainFrameRect(_:to:)`, który okno poniżej
// poziomu paska menu spycha pod pasek (y = 39 od góry). Teraz: poziom ustawiany na końcu i bez `isFloatingPanel`,
// `constrainFrameRect` zwraca ramkę bez zmian (liczona z `screen.frame` w `NotchGeometry`, nie z `visibleFrame`).
//
// Kliknięcia poza skorupą: okno jest szersze od skorupy (uszy, zapas na czas zwijania) i leży na pasku menu, więc
// przezroczysta część nie może zjadać kliknięć. Panel przełącza `ignoresMouseEvents` według pozycji kursora
// (monitory `mouseMoved` lokalny i globalny — mysz nie wymaga zgody Dostępności): kursor nad korpusem skorupy
// (`NotchGeometry.shellContains`) → panel bierze mysz, poza nim → kliknięcia idą do paska menu pod spodem.
//
// Najechanie (WIDGET2): podział ról. Monitory (globalny
// i lokalny) TYLKO przełączają przepuszczanie kliknięć; najechanie zgłasza obszar śledzenia skorupy, gdy panel
// przyjmuje mysz. Jedyny wyjątek: w chwili przełączenia na „przyjmuje” kursor jest już w skorupie, a AppKit nie wyśle
// wtedy `mouseEntered` (obszar był głuchy przy `ignoresMouseEvents`), więc `syncHover` raz uzgadnia stan od razu —
// bez czekania na kolejny ruch. Wyjście ze skorupy (obszar śledzenia) przestawia przepuszczanie od razu.
//
// TEMPO: maszyna rozwija bez opóźnienia i zwija od razu po zjechaniu. Zgłoszenie wejścia
// przechodzi przez `WidgetEntryGate` (MOCore): wejście bez fizycznego ruchu (zmiana ramki pod stojącym kursorem) czeka
// na ruch, wejście z boku po pasku menu albo w pełnym pędzie czeka, aż kursor w skorupie zwolni albo stanie
// (`dwellMs`). Każdy odczyt pozycji (`updateMouse`) karmi bramkę; zwykłe wejście od dołu otwiera od razu.
//
// R3 S1 (skupienie): wciśnięcie, przeciąganie i puszczenie lewego przycisku oraz prawy klik przechodzą najpierw przez
// `onGesture` (kontroler: kropka taba po stronie kropek, linia skupienia po stronie śledzonych — strony z `WidgetSides`).
// Obsłużone zdarzenie nie trafia do SwiftUI.
// W trakcie przeciągania (`gestureActive`) panel nie przepuszcza kliknięć (kursor bywa nad wcięciem, poza skorupą),
// a najechanie jest zamrożone — zwinięty widget się nie rozwija, rozwinięty się nie zwija.
import AppKit
import MOCore

final class NotchPanel: NSPanel {
  static let level = NSWindow.Level(rawValue: NotchWindowLevel.panel)

  /// Zdarzenia myszy dla `WidgetStateMachine` (wątek główny).
  var onEvent: ((WidgetEvent) -> Void)?
  /// Każdy ruch kursora nad panelem i wyjście z niego (R2: najechanie wiersza listy i kropki tabu liczy kontroler;
  /// `nil` = kursor poza skorupą). Punkt w układzie ekranu.
  var onPointerMove: ((CGPoint?) -> Void)?
  /// R3 S1: zdarzenie myszy (lewy przycisk: wciśnięcie, ruch, puszczenie; prawy klik) i punkt ekranu; true = obsłużone.
  var onGesture: ((NSEvent, CGPoint) -> Bool)?
  /// TEMPO: widget rozwinięty (alarm, karta, kłódka) — bramka wejścia przepuszcza wtedy każdy ruch. Ustawia kontroler.
  var shellExpanded = false
  /// TEMPO: wysokość pasa menu (pas widgetu) dla bramki wejścia. Ustawia kontroler.
  var bandHeight: CGFloat = 38
  private var gate = WidgetEntryGate()
  private var dwellItem: DispatchWorkItem?
  /// Trwa przeciąganie kropki: mysz zostaje przy panelu, najechanie zamrożone.
  var gestureActive = false {
    didSet {
      guard gestureActive != oldValue else { return }
      if !gestureActive { updateMouse(sync: true) }
    }
  }
  let shell = NotchShellView()

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
               backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    isMovableByWindowBackground = false
    becomesKeyOnlyIfNeeded = true
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    ignoresMouseEvents = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    contentView = shell
    shell.onEvent = { [weak self] e in self?.shellEvent(e) }
    shell.onPointer = { [weak self] in self?.updateMouse() }
    shell.frozen = { [weak self] in self?.gestureActive ?? false }
    // Na końcu i bez `isFloatingPanel = true`: ten setter przestawia poziom na `.floating` (3) — błąd 14.11.
    level = NotchPanel.level
  }

  /// Ramka bez poprawek AppKit: domyślna implementacja spycha okno poniżej poziomu paska menu pod pasek
  /// (`visibleFrame`), a skorupa ma zaczynać się na y = 0 ekranu, w pasie wcięcia.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  private var mouseMonitors: [Any] = []

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown:
      if let g = onGesture, g(event, NSEvent.mouseLocation) { return }
    case .keyDown:
      // Pole „+” (nowy agent) jest otwarte: klawisze idą do pola tekstowego zwykłą drogą.
      if acceptsKeys { break }
      // Panel nie bierze klawiatury, więc system klawiszy tu nie przysyła. Gdyby klawisz tu trafił, idzie trasą
      // rozłożonej karty (`OpenLineKeys`), z tymi samymi strażnikami co klik, i nie przechodzi dalej.
      _ = onKey?(event)
      return
    case .keyUp:
      if acceptsKeys { break }
      return
    default:
      break
    }
    super.sendEvent(event)
  }

  /// Klawisz podany panelowi (wątek główny); true = obsłużony.
  var onKey: ((NSEvent) -> Bool)?

  /// Wyłącznie na czas pola „+” (nowy agent): panel może przyjąć klawiaturę, nie aktywując aplikacji (panel
  /// nieaktywujący). Poza polem panel nigdy nie jest kluczowy i nie kradnie fokusu.
  var acceptsKeys = false {
    didSet {
      guard acceptsKeys != oldValue else { return }
      if acceptsKeys { if isVisible { makeKey() } } else { releaseKey() }
    }
  }

  override var canBecomeKey: Bool { acceptsKeys }

  /// Oddaje klawiaturę (schowanie i ponowne pokazanie zdejmuje status kluczowego okna).
  private func releaseKey() {
    guard isKeyWindow else { return }
    orderOut(nil)
    if !mouseMonitors.isEmpty { stageFrontRegardless() }
  }
  override var canBecomeMain: Bool { false }

  /// Ustawia ramkę panelu i skorupę docelową (pole myszy). `panelFrame` może być większy niż skorupa + uszy:
  /// przy zwijaniu panel zostaje duży, aż SwiftUI skończy animację kształtu (`WidgetController`).
  func apply(panelFrame: CGRect, shellFrame: CGRect, cornerRadius: CGFloat, ear: CGFloat) {
    if frame != panelFrame {
      let grew = panelFrame.height > frame.height
      setFrame(panelFrame, display: false)
      // WIDGET-R4: host SwiftUI ma stałą wysokość, więc rośnięcie okna w dół (garb Glauki pod skorupą) nie unieważnia
      // jego rysunku — odsłonięty pas zostawał nieodmalowany (garb ucięty na zrzucie 2b). Wymuszamy odmalowanie.
      if grew {
        shell.content?.needsDisplay = true
        // Ponownie po ruchu skorupy (0,2 s): SwiftUI odmalowuje tylko unieważnione części warstwy.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
          self?.shell.content?.needsDisplay = true
          self?.shell.content?.setNeedsDisplay(self?.shell.content?.bounds ?? .zero)
        }
      }
    }
    shell.layout(shell: shellFrame.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY), radius: cornerRadius, ear: ear)
    updateMouse(sync: true)
  }

  func show() {
    guard !isVisible else { return }
    stageFrontRegardless()
    installMouseMonitors()
    updateMouse(sync: true)
  }

  func hide() {
    guard isVisible else { return }
    removeMouseMonitors()
    orderOut(nil)
    shell.resetHover()
    gate.exit()
    dwellItem?.cancel()
    dwellItem = nil
  }

  /// Skorupa docelowa w układzie ekranu (pole myszy).
  var shellOnScreen: CGRect { shell.shellRect.offsetBy(dx: frame.minX, dy: frame.minY) }

  /// Kursor nad korpusem skorupy → panel bierze mysz; poza nim → przepuszcza kliknięcia (pasek menu pod spodem).
  /// Najechanie uzgadnia tylko przy przełączeniu (albo `sync`: zmiana ramki, pokazanie) — resztę robi obszar śledzenia.
  func updateMouse(sync: Bool = false) {
    let p = NSEvent.mouseLocation
    let waiting = gate.hold != .none
    let moved = gate.sample(p, now: NotchPanel.nowMs())
    // R3 S1: w trakcie przeciągania panel trzyma mysz (kursor bywa nad wcięciem, poza skorupą).
    let inside = isVisible
      && (gestureActive || NotchGeometry.shellContains(p, shell: shellOnScreen, radius: shell.cornerRadius)
          || (shell.bumpRect.map { $0.offsetBy(dx: frame.minX, dy: frame.minY).contains(p) } ?? false))
    let flip = ignoresMouseEvents == inside
    if flip { ignoresMouseEvents = !inside }
    // R2: strefa wyłączona z rozwijania (kropki tabów w spoczynku, D4) zmienia się w obrębie skorupy, więc przy
    // wyłączeniu uzgadniamy najechanie przy każdym ruchu nad skorupą (tanie: porównanie z ostatnim zgłoszeniem).
    if flip || sync || (inside && shell.hoverExclusion != nil) { shell.syncHover() }
    // TEMPO: wejście czekało (stojący kursor, przelot) — ten ruch może je otworzyć.
    if waiting, moved { reconsiderEntry(at: p) }
    if inside || flip { onPointerMove?(inside ? p : nil) }
  }

  // MARK: TEMPO — bramka wejścia

  private static func nowMs() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

  /// Zdarzenia skorupy: wejście przez bramkę, reszta bez zmian.
  private func shellEvent(_ e: WidgetEvent) {
    switch e {
    case .mouseEntered:
      let now = NotchPanel.nowMs()
      // Obszar śledzenia AppKit potrafi zgłosić wejście przed monitorem ruchu: punkt z tej samej chwili.
      gate.sample(NSEvent.mouseLocation, now: now)
      if gate.enter(shell: shellOnScreen, strip: bandHeight, expanded: shellExpanded, now: now) == .open {
        onEvent?(.mouseEntered)
      } else {
        armDwell()
      }
    case .mouseExited:
      gate.exit()
      dwellItem?.cancel()
      dwellItem = nil
      onEvent?(e)
    default:
      onEvent?(e)
    }
  }

  private func reconsiderEntry(at p: CGPoint) {
    let inside = NotchGeometry.shellContains(p, shell: shellOnScreen, radius: shell.cornerRadius)
    if gate.reconsider(inside: inside, shell: shellOnScreen, strip: bandHeight, expanded: shellExpanded,
                       now: NotchPanel.nowMs()) {
      dwellItem?.cancel()
      dwellItem = nil
      onEvent?(.mouseEntered)
    } else {
      armDwell()
    }
  }

  /// Wejście w przelocie: postój kursora w skorupie przez `WidgetEntryGate.dwellMs` też rozwija.
  private func armDwell() {
    dwellItem?.cancel()
    dwellItem = nil
    guard let at = gate.dwellDeadline else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.dwellItem = nil
      let p = NSEvent.mouseLocation
      guard self.isVisible, !self.gestureActive,
            NotchGeometry.shellContains(p, shell: self.shellOnScreen, radius: self.shell.cornerRadius) else {
        self.gate.exit()
        return
      }
      if self.gate.dwell(now: NotchPanel.nowMs()) { self.onEvent?(.mouseEntered) } else { self.armDwell() }
    }
    dwellItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(1, at - NotchPanel.nowMs())), execute: item)
  }

  private func installMouseMonitors() {
    guard mouseMonitors.isEmpty else { return }
    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.updateMouse() }) {
      mouseMonitors.append(g)
    }
    if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
      self?.updateMouse()
      return e
    }) {
      mouseMonitors.append(l)
    }
  }

  private func removeMouseMonitors() {
    for m in mouseMonitors { NSEvent.removeMonitor(m) }
    mouseMonitors.removeAll()
  }
}

/// Kształt skorupy: czarny prostokąt z zaokrąglonymi dolnymi rogami i wklęsłymi „uszami” u góry (makiety `.fl/.fr`).
final class NotchShellView: NSView {
  var onEvent: ((WidgetEvent) -> Void)?
  /// Obszar śledzenia zgłosił wejście albo wyjście kursora: panel uzgadnia przepuszczanie kliknięć od razu.
  var onPointer: (() -> Void)?
  /// Punkt (układ ekranu) w skorupie, który NIE rozwija widgetu (R2, D4: kropki tabów w spoczynku pokazują tylko
  /// nazwę tabu); nil = cała skorupa rozwija.
  var hoverExclusion: ((CGPoint) -> Bool)?
  /// R3 S1: najechanie zamrożone (przeciąganie kropki) — bez zgłoszeń wejścia/wyjścia.
  var frozen: (() -> Bool)?
  /// Kolor skorupy bez treści SwiftUI (makiety `.shell{background:#000}` = `WidgetTokens.shell`).
  var fill: NSColor = .black { didSet { needsDisplay = true } }
  /// Treść (host SwiftUI, DT-6); nil = sam kształt rysowany tutaj.
  private(set) var content: NSView?
  /// ROZWIJANIE (16.11): stała wysokość hosta SwiftUI (pt), górna krawędź = górna krawędź okna; nil = host na całą
  /// ramkę widoku. Okno przy rozwinięciu od razu dostaje docelową wysokość (38 → 320 pt); gdy host rósł razem z nim,
  /// SwiftUI animował rozmiar korzenia (ta sama transakcja co `canvas`) i trzymał go wyśrodkowanego w nowym oknie —
  /// skorupa i pas rosły ze środka okna w górę i w dół (zmierzone: pas 141…179 pt w pierwszej klatce, wszystkie powody
  /// rozwinięcia). Ze stałą wysokością host nie widzi zmiany rozmiaru: rośnie tylko skorupa, w dół od pasa, a okno
  /// jedynie odsłania albo przycina część hosta. Układ hosta (y w dół od jego górnej krawędzi) = układ okna od góry,
  /// więc ramki wierszy i kotwice skrzydeł się nie zmieniają.
  var contentHeight: CGFloat? { didSet { if contentHeight != oldValue { placeContent() } } }
  /// WIDGET-R4: garb przycisku Glauki wystaje tyle pod dolną krawędź skorupy (0 = brak) — ta część też bierze mysz
  /// (klik w garb, kursor nad garbem nie zwija skorupy).
  var bumpBelow: CGFloat = 0 { didSet { if bumpBelow != oldValue { updateTrackingAreas() } } }
  /// Część garbu pod skorupą (układ widoku, y w górę); nil = brak.
  var bumpRect: CGRect? {
    guard bumpBelow > 0, shellRect.width > 0 else { return nil }
    let d = WidgetGlaukaButton.diameter
    return CGRect(x: shellRect.minX + (shellRect.width / 2).rounded() - d / 2, y: shellRect.minY - bumpBelow,
                  width: d, height: bumpBelow)
  }
  /// Punkt (układ widoku) w skorupie albo w garbie.
  func mouseArea(contains p: CGPoint) -> Bool { shellRect.contains(p) || (bumpRect?.contains(p) ?? false) }

  private(set) var shellRect: CGRect = .zero
  var cornerRadius: CGFloat { radius }
  private var radius: CGFloat = 14
  private var ear: CGFloat = 9
  private var tracking: NSTrackingArea?
  private var reportedInside = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  /// Wkłada treść (host SwiftUI): szerokość widoku, wysokość `contentHeight` przypięta do górnej krawędzi (bez
  /// `contentHeight` — cała ramka). Od tej chwili kształt rysuje treść, a ten widok tylko łapie mysz.
  func install(content v: NSView) {
    content?.removeFromSuperview()
    v.autoresizingMask = []
    addSubview(v)
    content = v
    placeContent()
    needsDisplay = true
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeContent()
  }

  /// Ramka hosta: górna krawędź = górna krawędź widoku (układ y w górę), wysokość stała (nie mniejsza niż widok).
  private func placeContent() {
    guard let c = content else { return }
    let h = max(bounds.height, contentHeight ?? bounds.height)
    let f = CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
    if c.frame != f { c.frame = f }
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func layout(shell: CGRect, radius: CGFloat, ear: CGFloat) {
    guard shell != shellRect || radius != self.radius || ear != self.ear else { return }
    shellRect = shell
    self.radius = radius
    self.ear = ear
    updateTrackingAreas()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard content == nil, shellRect.width > 0, shellRect.height > 0 else { return }
    fill.setFill()
    NotchShellView.path(shell: shellRect, radius: radius, ear: ear).fill()
  }

  /// Skorupa + uszy w układzie widoku (y w górę; górna krawędź skorupy = górna krawędź ekranu).
  static func path(shell s: CGRect, radius: CGFloat, ear: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    let r = max(0, min(radius, s.width / 2, s.height))
    // Korpus: góra prosta, dolne rogi zaokrąglone.
    p.move(to: CGPoint(x: s.minX, y: s.maxY))
    p.line(to: CGPoint(x: s.maxX, y: s.maxY))
    p.line(to: CGPoint(x: s.maxX, y: s.minY + r))
    p.appendArc(withCenter: CGPoint(x: s.maxX - r, y: s.minY + r), radius: r, startAngle: 0, endAngle: -90, clockwise: true)
    p.line(to: CGPoint(x: s.minX + r, y: s.minY))
    p.appendArc(withCenter: CGPoint(x: s.minX + r, y: s.minY + r), radius: r, startAngle: -90, endAngle: -180, clockwise: true)
    p.close()
    guard ear > 0, s.height >= ear else { return p }
    // Lewe ucho: kwadrat ear×ear na lewo od skorupy przy górnej krawędzi minus ćwiartka koła o środku w jego
    // lewym dolnym rogu (wklęsłe przejście paska menu w skorupę).
    p.move(to: CGPoint(x: s.minX - ear, y: s.maxY))
    p.line(to: CGPoint(x: s.minX, y: s.maxY))
    p.line(to: CGPoint(x: s.minX, y: s.maxY - ear))
    p.appendArc(withCenter: CGPoint(x: s.minX - ear, y: s.maxY - ear), radius: ear, startAngle: 0, endAngle: 90, clockwise: false)
    p.close()
    // Prawe ucho (lustro).
    p.move(to: CGPoint(x: s.maxX + ear, y: s.maxY))
    p.line(to: CGPoint(x: s.maxX, y: s.maxY))
    p.line(to: CGPoint(x: s.maxX, y: s.maxY - ear))
    p.appendArc(withCenter: CGPoint(x: s.maxX + ear, y: s.maxY - ear), radius: ear, startAngle: 180, endAngle: 90, clockwise: true)
    p.close()
    return p
  }

  // MARK: mysz

  override func updateTrackingAreas() {
    if let t = tracking { removeTrackingArea(t) }
    tracking = nil
    if shellRect.width > 0, shellRect.height > 0 {
      let t = NSTrackingArea(rect: bumpRect.map { shellRect.union($0) } ?? shellRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
      addTrackingArea(t)
      tracking = t
    }
    super.updateTrackingAreas()
  }

  override func mouseEntered(with event: NSEvent) {
    if hoverExclusion == nil { report(inside: true) } else { syncHover() }
    onPointer?()
  }

  override func mouseExited(with event: NSEvent) {
    report(inside: false)
    onPointer?()
  }

  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    guard shellRect.contains(p) else { return }
    report(inside: true)
    onEvent?(.click)
  }

  /// Uzgadnia zgłoszony stan najechania z prawdziwą pozycją kursora (po zmianie ramki albo pokazaniu panelu).
  func syncHover() {
    guard let w = window, w.isVisible else { return }
    let screenPoint = NSEvent.mouseLocation
    let local = convert(w.convertPoint(fromScreen: screenPoint), from: nil)
    report(inside: mouseArea(contains: local) && !(hoverExclusion?(screenPoint) ?? false))
  }

  /// Panel schowany: bez zdarzeń (maszyna dostaje `.collapse` od kontrolera).
  func resetHover() { reportedInside = false }

  private func report(inside: Bool) {
    guard inside != reportedInside, !(frozen?() ?? false) else { return }
    reportedInside = inside
    onEvent?(inside ? .mouseEntered : .mouseExited)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard mouseArea(contains: local) else { return nil }
    return super.hitTest(point)
  }
}
