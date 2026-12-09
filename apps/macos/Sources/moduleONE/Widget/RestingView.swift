// Skrzydła pasa widgetu przy wcięciu (WP-DESKTOP DT-6; K0-77; makieta `Notch-spoczynek`; skrzydła WIDGET2 i ANIM
// 14.11; R2 14.11): lewe skrzydło = motyw obserwowanego / przypiętego (`WingMotifView`: linia postępu z iskrą i liczbą,
// ptaszek → zielona kropka, oddychająca kropka, śpiąca Glauka), prawe = jedna kropka na tab pluginu (tab z czekającym
// agentem oddycha jak lewa kropka; przy starym pluginie kropka na otwartego agenta); środek zostaje pusty (tam jest
// kamera).
//
// R2 (D1): skrzydła leżą w STAŁYCH punktach okna przyklejonych do wcięcia (`NotchGeometry.wingAnchors`), także po
// rozwinięciu — skorupa rośnie wokół nich, a one się nie ruszają. W trybie rundy 2 (demon z `mine`): lewe skrzydło =
// motyw najpilniejszego przypiętego + małe kropki pozostałych przypiętych, klik = terminal przypiętego (D5), bez
// kropek alarmów; kropka tabu: klik = ten tab w Obsidianie (D4), najechanie liczy kontroler (nazwa pod kropką).
// Stary demon: kropki alarmów do kliknięcia (ack) i pinezka panelu na końcu prawego skrzydła, jak przed R2.
//
// R3 (S1–S3): lewe skrzydło składa `WidgetLeftWing` (MOCore) — znak końca workflowu, linie skupienia (1–3, jedna pod
// drugą: liczba faz + linia + kropka taba z obwódką „przeniesiona”, bez workflowu sama kropka), linia biegnącego
// workflowu albo motyw przypiętego; przegrani jako kropki 4 pt na zewnętrznym końcu. Po prawej luka (pusty pierścień
// 4 pt, 30 % krycia) w miejscu kropki przeniesionej na lewo. Obwódka auto (W2, niebieska 1,5 pt) na kropce taba.
// Przeciąganie i prawy klik na kropkach łapie panel (`NotchPanel.onGesture`) — tu tylko rysunek i zwykłe kliknięcia.
import AppKit
import MOCore
import SwiftUI

struct WidgetWingView: View {
  enum Side { case left, right }

