// Sekcja o zwykłych wierszach w kolumnie okna: zdania nad wierszami, wiersze 22 pt z wartością po prawej, pod nimi pomoc
// wiersza z fokusem (przy wyborze opcje jako klikalne słowa, bieżąca pogrubiona) i zdania sekcji. Gdy kolumna się
// przewija, pomoc (z jej zdaniem stanu, np. odmową zapisu) stoi tuż pod wierszem z fokusem, żeby wiersz i pomoc były
// razem w polu widzenia; wiersz, którego `⌘↵` wymaga porównania słów (urządzenie w remote access), ma ją tam zawsze. Pole tekstu tylko w wierszu w edycji (Enter zapisuje, odmowa zostawia
// wpis i zdanie odmowy, `esc` wraca). Jedyne wypełnienie to wiersz z fokusem; bez ramek i przełączników.
import AppKit
import MOCore
import SwiftUI

struct SettingsRowsView: View {
  let model: SettingsRowsModel
  let state: SettingsState
  let actions: SettingsActions

  private var focus: Int { state.focus(in: model.items).index }

  @Environment(\.settingsScrolling) private var scrolling

  /// Pomoc wiersza z fokusem tuż pod nim: przy przewijanej kolumnie i przy wierszu ze słowami do porównania przed `⌘↵`.
  private var helpInline: Bool {
    model.items.indices.contains(focus) && (scrolling || model.items[focus].trustWords != nil)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !model.lead.isEmpty {
        lines(model.lead).padding(.bottom, SurfaceTokens.partGap)
      }
      ForEach(Array(model.items.enumerated()), id: \.offset) { i, it in
        if helpInline && i == focus {
          VStack(alignment: .leading, spacing: 0) {
            row(i, it, anchor: false)
            help(it).padding(.bottom, SurfaceTokens.partGap)
          }
          .settingsFocus(true)
        } else {
          row(i, it, anchor: true)
        }
      }
      if model.items.indices.contains(focus), !helpInline {
        help(model.items[focus]).padding(.top, SurfaceTokens.partGap)
      }
      if !model.notes.isEmpty { lines(model.notes).padding(.top, SurfaceTokens.partGap) }
    }
  }

  @ViewBuilder private func row(_ i: Int, _ it: SettingsItem, anchor: Bool) -> some View {
    let focused = i == focus
    if state.editing == it.id, it.commit != nil {
      HStack(spacing: 0) {
        Text(verbatim: "›").foregroundStyle(SurfaceUI.working).frame(width: SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: it.label).foregroundStyle(SurfaceUI.text).lineLimit(1).fixedSize()
        Spacer(minLength: SurfaceTokens.dotToName)
        SettingsInlineField(secret: { if case .secret = it.kind { return true }; return false }(),
                            initial: { if case let .text(v) = it.kind { return v }; return "" }(),
                            placeholder: it.placeholder,
                            commit: { v in
                              // Odmowa (np. adres bez https://) i niezapisanie: wiersz zostaje w edycji z wpisem
                              // i zdaniem pod nim. Wynik po odpowiedzi usługi zamyka edycję dopiero po zapisie.
                              var now: SettingsSaveResult?
                              var answered = false
                              it.commit?(v) { r in
                                if !answered { now = r; return }
                                if case .saved = r { actions.nav(.edit(nil)) }
                              }
                              answered = true
                              switch now {
                              case .saved?, .shownByRow?:
                                actions.nav(.edit(nil))
                                return true
                              default: return false
                              }
                            })
      }
      .font(SurfaceUI.body())
      .frame(height: SurfaceTokens.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous).fill(SurfaceUI.highlight)
          .padding(.horizontal, -WindowTokens.focusOutset))
      .settingsFocus(anchor)
    } else {
      SettingsRowView(label: it.label, value: state.recording == it.id ? "type a shortcut…" : it.value,
                      valueTone: state.recording == it.id ? .copper : it.valueTone, focused: focused, enabled: it.enabled)
        .settingsFocus(focused && anchor)
        .contentShape(Rectangle())
        .onTapGesture { if focused { it.tap(actions) } else { actions.nav(.focusRow(i, id: it.id)) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { it.tap(actions) }
    }
  }

  private func lines(_ l: [AboutHelpLine]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(l.enumerated()), id: \.offset) { _, h in
        Text(verbatim: h.text).font(SurfaceUI.body()).foregroundStyle(MPSurface.color(h.tone))
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Pomoc wiersza z fokusem: opcje wyboru (klik wybiera), zdania wiersza i zdanie stanu (odmowa, wynik).
  private func help(_ it: SettingsItem) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if case let .choice(opts, sel) = it.kind {
        HStack(spacing: 0) {
          ForEach(Array(opts.enumerated()), id: \.offset) { i, o in
            if i > 0 { Text(verbatim: " · ").foregroundStyle(SurfaceUI.muted) }
            let current = o.id == sel
            Text(verbatim: o.word)
              .fontWeight(current && it.enabled ? .semibold : .regular)
              .foregroundStyle(!it.enabled || !o.enabled ? SurfaceUI.muted : current ? SurfaceUI.text : SurfaceUI.value)
              .contentShape(Rectangle())
              .onTapGesture { if it.enabled && o.enabled { it.choose?(o.id) } }
              .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
              .accessibilityAction { if it.enabled && o.enabled { it.choose?(o.id) } }
          }
        }
        .font(SurfaceUI.body())
        .lineLimit(1)
        .frame(height: SurfaceTokens.bodyLeading)
      }
      ForEach(Array(it.help.enumerated()), id: \.offset) { _, h in
        Text(verbatim: h.text).font(SurfaceUI.body()).foregroundStyle(MPSurface.color(h.tone))
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      }
      if let n = state.note {
        Text(verbatim: n).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.waiting)
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(maxWidth: .infinity, minHeight: 2 * SurfaceTokens.bodyLeading, alignment: .topLeading)
  }

  /// Linia klawiszy wiersza z fokusem; każda pozycja jest przyciskiem i robi to samo co klawisz.
  static func keyLine(_ model: SettingsRowsModel, state: SettingsState, actions: SettingsActions) -> some View {
    let (i, stale) = state.focus(in: model.items)
    let it = model.items.indices.contains(i) ? model.items[i] : nil
    let keys = it?.keys(editing: state.editing == it?.id, recording: state.recording == it?.id, stale: stale) ?? []
    return SurfaceKeyLine(line: GlaukaKeyLine(keys), singleGap: true) { k in
      guard let it else { return }
      switch k.key {
      case "↑↓":
        let j = min(model.items.count - 1, i + 1)
        actions.nav(.focusRow(j, id: model.items[j].id))
      case "space": it.space(actions)
      case "←→": it.step(1)
      case "↵":
        if state.editing == it.id { return }
        it.enter(actions)
      case "⌘↵": if !stale { it.runTrust() }
      case "⌘⌫", "⌫":
        guard !stale else { return }
        it.remove?.run()
        if state.recording == it.id { actions.nav(.record(nil)) }
      case "⌘C": it.copy?.run()
      default: break
      }
    }
  }
}

