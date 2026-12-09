// Zakładka Work okna Agent Gallery: lista zakończonej pracy (znak wyniku, temat, projekt, data), wpis, usuwanie w dwóch
// krokach w tej samej kolumnie (zakres, potwierdzenie) i stan pusty. Jedna kolumna 360 pt, JetBrains Mono 12/17, wartości
// z `SurfaceTokens`, bez ramek w środku: jedyne wypełnienie to wiersz z fokusem. Do przebudowy okna kolumna stoi w lewym
// górnym rogu treści zakładki (28 pt od lewej, 18 pt od góry), a wiersz zakładek niesie stary nagłówek okna.
// Logika, teksty i gesty: `MOCore/Glauka/GalleryWorkModel.swift`.
//
// Wpisy pochodzą z transkryptów agentów: każdy tekst idzie przez `Text(verbatim:)` (bez Markdownu, odnośników i wykrywania
// adresów). Usuwa tylko `⌘⌫` (bez powtórzenia przytrzymanego klawisza) albo klik w czerwone słowa potwierdzenia.
import AppKit
import MOCore
import SwiftUI

struct GalleryWorkActions {
  /// Klawisz z flagą powtórzenia (`KeyPress.phase == .repeat`).
  var key: (WorkKey, Bool) -> Void = { _, _ in }
  /// Klik w wiersz listy (fokus i otwarcie wpisu).
  var open: (Int) -> Void = { _ in }
  var filter: (String?) -> Void = { _ in }
  /// Klik w wiersz zakresu (wybór zakresu).
  var scope: (Int) -> Void = { _ in }
  /// Klik w czerwone słowa potwierdzenia.
  var confirm: () -> Void = {}
  /// Klik w `delete…` na liście albo we wpisie.
  var askDelete: () -> Void = {}
  var retry: () -> Void = {}
}

struct GalleryWorkView: View {
  let model: GalleryWorkModel
  var actions = GalleryWorkActions()
  var now: Double = Date().timeIntervalSince1970 * 1000
  var width: CGFloat = SurfaceTokens.width
  /// Sama kolumna, bez miejsca w oknie (uprząż kadrów).
  var bare = false
  /// Treść w kolumnie okna Agent Gallery: bez własnego tła, wnętrza i klawiatury (klawisze daje okno), bez wierszy
  /// tytułu (drogę niesie nagłówek okna) i bez linii klawiszy (rysuje ją okno).
  var inWindow = false
  @FocusState private var keyboard: Bool

  /// Najwięcej wierszy listy bez przewijania.
  static let rowsShown = 12

