// Dodatki scen przewodnika (WP-ONBOARDING2 §5.4) rysowane NAD prawdziwym widgetem w `GuideStage`: karty źródeł
// z impulsem (`sources`), paski czasu tury i glif głośnika (`notify`), uchwyty przeciągania i menu prawego kliku
// kropek (`focus`), rysunek menu paska z sygnetem (`finish`). Stan każdego dodatku przychodzi w `GuideFrame`
// (MOCore); tu tylko rysunek. Tu też medalion Glauki (dawniej `WidgetHomeStep`).
import AppKit
import MOCore
import SwiftUI

/// Grafiki przewodnika: ikona paska menu z bundla (`StatusIcon.pdf`, szablon), zrzuty mogą podmienić.
enum GuideArt {
  static var statusIcon: NSImage? = {
    guard let url = Bundle.main.url(forResource: "StatusIcon", withExtension: "pdf"), let img = NSImage(contentsOf: url)
    else { return nil }
    img.isTemplate = true
    return img
  }()
}

// MARK: - sources

/// Dwie karty 150×44 w dolnych rogach sceny, cienkie linie do pasa i impuls (kółko 5 pt, 0,9 s). Oba impulsy
/// kończą się na kropce po stronie kropek (strona śledzonych to skupienie, nie hooki;
/// domyślnie kropki po lewej stronie wcięcia).
/// Niepodłączona gałąź (`GuideFrame.dimmed`) — karta wygaszona, linia przerywana, kropka karty szara.
struct GuideSourcesOverlay: View {
  @ObservedObject var model: GuideStageModel

  /// 176×44 (spec: 150×44 — za wąsko na „claude · Terminal” bez ucięcia, zmierzone na zrzucie).
  private static let card = CGSize(width: 176, height: 44)

  var body: some View {
    let f = model.frame
    let size = GuideStageModel.size
    let n = model.geometry.notch
    let band = model.geometry.bandHeight
    let left = CGRect(x: 24, y: size.height - 24 - Self.card.height, width: Self.card.width, height: Self.card.height)
    let right = CGRect(x: size.width - 24 - Self.card.width, y: left.minY, width: Self.card.width, height: Self.card.height)
    let target = model.firstDot
      ?? CGPoint(x: model.sides.followOnLeft ? n.maxX + 18 : n.minX - 18, y: band / 2)
    let (aTarget, bTarget) = (target, target)
    let aStart = CGPoint(x: left.midX, y: left.minY)
    let bStart = CGPoint(x: right.midX, y: right.minY)
    ZStack(alignment: .topLeading) {
      line(aStart, aTarget, dimmed: f.dimmed.contains(.claude))
      line(bStart, bTarget, dimmed: f.dimmed.contains(.tab))
      sourceCard(GuideCopy.sourcesCard(codexOnly: model.setup.codexOnly), icon: .terminal, lit: f.lit.contains(.claude), dimmed: f.dimmed.contains(.claude))
        .offset(x: left.minX, y: left.minY)
      sourceCard(GuideCopy.sourcesCardTab, icon: .sessions, lit: f.lit.contains(.tab), dimmed: f.dimmed.contains(.tab))
        .offset(x: right.minX, y: right.minY)
      if let p = f.pulse {
        let (a, b) = p.from == .claude ? (aStart, aTarget) : (bStart, bTarget)
        let t = CGFloat(p.t)
        Circle().fill(OnbColor.cu).frame(width: 5, height: 5)
          .shadow(color: OnbColor.cu.opacity(0.8), radius: 3)
          .position(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  private func line(_ a: CGPoint, _ b: CGPoint, dimmed: Bool) -> some View {
    Path { p in p.move(to: a); p.addLine(to: b) }
      .stroke(OnbColor.faint.opacity(dimmed ? 0.45 : 1), style: StrokeStyle(lineWidth: 1, dash: dimmed ? [3, 4] : []))
  }

  private func sourceCard(_ text: String, icon: OnbIcon, lit: Bool, dimmed: Bool) -> some View {
    HStack(spacing: 8) {
      OnbGlyph(icon: icon, size: 16, color: OnbColor.tx2)
      Text(text).font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx).lineLimit(1).fixedSize()
      Spacer(minLength: 0)
      Circle().fill(lit && !dimmed ? OnbColor.green : OnbColor.faint).frame(width: 6, height: 6)
    }
    .padding(.horizontal, 10)
    .frame(width: Self.card.width, height: Self.card.height)
    .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.stage))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(OnbColor.line, lineWidth: 1))
    .opacity(dimmed ? 0.5 : 1)
    .animation(.easeOut(duration: 0.2), value: lit)
    .accessibilityLabel(dimmed ? "\(text), not connected" : text)
  }
}

