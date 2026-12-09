// Pokaz „How modularOS works” w oknie „Get started”: u góry scena (ciemny pulpit z paskiem menu i wcięciem) z PRAWDZIWYM
// `WidgetView` na danych demo, pod nią zdanie tytułowe i zdanie wyjaśnienia, na dole licznik „1 of 6”, cichy „Skip”
// i główny „Next” (na ostatniej planszy „Get started”). Klatkę liczy `HowItWorksDemo` (MOCore); scena składa ją tą samą
// drogą co przewodnik i kontroler wcięcia (`WidgetModel` → `WidgetViewState.make` → `WidgetCanvas`), w układzie
// domyślnym (`WidgetSides.default`: kropki po lewej, przypięte po prawej).
//
// Jedyny zegar pokazu to `HowItWorksPlayer.timer` (30 klatek/s, tylko gdy plansza stoi na widocznym ekranie — okno nie
// jest zasłonięte ani zminimalizowane i nie pokazuje ekranu kroku, `setVisible` — a ruch nie jest ograniczony); `stop()` przy wyjściu z pokazu i zamknięciu okna. Przy ograniczonym ruchu plansza stoi na kadrze
// końcowym. Pokaz nie dotyka usługi, agentów, pęku kluczy ani sieci: akcje widgetu w scenie są puste.
import AppKit
import MOCore
import SwiftUI

/// Grafiki pokazu z zasobów aplikacji (sowa z arkusza Glauki w pakiecie). Kadry podmieniają katalog zasobów.
enum HowItWorksArt {
  static var resources: URL? = Bundle.main.resourceURL
  private static var cached: GlaukaSheet??

  /// Arkusz Glauki z pakietu (cała sowa, ta sama co pet); nil = brak zasobu.
  static var sheet: GlaukaSheet? {
    if let c = cached { return c }
    let url = resources?.appendingPathComponent("Pets/glauka/spritesheet.webp")
    let s = url.flatMap { try? Data(contentsOf: $0) }.flatMap { GlaukaSheet.make(from: $0, pixelWidth: 120) }
    cached = .some(s)
    return s
  }

  /// Spokojna klatka sowy (pierwsza klatka nastroju `calm`).
  static var owl: CGImage? {
    guard let s = sheet, let f = GlaukaAtlas.frames(for: .calm, rows: s.rows).first else { return nil }
    return s.image(f)
  }
}

/// Scena i jej widget złożone z klatki.
struct HowItWorksScene: Equatable {
  var state = WidgetViewState.empty
  var canvas = WidgetCanvas(shellWidth: 236, shellHeight: 32, bandHeight: 32, radius: 14)
  /// Ramka panelu w układzie sceny (y w dół).
  var panel = CGRect.zero
  /// Skorupa w układzie sceny (y w dół).
  var shell = CGRect.zero
  var plusRoom: CGFloat = .greatestFiniteMagnitude
}