  var body: some View {
    if inWindow {
      VStack(alignment: .leading, spacing: 0) { screen }
    } else if bare {
      column
    } else {
      ScrollView(.vertical) {
        column
          .padding(.leading, 28).padding(.top, 18).padding(.bottom, 18)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
  }

  @ViewBuilder private var screen: some View {
    switch model.screen {
    case .list: list
    case let .entry(id): if let e = model.entry(id) { entry(e) } else { list }
    case .scope: scope
    case let .confirm(s): confirm(s)
    }
  }

  private var column: some View {
    VStack(alignment: .leading, spacing: 0) {
      screen
      SurfaceKeyLine(line: SurfaceYield.keyLine(model.keys, width: width), singleGap: true) { k in tapKey(k) }
        .padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(SurfaceUI.insets)
    .frame(width: width, alignment: .leading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill))
    .focusable()
    .focusEffectDisabled()
    .focused($keyboard)
    .onAppear { keyboard = true }
    .onKeyPress(phases: [.down, .repeat]) { k in
      let key = Self.key(k)
      guard key != .other else { return .ignored }
      actions.key(key, k.phase == .repeat)
      return .handled
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Work history")
  }

  static func key(_ k: KeyPress) -> WorkKey {
    let cmd = k.modifiers.contains(.command)
    switch k.key {
    case .upArrow: return .up
    case .downArrow: return .down
    case .leftArrow: return .left
    case .rightArrow: return .right
    case .return: return .enter
    case .space: return .space
    case .escape: return .escape
    case .delete, .deleteForward: return cmd ? .commandDelete : .other
    default: return cmd && k.characters.lowercased() == "r" ? .commandR : .other
    }
  }

  private func tapKey(_ k: GlaukaSurface.Key) {
    switch k.key {
    case "⌘⌫":
      if case .confirm = model.screen { actions.confirm() } else { actions.askDelete() }
    case "↵": actions.key(.enter, false)
    case "esc": actions.key(.escape, false)
    case "⌘R": actions.key(.commandR, false)
    case "←→": actions.key(.right, false)
    case "↑↓": actions.key(.down, false)
    default: break
    }
  }

  // MARK: lista

  @ViewBuilder private var list: some View {
    if !model.loaded {
      SurfaceSignRow(sign: "·", text: model.failure ?? "Asking the background service…", tone: SurfaceUI.value, signTone: SurfaceUI.value)
      if model.failure != nil {
        Button { actions.retry() } label: { Text(verbatim: "Try again").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text) }
          .buttonStyle(.plain).padding(.leading, SurfaceTokens.signColumn).padding(.top, SurfaceTokens.partGap)
      }
    } else if model.isEmpty {
      SurfaceSignRow(sign: "·", text: "No finished work yet. When an agent ends, Glauka files what it did here: the goal, the result and the project. Sessions shorter than two turns are skipped.",
                     tone: SurfaceUI.value, signTone: SurfaceUI.value)
      if let d = model.deleted { deletedRow(d) }
    } else {
      filterRow
      rows.padding(.top, SurfaceTokens.titleGap)
      if let d = model.deleted { deletedRow(d) }
      if let e = model.focused { help(e).padding(.top, SurfaceTokens.partGap) }
      if let f = model.failure {
        SurfaceSignRow(sign: "?", text: f, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold).padding(.top, SurfaceTokens.partGap)
      }
    }
  }

  private func deletedRow(_ text: String) -> some View {
    SurfaceSignRow(sign: "✓", text: text, tone: SurfaceUI.confirmation, signTone: SurfaceUI.confirmation).padding(.top, SurfaceTokens.partGap)
  }

  private var filterRow: some View {
    let fw = model.filterWords()
    return HStack(spacing: 10) {
      ForEach(Array(fw.words.enumerated()), id: \.offset) { _, w in
        let on = w.slug == model.filter
        Button { actions.filter(w.slug) } label: {
          Text(verbatim: w.title).font(SurfaceUI.body(on ? .semibold : .regular)).foregroundStyle(on ? SurfaceUI.text : SurfaceUI.value).lineLimit(1).fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
      if fw.overflow > 0 { Text(verbatim: "+\(fw.overflow)").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).fixedSize() }
      Spacer(minLength: 8)
      // W oknie galerii liczbę niesie nagłówek okna.
      if !inWindow { Text(verbatim: model.countLabel).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1).fixedSize() }
    }
    .frame(height: SurfaceTokens.bodyLeading)
  }

  @ViewBuilder private var rows: some View {
    let items = Array(model.visible.enumerated())
    let content = VStack(alignment: .leading, spacing: 0) { ForEach(items, id: \.element.id) { i, e in listRow(i, e) } }
    if items.count > Self.rowsShown {
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: true) { content }
          .frame(height: CGFloat(Self.rowsShown) * SurfaceTokens.rowHeight)
          .onChange(of: model.focus) { _, f in proxy.scrollTo(model.visible.indices.contains(f) ? model.visible[f].id : nil) }
      }
    } else {
      content
    }
  }

