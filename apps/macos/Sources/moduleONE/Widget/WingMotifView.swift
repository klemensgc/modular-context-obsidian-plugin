// Animacje lewego skrzydła i oddech tabu (ANIM; klasy makiet `.pl`, `.chk`, `.amb`, `.gl`): linia postępu z iskrą i liczbą mono, ptaszek z zielonym błyskiem → spokojna zielona kropka,
// bursztynowa kropka z oddechem poświaty (ok. 2,5 s, nie miga), śpiąca mini Glauka (zamknięte oczy, powolny oddech).
// Co wyświetlić, liczy MOCore (`WingMotif`); tu tylko rysunek i ruch. Tempo spokojne (`WingLayout.*Seconds`).
//
// Wydajność (widget animuje się cały czas, cel < 2 % jednego rdzenia): ruch to animacje Core Animation na małych
// warstwach (`CABasicAnimation`/`CAKeyframeAnimation`, oddech jako nieskończona animacja z autoodwróceniem), więc
// klatki liczy serwer okien, a proces aplikacji nie rysuje nic między zmianami stanu. Pierwsza wersja z `TimelineView`
// (`.animation(minimumInterval:)`, 15–30 klatek/s, tylko mały `Canvas`) kosztowała w uprzęży 3,5–4,7 % rdzenia —
// każda klatka SwiftUI to przebieg grafu i zatwierdzenie warstw hosta (ok. 1,9 ms) — więc nie spełniała celu.
// Oddech kropek liczy fazę z `CACurrentMediaTime()`, więc lewa kropka i tab, który
// czeka, oddychają razem. „Ogranicz ruch” w macOS ignorujemy (dec. 6: animacje zawsze).
//
// Zrzuty (`animate == false`, ImageRenderer nie rysuje widoków AppKit): ten sam rysunek z `Canvas` w chwili
// `wingStill` (sekundy od początku ruchu; nil = stan spoczynkowy).
import AppKit
import MOCore
import QuartzCore
import SwiftUI

/// Chwila (s) rysunku w zrzutach bez animacji; nil = stan spoczynkowy.
private struct WingStillKey: EnvironmentKey { static let defaultValue: Double? = nil }

extension EnvironmentValues {
  var wingStill: Double? {
    get { self[WingStillKey.self] }
    set { self[WingStillKey.self] = newValue }
  }
}

/// Motyw lewego skrzydła w spoczynku.
struct WingMotifView: View {
  let motif: WingMotif
  var animate = true
  /// motyw po prawej stronie wcięcia — linia przy kamerze, liczba na zewnątrz (lustro).
  var mirrored = false
  let actions: WidgetActions

  var body: some View {
    switch motif {
    case let .progress(p):
      WingProgressView(progress: p, animate: animate, mirrored: mirrored)
    case let .finished(key, sending):
      clickable(key) { WingCheckView(animate: animate) }.opacity(sending ? 0.4 : 1)
    case let .waiting(hue, key, sending):
      clickable(key) { BreathingDot(hue: hue, animate: animate) }.opacity(sending ? 0.4 : 1)
    case .resting:
      WidgetDotView(hue: .dim, dimmed: true)
    case .sleeping:
      SleepingGlauka(animate: animate)
    }
  }

  /// Kropka z alarmem obserwowanego: klik = ack (jak kropka alarmu); bez alarmu zwykły klik skorupy.
  @ViewBuilder private func clickable<C: View>(_ key: String?, @ViewBuilder _ c: () -> C) -> some View {
    if let key {
      c().overlay(
        Color.clear
          .frame(width: WidgetLayout.alarmHit, height: WidgetLayout.alarmHit)
          .contentShape(Rectangle())
          .onTapGesture { actions.ackAlarm(key) }
      )
      .accessibilityElement()
      .accessibilityLabel("Dismiss alert")
      .accessibilityAddTraits(.isButton)
    } else {
      c()
    }
  }
}