  let items: [WidgetBandItem]
  let side: Side
  var pinned = false
  var animate = true
  /// Tryb rundy 2 (demon z `mine`).
  var mine = false
  /// Kto zajmuje stronę śledzonych (klik w motyw: przypięty agent, workflow → jego agent). Nazwa = rola.
  var leftKind: WidgetLeftKind = .pinned
  /// to skrzydło jest stroną śledzonych (`WidgetSides`); po prawej rysuje się lustrzanie.
  var followHere = false
  /// R3 (mostek W2): niebieska obwódka auto na kropkach tabów; `daemonOffsetMs` = zegar demona − zegar aplikacji.
  var autoRings: [String: WidgetAutoRing] = [:]
  var daemonOffsetMs: Double = 0
  /// „+” widoczny (rozwinięte wcięcie albo otwarte pole); w spoczynku jego miejsce stoi puste i nie przyjmuje kliknięć.
  var plusVisible = false
  let actions: WidgetActions
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let wing = HStack(spacing: WidgetLayout.dotGap) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in itemView(item) }
      if pinned {
        PinGlyph().fill(WidgetUI.cu).frame(width: WidgetBandLayout.pinWidth, height: WidgetBandLayout.pinWidth)
          .padding(.leading, WidgetBandLayout.pinLead)
          .accessibilityLabel(WidgetFollowCopy.following)
      }
    }
    .fixedSize()
    .frame(maxHeight: .infinity)
    if mine && followHere && !items.isEmpty && leftKind == .pinned {
      wing.contentShape(Rectangle()).onTapGesture { actions.leftWing() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Open pinned agent")
        .accessibilityAddTraits(.isButton)
    } else if !mine {
      // Stary demon: klik w skrzydło poza kropką alarmu = klik pasa (jak przed R2).
      wing.contentShape(Rectangle()).onTapGesture { actions.bandTap() }
    } else {
      wing
    }
  }

  @ViewBuilder private func itemView(_ item: WidgetBandItem) -> some View {
    switch item {
    case .motif(.sleeping):
      // F2-APP: śpiąca Glauka w pasie = schowana sowa (klik = powrót, bursztynowa kropka = coś czeka).
      GlaukaBandHead(animate: animate, mirrored: followHere && side == .right, actions: actions)
    case let .motif(m):
      if mine && followHere && leftKind != .pinned {
        // R3: motyw biegnącego workflowu (albo śpiąca Glauka) — klik = agent workflowu (kontroler wg `leftKind`).
        WingMotifView(motif: m, animate: animate, mirrored: side == .right, actions: actions).contentShape(Rectangle())
          .onTapGesture { actions.leftWing() }
      } else {
        WingMotifView(motif: m, animate: animate, mirrored: followHere && side == .right, actions: actions)
      }
    case let .dot(hue):
      WidgetDotView(hue: hue)
    case let .mini(hue):
      WidgetDotView(hue: hue)
    case let .focusLines(lines):
      FocusLinesView(lines: lines, mirrored: side == .right, animate: animate, autoRings: autoRings,
                     daemonOffsetMs: daemonOffsetMs, actions: actions)
    case let .followRows(lines, mirrored):
      FollowRowsView(lines: lines, mirrored: mirrored, animate: animate, autoRings: autoRings,
                     daemonOffsetMs: daemonOffsetMs, actions: actions)
    case let .endMark(id, hue, label, _):
      // Pojedynczy klik od razu jak dotąd: terminal workflowu; drugi klik dwukliku zdejmuje znak (potwierdzenie
      // obejrzenia). Jeden gest bez czekania na czas dwukliku: liczba kliknięć z bieżącego zdarzenia systemu.
      EndMarkView(hue: hue, label: label)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onTapGesture { actions.endMarkClick(id, NSApp?.currentEvent?.clickCount ?? 1) }
        .accessibilityElement()
        .accessibilityLabel((hue == .red ? "Workflow failed" : "Workflow finished") + (label.map { " \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Dismiss") { actions.dismissWorkflow(.end(id)) }
    case let .loser(hue, target):
      WidgetDotView(hue: hue)
        .overlay(
          Color.clear.frame(width: WidgetLayout.miniDot + WidgetLayout.dotGap, height: 22)
            .contentShape(Rectangle())
            .onTapGesture { actions.leftTarget(target) }
        )
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
    case let .personAsk(_, metal, count, questionId):
      PersonAskMark(metal: metal, count: count)
        .contentShape(Rectangle())
        .onTapGesture { actions.personAsk(questionId) }
        .accessibilityElement()
        .accessibilityLabel(count > 1 ? "\(count) questions from people" : "A question from a person")
        .accessibilityAddTraits(.isButton)
    case let .macs(w):
      MacWingView(wing: w, animate: animate, tapMac: { actions.macSign($0) }, tapPerson: { actions.personAsk($0) },
                  tapMore: { actions.macMore($0) })
    case .plus:
      // „+” nowego agenta: cichy znak bez ramki, pole kliknięcia 22 × 22 pt; klik otwiera pole. Widać go tylko przy
      // rozwiniętym wcięciu albo otwartym polu: pojawia się samym przenikaniem w zarezerwowanym miejscu (nic się nie
      // przesuwa); niewidoczny nie przyjmuje kliknięć ani podpowiedzi, a klik trafia w pas pod nim.
      PlusBandMark(open: actions.plusOpen())
        .frame(width: WidgetPlusLayout.hit, height: WidgetPlusLayout.hit)
        .contentShape(Rectangle())
        .onTapGesture { actions.plus() }
        .help("New agent")
        .opacity(plusVisible ? 1 : 0)
        .animation(animate && !reduceMotion ? .easeOut(duration: 0.15) : nil, value: plusVisible)
        .allowsHitTesting(plusVisible)
        .accessibilityElement()
        .accessibilityLabel("New agent")
        .accessibilityAddTraits(.isButton)
        .accessibilityHidden(!plusVisible)
    case let .followMore(n):
      Text(verbatim: "+\(n)").font(FocusLinesView.labelFont(WidgetFollowLayout.label))
        .foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
        .accessibilityLabel("\(n) more pinned")
    case .gap:
      Circle().strokeBorder(WidgetUI.tx, lineWidth: 1)
        .frame(width: WidgetLayout.dot, height: WidgetLayout.dot)
        .frame(width: WidgetLayout.dot, height: WidgetLayout.dot)
        .opacity(0.3)
        .accessibilityLabel(WidgetFollowCopy.following)
    case let .tab(id, name, hue, dimmed):
      Group {
        if item.breathes {
          BreathingDot(hue: hue, dimmed: dimmed, animate: animate)
        } else {
          WidgetDotView(hue: hue, dimmed: dimmed)
        }
      }
      .overlay(AutoRingView(ring: autoRings[id], daemonOffsetMs: daemonOffsetMs, animate: animate))
      .overlay(
        Color.clear
          .frame(width: WidgetLayout.dot + WidgetLayout.dotGap, height: 30)
          .contentShape(Rectangle())
          .onTapGesture { mine ? actions.focusTab(id) : actions.bandTap() }
      )
      .accessibilityElement()
      .accessibilityLabel(name.isEmpty ? "Tab" : name)
      .accessibilityAddTraits(mine ? .isButton : [])
    case let .alarm(key, hue, sending):
      WidgetDotView(hue: hue, dimmed: sending)
        .overlay(
          Color.clear
            .frame(width: WidgetLayout.alarmHit, height: WidgetLayout.alarmHit)
            .contentShape(Rectangle())
            .onTapGesture { actions.ackAlarm(key) }
        )
        .accessibilityElement()
        .accessibilityLabel("Dismiss alert")
        .accessibilityAddTraits(.isButton)
    }
  }
}

// MARK: - FOLLOW: wiersze strony śledzonych

/// 1–3 wiersze śledzonych, jeden pod drugim (najstarszy na górze), przy wcięciu (§2.3): kropka 7 pt, a gdy pozycja
/// pracuje — linia i liczba mono 12 pt; terminal z kilkoma workflowami — odcinki. Po prawej stronie wcięcia lustrzanie (kropka przy wcięciu, czyli po lewej);
/// linia wypełnia się zawsze od lewej. Klik: agent → `/api/focus`, grupa → `/api/focus-group`.
struct FollowRowsView: View {
  let lines: [WidgetFollowLine]
  var mirrored = false
  var animate = true
  var autoRings: [String: WidgetAutoRing] = [:]
  var daemonOffsetMs: Double = 0
  let actions: WidgetActions

  var body: some View {
    let n = lines.count
    VStack(alignment: mirrored ? .leading : .trailing, spacing: WidgetFollowLayout.rowGap) {
      ForEach(lines, id: \.id) { l in
        HStack(spacing: WidgetFollowLayout.gap) {
          if mirrored {
            dot(l, n)
            bar(l, n)
            segments(l)
            label(l)
          } else {
            label(l)
            segments(l)
            bar(l, n)
            dot(l, n)
          }
        }
        .frame(height: WidgetFollowLayout.rowHeight(rows: n))
        .contentShape(Rectangle())
        .onTapGesture { actions.leftTarget(l.kind == .agent ? .agent(l.id) : .group(l.id)) }
        .accessibilityElement()
        .accessibilityLabel("\(WidgetFollowCopy.following): \(l.name.isEmpty ? "Agent" : l.name)"
          + (l.segments.map { ", \($0.count + (l.more ?? 0)) workflows" } ?? (l.label.map { ", \($0)" } ?? "")))
        .accessibilityAddTraits(.isButton)
        .modifier(DismissAction(sign: l.sign, actions: actions))
      }
    }
    .fixedSize()
  }

  /// Liczba fazy przy linii albo „+N” za odcinkami (przyciszone).
  @ViewBuilder private func label(_ l: WidgetFollowLine) -> some View {
    if l.segments != nil, let m = l.more {
      Text(verbatim: "+\(m)").font(FocusLinesView.labelFont(WidgetFollowLayout.label))
        .foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
    } else if l.line, let s = l.label {
      Text(verbatim: s).font(FocusLinesView.labelFont(WidgetFollowLayout.label))
        .foregroundStyle(l.hue == .dim ? WidgetUI.dim : WidgetUI.tx).lineLimit(1).fixedSize()
    }
  }

  /// jeden odcinek na workflow, od kamery na zewnątrz w kolejności startu.
  @ViewBuilder private func segments(_ l: WidgetFollowLine) -> some View {
    if let segs = l.segments {
      let c = segs.count
      HStack(spacing: WidgetSegmentLayout.gap(count: c)) {
        ForEach(mirrored ? segs : segs.reversed(), id: \.id) { s in
          SegmentBar(segment: s, animate: animate)
            .frame(width: WidgetSegmentLayout.width(count: c), height: WidgetSegmentLayout.height)
        }
      }
    }
  }

  @ViewBuilder private func bar(_ l: WidgetFollowLine, _ n: Int) -> some View {
    if l.line, let ph = l.phases {
      // Jeden workflow z fazami: odcinek na fazę (zawsze od lewej, jak linia), liczba obok bez zmian.
      let c = ph.count
      HStack(spacing: WidgetSegmentLayout.gap(count: c)) {
        ForEach(ph, id: \.id) { s in
          SegmentBar(segment: s, animate: animate)
            .frame(width: WidgetSegmentLayout.width(count: c), height: WidgetSegmentLayout.height)
        }
      }
    } else if l.line {
      Group {
        if let f = l.fraction {
          FocusLineBar(fraction: f, hue: l.hue == .dim ? .dim : .cu, animate: animate)
        } else {
          SparkLine(animate: animate)
        }
      }
      .frame(width: WidgetFollowLayout.lineWidth(rows: n), height: WingLayout.lineThickness)
    }
  }

  private func dot(_ l: WidgetFollowLine, _ n: Int) -> some View {
    Group {
      if l.breathes {
        BreathingDot(hue: l.hue, dimmed: l.dimmed, animate: animate)
      } else {
        WidgetDotView(hue: l.hue, dimmed: l.dimmed)
      }
    }
    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: n <= 1 ? 2 : 1)
      .frame(width: WidgetFollowLayout.dot + (n <= 1 ? 2 : 1), height: WidgetFollowLayout.dot + (n <= 1 ? 2 : 1)))
    .overlay(AutoRingView(ring: autoRings[l.id], daemonOffsetMs: daemonOffsetMs, animate: animate))
  }
}