// MARK: - notify

/// Paski czasu tury pod widgetem i glif głośnika przy alarmie (przekreślony przy wyłączonym dźwięku).
struct GuideNotifyOverlay: View {
  @ObservedObject var model: GuideStageModel

  var body: some View {
    let f = model.frame
    let size = GuideStageModel.size
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(f.bars.enumerated()), id: \.offset) { _, b in bar(b) }
      }
      .padding(12)
      .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.bg.opacity(f.bars.isEmpty ? 0 : 0.86)))
      .offset(x: 24, y: size.height - 24 - CGFloat(max(1, f.bars.count)) * 26 - 16)
      if let on = f.speaker {
        Image(systemName: on ? "speaker.wave.2.fill" : "speaker.slash.fill")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(OnbColor.tx)
          .frame(width: 30, height: 30)
          .background(Circle().fill(Color.black))
          .position(x: model.shell.maxX + 28, y: model.geometry.bandHeight + 24)
          .transition(.opacity)
          .accessibilityLabel(on ? "Sound on" : "Sound off")
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .allowsHitTesting(false)
    .animation(.easeOut(duration: 0.2), value: f.speaker)
  }

  private func bar(_ b: GuideTimerBar) -> some View {
    HStack(spacing: 10) {
      Text(b.label).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).frame(width: 122, alignment: .leading)
      ZStack(alignment: .leading) {
        Capsule().fill(OnbColor.faint)
        Capsule().fill(b.outcome == GuideCopy.barWakes ? OnbColor.amber : OnbColor.tx2)
          .frame(width: 140 * CGFloat(b.fraction))
      }
      .frame(width: 140, height: 4)
      Text(b.outcome ?? " ").font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).frame(width: 118, alignment: .leading)
    }
    .frame(height: 18)
  }
}

// MARK: - focus

/// Uchwyty kropek tabów (strona kropek) i linii skupienia (strona śledzonych): przeciąganie prawdziwym `WidgetTabDrag`
/// i menu prawego kliku `Focus on this tab` / `Remove from focus`.
struct GuideFocusHandles: View {
  @ObservedObject var model: GuideStageModel

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(model.tabFrames(), id: \.id) { t in
        handle(tabId: t.id, rect: t.rect, source: .right)
      }
      if let z = model.focusZone() {
        let h = z.rect.height / CGFloat(max(1, z.tabs.count))
        ForEach(Array(z.tabs.enumerated()), id: \.element) { i, id in
          handle(tabId: id, rect: CGRect(x: z.rect.minX, y: CGFloat(i) * h, width: z.rect.width, height: h), source: .left)
        }
      }
    }
    .frame(width: GuideStageModel.size.width, height: GuideStageModel.size.height, alignment: .topLeading)
  }

  private func handle(tabId: String, rect: CGRect, source: WidgetDragSource) -> some View {
    Color.clear
      .contentShape(Rectangle())
      .frame(width: rect.width, height: rect.height)
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(GuideStage.space))
        .onChanged { v in model.dragChanged(tabId: tabId, source: source, start: v.startLocation, at: v.location) }
        .onEnded { v in model.dragEnded(at: v.location) })
      .contextMenu {
        if model.focused(tabId) {
          Button(GuideCopy.focusOff) { model.focusMenu(tabId: tabId, on: false) }
        } else {
          Button(GuideCopy.focusOn) { model.focusMenu(tabId: tabId, on: true) }
        }
      }
      .offset(x: rect.minX, y: rect.minY)
      .accessibilityLabel("Tab dot")
  }
}