/// Pole tekstu w wierszu w edycji: bez ramki, krojem treści, fokus od razu; Enter zapisuje, `esc` (okno) wraca bez
/// zapisu. Pole klucza jest hasłowe i czyści się po zapisie (wartość nie trafia do stanu ani do dziennika).
struct SettingsInlineField: View {
  let secret: Bool
  let initial: String
  let placeholder: String
  /// true = zapisano (pole się czyści); false = odmowa, wpis zostaje.
  let commit: (String) -> Bool
  @State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if secret {
        SecureField("", text: $draft, prompt: Text(verbatim: placeholder).foregroundColor(SurfaceUI.muted))
      } else {
        TextField("", text: $draft, prompt: Text(verbatim: placeholder).foregroundColor(SurfaceUI.muted))
      }
    }
    .textFieldStyle(.plain)
    .font(SurfaceUI.body())
    .foregroundStyle(SurfaceUI.text)
    .multilineTextAlignment(.trailing)
    .focused($focused)
    .onSubmit {
      let v = draft
      // Klucz nigdy nie zostaje w polu; zwykły wpis zostaje przy odmowie zapisu.
      if commit(v) || secret { draft = "" }
    }
    .onAppear {
      draft = initial
      focused = true
      // W przewijanej kolumnie pole dostaje miejsce w oknie dopiero po przewinięciu do wiersza: fokus jeszcze raz
      // w następnym obiegu pętli.
      DispatchQueue.main.async { focused = true }
    }
  }
}