/// Czynność „Dismiss” dla czytnika ekranu na wierszu ze znakiem workflowu.
private struct DismissAction: ViewModifier {
  let sign: WidgetWorkflowSign?
  let actions: WidgetActions

  func body(content: Content) -> some View {
    if let sign {
      content.accessibilityAction(named: "Dismiss") { actions.dismissWorkflow(sign) }
    } else {
      content
    }
  }
}

/// Odcinek workflowu: tor #2e2e2e, wypełnienie od lewej. Kilka workflowów: miedź (biegnie), cały zielony (skończony,
/// nieobejrzany), cały czerwony (błąd, nieobejrzany), cały przygaszony (obejrzany). Fazy jednego workflowu: domknięta
/// zielona, bieżąca miedź (jedyny kolor „tu teraz”), przyszła sam tor. Ruch: płynna zmiana szerokości wypełnienia (ta sama
/// krzywa co linia postępu), a odcinek bieżącej fazy oddycha (krycie, okres oddechu kropki); przy ograniczonym ruchu
/// i w zrzutach bez animacji stoi w pełnym kryciu.
struct SegmentBar: View {
  let segment: WidgetWorkflowSegment
  var animate = true

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var fill: Color {
    switch segment.state {
    case .running, .phaseNow: return WidgetHue.cu.color
    case .done: return WidgetHue.green.color
    case .failed: return WidgetHue.red.color
    case .seen: return WidgetUI.dim.opacity(0.45)
    case .phaseDone: return WidgetHue.green.color
    case .phaseNext: return .clear
    }
  }

