// Settings › Plugins › Multiplayer w oknie klasycznym: części strony z `MultiplayerSettingsClassic` (MOCore) w palecie
// okna i komponentach innych stron (wiersz z nazwą, opisem i kontrolką po prawej, przełącznik `SettingsSwitchStyle`,
// przyciski w wierszu, kreski między wierszami). Kolejność (etap 5, jedna strona jak czat): Status (zdanie, jeden
// przełącznik Multiplayera i jedna linia zdrowia wejścia ze strażnika `MultiplayerServeGuard`), Waiting for you (karty
// decyzji widoczne bez fokusu; nowy klucz to jedna linia i „Trust new key” albo „Compare code”, Remove w menu „…”),
// People (najpierw osoby, potem mały podpis „Your Macs” i własne Maki, każdy z przełącznikiem „Let this Mac send prompts
// here”; klik w wiersz rozwija przyciski, Remove bez okna potwierdzenia), Invite („+ Invite”: Maki tej samej sieci
// Tailscale z `tailscale status` bez pary tutaj, sprawdzone przez usługę, i jedna linia „Copy invite link”), miejsce na
// etap 2 (`agentRead`: projekty agenta, „Always allow”, „Hold answers for review”), Details (zwinięte: kod tego Maca, parowanie kodem, Mac po adresie, wklejenie linku). Strona
// jest tylko ciemna jak całe okno ustawień (`SettingsPanelWindow` stawia `darkAqua`, paleta `WindowTokens.Classic`). Ekrany pod stroną (osoba, pytanie od osoby, prośba do agenta) w tym samym stylu:
// pełne zdania, stan słowami, każda pozycja modelu jako przycisk-kapsułka. Czcionka systemowa; krój maszynowy tylko dla kodu, adresu, linku i polecenia.
// Bez słów o klawiszach; klawiatura działa dalej po cichu (okno przekazuje klawisze panelowi). Żaden przycisk zgody
// ani przełącznik nie bierze fokusu klawiatury (`mpControl`, decyzja: `MultiplayerSettingsClassic.takesKeyboardFocus`),
// więc Enter i spacja ich nie uruchomią; żaden przycisk nie jest domyślny.
// Widok niczego nie robi sam: kliknięcia idą do `MultiplayerSettingsActions` (`MultiplayerPanel`), lista Maców sieci
// z `MultiplayerNearbyBox` (odczyt `tailscale status --json` i `peers/nearby`, bez wysyłki do drugiego Maca poza dwoma
// odczytami usługi). Przy wyłączonym Multiplayerze strona pokazuje „Copy invite link”, a link otwarty z
// `modularos://` jako kartę „Connect with”: oba kliknięcia są gestem włączenia, a link albo dołączenie rusza dopiero
// przy nasłuchu. Jeden przełącznik (MULTIPLAYER-OD-NOWA §2.2): gest włączenia szturcha strażnika wejścia (on sam
// odczytuje `tailscale serve` i je odtwarza) i, gdy usługa ma zapisane `acceptRequests:false`, po nasłuchu raz woła
// `.acceptRequests(true)`; gest wyłączenia zdejmuje wejście otwarte stąd. Zapisane `acceptRequests:false` bez gestu
// to jedna cicha linia „Questions from people are paused · Resume”. Przy nieudanej naprawie polecenie stoi do
// skopiowania pod „Show details”.
import AppKit
import Combine
import MOCore
import SwiftUI

