// Scena przewodnika onboardingu v2 (WP-ONBOARDING2 §5.3, D10): prostokąt 664×300 pt z „pulpitem” i paskiem menu
// 32 pt, czarnym wcięciem 180×32 i PRAWDZIWYM `WidgetView` w skali 1:1. Geometria to sztuczny ekran MacBooka
// (`NotchScreenInfo` 664×300 z pasami po bokach wcięcia), więc scena działa tak samo na ekranie bez wcięcia.
// `GuideStageModel` robi z klatki `GuideDemo` (MOCore) to samo co `WidgetController.refresh` + `applyFrame`
// (uprząż zrzutów, `present()`): `WidgetModel` → `WidgetViewState.make` → `WidgetCanvas`,
// tylko bez `NotchPanel` — widok leży w scenie w ramce `panelFrame` z odwróconą osią y.
//
// Zegar: `Timer` 100 ms zmienia tylko czas pętli; ruch robią krzywe i sprężyny samego widgetu (`animate: true`).
// Zegar stoi, gdy okno nie jest widoczne (zasłonięte, zminimalizowane) albo ekran nie jest ekranem przewodnika.
// „Try it”: najechanie, klik i przeciągnięcie w scenie przełączają klatkę na stan użytkownika (`GuideUser`); po 6 s
// ciszy pętla od początku (`GuideLoop`). Ograniczenie ruchu: bez pętli, klatka kluczowa; „Try it” działa.
// Bez sieci i bez demona: dane demo z `GuideDemo`. Log tylko klasą (`onboarding.guide try <scena>`).
import AppKit
import MOCore
import SwiftUI

