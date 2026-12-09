// Settings › Plugins › Multiplayer w oknie klasycznym: części strony z `MultiplayerSettingsClassic` (MOCore) w palecie
// okna i komponentach innych stron (wiersz z nazwą, opisem i kontrolką po prawej, przełącznik `SettingsSwitchStyle`,
// przyciski w wierszu, kreski między wierszami). Kolejność: Status (zdanie i przełącznik Multiplayera), Waiting for
// you (karty decyzji z kodem i przyciskami, widoczne bez fokusu), Connected (My Macs, People: klik w wiersz rozwija
// szczegóły i przyciski), Invite (link, Mac po adresie, parowanie kodem zwinięte, „Let people reach this Mac”), This
// week, Connection details (zwinięte). Ekrany pod stroną (osoba, pytanie od osoby, prośba do agenta) w tym samym stylu:
// pełne zdania, stan słowami, każda pozycja modelu jako przycisk-kapsułka. Czcionka systemowa; krój maszynowy tylko dla kodu, adresu, linku i polecenia.
// Bez słów o klawiszach; klawiatura działa dalej po cichu (okno przekazuje klawisze panelowi). Żaden przycisk zgody
// ani przełącznik nie bierze fokusu klawiatury (`mpControl`, decyzja: `MultiplayerSettingsClassic.takesKeyboardFocus`),
// więc Enter i spacja ich nie uruchomią; żaden przycisk nie jest domyślny.
// Widok niczego nie robi sam: kliknięcia idą do `MultiplayerSettingsActions` (`MultiplayerPanel`), liczby „This week”
// z `MultiplayerWeekBox` (odczyty lokalnej usługi, bez wysyłki). Przy wyłączonym Multiplayerze strona pokazuje
// i „Create invite link”, i pole wklejenia: oba kliknięcia są gestem włączenia, a link albo dołączenie rusza dopiero
// przy nasłuchu. „Let people reach this Mac” (`MultiplayerServeModel`) uruchamia polecenie Tailscale wyłącznie po
// kliknięciu człowieka: przełącznik w wierszu, „Create invite link” albo „Connect” na karcie wklejonego linku (te dwa
// przyciski włączają wejście w tym samym kliknięciu, gdy jest wyłączone; mówi to jedno zdanie przy przycisku). Przy
// błędzie polecenie stoi do skopiowania przy klikniętym przycisku, a przełącznik zostaje wyłączony.
import AppKit
import Combine
import MOCore
import SwiftUI

/// Liczby „This week” dla strony: odczyt `GET outbox` i `GET inbox` przy otwartej stronie z nasłuchującym
/// Multiplayerem, najczęściej co 15 s. W przebiegu testów bez czytnika (nic nie idzie na port usługi).
final class MultiplayerWeekBox: ObservableObject {
  static let shared = MultiplayerWeekBox()
  /// nil = bez odczytów (testy, uprząż kadrów); uprząż wpisuje `week` sama.
  static var reader: MultiplayerWeekReader? = TestRun.isActive ? nil : MultiplayerWeekReader(
    client: MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port })))
  static let interval: TimeInterval = 15

  @Published var week: MultiplayerWeek?
  private var reading = false
  private var lastRead: Date?

  func refresh(force: Bool = false) {
    guard let r = Self.reader, !reading else { return }
    if !force, let t = lastRead, Date().timeIntervalSince(t) < Self.interval { return }
    reading = true
    lastRead = Date()
    r.read { [weak self] w in
      guard let self else { return }
      self.reading = false
      if let w, w != self.week { self.week = w }
    }
  }
}

/// Link z zaproszeniem i wiersz Tailscale strony: stan tylko w pamięci procesu aplikacji. Link znika przy zamknięciu
/// okna ustawień i przy zejściu ze strony (`forget`). W przebiegu testów nic nie idzie na port usługi i nic nie
/// uruchamia Tailscale (atrapy).
final class MultiplayerInviteBox: ObservableObject {
  /// Jedno na proces; uprząż kadrów podstawia pudełko z atrapami.
  static var shared = MultiplayerInviteBox()

  @Published private(set) var rev = 0
  let invite: MultiplayerInviteModel
  let serve: MultiplayerServeModel
  /// Który przycisk ostatnio włączał wejście (przy nim stoi wynik, gdy się nie udało); nil = przełącznik w wierszu.
  enum ReachFrom: Equatable { case create, connect }
  var reachFrom: ReachFrom?
  private var closing: NSObjectProtocol?

  init(invite: MultiplayerInviteModel = MultiplayerInviteBox.liveInvite(), serve: MultiplayerServeModel = MultiplayerInviteBox.liveServe()) {
    self.invite = invite
    self.serve = serve
    invite.onChange = { [weak self] in self?.rev += 1 }
    serve.onChange = { [weak self] in self?.rev += 1 }
    closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) {
      [weak self] n in
      if n.object is SettingsPanelWindow { self?.invite.forget() }
    }
  }

  static func liveInvite() -> MultiplayerInviteModel {
    let transport: MultiplayerTransport = TestRun.isActive ? Refusing() : LocalMultiplayerTransport(port: { AppConfig.paths.port })
    return MultiplayerInviteModel(client: MultiplayerClient(transport: transport), copy: { t in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(t, forType: .string)
    }, log: { log($0) })
  }

  static func liveServe() -> MultiplayerServeModel {
    TestRun.isActive
      ? MultiplayerServeModel(runner: Refusing(), isExecutable: { _ in false }, log: { _ in })
      : MultiplayerServeModel(log: { log($0) }, store: UserDefaults.standard)
  }

  /// Atrapa dla przebiegu testów: usługa nie odpowiada, Tailscale się nie uruchamia.
  private struct Refusing: MultiplayerTransport, TailscaleRunner {
    func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) { done(.failed) }
    func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? { nil }
  }
}

struct MultiplayerClassicView: View {
  let model: MultiplayerPaneModel
  var actions = MultiplayerSettingsActions()
  @ObservedObject var week = MultiplayerWeekBox.shared
  @ObservedObject var box = MultiplayerInviteBox.shared
  typealias UI = SettingsClassicUI

  /// „Invite” z Get started: strona otwiera się na części „Invite someone” z fokusem w polu adresu.
  static var pendingInvite = false
  /// Sygnał dla strony, która już stoi w oknie (wtedy ani `onAppear`, ani zmiana modelu jej nie budzą).
  static let invite = PassthroughSubject<Void, Never>()

  /// Klik w przycisk części: `esc` idzie drogą klawisza (najpierw zdejmuje zdanie stanu), reszta to akcja pozycji.
  static func click(_ k: MPKey, _ actions: MultiplayerSettingsActions) {
    if k.stroke == .esc { actions.press(.esc) } else { actions.perform(k.action) }
  }

  /// Powrót z ekranu pod stroną: ta sama droga co `esc` okna.
  static func back(_ actions: MultiplayerSettingsActions) { _ = actions.escape(MPKeyEvent(.escape)) }