// MARK: okno klasyczne

/// Sekcja o zwykłych wierszach w oknie klasycznym: zdania nad wierszami, wiersze rozdzielone linią (nazwa, opis zawsze
/// widoczny, kontrolka i przyciski po prawej), zdania pod wierszami. Każda akcja wiersza ma przycisk; klawisze działają
/// dalej przez okno (`SettingsKeys`), ale nic tu o nich nie mówi.
struct SettingsClassicRows: View {
  let model: SettingsRowsModel
  let section: SettingsSection
  let state: SettingsState
  let actions: SettingsActions
  typealias UI = SettingsClassicUI

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !model.lead.isEmpty { lines(model.lead).padding(.top, 2).padding(.bottom, 6) }
      ForEach(Array(model.items.enumerated()), id: \.element.id) { i, it in
        if i > 0 { Rectangle().fill(UI.rowLine).frame(height: 1) }
        SettingsClassicRow(item: it, index: i, section: section, state: state, actions: actions)
      }
      if !model.notes.isEmpty { lines(model.notes).padding(.top, 6) }
    }
  }

  private func lines(_ l: [AboutHelpLine]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Array(l.enumerated()), id: \.offset) { _, h in
        Text(verbatim: h.text).font(UI.body()).foregroundStyle(h.tone == .red ? SurfaceUI.failed : UI.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Jeden wiersz okna klasycznego.
struct SettingsClassicRow: View {
  let item: SettingsItem
  let index: Int
  let section: SettingsSection
  let state: SettingsState
  let actions: SettingsActions
  typealias UI = SettingsClassicUI

  private var focused: Bool { state.section == section && state.rowId == item.id }

  var body: some View {
    HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
      if item.owl, let owl = GlaukaMedallion.calm {
        Image(nsImage: owl).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
          .frame(width: WindowTokens.Classic.owl, height: WindowTokens.Classic.owl)
          .clipShape(Circle())
          .accessibilityLabel("Glauka")
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: SettingsButton.title(item.label)).font(UI.body(.semibold))
            .foregroundStyle(item.enabled ? UI.text : UI.muted)
            .fixedSize(horizontal: false, vertical: true)
          if let b = item.badge { SettingsBadge(text: b) }
        }
        ForEach(Array(item.help.enumerated()), id: \.offset) { _, h in
          Text(verbatim: h.text).font(UI.help()).foregroundStyle(tone(h.tone))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
        if focused, let n = state.note {
          Text(verbatim: n).font(UI.help()).foregroundStyle(SurfaceUI.waiting).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // „Settings” włączonego dodatku (sam tekst) stoi przed przełącznikiem, pozostałe przyciski po kontrolce.
      buttonViews(buttons.filter { $0.role == .quiet })
      control
      buttonViews(buttons.filter { $0.role != .quiet })
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
    .opacity(item.enabled || item.detail != nil ? 1 : 0.55)
    .accessibilityElement(children: .contain)
  }

  private func buttonViews(_ list: [SettingsButton]) -> some View {
    ForEach(Array(list.enumerated()), id: \.offset) { _, b in
      Button { focus(); b.run() } label: { Text(verbatim: b.word) }
        .moButton(b.role == .primary ? .primary : b.role == .quiet ? .quiet : .secondary, size: .small, arrow: false)
        .fixedSize()
        .fullOutline(b.role == .secondary)
    }
  }

  private var buttons: [SettingsButton] {
    item.buttons(actions, recording: state.recording == item.id && state.section == section) {
      focus()
      actions.nav(.record(item.id))
    }
  }

  /// Klik w wiersz stawia na nim fokus klawiatury i zdania stanu (sekcja strony + wiersz).
  private func focus() {
    if !focused { actions.nav(.focusIn(section, row: index, id: item.id)) }
  }

  private func tone(_ t: MPTone) -> Color {
    switch t {
    case .red: return SurfaceUI.failed
    case .amber: return SurfaceUI.waiting
    case .tx: return UI.text
    default: return UI.muted
    }
  }

  @ViewBuilder private var control: some View {
    switch item.control {
    case let .toggle(v):
      Toggle(isOn: Binding(get: { v }, set: { n in focus(); item.set?(n) })) { Text(verbatim: item.label) }
        .toggleStyle(SettingsSwitchStyle())
        .disabled(!item.enabled)
        .accessibilityLabel(item.label)
    case let .menu(opts, sel):
      SettingsMenuButton(options: opts.filter { $0.enabled || $0.id == sel }, selected: sel) { id in
        focus()
        item.choose?(id)
      }
      .disabled(!item.enabled)
      .accessibilityLabel(item.label)
    case let .field(secret, initial):
      SettingsClassicField(secret: secret, initial: initial, placeholder: item.placeholder) { v, done in
        focus()
        if let c = item.commit { c(v, done) } else { done(.shownByRow) }
      }
      .disabled(!item.enabled)
    case let .value(v):
      Text(verbatim: state.recording == item.id && state.section == section ? "type a shortcut…" : v)
        .font(UI.body()).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: 200, alignment: .trailing)
        .textSelection(.enabled)
    case .none:
      EmptyView()
    }
  }
}

/// Lista wyboru okna klasycznego w palecie wcięcia: przycisk z bieżącą etykietą i strzałką na tle karty z obrysem,
/// bez akcentu systemu; klik otwiera menu opcji (bieżąca z ✓). Klawiatura zmienia wybór dalej przez okno (←→, spacja).
struct SettingsMenuButton: View {
  let options: [SettingsOption]
  let selected: String
  let choose: (String) -> Void
  typealias T = WindowTokens.Classic
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    Menu {
      ForEach(options, id: \.id) { o in
        Button { choose(o.id) } label: {
          if o.id == selected { Label(SettingsButton.title(o.word), systemImage: "checkmark") } else { Text(SettingsButton.title(o.word)) }
        }
      }
    } label: {
      HStack(spacing: 6) {
        Text(verbatim: SettingsButton.title(options.first { $0.id == selected }?.word ?? ""))
          .font(SettingsClassicUI.body()).foregroundStyle(T.text.color).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(T.muted.color)
      }
      .padding(.horizontal, 10).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(T.control.color))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(T.controlLine.color, lineWidth: 1))
      .contentShape(Rectangle())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .focusEffectDisabled()
    .fixedSize()
    .opacity(enabled ? 1 : 0.45)
  }
}

