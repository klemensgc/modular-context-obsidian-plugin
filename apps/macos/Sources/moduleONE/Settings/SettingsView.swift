// Ustawienia modularOS. Okno klasyczne (`SettingsState.classic`, aplikacja): pasek boczny stron bez ikon (Notch,
// Notifications, Agents, Plugins, General, About; strona Superagent poza paskiem), okno otwiera się na Notch, strona
// w przewijanym obszarze treści pokazuje kolejno swoje sekcje, paleta wcięcia (`WindowTokens.Classic`),
// wiersz ma nazwę, opis zawsze widoczny i prawdziwą kontrolkę (`SettingsClassicRows`); Plugins to lista dodatków
// z przełącznikiem, a włączony dodatek z własną sekcją ma przycisk „Settings” (treść zastępuje listę, powrót
// „‹ Plugins”). Legenda klawiszy tylko przy „Show keyboard hints”; skróty działają zawsze.
// Dawna forma — widok okna w jednej kolumnie 360 pt: czerń bez obrysu, nagłówek z `esc`
// w lewym górnym rogu i drogą `settings › sekcja`, lista sekcji jako wiersze 22 pt z bieżącą wartością po prawej, otwarta
// sekcja w tej samej kolumnie, jedna linia klawiszy na dole. Wysokość z treści, najwyżej `WindowTokens.maxHeight`;
// dłuższa treść przewija się w kolumnie między nagłówkiem a linią klawiszy. Sekcje: general, Glauka (postać, skróty,
// obrazy, nasłuch, komentarze, głos), models (`ModelsSettingsView`), customize, notifications, voice (klucz ElevenLabs
// w pęku kluczy: pole hasłowe, potem tylko maska), superagent (gdy usługa ma trasę), Claude Code (hooki), remote access
// i Multiplayer (przy flagach), mode & device, about (`AboutSettingsView`). Stan z `SettingsState`, akcje do
// `SettingsActions`; widok niczego nie zapisuje sam. Klawiatura: `SettingsKeys` (okno), wiersze: `SettingsRows`.
import AppKit
import MOCore
import SwiftUI