// MARK: - wspólne

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
private func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp01(x), 3) }
private func easeInOut(_ x: Double) -> Double {
  let t = clamp01(x)
  return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
}

/// Oddech 0…1…0 z okresem `period` (cosinus: dołek w 0, szczyt w połowie, bez szarpnięcia).
private func breath(_ t: Double, period: Double) -> Double { (1 - cos(2 * .pi * t / period)) / 2 }

/// Zapas pola rysunku na poświatę wokół kropki (pt; poza szerokością skrzydła, ujemny padding).
private let dotPad: CGFloat = 8
/// Zapas wokół ptaszka na błysk.
private let checkPad: CGFloat = 8

/// Iskra w chwili `s` (ułamek `sparkSeconds`): rozbłysk do 12 %, zanik do 60 % (makieta `@keyframes spark`).
private func sparkLook(_ s: Double) -> (alpha: Double, scale: Double)? {
  guard s >= 0, s < 0.6 else { return nil }
  if s < 0.12 {
    let k = easeOut(s / 0.12)
    return (k, 0.4 + 0.6 * k)
  }
  let k = 1 - easeInOut((s - 0.12) / 0.48)
  return (k, 0.6 + 0.4 * k)
}

/// Host warstw Core Animation (y w górę, jak domyślne warstwy). Podwarstwy rozkłada `place` przy każdej zmianie
/// rozmiaru, bez animacji; ruch dokładają widoki niżej.
class WingLayerView: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer = CALayer()
    layer?.masksToBounds = false
  }

  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }      // kliknięcia obsługuje SwiftUI nad warstwą

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    place(bounds)
    CATransaction.commit()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    let scale = window?.backingScaleFactor ?? 2
    func set(_ l: CALayer) {
      l.contentsScale = scale
      l.sublayers?.forEach(set)
    }
    if let l = layer { set(l) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { restart() }
  }

  func place(_ b: CGRect) {}
  /// Nieskończone animacje po (ponownym) wejściu do okna.
  func restart() {}

  static func circle(_ color: CGColor) -> CALayer {
    let l = CALayer()
    l.backgroundColor = color
    return l
  }

  static func glow(_ rgb: WidgetRGB, alpha: Double) -> CAGradientLayer {
    let g = CAGradientLayer()
    g.type = .radial
    g.colors = [rgb.cg(alpha), rgb.cg(0)]
    g.startPoint = CGPoint(x: 0.5, y: 0.5)
    g.endPoint = CGPoint(x: 1, y: 1)
    return g
  }

  static func setCircle(_ l: CALayer, center c: CGPoint, radius r: CGFloat) {
    l.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
    l.position = c
    l.cornerRadius = r
  }
}

// MARK: - linia postępu z iskrą

/// Liczba mono po lewej i cienka linia: wypełnienie dobiega do nowego ułamka, przy każdej akcji (`sparkSeq`) na czole
/// zapala się iskra.
struct WingProgressView: View {
  let progress: WingProgress
  var animate = true
  /// Po prawej stronie wcięcia: linia, potem liczba (wyrównana do lewej); linia wypełnia się zawsze od lewej.
  var mirrored = false

  @Environment(\.wingStill) private var still

  var body: some View {
    HStack(spacing: WingLayout.labelGap) {
      if !mirrored { label }
      line
        .frame(width: WingLayout.lineWidth + 2 * WingLayout.sparkGlow, height: 2 * WingLayout.sparkGlow + 4)
        .padding(.horizontal, -WingLayout.sparkGlow)
      if mirrored { label }
    }
    .accessibilityElement()
    .accessibilityLabel(progress.label.map { "Working, \($0)" } ?? "Working")
  }

  @ViewBuilder private var label: some View {
    if let l = progress.label {
      Text(verbatim: l).font(WidgetUI.bandMono()).foregroundStyle(WidgetUI.tx)
        .lineLimit(1).fixedSize()
        .frame(width: WingLayout.labelWidth(l), alignment: mirrored ? .leading : .trailing)
    }
  }

