// Okno przewodnika w jednej kolumnie 360 pt (B8, wersja A): czerń bez obrysu, nagłówek z `esc` w lewym górnym rogu,
// drogą `guide › krok` i licznikiem po prawej; pod nim tytuł i zdanie ekranu, scena z prawdziwym widgetem (`GuideStage`,
// w skali kolumny) albo fala testu mikrofonu, wiersze 22 pt z wartością po prawej, pomoc wiersza z fokusem (pełne
// zdania, nigdy ucięte), zdania ekranu, stała stopka (co zmieni zapis hooków) i jedna linia klawiszy. Wysokość z treści,
// najwyżej `WindowTokens.maxHeight`; dłuższa treść przewija się w kolumnie. Treść składa `GuideColumns` (czyste dane),
// klawiaturę okna robi `GuideKeys`; widok rysuje i oddaje `GuideDo` gospodarzowi. Pierwszy klik w wiersz stawia fokus
// (i pokazuje pomoc), drugi robi to, co klawisz wiersza; klik w słowo w linii klawiszy robi to samo co klawisz.
import AppKit
import Combine
import MOCore
import SwiftUI

/// Stan kolumny okna (fokus, ekran zmian, edycja pola) i wykonawca jej akcji.
final class GuideWindowHost: ObservableObject {
  let controller: OnboardingController
  /// Fokus postawiony przez człowieka na ekranie o danym znaczniku (inny ekran = fokus startowy).
  @Published private(set) var focus: (screen: String, id: String)?
  @Published private(set) var diffOpen = false
  @Published private(set) var diffTop = 0
  @Published private(set) var editing: String?
  var close: () -> Void = {}
  /// „Build your vault…” na ostatnim ekranie (nil = bez wiersza).
  var buildVault: (() -> Void)?
  private var sub: AnyCancellable?

  init(controller: OnboardingController) {
    self.controller = controller
    // Zmiana ekranu kontrolera przerysowuje kolumnę (fokus i linia klawiszy liczone od nowa).
    sub = controller.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
  }

  /// Znacznik ekranu: krok, tytuł, ekran lepszego głosu, ekran zmian.
  var screenTag: String {
    let s = controller.screen
    return "\(s.step.rawValue)|\(s.title)|\(controller.isBetterVoice)|\(diffOpen)"
  }

  var input: GuideColumnInput {
    GuideColumnInput(screen: controller.screen, flow: controller.flow, micOn: controller.micOn, preview: controller.preview,
                     diffOpen: diffOpen, diffTop: diffTop, editing: editing, buildVault: buildVault != nil)
  }

  var model: GuideColumnModel { GuideColumns.make(input) }

  /// Id fokusu postawionego przez człowieka na tym ekranie (nil = fokus startowy).
  var focusID: String? { focus.flatMap { $0.screen == screenTag ? $0.id : nil } }

  /// Wiersz z fokusem (startowy, gdy człowiek go nie postawił).
  func focused() -> GuideLine? {
    let m = model
    guard let i = m.focus(focusID).index else { return nil }
    return m.lines[i]
  }

  var keyLine: [GuideKey] { model.activeKeys(focusID) }

  func setFocus(_ id: String) {
    if focus?.id != id { editing = nil }
    focus = (screenTag, id)
  }

  func scrollDiff(_ d: Int) {
    let n = (controller.preview?.diff ?? controller.screen.diff ?? "").components(separatedBy: "\n").count
    diffTop = max(0, min(max(0, n - 1), diffTop + d))
  }

  func run(_ d: GuideDo) {
    switch d {
    case let .onb(a): controller.perform(a)
    case .startMic: controller.startMicTest()
    case .diff:
      diffOpen.toggle()
      diffTop = 0
    case let .edit(id): editing = id
    case .buildVault:
      // Ostatni ekran: koniec przewodnika jak „done”, potem strona „Your vault” okna Set Up.
      let screen = controller.screen
      if screen.step == .finish, let build = buildVault {
        controller.perform(screen.primary.action)
        build()
      }
    case .close: close()
    }
  }

  /// Klik w wiersz: pierwszy stawia fokus (i pokazuje pomoc), drugi w wiersz z fokusem postawionym przez człowieka
  /// robi to, co pierwszy klawisz wiersza.
  func tap(_ l: GuideLine) {
    guard focusID == l.id else { setFocus(l.id); return }
    guard l.enabled, let k = model.activeKeys(focusID).first(where: { kk in l.keys.contains(kk) }) else { return }
    run(k.act)
  }

  func saveKey(_ raw: String) -> Bool {
    controller.saveKey(raw)
    if case .betterVoice(let p) = controller.screen.body, p.invalid != nil { return false }
    editing = nil
    return true
  }
}

struct OnboardingView: View {
  @ObservedObject var host: GuideWindowHost
  /// Wysokość stopki: o tyle niższa jest przewijana treść (kolumna zostaje w pułapie wysokości).
  @State private var footerHeight: CGFloat = 0