struct SettingsState: Equatable {
  /// Sekcja otwarta (`screen == .section`) albo z fokusem na liście.
  var section: SettingsSection = .general
  var screen: SettingsScreen = .list
  /// Wiersz z fokusem w sekcji o zwykłych wierszach: indeks z ostatniego ruchu fokusu (zapas, gdy wiersza z `rowId`
  /// już nie ma) i id wiersza. Wiersze przebudowują się w tle (remote access co sekundę), więc o fokusie rozstrzyga id
  /// (`focus(in:)`); nil = jeszcze bez ruchu w tej sekcji (pierwszy wiersz albo `row`).
  var row = 0
  var rowId: String?
  /// Wiersz w edycji tekstu (imię, klucz, adres).
  var editing: String?
  /// Wiersz skrótu Glauki w nagrywaniu.
  var recording: String?
  /// Zdanie pod wierszem z fokusem (odmowa skrótu, wynik wykrycia adresu).
  var note: String?
  /// Arkusz potwierdzenia nad oknem.
  var sheet: SettingsSheet?
  var widget = WidgetSettings()
  /// `glauka` z demona (komentarze po zdarzeniach); nil = demon bez przełącznika albo jeszcze nie odczytany.
  var glauka: Bool?
  /// Brak Claude Code: na górze panelu Glauki jedno zdanie, że ustawienia zadziałają po instalacji.
  var glaukaNeedsClaude = false
  /// Znak, który wybrany skrót „Look” wpisuje na bieżącym układzie (autopilot etap 1); nil = żaden albo nieznany.
  var lookHotkeyTypes: String?
  /// Galeria 1A: znak, który wpisuje skrót pokaż/schowaj (⌥G → © na Polski Pro / U.S.).
  var toggleHotkeyTypes: String?
  /// F4-APP: „Never send images” (`GlaukaDeskPrefs`): Look wysyła sam tekst odczytany na tym Macu.
  var neverSendImages = false
  var loginItem = false
  var language = "en"
  var ownerName = ""
  var nameInvalid = false
  /// Ostatni zapis imienia nie doszedł (usługa milczy albo odmówiła inaczej niż złą wartością): zdanie pod wierszem
  /// do następnej próby albo udanego zapisu.
  var nameSaveFailed = false
  /// Jedno zdanie o głosie na tym Macu (`VoiceSummary.text`).
  var voiceText: String?
  /// Model mowy dla języka aplikacji (wiersz „speech model” w Plugins › Voice); nil = jeszcze nie odczytany.
  var speechModel: SpeechModelState?
  /// Głos Glauki i klucz (bez wartości klucza, GLOS).
  var voiceKey = VoiceKeyPane()
  /// `glauka.journal` demona (WP-GLAUKA-ROZMOWA §10); nil = demon bez dziennika (wiersz niewidoczny).
  var journal: Bool?
  var module = ModulePaneInput(present: false, driver: .needsInstall(update: false), inputMonitoring: .notDetermined)
  var canDisconnectModule = false
  var hooks = ClaudePane.hooksRow(nil, skipped: false)
  /// Settings › Agents: automatyczna zgoda na samo czytanie plików (`agents.autoApproveReads` usługi); domyślnie off.
  var autoApproveReads = false
  var version = ""
  /// Zmiana trybu czeka na restart (UX1 P2).
  var restartNeeded = false
  /// Aplikacja wystartowała w trybie urządzenia (wiersze sterownika i dotyku mają sens).
  var deviceRunning = false
  /// R3 W2: tryb auto i kronika (`/api/superagent/settings`).
  var superagent = SuperagentSettingsPane()
  /// WP-ONBOARDING2 §4.2: reguły powiadomień z demona, dzwonki i skupienie z menu paska.
  var notifications = NotificationsPaneState()
  /// Przewodnik jest w tej kopii (`GuideBridge.showGuide`); inaczej „Show guide” wygaszone jak w menu.
  var guideAvailable = true
  /// FOLLOW §5: Settings › Customize.
  var customize = CustomizePaneState()
  /// WP-REMOTE §11: sekcja „Remote access” tylko przy fladze `experimental.remote`.
  var remoteFlag = false
  var remote = RemotePaneInput(vault: .none, now: 0)
  /// Settings › Multiplayer tylko przy fladze `experimental.multiplayer` (sama flaga niczego nie włącza).
  var multiplayerFlag = false
  var multiplayer: MultiplayerPaneModel?
  /// Settings › models: model i wysiłek Glauki i licznik wywołań (`POST /api/glauka/models`).
  var models = ModelsPane()
  /// 17.11 aktualizacja w tle: sekcja „Updates” w About (`AboutUpdatePane`, MOCore); nil = nie odczytano.
  var update: AboutUpdatePane?
  /// Settings › About w formie jednej kolumny (`AboutPane`, MOCore): aktualizacje, raporty, identyfikator instalacji.
  var about: AboutPaneModel?
  /// Settings › About w oknie klasycznym (`AboutPane.classic`): te same wiersze i akcje jako wiersze okna.
  var aboutClassic: AboutClassicModel?
  /// Okno klasyczne z paskiem bocznym stron (aplikacja); false = dawna kolumna z listą sekcji.
  var classic = false
  /// Strona paska bocznego (okno klasyczne); okno otwiera się na Notch.
  var page: SettingsPage = .notch
  /// Stan dodatków (`Plugins.states`) i dostępność ich przełączników.
  var plugins: [PluginID: Bool] = [:]
  var pluginAvailable: [PluginID: Bool] = [:]
  /// Ustawienia włączonego dodatku na stronie Plugins (zamiast listy dodatków); nil = lista.
  var pluginDetail: PluginID?
  /// Settings › Agents: stan nauki z operacji `status` usługi (bez odczytu promptów); nil = jeszcze nie wiadomo.
  var learn: LearnStatus?
  /// Settings › Agents: przełącznik sterowania przez agenta, znacznik gestu i ostatnie wpisy dziennika zmian.
  var agents = AgentsPaneState()
  /// Okno otwarte na prośbę wołającego (`modularos show`): zdanie o nim pod tytułem strony; nil = otwarte przez człowieka.
  var agentShown: String?