  @ViewBuilder private var line: some View {
    if animate {
      ProgressLineLayer(fraction: progress.fraction ?? 0, sparkSeq: progress.sparkSeq)
    } else {
      let f = progress.fraction ?? 0, s = (still ?? 0.22) / WingLayout.sparkSeconds
      Canvas { g, size in WingProgressView.draw(g, size, fill: f, spark: s) }
    }
  }

  /// Rysunek linii (zrzuty): tor, wypełnienie `fill`, iskra w chwili `spark` (ułamek czasu iskry).
  static func draw(_ g: GraphicsContext, _ size: CGSize, fill: Double, spark: Double) {
    let pad = WingLayout.sparkGlow, w = WingLayout.lineWidth, th = WingLayout.lineThickness
    let y = size.height / 2
    g.fill(Path(roundedRect: CGRect(x: pad, y: y - th / 2, width: w, height: th), cornerRadius: th / 2),
           with: .color(WidgetUI.line))
    if fill > 0.001 {
      g.fill(Path(roundedRect: CGRect(x: pad, y: y - th / 2, width: max(th, w * CGFloat(min(1, fill))), height: th),
                  cornerRadius: th / 2), with: .color(WidgetUI.cu))
    }
    guard let (k, scale) = sparkLook(spark) else { return }
    let r = WingLayout.spark / 2
    let cx = pad + min(max(w * CGFloat(min(1, fill)), r), w - r)
    let glow = WingLayout.sparkGlow * CGFloat(scale)
    g.fill(Path(ellipseIn: CGRect(x: cx - glow, y: y - glow, width: 2 * glow, height: 2 * glow)), with: .radialGradient(
      Gradient(colors: [WidgetUI.cu.opacity(0.7 * k), WidgetUI.cu.opacity(0)]),
      center: CGPoint(x: cx, y: y), startRadius: 0, endRadius: glow))
    let core = r * CGFloat(scale)
    g.fill(Path(ellipseIn: CGRect(x: cx - core, y: y - core, width: 2 * core, height: 2 * core)),
           with: .color(WidgetUI.spark.opacity(k)))
  }
}

/// Linia na warstwach: tor, wypełnienie (dobieg `fillSeconds`), iskra (klatki kluczowe `sparkSeconds`).
private struct ProgressLineLayer: NSViewRepresentable {
  let fraction: Double
  let sparkSeq: Int

  func makeNSView(context: Context) -> LineView {
    let v = LineView(frame: .zero)
    v.fraction = fraction
    v.sparkSeq = sparkSeq
    return v
  }

  func updateNSView(_ v: LineView, context: Context) {
    if v.fraction != fraction { v.setFraction(fraction) }
    if v.sparkSeq != sparkSeq {
      v.sparkSeq = sparkSeq
      v.fireSpark()
    }
  }

  final class LineView: WingLayerView {
    var fraction: Double = 0
    var sparkSeq = 0
    private let track = WingLayerView.circle(WidgetTokens.line.cg())
    private let fill = WingLayerView.circle(WidgetTokens.cu.cg())
    private let spark = CALayer()
    private let halo = WingLayerView.glow(WidgetTokens.cu, alpha: 0.7)
    private let core = WingLayerView.circle(WidgetTokens.spark.cg())

