// Lista agentów w skorupie (gęstość kart R2): do pięciu wierszy po 34 pt (kropka stanu, nazwa 14 pt półgruba, zdanie
// 13 pt w `value`, licznik krojem maszynowym po prawej), resztę zwija wiersz „› Others · N”. Bez wiersza tytułu. Pod
// kursorem przed licznikiem stoi pinezka (przypnij / odepnij, ta sama akcja co dawne Follow); przypięty agent ma
// pomarańczową pinezkę przy nazwie zawsze. Workflow z fazą jako tekstem i przebiegami po 17 pt pod wierszem. Widok
// wszystkich agentów: słowa filtrów projektów w wierszu tytułu, drugi wiersz tytułu `recent`, linia klawiszy tylko
// przy fokusie. Linia samoczynna (alarm, koniec workflowu, powrót, notka) to ten sam
// wiersz bez tytułu. Agent, który wykonuje prompt z innego Twojego Maca, ma pod sobą wiersz pochodzenia 22 pt
// (`From <Mac>` i zegar tury; klik otwiera kartę sterowania po prawej). Wysokości liczy MOCore (`WidgetLinesBody.height`); widok rysuje w stałych ramkach i zgłasza ramki
// wierszy (najechanie i prawy klik liczy kontroler z ruchu myszy panelu). Bez obrysów, pigułek i pasków; jedyne
// wypełnienie to podświetlony wiersz. Etykiety po angielsku.
import MOCore
import SwiftUI

/// Ramki linii w układzie `widget` (host panelu, y w dół) — najechanie i prawy klik liczy kontroler.
struct WidgetRowFramesKey: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { $1 })
  }
}

/// Ramki całych kart pytania albo zgody (id wiersza → ramka) w układzie `widget`: tylko prawy klik w tło karty. Osobny
/// klucz, żeby ramki wierszy (najechanie, wybór wiersza pod kursorem) nigdy nie dostawały ramki całej karty.
struct WidgetCardFramesKey: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { $1 })
  }
}

/// Ramki chipów projektów (prawy klik = Follow projektu) w układzie `widget`.
struct WidgetChipFramesKey: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]
  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { $1 })
  }
}

enum WidgetMotion {
  /// Ease-in-out sine (`cubic-bezier(0.37, 0, 0.63, 1)`).
  static func sine(_ d: Double) -> Animation { .timingCurve(0.37, 0, 0.63, 1, duration: d) }
  /// Krzywa z MOCore (`WidgetCurve`).
  static func curve(_ c: WidgetCurve) -> Animation { .timingCurve(c.x1, c.y1, c.x2, c.y2, duration: c.duration) }
}

private typealias L = WidgetLineLayout

/// Treść skorupy (wszystkie tryby).
struct WidgetLinesView: View {
  let body_: WidgetLinesBody
  var voiceTarget: String?
  var voiceLine: String?
  var animate = true
  let actions: WidgetActions
  /// Okna przewijanych list w układzie `widget`: ramki wierszy w nich przycina `WidgetRowClip`.
  @State private var drawerWindow: CGRect?
  @State private var moreWindow: CGRect?