  /// D12: „Superagent” na liście tylko, gdy demon potwierdził trasę (odczytane ustawienia).
  var sections: [SettingsSection] {
    SettingsSection.visible(superagent: superagent.available && superagent.settings != nil, remote: remoteFlag,
                            multiplayer: multiplayerFlag, plugins: classic ? plugins : nil)
  }

  /// Sekcje, które strona okna klasycznego pokazuje teraz. Superagent stoi na swojej stronie zawsze (bez trasy usługi
  /// mówi to jednym wierszem), Plugins pokazuje listę dodatków albo sekcje otwartego dodatku.
  var shown: [SettingsSection] {
    guard classic else { return screen == .section ? [section] : [] }
    if page == .plugins {
      guard let p = pluginDetail else { return [.plugins] }
      return SettingsState.detailSections(p).filter { sections.contains($0) }
    }
    // „Mode & device” tylko wtedy, gdy aplikacja działa w trybie urządzenia.
    return page.sections.filter { ($0 == .superagent || sections.contains($0)) && ($0 != .module || deviceRunning) }
  }

  /// Ten sam stan z inną sekcją (wiersze sekcji strony, która nie ma fokusu).
  func with(section s: SettingsSection) -> SettingsState {
    var c = self
    c.section = s
    return c
  }

  /// Sekcje ustawień dodatku otwierane przyciskiem „Settings” w wierszu dodatku.
  static func detailSections(_ p: PluginID) -> [SettingsSection] {
    switch p {
    case .glauka: return [.glauka]
    case .voice: return [.voice]
    case .phone: return [.remote]
    case .multiplayer: return [.multiplayer]
    default: return []
    }
  }

  /// Strona i dodatek, pod którymi sekcja się pokazuje (wejście spoza okna, np. `show(section: .multiplayer)`).
  static func place(_ s: SettingsSection) -> (page: SettingsPage, plugin: PluginID?) {
    // Notifications nie ma pozycji w pasku bocznym: jej wiersze stoją na stronie Notch.
    if s == .notifications { return (.notch, nil) }
    if s.page == .plugins, s != .plugins, let p = PluginID.allCases.first(where: { detailSections($0).contains(s) }) {
      return (.plugins, p)
    }
    return (s.page, nil)
  }
}

/// Settings › Agents: „Let agents change modularOS”, „Type into Terminal.app windows”, „Set up…” (dopóki nie ma
/// znacznika gestu) i „Changes by agents”.
struct AgentsPaneState: Equatable {
  var mayChange = true
  /// `terminalAppSend` usługi (`GET /api/settings`, pole pod `settings`); nil = jeszcze nie odczytane.
  var terminalApp: Bool?
  /// Ostatni zapis przełącznika Terminal.app nie przeszedł (zdanie pod wierszem do następnego gestu).
  var terminalAppFailed = false
  var installedByGesture = false
  /// Najnowsze na końcu (`AgentChangeStore.recent`).
  var changes: [AgentChangeEntry] = []
  /// Ile wpisów lista pokazuje.
  static let shown = 5
}

