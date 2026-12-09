// Znak maszyny: obrys bryły Maca z etykietą (mini 23 × 13 pt, Studio 19 × 21 pt, laptop: ekran 21 × 14 pt
// i podstawa 27 × 1,75 pt) w komórce 27 × 22 pt. Ten sam znak w pasie (skala 1) i w wierszu listy po prawej
// (`macSignListScale`). Trzy barwy obrysu: zwykła, przy otwartej powierzchni tego Maca i bez kontaktu.
// Prawe skrzydło pasa (`MacWingView`): znaki Twoich Maków co 8 pt, przy każdym własny znak stanu (kropka 7 pt
// w czarnym pierścieniu albo bursztynowy krążek `?`), głowa osoby z pytaniem i `+N`. Co pokazać, liczy MOCore
// (`MacWing`, `MacBandMark.pick`); tu tylko rysunek i klik. Sowa People (`PeopleOwlMark`): rzeźbiona głowa sowy
// z zasobów (`PersonHead`, barwa copper), zielona kropka przy nieotwartej odpowiedzi, bursztynowy krążek z liczbą
// czekających pytań; klik idzie drogą kliku głowy osoby z identyfikatorem `MacWingOwl.tapId`.
import MOCore
import SwiftUI

/// Barwa obrysu znaku.
enum MachineSignTone: Equatable {
  case normal, open, away

  var line: Color {
    switch self {
    case .normal: return SurfaceTokens.macSignLine.color
    case .open: return SurfaceTokens.macSignOpen.color
    case .away: return SurfaceTokens.macSignAway.color
    }
  }

  var label: Color { self == .away ? SurfaceTokens.macSignAwayLabel.color : SurfaceUI.text }
}

/// Bryła Maca z etykietą w komórce `macCell` (przeskalowanej o `scale`).
struct MachineSign: View {
  let kind: MachineKind
  let label: String
  var tone: MachineSignTone = .normal
  var scale: CGFloat = 1

  var body: some View {
    let cell = SurfaceTokens.macCell
    Canvas { g, _ in
      g.scaleBy(x: scale, y: scale)
      let w = SurfaceTokens.macSignStroke
      let style = StrokeStyle(lineWidth: w)
      switch kind {
      case .mini, .studio:
        let s: SurfaceTokens.MacSign = kind == .mini ? .mini : .studio
        let r = CGRect(origin: s.origin, size: s.body).insetBy(dx: w / 2, dy: w / 2)
        g.stroke(Path(roundedRect: r, cornerRadius: s.radius - w / 2, style: .continuous), with: .color(tone.line),
                 style: style)
      case .laptop:
        let scr = SurfaceTokens.laptopScreen, base = SurfaceTokens.laptopBase
        let top = (cell.height - scr.height - base.height - 1) / 2
        let r = CGRect(x: (cell.width - scr.width) / 2, y: top, width: scr.width, height: scr.height)
        g.stroke(Path(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), cornerRadius: 2.5, style: .continuous),
                 with: .color(tone.line), style: style)
        g.fill(Path(roundedRect: CGRect(x: 0, y: r.maxY + 1, width: base.width, height: base.height),
                    cornerRadius: base.height / 2), with: .color(tone.line))
      }
    }
    .overlay(alignment: .center) {
      Text(verbatim: label).font(SurfaceUI.key(.semibold)).foregroundStyle(tone.label).lineLimit(1).fixedSize()
        .scaleEffect(scale)
        .offset(y: kind == .laptop ? -1.5 * scale : 0)
    }
    .frame(width: cell.width * scale, height: cell.height * scale)
    .accessibilityHidden(true)
  }
}

// MARK: - prawe skrzydło

/// Znaki Twoich Maków w pasie (podpowiedź z nazwą Maca), sowa People, głowa osoby z pytaniem i `+N`.
struct MacWingView: View {
  let wing: MacWing
  var animate = true
  var tapMac: (MacSignCell) -> Void = { _ in }
  var tapPerson: (String) -> Void = { _ in }
  var tapMore: (String?) -> Void = { _ in }

