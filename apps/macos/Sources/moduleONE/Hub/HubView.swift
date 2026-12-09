// Okno „Set Up” w jednej kolumnie 360 pt (kadr B8, wersja A): bez trzech przycisków okna, `esc` w lewym górnym rogu
// (na liście zamyka, głębiej wraca), wysokość z treści do `WindowTokens.maxHeight`, wiersze 22 pt z jedną wartością po
// prawej, pomoc wiersza z fokusem wprost pod nim, jedna linia klawiszy. Ekrany: lista kroków → krok (`HubScreen` z MOCore
// ułożony w kolumnie przez `HubLines.parts`) → w kroku Learn wybór „Delete everything…”. Krok Connect (`ConnectScreen`)
// układa `HubConnectLines` w tę samą kolumnę, ze stałą stopką (co zmieni zapis, pełne ścieżki) nad linią klawiszy;
// „show changes” to ekran kolumny. Logika, wiersze i gesty: `MOCore/Hub/HubNav.swift`, `HubConnect.swift`; stan okna:
// `HubWindowHost`.
import Combine
import MOCore
import SwiftUI

struct HubModel: Equatable {
  var rows: [HubStepRow]
  var selected: HubStepID
  var screen: HubScreen?
  var connect: ConnectScreen?
  /// Zdanie o błędzie zapisu w kroku (zostaje widoczne do udanego zapisu).
  var problem: String?
  /// Krok Learn stoi na wyborze projektów.
  var learnProjects = false
}

/// Stan okna: nawigacja, wybór usuwania i wykonanie skutków przez kontroler.
final class HubWindowHost: ObservableObject {
  let controller: HubController
  @Published var nav = HubNav()
  @Published private(set) var delete: LearnDelete?
  /// „show changes”: wiersz zmian u góry widoku (↑↓ przewijają po kilka wierszy).
  @Published var diffTop = 0
  private var deleteDone: ((LearnDelete.Outcome) -> Void)?
  /// Zamknięcie okna (ustawia okno).
  var close: () -> Void = {}
  private var subs: [AnyCancellable] = []