  /// Wypełnienie widoczne: bieżąca faza ma zawsze co najmniej kapsułę (oddech widać od pierwszej chwili fazy).
  private var visibleFraction: Double {
    segment.state == .phaseNow ? max(segment.fraction, 0.001) : segment.fraction
  }

  var body: some View {
    if segment.state == .phaseNow, animate, !reduceMotion {
      TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
        bar(breath: SegmentBar.breath(ctx.date.timeIntervalSinceReferenceDate))
      }
    } else {
      bar(breath: 1)
    }
  }

  /// Krycie wypełnienia bieżącej fazy w chwili `t` (s): 0,45…1, okres `WingLayout.breathSeconds`.
  static func breath(_ t: Double) -> Double {
    let p = WingLayout.breathSeconds
    return 0.45 + 0.55 * (1 + cos(2 * .pi * t.truncatingRemainder(dividingBy: p) / p)) / 2
  }

  private func bar(breath: Double) -> some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(WidgetTokens.segmentTrack.color)
        if visibleFraction > 0 {
          Capsule().fill(fill).frame(width: max(WidgetSegmentLayout.height, g.size.width * visibleFraction))
            .opacity(segment.state == .phaseNow ? breath : 1)
        }
      }
    }
    .animation(animate && !reduceMotion ? .easeInOut(duration: WingLayout.fillSeconds) : nil, value: segment.fraction)
  }
}