  /// Strona przewija się do „Invite someone”, gdy ją ma (Multiplayer włączony i nasłuchuje); inaczej czeka na nią.
  /// Nic nie tworzy: link powstaje dopiero z „Create invite link”.
  static func applyInvite(_ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) -> Bool {
    guard pendingInvite, model.focusOrder.contains(.personField) else { return false }
    pendingInvite = false
    return true
  }

  // MARK: gesty linku i Tailscale (te same wywołania co przyciski widoku)

  /// Stan strony dla „Create invite link”: przełącznik zapisany i usługa słucha.
  static func readiness(_ m: MultiplayerPaneModel) -> (on: Bool, listening: Bool) {
    let listening = MultiplayerSettingsClassic.page(m).group(.week) != nil
    return (listening || m.state.hasPrefix("on"), listening)
  }

  /// Klik „Create invite link”: przy wyłączonym Multiplayerze ten sam gest co „Turn on” (zapis `switch-v1`); przy
  /// wyłączonym „Let people reach this Mac” ten sam klik je włącza (prośba drugiej osoby musi tu dojść).
  static func createLink(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    reach(box, from: .create)
    let r = readiness(model)
    box.invite.create(on: r.on, listening: r.listening) { actions.perform(.turnOn) }
  }

  /// Wejście tego Maca włączone kliknięciem przycisku linku, gdy jest wyłączone (ta sama droga co przełącznik).
  /// Wołane wyłącznie z akcji przycisków „Create invite link” i „Connect”.
  static func reach(_ box: MultiplayerInviteBox, from: MultiplayerInviteBox.ReachFrom) {
    guard box.serve.state != .on, box.serve.state != .working else { return }
    box.reachFrom = from
    box.serve.turnOn()
  }

  /// Zdanie przy przycisku linku, gdy wejście jest wyłączone (nil = włączone, nic nie trzeba mówić).
  static func reachLine(_ box: MultiplayerInviteBox, name: String?) -> String? {
    guard box.serve.state != .on else { return nil }
    return name.map { IC.alsoReach($0) } ?? IC.alsoReachInvite
  }

  /// Klik „Paste”: schowek czytany dopiero teraz.
  static func paste(_ invite: MultiplayerInviteModel, read: () -> String? = { NSPasteboard.general.string(forType: .string) }) {
    invite.paste(read)
  }

  /// Klik „Connect” na karcie linku. Przy wyłączonym Multiplayerze ten sam gest co „Turn on” (zapis `switch-v1`),
  /// a `peers/join` idzie dopiero przy nasłuchu (`pageChanged`); po wysłaniu lista osób czyta się od razu.
  static func connect(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    let invite = box.invite
    guard invite.card != nil else { return }
    reach(box, from: .connect)
    invite.onJoined = { actions.perform(.checkAgain) }
    let r = readiness(model)
    invite.connect(on: r.on, listening: r.listening) { actions.perform(.turnOn) }
  }

  /// Zdanie karty „Connect with”: zapowiada włączenie Multiplayera zawsze, gdy „Connect” je wywoła (ta sama gotowość co
  /// w `connect`), także po nieudanym włączeniu.
  static func cardSentence(_ name: String, _ model: MultiplayerPaneModel) -> String {
    readiness(model).on ? MultiplayerInviteModel.Copy.cardSafe : MultiplayerInviteModel.Copy.turnsOn(name)
  }

  /// Klik „Turn on” w wierszu „Let people reach this Mac” (obok przycisków linku jedyne miejsce widoku, z którego rusza
  /// polecenie Tailscale).
  static func turnOnServe(_ box: MultiplayerInviteBox) {
    box.reachFrom = nil
    box.serve.turnOn()
  }

  /// Otwarcie strony i każda zmiana jej stanu: liczby tygodnia (tylko odczyt) i nasłuch dla linku czekającego na
  /// włączenie. Niczego nie włącza i niczego nie uruchamia.
  static func pageChanged(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel) {
    let r = readiness(model)
    box.invite.listening(r.listening, stuck: stuck(model.state))
  }

  /// Zdanie dla stanu, w którym usługa po włączeniu sama nie zacznie słuchać; nil = czekamy dalej.
  static func stuck(_ state: String) -> String? {
    if state == "on · no address" { return MultiplayerInviteModel.Copy.noTailscale }
    if state.hasPrefix("off · ") || state == "reset key?" || state.hasPrefix("on · port ") {
      return MultiplayerInviteModel.Copy.notOn
    }
    return nil
  }

  /// Stany, w których strona bez nasłuchu proponuje link (wyłączony albo dopiero startuje).
  static func offersLink(_ state: String) -> Bool { state == "experimental · off" || state == "on · starting" }

  /// Polecenie wiersza „Let people reach this Mac”, gdy strona go pokazuje (nil = wiersza na stronie nie ma).
  static func serveCommand(_ m: MultiplayerPaneModel) -> String? {
    for l in m.lines { if case let .command(c) = l { return c } }
    return nil
  }

  /// „Go to Let people reach this Mac”: strona przewija się do wiersza Tailscale (nic nie uruchamia).
  static let toServe = PassthroughSubject<Void, Never>()
  static let serveAnchor = "serve-row"

  private var page: MPClassicPage { MultiplayerSettingsClassic.page(model) }
  private var listening: Bool { page.group(.week) != nil }
  /// „Connection details” rozwinięte kliknięciem (domyślnie zwinięte).
  @State private var detailsOpen = false

