// „+” przy kropkach wcięcia: pole, „Preparing…” i karta nowego agenta nad listą (stan: `WidgetPlus`, MOCore).
// Pole: tekst, pod nim w osobnym wierszu pole wyboru „Add context from my other agents” (zaznaczone = niebieski
// znacznik), niżej folder, narzędzie, „Cancel” i główny przycisk: „Start” (własny prompt, od razu) albo „Prepare”
// (superagent). Karta z treścią superagenta ma niebieską obwódkę (#4f8cff, delikatna poświata); tekst człowieka —
// zwykłą. Bez sowy, bez paska akcentu z lewej, bez legend klawiszy: Enter w polu = główny przycisk, Esc = Cancel
// działają po cichu, a każda akcja ma przycisk. Agent startuje wyłącznie z „Start” (`actions.plusStart`, albo Enter
// przez `actions.plusSubmit`, gdy głównym przyciskiem jest „Start”).
// Pole przewodnika (`WidgetPlus.guide`): ten sam układ bez pola wyboru „Add context…”, ze stałą pigułką folderu
// przewodnika (bez menu), napisem „Claude Code” i zdaniami pod polem (okno Terminala i folder; ewentualnie ostrzeżenie).
// Prompt przewodnika nie jest zaznaczony i pole nie bierze fokusu samo, więc pisanie ani Enter go nie kasują.
// Wysokość liczy `PlusAgentLayout.height` tym samym rachunkiem co widok (każdy kawałek ma stałą ramkę), więc kontroler
// zna wysokość skorupy przed narysowaniem.
import AppKit
import MOCore
import SwiftUI

enum PlusUI {
  /// Niebieska obwódka tego, co przygotował superagent.
  static let blue = Color(red: 0x4f / 255, green: 0x8c / 255, blue: 0xff / 255)
}

/// Przycisk wiersza pola „+” (napis i rola; ten sam spis rysuje widok i mierzy układ).
enum PlusRowButton: Hashable {
  case cancel
  /// „Prepare” obok „Start” po „Edit” przy zaznaczonym polu wyboru.
  case prepareAgain
  case start(starting: Bool)
  case prepare

  var title: String {
    switch self {
    case .cancel: return "Cancel"
    case .prepareAgain, .prepare: return "Prepare"
    case let .start(starting): return starting ? WidgetPlusCopy.starting : "Start"
    }
  }

  var role: MOButtonRole {
    switch self {
    case .cancel: return .quiet
    case .prepareAgain: return .secondary
    case .start, .prepare: return .primary
    }
  }
}

/// Wymiary i pomiar tekstu (te same kroje co widok).
enum PlusAgentLayout {
  static let edge: CGFloat = SurfaceTokens.rowEdge
  static let top: CGFloat = 6
  static let bottom: CGFloat = 10
  static let gap: CGFloat = 8
  static let row: CGFloat = 28
  /// Wiersz pola wyboru „Add context from my other agents” i jego znacznik.
  static let checkRow: CGFloat = 22
  static let checkBox: CGFloat = 14
  static let boxPad: CGFloat = 12
  static let innerPad: CGFloat = 10
  static let fieldPadV: CGFloat = 8
  static let radius: CGFloat = 12
  static let innerRadius: CGFloat = 8
  static let spacing: CGFloat = 3
  static let fieldSize: CGFloat = 14
  static let textSize: CGFloat = 13
  static let headSize: CGFloat = 14