// MARK: - focus: lupa

/// Lupa nad pasem (kropki 6 pt w pasie 32 pt były w scenie prawie niewidoczne). Ten sam
/// prawdziwy `WidgetView` co w pasie (bez akcji i bez pomiaru listy), powiększony do ×2 i przycięty do pasa wokół
/// skorupy; pod nim podpisy skrzydeł: pod stroną śledzonych `Main · following` (albo gdzie upuścić), pod stroną
/// kropek `Your tabs`.
struct GuideFocusLens: View {
  @ObservedObject var model: GuideStageModel
  var now = Date()

  static let margin: CGFloat = 24
  static let label: CGFloat = 22

  var body: some View {
    let size = GuideStageModel.size
    let g = model.geometry
    let band = g.bandHeight
    let (lw, rw) = (g.wingWidth(model.state.leftWing), g.wingWidth(model.state.rightWing))
    let rest = g.restingShell(left: lw, right: rw)
    let anchors = g.wingAnchors(left: lw, right: rw)
    let region = CGRect(x: rest.minX - 18, y: 0, width: rest.width + 36, height: band)
    let k = min(2, (size.width - 2 * Self.margin) / max(1, region.width))
    let lens = CGSize(width: region.width * k, height: band * k)
    let origin = CGPoint(x: (size.width - lens.width) / 2, y: size.height - Self.margin - Self.label - lens.height)
    let names = model.frame.focus?.tabs.map(\.name) ?? []
    func labelX(_ x: CGFloat) -> CGFloat { origin.x + (x - region.minX) * k }
    let onLeft = model.sides.followOnLeft
    let (fz, dz) = onLeft ? (anchors.left, anchors.right) : (anchors.right, anchors.left)
    let followX = fz.width > 4 ? fz.midX : (onLeft ? g.notch.minX - 30 : g.notch.maxX + 30)
    let dotsX = dz.midX
    return ZStack(alignment: .topLeading) {
      magnified(k: k, region: region)
        .frame(width: lens.width, height: lens.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.28), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .offset(x: origin.x, y: origin.y)
      caption(GuideCopy.focusLabel(names), strong: !names.isEmpty)
        .position(x: labelX(followX), y: origin.y + lens.height + Self.label / 2 + 4)
      caption(GuideCopy.focusTabsLabel, strong: false)
        .position(x: labelX(dotsX), y: origin.y + lens.height + Self.label / 2 + 4)
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func caption(_ t: String, strong: Bool) -> some View {
    Text(t)
      .font(OnbFont.ui(13, strong ? .semibold : .medium))
      .foregroundStyle(OnbColor.hex(0x1b1a17, strong ? 1 : 0.7))
      .fixedSize()
  }

  /// Scena (pulpit, wcięcie, widget) w skali `k`, przesunięta tak, że `region` wypada w lewym górnym rogu lupy.
  private func magnified(k: CGFloat, region: CGRect) -> some View {
    let size = GuideStageModel.size
    let n = model.geometry.notch
    return ZStack(alignment: .topLeading) {
      GuideDesktop(now: now)
      UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
        .fill(Color.black)
        .frame(width: n.width, height: n.height)
        .offset(x: n.minX, y: size.height - n.maxY)
      WidgetView(state: model.state, canvas: model.canvas, animate: !model.reduceMotion, actions: WidgetActions(),
                 ghost: model.ghost)
        .frame(width: model.panel.width, height: model.panel.height, alignment: .topLeading)
        .offset(x: model.panel.minX)
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .scaleEffect(k, anchor: .topLeading)
    .offset(x: -region.minX * k)
  }
}

// MARK: - finish

/// Prawa część paska menu z sygnetem i rozwinięte pod nim menu (§3.1 „spokój”, 13 pt); podświetlenie wędruje.
struct GuideFinishMenu: View {
  let frame: GuideFrame
  let soundsOn: Bool
  var plugin = true

  static let menuWidth: CGFloat = 236
  static let row: CGFloat = 24

  var body: some View {
    let items = GuideCopy.menuItems(soundsOn: soundsOn, plugin: plugin)
    let size = GuideStageModel.size
    let iconX = size.width - 150
    let menuX = iconX - 12
    ZStack(alignment: .topLeading) {
      // Sygnet w pasku (szablon w kolorze tekstu paska) z podświetleniem „otwarte menu”.
      RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.12))
        .frame(width: 28, height: 24)
        .offset(x: iconX - 6, y: 4)
      icon.offset(x: iconX, y: 7)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
          if let it = item { menuRow(it, highlighted: frame.menuHighlight == it.id) } else { separator }
        }
      }
      .padding(5)
      .frame(width: Self.menuWidth, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 9).fill(OnbColor.hex(0x262421, 0.97)))
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
      .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
      .offset(x: menuX - Self.menuWidth + 40, y: 34)
      if let id = frame.menuHighlight, let hi = items.firstIndex(where: { $0?.id == id }), let note = frame.menuNote {
        Text(note)
          .font(OnbFont.ui(13, .medium))
          .foregroundStyle(OnbColor.hex(0x1b1a17))
          .padding(.horizontal, 10)
          .frame(height: 26)
          .background(Capsule().fill(OnbColor.hex(0xf6f4ef, 0.9)))
          .fixedSize()
          .frame(width: 230, alignment: .trailing)
          .offset(x: menuX - Self.menuWidth + 40 - 230 - 12, y: 34 + 5 + rowY(hi, items) - 1)
          .transition(.opacity)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .animation(.easeInOut(duration: 0.25), value: frame.menuHighlight)
    .allowsHitTesting(false)
  }