    override init(frame: NSRect) {
      super.init(frame: frame)
      fill.anchorPoint = CGPoint(x: 0, y: 0.5)
      spark.opacity = 0
      spark.addSublayer(halo)
      spark.addSublayer(core)
      [track, fill, spark].forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { nil }

    private var lineY: CGFloat { bounds.midY }
    private func fillWidth(_ f: Double) -> CGFloat {
      max(WingLayout.lineThickness, WingLayout.lineWidth * CGFloat(min(1, max(0, f))))
    }
    private func front(_ f: Double) -> CGPoint {
      let r = WingLayout.spark / 2
      return CGPoint(x: WingLayout.sparkGlow + min(max(WingLayout.lineWidth * CGFloat(min(1, max(0, f))), r),
                                                   WingLayout.lineWidth - r), y: lineY)
    }

    override func place(_ b: CGRect) {
      let th = WingLayout.lineThickness, pad = WingLayout.sparkGlow
      track.frame = CGRect(x: pad, y: b.midY - th / 2, width: WingLayout.lineWidth, height: th)
      track.cornerRadius = th / 2
      fill.bounds = CGRect(x: 0, y: 0, width: fillWidth(fraction), height: th)
      fill.position = CGPoint(x: pad, y: b.midY)
      fill.cornerRadius = th / 2
      fill.isHidden = fraction <= 0.001
      spark.bounds = CGRect(x: 0, y: 0, width: 2 * pad, height: 2 * pad)
      spark.position = front(fraction)
      WingLayerView.setCircle(halo, center: CGPoint(x: pad, y: pad), radius: pad)
      WingLayerView.setCircle(core, center: CGPoint(x: pad, y: pad), radius: WingLayout.spark / 2)
    }

    /// Dobieg wypełnienia (i czoła iskry) od bieżącej, widocznej wartości.
    func setFraction(_ f: Double) {
      let from = fill.presentation()?.bounds.width ?? fill.bounds.width
      let fromPos = spark.presentation()?.position ?? spark.position
      fraction = f
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fill.isHidden = false
      fill.bounds.size.width = fillWidth(f)
      spark.position = front(f)
      CATransaction.commit()
      let ease = CAMediaTimingFunction(name: .easeInEaseOut)
      let a = CABasicAnimation(keyPath: "bounds.size.width")
      a.fromValue = from
      a.toValue = fillWidth(f)
      a.duration = WingLayout.fillSeconds
      a.timingFunction = ease
      fill.add(a, forKey: "fill")
      let p = CABasicAnimation(keyPath: "position")
      p.fromValue = NSValue(point: fromPos)
      p.toValue = NSValue(point: front(f))
      p.duration = WingLayout.fillSeconds
      p.timingFunction = ease
      spark.add(p, forKey: "front")
      if f <= 0.001 {
        DispatchQueue.main.asyncAfter(deadline: .now() + WingLayout.fillSeconds) { [weak self] in
          guard let self, self.fraction <= 0.001 else { return }
          self.fill.isHidden = true
        }
      }
    }

    /// Iskra na czole: rozbłysk do 12 % czasu, zanik do 60 % (makieta `@keyframes spark`).
    func fireSpark() {
      let o = CAKeyframeAnimation(keyPath: "opacity")
      o.values = [0, 1, 0, 0]
      o.keyTimes = [0, 0.12, 0.6, 1]
      o.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut),
                           CAMediaTimingFunction(name: .linear)]
      let s = CAKeyframeAnimation(keyPath: "transform.scale")
      s.values = [0.4, 1, 0.6, 0.6]
      s.keyTimes = o.keyTimes
      s.timingFunctions = o.timingFunctions
      let g = CAAnimationGroup()
      g.animations = [o, s]
      g.duration = WingLayout.sparkSeconds
      spark.add(g, forKey: "spark")
    }
  }
}

// MARK: - skończył: ptaszek → zielona kropka

/// Ptaszek rysuje się (0,8 s) z krótkim zielonym błyskiem, trzyma się chwilę i przechodzi w spokojną zieloną kropkę.
struct WingCheckView: View {
  var animate = true

  @Environment(\.wingStill) private var still

  static var total: Double { WingLayout.checkDrawSeconds + WingLayout.checkHoldSeconds + WingLayout.checkToDotSeconds }