/// Przełącznik okna klasycznego: pigułka 34 × 20, włączony = kremowy tor z ciemną gałką, wyłączony = ciemny tor
/// z szarą gałką; gałka po stronie stanu; jeden klik zmienia.
struct SettingsSwitchStyle: ToggleStyle {
  typealias T = WindowTokens.Classic

  func makeBody(configuration c: Configuration) -> some View {
    SettingsSwitchBody(configuration: c)
  }
}

private struct SettingsSwitchBody: View {
  let configuration: ToggleStyleConfiguration
  @Environment(\.isEnabled) private var enabled
  typealias T = WindowTokens.Classic

  var body: some View {
    let on = configuration.isOn
    Button { configuration.isOn.toggle() } label: {
      ZStack(alignment: on ? .trailing : .leading) {
        Capsule().fill(on ? T.on.color : T.off.color)
        Circle().fill(on ? T.knobOn.color : T.knobOff.color).frame(width: T.knobSize, height: T.knobSize)
          .padding((T.switchSize.height - T.knobSize) / 2)
      }
      .frame(width: T.switchSize.width, height: T.switchSize.height)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.45)
    .animation(.easeOut(duration: 0.12), value: on)
    .accessibilityValue(on ? "on" : "off")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { configuration.isOn.toggle() }
  }
}