  // Modyfikatory ciała wołają tylko odczyty (`pageChanged`, liczby tygodnia), przewijanie i `forget`: nic nie włącza
  // Multiplayera i nie uruchamia Tailscale. Te gesty siedzą wyłącznie w akcjach przycisków i przełączników.
  var body: some View {
    let p = page
    return ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 0) {
        if p.screen { screenHead(p) }
        ForEach(Array(p.groups.enumerated()), id: \.element.part) { i, g in
          group(g, p, first: i == 0).id(g.part.rawValue)
        }
      }
      .onAppear {
        if listening { week.refresh(force: true) }
        Self.pageChanged(box, model)
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
      }
      .onDisappear { box.invite.forget() }
      .onChange(of: model.focusOrder) {
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
        if listening { week.refresh() }
        Self.pageChanged(box, model)
      }
      .onChange(of: model.state) { Self.pageChanged(box, model) }
      .onReceive(Self.invite) { _ in
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
      }
      .onReceive(Self.toServe) { _ in
        withAnimation { proxy.scrollTo(Self.serveAnchor, anchor: .center) }
      }
    }
  }

  // MARK: części

  private func screenHead(_ p: MPClassicPage) -> some View {
    HStack(spacing: 10) {
      Button { Self.back(actions) } label: {
        Text(verbatim: MultiplayerSettingsClassic.backWord).font(UI.body()).foregroundStyle(UI.muted).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .mpControl(.back)
      Spacer(minLength: 10)
      if p.brake == nil || !p.state.isEmpty {
        Text(verbatim: MultiplayerSettingsClassic.screenState(p.state)).font(UI.help()).foregroundStyle(color(p.stateTone))
          .lineLimit(1)
      }
      if let b = p.brake {
        Button { if b.enabled { actions.perform(b.action) } } label: { Text(verbatim: "Stop") }
          .moButton(.secondary, size: .small, arrow: false)
          .mpControl(.key(b.action))
          .disabled(!b.enabled)
          .help(b.help)
          .fixedSize()
      }
    }
    .padding(.bottom, 4)
  }

  @ViewBuilder private func group(_ g: MPClassicGroup, _ p: MPClassicPage, first: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      switch g.part {
      case .status: statusPart(g, p)
      case .waiting:
        heading(g.title, first: first)
        waitingPart(g, p)
      case .connected:
        heading(g.title, first: first)
        connectedPart(g, p)
      case .invite:
        heading(g.title, first: first)
        invitePart(g)
      case .week:
        heading(g.title, first: first)
        weekRows
      case .connection: connectionPart(g, p)
      case .screen: screenPart(g)
      }
    }
  }

  /// Nagłówek części: jak nagłówki sekcji innych stron okna.
  private func heading(_ t: String, first: Bool) -> some View {
    Text(verbatim: t).font(UI.body(.semibold)).foregroundStyle(UI.muted)
      .padding(.top, first ? 4 : 22).padding(.bottom, 2)
  }

  /// Podtytuł w części Connected (My Macs, People).
  private func subheading(_ t: String) -> some View {
    Text(verbatim: t).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 12).padding(.bottom, 2)
  }

  /// Wiersz w stylu stron okna: nazwa (semibold), opis zawsze widoczny, przyciski i przełącznik po prawej.
  private func row<Trailing: View>(_ title: String, help lines: [String], tone: MPTone = .dim,
                                   @ViewBuilder trailing: () -> Trailing) -> some View {
    HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(UI.body(.semibold)).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, h in
          Text(verbatim: h).font(UI.help()).foregroundStyle(tone == .dim ? UI.muted : color(tone))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing()
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
  }

  private var rule: some View { Rectangle().fill(UI.rowLine).frame(height: 1) }

  /// Przełącznik okna (ten sam co na innych stronach); zmiana to kliknięcie, nigdy klawisz.
  private func toggle(_ label: String, _ control: MPControl, on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
    Toggle(isOn: Binding(get: { on }, set: { set($0) })) { Text(verbatim: label) }
      .toggleStyle(SettingsSwitchStyle())
      .labelsHidden()
      .mpControl(control)
      .accessibilityLabel(label)
  }

  // MARK: Status

  @ViewBuilder private func statusPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    let others = g.keys.filter { $0.action != .turnOn && $0.action != .turnOff }
    row(g.title, help: g.intro, tone: p.lists == nil && p.state != "experimental · off" ? .amber : .dim) {
      buttonViews(others, focus: .title)
      if let on = p.switchOn {
        toggle("Multiplayer", .multiplayerSwitch, on: on) { v in
          if let k = g.keys.first(where: { $0.action == (v ? .turnOn : .turnOff) }) { Self.click(k, actions) }
        }
      }
    }
    .padding(.top, 2)
    if let s = g.sentence { sentenceView(s) }
    if p.lists == nil {
      let command = g.lines.compactMap { l -> String? in if case let .command(c) = l { return c } else { return nil } }.first
      if Self.offersLink(model.state) || invite.pending {
        // Bez nasłuchu obie strony linku: zapraszający tworzy link, zaproszony wkleja otrzymany.
        heading(MultiplayerSettingsClassic.Copy.invite, first: false)
        linkMaker
        linkTaker.padding(.top, 18)
      }
      if let command { serveRow(command) }
    }
  }

  private func sentenceView(_ s: MPSide) -> some View {
    Text(verbatim: MultiplayerSettingsClassic.sentence(s.text)).font(UI.help()).foregroundStyle(color(s.tone))
      .fixedSize(horizontal: false, vertical: true).padding(.top, 4).padding(.bottom, 4)
  }

  // MARK: Waiting for you

  @ViewBuilder private func waitingPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    let list = p.lists?.waiting ?? []
    ForEach(Array(list.enumerated()), id: \.element.peerId) { i, e in
      if i > 0 { rule }
      card(e, g)
    }
  }

  /// Karta decyzji: kto, zdania, kod do porównania i przyciski. Widoczna cała bez fokusu.
  private func card(_ e: MPClassicEntry, _ g: MPClassicGroup) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        mark(e)
        Text(verbatim: e.title).font(UI.body(.semibold)).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
          .layoutPriority(1)
        Spacer(minLength: 8)
        Text(verbatim: e.state).font(UI.help()).foregroundStyle(color(e.tone)).lineLimit(1)
      }
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(e.notes.enumerated()), id: \.offset) { _, n in note(n) }
        if e.focused, let s = g.sentence { sentenceView(s) }
        buttonsRow(e.keys + (e.focused ? g.keys.filter { !e.keys.contains($0) } : []), focus: e)
          .padding(.top, 4)
      }
      .padding(.leading, 30)
    }
    .padding(.vertical, 10)
  }

  // MARK: Connected

  @ViewBuilder private func connectedPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    if let l = p.lists {
      ForEach(Array(l.pending.enumerated()), id: \.element.peerId) { _, e in entryRow(e, g); rule }
      subheading(MultiplayerSettingsClassic.Copy.myMacs)
      ForEach(Array(l.macsNotes.enumerated()), id: \.offset) { _, n in note(n) }
      row(MultiplayerSettingsClassic.Copy.ownPrompts,
          help: [l.ownControl ? "Your Macs that have a role can type prompts into your agents here."
                              : "Off: your other Macs can’t type prompts here."]) {
        toggle(MultiplayerSettingsClassic.Copy.ownPrompts, .ownPromptsSwitch, on: l.ownControl) { v in
          if model.focus != .ownControl { actions.focus(.ownControl) }
          actions.perform(v ? .armOwnControl : .ownControl(false))
        }
      }
      if model.focus == .ownControl {
        VStack(alignment: .leading, spacing: 4) {
          if l.ownArmed {
            Text(verbatim: MultiplayerSettingsClassic.Copy.ownArmed).font(UI.help()).foregroundStyle(UI.text)
              .fixedSize(horizontal: false, vertical: true)
          }
          if let s = g.sentence { sentenceView(s) }
          if l.ownArmed || g.sentence != nil { buttonsRow(g.keys, focus: nil).padding(.vertical, 4) }
        }
      }
      ForEach(Array(l.macs.enumerated()), id: \.element.peerId) { _, e in rule; entryRow(e, g) }

      subheading(MultiplayerSettingsClassic.Copy.people)
      row(MultiplayerSettingsClassic.Copy.questions,
          help: [l.acceptRequests ? "People you pair with can ask you questions here." : "Off: no one can ask you."]) {
        toggle(MultiplayerSettingsClassic.Copy.questions, .questionsSwitch, on: l.acceptRequests) { v in
          if model.focus != .peopleSwitch { actions.focus(.peopleSwitch) }
          actions.perform(.acceptRequests(v))
        }
      }
      ForEach(Array(l.peopleNotes.enumerated()), id: \.offset) { _, n in note(n) }
      if model.focus == .peopleSwitch, let s = g.sentence {
        sentenceView(s)
        buttonsRow(g.keys.filter { if case .acceptRequests = $0.action { return false } else { return true } }, focus: nil)
      }
      ForEach(Array(l.people.enumerated()), id: \.element.peerId) { _, e in rule; entryRow(e, g) }
      if l.people.isEmpty {
        Text(verbatim: MultiplayerSettingsClassic.Copy.noOne).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 4)
      }
    }
  }

  /// Wiersz Maca, osoby albo pary z linku: klik rozwija szczegóły i przyciski (te same pozycje co linia klawiszy
  /// wiersza z fokusem). Para z linku ma swoje zdanie i „Cancel invite” od razu.
  private func entryRow(_ e: MPClassicEntry, _ g: MPClassicGroup) -> some View {
    let open = e.focused || e.kind == .pending
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        mark(e)
        Text(verbatim: e.name).font(UI.body(.semibold)).foregroundStyle(e.dimmed ? UI.muted : UI.text).lineLimit(1)
          .layoutPriority(1)
        Text(verbatim: e.detail).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail)
          .layoutPriority(-1)
        Spacer(minLength: 6)
        if e.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
        Text(verbatim: e.state).font(UI.help()).foregroundStyle(color(e.tone)).lineLimit(1).layoutPriority(2)
        if e.kind != .pending {
          Image(systemName: e.focused ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(UI.muted).frame(width: 10)
        }
      }
      .padding(.vertical, WindowTokens.Classic.rowPad)
      .contentShape(Rectangle())
      .onTapGesture { if !e.focused && e.kind != .pending { actions.focus(e.focus) } }
      if open {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(e.notes.enumerated()), id: \.offset) { _, n in note(n) }
          if e.focused, let s = g.sentence { sentenceView(s) }
          buttonsRow(e.focused ? g.keys : e.keys, focus: e).padding(.top, 2)
        }
        .padding(.leading, 30).padding(.bottom, 10)
      }
    }
    .settingsFocus(e.focused)
  }

  /// Znak pary: Mac = znak maszyny, osoba = głowa (prawdziwa grafika), para z linku = pusty krąg.
  @ViewBuilder private func mark(_ e: MPClassicEntry) -> some View {
    switch e.kind {
    case .mac:
      MachineMark(label: String(e.name.prefix(1)).uppercased(), dimmed: e.dimmed).frame(width: 22, height: 18)
    case .person:
      PersonHead(head: e.head ?? MPHead(metal: "patina", outline: true)).frame(width: 22, height: 18)
    case .pending:
      Circle().strokeBorder(UI.muted, lineWidth: 1).frame(width: 12, height: 12).frame(width: 22, height: 18)
    }
  }

  @ViewBuilder private func note(_ n: MPClassicNote) -> some View {
    switch n.style {
    case .text:
      Text(verbatim: n.text).font(UI.help()).foregroundStyle(n.tone == .dim ? UI.muted : color(n.tone))
        .fixedSize(horizontal: false, vertical: true)
    case .warning:
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 10, weight: .semibold)).foregroundStyle(MPSurface.amber)
        Text(verbatim: n.text).font(UI.help()).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
      }
    case .code, .oldCode, .value:
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: n.label ?? "").font(UI.help()).foregroundStyle(UI.muted).frame(width: 100, alignment: .leading)
        Text(verbatim: n.text)
          .font(n.style == .code ? MPSurface.mono(15, .semibold) : (n.style == .oldCode ? MPSurface.mono(13) : UI.help()))
          .foregroundStyle(n.style == .oldCode ? UI.muted : color(n.tone))
          .strikethrough(n.style == .oldCode, color: UI.muted)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 6)
        if let r = n.right { Text(verbatim: r).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1) }
      }
      .padding(.vertical, n.style == .value ? 0 : 2)
    }
  }

  // MARK: Invite

  /// Link (zapraszający i zaproszony), Mac po adresie, parowanie kodem zwinięte, wiersz Tailscale.
  @ViewBuilder private func invitePart(_ g: MPClassicGroup) -> some View {
    let _ = box.rev
    let field = g.lines.first { if case .field = $0 { return true } else { return false } }
    let codeLines = g.lines.filter { if case .field = $0 { return false } else { return true } }
    linkMaker.padding(.top, 2)
    linkTaker.padding(.top, 18)
    if let field, case let .field(text, _) = field {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: MultiplayerSettingsClassic.Copy.addMac).font(UI.body(.semibold)).foregroundStyle(UI.text)
        Text(verbatim: MultiplayerSettingsClassic.Copy.addMacHelp).font(UI.help()).foregroundStyle(UI.muted)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          line(field)
          Button { if model.focus != .field { actions.focus(.field) }; actions.perform(.invite) } label: { Text(verbatim: "Invite") }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
            .mpControl(.key(.invite))
            .disabled(MultiplayerPane.normalizeAddress(text) == nil)
        }
        if model.focus == .field, let s = g.sentence { sentenceView(s) }
      }
      .padding(.top, 18)
    }
    let open = codeOpen(g)
    Button { invite.codeOpen.toggle() } label: {
      HStack(spacing: 6) {
        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(UI.muted).frame(width: 12)
        Text(verbatim: IC.codeToggle).font(UI.body()).foregroundStyle(MPSurface.tx2)
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .mpControl(.disclosure)
    .padding(.top, 18).padding(.vertical, 4)
    .accessibilityLabel(IC.codeToggle)
    if open {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(g.intro.enumerated()), id: \.offset) { _, t in
          Text(verbatim: t).font(UI.help()).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 2)
        }
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(codeLines.enumerated()), id: \.offset) { _, l in line(l) }
        }
        .padding(.top, 6)
        if model.focus != .field, let s = g.sentence { sentenceView(s) }
        if model.focus != .field, !g.keys.isEmpty { buttonsRow(g.keys, focus: nil).padding(.top, 4) }
      }
      .padding(.leading, 18)
    }
    if let c = Self.serveCommand(model) { serveRow(c) }
  }

  // MARK: Connection details

  @ViewBuilder private func connectionPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    Button { detailsOpen.toggle() } label: {
      HStack(spacing: 6) {
        Image(systemName: detailsOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(UI.muted).frame(width: 12)
        Text(verbatim: g.title).font(UI.body(.semibold)).foregroundStyle(UI.muted)
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .mpControl(.disclosure)
    .padding(.top, 22).padding(.bottom, 2)
    .accessibilityLabel(g.title)
    if detailsOpen {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(g.lines.enumerated()), id: \.offset) { _, l in
          if case .command = l { EmptyView() } else { line(l) }
        }
        if p.lists?.newKey == true {
          Text(verbatim: "This Mac has a new key. Paired Macs will ask you to compare the code again.").font(UI.help())
            .foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        buttonsRow(g.keys, focus: nil).padding(.top, 8)
      }
      .padding(.leading, 18)
    }
  }

  // MARK: ekran pod stroną (pytanie, osoba, prośba do agenta)

  /// Ekran w słowach okna (`MultiplayerSettingsClassic.screenItems`): pełne zdania zawijane przez układ, stan słowami,
  /// czas do wygaśnięcia i każda pozycja modelu jako przycisk-kapsułka ze słowem. Pola piszą się jak dotąd (klawisze
  /// idą do panelu); przyciski wysyłki i zgody nie biorą fokusu klawiatury (`mpControl`).
  @ViewBuilder private func screenPart(_ g: MPClassicGroup) -> some View {
    Text(verbatim: g.title).font(UI.body(.semibold)).foregroundStyle(UI.text).padding(.top, 4).padding(.bottom, 4)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in screenItem(item) }
    }
    if let s = g.sentence {
      Text(verbatim: s.text).font(UI.help()).foregroundStyle(color(s.tone))
        .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
    }
    if let side = g.side {
      Text(verbatim: side.text).font(UI.help()).foregroundStyle(side.tone == .dim ? UI.muted : color(side.tone))
        .padding(.top, 6)
    }
    if !g.keys.isEmpty { screenButtons(g.keys).padding(.top, 10) }
  }

  @ViewBuilder private func screenItem(_ item: MPScreenItem) -> some View {
    switch item {
    case let .line(l): line(l)
    case let .sentence(t, tone):
      Text(verbatim: t).font(UI.help()).foregroundStyle(tone == .dim ? UI.muted : color(tone))
        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
    case let .reveal(t, b, f):
      HStack(spacing: 10) {
        Text(verbatim: t).font(UI.help()).foregroundStyle(UI.muted)
        Button { actions.focus(f) } label: { Text(verbatim: b) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.reveal)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
    }
  }

  /// Przyciski ekranu: każda pozycja modelu jako kapsułka z obrysem; ta sama droga co klawisz pozycji
  /// (`MultiplayerClassicView.click`). Wysyłka, odpowiedź, odmowa i zgoda nie biorą fokusu klawiatury.
  private func screenButtons(_ keys: [MPKey]) -> some View {
    HStack(spacing: 8) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, q in
        Button { Self.click(q, actions) } label: { Text(verbatim: MultiplayerSettingsClassic.word(q)) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.key(q.action))
          .accessibilityLabel(MultiplayerSettingsClassic.word(q))
      }
      Spacer(minLength: 0)
    }
  }

  // MARK: Invite someone (link z zaproszeniem)

  private typealias IC = MultiplayerInviteModel.Copy
  private var invite: MultiplayerInviteModel { box.invite }

  /// Zapraszający: przycisk, potem zdanie, link w polu, „Copy link” i „New link”.
  @ViewBuilder private var linkMaker: some View {
    let _ = box.rev
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: IC.intro).font(help).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 8)
      switch invite.stage {
      case .none, .failed:
        Button { Self.createLink(box, model, actions) } label: { Text(verbatim: IC.create) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.createLink)
        if let line = Self.reachLine(box, name: nil) {
          Text(verbatim: line).font(help).foregroundStyle(UI.muted).lineLimit(1).padding(.top, 6)
        }
        if case let .failed(t) = invite.stage {
          Text(verbatim: t).font(help).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        }
      case .making:
        Text(verbatim: IC.making).font(help).foregroundStyle(MPSurface.tx2).padding(.vertical, 4)
      case let .made(l):
        Text(verbatim: IC.made).font(UI.body()).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
        Text(verbatim: l.text).font(code()).foregroundStyle(MPSurface.tx2).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8).padding(.vertical, 6)
          .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
          .padding(.vertical, 6)
        HStack(spacing: 8) {
          Button { invite.copyLink() } label: { Text(verbatim: invite.copied ? IC.copied : IC.copyLink) }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline().accessibilityLabel(IC.copyLink)
            .mpControl(.copy)
          Button { invite.newLink() } label: { Text(verbatim: IC.newLink) }
            .moButton(.quiet, size: .small, arrow: false).fixedSize()
            .mpControl(.newLink)
            .help("The link above stops working and a new one is made")
          Spacer(minLength: 0)
        }
      }
      if box.reachFrom == .create { reachFailure }
    }
  }

  /// Włączenie wejścia z przycisku linku się nie udało: dzisiejsze zdanie i polecenie do skopiowania przy tym przycisku
  /// (przełącznik w wierszu zostaje wyłączony).
  @ViewBuilder private var reachFailure: some View {
    if case let .failed(t) = box.serve.state {
      Text(verbatim: t).font(help).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 8)
      commandBox(Self.serveCommand(model) ?? MultiplayerPane.command("tailscale"))
    }
  }

  /// Zaproszony: pole, „Paste”, karta „Connect with” (nazwa i Mac w osobnych wierszach) i zdanie wyniku; po wysłaniu,
  /// gdy wejście tego Maca nie jest włączone stąd, jedno zdanie i przycisk do wiersza „Let people reach this Mac”.
  @ViewBuilder private var linkTaker: some View {
    let _ = box.rev
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: IC.pasteTitle).font(UI.body(.semibold)).foregroundStyle(UI.text).padding(.bottom, 4)
      HStack(spacing: 8) {
        TextField("", text: Binding(get: { invite.field }, set: { invite.setField($0) }),
                  prompt: Text(verbatim: "modularos://join#…").foregroundColor(UI.muted))
          .textFieldStyle(.plain).font(code()).foregroundStyle(UI.text).lineLimit(1)
          .padding(.horizontal, 8).frame(height: 26)
          .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
          .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(WindowTokens.Classic.controlLine.color, lineWidth: 1))
          .focusEffectDisabled()
          .disabled(invite.joining)
        Button { Self.paste(invite) } label: { Text(verbatim: IC.paste) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline().disabled(invite.joining)
          .mpControl(.paste)
      }
      // W czasie „Connecting…” pole i „Paste” stoją: karta z kliknięciem się nie podmienia (model i tak zdejmuje
      // czekanie przy zmianie pola).
      if let name = invite.cardName, let host = invite.cardHost {
        VStack(alignment: .leading, spacing: 4) {
          Text(verbatim: IC.cardHead).font(UI.body(.semibold)).foregroundStyle(UI.text)
          cardRow(IC.nameLabel, Text(verbatim: name).font(UI.body(.semibold)).foregroundStyle(UI.text))
          cardRow(IC.macLabel, Text(verbatim: host).font(code()).foregroundStyle(MPSurface.tx2))
          Text(verbatim: Self.cardSentence(name, model)).font(help)
            .foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
          HStack(spacing: 8) {
            Button { Self.connect(box, model, actions) } label: { Text(verbatim: invite.joining ? "Connecting…" : IC.connect) }
              .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline().disabled(invite.joining)
              .mpControl(.connectLink)
            Button { invite.cancelCard() } label: { Text(verbatim: IC.cancel) }
              .moButton(.quiet, size: .small, arrow: false).fixedSize()
              .mpControl(.cancel)
            Spacer(minLength: 0)
          }
          .padding(.top, 4)
          if let line = Self.reachLine(box, name: name) {
            Text(verbatim: line).font(help).foregroundStyle(UI.muted).lineLimit(1).padding(.top, 2)
          }
        }
        .padding(.top, 10)
      }
      if box.reachFrom == .connect { reachFailure }
      if let s = invite.sentence {
        Text(verbatim: s.text).font(help).foregroundStyle(color(s.tone)).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 8)
      }
      if let who = invite.asked, box.serve.state != .on {
        Text(verbatim: IC.reach(who)).font(help).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 6)
        if Self.serveCommand(model) != nil {
          Button { Self.toServe.send() } label: { Text(verbatim: IC.reachButton) }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline().padding(.top, 6)
            .mpControl(.jump)
        } else {
          // Strona z osobą na liście nie ma już wiersza Tailscale: stoi tutaj, z tym samym przełącznikiem.
          serveRow(MultiplayerPane.command("tailscale"))
        }
      }
    }
  }

  /// Wiersz karty z podpisem po lewej („Name”, „Mac”).
  private func cardRow(_ label: String, _ value: some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: label).font(help).foregroundStyle(UI.muted).frame(width: 52, alignment: .leading)
      value.fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
  }

  /// Parowanie kodem rozwinięte: na kliknięcie albo samo, gdy coś w nim czeka (fokus w polu, zdanie stanu).
  private func codeOpen(_ g: MPClassicGroup) -> Bool {
    invite.codeOpen || (g.sentence != nil && model.focus != .field) || model.focus == .personField || model.focus == .personName
  }

  // MARK: Let people reach this Mac (tailscale serve jednym kliknięciem)

  private typealias SM = MultiplayerServeModel

  /// Wiersz z przełącznikiem: włączenie uruchamia `tailscale serve` (tylko to kliknięcie), wyłączenie je zdejmuje.
  @ViewBuilder private func serveRow(_ command: String) -> some View {
    let _ = box.rev
    let st = box.serve.state
    VStack(alignment: .leading, spacing: 4) {
      rule.padding(.top, 18)
      row(SM.title, help: [SM.explain, SM.sharing]) {
        if st == .working {
          Text(verbatim: "Working…").font(help).foregroundStyle(MPSurface.tx2)
        } else {
          toggle(SM.title, .reachSwitch, on: st == .on) { v in
            if v { Self.turnOnServe(box) } else { box.serve.turnOff() }
          }
        }
      }
      // Wynik włączenia z przycisku linku stoi przy tym przycisku; tutaj tylko wynik kliknięcia przełącznika.
      if case let .failed(t) = st, box.reachFrom == nil || t == SM.offRefused {
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
        commandBox(t == SM.offRefused ? Self.offCommand(command) : command, copyOff: t == SM.offRefused)
      }
      Button { NSWorkspace.shared.open(SM.sharingURL) } label: {
        Text(verbatim: SM.sharingLink).font(help).foregroundStyle(MPSurface.tx2).underline()
      }
      .buttonStyle(.plain)
      .mpControl(.tailscaleSharing)
    }
    .padding(.bottom, 6)
    .id(Self.serveAnchor)
  }

  /// Polecenie wyłączenia z tą samą nazwą programu co polecenie włączenia.
  static func offCommand(_ command: String) -> String {
    let on = " " + MultiplayerServe.onArguments.joined(separator: " ")
    let name = command.hasSuffix(on) ? String(command.dropLast(on.count)) : "tailscale"
    return MultiplayerServeModel.offCommand(name)
  }

  private func commandBox(_ c: String, copyOff: Bool = false) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(verbatim: c).font(code()).foregroundStyle(MPSurface.tx2).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
      Button {
        if copyOff { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
        else { actions.perform(.copyCommand) }
      } label: { Text(verbatim: "Copy") }
        .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
        .mpControl(.copy)
        .accessibilityLabel("Copy command")
      Spacer(minLength: 0)
    }
    .padding(.vertical, 4)
  }

  /// Przyciski w wierszu: wycofania ciche, reszta z obrysem; zgoda nie bierze fokusu klawiatury.
  private func buttonViews(_ keys: [MPKey], focus: MPFocus?) -> some View {
    ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
      Button {
        if let focus, model.focus != focus { actions.focus(focus) }
        Self.click(k, actions)
      } label: { Text(verbatim: MultiplayerSettingsClassic.word(k)) }
        .moButton(k.withdraws || k.stroke == .esc ? .quiet : .secondary, size: .small, arrow: false)
        .fixedSize()
        .fullOutline(!(k.withdraws || k.stroke == .esc))
        .mpControl(.key(k.action))
        .help(MultiplayerSettingsClassic.word(k))
        .accessibilityLabel(MultiplayerSettingsClassic.word(k))
    }
  }

  /// Rząd przycisków karty albo rozwinięcia; klik najpierw stawia fokus na wierszu pary (jak klik w wiersz), więc zdanie
  /// stanu i `retry` stoją przy tej parze.
  private func buttonsRow(_ keys: [MPKey], focus e: MPClassicEntry?) -> some View {
    HStack(spacing: 8) {
      buttonViews(keys, focus: e?.focus)
      Spacer(minLength: 0)
    }
  }

  private func buttons(_ keys: [MPKey]) -> some View { buttonsRow(keys, focus: nil) }

  private var weekRows: some View {
    let w = week.week
    return VStack(alignment: .leading, spacing: 0) {
      weekRow("Questions you asked", w.map { "\($0.asked)" }, w.map { "\($0.answered) answered" })
      Rectangle().fill(UI.rowLine).frame(height: 1)
      weekRow("Questions you got", w.map { "\($0.received)" }, w.map { "\($0.allowed) allowed" })
      Text(verbatim: "Counted on this Mac from the last 7 days. Nothing is sent anywhere.").font(UI.help())
        .foregroundStyle(UI.muted).padding(.top, 6)
    }
  }

  private func weekRow(_ title: String, _ n: String?, _ detail: String?) -> some View {
    HStack(spacing: WindowTokens.Classic.rowGap) {
      Text(verbatim: title).font(UI.body()).foregroundStyle(UI.text)
      Spacer(minLength: 10)
      if let detail { Text(verbatim: detail).font(UI.help()).foregroundStyle(UI.muted) }
      Text(verbatim: n ?? "—").font(UI.body(.semibold)).foregroundStyle(UI.text).monospacedDigit()
        .frame(minWidth: 28, alignment: .trailing)
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
  }

  // MARK: wiersze

  private func color(_ t: MPTone) -> Color {
    switch t {
    case .tx: return UI.text
    case .tx2: return MPSurface.tx2
    case .dim: return UI.muted
    case .amber: return MPSurface.amber
    case .red: return MPSurface.red
    case .copper: return MPSurface.copper
    }
  }

  private func code(_ w: Font.Weight = .regular) -> Font { MPSurface.mono(12, w) }
  private var help: Font { UI.help() }

  private func focusBack(_ on: Bool) -> some View {
    RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
      .fill(on ? MPSurface.focusFill : Color.clear)
      .padding(.horizontal, -WindowTokens.focusOutset)
  }

  @ViewBuilder private func line(_ l: MPLine) -> some View {
    switch l {
    case let .kv(key, value, strong):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: key.prefix(1).uppercased() + key.dropFirst()).font(help).foregroundStyle(UI.muted)
          .frame(width: 110, alignment: .leading)
        Text(verbatim: value).font(key == "code" ? code(strong ? .semibold : .regular) : UI.body())
          .foregroundStyle(strong ? UI.text : MPSurface.tx2).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 3)
    case let .text(t, _) where t == MultiplayerSettingsClassic.terminalHint:
      EmptyView()
    case let .text(t, tone):
      Text(verbatim: t).font(help).foregroundStyle(color(tone)).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 2)
    case let .command(c):
      serveRow(c)
    case .gap:
      Spacer().frame(height: 6)
    case let .title(t, right, tone, focus):
      HStack(spacing: 10) {
        Text(verbatim: t).font(UI.body(.semibold)).foregroundStyle(UI.text)
        Spacer(minLength: 10)
        Text(verbatim: right).font(help).foregroundStyle(color(tone)).lineLimit(1)
      }
      .padding(.vertical, 6)
      .background(focusBack(focus != nil && model.focus == focus))
      .contentShape(Rectangle())
      .onTapGesture { if let focus { actions.focus(focus) } }
    case let .mac(r):
      HStack(spacing: 8) {
        MachineMark(label: String(r.name.prefix(1)).uppercased(), dimmed: r.dimmed).frame(width: 22, height: 18)
        Text(verbatim: r.name).font(UI.body(.semibold)).foregroundStyle(r.dimmed ? UI.muted : UI.text).lineLimit(1)
        Text(verbatim: r.host).font(help).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
        Spacer(minLength: 6)
        Text(verbatim: r.state).font(help).foregroundStyle(color(r.tone)).lineLimit(1)
      }
      .padding(.vertical, 5)
      .background(focusBack(r.focused))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.mac(r.peerId)) }
    case let .sub(t, right, tone, strong):
      HStack(spacing: 6) {
        Text(verbatim: t).font(strong ? code(.semibold) : help).foregroundStyle(color(tone))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: right == nil ? 0 : 6)
        if let right { Text(verbatim: right).font(help).foregroundStyle(right == "on" ? UI.text : UI.muted) }
      }
      .padding(.leading, 30).padding(.vertical, 1)
    case let .field(text, focused):
      inputRow(text, placeholder: MultiplayerPane.placeholder, focused: focused, focus: .field)
    case let .input(text, placeholder, focused, focus):
      inputRow(text, placeholder: placeholder, focused: focused, focus: focus)
    case let .person(r) where r.invite != nil:
      linkCard(r)
    case let .person(r):
      HStack(spacing: 8) {
        PersonHead(head: r.head).frame(width: 22, height: 18)
        HStack(spacing: 0) {
          Text(verbatim: r.name).font(UI.body(r.nameQuiet ? .medium : .semibold))
            .foregroundStyle(r.dimmed ? UI.muted : (r.nameQuiet ? MPSurface.tx2 : UI.text)).lineLimit(1)
          if r.editing { Rectangle().fill(UI.text).frame(width: 1.5, height: 15).padding(.leading, 1) }
        }
        .layoutPriority(1)
        Text(verbatim: r.detail).font(help).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
        Spacer(minLength: 6)
        HStack(spacing: 6) {
          if r.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
          Text(verbatim: r.state).font(help).foregroundStyle(color(r.tone)).lineLimit(1)
        }
        .layoutPriority(2)
      }
      .padding(.vertical, 5)
      .background(focusBack(r.focused))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(r.peerId.isEmpty ? .personName : .person(r.peerId)) }
    case let .labeled(label, value, right, tone, strong, struck):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: label).font(help).foregroundStyle(UI.muted).frame(width: 90, alignment: .leading)
        Text(verbatim: value).font(strong || label.contains("code") || label == "old" || label == "new" ? code(strong ? .semibold : .regular) : help)
          .foregroundStyle(color(tone)).strikethrough(struck, color: UI.muted).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: right == nil ? 0 : 6)
        if let right { Text(verbatim: right).font(help).foregroundStyle(UI.muted).lineLimit(1) }
      }
      .padding(.leading, 30).padding(.vertical, 1)
    case let .warning(t):
      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 10, weight: .semibold)).foregroundStyle(MPSurface.amber)
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.leading, 30).padding(.vertical, 1)
    case let .shield(t):
      HStack(spacing: 6) {
        Image(systemName: "checkmark.shield").font(.system(size: 10)).foregroundStyle(MPSurface.tx2)
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.tx2).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 2)
    case let .quote(t, done):
      block(t, tone: done ? MPSurface.tx2 : UI.text, emphasis: !done)
    case let .signed(sign, t, signTone, tone):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        if !sign.isEmpty { Text(verbatim: sign).font(UI.body(.semibold)).foregroundStyle(color(signTone)).frame(width: 14, alignment: .leading) }
        Text(verbatim: t).font(UI.body()).foregroundStyle(color(tone)).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 2)
    case let .answerField(t, placeholder, focused):
      textBox(Text(verbatim: t), empty: t.isEmpty, placeholder: placeholder, focused: focused, focus: .question)
    case let .asked(r):
      HStack(alignment: .top, spacing: 8) {
        Text(verbatim: r.text).font(UI.body()).foregroundStyle(r.quiet ? MPSurface.tx2 : UI.text)
          .lineLimit(r.focused ? nil : 3).fixedSize(horizontal: false, vertical: true).layoutPriority(-1)
        Spacer(minLength: 8)
        HStack(spacing: 6) {
          if r.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
          (Text(verbatim: r.word).foregroundColor(color(r.wordTone))
            + Text(verbatim: r.rest.map { " · \($0)" } ?? "").foregroundColor(MPSurface.tx2)).font(help).lineLimit(1)
          Image(systemName: r.focused ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(UI.muted).frame(width: 10)
        }
        .fixedSize()
      }
      .padding(.vertical, 5)
      .background(focusBack(r.focused))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.asked(r.id)) }
    case let .draft(t, placeholder, focused, _, marks, markTone):
      textBox(MultiplayerSettingsView.marked(t, marks, tone: color(markTone), redText: markTone == .red), empty: t.isEmpty,
              placeholder: placeholder, focused: focused, focus: .askField)
    case let .answerer(r):
      HStack(spacing: 8) {
        Group {
          switch r.sign {
          case let .dot(d):
            Circle().fill(d == .done ? MPSurface.green : (d == .working ? MPSurface.copper : MPSurface.idleDot)).frame(width: 6, height: 6)
          case .plus:
            Text(verbatim: "+").font(UI.body(.medium)).foregroundStyle(r.dimmed ? UI.muted : MPSurface.tx2).fixedSize()
          }
        }
        .frame(width: 8)
        Text(verbatim: r.name).font(UI.body(r.dimmed ? .medium : .semibold)).foregroundStyle(r.dimmed ? UI.muted : UI.text)
          .lineLimit(1).layoutPriority(1)
        Text(verbatim: r.detail).font(help).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
        Spacer(minLength: 6)
        Text(verbatim: r.state).font(help).foregroundStyle(r.dimmed ? UI.muted : color(r.stateTone)).lineLimit(1).layoutPriority(2)
      }
      .padding(.vertical, 5)
      .background(focusBack(r.focused))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.answerer(r.id)) }
    case let .choice(r):
      let focus: MPFocus = r.label == nil ? .choice(r.id) : (r.id == "project" ? .codexProject : .codexAccess)
      HStack(spacing: 0) {
        if let label = r.label {
          Text(verbatim: label).font(help).foregroundStyle(UI.muted).frame(width: 90, alignment: .leading)
          Text(verbatim: r.value).font(help).foregroundStyle(r.focused && r.tone != .amber ? UI.text : color(r.tone)).lineLimit(1)
          Spacer(minLength: 0)
        } else {
          Text(verbatim: r.name).font(UI.body()).foregroundStyle(r.focused && r.tone != .amber ? UI.text : color(r.tone)).lineLimit(1)
          Spacer(minLength: 6)
          Text(verbatim: r.value).font(help).foregroundStyle(r.focused ? MPSurface.tx2 : UI.muted).lineLimit(1)
        }
      }
      .padding(.leading, 14).padding(.vertical, 4)
      .background(focusBack(r.focused))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      // Pierwszy klik stawia fokus, drugi robi pierwszą pozycję linii klawiszy, nigdy zgodę ani zapis (`rowTapAction`).
      .onTapGesture { if r.focused { if let a = model.rowTapAction { actions.perform(a) } } else { actions.focus(focus) } }
    case let .valueRow(t, value):
      HStack(spacing: 6) {
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.tx2).lineLimit(1)
        Spacer(minLength: 6)
        Text(verbatim: value).font(help).foregroundStyle(UI.text).lineLimit(1).truncationMode(.tail)
      }
      .padding(.vertical, 2)
    case let .address(key, value):
      HStack(alignment: .top, spacing: 0) {
        Text(verbatim: key.prefix(1).uppercased() + key.dropFirst()).font(help).foregroundStyle(UI.muted)
          .frame(width: 110, alignment: .leading)
        Text(verbatim: value).font(code()).foregroundStyle(MPSurface.tx2).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        Button { actions.perform(.copyAddress) } label: { Text(verbatim: "Copy") }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.key(.copyAddress))
          .help("Copy the full address with its port")
          .accessibilityLabel("Copy address")
      }
      .padding(.vertical, 3)
    case let .action(t, _, action):
      // Gest jako wiersz: ten sam co pozycja linii klawiszy (uzbrojenie albo zatwierdzenie, nigdy oba naraz).
      Button { actions.perform(action) } label: { Text(verbatim: t.prefix(1).uppercased() + t.dropFirst()) }
        .moButton(.secondary, size: .small, arrow: false).fixedSize()
        .mpControl(.key(action))
        .padding(.leading, 30).padding(.vertical, 4)
    }
  }

  /// Karta „<imię> opened your invite”: login Tailscale, „Connect” (ta sama zgoda co dziś) i „Decline”.
  private func linkCard(_ r: MPPersonRow) -> some View {
    let c = r.invite!
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        PersonHead(head: r.head).frame(width: 22, height: 18)
        Text(verbatim: c.title).font(UI.body(.semibold)).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      Text(verbatim: c.detail).font(help).foregroundStyle(MPSurface.tx2).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 30)
      buttons(c.keys).padding(.leading, 30).padding(.top, 4)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MPSurface.focusFill))
    .padding(.vertical, 4)
  }

  /// Pole jednego wiersza (adres osoby albo Maca, nazwa): klik stawia fokus, pisze się klawiaturą jak dotąd.
  private func inputRow(_ text: String, placeholder: String, focused: Bool, focus: MPFocus) -> some View {
    HStack(spacing: 0) {
      if text.isEmpty {
        if focused { caret }
        Text(verbatim: placeholder).font(help).foregroundStyle(UI.muted).lineLimit(1)
      } else {
        Text(verbatim: text).font(code()).foregroundStyle(UI.text).lineLimit(1).truncationMode(.head)
        if focused { caret }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 8).frame(height: 26)
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
      .strokeBorder(focused ? UI.muted : WindowTokens.Classic.controlLine.color, lineWidth: 1))
    .settingsFocus(focused)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(focus) }
    .padding(.vertical, 4)
  }

  /// Pole wielowierszowe (odpowiedź, powód, pytanie do osoby): tekst zawijany, kursor przy fokusie.
  private func textBox(_ t: Text, empty: Bool, placeholder: String, focused: Bool, focus: MPFocus) -> some View {
    HStack(alignment: .top, spacing: 0) {
      Group {
        if empty {
          Text(verbatim: placeholder).foregroundColor(UI.muted)
        } else {
          t.foregroundColor(UI.text)
        }
      }
      .font(UI.body()).fixedSize(horizontal: false, vertical: true)
      if focused { caret.padding(.top, 2) }
      Spacer(minLength: 0)
    }
    .padding(8)
    .frame(minHeight: 44, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
      .strokeBorder(focused ? UI.muted : WindowTokens.Classic.controlLine.color, lineWidth: 1))
    .settingsFocus(focused)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(focus) }
    .padding(.vertical, 4)
  }

  private var caret: some View { Rectangle().fill(UI.text).frame(width: 1.5, height: 15) }

  /// Treść od osoby (pytanie): zawijana, do zaznaczenia, najwyżej 12 wierszy naraz, dalej przewijana.
  @ViewBuilder private func block(_ t: String, tone: Color, emphasis: Bool) -> some View {
    let body = Text(verbatim: t).font(UI.body(emphasis ? .medium : .regular)).foregroundStyle(tone)
      .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
    if MultiplayerSettingsView.rowCount(t) > 12 {
      ScrollView(.vertical) { body }.frame(height: 12 * 17)
    } else {
      body.padding(.vertical, 4)
    }
  }
}

/// Obsługa klawiatury przycisku strony Multiplayera: przycisk zgody, podniesienia zaufania albo zmiany pary nie bierze
/// fokusu (Tab do niego nie prowadzi, więc spacja ani Enter go nie uruchomią); czytnik ekranu naciska go jak zwykły
/// przycisk. Decyzja wyłącznie w `MultiplayerSettingsClassic.takesKeyboardFocus`.
struct MPKeysModifier: ViewModifier {
  let takes: Bool

  @ViewBuilder func body(content: Content) -> some View {
    if takes { content } else { content.focusable(false) }
  }
}

extension View {
  /// Każda kontrolka strony: fokus klawiatury z jedynej decyzji `MultiplayerSettingsClassic.takesKeyboardFocus`.
  func mpControl(_ c: MPControl) -> some View {
    modifier(MPKeysModifier(takes: MultiplayerSettingsClassic.takesKeyboardFocus(c)))
  }
}