  static func nsFont(_ size: CGFloat, bold: Bool = false) -> NSFont {
    if WidgetUI.hasInterTight, let f = NSFont(name: "Inter Tight", size: size) {
      return bold ? NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) : f
    }
    return .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
  }

  static func lineHeight(_ size: CGFloat) -> CGFloat {
    ceil(NSLayoutManager().defaultLineHeight(for: nsFont(size))) + spacing
  }

  /// Liczba linii tekstu w szerokości (najmniej 1).
  static func lines(_ s: String, size: CGFloat, width: CGFloat) -> Int {
    guard !s.isEmpty else { return 1 }
    let f = nsFont(size)
    let r = (s as NSString).boundingRect(with: CGSize(width: max(1, width), height: 100_000),
                                         options: [.usesLineFragmentOrigin], attributes: [.font: f])
    return max(1, Int((r.height / NSLayoutManager().defaultLineHeight(for: f)).rounded()))
  }

  static func inner(_ width: CGFloat) -> CGFloat { max(120, width - 2 * edge) }

  static func fieldLines(_ p: WidgetPlus, width: CGFloat) -> Int {
    min(WidgetPlusLayout.fieldLines, lines(p.draft, size: fieldSize, width: inner(width) - 2 * boxPad - 4))
  }
  static func fieldHeight(_ p: WidgetPlus, width: CGFloat) -> CGFloat {
    CGFloat(fieldLines(p, width: width)) * lineHeight(fieldSize) + 2 * fieldPadV
  }

  static func noteHeight(_ s: String?, width: CGFloat, inset: CGFloat) -> CGFloat {
    guard let s, !s.isEmpty else { return 0 }
    return CGFloat(min(3, lines(s, size: textSize, width: width - inset))) * lineHeight(textSize) + gap / 2
  }

  /// Prompt na karcie: linie w szerokości wewnętrznej i czy potrzebne „Show more”.
  static func prompt(_ p: WidgetPlus, width: CGFloat) -> (lines: Int, more: Bool) {
    guard let c = p.card else { return (1, false) }
    let n = lines(c.prompt, size: textSize, width: inner(width) - 2 * boxPad - 2 * innerPad - 4)
    if p.expanded || n <= WidgetPlusLayout.promptLines { return (n, false) }
    return (WidgetPlusLayout.promptLines, true)
  }

  /// Najmniej tyle linii promptu w oknie przewijanym.
  static let minPromptLines = 2

  /// Karta bez okna promptu (nagłówek, zdania, przyciski); `more` = wiersz „Show more”.
  private static func cardFixed(_ p: WidgetPlus, _ c: WidgetPlusCard, width: CGFloat, more: Bool) -> CGFloat {
    let w = inner(width)
    let inset = 2 * boxPad
    var h = top + boxPad + lineHeight(headSize) + gap / 2
    h += noteHeight(c.note, width: w, inset: inset)
    h += 2 * innerPad
    if more { h += lineHeight(textSize) + gap / 2 }
    h += gap
    if p.opensTerminal { h += noteHeight(WidgetPlusCopy.terminal, width: w, inset: inset) }
    h += noteHeight(c.error, width: w, inset: inset)
    return h + row + boxPad + bottom
  }

  /// Okno promptu na karcie w `room`: wysokość, czy przewija się w środku (wtedy cały tekst w oknie, bez „Show more”)
  /// i czy stoi „Show more”. Karta mieści się w `room`, o ile wystarczy miejsca na `minPromptLines` linii.
  static func promptBox(_ p: WidgetPlus, width: CGFloat, room: CGFloat = .greatestFiniteMagnitude)
    -> (height: CGFloat, scrolls: Bool, more: Bool) {
    guard let c = p.card else { return (0, false, false) }
    let lh = lineHeight(textSize)
    let pr = prompt(p, width: width)
    let natural = CGFloat(pr.lines) * lh
    if cardFixed(p, c, width: width, more: pr.more) + natural <= room { return (natural, false, pr.more) }
    let all = CGFloat(lines(c.prompt, size: textSize, width: inner(width) - 2 * boxPad - 2 * innerPad - 4)) * lh
    let cap = max(CGFloat(minPromptLines) * lh, room - cardFixed(p, c, width: width, more: false))
    return (min(all, cap), all > cap, false)
  }

  // MARK: wiersz przycisków pola

  /// Przyciski wiersza pola w kolejności: „Cancel”, po „Edit” przy zaznaczonym polu wyboru „Prepare” obok, główny.
  static func composeButtons(_ p: WidgetPlus) -> [PlusRowButton] {
    var b: [PlusRowButton] = [.cancel]
    if p.editing && p.assist { b.append(.prepareAgain) }
    b.append(p.primary == .start ? .start(starting: p.phase == .starting) : .prepare)
    return b
  }

  /// Pomiar napisu krojem widoku (Inter Tight albo systemowy; maszynowy dla ścieżek), w górę do pełnego punktu.
  static func textWidth(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> CGFloat {
    let f: NSFont
    if mono {
      f = (WidgetUI.hasJetBrains ? NSFontManager.shared.font(withFamily: "JetBrains Mono", traits: [], weight: 5, size: size) : nil)
        ?? .monospacedSystemFont(ofSize: size, weight: weight)
    } else {
      let w = weight == .semibold ? 8 : weight == .medium ? 6 : 5
      f = (WidgetUI.hasInterTight ? NSFontManager.shared.font(withFamily: "Inter Tight", traits: [], weight: w, size: size) : nil)
        ?? .systemFont(ofSize: size, weight: weight)
    }
    return ceil((s as NSString).size(withAttributes: [.font: f]).width)
  }

  /// Zapas na każdy element wiersza (zaokrąglenia pomiaru tekstu w SwiftUI).
  static let slack: CGFloat = 2
  /// Pigułka wyboru: odstęp i daszek po napisie, wcięcia boczne.
  static let pillChrome: CGFloat = 5 + 8 + 2 * 10

  static func buttonWidth(_ b: PlusRowButton) -> CGFloat {
    switch b.role {
    case .primary: return textWidth(b.title, size: 14, weight: .semibold) + 2 * 14 + slack
    case .secondary: return textWidth(b.title, size: 14, weight: .semibold) + 2 * 12 + slack
    case .quiet: return textWidth(b.title, size: 14, weight: .medium) + slack
    }
  }

  static func pillWidth(_ text: String, mono: Bool) -> CGFloat {
    textWidth(text, size: mono ? 12 : 13, mono: mono) + pillChrome + slack
  }

  /// Napis pigułki folderu i czy krojem maszynowym (ścieżka z „~”).
  static func folderText(_ p: WidgetPlus) -> (text: String, mono: Bool) {
    if let g = p.guide { return (g.folderLabel, false) }
    return (p.folder?.label ?? WidgetPlusCopy.chooseFolder, p.folder?.label.hasPrefix("~") == true)
  }

  /// Nazwa skrócona w środku do `WidgetPlusRow.folderMinChars` znaków (miara najwęższej pigułki folderu).
  static func middle(_ s: String, chars: Int) -> String {
    guard s.count > chars else { return s }
    let head = (chars - 1) / 2 + (chars - 1) % 2, tail = chars - 1 - head
    return String(s.prefix(head)) + "…" + String(s.suffix(tail))
  }

  /// Miejsce narzędzia w wierszu: przy Codexie najszersza pigułka z obu narzędzi (wybór narzędzia nie przestawia
  /// układu), bez Codexa napis „Claude Code”.
  static func toolWidth(_ p: WidgetPlus) -> CGFloat {
    p.codexAllowed && p.guide == nil ? WidgetPlusProvider.allCases.map { pillWidth($0.title, mono: false) }.max() ?? 0
      : textWidth(WidgetPlusProvider.claude.title, size: 13) + slack
  }

  /// Wszystkie zestawy przycisków, które pole może pokazać: Start, Prepare, pole po „Edit” (Prepare obok Start)
  /// i „Starting…”. Układ liczy najszerszy z nich, więc nie zmienia się przy przełączaniu stanu pola.
  static let buttonSets: [[PlusRowButton]] = [
    [.cancel, .start(starting: false)], [.cancel, .prepare], [.cancel, .prepareAgain, .start(starting: false)],
    [.cancel, .start(starting: true)],
  ]

  /// Pole przewodnika pokazuje tylko „Start” (bez „Prepare”): jego układ liczą te zestawy.
  static let guideButtonSets: [[PlusRowButton]] = [[.cancel, .start(starting: false)], [.cancel, .start(starting: true)]]

  /// Układ wiersza przycisków pola w szerokości wcięcia (`WidgetPlusRow.layout`), stały dla pola.
  static func composeRow(_ p: WidgetPlus, width: CGFloat) -> WidgetPlusRow {
    let f = folderText(p)
    let sets = p.guide == nil ? buttonSets : guideButtonSets
    return WidgetPlusRow.layout(width: inner(width), folder: pillWidth(f.text, mono: f.mono),
                                folderMin: pillWidth(middle(f.text, chars: WidgetPlusRow.folderMinChars), mono: f.mono),
                                tool: toolWidth(p), buttonSets: sets.map { $0.map(buttonWidth) })
  }

  /// Napis pigułki folderu w szerokości `width` z modelu: pełna nazwa albo najdłuższy skrót w środku, który się
  /// mieści. Pigułka ma szerokość napisu, więc daszek przylega do napisu jak w pigułce narzędzia.
  static func folderShown(_ p: WidgetPlus, width: CGFloat) -> String {
    let f = folderText(p)
    if pillWidth(f.text, mono: f.mono) <= width + 0.5 { return f.text }
    var lo = 2, hi = f.text.count - 1
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if pillWidth(middle(f.text, chars: mid), mono: f.mono) <= width + 0.5 { lo = mid } else { hi = mid - 1 }
    }
    return middle(f.text, chars: lo)
  }

  /// Pole: tekst, wiersz pola wyboru, wiersz przycisków (jeden albo dwa, `composeRow`), zdanie pod polem i — gdy
  /// głównym przyciskiem jest „Start”, a agent otworzy się w oknie Terminala — zdanie o oknie przed kliknięciem.
  static func composeHeight(_ p: WidgetPlus, width: CGFloat) -> CGFloat {
    let w = inner(width)
    var h = top + fieldHeight(p, width: width) + (p.guide == nil ? gap + checkRow + gap / 2 : gap) + row
    if composeRow(p, width: width).twoRows { h += WidgetPlusRow.rowGap + row }
    h += noteHeight(p.notice, width: w, inset: 0)
    if let g = p.guide {
      h += noteHeight(g.note, width: w, inset: 0) + noteHeight(g.warning, width: w, inset: 0)
    } else if terminalInField(p) { h += noteHeight(WidgetPlusCopy.terminal, width: w, inset: 0) }
    return h + bottom
  }

  /// Zdanie „Opens in a new Terminal window.” pod wierszem przycisków pola (przed kliknięciem „Start”).
  static func terminalInField(_ p: WidgetPlus) -> Bool { p.opensTerminal && p.primary == .start }

  /// Wysokość całego pola albo karty (0 = zamknięte); `room` = miejsce w treści wcięcia (`WidgetPlusStack.room`).
  static func height(_ p: WidgetPlus?, width: CGFloat, room: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
    guard let p, p.open else { return 0 }
    let w = inner(width)
    switch p.phase {
    case .compose:
      return composeHeight(p, width: width)
    case .preparing:
      let draft = CGFloat(min(3, lines(p.draft, size: textSize, width: w - 2 * boxPad - 4))) * lineHeight(textSize)
      return top + boxPad + draft + gap + row + boxPad + bottom
    case .starting where p.direct:
      return composeHeight(p, width: width)
    case .card, .starting:
      guard let c = p.card else { return 0 }
      let box = promptBox(p, width: width, room: room)
      return cardFixed(p, c, width: width, more: box.more) + box.height
    }
  }
}