  var body: some View {
    Group {
      if animate {
        CheckLayer()
      } else {
        let t = still ?? WingCheckView.total + 1
        Canvas { g, size in WingCheckView.draw(g, size, t: t) }
      }
    }
    .frame(width: WingLayout.check + 2 * checkPad, height: WingLayout.check + 2 * checkPad)
    .padding(-checkPad)
    .frame(width: WingLayout.check, height: WingLayout.check)
    .accessibilityElement()
    .accessibilityLabel("Done")
  }

  /// Ścieżka makiety `M4 10.5l4 4 8-9` w polu 20 → `check` pt wokół środka `c` (y w dół).
  static func checkPath(center c: CGPoint, flipY: Bool = false) -> Path {
    let k = WingLayout.check / 20
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: c.x + (x - 10) * k, y: c.y + (flipY ? -1 : 1) * (y - 10) * k)
    }
    var path = Path()
    path.move(to: p(4, 10.5))
    path.addLine(to: p(8, 14.5))
    path.addLine(to: p(16, 5.5))
    return path
  }

  static var morphStart: Double { WingLayout.checkDrawSeconds + WingLayout.checkHoldSeconds }
  static var flashStart: Double { WingLayout.checkDrawSeconds * 0.55 }

  /// Rysunek w chwili `t` od przejścia (zrzuty).
  static func draw(_ g: GraphicsContext, _ size: CGSize, t: Double) {
    let c = CGPoint(x: size.width / 2, y: size.height / 2)
    let drawn = easeOut(t / WingLayout.checkDrawSeconds)
    let m = easeInOut((t - morphStart) / WingLayout.checkToDotSeconds)
    let f = (t - flashStart) / WingLayout.checkFlashSeconds
    if f > 0, f < 1 {
      let a = sin(.pi * f)
      let r = WingLayout.check * (0.45 + 0.35 * CGFloat(f))
      g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .radialGradient(
        Gradient(colors: [WidgetHue.green.color.opacity(0.55 * a), WidgetHue.green.color.opacity(0)]),
        center: c, startRadius: 0, endRadius: r))
    }
    if m < 1 {
      let s = 1 - 0.45 * CGFloat(m)
      var gg = g
      gg.opacity = 1 - m
      gg.translateBy(x: c.x, y: c.y)
      gg.scaleBy(x: s, y: s)
      gg.translateBy(x: -c.x, y: -c.y)
      gg.stroke(checkPath(center: c).trimmedPath(from: 0, to: max(0.001, drawn)), with: .color(WidgetHue.green.color),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
    if m > 0 {
      let r = WidgetLayout.dot / 2
      var gg = g
      gg.opacity = m
      gg.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
              with: .color(WidgetHue.green.color))
    }
  }
}

/// Ptaszek na warstwach: `strokeEnd` 0 → 1, błysk (krąg poświaty), potem ptaszek gaśnie i maleje, a kropka wchodzi.
/// Jednorazowo, od pojawienia się widoku; stan końcowy (kropka) zostaje w modelu warstw.
private struct CheckLayer: NSViewRepresentable {
  func makeNSView(context: Context) -> CheckView { CheckView(frame: .zero) }
  func updateNSView(_ v: CheckView, context: Context) {}

  final class CheckView: WingLayerView {
    private let flash = WingLayerView.glow(WidgetTokens.green, alpha: 0.55)
    private let check = CAShapeLayer()
    private let dot = WingLayerView.circle(WidgetTokens.green.cg())
    private var played = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      check.fillColor = nil
      check.strokeColor = WidgetTokens.green.cg()
      check.lineWidth = 2
      check.lineCap = .round
      check.lineJoin = .round
      flash.opacity = 0
      check.opacity = 0                 // stan końcowy w modelu: ptaszek zgasł, kropka świeci
      [flash, check, dot].forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func place(_ b: CGRect) {
      let c = CGPoint(x: b.midX, y: b.midY)
      let r = WingLayout.check * 0.8
      WingLayerView.setCircle(flash, center: c, radius: r)
      check.frame = b
      check.path = WingCheckView.checkPath(center: c, flipY: true).cgPath
      WingLayerView.setCircle(dot, center: c, radius: WidgetLayout.dot / 2)
    }