struct SettingsActions {
  /// Otwarcie sekcji (lista, odnośnik, wejście spoza okna).
  var select: (SettingsSection) -> Void = { _ in }
  /// Nawigacja i fokus w oknie (`SettingsNav`).
  var nav: (SettingsNav) -> Void = { _ in }
  var setWidget: (Bool) -> Void = { _ in }
  var setGlauka: (Bool) -> Void = { _ in }
  /// Autopilot etap 1: cała postać (lokalnie), klik słucha od razu, skrót „Look”.
  var setGlaukaCharacter: (Bool) -> Void = { _ in }
  var setDrumTab: (Bool) -> Void = { _ in }
  var setHideFromCapture: (Bool) -> Void = { _ in }
  var setLookHotkey: (GlaukaHotkey?) -> Void = { _ in }
  var setToggleHotkey: (GlaukaHotkey?) -> Void = { _ in }
  var setWriteHotkey: (GlaukaHotkey?) -> Void = { _ in }
  var setNeverSendImages: (Bool) -> Void = { _ in }
  var setLoginItem: (Bool) -> Void = { _ in }
  var setLanguage: (String) -> Void = { _ in }
  /// Zapis imienia z wynikiem dla pola (wołany raz, od razu albo po odpowiedzi usługi).
  var setOwnerName: (String, @escaping (SettingsSaveResult) -> Void) -> Void = { _, _ in }
  var setReadAloud: (Bool) -> Void = { _ in }
  var setReadRemarks: (Bool) -> Void = { _ in }
  var setCloudVoice: (Bool) -> Void = { _ in }
  var setReplyVoice: (ReplyVoice) -> Void = { _ in }
  var setKeepListening: (Bool) -> Void = { _ in }
  var setJournal: (Bool) -> Void = { _ in }
  var setMode: (AppMode) -> Void = { _ in }
  var setSounds: (Bool) -> Void = { _ in }
  var superagent = SuperagentSettingsActions()
  var notifications = NotificationsActions()
  var customize = CustomizeActions()
  var voiceKey = VoiceKeyActions()
  var remote = RemoteActions()
  var multiplayer = MultiplayerSettingsActions()
  var models = ModelsSettingsActions()
  var update = AboutUpdateActions()
  var about = AboutSettingsActions()
  var command: (SettingsCommand) -> Void = { _ in }
  /// Okno klasyczne: pozycja paska bocznego.
  var selectPage: (SettingsPage) -> Void = { _ in }
  /// Ustawienia dodatku na stronie Plugins (nil = powrót do listy dodatków).
  var openPlugin: (PluginID?) -> Void = { _ in }
  /// Przełącznik dodatku w Plugins: zapis od razu (`Plugins.set`).
  var setPlugin: (PluginID, Bool) -> Void = { _, _ in }
  /// „Show keyboard hints” (Settings › General).
  var setKeyHints: (Bool) -> Void = { _ in }
  /// „Approve file reads automatically” (Settings › Agents): zapis w ustawieniach usługi trasą tylko dla człowieka.
  var setAutoApproveReads: (Bool) -> Void = { _ in }
  /// „Open” przy Your prompts i What I learned about you: istniejący ekran biurka albo Get started.
  var openLearn: (AgentsLearnPane.Target) -> Void = { _ in }
  /// „Download” przy wierszu „speech model” (Plugins › Voice): `SettingsApply.downloadSpeechModel`.
  var downloadSpeechModel: () -> Void = {}
  /// „Let agents change modularOS” (Settings › Agents): wiersz przełącznika (`AgentSwitch.row`).
  var setAgentsMayChange: (Bool) -> Void = { _ in }
  /// „Type into Terminal.app windows” (Settings › Agents): ta sama droga zapisu co operacja `agents.terminal-app`
  /// (`SettingsApply.setTerminalAppSend`).
  var setTerminalAppSend: (Bool) -> Void = { _ in }
  /// „Set up…” (Settings › Agents): krok Connect z podglądem polecenia i notki; nic się nie zapisuje bez kliknięcia.
  var setUpAgents: () -> Void = {}
}

/// Akcje sekcji „Updates” w About (17.11).
struct AboutUpdateActions {
  var setBackground: (Bool) -> Void = { _ in }
  var button: (AboutUpdatePane.Button) -> Void = { _ in }
  var goBack: () -> Void = {}
}


struct SettingsView: View {
  let state: SettingsState
  let actions: SettingsActions

  /// Najwyższa treść między nagłówkiem a linią klawiszy przy pułapie wysokości kolumny.
  static var contentCap: CGFloat {
    WindowTokens.maxHeight - WindowTokens.insetTop - WindowTokens.rowHeight - SurfaceTokens.titleGap
      - WindowTokens.keyLineTop - WindowTokens.keyLineHeight - WindowTokens.insetBottom
  }