final class HowItWorksPlayer: ObservableObject {
  /// Scena: szerokość treści okna „Get started” minus marginesy.
  static let size = CGSize(width: 576, height: 300)
  /// Powiększenie sceny wokół wcięcia na planszach bez karty pod pasem (kropki, przypinanie, osoba): pas i kropki są
  /// wtedy wyraźnie widoczne, a scena nie stoi w dwóch trzecich pusta. Plansze z kartą albo polem — bez powiększenia.
  static func zoom(_ s: HowItWorksSlide) -> CGFloat {
    switch s {
    case .dots, .pin, .people: return 1.45
    case .allow, .plus, .superagent: return 1
    }
  }
  /// Wysokość udawanego ekranu (jak MacBook 14″): sufit treści wcięcia jak na prawdziwym ekranie, scena pokazuje jego górę.
  static let screenHeight: CGFloat = 982
  static let geometry = NotchGeometry(screen: NotchScreenInfo(
    isBuiltin: true, frame: CGRect(x: 0, y: 0, width: size.width, height: screenHeight), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: screenHeight - 32, width: (size.width - 180) / 2, height: 32),
    auxiliaryTopRight: CGRect(x: (size.width + 180) / 2, y: screenHeight - 32, width: (size.width - 180) / 2, height: 32)))!
  let sides = WidgetSides.default

  @Published private(set) var slide: HowItWorksSlide = .dots
  @Published private(set) var frame = HowItWorksDemo.frame(.dots, ms: 0)
  @Published private(set) var scene = HowItWorksScene()
  @Published private(set) var playing = false

  /// Ograniczenie ruchu (`accessibilityDisplayShouldReduceMotion`); kadry mogą je wymusić.
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  /// Zegar (ms, monotoniczny); kadry podmieniają.
  var clock: () -> Int = { Int(ProcessInfo.processInfo.systemUptime * 1000) }
  private var timer: Timer?
  /// Pokaz jest widoczny (okno nie zasłonięte, nie zminimalizowane, bez ekranu kroku).
  private(set) var visible = true
  private var origin = 0
  private var frozenMs: Int?
  /// Liczba przeliczeń widgetu (koszt zegara).
  private(set) var composes = 0

  /// Zegar pokazu chodzi.
  var timerRunning: Bool { timer != nil }

  deinit { timer?.invalidate() }

  var geometry: NotchGeometry { Self.geometry }

  /// Plansza na ekranie: animacja od początku (przy ograniczonym ruchu kadr końcowy).
  func play(_ s: HowItWorksSlide) {
    slide = s
    origin = clock()
    playing = true
    tick(force: true)
    retime()
  }

  /// Widoczność pokazu: niewidoczny pokaz nie liczy klatek (zegar stoi), widoczny rusza dalej.
  func setVisible(_ v: Bool) {
    guard v != visible else { return }
    visible = v
    if v { tick(force: true) }
    retime()
  }

  /// Koniec pokazu albo zamknięcie okna: zegar stoi.
  func stop() {
    playing = false
    timer?.invalidate()
    timer = nil
  }

  /// Kadry: klatka w chwili `ms` pętli, bez zegara.
  func freeze(_ s: HowItWorksSlide, at ms: Int) {
    slide = s
    frozenMs = ms
    playing = true
    stopTimerOnly()
    tick(force: true)
  }

  private func stopTimerOnly() {
    timer?.invalidate()
    timer = nil
  }

  private func retime() {
    let run = playing && visible && !reduceMotion && frozenMs == nil
    if run, timer == nil {
      let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick(force: false) }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    } else if !run {
      stopTimerOnly()
    }
  }

  /// Chwila pętli teraz: zegar, kadr kadrów albo kadr końcowy przy ograniczonym ruchu.
  var elapsedMs: Int {
    if let f = frozenMs { return f }
    if reduceMotion { return HowItWorksDemo.endMs(slide) }
    let loop = HowItWorksDemo.loopMs(slide)
    return ((clock() - origin) % loop + loop) % loop
  }

  private func tick(force: Bool) {
    let f = HowItWorksDemo.frame(slide, ms: elapsedMs)
    guard force || f != frame else { return }
    let widgetChanged = force || !f.sameWidget(frame)
    frame = f
    if widgetChanged { compose() }
  }

  // MARK: złożenie widgetu (jak `GuideStageModel.present` i `WidgetController.applyFrame`)

  private func compose() {
    composes += 1
    let g = geometry
    let f = frame
    let m = WidgetModel(snapshot: f.snapshot)
    var flow = AlarmFlow()
    flow.update(alarms: m.alarms, fresh: [])
    var r3 = WidgetR3Context()
    r3.bandHeight = g.bandHeight
    r3.sides = sides
    r3.follow = m.follow
    r3.cellWidth = SurfaceUI.cellWidth
    r3.glaukaCharacter = false
    r3.keyHints = false
    r3.ceiling = WidgetLineLayout.ceiling(screenHeight: g.screen.frame.height)
    func make() -> WidgetViewState {
      WidgetViewState.make(model: m, reason: f.reason, flow: flow, link: .up, interaction: f.interaction, r3: r3)
        .withPeers([], person: nil, owl: f.owl, budget: g.screen.frame.width)
        .withPlus(true, visible: WidgetPlus.visible(expanded: f.plusShown || f.reason != nil, open: f.plus != nil)
                    && (f.plusShown || f.plus != nil))
    }
    var st = make()
    r3.listWidth = max(200, g.expandedWidth(left: g.wingWidth(st.leftWing), right: g.wingWidth(st.rightWing))
                       - 2 * WidgetLineLayout.rowEdge)
    st = make()
    let expanded = st.presentation == .expanded
    let (lw, rw) = (g.wingWidth(st.leftWing), g.wingWidth(st.rightWing))
    let room = WidgetPlusStack.room(maxBody: g.maxBodyHeight, rest: st.bodyHeight)
    let plusH = expanded && f.plus != nil
      ? PlusAgentLayout.height(f.plus, width: g.shellFrames(expanded: true, bodyHeight: 0, left: lw, right: rw).shell.width,
                               room: room) : 0
    let shell = g.shellFrames(expanded: expanded, bodyHeight: st.bodyHeight + plusH, left: lw, right: rw).shell
    let pf = g.panelFrame(forShell: shell)
    let anchors = g.wingAnchors(left: lw, right: rw)
    let radius = expanded ? g.metrics.expandedRadius : g.metrics.restingRadius
    let motion: WidgetCanvas.Motion = scene.canvas.shellHeight == shell.height && !expanded ? .wing : .shell
    let c = WidgetCanvas(shellWidth: shell.width, shellHeight: shell.height, bandHeight: g.bandHeight, radius: radius,
                         ear: g.metrics.ear, leftWing: lw, rightWing: rw, bandPadding: g.metrics.bandPadding,
                         shellX: shell.minX - pf.minX, motion: motion,
                         leftWingX: anchors.left.minX - pf.minX, rightWingX: anchors.right.minX - pf.minX)
    let h = Self.screenHeight
    let next = HowItWorksScene(state: st, canvas: c, panel: CGRect(x: pf.minX, y: 0, width: pf.width, height: Self.size.height),
                               shell: CGRect(x: shell.minX, y: h - shell.maxY, width: shell.width, height: shell.height),
                               plusRoom: room)
    if reduceMotion || frozenMs != nil {
      var t = Transaction()
      t.disablesAnimations = true
      withTransaction(t) { scene = next }
    } else {
      scene = next
    }
  }

  // MARK: kotwice kursora (układ sceny, y w dół)

  /// Ramki elementów strony kropek i strony przypiętych.
  private func items(_ st: WidgetViewState) -> [(item: WidgetBandItem, rect: CGRect)] {
    let g = geometry
    let a = g.wingAnchors(left: g.wingWidth(st.leftWing), right: g.wingWidth(st.rightWing))
    let l = WidgetBandLayout.frames(st.left, in: a.left, leading: true)
    let r = WidgetBandLayout.frames(st.right, in: a.right, leading: false)
    let h = Self.screenHeight
    func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height) }
    return zip(st.left, l).map { ($0, flip($1)) } + zip(st.right, r).map { ($0, flip($1)) }
  }

  func point(_ a: HowItWorksAnchor) -> CGPoint {
    let size = Self.size
    let st = scene.state
    let sh = scene.shell
    let g = geometry
    switch a {
    case .offstage:
      return CGPoint(x: size.width - 70, y: size.height - 26)
    case let .dot(id):
      let gid = HowItWorksDemo.groupId(id)
      for (i, r) in items(st) {
        if case let .tab(tid, _, _, _) = i, tid == gid { return CGPoint(x: r.midX, y: r.midY) }
        if case let .gap(tid) = i, tid == gid { return CGPoint(x: r.midX, y: r.midY) }
      }
      return CGPoint(x: g.notch.minX - 30, y: g.bandHeight / 2)
    case .pinSide:
      return CGPoint(x: g.notch.maxX + 34, y: g.bandHeight / 2)
    case .plusButton:
      for (i, r) in items(st) { if case .plus = i { return CGPoint(x: r.midX, y: r.midY) } }
      return CGPoint(x: sh.minX + 14, y: g.bandHeight / 2)
    case .allow:
      return CGPoint(x: sh.minX + 50, y: g.bandHeight + 120)
    case .assist:
      return CGPoint(x: sh.minX + 20, y: g.bandHeight + 61)
    case .fieldPrimary:
      return CGPoint(x: sh.maxX - 50, y: g.bandHeight + 121)
    case .cardStart:
      return CGPoint(x: sh.minX + 52, y: g.bandHeight + 140)
    }
  }

  /// Kursor w scenie: punkt na drodze między kotwicami (łagodny początek i koniec).
  func cursorPoint(_ c: HowItWorksCursor) -> CGPoint {
    let a = point(c.from), b = point(c.to)
    let t = 0.5 - 0.5 * cos(Double.pi * min(1, max(0, c.t)))
    return CGPoint(x: a.x + (b.x - a.x) * CGFloat(t), y: a.y + (b.y - a.y) * CGFloat(t))
  }

  /// Duch przeciąganej kropki (x w układzie panelu).
  var ghost: WidgetGhost? {
    guard let d = frame.drag else { return nil }
    let a = point(.dot(d.id)), b = point(.pinSide)
    let t = 0.5 - 0.5 * cos(Double.pi * d.t)
    let hue = frame.snapshot.groups?.group(HowItWorksDemo.groupId(d.id))?.state.hue ?? .cu
    return WidgetGhost(x: a.x + (b.x - a.x) * CGFloat(t) - scene.panel.minX, hue: hue)
  }
}