/// Znaczek przy nazwie dodatku („beta”).
struct SettingsBadge: View {
  let text: String
  var body: some View {
    Text(verbatim: text.uppercased())
      .font(.system(size: WindowTokens.Classic.badgeSize, weight: .semibold)).tracking(0.6)
      .foregroundStyle(WindowTokens.Classic.badge.color)
      .padding(.horizontal, 5).padding(.vertical, 2)
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(WindowTokens.Classic.badgeLine.color, lineWidth: 1))
  }
}

/// Stan pola z przyciskiem „Save”: wpis, zapis w toku i ostatni zapisany tekst. Przycisk i Enter wołają `press`;
/// w czasie zapisu przycisk mówi „Saving…” i nic więcej nie wysyła, po zapisie „✓ Saved” i stoi nieczynny, dopóki
/// tekst w polu równa się zapisanej wartości. Bez zapisu w tym widoku przycisk jest nieczynny przy tekście równym
/// bieżącej wartości. Klucz (`secret`) nigdy nie zostaje w polu.
final class SettingsFieldModel: ObservableObject {
  enum Phase: Equatable {
    case idle
    case saving
    /// Zapisany tekst (klucz: pusty).
    case saved(String)
  }

  let secret: Bool
  /// Bieżąca zapisana wartość z wiersza (klucz: zawsze pusta).
  private(set) var initial: String
  @Published var draft: String
  @Published private(set) var phase: Phase = .idle

  init(secret: Bool, initial: String) {
    self.secret = secret
    self.initial = secret ? "" : initial
    draft = secret ? "" : initial
  }

  static let saveWord = "Save"
  static let savingWord = "Saving…"
  static let savedWord = "✓ Saved"

  var title: String {
    switch phase {
    case .saving: return Self.savingWord
    case let .saved(v) where v == draft: return Self.savedWord
    default: return Self.saveWord
    }
  }

  var canSave: Bool {
    switch phase {
    case .saving: return false
    case let .saved(v): return secret ? !draft.isEmpty : draft != v
    case .idle: return secret ? !draft.isEmpty : draft != initial
    }
  }

  /// Przycisk „Save” albo Enter w polu: jeden zapis naraz; wynik ustawia przycisk i pole.
  func press(_ commit: (String, @escaping (SettingsSaveResult) -> Void) -> Void) {
    guard canSave else { return }
    let v = draft
    phase = .saving
    if secret { draft = "" }
    commit(v) { [weak self] r in self?.finish(r) }
  }

  private func finish(_ r: SettingsSaveResult) {
    guard phase == .saving else { return }
    switch r {
    case let .saved(v):
      let shown = secret ? "" : v
      phase = .saved(shown)
      draft = shown
    case .invalid, .failed, .shownByRow:
      phase = .idle
    }
  }

  /// Wartość wiersza zmieniona (zapis z okna albo z polecenia `modularos`): pole pokazuje nową wartość.
  func initialChanged(_ v: String) {
    guard !secret else { return }
    initial = v
    draft = v
    if case .saved = phase { phase = .saved(v) }
  }