/// Znak „+” w pasie: przygaszony, bez ramki; przy otwartym polu jaśniejszy.
struct PlusBandMark: View {
  var open = false
  @State private var hover = false

  var body: some View {
    ZStack {
      Rectangle().fill(WidgetUI.dim).frame(width: 1.5, height: WidgetPlusLayout.glyph)
      Rectangle().fill(WidgetUI.dim).frame(width: WidgetPlusLayout.glyph, height: 1.5)
    }
    .opacity(open || hover ? 1 : 0.7)
    .onHover { hover = $0 }
  }
}

struct PlusAgentView: View {
  let plus: WidgetPlus
  let width: CGFloat
  /// Miejsce w treści wcięcia (`WidgetPlusStack.room`): dłuższy prompt przewija się w karcie.
  var room: CGFloat = .greatestFiniteMagnitude
  var animate = true
  let actions: WidgetActions

  private typealias L = PlusAgentLayout

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Color.clear.frame(height: L.top)
      switch plus.phase {
      case .compose: compose
      case .starting where plus.direct: compose
      case .preparing: preparing
      case .card, .starting: card
      }
      Color.clear.frame(height: L.bottom)
    }
    .padding(.horizontal, L.edge)
    .frame(width: width, height: L.height(plus, width: width, room: room), alignment: .topLeading)
    .clipped()
  }

  // MARK: pole

  @ViewBuilder private var compose: some View {
    let starting = plus.phase == .starting
    let empty = plus.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    PlusField(text: plus.draft, lines: L.fieldLines(plus, width: width), actions: actions, selectAll: plus.example)
      .frame(height: L.fieldHeight(plus, width: width))
      .disabled(starting)
    Color.clear.frame(height: L.gap)
    if plus.guide == nil {
      PlusAssistCheck(on: plus.assist, action: actions.plusAssist)
        .frame(height: L.checkRow)
        .disabled(starting)
      Color.clear.frame(height: L.gap / 2)
    }
    // Układ z modelu (`PlusAgentLayout.composeRow`): przyciski nigdy nie są skracane, pigułka folderu oddaje miejsce
    // pierwsza, a gdy i tak się nie mieści — wybory wyżej, przyciski niżej, wyrównane do prawej.
    let layout = L.composeRow(plus, width: width)
    if layout.twoRows {
      HStack(spacing: WidgetPlusRow.spacing) {
        folderMenu(layout.folderWidth).disabled(starting)
        providerMenu.disabled(starting)
        Spacer(minLength: WidgetPlusRow.minGap)
      }
      .frame(height: L.row)
      Color.clear.frame(height: WidgetPlusRow.rowGap)
      HStack(spacing: WidgetPlusRow.spacing) {
        Spacer(minLength: WidgetPlusRow.minGap)
        buttons(starting: starting, empty: empty)
      }
      .frame(height: L.row)
    } else {
      HStack(spacing: WidgetPlusRow.spacing) {
        folderMenu(layout.folderWidth).disabled(starting)
        providerMenu.disabled(starting)
        Spacer(minLength: WidgetPlusRow.minGap)
        buttons(starting: starting, empty: empty)
      }
      .frame(height: L.row)
    }
    if let n = plus.notice { note(n, inset: 0) }
    if let g = plus.guide {
      note(g.note, inset: 0)
      if let w = g.warning { note(w, inset: 0) }
    } else if L.terminalInField(plus) { note(WidgetPlusCopy.terminal, inset: 0) }
  }

  /// „Cancel” i przyciski główne (`PlusAgentLayout.composeButtons`), każdy w pełnym napisie.
  @ViewBuilder private func buttons(starting: Bool, empty: Bool) -> some View {
    ForEach(L.composeButtons(plus), id: \.self) { b in
      switch b {
      case .cancel:
        Button(b.title) { actions.plusCancel() }.moButton(.quiet, size: .small).disabled(starting)
      case .prepareAgain:
        // Po „Edit” przy zaznaczonym polu wyboru „Prepare” zostaje obok „Start” (ponowne przygotowanie).
        Button(b.title) { actions.plusPrepare() }.moButton(.secondary, size: .small).disabled(empty)
      case .start:
        Button(b.title) { actions.plusStart() }.moButton(.primary, size: .small, arrow: false)
          .disabled(empty || starting)
      case .prepare:
        Button(b.title) { actions.plusPrepare() }.moButton(.primary, size: .small, arrow: false).disabled(empty)
      }
    }
  }

  /// Pigułka folderu najwyżej w szerokości z modelu: nazwa skrócona w środku (`folderShown`), pełna w podpowiedzi,
  /// w menu i w etykiecie dostępności.
  @ViewBuilder private func folderMenu(_ w: CGFloat) -> some View {
    let f = L.folderText(plus)
    if plus.guide != nil {
      // Folder przewodnika jest stały: pigułka bez daszka i bez menu.
      Text(verbatim: L.folderShown(plus, width: w)).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .lineLimit(1).truncationMode(.middle)
        .padding(.horizontal, 10).frame(width: w, height: 24)
        .overlay(Capsule().strokeBorder(WidgetUI.cardLine, lineWidth: 1))
        .fullOutline()
        .help(f.text)
        .accessibilityLabel("Folder: \(f.text)")
    } else {
      folderButton(w)
    }
  }

  private func folderButton(_ w: CGFloat) -> some View {
    let f = L.folderText(plus)
    return Button { actions.plusMenu(true) } label: { pill(L.folderShown(plus, width: w), mono: f.mono) }
      .buttonStyle(.plain)
      .fixedSize()
      .help(f.text)
      .accessibilityLabel("Folder: \(plus.folder?.label ?? "none")")
  }

  @ViewBuilder private var providerMenu: some View {
    if plus.codexAllowed && plus.guide == nil {
      Button { actions.plusMenu(false) } label: { pill(plus.provider.title, mono: false) }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Agent: \(plus.provider.title)")
    } else {
      Text(verbatim: WidgetPlusProvider.claude.title).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim)
        .lineLimit(1).fixedSize()
    }
  }

  /// Pigułka wyboru w szerokości napisu: daszek zawsze tuż za napisem.
  private func pill(_ text: String, mono: Bool) -> some View {
    HStack(spacing: 5) {
      Text(verbatim: text).font(mono ? WidgetUI.mono(12) : WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .lineLimit(1).truncationMode(.middle)
      ChevronDown().stroke(WidgetUI.dim, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
        .frame(width: 8, height: 5)
    }
    .padding(.horizontal, 10)
    .frame(height: 24)
    .overlay(Capsule().strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    .contentShape(Capsule())
  }

  // MARK: czekanie

  @ViewBuilder private var preparing: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: plus.draft).font(WidgetUI.sans(L.textSize)).foregroundStyle(WidgetUI.dim)
        .lineSpacing(L.spacing).lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: CGFloat(min(3, L.lines(plus.draft, size: L.textSize, width: L.inner(width) - 2 * L.boxPad - 4)))
               * L.lineHeight(L.textSize), alignment: .topLeading)
      Color.clear.frame(height: L.gap)
      HStack(spacing: 8) {
        Text(verbatim: WidgetPlusCopy.preparing).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2)
        Spacer(minLength: 4)
        Button("Cancel") { actions.plusCancel() }.moButton(.quiet, size: .small)
      }
      .frame(height: L.row)
    }
    .padding(L.boxPad)
    .background(RoundedRectangle(cornerRadius: L.radius, style: .continuous).fill(WidgetUI.command))
    .overlay(RoundedRectangle(cornerRadius: L.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
  }

  // MARK: karta

  @ViewBuilder private var card: some View {
    if let c = plus.card {
      let box = L.promptBox(plus, width: width, room: room)
      let starting = plus.phase == .starting
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          if c.bySuperagent { Circle().fill(PlusUI.blue).frame(width: 7, height: 7) }
          Text(verbatim: c.heading).font(WidgetUI.sans(L.headSize, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
          Text(verbatim: "in \(c.folder.label)").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim).lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: 0)
        }
        .frame(height: L.lineHeight(L.headSize))
        Color.clear.frame(height: L.gap / 2)
        if let n = c.note { note(n, inset: 2 * L.boxPad) }
        promptText(c.prompt, box: box)
          .padding(L.innerPad)
          .background(RoundedRectangle(cornerRadius: L.innerRadius, style: .continuous).fill(WidgetUI.command))
          .overlay(RoundedRectangle(cornerRadius: L.innerRadius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
        if box.more {
          Color.clear.frame(height: L.gap / 2)
          Button("Show more") { actions.plusShowMore() }.moButton(.quiet, size: .small)
            .frame(height: L.lineHeight(L.textSize), alignment: .leading)
        }
        Color.clear.frame(height: L.gap)
        if plus.opensTerminal { note(WidgetPlusCopy.terminal, inset: 2 * L.boxPad) }
        if let e = c.error { note(e, inset: 2 * L.boxPad, tone: WidgetUI.tx) }
        HStack(spacing: 8) {
          Button(starting ? WidgetPlusCopy.starting : "Start") { actions.plusStart() }
            .moButton(.primary, size: .small, arrow: false)
            .disabled(starting)
          Button("Edit") { actions.plusEdit() }.moButton(.secondary, size: .small).disabled(starting)
          Button("Cancel") { actions.plusCancel() }.moButton(.quiet, size: .small).disabled(starting)
          Spacer(minLength: 0)
        }
        .frame(height: L.row)
      }
      .padding(L.boxPad)
      .background(RoundedRectangle(cornerRadius: L.radius, style: .continuous).fill(WidgetUI.shell))
      .overlay(RoundedRectangle(cornerRadius: L.radius, style: .continuous)
        .strokeBorder(c.bySuperagent ? PlusUI.blue : WidgetUI.cardLine, lineWidth: c.bySuperagent ? 1.5 : 1))
      .shadow(color: c.bySuperagent ? PlusUI.blue.opacity(0.35) : .clear, radius: 6)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(c.bySuperagent ? "New agent prepared by the superagent" : "New agent")
    }
  }

  /// Prompt karty: w stałej ramce, a gdy nie mieści się w miejscu wcięcia — cały w oknie przewijanym w środku karty.
  @ViewBuilder private func promptText(_ prompt: String, box: (height: CGFloat, scrolls: Bool, more: Bool)) -> some View {
    let text = Text(verbatim: prompt).font(WidgetUI.sans(L.textSize)).foregroundStyle(WidgetUI.tx)
      .lineSpacing(L.spacing)
      .textSelection(.enabled)
    if box.scrolls {
      ScrollView(.vertical) {
        text.fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
      .scrollIndicators(.visible)
      .frame(height: box.height)
      .accessibilityLabel("Prompt")
    } else {
      text.lineLimit(box.more ? WidgetPlusLayout.promptLines : nil)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: box.height, alignment: .topLeading)
    }
  }

  private func note(_ s: String, inset: CGFloat, tone: Color = WidgetUI.dim) -> some View {
    let w = L.inner(width)
    let n = min(3, L.lines(s, size: L.textSize, width: w - inset))
    return Text(verbatim: s).font(WidgetUI.sans(L.textSize)).foregroundStyle(tone)
      .lineSpacing(L.spacing).lineLimit(3)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .frame(height: CGFloat(n) * L.lineHeight(L.textSize) + L.gap / 2, alignment: .topLeading)
  }
}