/// Etap 5: Maki tej samej sieci Tailscale dla „+ Invite”. Odczyt `tailscale status --json` poza wątkiem głównym (ten
/// sam jedyny odczyt co Get started), potem `peers/nearby` w usłudze (które z nich odpowiadają jako modularOS). Tylko
/// po kliknięciu „+ Invite”. W przebiegu testów nic się nie uruchamia (uprząż wpisuje `rows` sama).
final class MultiplayerNearbyBox: ObservableObject {
  static var shared = MultiplayerNearbyBox()
  /// nil = bez odczytów (testy).
  static var probe: TailscaleProbe? = TestRun.isActive ? nil : TailscaleProbe(runner: ProcessTailscaleRunner(),
    pathEnv: ProcessInfo.processInfo.environment["PATH"])
  static var client: MultiplayerClient? = TestRun.isActive ? nil
    : MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port }))

  @Published var open = false
  @Published var looking = false
  @Published var rows: [MultiplayerNearby.Row] = []
  @Published var macs: [MPNearbyMac] = []
  /// Lista była czytana choć raz (`multiplayer.nearby` ma wartość dopiero wtedy).
  var looked = false

  /// Klik „+ Invite”: otwiera albo zamyka listę; przy otwarciu czyta ją od nowa.
  func openOrClose(paired: Set<String>) {
    open.toggle()
    if open { look(paired: paired) }
  }

  func look(paired: Set<String>) {
    guard let probe = Self.probe, let client = Self.client, !looking else { return }
    looking = true
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let macs = probe.statusJSON().map(MultiplayerNearby.candidates(fromStatusJSON:)) ?? []
      DispatchQueue.main.async {
        guard let self else { return }
        self.macs = macs
        guard !macs.isEmpty else { self.rows = []; self.looking = false; return }
        client.nearby(addresses: macs.map(\.address)) { [weak self] r in
          guard let self else { return }
          self.looking = false
          self.looked = true
          self.rows = MultiplayerNearby.rows(macs, answers: (try? r.get()) ?? [], paired: paired)
        }
      }
    }
  }

  /// Loginy z `tailscale whois` dla adresów par czekających na „Trust new key” albo „Pair” (tylko przy fladze
  /// tożsamości). Czytane w tle przy otwartej stronie; panel bierze z pamięci, nigdy nie czeka na Tailscale.
  @Published var whoisLogins: [String: String] = [:]
  private var resolving: Set<String> = []

  func resolve(_ addresses: [String]) {
    guard let probe = Self.probe else { return }
    let todo = addresses.filter { whoisLogins[$0] == nil && !resolving.contains($0) }
    guard !todo.isEmpty else { return }
    resolving.formUnion(todo)
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let macs = probe.statusJSON().map(MultiplayerNearby.candidates(fromStatusJSON:)) ?? []
      var got: [String: String] = [:]
      for a in todo { if let ip = macs.first(where: { $0.address == a })?.ip, let l = probe.whoisLogin(ip: ip) { got[a] = l } }
      DispatchQueue.main.async {
        guard let self else { return }
        self.resolving.subtract(todo)
        self.whoisLogins.merge(got) { _, n in n }
      }
    }
  }

  /// Login z `whois` dla adresu pary, gdy zgadza się z loginem pary (inaczej nil: usługa i tak by odmówiła).
  func login(for peer: MultiplayerPeer) -> String? {
    guard let l = whoisLogins[peer.address], TailscaleWhois.same(l, peer.login) else { return nil }
    return l
  }
}

/// Link z zaproszeniem i linia zdrowia wejścia: stan linku tylko w pamięci procesu aplikacji. Link znika przy zamknięciu
/// okna ustawień i przy zejściu ze strony (`forget`). W przebiegu testów nic nie idzie na port usługi i nic nie
/// uruchamia Tailscale (atrapy).
final class MultiplayerInviteBox: ObservableObject {
  /// Jedno na proces; uprząż kadrów podstawia pudełko z atrapami.
  static var shared = MultiplayerInviteBox()

  @Published private(set) var rev = 0
  let invite: MultiplayerInviteModel
  /// Strażnik wejścia (w aplikacji ten sam co w `MultiplayerWiring`).
  let entrance: MultiplayerServeGuard
  /// Gest włączenia w tym przebiegu czeka na nasłuch, żeby raz wznowić pytania (`acceptRequests:false` w usłudze).
  var resuming = false
  private var closing: NSObjectProtocol?