// MARK: - scena

struct HowItWorksStage: View {
  @ObservedObject var player: HowItWorksPlayer

  static let bg = Color(red: 0.105, green: 0.102, blue: 0.098)

  var body: some View {
    let size = HowItWorksPlayer.size
    let sc = player.scene
    let f = player.frame
    ZStack(alignment: .topLeading) {
      desktop
      notch
      WidgetView(state: sc.state, canvas: sc.canvas, animate: !player.reduceMotion, actions: WidgetActions(),
                 ghost: player.ghost, plus: f.plus, plusRoom: sc.plusRoom)
        .frame(width: sc.panel.width, height: sc.panel.height, alignment: .topLeading)
        .offset(x: sc.panel.minX)
      if f.legend { legend.transition(.opacity) }
      if f.pinnedNote { pinnedNote.transition(.opacity) }
      if let q = f.question { HowItWorksQuestionCard(question: q).offset(x: questionX, y: player.geometry.bandHeight + 10)
          .transition(.opacity.combined(with: .offset(y: -6))) }
      if let c = f.cursor { HowItWorksPointer(pressed: c.pressed).position(player.cursorPoint(c)) }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .scaleEffect(HowItWorksPlayer.zoom(player.slide), anchor: .top)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(HubClassicColor.line, lineWidth: 1))
    .animation(player.reduceMotion ? nil : .easeOut(duration: 0.3), value: f.legend)
    .animation(player.reduceMotion ? nil : .easeOut(duration: 0.3), value: f.pinnedNote)
    .animation(player.reduceMotion ? nil : .easeOut(duration: 0.35), value: f.question)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(player.slide.title + " " + player.slide.text)
  }