  private func listRow(_ i: Int, _ e: WorkEntryInfo) -> some View {
    let r = model.row(e, nowMs: now, width: width)
    let on = i == model.focus
    return Button { actions.open(i) } label: {
      HStack(spacing: 0) {
        Text(verbatim: r.sign).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).frame(width: SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: r.title).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1)
        if let p = r.project {
          Text(verbatim: p).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1).padding(.leading, SurfaceTokens.dotToName)
        }
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: r.date).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
      }
      .frame(height: SurfaceTokens.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
          .fill(on ? SurfaceUI.highlight : Color.clear)
          .padding(.horizontal, -SurfaceTokens.highlightOutset)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .id(e.id)
  }

  /// Pomoc wiersza z fokusem: cel w najwyżej dwóch wierszach, pod nim przygaszona linia z liczbami.
  private func help(_ e: WorkEntryInfo) -> some View {
    let h = GalleryWorkModel.help(e)
    return VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: h.goal).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        .lineSpacing(SurfaceUI.bodyLineSpacing).lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
      Text(verbatim: h.meta).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1).truncationMode(.tail)
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(minHeight: 3 * SurfaceTokens.bodyLeading, alignment: .topLeading)
  }

  // MARK: wpis

  @ViewBuilder private func entry(_ e: WorkEntryInfo) -> some View {
    if !inWindow { entryTitle(e) }
    entryBody(e)
  }

  private func entryTitle(_ e: WorkEntryInfo) -> some View {
    SurfaceTitleRow {
      HStack(spacing: 0) {
        Button { actions.key(.escape, false) } label: { SurfaceName(text: "work") }.buttonStyle(.plain).help("Back")
        Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        Text(verbatim: e.title).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text).lineLimit(1).truncationMode(.tail)
      }
    } trailing: {
      if let w = e.outcome.word { Text(verbatim: w).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize() }
    }
  }

  @ViewBuilder private func entryBody(_ e: WorkEntryInfo) -> some View {
    if e.factsOnly {
      SurfaceSignRow(sign: "–", text: GalleryWorkModel.factsSentence(e), tone: SurfaceUI.value, signTone: SurfaceUI.value)
        .padding(.top, SurfaceTokens.titleGap)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(GalleryWorkModel.facts(e, nowMs: now).enumerated()), id: \.offset) { _, f in
          HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: f.label).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).frame(width: SurfaceTokens.labelCol, alignment: .leading)
            Text(verbatim: f.value).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1).truncationMode(.tail)
          }
        }
      }
      .padding(.leading, SurfaceTokens.rowEdge).padding(.top, SurfaceTokens.partGap)
    } else {
      Text(verbatim: GalleryWorkModel.entryMeta(e, nowMs: now)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1).truncationMode(.tail)
        .padding(.leading, SurfaceTokens.rowEdge).padding(.top, SurfaceTokens.titleGap)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(GalleryWorkModel.entryRows(e).enumerated()), id: \.offset) { _, r in cardRow(r) }
      }
      .padding(.top, SurfaceTokens.partGap)
      Text(verbatim: GalleryWorkModel.entryNumbers(e)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1)
        .padding(.leading, SurfaceTokens.rowEdge).padding(.top, SurfaceTokens.partGap)
    }
    if let why = model.resumeBlocked[e.id] {
      SurfaceSignRow(sign: "·", text: why, tone: SurfaceUI.value, signTone: SurfaceUI.value).padding(.top, SurfaceTokens.partGap)
    }
  }

  /// Etykieta w kolumnie 36 pt (28 pt od krawędzi czerni), treść zawija się; `done` z `✓` w kolumnie 14 pt.
  private func cardRow(_ r: AgentCardSurface.Row) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: r.label).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).frame(width: SurfaceTokens.labelColShort, alignment: .leading)
      if r.items.isEmpty {
        Text(verbatim: r.text).font(SurfaceUI.body()).foregroundStyle(r.tone == .text ? SurfaceUI.text : SurfaceUI.value)
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(r.items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 0) {
              Text(verbatim: "✓").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).frame(width: SurfaceTokens.signColumn, alignment: .leading)
              Text(verbatim: item).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
                .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
    .padding(.leading, SurfaceTokens.rowEdge)
  }

  // MARK: usuwanie

  private var deleteTitle: some View {
    SurfaceTitleRow {
      HStack(spacing: 0) {
        SurfaceName(text: "work")
        Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        SurfaceName(text: "delete")
      }
    } trailing: { EmptyView() }
  }

  @ViewBuilder private var scope: some View {
    if !inWindow { deleteTitle }
    let rows = model.scopeRows()
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
        Button { actions.scope(i) } label: {
          SurfaceValueRow(label: r.label, value: r.value)
            .padding(.leading, SurfaceTokens.rowEdge)
            .background(
              RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
                .fill(i == model.scopeFocus ? SurfaceUI.highlight : Color.clear)
                .padding(.horizontal, -SurfaceTokens.highlightOutset)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.top, SurfaceTokens.titleGap)
    if rows.indices.contains(model.scopeFocus) {
      Text(verbatim: rows[model.scopeFocus].help).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, SurfaceTokens.rowEdge).padding(.top, SurfaceTokens.partGap)
        .frame(minHeight: 3 * SurfaceTokens.bodyLeading, alignment: .topLeading)
    }
  }

  @ViewBuilder private func confirm(_ s: WorkDeleteScope) -> some View {
    if !inWindow { deleteTitle }
    if let t = model.confirmText(s) {
      SurfaceSignRow(sign: "?", text: t.question, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold)
        .padding(.top, SurfaceTokens.titleGap)
      Text(verbatim: t.sentence).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, SurfaceTokens.signColumn)
    }
    if let f = model.failure {
      SurfaceSignRow(sign: "?", text: f, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold).padding(.top, SurfaceTokens.partGap)
    }
  }
}