    override func restart() {
      guard !played else { return }
      played = true
      let t0 = CACurrentMediaTime()
      func anim(_ key: String, _ values: [Any], _ times: [NSNumber], begin: Double, dur: Double) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.keyTimes = times
        a.beginTime = t0 + begin
        a.duration = dur
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        return a
      }
      let draw = anim("strokeEnd", [0, 1], [0, 1], begin: 0, dur: WingLayout.checkDrawSeconds)
      draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)      // easeOutCubic
      check.add(draw, forKey: "draw")
      let morph = WingCheckView.morphStart, toDot = WingLayout.checkToDotSeconds
      let ease = CAMediaTimingFunction(name: .easeInEaseOut)
      let fade = anim("opacity", [1, 1, 0], [0, NSNumber(value: morph / (morph + toDot)), 1], begin: 0, dur: morph + toDot)
      fade.timingFunction = ease
      check.add(fade, forKey: "fade")
      let shrink = anim("transform.scale", [1, 1, 0.55], fade.keyTimes!, begin: 0, dur: morph + toDot)
      check.add(shrink, forKey: "shrink")
      let dotIn = anim("opacity", [0, 0, 1], fade.keyTimes!, begin: 0, dur: morph + toDot)
      dotIn.timingFunction = ease
      dot.add(dotIn, forKey: "in")
      let fl = WingLayout.checkFlashSeconds
      let glow = anim("opacity", [0, 1, 0], [0, 0.5, 1], begin: WingCheckView.flashStart, dur: fl)
      glow.timingFunction = ease
      flash.add(glow, forKey: "flash")
      let grow = anim("transform.scale", [0.56, 0.78, 1], [0, 0.5, 1], begin: WingCheckView.flashStart, dur: fl)
      flash.add(grow, forKey: "grow")
    }
  }
}

// MARK: - oddychająca kropka (czeka na Ciebie; tab z czekającym)

/// Kropka 7 pt z wolnym oddechem poświaty (okres `breathSeconds`, nie miga).
struct BreathingDot: View {
  let hue: WidgetHue
  var dimmed = false
  var animate = true

  @Environment(\.wingStill) private var still

  var body: some View {
    Group {
      if animate {
        BreathLayer(hue: hue)
      } else {
        let b = breath(still ?? WingLayout.breathSeconds / 2, period: WingLayout.breathSeconds)
        Canvas { g, size in BreathingDot.draw(g, size, hue: hue, b: b) }
      }
    }
    .frame(width: WidgetLayout.dot + 2 * dotPad, height: WidgetLayout.dot + 2 * dotPad)
    .padding(-dotPad)
    .frame(width: WidgetLayout.dot, height: WidgetLayout.dot)
    .opacity(dimmed ? 0.4 : 1)
  }

  /// Promień poświaty w szczycie oddechu (dołek: sama kropka).
  static let glowMax = WidgetLayout.dot / 2 + 1.5 + 4.5

  static func draw(_ g: GraphicsContext, _ size: CGSize, hue: WidgetHue, b: Double) {
    let c = CGPoint(x: size.width / 2, y: size.height / 2)
    let glow = WidgetLayout.dot / 2 + 1.5 + 4.5 * CGFloat(b)
    g.fill(Path(ellipseIn: CGRect(x: c.x - glow, y: c.y - glow, width: 2 * glow, height: 2 * glow)),
           with: .radialGradient(Gradient(colors: [hue.color.opacity(0.6 * b), hue.color.opacity(0)]),
                                 center: c, startRadius: WidgetLayout.dot / 2 - 0.5, endRadius: glow))
    let r = WidgetLayout.dot / 2
    g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(hue.color))
  }
}