  var body: some View {
    if state.classic {
      SettingsClassicView(state: state, actions: actions)
        .sheet(item: Binding(get: { state.sheet }, set: { if $0 == nil { actions.nav(.sheet(nil)) } })) { s in sheet(s) }
        .sheet(isPresented: Binding(get: { state.customize.sheet != nil }, set: { if !$0 { actions.customize.cancelDraft() } })) {
          if let d = state.customize.sheet { CustomizeProjectSheet(draft: d, actions: actions.customize) }
        }
    } else {
      column
    }
  }

  private var column: some View {
    VStack(alignment: .leading, spacing: 0) {
      WindowHeaderRow(header: state.header,
                      esc: { _ in SettingsKeys.escape(state: state, actions: actions) },
                      path: { i in SettingsKeys.path(i, state: state, actions: actions) }) { trailing }
      SettingsScroll(cap: Self.contentCap, focus: focusToken) { content }
        .padding(.top, SurfaceTokens.titleGap)
      keyLine.padding(.top, WindowTokens.keyLineTop)
    }
    .windowChrome()
    .sheet(item: Binding(get: { state.sheet }, set: { if $0 == nil { actions.nav(.sheet(nil)) } })) { s in sheet(s) }
    .sheet(isPresented: Binding(get: { state.screen == .section && state.section == .customize && state.customize.sheet != nil },
                                set: { if !$0 { actions.customize.cancelDraft() } })) {
      if let d = state.customize.sheet { CustomizeProjectSheet(draft: d, actions: actions.customize) }
    }
  }