  /// Ciemny pulpit i pasek menu z przygaszonymi nazwami (góra ekranu Maca): wcięcie stoi na środku paska.
  private var desktop: some View {
    ZStack(alignment: .top) {
      LinearGradient(colors: [Color(red: 0.16, green: 0.155, blue: 0.15), Self.bg], startPoint: .top, endPoint: .bottom)
      HStack(spacing: 14) {
        Image(systemName: "apple.logo").font(.system(size: 12, weight: .medium))
        Text("Finder").fontWeight(.semibold)
        Spacer(minLength: 0)
        Image(systemName: "wifi").font(.system(size: 11, weight: .medium))
        Text("9:41")
      }
      .font(HubClassicFont.ui(12))
      .foregroundStyle(Color.white.opacity(0.34))
      .padding(.horizontal, 14)
      .frame(height: player.geometry.bandHeight)
      .background(Color.white.opacity(0.05))
    }
  }

  private var notch: some View {
    let n = player.geometry.notch
    return UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
      .fill(Color.black)
      .frame(width: n.width, height: n.height)
      .offset(x: n.minX, y: HowItWorksPlayer.screenHeight - n.maxY)
  }

  /// Karta pytania od osoby: pod prawym końcem pasa, przy sowie People.
  private var questionX: CGFloat {
    min(HowItWorksPlayer.size.width - HowItWorksQuestionCard.width - 14,
        player.scene.shell.maxX - HowItWorksQuestionCard.width + 18)
  }

  /// Podpisy kolorów pod pasem (te same słowa co zdanie planszy).
  private var legend: some View {
    HStack(spacing: 18) {
      item(.cu, HowItWorksCopy.legendWorks)
      item(.amber, HowItWorksCopy.legendWaits)
      item(.green, HowItWorksCopy.legendDone)
    }
    .frame(width: HowItWorksPlayer.size.width)
    .offset(y: player.geometry.bandHeight + 34)
  }