  var body: some View {
    let m = host.model
    let (fi, _) = m.focus(host.focusID)
    VStack(alignment: .leading, spacing: 0) {
      WindowHeaderRow(header: m.header, esc: { _ in host.run(m.escape) }, path: { _ in host.run(m.escape) })
      SettingsScroll(cap: SettingsView.contentCap - footerHeight,
                     focus: "\(host.screenTag) \(fi ?? -1) \(host.editing ?? "") \(host.diffTop)") {
        GuideColumnBody(model: m, focus: fi, host: host)
      }
      .padding(.top, SurfaceTokens.titleGap)
      VStack(alignment: .leading, spacing: 0) {
        if !m.footer.isEmpty { SetupTextLines(lines: m.footer).padding(.top, SurfaceTokens.partGap) }
      }
      .fixedSize(horizontal: false, vertical: true)
      .background(GeometryReader { g in Color.clear.preference(key: GuideFooterHeight.self, value: g.size.height) })
      .onPreferenceChange(GuideFooterHeight.self) { footerHeight = $0 }
      GuideKeyLineView(model: m, host: host).padding(.top, WindowTokens.keyLineTop)
    }
    .windowChrome()
  }
}

private struct GuideFooterHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Treść ekranu: zdania, scena albo fala, wiersze, pomoc wiersza z fokusem, zdania ekranu.
struct GuideColumnBody: View {
  let model: GuideColumnModel
  let focus: Int?
  @ObservedObject var host: GuideWindowHost
  @Environment(\.settingsScrolling) private var scrolling
  private var guideScreen: Bool { if case .stage = model.top { return true }; return false }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !model.lead.isEmpty { GuideLeadLines(lines: model.lead).padding(.bottom, SurfaceTokens.partGap) }
      switch model.top {
      case .none: EmptyView()
      case let .stage(tryIt):
        GuideStageBlock(stage: host.controller.stage, tryIt: tryIt).padding(.bottom, SurfaceTokens.partGap)
      case let .meter(silent):
        GuideMeter(meter: host.controller.meter, silent: silent).padding(.bottom, SurfaceTokens.partGap)
      }
      if model.legend { GuideLegend().padding(.bottom, SurfaceTokens.partGap) }
      if !model.under.isEmpty { SetupTextLines(lines: model.under).padding(.bottom, SurfaceTokens.partGap) }
      if let d = model.diffLines {
        SetupTextLines(lines: d.prefix(GuideKeys.diffPage * 2).map { AboutHelpLine($0, .tx2) })
      }
      ForEach(Array(model.lines.enumerated()), id: \.offset) { i, l in
        if scrolling && i == focus {
          VStack(alignment: .leading, spacing: 0) {
            row(i, l)
            SetupTextLines(lines: l.help).padding(.bottom, SurfaceTokens.partGap)
          }
          .settingsFocus(host.focusID != nil || !guideScreen)
        } else {
          // Ekran przewodnika otwiera się od góry (tytuł i scena); kotwica przewijania dopiero za fokusem człowieka.
          row(i, l).settingsFocus(i == focus && (host.focusID != nil || !guideScreen))
        }
      }
      if !scrolling, let f = focus, model.lines.indices.contains(f), !model.lines[f].help.isEmpty {
        SetupTextLines(lines: model.lines[f].help).padding(.top, SurfaceTokens.partGap)
      }
      if !model.notes.isEmpty { SetupTextLines(lines: model.notes).padding(.top, SurfaceTokens.partGap) }
    }
  }

  @ViewBuilder private func row(_ i: Int, _ l: GuideLine) -> some View {
    if l.secretField {
      HStack(spacing: 0) {
        Text(verbatim: "›").foregroundStyle(SurfaceUI.working).frame(width: SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: l.label).foregroundStyle(SurfaceUI.text).lineLimit(1).fixedSize()
        Spacer(minLength: SurfaceTokens.dotToName)
        SettingsInlineField(secret: true, initial: "", placeholder: VoicePaneCopy.keyPlaceholder,
                            commit: { v in host.saveKey(v) })
      }
      .font(SurfaceUI.body())
      .frame(height: SurfaceTokens.rowHeight)
      .background(RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous).fill(SurfaceUI.highlight)
        .padding(.horizontal, -WindowTokens.focusOutset))
    } else {
      SettingsRowView(label: l.label, value: l.value, valueTone: l.tone, focused: i == focus, enabled: l.enabled)
        .contentShape(Rectangle())
        .onTapGesture { host.tap(l) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
  }
}

/// Tytuł ekranu (pierwsza linia, 600) i zdania pod nim, od kolumny znaku.
struct GuideLeadLines: View {
  let lines: [AboutHelpLine]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { i, h in
        Text(verbatim: h.text).font(SurfaceUI.body(i == 0 ? .semibold : .regular)).foregroundStyle(MPSurface.color(h.tone))
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Linia klawiszy: ↑↓ i klawisze wiersza z fokusem oraz główna zmiana ekranu. Każda pozycja jest przyciskiem.
struct GuideKeyLineView: View {
  let model: GuideColumnModel
  @ObservedObject var host: GuideWindowHost

  var body: some View {
    let keys = model.diffLines != nil ? [GuideKey(kind: .enter, word: "back", act: .diff)] : model.activeKeys(host.focusID)
    let move = model.diffLines != nil ? [GlaukaSurface.Key("↑↓", "scroll")]
      : model.lines.count > 1 ? [GlaukaSurface.Key("↑↓", "row")] : []
    SurfaceKeyLine(line: GlaukaKeyLine(move + keys.map { GlaukaSurface.Key($0.kind.rawValue, $0.word) }), singleGap: true) { k in
      if k.key == "↑↓" {
        if model.diffLines != nil { host.scrollDiff(GuideKeys.diffPage); return }
        let (fi, _) = model.focus(host.focusID)
        host.setFocus(model.lines[min(model.lines.count - 1, (fi ?? 0) + 1)].id)
        return
      }
      if let key = keys.first(where: { $0.kind.rawValue == k.key && $0.word == k.word }) { host.run(key.act) }
    }
  }
}