  /// Wartość po prawej w nagłówku (Multiplayer: stan z kropką i hamulcem jak w panelu).
  @ViewBuilder private var trailing: some View {
    if state.screen == .section, state.section == .multiplayer, let m = state.multiplayer {
      MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .state)
    } else if !state.header.value.isEmpty {
      Text(verbatim: state.header.value).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).truncationMode(.tail)
    }
  }

  /// Zmiana tego, co ma fokus (przewinięcie do wiersza z fokusem).
  private var focusToken: String {
    switch (state.screen, state.section) {
    case (.list, _): return "list \(state.section.rawValue)"
    case (.section, .multiplayer): return "mp \(state.multiplayer.map { String(describing: $0.focus) } ?? "")"
    case (.section, .models): return "models \(state.models.title) \(state.models.lines.count)"
    case (.section, .about): return "about \(state.about?.lines.first { $0.focused }?.row.rawValue ?? "")"
    default: return "\(state.section.rawValue) \(state.row) \(state.rowId ?? "") \(state.editing ?? "")"
    }
  }

  @ViewBuilder private var content: some View {
    switch state.screen {
    case .list: list
    case .section:
      switch state.section {
      case .multiplayer:
        if let m = state.multiplayer { MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .lines) }
      case .models: ModelsSettingsView(pane: state.models, actions: actions.models, part: .lines)
      case .about:
        if let m = state.about { AboutSettingsView(model: m, actions: actions.about, part: .lines) }
      default: SettingsRowsView(model: SettingsRows.model(state, actions), state: state, actions: actions)
      }
    }
  }

  // MARK: lista sekcji

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(state.sections) { s in
        SettingsRowView(label: s.listName, value: state.listValue(s), focused: s == state.section)
          .settingsFocus(s == state.section)
          .contentShape(Rectangle())
          // Lista to nawigacja: jeden klik otwiera sekcję.
          .onTapGesture { actions.select(s) }
          .accessibilityElement(children: .combine)
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { actions.select(s) }
      }
    }
  }

  // MARK: linia klawiszy

  @ViewBuilder private var keyLine: some View {
    switch state.screen {
    case .list:
      SurfaceKeyLine(line: GlaukaKeyLine([GlaukaSurface.Key("↑↓", "section"), GlaukaSurface.Key("↵", "open")],
                                         [GlaukaSurface.Key("", "set up ›")]), singleGap: true) { k in
        switch k.key {
        case "↵": actions.select(state.section)
        case "↑↓": SettingsKeys.move(1, state: state, actions: actions)
        default: actions.command(.openSetup)
        }
      }
    case .section:
      switch state.section {
      case .multiplayer:
        if let m = state.multiplayer { MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .keys) }
      case .models: ModelsSettingsView(pane: state.models, actions: actions.models, part: .keys)
      case .about:
        if let m = state.about { AboutSettingsView(model: m, actions: actions.about, part: .keys) }
      default:
        SettingsRowsView.keyLine(SettingsRows.model(state, actions), state: state, actions: actions)
      }
    }
  }

  // MARK: arkusze

  @ViewBuilder private func sheet(_ s: SettingsSheet) -> some View {
    let r = actions.remote
    switch s {
    case .remoteEnable:
      RemoteEnableSheet(turnOn: { r.setEnabled(true); actions.nav(.sheet(nil)) }, cancel: { actions.nav(.sheet(nil)) })
    case .remotePassword:
      RemotePasswordSheet(save: { pw in if r.setPassword(pw) { actions.nav(.sheet(nil)); return true }; return false },
                          copy: r.copy, cancel: { actions.nav(.sheet(nil)) })
    case .remoteReset:
      RemoteResetSheet(reset: { r.reset(); actions.nav(.sheet(nil)) }, cancel: { actions.nav(.sheet(nil)) })
    }
  }

  // MARK: teksty wierszy skrótów

  /// Nazwy wierszy skrótów Glauki (w kolumnie małą literą).
  static let lookShortcutTitle = "Look shortcut"
  static let toggleShortcutTitle = "Show and hide shortcut"
  static let writeShortcutTitle = "Write shortcut"

  /// Sygnet receptionOS (`StatusIcon.pdf` z bundla, wektor). Bez pliku (narzędzia zrzutów, `swift run`) — to, co
  /// ustawi wywołujący, albo nic.
  static var signet: NSImage? = Bundle.main.url(forResource: "StatusIcon", withExtension: "pdf").flatMap { NSImage(contentsOf: $0) }

  static let lookHotkeyOptions: [(String, String)] =
    GlaukaHotkey.choices.map { ($0.storage, $0.display) } + [("off", "Off")]

  /// Galeria 1A: podpis wiersza skrótu pokaż/schowaj; przy zabieranym znaku zdanie z projektu §3.
  static func toggleHotkeySub(_ hk: GlaukaHotkey?, types: String?) -> String {
    GlaukaHotkey.toggleSub(hk, typed: types)
  }

  /// Podpis wiersza skrótu: co robi, a gdy kombinacja wpisuje znak na tym układzie — że Glauka go zabiera.
  static func lookHotkeySub(_ hk: GlaukaHotkey?, types: String?) -> String {
    guard let hk else { return "No shortcut. Glauka looks only when you ask her." }
    if let s = hk.settingsSentence(typed: types) { return s }
    return "\(hk.display) shows Glauka the window in front."
  }
}

/// Wiersz 22 pt: nazwa 28 pt od krawędzi czerni (kolumna znaku), jedna wartość po prawej; z fokusem jedyne wypełnienie.
struct SettingsRowView: View {
  let label: String
  var value: String = ""
  var valueTone: MPTone = .tx2
  var focused = false
  var enabled = true