  var body: some View {
    VStack(spacing: 0) {
      switch body_.mode {
      case .lines: lines
      case .more: more
      case .open: if let o = body_.open { OpenLineView(open: o, recording: voiceTarget == o.row.id, voiceLine: voiceLine,
                                                       hints: body_.hints, dictation: body_.dictation, animate: animate,
                                                       actions: actions) }
      case .auto: auto
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .frame(height: body_.height, alignment: .top)
    .onPreferenceChange(WidgetRowFramesKey.self) { actions.rowFrames($0) }
    .onPreferenceChange(WidgetCardFramesKey.self) { actions.cardFrames($0) }
    .onPreferenceChange(WidgetChipFramesKey.self) { actions.chipFrames($0) }
    .animation(animate ? WidgetMotion.curve(.listChange) : nil, value: body_.lines.map(\.id))
  }

  // MARK: tryby

  private var lines: some View {
    VStack(spacing: 0) {
      if let s = body_.superLine { SuperagentLineView(line: s, animate: animate) }
      ForEach(Array(body_.mpRuns.enumerated()), id: \.element.taskId) { i, r in
        MPRunLineView(run: r, more: i == body_.mpRuns.count - 1 ? body_.mpRunsMore : 0)
      }
      ForEach(body_.lines) { l in
        if l.id == body_.inlineCardId, let o = body_.open {
          OpenLineView(open: o, recording: voiceTarget == o.row.id, voiceLine: voiceLine, dictation: body_.dictation,
                       inList: true, animate: animate, actions: actions)
        } else {
          LineRowView(line: l, hovered: body_.hoverId == l.id, animate: animate, actions: actions)
        }
      }
      if let n = body_.looseNote { noteRow(n) }
      if body_.title == nil, let m = body_.more { OthersRow(more: m, actions: actions) }
      if !body_.drawer.isEmpty { drawer }
    }
    .padding(.top, L.listPadTop)
    .padding(.bottom, L.listPadBottom)
  }

  /// Szuflada „Others” pod listą: pozostali agenci tymi samymi wierszami; gdy nie mieszczą się pod sufitem, przewijają
  /// się w środku (wysokość z MOCore), a dół jest wygaszony.
  private var drawer: some View {
    ScrollView(.vertical) {
      VStack(spacing: 0) {
        ForEach(body_.drawer) { l in
          LineRowView(line: l, hovered: body_.hoverId == l.id, animate: animate, actions: actions,
                      scrolled: true, window: drawerWindow)
        }
        if body_.drawerScrolls { Color.clear.frame(height: MoreFade.height) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(body_.drawerScrolls ? .visible : .never)
    .scrollDisabled(!body_.drawerScrolls)
    .mask(MoreFade(on: body_.drawerScrolls))
    .frame(height: body_.drawerHeight)
    .modifier(ScrollWindowReader(window: $drawerWindow))
    .transition(.opacity)
  }

  private var auto: some View {
    VStack(spacing: 0) {
      if let s = body_.superLine, body_.auto == nil {
        SuperagentLineView(line: s, animate: animate)
      } else if let l = body_.auto {
        LineRowView(line: l, hovered: body_.hoverId == l.id, animate: animate, actions: actions)
      }
    }
    .padding(.top, L.listPadTop)
    .padding(.bottom, L.listPadBottom)
  }

  @ViewBuilder private var more: some View {
    if let mv = body_.moreView {
      VStack(spacing: 0) {
        ListFilterTitleRow(name: body_.title?.name ?? WidgetListTitle.allAgents, chips: mv.chips,
                           count: body_.title?.counter ?? "", clear: !body_.keys && mv.tidyable > 0, actions: actions)
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            ForEach(mv.rows) { l in
              LineRowView(line: l, hovered: body_.hoverId == l.id, animate: animate, actions: actions,
                          scrolled: true, window: moreWindow)
            }
            if !mv.recent.isEmpty {
              SurfaceTitleRow {
                Text(verbatim: mv.recentTitle).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
              } trailing: {
                Text(verbatim: "\(mv.recent.count)").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
                  .monospacedDigit()
              }
              .padding(.horizontal, L.rowEdge)
              .padding(.bottom, L.titleGap)
              ForEach(mv.recent) { l in
                LineRowView(line: l, hovered: body_.hoverId == l.id, animate: animate, actions: actions,
                            scrolled: true, window: moreWindow)
              }
            }
            if mv.scrolls { Color.clear.frame(height: MoreFade.height) }
          }
          // Wiersze zawsze od lewej krawędzi treści: nic, co szersze od skorupy, nie centruje listy.
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(mv.scrolls ? .visible : .never)
        .scrollDisabled(!mv.scrolls)
        // Lista ucięta sufitem: dół wygaszony (12 pt), żeby urwany wiersz nie wyglądał jak błąd renderu.
        .mask(MoreFade(on: mv.scrolls))
        .modifier(ScrollWindowReader(window: $moreWindow))
        if body_.keys {
          SurfaceKeyLine(line: WidgetLines.listKeys(tidyable: mv.tidyable)) { k in
            if k == WidgetLines.clearFinished { actions.tidy() } else if k == WidgetLines.backKey { actions.back() }
          }
          .padding(.top, SurfaceTokens.keyLineTop)
          .padding(.horizontal, L.rowEdge)
          .help(mv.tidyable > 0 ? "Hide finished and idle agents until they do something new" : "Back")
        }
      }
      .padding(.top, L.listPadTop)
      .padding(.bottom, L.listPadBottom)
    }
  }

  private func noteRow(_ text: String) -> some View {
    HStack(spacing: 0) {
      Text(verbatim: text).font(R2UI.text(13)).foregroundStyle(SurfaceUI.muted).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, L.rowEdge)
    .frame(height: L.row)
    .transition(.opacity)
  }
}

/// „› Others · N” pod listą (zamiast licznika w wierszu tytułu): klik rozwija pozostałych agentów w miejscu, pod
/// wierszem (szewron obraca się w dół), drugi klik ich zwija; bursztynowa kropka, gdy wśród nich ktoś czeka.
struct OthersRow: View {
  let more: WidgetMoreLine
  let actions: WidgetActions

  var body: some View {
    Button(action: actions.more) {
      HStack(spacing: 6) {
        Text(verbatim: "›").font(R2UI.text(13, .medium)).foregroundStyle(SurfaceUI.muted)
          .rotationEffect(.degrees(more.open ? 90 : 0))
        Text(verbatim: more.others).font(R2UI.text(13, .medium)).foregroundStyle(SurfaceUI.muted)
        if more.waiting { SurfaceDot(color: SurfaceUI.waiting) }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, L.rowEdge)
      .frame(height: L.othersRow)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(more.open ? "Hide other agents" : "Show other agents")
    .accessibilityLabel("\(more.others), \(more.open ? "hide" : "show")\(more.waiting ? ", someone is waiting" : "")")
  }
}

// MARK: - wiersz tytułu

/// „this Mac” i licznik w `muted`. `3 of 8` ze strzałką jest przyciskiem do wszystkich agentów; bursztynowa kropka
/// przed nim, gdy wśród niepokazanych ktoś czeka.
struct ListTitleRow: View {
  let title: WidgetListTitle
  let actions: WidgetActions

  var body: some View {
    SurfaceTitleRow {
      Text(verbatim: title.name).font(R2UI.text(13, .semibold)).foregroundStyle(SurfaceUI.text).lineLimit(1)
    } trailing: {
      if title.opensAll {
        Button(action: actions.more) {
          HStack(spacing: 5) {
            if title.waiting { SurfaceDot(color: SurfaceUI.waiting) }
            Text(verbatim: title.counter).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).monospacedDigit()
            SurfaceChevron(color: SurfaceUI.muted)
          }
          .frame(height: L.title)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show all agents")
        .accessibilityLabel("\(title.counter) agents, show all\(title.waiting ? ", someone is waiting" : "")")
      } else {
        Text(verbatim: title.counter).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).monospacedDigit()
      }
    }
    .padding(.horizontal, L.rowEdge)
    .padding(.bottom, L.titleGap)
  }
}

/// Wiersz tytułu widoku wszystkich agentów: „this Mac”, słowa filtrów (wybrany 600 `text`, reszta `value`, `+N`
/// otwiera menu z resztą projektów), po prawej liczba agentów — klik wraca do trzech wierszy.
struct ListFilterTitleRow: View {
  var name = WidgetListTitle.allAgents
  let chips: WidgetChipRow?
  let count: String
  /// Bez linii klawiszy „clear finished” stoi tu jako słowo-przycisk.
  var clear = false
  let actions: WidgetActions

  var body: some View {
    SurfaceTitleRow(spacing: SurfaceTokens.dotToName) {
      Text(verbatim: name).font(R2UI.text(13, .semibold)).foregroundStyle(SurfaceUI.text).lineLimit(1).fixedSize()
      if let row = chips {
        HStack(spacing: SurfaceTokens.dotToName) {
          word(row.all, on: row.active == nil)
          ForEach(row.chips) { c in word(c, on: c.id == row.active) }
          if !row.more.isEmpty {
            Button(action: actions.moreChips) {
              Text(verbatim: WidgetChips.overflowTitle(row.more.count)).font(SurfaceUI.body())
                .foregroundStyle(SurfaceUI.value).fixedSize()
            }
            .buttonStyle(.plain)
            .help("More projects")
            .accessibilityLabel("More projects")
            .background(frame("more"))
          }
        }
        .padding(.leading, 4)
      }
    } trailing: {
      if clear {
        Button(action: actions.tidy) {
          Text("clear finished").font(R2UI.text(13)).foregroundStyle(SurfaceUI.value).fixedSize()
            .frame(height: L.title).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Hide finished and idle agents until they do something new")
        .padding(.trailing, SurfaceTokens.dotToName)
      }
      Button(action: actions.back) {
        Text(verbatim: count).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).monospacedDigit().fixedSize()
          .frame(height: L.title)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Back")
      .accessibilityLabel("\(count), back")
    }
    .padding(.horizontal, L.rowEdge)
    .padding(.bottom, L.titleGap)
  }

  private func word(_ c: WidgetChip, on: Bool) -> some View {
    Button { actions.selectChip(on && !c.isAll ? nil : c.id) } label: {
      Text(verbatim: c.isAll ? "all" : c.name).font(SurfaceUI.body(on ? .semibold : .regular))
        .foregroundStyle(on ? SurfaceUI.text : (c.hue == .amber ? SurfaceUI.waiting : SurfaceUI.value))
        .lineLimit(1).fixedSize()
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(c.isAll ? "Show all projects" : (on ? "Show all projects" : "Show only \(c.name)"))
    .accessibilityLabel(c.isAll ? "All projects" : c.name)
    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    .background(frame(c.id))
  }

  private func frame(_ id: String) -> some View {
    GeometryReader { g in
      Color.clear.preference(key: WidgetChipFramesKey.self, value: [id: g.frame(in: .named(WidgetView.space))])
    }
  }
}

// MARK: - wiersz

/// Kropka wiersza 6 pt, 8 pt do nazwy; agent, który skończył, ma ją zieloną także po obejrzeniu (przygasa tylko
/// bezczynny i zniknięty); agent z auto: niebieska obwódka (jedyny błękit). Pusta kropka bez `ring` to obwódka auto
/// (niebieska); `ring` = obwódka w barwie wiersza (agent, który odpowiada innym: paleta wcięcia, bez błękitu).
struct LineDot: View {
  let hue: WidgetHue
  var dimmed = false
  var autoRing = false
  var hollow = false
  var ring: Color?

  var body: some View {
    ZStack {
      if hollow {
        Circle().strokeBorder(ring ?? SuperagentUI.blue, lineWidth: 1.2).frame(width: L.dot + 2, height: L.dot + 2)
      } else {
        Circle().fill(hue.color).frame(width: L.dot, height: L.dot).opacity(dimmed ? 0.4 : 1)
        if autoRing {
          Circle().strokeBorder(SuperagentUI.blue, lineWidth: 1.2).frame(width: L.dot + 5, height: L.dot + 5)
        }
      }
    }
    .frame(width: L.dot + 5, height: L.dot + 5)
  }
}

/// Mierzy okno przewijanej listy w układzie `widget` (po przewinięciu okno stoi, przesuwa się treść).
private struct ScrollWindowReader: ViewModifier {
  @Binding var window: CGRect?

  func body(content: Content) -> some View {
    content.background(GeometryReader { g in
      let f = g.frame(in: .named(WidgetView.space))
      Color.clear
        .onAppear { window = f }
        .onChange(of: f) { _, n in window = n }
    })
  }
}

struct LineRowView: View {
  let line: WidgetLine
  let hovered: Bool
  var animate = true
  let actions: WidgetActions
  /// Wiersz w przewijanym oknie (`window` = ramka okna w układzie `widget`, nil = jeszcze niezmierzona): zgłasza tylko
  /// część widoczną w oknie, a poza nim żadnej ramki.
  var scrolled = false
  var window: CGRect?
  @State private var flash = false

  var body: some View {
    // Wiersz ze stosem = wiersz agenta (22 pt) + przebiegi po 17 pt pod nim; klik w przebieg = klik w wiersz.
    VStack(alignment: .leading, spacing: 0) {
      head
        .frame(height: headHeight, alignment: .top)
      if let o = line.origin { LineOriginRow(origin: o) { actions.trail(o.taskId) } }
      if line.stackRows > 0 { stack }
    }
    .padding(.horizontal, L.rowEdge)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: line.height, alignment: .top)
    // Wiersz pochodzenia ma własne podświetlenie i własny klik: wiersz agenta świeci i liczy kursor tylko nad sobą.
    .background(
      RoundedRectangle(cornerRadius: L.rowHighlightRadius, style: .continuous)
        .fill(hovered ? SurfaceUI.highlight : Color.clear)
        .padding(.horizontal, L.rowEdge - L.rowHighlightOutset)
        .padding(.bottom, originRoom)
    )
    .background(
      RoundedRectangle(cornerRadius: L.rowHighlightRadius, style: .continuous)
        .fill(WidgetUI.tx.opacity(0.10)).opacity(flash ? 1 : 0)
        .padding(.horizontal, L.rowEdge - L.rowHighlightOutset)
        .padding(.bottom, originRoom)
    )
    .opacity(line.faded ? 0.5 : 1)
    .contentShape(Rectangle())
    .onTapGesture {
      blink()
      actions.lineTap(line)
    }
    .help(help)
    .background(GeometryReader { g in
      Color.clear.preference(key: WidgetRowFramesKey.self, value: reported(rowFrame(g.frame(in: .named(WidgetView.space)))))
    })
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(line.name), \(line.sentence)")
    .accessibilityAddTraits(.isButton)
    .onAppear { if line.blink { blink() } }
  }

  private var headHeight: CGFloat { line.headHeight }

  /// Część wiersza pod wierszem agenta, której nie obejmuje jego podświetlenie (wiersz pochodzenia i przebiegi pod nim).
  private var originRoom: CGFloat { line.origin != nil ? line.height - headHeight : 0 }

  /// Ramka zgłaszana kontrolerowi: w przewijanym oknie tylko część widoczna (`WidgetRowClip`), poza nim nic.
  private func reported(_ f: CGRect) -> [String: CGRect] {
    guard scrolled else { return [line.id: f] }
    return WidgetRowClip.visible(f, window: window).map { [line.id: $0] } ?? [:]
  }

  /// Ramka do kursora i prawego kliku: bez wiersza pochodzenia (ma własny przycisk).
  private func rowFrame(_ f: CGRect) -> CGRect {
    guard line.origin != nil else { return f }
    return CGRect(x: f.minX, y: f.minY, width: f.width, height: headHeight)
  }

  /// Przebiegi: znak stanu (`●` miedź biegnie, `✓` koniec, `✗` porażka), nazwa, faza tekstem, róg z czasem; `+N`.
  private var stack: some View {
    let f = line.stackFit
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(f.shown.enumerated()), id: \.offset) { _, x in
        HStack(spacing: 0) {
          Group {
            if x.isRunning {
              SurfaceDot(color: SurfaceUI.working)
            } else {
              Text(verbatim: x.failed ? "✗" : "✓").font(SurfaceUI.body())
                .foregroundStyle(x.failed ? SurfaceUI.failed : SurfaceUI.value)
            }
          }
          .frame(width: L.stackIndent, alignment: .leading)
          // Nazwa przebiegu cała; ustępuje tylko faza.
          Text(verbatim: x.shortName).foregroundStyle(SurfaceUI.text).font(R2UI.text(13)).lineLimit(1).fixedSize()
          Text(verbatim: x.label.map { " " + (x.isRunning ? "phase " : "") + WidgetLineProgress.of($0) } ?? "")
            .foregroundStyle(SurfaceUI.value).font(R2UI.text(13)).lineLimit(1).truncationMode(.tail)
            .layoutPriority(-1)
          Spacer(minLength: L.gap)
          if let c = x.clock {
            Text(verbatim: c).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).monospacedDigit().lineLimit(1)
              .fixedSize()
          }
        }
        .opacity(!x.isRunning && x.seen ? 0.55 : 1)
        .frame(height: L.stackRow)
      }
      if f.more > 0 {
        Text(verbatim: "+\(f.more)").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
          .padding(.leading, L.stackIndent)
          .frame(height: L.stackRow)
      }
      ForEach(0..<f.blanks, id: \.self) { _ in Color.clear.frame(height: L.stackRow) }
    }
    .padding(.leading, L.dot + L.gap)
  }

  private var head: some View {
    HStack(alignment: line.tall ? .top : .center, spacing: L.gap) {
      // Linia powrotu nie ma własnej kropki: kropki niosą jej liczniki.
      if line.kind != .back {
        LineDot(hue: line.hue, dimmed: line.dimDot, autoRing: line.autoRing)
          .frame(width: L.dot)
          .padding(.top, line.tall ? LineRowView.tallDotTop : 0)
      }
      if line.kind == .back {
        if !line.name.isEmpty {
          Text(verbatim: line.name).font(R2UI.text(13, .semibold)).foregroundStyle(SurfaceUI.text).lineLimit(1)
        }
        counts
      } else if line.listRow && !line.tall {
        listFlow
      } else {
        flow
      }
      Spacer(minLength: 0)
      if line.setGoal {
        Button { actions.setGoal(line.agentId ?? line.id) } label: {
          Text("set goal").font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.working)
        }
        .buttonStyle(.plain)
        .help("Give this agent a goal")
      }
      // Pod kursorem pinezka przed licznikiem; zdanie ustępuje (ucina się wielokropkiem), licznik stoi.
      if showsPin, let id = line.agentId {
        RowPinToggle(pin: line.pin, animate: animate) { actions.pin(id) }
          .transition(.opacity)
      }
      corner
        .frame(minWidth: L.cornerSlot, alignment: .trailing)
        .frame(height: line.tall ? SurfaceTokens.bodyLeading : nil, alignment: .trailing)
    }
    .animation(animate ? WidgetMotion.sine(0.18) : nil, value: showsPin)
    .padding(.vertical, line.tall ? (L.rowTall - 2 * SurfaceTokens.bodyLeading) / 2 : 0)
    // Wiersz listy: treść na środku wiersza 34 pt (kropka, nazwa, pinezka i licznik w jednej linii).
    .frame(height: line.listRow && !line.tall ? L.listRow : nil)
  }

  /// Przesunięcie kropki do środka pierwszego wiersza w wierszu dwuwierszowym.
  static let tallDotTop: CGFloat = (SurfaceTokens.bodyLeading - (L.dot + 5)) / 2

  /// Nazwa i zdanie jednym akapitem (zawija się do dwóch wierszy w wierszu 39 pt). Znak końca (`✓`, `✗`) jest
  /// znakiem kroju przed zdaniem.
  private var flow: some View {
    var t = Text(verbatim: line.name).font(R2UI.text(13, .semibold)).foregroundColor(SurfaceUI.text)
    if !line.name.isEmpty { t = t + Text(verbatim: " ") }
    if let g = line.glyph, line.progress == nil {
      t = t + Text(verbatim: g == .check ? "✓ " : "✗ ")
        .foregroundColor(g == .check ? SurfaceUI.value : SurfaceUI.failed)
    }
    t = t + Text(verbatim: line.sentence)
      .foregroundColor(line.dimSentence ? SurfaceUI.muted : (line.strong ? SurfaceUI.text : SurfaceUI.value))
    if let c = line.command { t = t + Text(verbatim: "  " + c).font(R2UI.counter()).foregroundColor(SurfaceUI.muted) }
    return t.font(R2UI.text(13))
      .lineLimit(line.tall ? 2 : 1).truncationMode(.tail)
      .lineSpacing(SurfaceUI.bodyLineSpacing)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Wiersz listy: nazwa 14 pt półgruba, przy przypiętym pomarańczowa pinezka, zdanie 13 pt w `value` ucinane na końcu.
  private var listFlow: some View {
    HStack(spacing: 6) {
      if !line.name.isEmpty {
        Text(verbatim: line.name).font(R2UI.text(14, .semibold)).foregroundStyle(SurfaceUI.text)
          .lineLimit(1).fixedSize()
      }
      if line.pin == .on { PinMark(animate: animate) }
      sentenceText
        .lineLimit(1).truncationMode(.tail)
        .padding(.leading, 2)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Zdanie wiersza listy (znak końca przed zdaniem, polecenie zgody na końcu krojem maszynowym).
  private var sentenceText: Text {
    var t = Text(verbatim: "")
    if let g = line.glyph, line.progress == nil {
      t = t + Text(verbatim: g == .check ? "✓ " : "✗ ").foregroundColor(g == .check ? SurfaceUI.value : SurfaceUI.failed)
    }
    t = t + Text(verbatim: line.sentence)
      .foregroundColor(line.dimSentence ? SurfaceUI.muted : (line.strong ? SurfaceUI.text : SurfaceUI.value))
    if let c = line.command { t = t + Text(verbatim: "  " + c).font(R2UI.counter()).foregroundColor(SurfaceUI.muted) }
    return t.font(R2UI.text(13))
  }

  /// Podpowiedź po najechaniu: pełna nazwa agenta, gdy reguła ją skróciła, potem akcja kliknięcia.
  private var help: String {
    let action: String
    switch line.action {
    case .terminal: action = "Open terminal"
    case .open: action = "Answer here"
    case .lines: action = "Show agents"
    case .none: action = ""
    }
    guard let full = line.fullName else { return action }
    return action.isEmpty ? full : "\(full)\n\(action)"
  }

  private var counts: some View {
    HStack(spacing: 10) {
      ForEach(Array(line.counts.enumerated()), id: \.offset) { _, c in
        HStack(spacing: 5) {
          Circle().fill(c.hue.color).frame(width: L.dot, height: L.dot)
          Text(verbatim: c.text).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
        }
      }
    }
  }

  /// Pinezka pod kursorem: tylko wiersz żywego agenta.
  private var showsPin: Bool { hovered && line.kind == .agent && !line.gone && line.agentId != nil }

  /// Róg czasu; zawsze w układzie (pusty róg = spacja), żeby wysokość pola nie zależała od kursora.
  private var corner: some View {
    Text(verbatim: line.corner ?? " ").font(line.listRow ? R2UI.text(13).monospaced() : SurfaceUI.body())
      .foregroundStyle(SurfaceUI.muted).monospacedDigit()
      .lineLimit(1).fixedSize()
      .opacity(line.corner == nil ? 0 : 1)
  }

  private func blink() {
    guard animate else { return }
    flash = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
      withAnimation(.easeOut(duration: 0.28)) { flash = false }
    }
  }
}

/// Pomarańczowa pinezka przy nazwie przypiętego agenta: mówi, kto jest lewymi kropkami. Przy pojawieniu „wbija się”.
struct PinMark: View {
  var animate = true
  @State private var landed = false

  var body: some View {
    PinGlyph().fill(WidgetUI.cu).frame(width: 11, height: 11)
      .rotationEffect(.degrees(landed || !animate ? 0 : -35), anchor: .bottomLeading)
      .offset(y: landed || !animate ? 0 : -6)
      .scaleEffect(landed || !animate ? 1 : 1.5)
      .onAppear {
        guard animate else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.55)) { landed = true }
      }
      .accessibilityLabel(WidgetFollowCopy.following)
  }
}

/// Pinezka-przycisk (pod kursorem w wierszu i w nagłówku karty): obrys = nieprzypięty (klik przypina), pełna
/// pomarańczowa = przypięty (klik odpina), przygaszona pełna = śledzony przez grupę (klik przypina wprost).
struct RowPinToggle: View {
  let pin: WidgetLinePin
  var animate = true
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      // Oba rysunki zawsze w drzewie (krycie zamiast `if`): przełączenie nie podmienia widoku.
      ZStack {
        PinGlyph().fill(WidgetUI.cu).opacity(filled ? 1 : 0)
        PinGlyph().stroke(WidgetUI.tx2, style: StrokeStyle(lineWidth: 1, lineJoin: .round)).opacity(filled ? 0 : 1)
      }
      .frame(width: 12, height: 12)
      .opacity(via ? 0.6 : 1)
      .frame(width: 24, height: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
  }