  /// Podpis „pinned” pod prawą stroną pasa, tam gdzie stoi przypięta kropka (jak podpisy planszy kropek).
  private var pinnedNote: some View {
    item(.cu, HowItWorksCopy.legendPinned)
      .fixedSize()
      .position(x: player.point(.pinSide).x + 10, y: player.geometry.bandHeight + 22)
  }

  private func item(_ hue: WidgetHue, _ t: String) -> some View {
    HStack(spacing: 6) {
      Circle().fill(hue.rgb.color).frame(width: 8, height: 8)
      Text(t).font(HubClassicFont.ui(12.5, .medium)).foregroundStyle(HubClassicColor.tx)
    }
  }
}

/// Kursor myszy: biała strzałka z czarną obwódką; przy kliknięciu lekko mniejsza.
struct HowItWorksPointer: View {
  let pressed: Bool

  var body: some View {
    Arrow()
      .fill(Color.white)
      .overlay(Arrow().stroke(Color.black, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)))
      .frame(width: 13, height: 20)
      .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
      .scaleEffect(pressed ? 0.86 : 1, anchor: .topLeading)
      .offset(x: 6, y: 9)                                    // czubek strzałki w punkcie kursora
  }

  struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
      var p = Path()
      let w = r.width, h = r.height
      p.move(to: CGPoint(x: 0, y: 0))
      p.addLine(to: CGPoint(x: 0, y: h * 0.78))
      p.addLine(to: CGPoint(x: w * 0.3, y: h * 0.6))
      p.addLine(to: CGPoint(x: w * 0.52, y: h))
      p.addLine(to: CGPoint(x: w * 0.7, y: h * 0.92))
      p.addLine(to: CGPoint(x: w * 0.48, y: h * 0.54))
      p.addLine(to: CGPoint(x: w, y: h * 0.54))
      p.closeSubpath()
      return p
    }
  }
}

/// Karta pytania od osoby w scenie: cała sowa z arkusza Glauki (posłaniec), imię, pytanie. Bez przycisków, które
/// mogłyby coś wysłać: to obraz.
struct HowItWorksQuestionCard: View {
  let question: HowItWorksPersonQuestion
  static let width: CGFloat = 250

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      if let owl = HowItWorksArt.owl {
        Image(decorative: owl, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
          .frame(width: 40, height: 44)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text("\(question.name) asks you").font(HubClassicFont.ui(12.5, .semibold)).foregroundStyle(WidgetUI.tx)
        Text(question.text).font(HubClassicFont.ui(12.5)).foregroundStyle(WidgetUI.tx2)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .frame(width: Self.width, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
  }
}

// MARK: - plansza w oknie

/// Pokaz w oknie „Get started”: scena, dwa zdania, licznik, „Skip” i „Next”.
struct HowItWorksView: View {
  let tour: HowItWorksTour
  @ObservedObject var player: HowItWorksPlayer
  var next: () -> Void = {}
  var skip: () -> Void = {}

  /// Wysokość treści okna z pokazem (stała: okno nie skacze między planszami).
  static let height: CGFloat = 22 + HowItWorksPlayer.size.height + 18 + 46 + 18 + 30 + 18

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HowItWorksStage(player: player)
      VStack(alignment: .leading, spacing: 4) {
        Text(tour.slide.title).font(HubClassicFont.ui(17, .bold)).tracking(-0.2).foregroundStyle(HubClassicColor.tx)
        Text(tour.slide.text).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      }
      .frame(height: 46, alignment: .topLeading)
      .padding(.top, 18)
      HStack(spacing: 10) {
        Text(tour.counter).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim).monospacedDigit()
        Spacer(minLength: 0)
        if !tour.last {
          Button(HowItWorksCopy.skip, action: skip).moButton(.quiet, size: .small)
        }
        Button(tour.primary, action: next).moButton(.primary, size: .small, arrow: false)
          .keyboardShortcut(.defaultAction)
      }
      .frame(height: 30)
      .padding(.top, 18)
    }
    .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 18)
    .frame(width: HubClassicView.size.width, height: Self.height, alignment: .topLeading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(HowItWorksCopy.title)
  }
}