  var body: some View {
    HStack(spacing: SurfaceTokens.macCellGap) {
      ForEach(Array(wing.cells.enumerated()), id: \.offset) { _, c in
        switch c {
        case let .mac(m):
          MacSignCellView(cell: m, animate: animate)
            .contentShape(Rectangle())
            .onTapGesture { tapMac(m) }
            .help(m.name)
            .accessibilityElement()
            .accessibilityLabel(MacWingView.spoken(m))
            .accessibilityAddTraits(.isButton)
        case let .person(a):
          PersonAskMark(metal: a.metal, count: a.count)
            .contentShape(Rectangle())
            .onTapGesture { tapPerson(a.questionId) }
            .accessibilityElement()
            .accessibilityLabel(a.count > 1 ? "\(a.count) questions from people" : "A question from a person")
            .accessibilityAddTraits(.isButton)
        case let .owl(o):
          PeopleOwlMark(owl: o)
            .contentShape(Rectangle())
            .onTapGesture { tapPerson(MacWingOwl.tapId) }
            .help("People")
            .accessibilityElement()
            .accessibilityLabel(PeopleOwlMark.spoken(o))
            .accessibilityAddTraits(.isButton)
        }
      }
      if wing.more > 0 {
        Text(verbatim: "+\(wing.more)").font(SurfaceUI.body(.medium)).foregroundStyle(SurfaceUI.value)
          .lineLimit(1).fixedSize()
          .frame(width: MacWing.moreWidth(wing.more), height: SurfaceTokens.macCell.height, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture { tapMore(wing.firstHidden) }
          .accessibilityLabel("\(wing.more) more")
          .accessibilityAddTraits(.isButton)
      }
    }
    .fixedSize()
  }

  /// Opis dla czytnika: nazwa Maca i jego stan.
  static func spoken(_ c: MacSignCell) -> String {
    var s = c.name.isEmpty ? "Mac \(c.label)" : c.name
    switch c.mark?.rank {
    case .ask?: s += ", needs approval"
    case .refused?: s += ", refused"
    case .answer?: s += ", answer"
    case .working?: s += ", working"
    case nil: break
    }
    if !c.reachable { s += ", asleep" }
    return s
  }
}

/// Jedna komórka: znak maszyny i znak stanu w prawym dolnym rogu, wystający poza komórkę.
struct MacSignCellView: View {
  let cell: MacSignCell
  var animate = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    MachineSign(kind: cell.kind, label: cell.label, tone: cell.open ? .open : (cell.reachable ? .normal : .away))
      .overlay(alignment: .bottomTrailing) { mark }
  }

  @ViewBuilder private var mark: some View {
    if let m = cell.mark {
      if m.rank == .ask {
        ZStack {
          Circle().fill(Color.black)
            .frame(width: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing,
                   height: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing)
          Circle().fill(SurfaceUI.waiting).frame(width: WidgetPersonAskLayout.badge, height: WidgetPersonAskLayout.badge)
          Text(verbatim: "?").font(.system(size: WidgetPersonAskLayout.badgeGlyph, weight: .heavy, design: .rounded))
            .foregroundStyle(Color.black)
        }
        .offset(x: WidgetPersonAskLayout.badgeOut.width, y: WidgetPersonAskLayout.badgeOut.height)
      } else {
        let d = SurfaceTokens.bandDot, ring = SurfaceTokens.bandDotRing
        ZStack {
          Circle().fill(Color.black).frame(width: d + 2 * ring, height: d + 2 * ring)
          if m.rank == .working, animate, !reduceMotion {
            BreathingDot(hue: m.rank.hue, animate: true)
          } else {
            Circle().fill(m.rank.hue.color).frame(width: d, height: d)
          }
        }
        .offset(x: SurfaceTokens.bandDotOut.width + ring, y: SurfaceTokens.bandDotOut.height + ring)
      }
    }
  }
}

/// Sowa People w prawym skrzydle: ta sama rzeźba co głowy osób (nigdy rysunek uproszczony), w komórce 27 × 22 pt.
struct PeopleOwlMark: View {
  let owl: MacWingOwl
  /// Barwa rzeźby sowy People.
  static let metal = "copper"

  var body: some View {
    PersonHead(head: MPHead(metal: Self.metal, outline: false))
      .frame(width: WidgetPersonAskLayout.width, height: WidgetPersonAskLayout.height)
      .overlay(alignment: .topTrailing) {
        if owl.dot {
          let d = SurfaceTokens.bandDot, ring = SurfaceTokens.bandDotRing
          ZStack {
            Circle().fill(Color.black).frame(width: d + 2 * ring, height: d + 2 * ring)
            Circle().fill(MacMarkRank.answer.hue.color).frame(width: d, height: d)
          }
          .offset(x: SurfaceTokens.bandDotOut.width + ring, y: -ring)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if owl.count > 0 {
          ZStack {
            Circle().fill(Color.black)
              .frame(width: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing,
                     height: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing)
            Circle().fill(SurfaceUI.waiting).frame(width: WidgetPersonAskLayout.badge, height: WidgetPersonAskLayout.badge)
            Text(verbatim: owl.count > 9 ? "9+" : "\(owl.count)")
              .font(.system(size: owl.count > 9 ? 7 : WidgetPersonAskLayout.badgeGlyph, weight: .heavy, design: .rounded))
              .foregroundStyle(Color.black)
          }
          .offset(x: WidgetPersonAskLayout.badgeOut.width, y: WidgetPersonAskLayout.badgeOut.height)
        }
      }
  }

  static func spoken(_ o: MacWingOwl) -> String {
    var s = "People"
    if o.dot { s += ", an answer is waiting" }
    if o.count > 0 { s += o.count == 1 ? ", 1 question for you" : ", \(o.count) questions for you" }
    return s
  }
}