/// Linia bez miary (pracuje, nie wiadomo ile): pusta linia z iskrą, która co chwilę przebiega od lewej.
struct SparkLine: View {
  var animate = true
  @State private var phase: CGFloat = 0

  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(WidgetUI.line)
        Circle().fill(WidgetUI.spark)
          .frame(width: WingLayout.lineThickness + 1, height: WingLayout.lineThickness + 1)
          .shadow(color: WidgetUI.spark.opacity(0.9), radius: 3)
          .offset(x: (g.size.width - WingLayout.lineThickness) * phase)
      }
    }
    .onAppear {
      guard animate else { return }
      withAnimation(.easeInOut(duration: WingLayout.sparkSeconds).repeatForever(autoreverses: true)) { phase = 1 }
    }
  }
}

// MARK: - R3: linie skupienia, znak końca, obwódka auto

/// 1–3 linie tabów w skupieniu, jedna pod drugą, wyrównane do wcięcia (prawa krawędź): liczba faz, linia, kropka taba
/// z delikatną obwódką („przeniesiona”). Bez workflowu sama kropka.
struct FocusLinesView: View {
  let lines: [WidgetFocusLine]
  /// po prawej stronie wcięcia lustro — kropka przy kamerze, potem linia, liczba na zewnątrz.
  var mirrored = false
  var animate = true
  var autoRings: [String: WidgetAutoRing] = [:]
  var daemonOffsetMs: Double = 0
  let actions: WidgetActions