  init(invite: MultiplayerInviteModel = MultiplayerInviteBox.liveInvite(),
       entrance: MultiplayerServeGuard = MultiplayerInviteBox.liveEntrance()) {
    self.invite = invite
    self.entrance = entrance
    invite.onChange = { [weak self] in self?.rev += 1 }
    entrance.onChange = { [weak self] in self?.rev += 1 }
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

  /// Strażnik aplikacji; w przebiegu testów osobny, na atrapie (Tailscale się nie uruchamia, Multiplayer wyłączony).
  static func liveEntrance() -> MultiplayerServeGuard {
    TestRun.isActive ? refusingEntrance() : MultiplayerWiring.shared.entrance
  }

  /// Strażnik na atrapie: brak binarki, żadnego procesu, żadnego zapisu ustawień.
  static func refusingEntrance(isEnabled: @escaping () -> Bool = { false }) -> MultiplayerServeGuard {
    MultiplayerServeGuard(runner: Refusing(), isExecutable: { _ in false }, isEnabled: isEnabled)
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
  @ObservedObject var box = MultiplayerInviteBox.shared
  @ObservedObject var nearby = MultiplayerNearbyBox.shared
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
    let listening = MultiplayerSettingsClassic.page(m).lists != nil
    return (listening || m.state.hasPrefix("on"), listening)
  }

  /// Klik „Copy invite link” (i „Send link” przy starszym Macu): link powstaje i od razu idzie do schowka (ta sama droga
  /// co „Allow” karty `do multiplayer.invite`: `createAndCopy`, gest człowieka); gotowy link kopiuje się bez nowego. Przy
  /// wyłączonym Multiplayerze ten sam gest co „Turn on” (zapis `switch-v1`), a link powstaje przy nasłuchu; zawsze
  /// szturcha strażnika wejścia (prośba drugiej osoby musi tu dojść).
  static func createLink(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    box.entrance.kick()
    let r = readiness(model)
    box.invite.createAndCopy(on: r.on, listening: r.listening) { turnOn(box, actions) }
  }

  /// Gest włączenia Multiplayera (przełącznik, „Create invite link”, „Connect”): zapis `switch-v1`, szturchnięcie
  /// strażnika i jedno wznowienie pytań po nasłuchu, gdy usługa ma je zapisane jako wyłączone.
  static func turnOn(_ box: MultiplayerInviteBox, _ actions: MultiplayerSettingsActions) {
    actions.perform(.turnOn)
    box.resuming = true
    box.entrance.switched(true)
  }

  /// Klik w przełącznik Multiplayera: pozycja modelu (`turn on` / `turn off`) i ten sam gest dla wejścia i pytań.
  /// Wyłączenie zdejmuje wejście otwarte stąd (tylko port 8443).
  static func switchClicked(_ k: MPKey, _ box: MultiplayerInviteBox, _ actions: MultiplayerSettingsActions) {
    switch k.action {
    case .turnOn: turnOn(box, actions)
    case .turnOff:
      click(k, actions)
      box.resuming = false
      box.entrance.switched(false)
    default: click(k, actions)
    }
  }

  /// Wznowienie pytań po geście włączenia: raz, przy pierwszym nasłuchu, i tylko gdy usługa ma `acceptRequests:false`
  /// (ta sama akcja co „Resume”). Włączenie, które utknęło, zdejmuje oczekiwanie bez wywołania.
  static func resumeIfAsked(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    guard box.resuming else { return }
    if stuck(model.state) != nil { box.resuming = false; return }
    guard let l = MultiplayerSettingsClassic.page(model).lists else { return }
    box.resuming = false
    if !l.acceptRequests { actions.perform(.acceptRequests(true)) }
  }

  /// Klik „Paste”: schowek czytany dopiero teraz.
  static func paste(_ invite: MultiplayerInviteModel, read: () -> String? = { NSPasteboard.general.string(forType: .string) }) {
    invite.paste(read)
  }

  /// Klik „Connect” na karcie linku. Przy wyłączonym Multiplayerze ten sam gest co „Turn on” (zapis `switch-v1`),
  /// a `peers/join` idzie dopiero przy nasłuchu (`pageChanged`); po wysłaniu lista osób czyta się od razu. Zawsze
  /// szturcha strażnika wejścia (odpowiedź drugiej osoby musi tu dojść).
  static func connect(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    let invite = box.invite
    guard invite.card != nil else { return }
    box.entrance.kick()
    invite.onJoined = { actions.perform(.checkAgain) }
    let r = readiness(model)
    invite.connect(on: r.on, listening: r.listening) { turnOn(box, actions) }
  }

  /// Klik „Invite” przy Macu z listy sieci: przy fladze tożsamości z kontem z `tailscale status`, inaczej zwykłe
  /// zaproszenie (porównanie kodu). Zawsze szturcha strażnika wejścia (odpowiedź musi tu dojść).
  static func inviteNearby(_ m: MPNearbyMac, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions,
                           identity: Bool = MultiplayerFlags.identityOn(UserDefaults.standard)) {
    MultiplayerInviteBox.shared.entrance.kick()
    actions.inviteNearby(m, identity ? m.login : nil)
  }

  /// „Send link” przy Macu ze starszą wersją: link dla konta tego Maca (jego prośba wejdzie bez drugiego kliknięcia).
  static func linkFor(_ m: MPNearbyMac, _ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel, _ actions: MultiplayerSettingsActions) {
    box.invite.forLogin = m.login
    createLink(box, model, actions)
  }

  /// Zdanie karty „Connect with”: zapowiada włączenie Multiplayera zawsze, gdy „Connect” je wywoła (ta sama gotowość co
  /// w `connect`), także po nieudanym włączeniu.
  static func cardSentence(_ name: String, _ model: MultiplayerPaneModel) -> String {
    readiness(model).on ? MultiplayerInviteModel.Copy.cardSafe : MultiplayerInviteModel.Copy.turnsOn(name)
  }

  /// Otwarcie strony i każda zmiana jej stanu: nasłuch dla linku czekającego na włączenie i wznowienie pytań
  /// zamówione wcześniejszym gestem włączenia (`resumeIfAsked`). Samo z siebie niczego nie włącza.
  static func pageChanged(_ box: MultiplayerInviteBox, _ model: MultiplayerPaneModel,
                          _ actions: MultiplayerSettingsActions? = nil) {
    let r = readiness(model)
    box.invite.listening(r.listening, stuck: stuck(model.state))
    if let actions { resumeIfAsked(box, model, actions) }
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

  /// Polecenie wejścia z modelu panelu (nil = model go nie niesie; wtedy forma z `tailscale`).
  static func serveCommand(_ m: MultiplayerPaneModel) -> String? {
    for l in m.lines { if case let .command(c) = l { return c } }
    return nil
  }

  /// Linia „Questions from people are paused · Resume” na tej stronie.
  static func showsPaused(_ p: MPClassicPage, _ box: MultiplayerInviteBox) -> Bool {
    MultiplayerSettingsClassic.pausedLine(p, resuming: box.resuming)
  }

  private var page: MPClassicPage { MultiplayerSettingsClassic.page(model) }
  private var listening: Bool { page.lists != nil }
  /// „Details” rozwinięte kliknięciem (domyślnie zwinięte; samo, gdy coś w nim czeka: pole adresu, parowanie kodem).
  @State private var detailsOpen = false
  /// „Show details” przy nieudanej naprawie wejścia.
  @State private var healthOpen = false
  /// Karty nowego klucza rozwinięte przez „Compare code” (kod i jedno zdanie, potem „Trust new key”); tylko widok.
  @State var comparing: Set<String> = []
  /// „?” przy linku: zdanie o udostępnieniu Maca w Tailscale osobie z innej sieci.
  @State private var sharingOpen = false

  // Modyfikatory ciała wołają odczyty (`pageChanged`, liczby tygodnia), przewijanie i `forget`: nic nie włącza
  // Multiplayera. Jedyny zapis stąd to wznowienie pytań zamówione wcześniej gestem włączenia (`resumeIfAsked`).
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
        Self.pageChanged(box, model, actions)
        resolveIdentity(p)
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
      }
      .onDisappear { box.invite.forget() }
      .onChange(of: model.focusOrder) {
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
        Self.pageChanged(box, model, actions)
        resolveIdentity(page)
      }
      .onChange(of: model.state) { Self.pageChanged(box, model, actions) }
      .onReceive(Self.invite) { _ in
        if Self.applyInvite(model, actions) { proxy.scrollTo(MPClassicPart.invite.rawValue, anchor: .top) }
      }
    }
  }

  /// Przy fladze tożsamości: konta Tailscale par, które czekają na „Trust new key” albo „Pair” (odczyt w tle).
  private func resolveIdentity(_ p: MPClassicPage) {
    guard MultiplayerSettingsClassic.tailscaleIdentity, let l = p.lists else { return }
    nearby.resolve(l.waiting.map(\.address).filter { !$0.isEmpty })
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
        invitePart(g, p)
      case .agentRead:
        // Etap 2: „What my agent may read for others” (lista projektów agenta, „Always allow”, „Hold answers for review”).
        heading(g.title, first: first)
        MultiplayerAgentAnswerSection()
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
          if let k = g.keys.first(where: { $0.action == (v ? .turnOn : .turnOff) }) { Self.switchClicked(k, box, actions) }
        }
      }
    }
    .padding(.top, 2)
    if let s = g.sentence { sentenceView(s) }
    if p.switchOn == true { healthLine }
    if Self.showsPaused(p, box) { pausedLine }
    if p.lists == nil, Self.offersLink(model.state) || invite.pending {
      // Bez nasłuchu: zapraszający tworzy link; link otwarty z `modularos://` stoi jako karta „Connect with”.
      heading(MultiplayerSettingsClassic.Copy.invite, first: false)
      linkMaker
      linkCard.padding(.top, 10)
    }
  }

  /// Jedna linia zdrowia wejścia ze strażnika (zawsze z odczytu, nigdy z pamięci). Przy nieudanej naprawie „Show
  /// details” rozwija przyczynę i polecenie do skopiowania; przy zamknięciu poleceniem `modularos` „Open” je zdejmuje.
  @ViewBuilder private var healthLine: some View {
    let _ = box.rev
    let h = box.entrance.health
    if let t = h.text {
      HStack(spacing: 8) {
        Text(verbatim: t).font(help).foregroundStyle(color(h.tone)).lineLimit(1)
        if case .failed = h {
          Button { healthOpen.toggle() } label: {
            Text(verbatim: MPEntranceHealth.Copy.details).font(help).foregroundStyle(MPSurface.tx2).underline()
          }
          .buttonStyle(.plain)
          .mpControl(.disclosure)
        }
        if h == .closed {
          Button { box.entrance.hold(closed: false) } label: { Text(verbatim: MPEntranceHealth.Copy.open) }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
            .mpControl(.openEntrance)
        }
        Spacer(minLength: 0)
      }
      .padding(.top, 2).padding(.bottom, 2)
      if case let .failed(why) = h, healthOpen {
        Text(verbatim: why).font(help).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
        commandBox(Self.serveCommand(model) ?? MultiplayerPane.command("tailscale"))
      }
    }
  }

  /// Zapisane `acceptRequests:false` przy włączonym Multiplayerze: jedno ciche zdanie i „Resume” (ta sama akcja co
  /// dotąd przełącznik pytań). Nic nie zmienia się samo.
  private var pausedLine: some View {
    HStack(spacing: 8) {
      Text(verbatim: MultiplayerSettingsClassic.Copy.paused).font(help).foregroundStyle(UI.muted).lineLimit(1)
      Button { actions.perform(.acceptRequests(true)) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.resume) }
        .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
        .mpControl(.key(.acceptRequests(true)))
      Spacer(minLength: 0)
    }
    .padding(.top, 2).padding(.bottom, 2)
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

  /// Karta decyzji: kto, zdania, kod do porównania i przyciski. Widoczna cała bez fokusu. Karta nowego klucza ma jedną
  /// linię: „Trust new key” od razu, gdy Tailscale potwierdza tę samą osobę (`trustInOneClick`), inaczej „Compare code”
  /// rozwija kod i jedno zdanie, a dopiero pod nimi stoi „Trust new key”. Remove takiej karty stoi w menu „…”.
  private func card(_ e: MPClassicEntry, _ g: MPClassicGroup) -> some View {
    let direct = e.compare.isEmpty || MultiplayerSettingsClassic.trustInOneClick(e, whois: nearby.whoisLogins[e.address])
    let open = direct || comparing.contains(e.peerId)
    // Karta nowego klucza przed porównaniem to dosłownie jedna linia: tytuł, przycisk i „…”.
    let inline = !e.compare.isEmpty && (direct || !open)
    let keys = e.keys + (e.focused ? g.keys.filter { !e.keys.contains($0) && !e.more.contains($0) } : [])
    return VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        mark(e)
        Text(verbatim: e.title).font(UI.body(.semibold)).foregroundStyle(UI.text).fixedSize(horizontal: false, vertical: true)
          .layoutPriority(1)
        Spacer(minLength: 8)
        if !e.state.isEmpty { Text(verbatim: e.state).font(UI.help()).foregroundStyle(color(e.tone)).lineLimit(1) }
        if inline {
          if open { buttonViews(keys, focus: e.focus) } else { compareButton(e) }
        }
        if !e.more.isEmpty { moreButton(e) }
      }
      if !inline || !e.notes.isEmpty || (e.focused && g.sentence != nil) {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(e.notes.enumerated()), id: \.offset) { _, n in note(n) }
          if !direct && open { ForEach(Array(e.compare.enumerated()), id: \.offset) { _, n in note(n) } }
          if e.focused, let s = g.sentence { sentenceView(s) }
          if !inline { buttonsRow(keys, focus: e).padding(.top, 4) }
        }
        .padding(.leading, 30)
      }
    }
    .padding(.vertical, 10)
  }

  /// „Compare code” na karcie nowego klucza: tylko rozwija kod i jedno zdanie (niczego nie zmienia).
  private func compareButton(_ e: MPClassicEntry) -> some View {
    Button { comparing.insert(e.peerId) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.compareCode) }
      .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
      .mpControl(.disclosure)
  }

  /// „…” karty: pozycje (Remove) w zwykłym menu macOS pod kursorem; wybór idzie tą samą drogą co przycisk.
  private func moreButton(_ e: MPClassicEntry) -> some View {
    Button {
      if model.focus != e.focus { actions.focus(e.focus) }
      MPMoreMenu.show(e.more.map { k in (MultiplayerSettingsClassic.word(k), { Self.click(k, actions) }) })
    } label: { Text(verbatim: "…") }
      .moButton(.quiet, size: .small, arrow: false).fixedSize()
      .mpControl(.more)
      .help("More")
      .accessibilityLabel("More")
  }

  // MARK: Connected

  /// Kontakty: najpierw osoby (z parami z linku czekającymi na drugą stronę), potem mały podpis „Your Macs” i własne
  /// Maki. Przy każdym własnym Macu jeden przełącznik „Let this Mac send prompts here” (jeden gest; prompty z własnych
  /// Maków włączają się w tym samym geście, gdy trzeba: `MultiplayerPanel.macPrompts`).
  @ViewBuilder private func connectedPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    if let l = p.lists {
      ForEach(Array(l.pending.enumerated()), id: \.element.peerId) { _, e in entryRow(e, g); rule }
      ForEach(Array(l.peopleNotes.enumerated()), id: \.offset) { _, n in note(n) }
      if model.focus == .peopleSwitch, let s = g.sentence {
        sentenceView(s)
        buttonsRow(g.keys.filter { if case .acceptRequests = $0.action { return false } else { return true } }, focus: nil)
      }
      ForEach(Array(l.people.enumerated()), id: \.element.peerId) { i, e in
        if i > 0 { rule }
        entryRow(e, g)
      }
      if !l.macs.isEmpty {
        subheading(MultiplayerSettingsClassic.Copy.yourMacs)
        ForEach(Array(l.macs.enumerated()), id: \.element.peerId) { i, e in
          if i > 0 { rule }
          entryRow(e, g)
        }
      }
      if model.focus == .ownControl, let s = g.sentence { sentenceView(s) }
      if l.people.isEmpty && l.macs.isEmpty && l.pending.isEmpty {
        Text(verbatim: MultiplayerSettingsClassic.Copy.noOne).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 4)
      }
    }
  }

  /// Wiersz Maca, osoby albo pary z linku: klik rozwija szczegóły i przyciski (te same pozycje co linia klawiszy
  /// wiersza z fokusem). Para z linku ma swoje zdanie i „Cancel invite” od razu. Własny Mac ma pod nazwą przełącznik
  /// promptów; pozycji roli (`allow prompts`, `turn off`) w rozwinięciu wtedy nie ma, bo robi to przełącznik.
  private func entryRow(_ e: MPClassicEntry, _ g: MPClassicGroup) -> some View {
    let open = e.focused || e.kind == .pending
    let keys = (e.focused ? g.keys : e.keys).filter { e.prompts == nil || !MultiplayerSettingsClassic.isRoleKey($0) }
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        mark(e)
        Text(verbatim: e.name).font(UI.body(.semibold)).foregroundStyle(e.dimmed ? UI.muted : UI.text).lineLimit(1)
          .layoutPriority(1)
        if !e.detail.isEmpty {
          Text(verbatim: e.detail).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail)
            .layoutPriority(-1)
        }
        Spacer(minLength: 6)
        if e.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
        Text(verbatim: e.state).font(UI.help()).foregroundStyle(color(e.tone)).lineLimit(1).layoutPriority(2)
        // Naprawa pary jednym kliknięciem bez rozwijania (w rozwinięciu stoi w rzędzie przycisków).
        if let f = e.fix, !open { buttonViews([f], focus: e.focus) }
        if e.kind != .pending {
          Image(systemName: e.focused ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(UI.muted).frame(width: 10)
        }
      }
      .padding(.vertical, WindowTokens.Classic.rowPad)
      .contentShape(Rectangle())
      .onTapGesture { if !e.focused && e.kind != .pending { actions.focus(e.focus) } }
      if let on = e.prompts {
        HStack(spacing: 8) {
          Text(verbatim: MultiplayerSettingsClassic.Copy.macPrompts).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1)
          Spacer(minLength: 6)
          toggle(MultiplayerSettingsClassic.Copy.macPrompts, .macPromptsSwitch, on: on) { v in
            if model.focus != e.focus { actions.focus(e.focus) }
            actions.macPrompts(e.peerId, v)
          }
        }
        .padding(.leading, 30).padding(.top, -6).padding(.bottom, open ? 0 : 6)
      }
      if open {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(e.notes.enumerated()), id: \.offset) { _, n in note(n) }
          if e.focused, let s = g.sentence { sentenceView(s) }
          if let ag = e.agent { MultiplayerAgentPersonRows(person: ag) }
          buttonsRow(keys, focus: e).padding(.top, 2)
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
      // Znak maszyny z nazwy Maca (pod podpisem „Your Macs” nazwą wiersza jest nazwa Maca).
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

  /// „+ Invite”: Maki tej samej sieci Tailscale bez pary tutaj (sprawdzone przez usługę) z jednym przyciskiem każdy,
  /// najpierw osoby, potem pod podpisem „Your Macs” własne Maki; pod nimi jedna linia z linkiem dla osoby z innej
  /// sieci. Link otwarty z `modularos://` stoi tu jako karta „Connect with”.
  @ViewBuilder private func invitePart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    let _ = box.rev
    let paired = Set((p.lists?.all ?? []).map(\.address))
    linkCard
    HStack(spacing: 8) {
      Button { nearby.openOrClose(paired: paired) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.inviteButton) }
        .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
        .mpControl(.disclosure)
      if nearby.looking {
        Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyLooking).font(help).foregroundStyle(UI.muted).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.top, 4)
    if nearby.open {
      let rows = MultiplayerNearby.grouped(nearby.rows.filter { !paired.contains($0.mac.address) })
      VStack(alignment: .leading, spacing: 0) {
        if !nearby.looking && rows.people.isEmpty && rows.macs.isEmpty {
          Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyEmpty).font(help).foregroundStyle(UI.muted)
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
        }
        ForEach(Array(rows.people.enumerated()), id: \.element.mac.address) { i, r in
          if i > 0 { rule }
          nearbyRow(r)
        }
        if !rows.macs.isEmpty {
          subheading(MultiplayerSettingsClassic.Copy.yourMacs)
          ForEach(Array(rows.macs.enumerated()), id: \.element.mac.address) { i, r in
            if i > 0 { rule }
            nearbyRow(r)
          }
        }
        linkMaker.padding(.top, 12)
      }
      .padding(.top, 6)
    }
  }

  /// Mac sieci: imię pierwsze, nazwa Maca drobno (własny Mac: sama nazwa Maca pod „Your Macs”), jeden przycisk.
  /// „Invite” = zaproszenie z kluczem dowiedzionym przez usługę (przy fladze tożsamości razem z kontem z `tailscale
  /// status`); starsza wersja dostaje link dla tego konta, skopiowany od razu.
  private func nearbyRow(_ r: MultiplayerNearby.Row) -> some View {
    HStack(spacing: 8) {
      if r.mac.own {
        MachineMark(label: String(r.mac.macName.prefix(1)).uppercased(), dimmed: false).frame(width: 22, height: 18)
      } else {
        PersonHead(head: MPHead(metal: "patina", outline: true)).frame(width: 22, height: 18)
      }
      Text(verbatim: r.mac.own ? r.mac.macName : r.mac.ownerName).font(UI.body(.semibold))
        .foregroundStyle(UI.text).lineLimit(1).layoutPriority(1)
      if !r.mac.own {
        Text(verbatim: r.mac.macName).font(help).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
      }
      Spacer(minLength: 6)
      switch r.state {
      case .ready:
        Button { Self.inviteNearby(r.mac, model, actions) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyInvite) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.inviteNearby)
      case .older:
        Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyOlder).font(help).foregroundStyle(UI.muted).lineLimit(1)
        Button { Self.linkFor(r.mac, box, model, actions) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyLink) }
          .moButton(.quiet, size: .small, arrow: false).fixedSize()
          .mpControl(.createLink)
      }
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
  }

  // MARK: Connection details

  @ViewBuilder private func connectionPart(_ g: MPClassicGroup, _ p: MPClassicPage) -> some View {
    let inv = p.group(.invite)
    let open = detailsOpen || inv.map(codeOpen) == true || model.focus == .field
    Button { detailsOpen = !open; if !detailsOpen { invite.codeOpen = false } } label: {
      HStack(spacing: 6) {
        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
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
    if open {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(g.lines.enumerated()), id: \.offset) { _, l in
          if case .command = l { EmptyView() } else { line(l) }
        }
        if p.lists?.newKey == true {
          Text(verbatim: "This Mac has a new key. Paired Macs will ask you to compare the code again.").font(UI.help())
            .foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        buttonsRow(g.keys, focus: nil).padding(.top, 8)
        HStack(spacing: 0) {
          Text(verbatim: MultiplayerSettingsClassic.Copy.identity).font(help).foregroundStyle(UI.muted)
            .frame(width: 180, alignment: .leading)
          Text(verbatim: MultiplayerSettingsClassic.tailscaleIdentity ? "on" : "off").font(help).foregroundStyle(MPSurface.tx2)
          Spacer(minLength: 0)
        }
        .padding(.top, 8)
        // Drogi zapasowe, poza główną ścieżką: Mac po adresie, parowanie kodem i wklejenie linku.
        if let inv { codePath(inv).padding(.top, 14) }
        pasteField.padding(.top, 18)
      }
      .padding(.leading, 18)
    }
  }

  /// Mac po adresie i parowanie kodem (dawne „Pair with a code instead”).
  @ViewBuilder private func codePath(_ g: MPClassicGroup) -> some View {
    let field = g.lines.first { if case .field = $0 { return true } else { return false } }
    let codeLines = g.lines.filter { if case .field = $0 { return false } else { return true } }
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
    }
    Text(verbatim: IC.codeToggle).font(UI.body(.semibold)).foregroundStyle(UI.text).padding(.top, 14).padding(.bottom, 2)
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
  private typealias SM = MultiplayerServeModel
  private var invite: MultiplayerInviteModel { box.invite }

  /// Zapraszający, jedna linia: „Someone on another network? Copy invite link” — klik robi link i od razu kopiuje go do
  /// schowka (`createLink`). Pod spodem tylko wynik („Copied…” z cichym „New link”, „Creating…” albo odmowa). Zdanie
  /// o udostępnieniu Maca w Tailscale osobie z innego konta schowane pod małym „?”.
  @ViewBuilder private var linkMaker: some View {
    let _ = box.rev
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(verbatim: MultiplayerSettingsClassic.Copy.linkAsk).font(help).foregroundStyle(UI.muted).lineLimit(1)
        Button { Self.createLink(box, model, actions) } label: { Text(verbatim: MultiplayerSettingsClassic.Copy.copyInvite) }
          .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline()
          .mpControl(.createLink)
        Button { sharingOpen.toggle() } label: { Text(verbatim: "?") }
          .moButton(.quiet, size: .small, arrow: false).fixedSize()
          .mpControl(.disclosure)
          .help(SM.sharing)
          .accessibilityLabel(SM.sharingLink)
        Spacer(minLength: 0)
      }
      switch invite.stage {
      case .none: EmptyView()
      case let .failed(t):
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.amber).fixedSize(horizontal: false, vertical: true)
      case .making:
        Text(verbatim: IC.making).font(help).foregroundStyle(MPSurface.tx2)
      case .made:
        HStack(spacing: 8) {
          Text(verbatim: invite.copied ? MultiplayerSettingsClassic.Copy.linkCopied : IC.made).font(help).foregroundStyle(MPSurface.tx2)
            .fixedSize(horizontal: false, vertical: true)
          Button { invite.newLinkAndCopy() } label: { Text(verbatim: IC.newLink) }
            .moButton(.quiet, size: .small, arrow: false).fixedSize()
            .mpControl(.newLink)
            .help("The old link stops working and a new one is copied")
          Spacer(minLength: 0)
        }
      }
      if sharingOpen {
        Text(verbatim: SM.sharing).font(help).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
        Button { NSWorkspace.shared.open(SM.sharingURL) } label: {
          Text(verbatim: SM.sharingLink).font(help).foregroundStyle(MPSurface.tx2).underline()
        }
        .buttonStyle(.plain)
        .mpControl(.tailscaleSharing)
      }
    }
  }

  /// Zaproszony, droga zapasowa (Details): pole i „Paste”. Link otwarty z `modularos://` od razu staje się kartą.
  @ViewBuilder private var pasteField: some View {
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
    }
  }

  /// Karta „Connect with” linku (z `modularos://` albo z pola w Details) i zdanie wyniku. Bez karty i zdania nic.
  @ViewBuilder private var linkCard: some View {
    let _ = box.rev
    VStack(alignment: .leading, spacing: 0) {
      // W czasie „Connecting…” karta z kliknięciem się nie podmienia.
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
        }
        .padding(.bottom, 10)
      }
      if let s = invite.sentence {
        Text(verbatim: s.text).font(help).foregroundStyle(color(s.tone)).fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 8)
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

  // MARK: polecenie wejścia (droga awaryjna pod „Show details”)

  private func commandBox(_ c: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(verbatim: c).font(code()).foregroundStyle(MPSurface.tx2).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WindowTokens.Classic.control.color))
      Button { actions.perform(.copyCommand) } label: { Text(verbatim: "Copy") }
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
    case .command:
      // Polecenie wejścia nie stoi na drodze głównej: pilnuje go strażnik, a przy nieudanej naprawie stoi pod
      // „Show details” linii zdrowia.
      EmptyView()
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
    case let .valueRow(t, value, detail):
      HStack(spacing: 6) {
        Text(verbatim: t).font(help).foregroundStyle(MPSurface.tx2).lineLimit(1)
        Spacer(minLength: 6)
        Text(verbatim: value).font(help).foregroundStyle(UI.text).lineLimit(1).truncationMode(.tail).layoutPriority(1)
        // Projekt sesji: osobna przygaszona etykieta przy tytule (ustępuje miejsca tytułowi).
        if let detail { Text(verbatim: detail).font(help).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail) }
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