/// Oddech na warstwach: poświata (gradient promienisty) rośnie i jaśnieje, autoodwrócenie, bez końca; faza z zegara
/// mediów, więc wszystkie oddychające kropki są zgrane.
private struct BreathLayer: NSViewRepresentable {
  let hue: WidgetHue

  func makeNSView(context: Context) -> BreathView {
    let v = BreathView(frame: .zero)
    v.setHue(hue)
    return v
  }

  func updateNSView(_ v: BreathView, context: Context) { v.setHue(hue) }

  final class BreathView: WingLayerView {
    private var hue: WidgetHue?
    private let glow = CAGradientLayer()
    private let dot = CALayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      glow.type = .radial
      glow.startPoint = CGPoint(x: 0.5, y: 0.5)
      glow.endPoint = CGPoint(x: 1, y: 1)
      glow.opacity = 0
      [glow, dot].forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { nil }

    func setHue(_ h: WidgetHue) {
      guard h != hue else { return }
      hue = h
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      // Gradient od krawędzi kropki: wnętrze kółka poświaty do promienia kropki zakrywa sama kropka.
      glow.colors = [h.rgb.cg(0.6), h.rgb.cg(0.6), h.rgb.cg(0)]
      glow.locations = [0, NSNumber(value: Double((WidgetLayout.dot / 2 - 0.5) / BreathingDot.glowMax)), 1]
      dot.backgroundColor = h.rgb.cg()
      CATransaction.commit()
    }

    override func place(_ b: CGRect) {
      let c = CGPoint(x: b.midX, y: b.midY)
      WingLayerView.setCircle(glow, center: c, radius: BreathingDot.glowMax)
      WingLayerView.setCircle(dot, center: c, radius: WidgetLayout.dot / 2)
    }

    override func restart() {
      let p = WingLayout.breathSeconds
      let now = CACurrentMediaTime()
      let begin = now - now.truncatingRemainder(dividingBy: p)    // dołek oddechu na wielokrotności okresu
      let ease = CAMediaTimingFunction(name: .easeInEaseOut)
      let o = CABasicAnimation(keyPath: "opacity")
      o.fromValue = 0
      o.toValue = 1
      let s = CABasicAnimation(keyPath: "transform.scale")
      s.fromValue = (WidgetLayout.dot / 2 + 1.5) / BreathingDot.glowMax
      s.toValue = 1
      for a in [o, s] {
        a.duration = p / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = ease
        a.beginTime = begin
        a.isRemovedOnCompletion = false
      }
      glow.add(o, forKey: "breathOpacity")
      glow.add(s, forKey: "breathScale")
    }
  }
}

// MARK: - śpiąca mini Glauka

/// Głowa Glauki z medalionu (ten sam obraz w binarce, bez nowych zasobów) w kółku 22 pt, kadr na oczy; powieki
/// w kolorze piór z kreską zamkniętego oka (obraz składany raz); powolny oddech: skala i jasność, okres `sleepSeconds`.
struct SleepingGlauka: View {
  var animate = true

  @Environment(\.wingStill) private var still

  var body: some View {
    Group {
      if animate {
        SleepLayer()
      } else {
        let b = breath(still ?? WingLayout.sleepSeconds / 4, period: WingLayout.sleepSeconds)
        Canvas { g, size in
          let d = size.width * CGFloat(SleepingGlauka.minScale + (1 - SleepingGlauka.minScale) * b)
          let r = CGRect(x: (size.width - d) / 2, y: (size.height - d) / 2, width: d, height: d)
          var gg = g
          gg.opacity = SleepingGlauka.minAlpha + (SleepingGlauka.maxAlpha - SleepingGlauka.minAlpha) * b
          if let img = SleepingGlauka.face { gg.draw(Image(decorative: img, scale: 1), in: r) }
        }
      }
    }
    .frame(width: WingLayout.glauka, height: WingLayout.glauka)
    .accessibilityElement()
    .accessibilityLabel("Glauka is asleep")
  }