  var body: some View {
    HStack(spacing: 0) {
      // Gdy obie strony się nie mieszczą, ustępuje dłuższa.
      Text(verbatim: label).foregroundStyle(enabled ? SurfaceUI.text : SurfaceUI.muted).lineLimit(1).truncationMode(.tail)
        .layoutPriority(label.count > value.count ? 0 : 1)
      Spacer(minLength: SurfaceTokens.dotToName)
      Text(verbatim: value).foregroundStyle(enabled ? MPSurface.color(valueTone) : SurfaceUI.muted).lineLimit(1)
        .truncationMode(.middle)
        .layoutPriority(label.count > value.count ? 1 : 0)
    }
    .font(SurfaceUI.body())
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(height: SurfaceTokens.rowHeight)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(focused ? SurfaceUI.highlight : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
  }
}

extension View {
  /// Wiersz z fokusem: kotwica przewijania kolumny.
  func settingsFocus(_ on: Bool) -> some View {
    background { if on { Color.clear.id(SettingsScroll<EmptyView>.anchor) } }
  }
}

/// Treść kolumny między nagłówkiem a linią klawiszy: wysokość z treści, najwyżej `cap`; przy nadmiarze przewija się
/// w środku, a zmiana fokusu przewija do wiersza z fokusem.
struct SettingsScroll<Content: View>: View {
  static var anchor: String { "settings-focus" }
  let cap: CGFloat
  let focus: String
  @ViewBuilder var content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    // Treść, która się mieści, stoi bez widoku przewijania (pierwszy klik w nieaktywne okno trafia w wiersz);
    // dopiero nadmiar przewija się w środku.
    if height <= cap {
      measured
    } else {
      // Wypełnienie wiersza z fokusem wystaje poza kolumnę: obszar przewijania jest o tyle szerszy.
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: true) { measured.padding(.horizontal, WindowTokens.focusOutset) }
          .frame(height: cap)
          .padding(.horizontal, -WindowTokens.focusOutset)
          .onAppear { proxy.scrollTo(Self.anchor, anchor: .center) }
          .onChange(of: focus) { _, _ in withAnimation(nil) { proxy.scrollTo(Self.anchor, anchor: .center) } }
      }
    }
  }

  private var measured: some View {
    VStack(alignment: .leading, spacing: 0) { content.environment(\.settingsScrolling, height > cap) }
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .background(GeometryReader { g in Color.clear.preference(key: SettingsScrollHeight.self, value: g.size.height) })
      .onPreferenceChange(SettingsScrollHeight.self) { height = $0 }
  }
}

private struct SettingsScrollingKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// Treść kolumny jest wyższa niż pułap i przewija się (`SettingsScroll`).
  var settingsScrolling: Bool {
    get { self[SettingsScrollingKey.self] }
    set { self[SettingsScrollingKey.self] = newValue }
  }
}

private struct SettingsScrollHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: okno klasyczne

/// Kolory i kroje okna klasycznego (`WindowTokens.Classic`).
enum SettingsClassicUI {
  typealias T = WindowTokens.Classic
  static let fill = T.fill.color
  static let side = T.side.color
  static let sideOn = T.sideOn.color
  static let line = T.line.color
  static let rowLine = T.rowLine.color
  static let text = T.text.color
  static let sideText = T.sideText.color
  static let muted = T.muted.color
  static let on = T.on.color

  static func body(_ w: Font.Weight = .regular) -> Font { WidgetUI.sans(T.bodySize, w) }
  static func help() -> Font { .system(size: T.helpSize) }
  static func title() -> Font { WidgetUI.sans(T.titleSize, .bold) }
}

/// Okno klasyczne: pasek boczny stron i strona w przewijanym obszarze treści.
struct SettingsClassicView: View {
  let state: SettingsState
  let actions: SettingsActions
  typealias UI = SettingsClassicUI

  var body: some View {
    VStack(spacing: 0) {
      Rectangle().fill(UI.line).frame(height: 1)
      content
    }
    .background(UI.fill)
  }