/// Pole wyboru „Add context from my other agents”: znacznik 14 pt (zaznaczony = niebieski z ptaszkiem) i napis; klik
/// w znacznik albo w napis przełącza. Niczego nie uruchamia.
struct PlusAssistCheck: View {
  let on: Bool
  let action: () -> Void

  var body: some View {
    HStack(spacing: 7) {
      ZStack {
        if on {
          RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(PlusUI.blue)
          PlusCheckMark().stroke(Color.white, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            .frame(width: 8, height: 6)
        } else {
          RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(WidgetUI.dim, lineWidth: 1.2)
        }
      }
      .frame(width: PlusAgentLayout.checkBox, height: PlusAgentLayout.checkBox)
      Text(verbatim: WidgetPlusCopy.assist).font(WidgetUI.sans(13)).foregroundStyle(on ? WidgetUI.tx : WidgetUI.tx2)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
    .onTapGesture { action() }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(WidgetPlusCopy.assist)
    .accessibilityValue(on ? "on" : "off")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { action() }
  }
}

/// Ptaszek w zaznaczonym polu wyboru.
struct PlusCheckMark: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.midY))
    p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
    return p
  }
}

/// Pole na zadanie: do 3 linii, potem przewija; Enter = główny przycisk, Esc = Cancel. Fokus od razu po pokazaniu.
struct PlusField: View {
  let text: String
  let lines: Int
  let actions: WidgetActions
  /// Przykładowe zdanie z „Show me”: fokus od razu i całe zaznaczone, więc pisanie je zastępuje.
  var selectAll = false
  @FocusState private var focused: Bool
  /// Okno, w którym stoi pole: zaznaczenie idzie wyłącznie do edytora tego okna, nigdy do przypadkowego okna aplikacji.
  @State private var host = PlusFieldHost()