  init(controller: HubController) {
    self.controller = controller
    for p in [controller.objectWillChange.eraseToAnyPublisher(), controller.connect.objectWillChange.eraseToAnyPublisher()] {
      subs.append(p.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } })
    }
    controller.presentDelete = { [weak self] m, done in self?.openDelete(m, done) }
  }

  var model: HubModel {
    var m = controller.model
    if m.selected == .connect { m.connect = controller.connectScreen(controller.connect.screen) }
    return m
  }

  /// Krok Connect ułożony w kolumnie (nil poza nim).
  var connectLayout: HubConnectLayout? {
    guard model.selected == .connect, let c = model.connect else { return nil }
    return HubConnectLines.layout(c)
  }

  var parts: [HubPart] {
    guard nav.screen == .step else { return [] }
    if model.selected == .connect { return connectLayout?.parts ?? [] }
    guard let s = model.screen else { return [] }
    return model.selected == .whatsNew ? HubLines.textUnder(HubLines.parts(s)) : HubLines.parts(s)
  }

  /// Stała stopka kroku Connect (poza przewijaniem, nad linią klawiszy).
  var footer: [String] { nav.screen == .step ? connectLayout?.footer ?? [] : [] }

  var lines: [HubLine] {
    switch nav.screen {
    case .list: return HubLines.list(model.rows).map(\.line)
    case .step: return HubLines.lines(parts)
    case .delete:
      guard let d = delete else { return [] }
      return d.rows.enumerated().map { i, r in
        HubLine(id: "d:\(i)", kind: .deleteRow(i), label: r.label, value: r.value, tone: r.value == "delete" ? .text : .value, help: "")
      }
    case .diff: return []
    }
  }

  /// Wiersz, na którym stoi fokus, gdy zapamiętanego już nie ma: na liście bieżący krok, w kroku akcja główna.
  var fallback: String? {
    switch nav.screen {
    case .list: return HubLines.listID(model.selected)
    case .step:
      switch model.selected {
      case .connect: return connectLayout?.primaryID
      // What's new zaczyna od góry: pierwsza nowość (także wiersz o raportach użycia) na ekranie po wejściu.
      case .whatsNew: return lines.first?.id
      default: return model.screen.flatMap(HubLines.primaryID)
      }
    case .delete: return delete.map { "d:\($0.focus)" }
    case .diff: return nil
    }
  }

  func focused() -> HubLine? { nav.focused(in: lines, fallback: fallback) }

  var keyLine: GlaukaKeyLine {
    switch nav.screen {
    case .delete:
      guard let d = delete else { return GlaukaKeyLine([]) }
      // `esc` stoi w nagłówku okna.
      return GlaukaKeyLine(d.keys.left.filter { $0.key != "esc" }, d.keys.right)
    case .diff: return GlaukaKeyLine([.init("↑↓", "scroll"), .init("↵", "back")])
    default: return HubKeys.line(nav: nav, lines: lines, fallback: fallback, mainWrite: mainWrite)
    }
  }

  var header: WindowHeader {
    let name = HubWindowText.windowName
    let m = model
    switch nav.screen {
    case .list:
      let core = m.rows.filter { HubStepID.core.contains($0.id) }
      return WindowHeader(path: [name], value: "\(core.filter { $0.mark == .done }.count) of \(core.count) done")
    case .step:
      var path = [name, HubWindowText.lower(m.selected.title)]
      if m.learnProjects { path.append("projects") }
      return WindowHeader(path: path, value: m.screen?.badge.map(HubWindowText.lower) ?? "")
    case .delete:
      return WindowHeader(path: [name, HubWindowText.lower(HubStepID.learn.title), "delete"])
    case .diff:
      return WindowHeader(path: [name, HubWindowText.lower(HubStepID.connect.title), "changes"])
    }
  }

  /// Zmiany w plikach z podglądu, wiersz po wierszu.
  var diffLines: [String] { (model.connect?.diff ?? "").components(separatedBy: "\n") }

  /// Główna zmiana na Macu kroku Connect (⌘↵ także bez fokusu na niej).
  var mainWrite: HubLine? { nav.screen == .step ? connectLayout?.mainWrite : nil }

  // MARK: gesty

  /// Klawisz z okna. true = obsłużony (nie idzie dalej do widoków).
  @discardableResult
  func key(_ k: HubKey, isRepeat: Bool) -> Bool {
    if nav.screen == .delete { return deleteKey(k, isRepeat: isRepeat) }
    if nav.screen == .diff {
      switch k {
      case .commandW: perform(.close)
      case .escape, .enter: if !isRepeat { nav.screen = .step }
      case .up: diffTop = max(0, diffTop - 8)
      case .down: diffTop = min(max(0, diffLines.count - 1), diffTop + 8)
      default: break
      }
      return k != .other
    }
    var n = nav
    let fx = HubKeys.route(k, isRepeat: isRepeat, nav: &n, lines: lines, fallback: fallback, projects: model.learnProjects,
                           mainWrite: mainWrite)
    if n != nav { nav = n }
    if let fx { perform(fx) }
    return k != .other
  }

  private func deleteKey(_ k: HubKey, isRepeat: Bool) -> Bool {
    guard var d = delete else { return false }
    if k == .commandW { perform(.close); return true }
    let mapped: LearnDelete.Key
    switch k {
    case .up: mapped = .up
    case .down: mapped = .down
    case .space: mapped = .space
    case .enter: mapped = .enter
    case .escape: mapped = .escape
    case .commandDelete: mapped = .commandDelete
    case .tab: return true
    default: return false
    }
    let out = d.key(mapped, isRepeat: isRepeat)
    delete = d
    finishDelete(out)
    return true
  }

  /// Klik w wiersz: na liście otwiera od razu; w kroku pierwszy klik stawia fokus (pomoc z pełną treścią widać przed
  /// gestem), klik w wiersz z fokusem robi to, co Enter (a na wierszu zgody i usunięcia to, co ⌘↵ i ⌘⌫).
  func tap(_ l: HubLine) {
    if case let .deleteRow(i) = l.kind, var d = delete { d.toggle(i); delete = d; return }
    // Zgoda i usunięcie: klik zatwierdza tylko wiersz, na który człowiek sam postawił fokus (klikiem albo ↑↓); fokus
    // domyślny po wejściu w krok to za mało.
    let isFocused = l.needsDeliberate ? nav.focus == l.id : focused()?.id == l.id
    if nav.screen != .list && !isFocused { nav.focus = l.id; return }
    nav.focus = l.id
    if let fx = HubKeys.activate(l, click: true) { perform(fx) }
  }

  /// Klik w pozycję linii klawiszy.
  func tapKey(_ k: GlaukaSurface.Key) {
    switch k.key {
    case "↑↓": key(.down, isRepeat: false)
    case "↵": key(.enter, isRepeat: false)
    case "esc": key(.escape, isRepeat: false)
    case "space": key(.space, isRepeat: false)
    case "⌘↵": key(.commandEnter, isRepeat: false)
    case "⌘⌫":
      if nav.screen == .delete, let d = delete { finishDelete(d.confirm()) } else { key(.commandDelete, isRepeat: false) }
    default: break
    }
  }

  func escape() { key(.escape, isRepeat: false) }

  /// Klik w nazwę nadrzędną w nagłówku: 0 = lista, 1 = krok.
  func path(_ i: Int) {
    if nav.screen == .diff { nav.screen = .step; if i == 0 { nav.backToList() }; return }
    if i == 0 {
      if nav.screen == .delete { finishDelete(.cancel) }
      if model.learnProjects { controller.perform(.projectsDone) }
      nav.backToList()
    } else {
      if nav.screen == .delete { finishDelete(.cancel) } else if model.learnProjects { controller.perform(.projectsDone) }
    }
  }

  func perform(_ fx: HubWindowEffect) {
    switch fx {
    case .close: close()
    case let .open(s):
      controller.select(s)
      nav.openStep(focus: nil)
    case .back: nav.backToList()
    case let .perform(a): controller.perform(a)
    case let .connect(e): controller.connectPerform(e)
    case .showDiff: diffTop = 0; nav.screen = .diff
    case let .copy(t): controller.connect.copy(t)
    }
  }

  /// Okno otwarte na kroku (z menu, po pierwszym uruchomieniu, „Learning how you work”).
  func showStep() {
    if nav.screen == .delete { finishDelete(.cancel) }
    nav.listFocus = HubLines.listID(controller.model.selected)
    nav.screen = .step
    nav.focus = nil
  }

  // MARK: „Delete everything…”

  private func openDelete(_ m: LearnDelete, _ done: @escaping (LearnDelete.Outcome) -> Void) {
    delete = m
    deleteDone = done
    nav.screen = .delete
  }

  private func finishDelete(_ out: LearnDelete.Outcome) {
    guard out != .none else { return }
    let done = deleteDone
    deleteDone = nil
    delete = nil
    nav.screen = .step
    done?(out)
  }
}