  private var content: some View {
    HStack(spacing: 0) {
      sidebar
      Rectangle().fill(UI.line).frame(width: 1)
      VStack(alignment: .leading, spacing: 0) {
        ScrollView(.vertical) {
          page
            .padding(.top, WindowTokens.Classic.pageTop)
            .padding(.horizontal, WindowTokens.Classic.pageSide)
            .padding(.bottom, WindowTokens.Classic.pageTop)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if state.widget.keyHints, let keys = keyLine {
          keys.padding(.horizontal, WindowTokens.Classic.pageSide).padding(.vertical, 8)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(minWidth: WindowTokens.Classic.size.width, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    .background(UI.fill)
    .environment(\.surfaceKeyHints, state.widget.keyHints)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(SettingsPage.sidebar) { p in
        Button { actions.selectPage(p) } label: {
          HStack(spacing: 0) {
            Text(verbatim: p.title).font(UI.body(p == state.page ? .semibold : .regular))
              .foregroundStyle(p == state.page ? UI.text : UI.sideText)
            Spacer(minLength: 0)
          }
          .padding(.vertical, 7).padding(.horizontal, 10)
          .background(RoundedRectangle(cornerRadius: WindowTokens.Classic.sideRadius, style: .continuous)
            .fill(p == state.page ? UI.sideOn : Color.clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(p == state.page ? [.isButton, .isSelected] : .isButton)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 10).padding(.horizontal, 8)
    .frame(width: WindowTokens.Classic.sidebarWidth)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(UI.side)
  }

  /// Tytuł strony (w ustawieniach dodatku: nazwa dodatku z powrotem „‹ Plugins” nad nią) i jej sekcje.
  @ViewBuilder private var page: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let p = state.pluginDetail {
        Button { actions.openPlugin(nil) } label: {
          Text(verbatim: "‹ Plugins").font(UI.body()).foregroundStyle(UI.muted).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 6)
        Text(verbatim: SettingsWording.title(Plugins.info(p).title)).font(UI.title()).foregroundStyle(UI.text)
      } else {
        Text(verbatim: state.page.title).font(UI.title()).foregroundStyle(UI.text)
      }
      if let line = state.agentShown {
        Text(verbatim: line).font(UI.body()).foregroundStyle(UI.muted).padding(.top, 4)
      }
      let shown = state.shown
      ForEach(Array(shown.enumerated()), id: \.element) { i, s in
        VStack(alignment: .leading, spacing: 0) {
          if shown.count > 1, s.title != state.page.title {
            Text(verbatim: SettingsWording.title(s.title)).font(UI.body(.semibold)).foregroundStyle(UI.muted)
              .padding(.top, i == 0 ? 14 : 22).padding(.bottom, 2)
          }
          section(s).padding(.top, shown.count > 1 ? 0 : 6)
        }
      }
    }
  }

  @ViewBuilder private func section(_ s: SettingsSection) -> some View {
    switch s {
    case .multiplayer:
      if let m = state.multiplayer {
        VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
          MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .state)
          MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .lines)
          MultiplayerSettingsView(model: m, actions: actions.multiplayer, part: .keys, header: false)
        }
        .padding(.top, 6)
      }
    case .models:
      VStack(alignment: .leading, spacing: SurfaceTokens.keyLineTop) {
        if state.models.screen == .calls {
          Button { actions.models.key(.escape, false) } label: {
            Text(verbatim: "‹ Models").font(UI.body()).foregroundStyle(UI.muted).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.bottom, 6)
        }
        // Wiersze okna klasycznego (listy wyboru, „Details”), bez kolumny maszynowej i linii klawiszy.
        SettingsClassicRows(model: SettingsRows.model(state.with(section: .models), actions), section: .models, state: state,
                            actions: actions)
      }
      .padding(.top, 6)
    case .about:
      if let m = state.aboutClassic { AboutClassicView(model: m, actions: actions.about).padding(.top, 6) }
    default:
      SettingsClassicRows(model: SettingsRows.model(state.with(section: s), actions), section: s, state: state,
                          actions: actions)
    }
  }

  /// Legenda klawiszy sekcji z fokusem (tylko przy „Show keyboard hints”); sekcje z własną linią mają ją pod sobą.
  private var keyLine: AnyView? {
    guard state.shown.contains(state.section) else { return nil }
    switch state.section {
    case .multiplayer, .models, .about: return nil
    default:
      return AnyView(SettingsRowsView.keyLine(SettingsRows.model(state, actions), state: state, actions: actions))
    }
  }
}