  private func rowY(_ index: Int, _ items: [GuideMenuItem?]) -> CGFloat {
    items.prefix(index).reduce(0) { $0 + ($1 == nil ? 11 : Self.row) }
  }

  @ViewBuilder private var icon: some View {
    if let img = GuideArt.statusIcon {
      Image(nsImage: img).renderingMode(.template).resizable().interpolation(.high)
        .aspectRatio(img.size.width / max(1, img.size.height), contentMode: .fit)
        .frame(height: 18)
        .foregroundStyle(OnbColor.hex(0x1b1a17))
    } else {
      Image(systemName: "square.grid.2x2").font(.system(size: 14)).foregroundStyle(OnbColor.hex(0x1b1a17))
    }
  }

  private var separator: some View {
    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 8)
  }

  /// Wiersz menu: symbol przy każdej pozycji akcji (jak w prawdziwym menu po rundzie poprawek toru MENU), nagłówek
  /// bez symbolu i bez wcięcia.
  private func menuRow(_ it: GuideMenuItem, highlighted: Bool) -> some View {
    HStack(spacing: 6) {
      if let sym = it.symbol {
        Image(systemName: sym).font(.system(size: 12, weight: .regular)).foregroundStyle(OnbColor.tx2)
          .frame(width: 16, alignment: .center)
      }
      Text(it.title).font(OnbFont.ui(13)).foregroundStyle(it.disabled ? OnbColor.dim : OnbColor.tx)
      Spacer(minLength: 8)
      if let k = it.shortcut { Text(k).font(OnbFont.ui(13)).foregroundStyle(OnbColor.dim) }
      if it.submenu { Text("›").font(OnbFont.ui(13)).foregroundStyle(OnbColor.dim) }
    }
    .padding(.horizontal, 9)
    .frame(height: Self.row)
    .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? Color.white.opacity(0.16) : Color.clear))
  }
}

// MARK: - medalion Glauki

/// Medalion Glauki: obraz od integratora (`OnbArt.glaukaFace`), bez niego spokojne kółko.
struct OnbGlaukaMedallion: View {
  let size: CGFloat
  var body: some View {
    ZStack {
      Circle().fill(OnbColor.stage)
      if let img = OnbArt.glaukaFace {
        Image(nsImage: img).resizable().scaledToFill().scaleEffect(1.18).offset(y: size * 0.06)
      } else {
        Circle().fill(OnbColor.cu.opacity(0.35)).frame(width: size * 0.38, height: size * 0.38)
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
  }
}