  var body: some View {
    TextField("", text: Binding(get: { text }, set: { actions.plusType($0) }),
              prompt: Text(verbatim: WidgetPlusCopy.placeholder).foregroundColor(WidgetUI.dim), axis: .vertical)
      .textFieldStyle(.plain)
      .font(WidgetUI.sans(PlusAgentLayout.fieldSize))
      .foregroundStyle(WidgetUI.tx)
      .lineSpacing(PlusAgentLayout.spacing)
      .lineLimit(1...WidgetPlusLayout.fieldLines)
      .focused($focused)
      .onSubmit { actions.plusSubmit() }
      .onExitCommand { actions.plusCancel() }
      .padding(.horizontal, PlusAgentLayout.boxPad)
      .padding(.vertical, PlusAgentLayout.fieldPadV)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(RoundedRectangle(cornerRadius: PlusAgentLayout.radius, style: .continuous).fill(WidgetUI.command))
      .overlay(RoundedRectangle(cornerRadius: PlusAgentLayout.radius, style: .continuous)
        .strokeBorder(focused ? WidgetUI.tx2.opacity(0.5) : WidgetUI.cardLine, lineWidth: 1))
      .accessibilityLabel(WidgetPlusCopy.placeholder)
      .background(PlusFieldWindowReader(host: host))
      // Fokus od razu tylko w pustym polu: po „Edit” klik stawia kursor, a pierwszy klawisz nie zastępuje całej treści.
      .onAppear {
        guard text.isEmpty || selectAll else { return }
        DispatchQueue.main.async {
          focused = true
          if selectAll { DispatchQueue.main.async { host.selectAll() } }
        }
      }
  }
}

/// Okno pola „+” (słabe odwołanie). Zaznaczenie trafia tylko w edytor tekstu, który jest pierwszym odbiorcą tego okna;
/// gdy okna nie ma albo fokus jest gdzie indziej, nic się nie dzieje.
final class PlusFieldHost {
  weak var window: NSWindow?

  @discardableResult
  func selectAll() -> Bool {
    guard let w = window, let editor = w.firstResponder as? NSTextView else { return false }
    editor.selectAll(nil)
    return true
  }
}

/// Pusty widok, który podaje `PlusFieldHost` okno pola.
struct PlusFieldWindowReader: NSViewRepresentable {
  let host: PlusFieldHost

  func makeNSView(context: Context) -> NSView {
    let v = WindowProbeView()
    v.host = host
    return v
  }

  func updateNSView(_ v: NSView, context: Context) {
    (v as? WindowProbeView)?.host = host
    host.window = v.window
  }

  final class WindowProbeView: NSView {
    weak var host: PlusFieldHost?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      host?.window = window
    }
  }
}

/// Mały daszek w dół przy wyborze (folder, narzędzie).
struct ChevronDown: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.minY))
    p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
    return p
  }
}