// MARK: widok

/// Korzeń okna: kolumna z marginesem na cień.
struct HubWindowRoot: View {
  @ObservedObject var host: HubWindowHost
  var body: some View { HubWindowView(host: host).padding(WindowTokens.frameMargin) }
}

struct HubWindowView: View {
  @ObservedObject var host: HubWindowHost
  @State private var contentHeight: CGFloat = 0
  /// Wysokość stałej stopki kroku Connect: o tyle niższa jest przewijana treść (kolumna zostaje w pułapie).
  @State private var footerHeight: CGFloat = 0

  /// Pułap treści między nagłówkiem a linią klawiszy.
  private var cap: CGFloat {
    WindowTokens.maxHeight - WindowTokens.insetTop - WindowTokens.insetBottom - WindowTokens.rowHeight
      - SurfaceTokens.titleGap - WindowTokens.keyLineTop - WindowTokens.keyLineHeight - footerHeight
  }

  var body: some View {
    let lines = host.lines
    let focus = host.focused()?.id
    VStack(alignment: .leading, spacing: 0) {
      WindowHeaderRow(header: host.header, esc: { _ in host.escape() }, path: { i in host.path(i) })
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: contentHeight > cap) {
          content(lines, focus: focus)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { g in Color.clear.preference(key: HubContentHeight.self, value: g.size.height) })
        }
        .frame(height: min(max(contentHeight, 1), cap))
        .onPreferenceChange(HubContentHeight.self) { contentHeight = $0 }
        .onChange(of: scrollKey(focus)) { _, _ in
          // Wiersz z fokusem i jego pomoc w widoku (pomoc zgody ma być widoczna razem z wierszem), także po wejściu
          // w krok, gdy fokus stoi na akcji głównej.
          guard let f = focus else { return }
          // Z pomocą: wiersz u góry, cała pomoc pod nim (pełna treść zgody na ekranie razem z wierszem).
          let withHelp = !(lines.first { $0.id == f }?.help.isEmpty ?? true)
          DispatchQueue.main.async { if withHelp { proxy.scrollTo(f, anchor: .top) } else { proxy.scrollTo(f) } }
        }
        .onChange(of: footerHeight) { _, _ in
          // Stopka urosła albo zmalała (np. zdanie podglądu po odpowiedzi usługi): przewijana treść zmienia wysokość,
          // więc wiersz z fokusem wraca w widok w całości i nie stoi ucięty tuż nad stopką.
          guard let f = focus else { return }
          DispatchQueue.main.async { proxy.scrollTo(f) }
        }
        .onChange(of: host.diffTop) { _, n in
          DispatchQueue.main.async { proxy.scrollTo("diff:\(n)", anchor: .top) }
        }
        .onChange(of: host.model.problem) { _, p in
          // Zdanie o błędzie zapisu ma być na ekranie, gdy się pojawi.
          if p != nil { DispatchQueue.main.async { proxy.scrollTo("problem") } }
        }
      }
      .padding(.top, SurfaceTokens.titleGap)
      // Stała stopka: co zmieni zapis (pełne ścieżki plików), widoczna przy każdym fokusie, nigdy ucięta.
      VStack(alignment: .leading, spacing: 0) {
        let f = host.footer
        if !f.isEmpty {
          ForEach(Array(f.enumerated()), id: \.offset) { _, t in paragraph(t, SurfaceUI.value).textSelection(.enabled) }
            .padding(.top, SurfaceTokens.partGap)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .background(GeometryReader { g in Color.clear.preference(key: HubFooterHeight.self, value: g.size.height) })
      .onPreferenceChange(HubFooterHeight.self) { footerHeight = $0 }
      SurfaceKeyLine(line: SurfaceYield.keyLine(host.keyLine, width: WindowTokens.column), singleGap: true) { k in host.tapKey(k) }
        .padding(.top, WindowTokens.keyLineTop)
    }
    .windowChrome()
    .font(SurfaceUI.body())
  }

  /// Zmiana ekranu, kroku, fokusu albo zestawu wierszy (odpowiedź usługi) przewija do wiersza z fokusem.
  private func scrollKey(_ focus: String?) -> String {
    "\(host.nav.screen)|\(host.model.selected.rawValue)|\(host.model.learnProjects)|\(focus ?? "")|"
      + host.lines.map(\.id).joined(separator: ",")
  }

  @ViewBuilder private func content(_ lines: [HubLine], focus: String?) -> some View {
    switch host.nav.screen {
    case .list:
      VStack(alignment: .leading, spacing: 0) {
        ForEach(HubLines.list(host.model.rows), id: \.line.id) { e in
          row(e.line, focus: focus).padding(.top, e.groupStart ? SurfaceTokens.partGap : 0)
          help(e.line, focus: focus)
        }
      }
    case .step:
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(host.parts.enumerated()), id: \.offset) { _, p in part(p, focus: focus) }
        if let p = host.model.problem {
          SurfaceSignRow(sign: "!", text: p, tone: SurfaceUI.text, signTone: SurfaceUI.failed, signWeight: .bold)
            .padding(.top, SurfaceTokens.partGap)
            .id("problem")
        }
      }
    case .diff:
      // Zmiany w plikach z podglądu, w całości (kopiowalne).
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(host.diffLines.enumerated()), id: \.offset) { i, l in
          Text(verbatim: l).foregroundStyle(SurfaceUI.value).lineSpacing(SurfaceUI.bodyLineSpacing)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).id("diff:\(i)")
        }
      }
      .padding(.leading, SurfaceTokens.signColumn)
    case .delete:
      VStack(alignment: .leading, spacing: 0) {
        ForEach(lines) { l in row(l, focus: focus) }
        if let d = host.delete {
          Text(verbatim: d.help).foregroundStyle(SurfaceUI.value).lineSpacing(SurfaceUI.bodyLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, SurfaceTokens.signColumn).padding(.top, SurfaceTokens.partGap)
        }
      }
    }
  }

  @ViewBuilder private func part(_ p: HubPart, focus: String?) -> some View {
    switch p {
    case let .title(t, owl):
      HStack(alignment: .center, spacing: SurfaceTokens.dotToName) {
        if owl { GlaukaAdvisorHead(advisor: .host, size: SurfaceTokens.bodyLeading * 2) }
        Text(verbatim: t).fontWeight(.semibold).foregroundStyle(SurfaceUI.text).lineSpacing(SurfaceUI.bodyLineSpacing)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.leading, SurfaceTokens.signColumn)
    case let .lead(t):
      paragraph(t, SurfaceUI.value)
    case let .fact(label, value, sub):
      // Etykieta w kolumnie etykiet, gdy się w niej mieści; dłuższa stoi nad wartością. Wartość w całości.
      let inline = CGFloat(label.count) * SurfaceTokens.charWidth <= SurfaceTokens.labelCol - SurfaceTokens.signColumn - SurfaceTokens.dotToName
      let v = VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: value).foregroundStyle(SurfaceUI.text)
        if let s = sub { Text(verbatim: s).foregroundStyle(SurfaceUI.muted) }
      }
      .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      Group {
        if inline {
          HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
              .frame(width: SurfaceTokens.labelCol - SurfaceTokens.signColumn, alignment: .leading)
            v
          }
        } else {
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
            v
          }
        }
      }
      .padding(.leading, SurfaceTokens.signColumn)
      .padding(.vertical, SurfaceTokens.titleGap)
    case let .item(it):
      item(it)
    case let .line(l):
      row(l, focus: focus)
      help(l, focus: focus)
    case let .note(t):
      paragraph(t, SurfaceUI.muted)
    case let .sign(s, t, tone):
      SurfaceSignRow(sign: s, text: t, tone: SurfaceUI.text, signTone: color(tone), signWeight: s == "!" ? .bold : .regular)
    case let .progress(label, _, _):
      SurfaceSignRow(sign: "…", text: label, tone: SurfaceUI.text, signTone: SurfaceUI.value)
    case let .drum(list):
      HubDrumThumb(advisors: list).padding(.leading, SurfaceTokens.signColumn)
    case let .boxTitle(title, text):
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: title).fontWeight(.semibold).foregroundStyle(SurfaceUI.text)
        Text(verbatim: text).foregroundStyle(SurfaceUI.value)
      }
      .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      .padding(.leading, SurfaceTokens.signColumn)
    case let .example(label, text):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
          .frame(width: SurfaceTokens.labelCol - SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: text).foregroundStyle(SurfaceUI.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
      .padding(.leading, SurfaceTokens.signColumn)
    case .gap:
      Color.clear.frame(height: SurfaceTokens.partGap)
    }
  }

  private func paragraph(_ t: String, _ c: Color) -> some View {
    Text(verbatim: t).foregroundStyle(c).lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      .padding(.leading, SurfaceTokens.signColumn)
  }

  /// Wiersz bez gestu (fakt z listy): znak stanu albo portret w kolumnie znaku, nazwa, wartość po prawej, opis pod nią.
  private func item(_ it: HubItem) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Group {
        if let n = it.number {
          Text(verbatim: "\(n)").foregroundStyle(SurfaceUI.muted)
        } else if let m = it.mark {
          Text(verbatim: Self.sign(m)).foregroundStyle(m == .attention ? SurfaceUI.waiting : SurfaceUI.value)
        } else {
          Text(verbatim: "·").foregroundStyle(SurfaceUI.muted)
        }
      }
      .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(verbatim: it.title).fontWeight(it.weight == .semibold ? .semibold : .regular).foregroundStyle(SurfaceUI.text)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: SurfaceTokens.dotToName)
          if let t = it.trailing { Text(verbatim: t).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize() }
        }
        if let t = it.text { Text(verbatim: t).foregroundStyle(SurfaceUI.muted).fixedSize(horizontal: false, vertical: true) }
        if let t = it.tag { Text(verbatim: t).foregroundStyle(SurfaceUI.muted) }
      }
      .lineSpacing(SurfaceUI.bodyLineSpacing)
    }
    .opacity(it.dimmed ? 0.5 : 1)
    .padding(.vertical, (WindowTokens.rowHeight - SurfaceTokens.bodyLeading) / 2)
  }

  static func sign(_ m: HubMark) -> String {
    switch m {
    case .todo, .off: return "·"
    case .progress: return "…"
    case .done: return "✓"
    case .skipped: return "–"
    case .attention: return "!"
    case .new: return "•"
    }
  }

  /// Wiersz 22 pt: (portret) nazwa, wartość po prawej; z fokusem jedyne wypełnienie.
  private func row(_ l: HubLine, focus: String?) -> some View {
    let on = focus == l.id
    return Button { host.tap(l) } label: {
      HStack(spacing: 0) {
        if let a = l.advisor {
          GlaukaAdvisorHead(advisor: a, size: GalleryFigure.rowWidth)
            .frame(width: GalleryFigure.rowWidth + SurfaceTokens.dotToName, height: WindowTokens.rowHeight, alignment: .leading)
        } else if let m = l.mark {
          Text(verbatim: Self.sign(m)).foregroundStyle(m == .attention ? SurfaceUI.waiting : SurfaceUI.value)
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
        } else {
          Color.clear.frame(width: SurfaceTokens.signColumn)
        }
        Text(verbatim: l.label).foregroundStyle(l.enabled ? SurfaceUI.text : SurfaceUI.muted).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: l.value).foregroundStyle(color(l.tone)).lineLimit(1).fixedSize()
      }
      .font(SurfaceUI.body())
      .frame(height: WindowTokens.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
          .fill(on ? SurfaceUI.highlight : Color.clear)
          .padding(.horizontal, -WindowTokens.focusOutset))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .id(l.id)
  }

  /// Pomoc wiersza z fokusem, wprost pod nim, w całości (przy zgodzie: wszystko, co zgoda wpuszcza).
  @ViewBuilder private func help(_ l: HubLine, focus: String?) -> some View {
    if focus == l.id, !l.help.isEmpty {
      Text(verbatim: l.help).foregroundStyle(SurfaceUI.value)
        .lineSpacing(SurfaceUI.bodyLineSpacing)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .padding(.leading, l.advisor != nil ? GalleryFigure.rowWidth + SurfaceTokens.dotToName : SurfaceTokens.signColumn)
        .padding(.vertical, SurfaceTokens.titleGap)
        .id("help:" + l.id)
    }
  }

  private func color(_ t: HubTone) -> Color {
    switch t {
    case .value: return SurfaceUI.value
    case .muted: return SurfaceUI.muted
    case .waiting: return SurfaceUI.waiting
    case .failed: return SurfaceUI.failed
    case .text: return SurfaceUI.text
    }
  }
}

private struct HubFooterHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct HubContentHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Nieruchoma miniatura bębna 96 pt: ten sam widok co na pulpicie, Glauka u góry, bez ruchu i akcji.
struct HubDrumThumb: View {
  let advisors: [Advisor]

  var body: some View {
    let L = GlaukaCylinderLayout.self
    let k = 96 / L.dial
    let map = Dictionary(uniqueKeysWithValues: ([Advisor.host] + advisors).map { ($0.id, $0) })
    // Sama tarcza (bez plakietki z nazwą nad nią): dolne `dial + 4` pt ramki bębna, przeskalowane do 96 pt.
    GlaukaCylinderView(cylinder: GlaukaCylinder(ids: [Advisor.hostId] + advisors.map(\.id)), advisors: map)
      .allowsHitTesting(false)
      .scaleEffect(k, anchor: .bottomLeading)
      .frame(width: L.size.width * k, height: L.size.height * k, alignment: .bottomLeading)
      .frame(width: L.size.width * k, height: (L.dial + 4) * k, alignment: .bottom)
      .clipped()
  }
}