  /// Uprząż kadrów: wpis i stan przycisku na starcie widoku.
  func seed(_ s: SettingsFieldSeed) {
    draft = s.draft
    phase = s.phase
  }
}

/// Stan pola na starcie widoku dla kadrów z uprzęży (aplikacja go nie ustawia).
struct SettingsFieldSeed {
  var draft: String
  var phase: SettingsFieldModel.Phase
}

private struct SettingsFieldSeedKey: EnvironmentKey {
  static let defaultValue: SettingsFieldSeed? = nil
}

extension EnvironmentValues {
  var settingsFieldSeed: SettingsFieldSeed? {
    get { self[SettingsFieldSeedKey.self] }
    set { self[SettingsFieldSeedKey.self] = newValue }
  }
}

/// Pole tekstu albo klucza z przyciskiem „Save”: zapis przyciskiem albo Enterem, potwierdzenie na przycisku
/// (`SettingsFieldModel`); klucz nigdy nie zostaje w polu, zwykły wpis zostaje przy odmowie i niezapisaniu.
struct SettingsClassicField: View {
  let secret: Bool
  let initial: String
  let placeholder: String
  /// Zapis; wynik idzie do domknięcia dokładnie raz (`SettingsItem.commit`).
  let commit: (String, @escaping (SettingsSaveResult) -> Void) -> Void
  @StateObject private var model: SettingsFieldModel
  @State private var loaded = false
  @Environment(\.settingsFieldSeed) private var seed

  init(secret: Bool, initial: String, placeholder: String,
       commit: @escaping (String, @escaping (SettingsSaveResult) -> Void) -> Void) {
    self.secret = secret
    self.initial = initial
    self.placeholder = placeholder
    self.commit = commit
    _model = StateObject(wrappedValue: SettingsFieldModel(secret: secret, initial: initial))
  }

  var body: some View {
    HStack(spacing: 8) {
      Group {
        if secret {
          SecureField("", text: $model.draft, prompt: Text(verbatim: placeholder))
        } else {
          TextField("", text: $model.draft, prompt: Text(verbatim: placeholder))
        }
      }
      // Pole w palecie wcięcia: tło karty, obrys, bez systemowej ramki i niebieskiego pierścienia fokusu.
      .textFieldStyle(.plain)
      .font(SettingsClassicUI.body())
      .foregroundStyle(WindowTokens.Classic.text.color)
      .padding(.horizontal, 8).frame(width: 180, height: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(WindowTokens.Classic.control.color))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(WindowTokens.Classic.controlLine.color, lineWidth: 1))
      .focusEffectDisabled()
      .onSubmit { model.press(commit) }
      // Szerokość przycisku z najdłuższego słowa: pole obok nie skacze przy „Saving…” i „Saved”.
      Button { model.press(commit) } label: {
        ZStack {
          ForEach([SettingsFieldModel.saveWord, SettingsFieldModel.savingWord, SettingsFieldModel.savedWord], id: \.self) {
            Text(verbatim: $0).hidden()
          }
          Text(verbatim: model.title)
        }
      }
        .moButton(.primary, size: .small, arrow: false).fixedSize()
        .disabled(!model.canSave)
        .accessibilityLabel(model.title)
    }
    .onAppear {
      if !loaded {
        if let seed { model.seed(seed) }
        loaded = true
      }
    }
    .onChange(of: initial) { _, v in model.initialChanged(v) }
  }
}

extension View {
  /// Pigułka z obrysem rysowana jednym obrazem (`drawingGroup`): warstwa kształtu SwiftUI przy rysowaniu okna do
  /// bitmapy (`cacheDisplay`) dokłada przy bokach obrysu proste kreski z przerwą. Margines mieści pierścień fokusu.
  @ViewBuilder func fullOutline(_ on: Bool = true) -> some View {
    if on {
      let m = ButtonTokens.focusGap + ButtonTokens.focusWidth + 1
      padding(m).drawingGroup().padding(-m)
    } else {
      self
    }
  }
}