final class GuideStageModel: ObservableObject {
  static let size = CGSize(width: 664, height: 300)
  /// Sztuczny ekran: pasek menu 32 pt, wcięcie 180×32 pośrodku (§5.3).
  static let geometry = NotchGeometry(screen: NotchScreenInfo(
    isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 664, height: 300), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 268, width: 242, height: 32),
    auxiliaryTopRight: CGRect(x: 422, y: 268, width: 242, height: 32)))!

  /// przewodnik pokazuje układ domyślny (`WidgetSides.default`: kropki po lewej, śledzone po prawej).
  /// Wszystko, co w scenie zależy od strony (kropki, linie skupienia, duch, sowa, lupa), liczy się z tej wartości.
  let sides = WidgetSides.default

  @Published private(set) var scene: GuideScene?
  @Published private(set) var frame = GuideDemo.frame(scene: .welcome, elapsedMs: 0)
  @Published private(set) var state = WidgetViewState.empty
  @Published private(set) var canvas = WidgetCanvas(shellWidth: 236, shellHeight: 32, bandHeight: 32, radius: 14)
  /// Ramka panelu w układzie sceny (y w dół).
  @Published private(set) var panel = CGRect(x: 85, y: 0, width: 494, height: 300)
  /// Skorupa w układzie sceny (y w dół).
  @Published private(set) var shell = CGRect.zero
  @Published private(set) var ghost: WidgetGhost?
  /// Przełącznik dźwięku (scena `notify` pokazuje glif głośnika pełny albo przekreślony).
  @Published var soundsOn = false
  /// Co jest podłączone na tym Macu (bez pluginu: Terminal i Others, bez tabów; niepodłączona gałąź wygaszona).
  @Published var setup = GuideSetup() { didSet { if setup != oldValue { tick(animated: false) } } }
  let pet = GlaukaPetStore()

  /// Ograniczenie ruchu (`accessibilityDisplayShouldReduceMotion`); zrzuty mogą je wymusić.
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  /// Zegar (ms, monotoniczny); zrzuty podmieniają.
  var clock: () -> Int = { Int(ProcessInfo.processInfo.systemUptime * 1000) }
  /// Okno widoczne (zegar stoi, gdy nie).
  var windowVisible = true { didSet { if windowVisible != oldValue { retime() } } }

  private(set) var user = GuideUser()
  private(set) var interactive = false
  private var loop = GuideLoop(loopMs: 8_000, nowMs: 0)
  private var timer: Timer?
  private var rowFrames: [String: CGRect] = [:]
  private var hoverOff: DispatchWorkItem?
  private var petOff: DispatchWorkItem?
  private var drag: WidgetTabDrag?
  private var wasExpanded = false
  /// Czas klatki poza zegarem (zrzuty: `freeze(at:)`).
  private var frozenMs: Int?
  /// Liczba przeliczeń widgetu (pomiar CPU w uprzęży zrzutów).
  private(set) var presents = 0

  init() {
    pet.owlX = 150
  }

  var geometry: NotchGeometry { GuideStageModel.geometry }

  // MARK: cykl

  /// Ekran przewodnika z tą sceną (nil = ekran konfiguracji: zegar stoi).
  func show(_ s: GuideScene?) {
    guard s != scene else { return }
    scene = s
    resetUser()
    wasExpanded = false
    loop = GuideLoop(loopMs: s.map(GuideDemo.loopMs) ?? 8_000, nowMs: clock())
    tick(animated: false)
    retime()
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  /// Zrzuty: klatka w chwili `ms` pętli, bez zegara.
  func freeze(at ms: Int?) {
    frozenMs = ms
    retime()
    tick(animated: false)
  }

  /// Zrzuty: stan „Try it” bez myszy (ta sama ścieżka klatki co kliknięcia).
  func simulate(_ u: GuideUser) {
    act()
    user = u
    tick(animated: false)
  }

  private func retime() {
    let run = scene != nil && windowVisible && !reduceMotion && frozenMs == nil
    if run, timer == nil {
      let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick(animated: true) }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    } else if !run, timer != nil {
      stop()
    }
    if scene != nil, reduceMotion || frozenMs != nil { tick(animated: false) }
  }

  private func resetUser() {
    user = GuideUser()
    interactive = false
    hoverOff?.cancel()
    petOff?.cancel()
    drag = nil
  }

  /// Klatka teraz: oś czasu albo stan użytkownika („Try it”).
  func tick(animated: Bool) {
    guard let s = scene else { return }
    var e: Int
    if let f = frozenMs {
      e = f
      interactive = loop.lastActionMs != nil
    } else if reduceMotion {
      e = GuideDemo.keyframeMs(s)
      let t = loop.tick(nowMs: clock())
      interactive = t.interactive
      if t.interactive { e = t.elapsedMs } else if t.restarted { resetUser() }
    } else {
      let t = loop.tick(nowMs: clock())
      if t.restarted { resetUser() }
      interactive = t.interactive
      e = t.elapsedMs
    }
    let f = GuideDemo.frame(scene: s, elapsedMs: e, user: interactive ? user : nil, soundsOn: soundsOn, setup: setup)
    if f != frame || state == .empty { frame = f; present(animated: animated) }
    updatePet()
  }

  /// Działanie użytkownika: scena przechodzi w „Try it” (oś czasu stoi przez `GuideLoop.idleResumeMs`).
  private func act() {
    if !interactive { log("onboarding.guide try \(scene?.rawValue ?? "-")") }
    loop.act(atMs: clock())
    interactive = true
  }

  private var localNow: Int { frozenMs ?? loop.local(clock()) }

  // MARK: widget

  /// To samo co `WidgetController.refresh` + `applyFrame` (z kontekstem R3 i kopią listy do pomiaru).
  private func present(animated: Bool) {
    presents += 1
    let g = geometry
    let s = frame.snapshot
    let m = WidgetModel(snapshot: s).applying(pins: frame.interaction.pinOverrides, snapshot: s)
    var flow = AlarmFlow()
    flow.update(alarms: m.alarms, fresh: [])
    var r3 = WidgetR3Context(focus: frame.focus ?? m.focusMode, petActive: frame.petActive)
    r3.bandHeight = g.bandHeight
    r3.sides = sides
    // Kierunek A: alarm w demo = linia samoczynna najświeższego alarmu.
    if frame.reason == .line, let a = m.alarms.last { r3.autoLine = .alarm(agentId: a.agentId) }
    let st = WidgetViewState.make(model: m, reason: frame.reason, flow: flow, link: .up, interaction: frame.interaction,
                                  r3: r3)
    let expanded = st.presentation == .expanded
    let (lw, rw) = (g.wingWidth(st.leftWing), g.wingWidth(st.rightWing))
    let body = min(st.bodyHeight, GuideStageModel.size.height - g.bandHeight - 8)
    let sh = expanded ? g.expandedShell(bodyHeight: body, left: lw, right: rw) : g.restingShell(left: lw, right: rw)
    let pf = g.panelFrame(forShell: sh)
    let anchors = g.wingAnchors(left: lw, right: rw)
    let radius = expanded ? g.metrics.expandedRadius : g.metrics.restingRadius
    let c = WidgetCanvas(shellWidth: sh.width, shellHeight: sh.height, bandHeight: g.bandHeight, radius: radius,
                         ear: g.metrics.ear, leftWing: lw, rightWing: rw, bandPadding: g.metrics.bandPadding,
                         shellX: sh.minX - pf.minX, motion: expanded == wasExpanded && !expanded ? .wing : .shell,
                         leftWingX: anchors.left.minX - pf.minX, rightWingX: anchors.right.minX - pf.minX)
    wasExpanded = expanded
    let h = GuideStageModel.size.height
    let newPanel = CGRect(x: pf.minX, y: 0, width: pf.width, height: h)
    let apply = {
      self.panel = newPanel
      self.canvas = c
      self.state = st
      self.shell = CGRect(x: sh.minX, y: h - sh.maxY, width: sh.width, height: sh.height)
      self.ghost = self.ghostFor(frame: self.frame, state: st)
      let x = self.petPanelX
      if abs(self.pet.owlX - (self.owlCenter - x)) > 0.5 { self.pet.owlX = self.owlCenter - x }
      if self.pet.mirrored == self.sides.followOnLeft { self.pet.mirrored = !self.sides.followOnLeft }
    }
    if animated && !reduceMotion { apply() } else {
      var t = Transaction()
      t.disablesAnimations = true
      withTransaction(t) { apply() }
    }
  }

  /// Duch kropki z osi czasu (`focus`): od kropki taba (strona kropek) do punktu po stronie śledzonych.
  private func ghostFor(frame f: GuideFrame, state st: WidgetViewState) -> WidgetGhost? {
    if let d = drag, d.active {
      return WidgetGhost(x: d.current.x - panel.minX, hue: hue(of: d.tabId))
    }
    guard let gh = f.ghost else { return nil }
    let n = geometry.notch
    let from = tabCenter(gh.tabId, state: st)?.x ?? (sides.followOnLeft ? n.maxX + 40 : n.minX - 40)
    let to = sides.followOnLeft ? n.minX - 40 : n.maxX + 40
    let t = 0.5 - 0.5 * cos(Double.pi * gh.t)                         // ease-in-out
    return WidgetGhost(x: from + (to - from) * CGFloat(t) - panel.minX, hue: hue(of: gh.tabId))
  }

  private func hue(of tabId: String) -> WidgetHue {
    frame.snapshot.tabs?.first { $0.id == tabId }?.state.hue ?? .cu
  }

  /// Strefa strony śledzonych i strony kropek (układ ekranu sceny) z ich elementami.
  private func zones(_ st: WidgetViewState) -> (follow: CGRect, followItems: [WidgetBandItem], dots: CGRect,
                                                dotItems: [WidgetBandItem]) {
    let g = geometry
    let a = g.wingAnchors(left: g.wingWidth(st.leftWing), right: g.wingWidth(st.rightWing))
    return sides.followOnLeft ? (a.left, st.left, a.right, st.right) : (a.right, st.right, a.left, st.left)
  }

  /// Ramki kropek tabów (strona kropek; układ sceny, y w dół).
  func tabFrames(state st: WidgetViewState? = nil) -> [(id: String, rect: CGRect)] {
    let st = st ?? state
    let g = geometry
    let z = zones(st)
    let fr = WidgetBandLayout.frames(z.dotItems, in: z.dots, leading: !sides.followOnLeft)
    var out: [(String, CGRect)] = []
    for (i, item) in z.dotItems.enumerated() where i < fr.count {
      if case let .tab(id, _, _, _) = item {
        let r = fr[i]
        out.append((id, CGRect(x: r.minX - 4, y: 0, width: r.width + 8, height: g.bandHeight)))
      }
    }
    return out
  }

  /// Strefa linii skupienia (strona śledzonych; układ sceny) i taby w kolejności linii.
  func focusZone() -> (rect: CGRect, tabs: [String])? {
    let g = geometry
    let z = zones(state)
    let lines = z.followItems.compactMap { item -> [WidgetFocusLine]? in
      if case let .focusLines(l) = item { return l }
      return nil
    }.first
    guard let l = lines, !l.isEmpty else { return nil }
    let zone = z.follow
    return (CGRect(x: zone.minX - 4, y: 0, width: zone.width + 8, height: g.bandHeight), l.map(\.tabId))
  }

  /// Środek kropki strony kropek najbliższej wcięciu (tab albo otwarty agent; układ sceny) — cel impulsów `sources`.
  var firstDot: CGPoint? {
    let g = geometry
    let z = zones(state)
    let fr = WidgetBandLayout.frames(z.dotItems, in: z.dots, leading: !sides.followOnLeft)
    guard let r = sides.followOnLeft ? fr.first : fr.last else { return nil }
    return CGPoint(x: r.midX, y: g.bandHeight / 2)
  }

  private func tabCenter(_ id: String, state st: WidgetViewState) -> CGPoint? {
    tabFrames(state: st).first { $0.id == id }.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
  }

  // MARK: akcje widgetu w scenie

  var actions: WidgetActions {
    var a = WidgetActions()
    a.rowFrames = { [weak self] f in self?.rowFrames = f }
    a.answerOption = { [weak self] id, opts, _ in
      guard let self, self.scene == .card, id == "landing", let o = opts.first else { return }
      self.act()
      self.user.answered = o
      self.user.answeredAtMs = self.localNow
      self.tick(animated: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(GuideDemo.answerMs + 30)) { self.tick(animated: true) }
    }
    a.answerVoice = { [weak self] _, _ in
      guard let self, self.scene == .card else { return }
      self.act()
      self.user.voice = true
      self.tick(animated: true)
    }
    a.pin = { [weak self] id in self?.toggle(id, bell: false) }
    return a
  }

  /// Pinezka i dzwonek w demo: `notify` (dzwonek) i `card` (pinezka — bez pluginu tak agent trafia z Others na listę).
  private func toggle(_ id: String, bell: Bool) {
    guard scene == .notify || scene == .card else { return }
    act()
    GuideDemo.toggle(&user, id: id, bell: bell, base: frame.snapshot.mine?.pins ?? [:])
    tick(animated: true)
  }

  // MARK: kursor i gesty (układ sceny, y w dół)

  func hover(_ p: CGPoint?) {
    switch scene {
    case .card?: hoverCard(p)
    case .glauka?: hoverPet(p)
    default: break
    }
  }

  private func hoverCard(_ p: CGPoint?) {
    guard let p else { scheduleCollapse(); return }
    let g = geometry
    let screenP = CGPoint(x: p.x, y: GuideStageModel.size.height - p.y)
    let sh = CGRect(x: shell.minX, y: GuideStageModel.size.height - shell.maxY, width: shell.width, height: shell.height)
    guard NotchGeometry.shellContains(screenP, shell: sh, radius: canvas.radius) || g.notch.contains(screenP) else {
      scheduleCollapse()
      return
    }
    hoverOff?.cancel()
    hoverOff = nil
    let local = CGPoint(x: p.x - panel.minX, y: p.y)
    let row = rowFrames.first { $0.value.contains(local) }?.key
    if !user.hover || user.hoverRow != row {
      act()
      user.hover = true
      user.hoverRow = row
      tick(animated: true)
    } else {
      act()
    }
  }

  private func scheduleCollapse() {
    guard user.hover, hoverOff == nil else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.hoverOff = nil
      self.user.hover = false
      self.user.hoverRow = nil
      self.tick(animated: true)
    }
    hoverOff = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
  }

  /// Strefa peta: zewnętrzny koniec strony śledzonych.
  var petZone: CGRect {
    sides.followOnLeft ? CGRect(x: shell.minX - 30, y: 0, width: 80, height: geometry.bandHeight + 10)
      : CGRect(x: shell.maxX - 50, y: 0, width: 80, height: geometry.bandHeight + 10)
  }

  /// Środek sowy (x sceny): przy końcu skorupy po stronie śledzonych.
  var owlCenter: CGFloat {
    sides.followOnLeft ? max(40, shell.minX + 14) : min(GuideStageModel.size.width - 40, shell.maxX - 14)
  }
  /// Lewa krawędź panelu peta w scenie (panel 340 pt, nie wychodzi poza scenę).
  var petPanelX: CGFloat {
    let w = GlaukaPetLayout.panelWidth
    return min(GuideStageModel.size.width - w, max(0, owlCenter - w / 2))
  }

  private func hoverPet(_ p: CGPoint?) {
    let inside = p.map { petZone.contains($0) || (user.petOut && petContent.contains($0)) } ?? false
    if inside {
      petOff?.cancel()
      petOff = nil
      if !user.petOut { act(); user.petOut = true; tick(animated: true) } else { act() }
    } else if user.petOut, !user.petCapsule, petOff == nil {
      let item = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.petOff = nil
        self.user.petOut = false
        self.tick(animated: true)
      }
      petOff = item
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
  }

  private var petContent: CGRect {
    CGRect(x: owlCenter - 80, y: geometry.bandHeight, width: 160, height: 150)
  }

  var petActions: GlaukaPetActions {
    var a = GlaukaPetActions()
    a.togglePerspectiveMenu = { [weak self] in
      guard let self, self.scene == .glauka else { return }
      self.act()
      self.user.petOut = true
      self.user.petCapsule.toggle()
      self.tick(animated: true)
    }
    let hint = { [weak self] in
      guard let self, self.scene == .glauka else { return }
      self.act()
      self.user.petHint = true
      self.tick(animated: true)
    }
    a.pencil = hint
    a.wave = hint
    return a
  }

  private func updatePet() {
    guard scene == .glauka, let p = frame.pet else {
      if pet.visibility != .hidden { pet.visibility = .hidden }
      return
    }
    if pet.sheet == nil, let s = GlaukaPetController.shared.store.sheet { pet.sheet = s }
    let vis: GlaukaVisibility = p.out ? .out : .hidden
    if pet.visibility != vis { pet.visibility = vis }
    if pet.bubble != p.bubble { pet.bubble = p.bubble }
    if pet.conversation.isOpen != p.capsule {
      var c = GlaukaConversation()
      if p.capsule { _ = c.tapOwl() }
      pet.conversation = c
    }
    let mood: GlaukaMood = p.bubble != nil ? .looking : .calm
    if pet.mood != mood { pet.mood = mood }
  }

  /// Przeciąganie kropki (prawdziwe `WidgetTabDrag`): `start` = tab i strona; punkty w układzie sceny.
  func dragChanged(tabId: String, source: WidgetDragSource, start: CGPoint, at p: CGPoint) {
    guard scene == .focus else { return }
    let h = GuideStageModel.size.height
    let sp = CGPoint(x: p.x, y: h - p.y)
    if drag == nil || drag?.tabId != tabId {
      drag = WidgetTabDrag(tabId: tabId, source: source, start: CGPoint(x: start.x, y: h - start.y))
    }
    drag?.move(to: sp)
    if drag?.active == true {
      act()
      if user.dragging != tabId, source == .right { user.dragging = tabId }
      tick(animated: true)
      ghost = WidgetGhost(x: p.x - panel.minX, hue: hue(of: tabId))
    }
  }

  func dragEnded(at p: CGPoint) {
    guard scene == .focus, var d = drag else { return }
    let h = GuideStageModel.size.height
    let out = d.release(at: CGPoint(x: p.x, y: h - p.y), notch: geometry.notch, followSide: sides.followZone)
    drag = nil
    user.dragging = nil
    switch out {
    case let .focus(id): act(); GuideDemo.setFocus(&user, tabId: id, on: true, atMs: localNow)
    case let .unfocus(id): act(); GuideDemo.setFocus(&user, tabId: id, on: false, atMs: localNow)
    case .click, .cancel: break
    }
    tick(animated: true)
    ghost = nil
  }

  /// Menu prawego kliku na kropce albo linii skupienia.
  func focusMenu(tabId: String, on: Bool) {
    guard scene == .focus else { return }
    act()
    GuideDemo.setFocus(&user, tabId: tabId, on: on, atMs: localNow)
    tick(animated: true)
  }

  /// Czy tab jest w skupieniu w bieżącej klatce.
  func focused(_ tabId: String) -> Bool { frame.focus?.tabs.contains { $0.tabId == tabId } ?? false }
}