/// Menu „…” karty strony Multiplayera: zwykłe menu macOS pod kursorem (bez fokusu na stronie). Pozycja robi to samo co
/// przycisk tej pozycji; samo otwarcie niczego nie zmienia.
final class MPMoreMenu: NSObject {
  private var runs: [() -> Void] = []
  /// Testy podmieniają pokazanie (menu nigdy nie wychodzi na ekran w przebiegu testów).
  static var present: (NSMenu) -> Void = { m in
    if TestRun.isActive { return }
    m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  static func show(_ items: [(String, () -> Void)]) {
    let target = MPMoreMenu()
    let menu = NSMenu()
    menu.autoenablesItems = false
    for (i, (title, run)) in items.enumerated() {
      target.runs.append(run)
      let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
      item.target = target
      item.tag = i
      menu.addItem(item)
    }
    // Menu trzyma cel tak długo, jak samo żyje.
    objc_setAssociatedObject(menu, &MPMoreMenu.key, target, .OBJC_ASSOCIATION_RETAIN)
    present(menu)
  }

  /// Menu z liniami informacyjnymi (pozycja bez akcji = nieklikalna, np. „Always allow · answered 3 times today”).
  static func show(lines items: [(String, (() -> Void)?)]) {
    let target = MPMoreMenu()
    let menu = NSMenu()
    menu.autoenablesItems = false
    for (title, run) in items {
      let item = NSMenuItem(title: title, action: run == nil ? nil : #selector(pick(_:)), keyEquivalent: "")
      if let run {
        item.target = target
        item.tag = target.runs.count
        target.runs.append(run)
      } else {
        item.isEnabled = false
      }
      menu.addItem(item)
    }
    objc_setAssociatedObject(menu, &MPMoreMenu.key, target, .OBJC_ASSOCIATION_RETAIN)
    present(menu)
  }

  private static var key = 0
  @objc private func pick(_ sender: NSMenuItem) { if runs.indices.contains(sender.tag) { runs[sender.tag]() } }
}

/// Etap 5: link z `modularos://` na stronie Multiplayera (karta „Connect with”). Testy podmieniają `open`.
enum MultiplayerURLOpening {
  /// Etap 3: karta „Connect with” pod wcięciem (People), gdy prawa powierzchnia może stać; inaczej strona Ustawień.
  static var open: () -> Void = {
    if RightSurfaceController.shared.showConnect() { return }
    _ = SettingsWindow.show(section: .multiplayer)
  }

  /// Karta linku na stronie i strona na wierzchu. Jak „Paste”: link idzie do pola modelu, `peers/join` dopiero po
  /// kliknięciu „Connect”.
  static func show(_ link: String, box: MultiplayerInviteBox = .shared) {
    box.invite.paste { link }
    open()
  }
}