/// Zakładka Work w oknie klasycznym Agent Gallery: filtr projektu jako słowa-przyciski, wpisy jako zwykłe wiersze
/// (znak wyniku, temat, cel do trzech wierszy, projekt i data), wpis z przyciskami „Open note”, „Resume”, „Delete…”,
/// usuwanie w dwóch krokach (zakres, pytanie z czerwonym przyciskiem). Tytuł strony i „‹ Work” rysuje okno. Te same
/// gesty i ta sama logika co kolumna (`GalleryWorkModel`); przyciski usuwania bez fokusu klawiatury, Enter i spacja
/// niczego nie usuwają. Wpisy idą przez `Text(verbatim:)`.
struct GalleryWorkClassicView: View {
  let model: GalleryWorkModel
  var actions = GalleryWorkActions()
  var now: Double = Date().timeIntervalSince1970 * 1000
  /// Wypełnienie wiersza z fokusem (tylko po strzałkach).
  var showFocus = false
  typealias T = WindowTokens.Classic

  /// Znaki na słowa filtra w kolumnie strony.
  static let filterRoom = 64

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      switch model.screen {
      case .list: list
      case let .entry(id): if let e = model.entry(id) { entry(e) } else { list }
      case .scope: scope
      case let .confirm(s): confirm(s)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Work history")
  }

  private func sentence(_ t: String, _ tone: ClassicLine.Tone = .muted) -> some View {
    ClassicLines(lines: [ClassicLine(t, tone)], font: ClassicUI.body()).padding(.top, 4)
  }

  private func button(_ word: String, _ role: MOButtonRole, color: Color? = nil, disabled: Bool = false, run: @escaping () -> Void) -> some View {
    Button(action: run) { Text(verbatim: word).foregroundStyle(color ?? ClassicUI.text) }
      .moButton(role, size: .small, arrow: false)
      .fixedSize()
      .fullOutline(role == .secondary)
      .focusable(false)
      .disabled(disabled)
  }

  private static func mark(_ e: WorkEntryInfo) -> ClassicMark? {
    if e.factsOnly { return nil }
    switch e.outcome {
    case .done: return .done
    case .partial: return .working
    case .stopped: return .off
    case .unknown: return nil
    }
  }

  // MARK: lista