  var body: some View {
    let n = lines.count
    VStack(alignment: mirrored ? .leading : .trailing, spacing: WidgetFocusLayout.rowGap) {
      ForEach(lines, id: \.tabId) { l in
        HStack(spacing: WidgetFocusLayout.gap) {
          if mirrored {
            dot(l, n)
            bar(l, n)
            label(l, n)
          } else {
            label(l, n)
            bar(l, n)
            dot(l, n)
          }
        }
        .frame(height: n <= 1 ? 14 : 9)
        .contentShape(Rectangle())
        .onTapGesture { actions.focusTab(l.tabId) }
        .accessibilityElement()
        .accessibilityLabel("\(WidgetFollowCopy.following): \(l.name.isEmpty ? "Tab" : l.name)\(l.label.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(.isButton)
      }
    }
    .fixedSize()
  }

  @ViewBuilder private func label(_ l: WidgetFocusLine, _ n: Int) -> some View {
    if l.hasLine, let label = l.label {
      Text(verbatim: label).font(FocusLinesView.labelFont(WidgetFocusLayout.labelSize(rows: n)))
        .foregroundStyle(l.hue == .dim ? WidgetUI.dim : WidgetUI.tx).lineLimit(1).fixedSize()
    }
  }

  @ViewBuilder private func bar(_ l: WidgetFocusLine, _ n: Int) -> some View {
    if l.hasLine {
      FocusLineBar(fraction: l.fraction ?? 0, hue: l.hue == .dim ? .dim : .cu, animate: animate)
        .frame(width: WidgetFocusLayout.lineWidth(rows: n), height: WingLayout.lineThickness)
    }
  }

  private func dot(_ l: WidgetFocusLine, _ n: Int) -> some View {
    Group {
      if l.breathes {
        BreathingDot(hue: l.hue, dimmed: l.dimmed, animate: animate)
      } else {
        WidgetDotView(hue: l.hue, dimmed: l.dimmed)
      }
    }
    // Obwódka „przeniesiona” (makieta `.fdot`): 2 pt przy jednym tabie, 1 pt przy 2–3 (wiersze po 9 pt).
    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: n <= 1 ? 2 : 1)
      .frame(width: WidgetFocusLayout.dot + (n <= 1 ? 2 : 1), height: WidgetFocusLayout.dot + (n <= 1 ? 2 : 1)))
    .overlay(AutoRingView(ring: autoRings[l.tabId], daemonOffsetMs: daemonOffsetMs, animate: animate))
  }

  /// Liczba mono w pasie (jak `WidgetUI.bandMono`, wyjątek od 13 pt): 11 pt przy jednym tabie, 9 pt przy 2–3.
  static func labelFont(_ size: CGFloat) -> Font {
    let f: Font = WidgetUI.hasJetBrains ? .custom("JetBrains Mono", size: size).weight(.semibold)
      : .system(size: size, weight: .semibold, design: .monospaced)
    return f.monospacedDigit()
  }
}

/// Cienka linia postępu taba w skupieniu (dobieg wypełnienia jak linia motywu).
struct FocusLineBar: View {
  let fraction: Double
  var hue: WidgetHue = .cu
  var animate = true

  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(WidgetUI.line)
        Capsule().fill(hue.color).frame(width: max(WingLayout.lineThickness, g.size.width * min(1, max(0, fraction))))
      }
    }
    .animation(animate ? .easeInOut(duration: WingLayout.fillSeconds) : nil, value: fraction)
  }
}

/// Znak końca workflowu w pasie (WIDGET-R4): glif — zielony ptaszek (ukończony) albo czerwony krzyżyk (porażka) —
/// i „x/x” mono 12 pt w kolorze wyniku, ta sama skala co licznik biegnącego workflowu w wierszu śledzonych.
struct EndMarkView: View {
  let hue: WidgetHue
  let label: String?

  var body: some View {
    HStack(spacing: WidgetWorkflowEnds.glyphGap) {
      EndGlyph(cross: hue == .red)
        .stroke(hue.color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        .frame(width: WidgetWorkflowEnds.glyph, height: WidgetWorkflowEnds.glyph)
      if let label {
        Text(verbatim: label).font(FocusLinesView.labelFont(WidgetWorkflowEnds.labelSize)).foregroundStyle(hue.color)
          .lineLimit(1).fixedSize()
      }
    }
    .fixedSize()
  }
}

/// Ptaszek albo krzyżyk (glif rysowany ścieżką, nie emoji), w kwadracie ramki.
struct EndGlyph: Shape {
  var cross = false

  func path(in r: CGRect) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
    var path = Path()
    if cross {
      path.move(to: p(0.15, 0.15))
      path.addLine(to: p(0.85, 0.85))
      path.move(to: p(0.85, 0.15))
      path.addLine(to: p(0.15, 0.85))
    } else {
      path.move(to: p(0.06, 0.55))
      path.addLine(to: p(0.38, 0.86))
      path.addLine(to: p(0.96, 0.18))
    }
    return path
  }
}

/// Niebieska obwódka 1,5 pt (`#5B89FF`) „tu działa auto” (W2 przez mostek); przy odliczaniu kurczy się liniowo do
/// `fireAt` (zegar demona).
struct AutoRingView: View {
  let ring: WidgetAutoRing?
  var daemonOffsetMs: Double = 0
  var animate = true