// MARK: - widok sceny

struct GuideStage: View {
  @ObservedObject var model: GuideStageModel
  var now = Date()

  static let space = "guideStage"

  var body: some View {
    let size = GuideStageModel.size
    ZStack(alignment: .topLeading) {
      GuideDesktop(now: now)
      if model.scene == .finish {
        GuideFinishMenu(frame: model.frame, soundsOn: model.soundsOn, plugin: model.setup.plugin)
      } else {
        notch
        if model.scene == .sources { GuideSourcesOverlay(model: model) }
        if model.scene == .glauka { petLayer }
        WidgetView(state: model.state, canvas: model.canvas, animate: !model.reduceMotion, actions: model.actions,
                   ghost: model.ghost)
          .frame(width: model.panel.width, height: model.panel.height, alignment: .topLeading)
          .offset(x: model.panel.minX)
        if model.scene == .notify { GuideNotifyOverlay(model: model) }
        if model.scene == .focus {
          GuideFocusLens(model: model, now: now)
          GuideFocusHandles(model: model)
        }
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .coordinateSpace(name: GuideStage.space)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(OnbColor.hex(0x33302c), lineWidth: 1))
    .onContinuousHover(coordinateSpace: .named(GuideStage.space)) { phase in
      switch phase {
      case let .active(p): model.hover(p)
      case .ended: model.hover(nil)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("modularOS widget preview")
  }

  /// Wcięcie: czarny prostokąt z dolnymi rogami 8 pt (pod widgetem, jak kamera w prawdziwym ekranie).
  private var notch: some View {
    let n = model.geometry.notch
    return UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
      .fill(Color.black)
      .frame(width: n.width, height: n.height)
      .offset(x: n.minX, y: GuideStageModel.size.height - n.maxY)
  }

  /// Sowa pod pasem przy końcu widgetu po stronie śledzonych (prawdziwy `GlaukaPetRoot`, lokalny magazyn).
  private var petLayer: some View {
    let w = GlaukaPetLayout.panelWidth
    let x = model.petPanelX
    return GlaukaPetRoot(store: model.pet, actions: model.petActions, animate: !model.reduceMotion)
      .coordinateSpace(name: "petRoot")
      .frame(width: w, height: GuideStageModel.size.height - model.geometry.bandHeight, alignment: .top)
      .clipped()
      .offset(x: x, y: model.geometry.bandHeight)
  }
}

/// Pulpit i pasek menu 32 pt (jak dawny `WidgetHomeStep`): gradient, „Finder File Edit”, data z zegara.
struct GuideDesktop: View {
  var now = Date()

  private var clock: String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "EEE d MMM   HH:mm"
    return f.string(from: now)
  }

  var body: some View {
    ZStack(alignment: .top) {
      LinearGradient(stops: [.init(color: OnbColor.hex(0xcdc8c1), location: 0),
                             .init(color: OnbColor.hex(0xb9b3ab), location: 0.6),
                             .init(color: OnbColor.hex(0xaaa49c), location: 1)],
                     startPoint: .top, endPoint: .bottom)
      HStack {
        (Text("Finder").fontWeight(.bold) + Text("   File   Edit"))
        Spacer()
        Text(clock)
      }
      .font(OnbFont.ui(13))
      .foregroundStyle(OnbColor.hex(0x1b1a17))
      .padding(.horizontal, 14)
      .frame(height: 32)
      .background(OnbColor.hex(0xf6f4ef, 0.42))
    }
    .frame(width: GuideStageModel.size.width, height: GuideStageModel.size.height)
    .allowsHitTesting(false)
  }
}