  @ViewBuilder private var list: some View {
    if !model.loaded {
      sentence(model.failure ?? "Asking the background service…")
      if model.failure != nil { button("Try again", .secondary) { actions.retry() }.padding(.top, 10) }
    } else if model.isEmpty {
      sentence("No finished work yet. When an agent ends, Glauka files what it did here: the goal, the result and the project. Sessions shorter than two turns are skipped.")
      if let d = model.deleted { deletedRow(d) }
    } else {
      sentence("What your finished agents did, by project. Open an entry to read it, resume it or delete it.")
      filterRow.padding(.top, 12)
      if let d = model.deleted { deletedRow(d) }
      if let f = model.failure { sentence(f, .amber) }
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(model.visible.enumerated()), id: \.element.id) { i, e in
          if i > 0 { ClassicDivider() }
          listRow(i, e)
        }
      }
      .padding(.top, 8)
    }
  }

  private func deletedRow(_ text: String) -> some View {
    ClassicRow(mark: .done, title: text) { EmptyView() }.padding(.top, 6)
  }

  private var filterRow: some View {
    let fw = model.filterWords(room: Self.filterRoom)
    let more = model.filterOverflow(shown: fw.words)
    return HStack(spacing: 8) {
      ForEach(Array(fw.words.enumerated()), id: \.offset) { _, w in
        let on = w.slug == model.filter
        Button { actions.filter(w.slug) } label: {
          Text(verbatim: GalleryClassic.capitalized(w.title)).font(ClassicUI.body(on ? .semibold : .regular))
            .foregroundStyle(on ? ClassicUI.text : ClassicUI.sideText).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(on ? ClassicUI.sideOn : Color.clear))
            .overlay(Capsule().strokeBorder(ClassicUI.controlLine, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fullOutline()
        .focusable(false)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
      }
      if !more.isEmpty {
        Menu {
          ForEach(more, id: \.slug) { p in Button(p.name) { actions.filter(p.slug) } }
        } label: {
          Text(verbatim: "+\(more.count) more").font(ClassicUI.body()).foregroundStyle(ClassicUI.sideText)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).focusEffectDisabled().fixedSize()
      }
      Spacer(minLength: 0)
    }
  }

  private func listRow(_ i: Int, _ e: WorkEntryInfo) -> some View {
    let on = showFocus && i == model.focus
    let goal = GalleryWorkModel.help(e).goal
    return Button { actions.open(i) } label: {
      HStack(alignment: .center, spacing: T.rowGap) {
        if let m = Self.mark(e) { ClassicMarkView(mark: m) } else { Color.clear.frame(width: 20, height: 20) }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: e.title).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
            .fixedSize(horizontal: false, vertical: true)
          if goal != e.title {
            Text(verbatim: goal).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
              .lineLimit(GalleryFigure.helpLines).fixedSize(horizontal: false, vertical: true)
          }
          Text(verbatim: model.classicMeta(e, nowMs: now)).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(ClassicUI.muted)
      }
      .padding(.vertical, T.rowPad)
      .padding(.horizontal, 8)
      .background(RoundedRectangle(cornerRadius: T.sideRadius, style: .continuous).fill(on ? ClassicUI.sideOn : Color.clear))
      .padding(.horizontal, -8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .id(e.id)
  }

  // MARK: wpis

  @ViewBuilder private func entry(_ e: WorkEntryInfo) -> some View {
    if e.factsOnly {
      sentence(GalleryWorkModel.factsSentence(e))
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(GalleryWorkModel.facts(e, nowMs: now).enumerated()), id: \.offset) { _, f in
          labeled(GalleryClassic.capitalized(f.label)) {
            Text(verbatim: f.value).font(ClassicUI.body()).foregroundStyle(ClassicUI.text).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(.top, 12)
    } else {
      sentence(GalleryWorkModel.entryMeta(e, nowMs: now))
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(GalleryWorkModel.entryRows(e).enumerated()), id: \.offset) { _, r in
          labeled(GalleryClassic.capitalized(r.label)) {
            if r.items.isEmpty {
              Text(verbatim: r.text).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(r.items.enumerated()), id: \.offset) { _, item in
                  HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "✓").font(ClassicUI.body()).foregroundStyle(ClassicUI.muted)
                    Text(verbatim: item).font(ClassicUI.body()).foregroundStyle(ClassicUI.text)
                      .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                  }
                }
              }
            }
          }
        }
      }
      .padding(.top, 12)
      Text(verbatim: GalleryWorkModel.entryNumbers(e)).font(ClassicUI.help()).foregroundStyle(ClassicUI.muted).padding(.top, 10)
    }
    if let why = model.resumeBlocked[e.id] { sentence(why).padding(.top, 6) }
    HStack(spacing: 10) {
      button("Open note", .secondary, disabled: e.path.isEmpty) { actions.key(.enter, false) }
      button("Resume", .secondary, disabled: !model.canResume(e)) { actions.key(.commandR, false) }
      Spacer(minLength: 0)
      button("Delete…", .quiet, color: ClassicUI.red) { actions.askDelete() }
    }
    .padding(.top, 16)
  }

  private func labeled<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: T.rowGap) {
      Text(verbatim: label).font(ClassicUI.body()).foregroundStyle(ClassicUI.muted).frame(width: 64, alignment: .leading)
      c().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  // MARK: usuwanie

  @ViewBuilder private var scope: some View {
    sentence("Choose what to delete. You confirm on the next step.")
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(model.scopeRows().enumerated()), id: \.offset) { i, r in
        if i > 0 { ClassicDivider() }
        let on = showFocus && i == model.scopeFocus
        ClassicRow(title: GalleryClassic.capitalized(r.label), lines: [ClassicLine(r.value, .text), ClassicLine(r.help)]) {
          button("Choose", .secondary) { actions.scope(i) }
        }
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: T.sideRadius, style: .continuous).fill(on ? ClassicUI.sideOn : Color.clear))
        .padding(.horizontal, -8)
      }
    }
    .padding(.top, 8)
    button("Cancel", .quiet) { actions.key(.escape, false) }.padding(.top, 10)
  }

  @ViewBuilder private func confirm(_ s: WorkDeleteScope) -> some View {
    if let t = model.confirmText(s) {
      ClassicRow(mark: .attention, title: t.question, lines: [ClassicLine(t.sentence)]) { EmptyView() }.padding(.top, 4)
      HStack(spacing: 10) {
        button("Cancel", .quiet) { actions.key(.escape, false) }
        button(GalleryClassic.capitalized(t.button), .secondary, color: ClassicUI.red, disabled: model.deleting) { actions.confirm() }
        Spacer(minLength: 0)
      }
      .padding(.top, 10)
    }
    if let f = model.failure { sentence(f, .amber) }
  }
}