  static let blue = Color(red: 0x5B / 255.0, green: 0x89 / 255.0, blue: 0xFF / 255.0)
  static let size: CGFloat = WidgetLayout.dot + 5

  var body: some View {
    if let ring {
      if let fire = ring.fireAt, animate {
        TimelineView(.animation(minimumInterval: 1.0 / 15)) { ctx in
          arc(remaining(fire: fire, start: ring.startedAt, at: ctx.date))
        }
      } else {
        arc(ring.fireAt.map { remaining(fire: $0, start: ring.startedAt, at: Date()) } ?? 1)
      }
    }
  }

  private func remaining(fire: Double, start: Double?, at d: Date) -> Double {
    let now = d.timeIntervalSince1970 * 1000 + daemonOffsetMs
    let total = max(1, fire - (start ?? (fire - 15_000)))
    return min(1, max(0, (fire - now) / total))
  }

  private func arc(_ f: Double) -> some View {
    Circle().trim(from: 0, to: f).stroke(AutoRingView.blue, lineWidth: 1.5)
      .rotationEffect(.degrees(-90))
      .frame(width: AutoRingView.size, height: AutoRingView.size)
      .allowsHitTesting(false)
  }
}

/// Głowa schowanej Glauki w pasie (autopilot etap 1, F2-APP, projekt §3, makieta 01 „Schowana”): pełna twarz Glauki
/// z jej arkusza (klatka spoczynku) w komórce znaku Maca 27 × 22 pt, przy niej bursztynowa kropka, gdy coś czeka
/// (`glaukaPending`); podświetlenie, gdy sowa jest przeciągana nad wcięciem (`glaukaDropTarget`); klik w schowaną =
/// powrót na ostatnie miejsce (`showGlauka`). Bez arkusza komórka zostaje pusta: nigdy uproszczonego znaku sowy.
struct GlaukaBandHead: View {
  var animate = true
  var mirrored = false
  let actions: WidgetActions
  /// Most obserwowany także po to, by twarz przerysowała się po wczytaniu arkusza (`owlRevision`).
  @ObservedObject private var bridge = WidgetR3Bridge.shared

  var body: some View {
    let cell = SurfaceTokens.macCell
    let head = Group {
      if bridge.owlRevision >= 0, let img = GlaukaAdvisorLook.owl.flatMap(GlaukaBandFace.crop) {
        Image(decorative: img, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
      } else {
        Color.clear
      }
    }
    .frame(width: cell.width, height: cell.height)
    .overlay(RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
      .strokeBorder(WidgetUI.tx.opacity(bridge.glaukaDropTarget ? 0.9 : 0), lineWidth: 1.5)
      .padding(-2))
    .overlay(alignment: .topTrailing) {
      if bridge.glaukaHidden && bridge.glaukaPending {
        Circle().fill(WidgetUI.amber).frame(width: 5, height: 5).offset(x: 2, y: -1)
          .accessibilityLabel("Glauka has something for you")
      }
    }
    if bridge.glaukaHidden, let show = bridge.showGlauka {
      head.contentShape(Rectangle()).onTapGesture { show() }
        .help("Show Glauka")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Show Glauka")
        .accessibilityAddTraits(.isButton)
    } else {
      head
    }
  }
}

/// Twarz Glauki z klatki spoczynku jej arkusza: głowa z uszami, wycięta w proporcji komórki znaku Maca (27 × 22).
enum GlaukaBandFace {
  /// Część klatki z głową (`SurfaceTokens.bandFaceWidthShare`, `bandFaceTopShare`).
  static let widthShare = SurfaceTokens.bandFaceWidthShare
  static let topShare = SurfaceTokens.bandFaceTopShare
  private static var cache: (src: CGImage, out: CGImage?)?

  static func crop(_ img: CGImage) -> CGImage? {
    if let c = cache, c.src === img { return c.out }
    let cell = SurfaceTokens.macCell
    let w = CGFloat(img.width) * widthShare, h = w * cell.height / cell.width
    let r = CGRect(x: (CGFloat(img.width) - w) / 2, y: CGFloat(img.height) * topShare, width: w, height: h).integral
    let out = img.cropping(to: r)
    cache = (img, out)
    return out
  }
}