  private var filled: Bool { pin != .off }
  private var via: Bool { if case .via = pin { return true }; return false }

  /// Słowa podpowiedzi z Follow (w wierszu żadnego słowa, tylko pinezka).
  private var help: String {
    switch pin {
    case .on: return WidgetFollowCopy.unfollow
    case let .via(g): return WidgetFollowCopy.via(g)
    case .off: return WidgetFollowCopy.follow
    }
  }
}

/// Wiersz pochodzenia pod agentem (Mac docelowy): wcięty do nazwy agenta, znak sterującego Maca 22 × 18 pt, 8 pt,
/// `From <Mac>` w `value` (nazwa cięta na końcu), po prawej zegar tury albo `waiting` w `muted` (zegar zostaje cały).
/// Jest przyciskiem: klik otwiera kartę sterowania po prawej, tak jak klik w znak w pasie. Pod kursorem własne tło.
struct LineOriginRow: View {
  let origin: WidgetLineOrigin
  let run: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: run) {
      HStack(spacing: SurfaceTokens.dotToName) {
        RightSurfaceMacSign(label: origin.label, kind: origin.kind)
        Text(verbatim: origin.text).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: origin.value).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).monospacedDigit()
          .lineLimit(1).fixedSize()
      }
      .padding(.leading, L.dot + L.gap)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: L.row)
      .background(
        RoundedRectangle(cornerRadius: L.rowHighlightRadius, style: .continuous)
          .fill(hover ? SurfaceUI.highlight : Color.clear)
          .padding(.horizontal, -L.rowHighlightOutset))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help("Show the turn from \(origin.mac)")
    .accessibilityLabel("\(origin.text), \(origin.value)")
  }
}

/// Maska listy „More” ponad sufit: pełna treść, dolne 12 pt wygaszone do zera.
struct MoreFade: View {
  static let height: CGFloat = 12
  let on: Bool

  var body: some View {
    VStack(spacing: 0) {
      Rectangle()
      if on {
        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: MoreFade.height)
      }
    }
  }
}