  static let minScale = 0.94
  static let minAlpha = 0.78
  static let maxAlpha = 0.95

  /// Kadr głowy w pikselach obrazu 112×112 (oczy na ok. 46 % wysokości kadru) i oczy (środek, promień, połowa jasna).
  private static let crop = CGRect(x: 18, y: 14, width: 76, height: 76)
  private static let eyes: [(x: CGFloat, y: CGFloat, r: CGFloat, light: Bool)] = [(38.3, 49, 9.6, true),
                                                                                  (73.7, 49.5, 9.6, false)]

  /// Twarz śpiącej Glauki (kółko z obrysem), 3× wielkości w pasie; składana raz.
  static let face: CGImage? = {
    let px = Int(WingLayout.glauka * 3)
    guard let cal = GlaukaMedallion.calm,
          let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let side = CGFloat(px)
    // Układ y w dół (jak obraz): odwrócony kontekst.
    ctx.translateBy(x: 0, y: side)
    ctx.scaleBy(x: 1, y: -1)
    ctx.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
    ctx.clip()
    let k = side / crop.width
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - crop.minX) * k, y: (y - crop.minY) * k) }
    let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let o = p(0, 0)
    cal.draw(in: CGRect(x: o.x, y: o.y, width: 112 * k, height: 112 * k), from: .zero, operation: .sourceOver,
             fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    NSGraphicsContext.restoreGraphicsState()
    for e in eyes {
      let c = p(e.x, e.y), r = e.r * k
      ctx.setFillColor((e.light ? WidgetTokens.sleepLidLight : WidgetTokens.sleepLidDark).cg())
      ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
      ctx.setStrokeColor(WidgetTokens.sleepLash.cg())
      ctx.setLineWidth(max(2.4, r * 0.32))
      ctx.setLineCap(.round)
      ctx.move(to: CGPoint(x: c.x - r * 0.72, y: c.y - r * 0.05))
      ctx.addQuadCurve(to: CGPoint(x: c.x + r * 0.72, y: c.y - r * 0.05), control: CGPoint(x: c.x, y: c.y + r * 0.62))
      ctx.strokePath()
    }
    ctx.resetClip()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: WidgetTokens.medallionRingAlpha))
    ctx.setLineWidth(1.5)
    ctx.strokeEllipse(in: CGRect(x: 0.75, y: 0.75, width: side - 1.5, height: side - 1.5))
    return ctx.makeImage()
  }()
}

/// Oddech Glauki na warstwie: skala 0,94 ↔ 1 i jasność, autoodwrócenie, bez końca.
private struct SleepLayer: NSViewRepresentable {
  func makeNSView(context: Context) -> SleepView { SleepView(frame: .zero) }
  func updateNSView(_ v: SleepView, context: Context) {}

  final class SleepView: WingLayerView {
    private let face = CALayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      face.contents = SleepingGlauka.face
      face.contentsGravity = .resizeAspect
      face.opacity = Float(SleepingGlauka.minAlpha)
      layer?.addSublayer(face)
    }

    required init?(coder: NSCoder) { nil }

    override func place(_ b: CGRect) { face.frame = b }

    override func restart() {
      let p = WingLayout.sleepSeconds
      let now = CACurrentMediaTime()
      let ease = CAMediaTimingFunction(name: .easeInEaseOut)
      let s = CABasicAnimation(keyPath: "transform.scale")
      s.fromValue = SleepingGlauka.minScale
      s.toValue = 1
      let o = CABasicAnimation(keyPath: "opacity")
      o.fromValue = SleepingGlauka.minAlpha
      o.toValue = SleepingGlauka.maxAlpha
      for a in [s, o] {
        a.duration = p / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = ease
        a.beginTime = now - now.truncatingRemainder(dividingBy: p)
        a.isRemovedOnCompletion = false
      }
      face.add(s, forKey: "sleepScale")
      face.add(o, forKey: "sleepOpacity")
    }
  }
}
