// Powierzchnia People po prawej pod wcięciem jako dane: sowa w prawym skrzydle pasa, lista sparowanych osób, sekcja
// „In flight” z wysłanymi pytaniami i wątek rozmowy z jedną osobą (klik w osobę: dymki obu stron, pole wiadomości,
// „Give to my agent”; rozkład wątku: `RightThread`). Czysta logika i sterownik bez AppKit; rysunek:
// `RightSurfacePeopleView` (aplikacja).
//
// Odczyty: `GET status` (wyłącznik przyjmowania), `GET peers`, `GET outbox`, przy otwartym wątku `GET thread/{peerId}`
// (jeden odczyt na cały wątek, w tym samym rytmie), `GET outbox/sessions` po kliku „Give to my agent”.
//
// Zasady, których pilnuje (testy w `RightPeopleTests`):
//   · sowa stoi w pasie wyłącznie przy włączonym Multiplayerze i co najmniej jednej aktywnej parze z osobą (nie
//     z własnym Makiem) albo przy czekającej karcie zgody na parę (także pierwszej, gdy pary jeszcze nie ma: to jedyny
//     znak, że karta czeka); bez tego i przy wyłączonym Multiplayerze prawy koniec skrzydła jest pusty;
//   · zgoda zapraszającego przy drodze linkiem to jedno kliknięcie „Connect” na karcie w People (`peers/accept`
//     z kluczem, który karta pokazała), bez porównania kodu; droga kodem zostaje w Settings (karta mówi to jednym
//     zdaniem i ma „Open Settings”); bez kliknięcia nic nie wychodzi;
//   · odświeżanie co 10 s tylko przy otwartej powierzchni; przy zamkniętej jeden odczyt na rytm pasa (30 s), wyłącznie
//     po to, żeby wiedzieć, czy sowa ma stać i czy czeka nieotwarta odpowiedź; bez Multiplayera nic nie jest czytane;
//   · kropka przy sowie = odpowiedź, której karty człowiek jeszcze nie zamknął przyciskiem „Done”; to, co skończyło
//     się przed pierwszym odczytem, liczy się jako otwarte (start aplikacji nie zapala starych kropek);
//   · otwarcie wątku liczy odpowiedzi tej osoby jako otwarte (kropka przy sowie gaśnie), także te, które przyjdą przy
//     otwartym wątku; wpisanie odpowiedzi do własnej sesji wyłącznie po kliku w jej wiersz, bez wyboru domyślnego;
//   · wiadomość (na drucie zwykłe pytanie do osoby, `ask-person`) wychodzi wyłącznie z gestu „Send” (klik albo Enter
//     w polu wątku) przez `MultiplayerPanel` tymi samymi trasami
//     i strażnikami co w Ustawieniach (podgląd, token, druga zgoda przy masce, silny sekret bez wysyłki). Jeden gest
//     „Ask” pobiera podgląd i, gdy usługa niczego nie zamaskowała, wysyła dokładnie ten tekst; przy masce wysyłka
//     czeka na osobny klik „Send as shown” po przerwie od pokazania maski; bez gestu nic nie wychodzi;
//   · odpowiedź osoby to dane: bez sekwencji sterujących i zmiany kierunku pisma, pokazana w całości (zawijana).
import CoreGraphics
import Foundation

/// Sowa w prawym skrzydle pasa: kropka przy nieotwartej odpowiedzi i liczba czekających pytań przychodzących.
public struct MacWingOwl: Equatable, Sendable {
  public var dot: Bool
  public var count: Int
  /// Powierzchnia People stoi teraz po prawej.
  public var open: Bool
  /// Karta osoby czeka w „Waiting for you” (prośba o sparowanie, porównanie kodów; `RightPeople.pairRequest`): coś
  /// czeka na decyzję, więc ukryta sowa wraca (`NotchVisibility.owl`). Rysunku sowy nie zmienia.
  public var pairing: Bool

  /// Identyfikator kliku sowy na drodze kliku znaku osoby w pasie (`WidgetActions.personAsk`).
  public static let tapId = "people.owl"

  public init(dot: Bool = false, count: Int = 0, open: Bool = false, pairing: Bool = false) {
    self.dot = dot
    self.count = count
    self.open = open
    self.pairing = pairing
  }
}

/// Osoba na liście People.
public struct RightPeoplePerson: Equatable, Sendable {
  public var peerId: String
  public var name: String
  public var metal: String
}

/// Wiersz „In flight”.
public struct RightFlightRow: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    /// W drodze albo czeka na odpowiedź.
    case waiting
    /// Odpowiedź jest.
    case answered
    /// Skończone bez odpowiedzi (słowo: `declined`, `expired`, `canceled`, `failed`).
    case ended(String)
  }

  public var id: String
  public var peerId: String
  public var name: String
  public var topic: String
  public var state: State
  /// Czas względny (`now`, `4m`, `2h`, `3d`).
  public var time: String
  /// Odpowiedź, której karty jeszcze nie zamknięto przyciskiem „Done”.
  public var unread: Bool
}

/// Stan brzegowy powierzchni: jedno zdanie i jeden przycisk.
public enum RightPeopleEdge: Equatable, Sendable {
  case none
  case noTailscale
  case unreachable

  public var sentence: String {
    switch self {
    case .none: return ""
    case .noTailscale: return "Tailscale isn’t running on this Mac."
    case .unreachable: return "The agents service isn’t answering."
    }
  }

  public var button: String {
    switch self {
    case .none: return ""
    case .noTailscale: return "Open Settings"
    case .unreachable: return "Try again"
    }
  }
}

/// Karta odpowiedzi.
public struct RightPeopleAnswer: Equatable, Sendable {
  public var id: String
  public var peerId: String
  public var name: String
  public var time: String
  public var question: String
  /// nil = cała odpowiedź jeszcze się czyta.
  public var answer: String?
  /// Usługa skróciła odpowiedź po drodze.
  public var truncated: Bool
}

public enum RightPeopleEffect: Equatable, Sendable {
  case readPeers
  case readOutbox
  /// Otwarty wątek z osobą `peerId`.
  case readThread(String)
}

public struct RightPeople: Equatable, Sendable {
  /// Rytm odczytów: jak pas (30 s w spoczynku, 10 s przy otwartej powierzchni).
  public static let restMs: Double = OwnBand.restMs
  public static let openMs: Double = OwnBand.openMs
  /// Rodzaje zadań, które są pytaniami do osób.
  public static let kinds: Set<String> = ["ask-agent", "ask-person"]
  /// Najwięcej wierszy „In flight”.
  public static let flightMax = 6
  /// Sufit wysokości powierzchni People (wyżej treść przewija się w środku).
  public static let maxHeight: CGFloat = 480

  public private(set) var peers: [MultiplayerPeer]?
  public private(set) var rows: [MultiplayerOutboxRow] = []
  /// Odpowiedzi zamknięte przyciskiem „Done” (i wszystko, co skończyło się przed pierwszym odczytem).
  public private(set) var opened: Set<String> = []
  var baselined = false
  /// Ostatni odczyt nie dostał odpowiedzi usługi.
  public private(set) var unreachable = false
  var lastRead: Double = -.infinity
  /// Powierzchnia stoi po prawej.
  public private(set) var open = false
  /// Karta odpowiedzi: zadanie i jego całe pytanie i odpowiedź (`GET outbox/{id}`).
  public private(set) var answerId: String?
  public private(set) var item: MultiplayerOutboxItem?
  /// „Show more” rozwinięte na karcie odpowiedzi.
  public var expanded = false
  /// Barwy głów i zamiary zaproszeń (pamięć aplikacji, `MultiplayerPeopleLook`).
  public var metals: [String: String] = [:]
  public var intents: [String: String] = [:]
  /// Otwarty wątek rozmowy (osoba) i jego ostatni odczyt (`GET thread/{peerId}`) z chwilą odczytu.
  public private(set) var threadPeer: String?
  public private(set) var thread: MPThread?
  public private(set) var threadReadAt: Double = 0
  /// Odczyt wątku się nie udał, a wcześniejszego nie ma.
  public private(set) var threadFailed = false
  /// Tarcza w nagłówku wątku rozwinięta.
  public internal(set) var identityOpen = false
  /// Lista „Give to my agent” pod odpowiedzią (nil = zwinięta).
  public internal(set) var give: RightThreadGive?
  /// Odpowiedzi wpisane do własnej sesji: zadanie → nazwa sesji (linia „In <sesja>’s prompt · not sent”).
  public internal(set) var given: [String: String] = [:]

  public init() {}

  // MARK: odczyty

  /// Takt: para odczytów, gdy minął czas rytmu (10 s przy otwartej powierzchni, 30 s przy zamkniętej).
  public mutating func tick(now: Double) -> [RightPeopleEffect] {
    guard now - lastRead >= (open ? Self.openMs : Self.restMs) else { return [] }
    lastRead = now
    return [.readPeers, .readOutbox] + (open ? threadPeer.map { [.readThread($0)] } ?? [] : [])
  }

  public mutating func peers(_ r: Result<[MultiplayerPeer], MultiplayerCallError>) {
    switch r {
    case let .success(list):
      peers = list
      unreachable = false
    case .failure(.unreachable), .failure(.refused(503, _)):
      unreachable = true
    case .failure:
      break
    }
  }

  /// `GET outbox`: tylko pytania do osób. Pierwszy udany odczyt oznacza wszystkie odpowiedzi jako otwarte.
  public mutating func outbox(_ r: Result<[MultiplayerOutboxRow], MultiplayerCallError>) {
    guard case let .success(list) = r else { return }
    rows = list.filter { Self.kinds.contains($0.kind) }
    if !baselined {
      baselined = true
      opened.formUnion(rows.filter { $0.state == "answered" }.map(\.id))
    }
    let ids = Set(rows.map(\.id))
    opened = opened.filter { ids.contains($0) }
    markThreadOpened()
  }

  /// Odpowiedzi osoby z otwartego wątku liczą się jako otwarte (to samo, co dotąd robiło „Done” na karcie odpowiedzi).
  mutating func markThreadOpened() {
    guard let p = threadPeer else { return }
    opened.formUnion(rows.filter { $0.to.peerId == p && $0.state == "answered" }.map(\.id))
    if let t = thread, t.peerId == p { opened.formUnion(t.items.filter { $0.mine && $0.state == "answered" }.map(\.id)) }
  }

  /// Multiplayer wyłączony: nic nie zostaje (ani sowa, ani lista).
  public mutating func clear() {
    peers = nil
    status = nil
    consentBusy = nil
    consentFailed = nil
    connected = nil
    rows = []
    unreachable = false
    open = false
    answerId = nil
    item = nil
    lastRead = -.infinity
    closeThread()
  }

  // MARK: powierzchnia

  /// Otwarcie: następny takt czyta od razu.
  public mutating func show() {
    open = true
    lastRead = -.infinity
  }

  public mutating func close() {
    open = false
    consentFailed = nil
    connected = nil
    answerId = nil
    item = nil
    expanded = false
    closeThread()
  }

  // MARK: wątek rozmowy

  /// Klik w osobę: wątek z nią; następny takt czyta od razu. Odpowiedzi tej osoby liczą się jako otwarte.
  public mutating func openThread(_ peerId: String) {
    if threadPeer != peerId {
      thread = nil
      threadFailed = false
      give = nil
      identityOpen = false
    }
    threadPeer = peerId
    answerId = nil
    item = nil
    expanded = false
    lastRead = -.infinity
    markThreadOpened()
  }

  /// Powrót do People.
  public mutating func closeThread() {
    threadPeer = nil
    thread = nil
    threadFailed = false
    identityOpen = false
    give = nil
  }

  /// Wynik `GET thread/{peerId}` (tylko dla wątku, który nadal stoi).
  public mutating func threadRead(_ r: Result<MPThread, MultiplayerCallError>, peerId: String, at: Double) {
    guard threadPeer == peerId else { return }
    switch r {
    case let .success(t) where t.peerId == peerId:
      thread = t
      threadReadAt = at
      threadFailed = false
      markThreadOpened()
      // Lista „Give to my agent” stoi tylko przy odpowiedzi, która nadal jest w wątku.
      if let g = give, !t.items.contains(where: { $0.id == g.taskId && $0.answer != nil }) { give = nil }
    default:
      if thread == nil { threadFailed = true }
    }
  }

  /// Wątek do rysunku (nil = żaden nie stoi).
  public func threadView(now: Double, zone: TimeZone) -> RightThreadView? {
    guard let p = threadPeer else { return nil }
    let peer = peers?.first { $0.peerId == p }
    let name = peer.map { Self.name($0.displayName) } ?? thread?.displayName.map { Self.name($0) } ?? "Someone"
    let identity = peer.map { RightThreadIdentity(login: MultiplayerPane.clean($0.login ?? "—"), words: $0.words.map { MultiplayerPane.clean($0) }) }
    let rows = thread.map { RightThread.rows($0, now: now, readAt: threadReadAt, zone: zone, given: given) }
    return RightThreadView(peerId: p, name: name, metal: metals[p] ?? "patina", identity: identity, identityOpen: identityOpen,
                           rows: rows, more: thread?.more ?? false, failed: threadFailed && thread == nil, give: give)
  }

  /// Karta odpowiedzi zadania `id` (tylko wiersz z odpowiedzią). Całą odpowiedź przynosi `outbox/{id}`.
  @discardableResult
  public mutating func openAnswer(_ id: String) -> Bool {
    guard rows.contains(where: { $0.id == id && $0.state == "answered" }) else { return false }
    answerId = id
    item = nil
    expanded = false
    return true
  }

  public mutating func answerRead(_ r: Result<MultiplayerOutboxItem, MultiplayerCallError>, id: String) {
    guard answerId == id, case let .success(i) = r, i.id == id else { return }
    item = i
  }

  /// „Done”: karta się zamyka, kropka przy sowie gaśnie.
  public mutating func done() {
    if let id = answerId { opened.insert(id) }
    answerId = nil
    item = nil
    expanded = false
  }

  /// Karta zamknięta bez „Done” (pole pytania, inna rzecz po prawej): kropka zostaje.
  public mutating func leaveAnswer() {
    answerId = nil
    item = nil
    expanded = false
  }

  // MARK: co widać

  /// Sparowane, aktywne osoby (bez własnych Maków), po imieniu.
  public var people: [RightPeoplePerson] {
    (peers ?? [])
      .filter { $0.state == "active" && MultiplayerPane.isPerson($0, intents: intents) }
      .map { RightPeoplePerson(peerId: $0.peerId, name: Self.name($0.displayName), metal: metals[$0.peerId] ?? "patina") }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// Sowa ma powód stać: aktywna para z osobą albo karta zgody na parę (`consentWaiting`; przy pierwszym parowaniu to
  /// jedyny znak, że karta czeka). Powierzchnia People zamyka się, gdy powodu nie ma.
  public var hasPair: Bool { !people.isEmpty || consentWaiting }

  /// Czeka karta zgody na parę pod wcięciem (link albo kod).
  public var consentWaiting: Bool { linkInvite != nil || codeConsent != nil }

  /// „Connect” albo „Decline” karty zgody w drodze (`peerId`): przyciski czekają na wynik.
  public internal(set) var consentBusy: String?
  /// Zdanie po nieudanym „Connect” albo „Decline” (karta zostaje).
  public internal(set) var consentFailed: String?
  /// Imię osoby, z którą właśnie połączono (jedna linia „Connected with <imię>.” do zamknięcia powierzchni).
  public internal(set) var connected: String?

  /// Czeka odpowiedź, której karty nie zamknięto.
  public var unread: Bool { rows.contains { $0.state == "answered" && !opened.contains($0.id) } }

  /// `GET status` (wyłącznik przyjmowania pytań od ludzi); nil = jeszcze nie odczytano.
  public private(set) var status: MultiplayerStatus?

  /// Coś od osoby czeka na decyzję człowieka poza pytaniami: to samo, co Settings › Plugins › Multiplayer pokazuje
  /// jako kartę osoby w „Waiting for you” (prośba o sparowanie, porównanie kodów, nowy klucz). Liczone tą samą funkcją
  /// co strona (`MultiplayerSettingsClassic.lists`), więc zaproszenie wstrzymane przez wyłączone przyjmowanie
  /// (`MultiplayerPane.isHeld`) się nie liczy. Pytania i prośby do agenta niesie licznik sowy. Przed pierwszym
  /// odczytem statusu: samo zaproszenie przychodzące od osoby.
  public var pairRequest: Bool {
    let list = peers ?? []
    guard let st = status else {
      return list.contains { $0.state == "invited-in" && MultiplayerPane.isPerson($0, intents: intents) }
    }
    var i = MultiplayerPaneInput(vault: .empty, status: st, peers: list, command: "", thisMac: "")
    i.intents = intents
    let split = MultiplayerPane.split(i)
    return MultiplayerSettingsClassic.lists(i, st, macs: split.macs, people: split.people).waiting.contains { $0.kind == .person }
  }

  /// Zgoda zapraszającego przy drodze linkiem: pierwsze (w kolejności usługi) zaproszenie, które przyszło linkiem z tego Maca (`viaLink`,
  /// osoba albo własny Mac), z nazwą i loginem do karty „<imię> opened your invite” z „Connect” (ta sama zgoda co
  /// `MPAction.accept` na stronie). Bez porównania kodu: link przypiął klucz. nil = nic takiego nie czeka.
  public var linkInvite: RightPeopleLinkInvite? {
    (peers ?? []).first { $0.state == "invited-in" && $0.viaLink == true && !held($0) }
      .map { RightPeopleLinkInvite(peerId: $0.peerId, keyId: $0.keyId, name: Self.name($0.displayName),
                                   login: MultiplayerPane.clean($0.login ?? "—"),
                                   ownMac: !MultiplayerPane.isPerson($0, intents: intents)) }
  }

  /// Prośba osoby o parę drogą kodem (bez linku z tego Maca) albo para z osobą czekająca na porównanie kodu: karta pod
  /// wcięciem mówi jednym zdaniem, że kod porównuje się w Settings, i ma „Open Settings”. Gdy czeka karta linku, stoi
  /// tylko ona. Własny Mac drogą kodem zostaje w całości w Settings (człowiek sam wpisał tam adres).
  public var codeConsent: RightPeopleCodeConsent? {
    guard linkInvite == nil else { return nil }
    return (peers ?? []).first { p in
      guard MultiplayerPane.isPerson(p, intents: intents) else { return false }
      return (p.state == "invited-in" && p.viaLink != true && !held(p)) || p.state == "unconfirmed"
    }.map { RightPeopleCodeConsent(peerId: $0.peerId, name: Self.name($0.displayName), compare: $0.state == "unconfirmed") }
  }

  /// Zaproszenie od osoby przy wyłączonym przyjmowaniu: strona go nie pokazuje, więc karta też nie.
  private func held(_ p: MultiplayerPeer) -> Bool {
    p.state == "invited-in" && status?.acceptRequests == false && MultiplayerPane.isPerson(p, intents: intents)
  }

  /// `GET status`: wyłącznik przyjmowania. Brak odpowiedzi zostawia poprzedni stan.
  public mutating func status(_ r: Result<MultiplayerStatus, MultiplayerCallError>) {
    if case let .success(st) = r { status = st }
  }

  /// Sowa w pasie: przy co najmniej jednej aktywnej parze z osobą albo przy czekającej karcie zgody na parę (wtedy
  /// `pairing`, więc wraca także ukryta). Klik w nią otwiera People z kartą.
  public func owl(count: Int) -> MacWingOwl? {
    hasPair ? MacWingOwl(dot: unread, count: max(0, count), open: open, pairing: pairRequest || consentWaiting) : nil
  }

  /// Stan brzegowy (pierwszeństwo: brak Tailscale, potem brak odpowiedzi usługi).
  public func edge(tailscale: Bool) -> RightPeopleEdge {
    if !tailscale { return .noTailscale }
    if unreachable { return .unreachable }
    return .none
  }

  /// Wiersze „In flight”: najnowsze najpierw, najwyżej `flightMax`.
  public func flight(now: Double) -> [RightFlightRow] {
    rows.sorted { $0.createdAt > $1.createdAt }.prefix(Self.flightMax).map { r in
      let state: RightFlightRow.State
      let at: Double
      switch r.state {
      case "answered":
        state = .answered
        at = r.endedAt ?? r.at("Answer") ?? r.createdAt
      case _ where r.isOpen || r.state == "canceling":
        state = .waiting
        at = r.createdAt
      default:
        state = .ended(Self.endWord(r.state))
        at = r.endedAt ?? r.createdAt
      }
      return RightFlightRow(id: r.id, peerId: r.to.peerId, name: name(of: r), topic: Self.topic(r.quoteHead), state: state,
                            time: Self.ago(at, now: now), unread: r.state == "answered" && !opened.contains(r.id))
    }
  }

  /// Karta odpowiedzi (nil = żadna nie jest otwarta).
  public func answer(now: Double) -> RightPeopleAnswer? {
    guard let id = answerId, let r = rows.first(where: { $0.id == id }) else { return nil }
    let at = r.endedAt ?? r.at("Answer") ?? r.createdAt
    let quote = item.map { MultiplayerQuestionPane.cleanMultiline($0.quote) } ?? MultiplayerPane.clean(r.quoteHead ?? "")
    let text = item?.answer.map { MultiplayerPersonPane.answerText($0.text) }
    return RightPeopleAnswer(id: id, peerId: r.to.peerId, name: name(of: r), time: Self.ago(at, now: now), question: quote,
                             answer: text ?? (item == nil ? nil : ""), truncated: item?.answer?.truncated ?? false)
  }

  // MARK: słowa

  func name(of r: MultiplayerOutboxRow) -> String {
    if let p = peers?.first(where: { $0.peerId == r.to.peerId }) { return Self.name(p.displayName) }
    return Self.name(r.to.displayName ?? "")
  }

  static func name(_ s: String) -> String {
    let n = MultiplayerPane.clean(s).trimmingCharacters(in: .whitespaces)
    return n.isEmpty ? "Someone" : n
  }

  /// Temat pytania: pierwszy wiersz początku pytania, bez znaków sterujących (widok ucina go na końcu, nie w środku).
  static func topic(_ head: String?) -> String {
    let first = (head ?? "").split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
    return MultiplayerPane.clean(first).trimmingCharacters(in: .whitespaces)
  }

  static func endWord(_ state: String) -> String {
    switch state {
    case "declined": return "declined"
    case "expired": return "expired"
    case "canceled": return "canceled"
    default: return "didn’t arrive"
    }
  }

  /// Czas względny: `now` poniżej minuty, potem minuty, godziny i dni.
  public static func ago(_ at: Double, now: Double) -> String {
    let s = max(0, (now - at) / 1000)
    if s < 60 { return "now" }
    if s < 3_600 { return "\(Int(s / 60))m" }
    if s < 86_400 { return "\(Int(s / 3_600))h" }
    return "\(Int(s / 86_400))d"
  }
}

// MARK: - sterownik

/// Odczyty powierzchni People na prawdziwym kliencie. Bez włączonego Multiplayera nic nie czyta i sowy nie ma.
/// Wątek główny.
public final class RightPeopleDriver {
  public private(set) var model = RightPeople()
  private let client: MultiplayerClient
  private let isOn: () -> Bool
  private let clock: () -> Double
  private let memory: () -> (metals: [String: String], intents: [String: String])
  private var busy = 0
  /// Wołane po każdej zmianie (pas, okno).
  public var changed: () -> Void = {}

  public init(client: MultiplayerClient, isOn: @escaping () -> Bool, clock: @escaping () -> Double,
              memory: @escaping () -> (metals: [String: String], intents: [String: String]) = { ([:], [:]) }) {
    self.client = client
    self.isOn = isOn
    self.clock = clock
    self.memory = memory
  }

  /// Takt co sekundę (z taktu pasa); odczyt dopiero po swoim czasie.
  public func tick() {
    guard isOn() else {
      if model != RightPeople() { model.clear(); changed() }
      return
    }
    guard busy == 0 else { return }
    let fx = model.tick(now: clock())
    guard !fx.isEmpty else { return }
    let m = memory()
    model.metals = m.metals
    model.intents = m.intents
    for e in fx { run(e) }
  }

  private func run(_ e: RightPeopleEffect) {
    busy += 1
    switch e {
    case .readPeers:
      // Najpierw wyłącznik przyjmowania, potem pary: sowa wie, czy zaproszenie od osoby stoi w „Waiting for you”.
      client.status { [weak self] st in
        guard let self else { return }
        self.client.peers { [weak self] r in
          guard let self else { return }
          self.busy -= 1
          guard self.isOn() else { return }
          self.model.status(st)
          self.model.peers(r)
          self.changed()
        }
      }
    case .readOutbox:
      client.outbox { [weak self] r in
        guard let self else { return }
        self.busy -= 1
        guard self.isOn() else { return }
        self.model.outbox(r)
        self.changed()
      }
    case let .readThread(p):
      client.thread(peerId: p) { [weak self] r in
        guard let self else { return }
        self.busy -= 1
        guard self.isOn() else { return }
        self.model.threadRead(r, peerId: p, at: self.clock())
        self.changed()
      }
    }
  }

  /// Powierzchnia staje: odczyt od razu, potem co 10 s. Odczyt rusza przed zgłoszeniem zmiany, więc powierzchnia
  /// nie zamyka się na starym odczycie par (np. prośba o parę przyszła po ostatnim odczycie), dopóki ten trwa.
  public func show() {
    guard isOn() else { return }
    model.show()
    tick()
    changed()
  }

  /// Odczyt w drodze (stara lista par może się jeszcze zmienić).
  public var reading: Bool { busy > 0 }

  public func close() {
    guard model.open else { return }
    model.close()
    changed()
  }

  /// Ponowienie po braku odpowiedzi usługi (przycisk „Try again”).
  public func retry() {
    model.show()
    tick()
  }

  /// Klik w wiersz z odpowiedzią: karta i odczyt całej odpowiedzi.
  public func openAnswer(_ id: String) {
    guard isOn(), model.openAnswer(id) else { return }
    changed()
    client.outboxItem(id: id) { [weak self] r in
      guard let self, self.isOn() else { return }
      self.model.answerRead(r, id: id)
      self.changed()
    }
  }

  public func done() {
    model.done()
    changed()
  }

  public func leaveAnswer() {
    guard model.answerId != nil else { return }
    model.leaveAnswer()
    changed()
  }

  public func showMore() {
    model.expanded = true
    changed()
  }

  // MARK: wątek rozmowy

  /// Klik w osobę (albo w jej wiersz „In flight”): wątek z nią i odczyt od razu. Nic nie wysyła.
  public func openThread(_ peerId: String) {
    guard isOn(), model.open else { return }
    model.openThread(peerId)
    changed()
    tick()
  }

  /// „‹” w nagłówku wątku albo `esc`: z powrotem People.
  public func closeThread() {
    guard model.threadPeer != nil else { return }
    model.closeThread()
    changed()
  }

  /// Klik w tarczę: kto to jest (konto i kod słowny); drugi klik chowa.
  public func toggleIdentity() {
    guard model.threadPeer != nil else { return }
    model.identityOpen.toggle()
    changed()
  }

  /// Odczyt wątku od razu (po wysłanej wiadomości).
  public func rereadThread() {
    guard model.threadPeer != nil else { return }
    model.lastRead = -.infinity
    tick()
  }

  /// Klik „Give to my agent” pod odpowiedzią: lista własnych sesji, które przyjmują prompt (`outbox/sessions`). Nic nie
  /// wpisuje; drugi klik zwija listę.
  public func openGive(_ taskId: String) {
    guard isOn(), model.give?.busy == nil else { return }
    if model.give?.taskId == taskId { model.give = nil; changed(); return }
    guard model.thread?.items.contains(where: { $0.id == taskId && $0.mine && $0.answer != nil }) == true else { return }
    model.give = RightThreadGive(taskId: taskId)
    changed()
    client.returnSessions { [weak self] r in
      guard let self, self.model.give?.taskId == taskId else { return }
      switch r {
      case let .success(list): self.model.give?.sessions = list
      case .failure: self.model.give?.sessions = []; self.model.give?.failed = RightThread.giveRefusal(nil)
      }
      self.changed()
    }
  }

  /// Klik w wiersz sesji na liście: tekst odpowiedzi wpisany do tej sesji bez Entera (`outbox/{id}/give`). Tylko sesja,
  /// która stoi na pokazanej liście; jeden gest naraz.
  public func giveTo(_ sid: String) {
    guard isOn(), let g = model.give, g.busy == nil, let s = g.sessions?.first(where: { $0.sid == sid }) else { return }
    model.give?.busy = sid
    model.give?.failed = nil
    changed()
    client.give(taskId: g.taskId, sid: sid) { [weak self] r in
      guard let self, self.model.give?.taskId == g.taskId else { return }
      self.model.give?.busy = nil
      switch r {
      case .ok:
        self.model.given[g.taskId] = MultiplayerPane.clean(s.name)
        self.model.give = nil
      case let .refused(_, code): self.model.give?.failed = RightThread.giveRefusal(code)
      case .failed: self.model.give?.failed = RightThread.giveRefusal(nil)
      }
      self.changed()
    }
  }

  // MARK: zgoda na parę

  /// Klik „Connect” na karcie „<imię> opened your invite”: `peers/accept` z kluczem, który pokazała karta (przypięty
  /// linkiem), więc para jest aktywna bez porównania kodu. Tylko karta, która nadal stoi z tym samym kluczem; jeden
  /// gest naraz. Po wyniku pary czytają się od razu.
  public func connect(_ c: RightPeopleLinkInvite) {
    guard isOn(), model.consentBusy == nil, let now = model.linkInvite, now == c, let k = c.keyId else { return }
    model.consentBusy = c.peerId
    model.consentFailed = nil
    changed()
    client.accept(peerId: c.peerId, keyId: k) { [weak self] r in
      guard let self else { return }
      self.model.consentBusy = nil
      if case .ok = r {
        self.model.connected = c.ownMac ? nil : c.name
      } else {
        self.model.consentFailed = RightPeopleLinkInvite.failed
      }
      self.reread()
    }
  }

  /// Klik „Decline”: zaproszenie znika, nic nie zostaje udostępnione.
  public func decline(_ c: RightPeopleLinkInvite) {
    guard isOn(), model.consentBusy == nil, model.linkInvite?.peerId == c.peerId else { return }
    model.consentBusy = c.peerId
    model.consentFailed = nil
    changed()
    client.decline(peerId: c.peerId) { [weak self] r in
      guard let self else { return }
      self.model.consentBusy = nil
      if case .ok = r {} else { self.model.consentFailed = RightPeopleLinkInvite.failed }
      self.reread()
    }
  }

  /// Odczyt par od razu (po decyzji karta znika albo para staje się aktywna).
  private func reread() {
    model.lastRead = -.infinity
    changed()
    tick()
  }
}

// MARK: - pytanie do osoby

/// Pole pytania w powierzchni People jako dane do rysunku (z `MultiplayerPanel.askModel(notch:)`).
public struct RightPeopleAsk: Equatable, Sendable {
  public var peerId: String
  public var name: String
  public var text: String
  public var placeholder: String
  /// Pole przyjmuje pisanie (nic nie jest w drodze).
  public var editable: Bool
  /// Zdanie pod polem (stan albo błąd) i jego barwa.
  public var sentence: String?
  public var sentenceTone: MPTone
  /// Usługa zamaskowała coś w tekście: co wyjdzie (zdanie w bursztynie) i osobny przycisk „Send as shown”.
  public var masked: String?
  /// „Ask” może teraz ruszyć (jest tekst, nic w drodze, bez sekretu).
  public var canAsk: Bool
  /// „Send as shown” może teraz ruszyć.
  public var canSendAsShown: Bool
  /// Silny sekret: nic nie wychodzi.
  public var blocked: Bool

  public init(peerId: String, name: String, text: String, placeholder: String, editable: Bool, sentence: String? = nil,
              sentenceTone: MPTone = .dim, masked: String? = nil, canAsk: Bool, canSendAsShown: Bool = false,
              blocked: Bool = false) {
    self.peerId = peerId; self.name = name; self.text = text; self.placeholder = placeholder; self.editable = editable
    self.sentence = sentence; self.sentenceTone = sentenceTone; self.masked = masked; self.canAsk = canAsk
    self.canSendAsShown = canSendAsShown; self.blocked = blocked
  }

  /// Pole z modelu ekranu osoby; nil = model nie jest ekranem pytania do osoby.
  public static func make(_ m: MultiplayerPaneModel, peerId: String, name: String) -> RightPeopleAsk? {
    var draft: (text: String, placeholder: String)?
    var masked: String?
    for l in m.lines {
      switch l {
      case let .draft(t, placeholder, _, _, _, _): draft = (t, placeholder)
      case let .signed("→", t, tone, _) where tone == .amber: masked = t
      default: break
      }
    }
    guard let d = draft else { return nil }
    let has = { (a: MPAction) in m.keys.contains { $0.action == a } }
    let busy = m.sentence.map { $0.text == "checking what leaves…" || $0.text == "saving…" } ?? false
    let blocked = m.sentence?.tone == .red && !m.keys.contains { $0.action == .previewQuestion || $0.action == .sendQuestion }
    let canAsk = !busy && !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (has(.previewQuestion) || has(.sendQuestion))
    let canShown = !busy && has(.sendQuestionAsShown)
    var sentence = m.sentence?.text
    var tone = m.sentence?.tone ?? .dim
    if busy, m.sentence?.text == "checking what leaves…" { sentence = "Checking what leaves…"; tone = .dim }
    if busy, m.sentence?.text == "saving…" { sentence = "Sending…"; tone = .dim }
    return RightPeopleAsk(peerId: peerId, name: name, text: d.text, placeholder: RightThread.placeholder(name), editable: !busy,
                          sentence: sentence, sentenceTone: tone, masked: masked, canAsk: canAsk, canSendAsShown: canShown,
                          blocked: blocked)
  }
}

/// Gest „Ask” na `MultiplayerPanel`: jedyna droga wysyłki z powierzchni People. Bez gestu nic nie wychodzi; gest pobiera
/// podgląd (`previewQuestion`) i dopiero gdy podgląd przyszedł bez maski, wysyła ten sam tekst (`sendQuestion` z tokenem
/// podglądu, strażniki panelu bez zmian). Zamaskowany tekst czeka na osobny gest „Send as shown”.
public final class RightPeopleAskFlow {
  public let panel: MultiplayerPanel
  /// Gest „Ask” czeka na podgląd (uzbrojenie trwa tylko do pierwszej zmiany stanu panelu po podglądzie).
  public private(set) var armed = false
  /// Osoba, której pole czeka na pierwszy odczyt statusu w panelu (nil = pole stoi albo nic nie czeka).
  public private(set) var pending: String?
  /// `panel.openAsk` w toku. Panel woła `onChange` synchronicznie z wnętrza `openAsk`, a wołający (`onChange` →
  /// `place()`) wołałby go znowu, zanim `pending` zdąży zniknąć: pętla bez końca i przepełnienie stosu.
  private var placing = false

  public init(panel: MultiplayerPanel) { self.panel = panel }

  /// Pole pytania do osoby `peerId`: staje od razu albo po pierwszym odczycie statusu (`place()` przy każdej zmianie
  /// panelu). Nic nie wysyła.
  public func request(_ peerId: String) {
    pending = peerId
    place()
  }

  /// Przy każdej zmianie panelu: czekające pole staje, gdy panel je przyjmie (`pending` zostaje do skutku). Wywołanie
  /// z wnętrza `openAsk` nic nie robi, bo zewnętrzne wywołanie samo rozstrzyga wynik.
  public func place() {
    guard !placing, let id = pending else { return }
    placing = true
    defer { placing = false }
    if panel.openAsk(id), pending == id { pending = nil }
  }

  /// Pole zamknięte: czekająca osoba przepada.
  public func forget() { pending = nil }

  /// Klik „Ask <imię>” albo Enter w polu.
  public func ask() {
    let keys = panel.model.keys
    if keys.contains(where: { $0.action == .sendQuestion }) {
      armed = false
      panel.perform(.sendQuestion)
    } else if keys.contains(where: { $0.action == .previewQuestion }) {
      armed = true
      panel.perform(.previewQuestion)
      changed()
    }
  }

  /// Klik „Send as shown” (tekst z maską; strażnik przerwy i druga zgoda w panelu).
  public func sendAsShown() {
    armed = false
    guard panel.model.keys.contains(where: { $0.action == .sendQuestionAsShown }) else { return }
    panel.perform(.sendQuestionAsShown)
  }

  /// Rezygnacja z gestu (Cancel, zamknięcie pola, zmiana tekstu).
  public func disarm() { armed = false }

  /// Klawisz pisania w polu (znak, ⌫, ⇧↵, ⌘V). Do panelu idzie wyłącznie przy stojącym polu pytania do osoby; bez niego
  /// (pole czeka na status) jest połykany, więc nic nie trafia do klawiszy sekcji Multiplayera. Pisanie kończy gest.
  public func key(_ e: MPKeyEvent, pasteboard: () -> String? = { nil }) -> Bool {
    guard panel.input.question == nil, panel.input.agent == nil, panel.input.person != nil else { return true }
    disarm()
    return panel.key(e, pasteboard: pasteboard)
  }

  /// Po każdej zmianie panelu: uzbrojony gest kończy się wysyłką wyłącznie przy podglądzie bez maski.
  public func changed() {
    guard armed, let a = panel.input.person else { return }
    if a.previewing || a.sending { return }
    // Podgląd jeszcze nie stanął (odpowiedź usługi w drodze): gest czeka; zdanie stanu (odmowa, brak odpowiedzi) go kończy.
    guard let p = a.preview else {
      if a.sentence != nil { armed = false }
      return
    }
    armed = false
    guard !p.blocked, p.hits == 0, p.token != nil,
          panel.model.keys.contains(where: { $0.action == .sendQuestion }) else { return }
    panel.perform(.sendQuestion)
  }
}

// MARK: - klawisze

/// Klawisze okna People. Wysyłka wyłącznie z Enter w polu (sam albo z ⌘) — ta sama droga co klik „Ask”; powtórzenie
/// klawisza, `⌥↵` i `⌃↵` nic nie robią, `⇧↵` to nowy wiersz w polu. `⇥` i strzałki w polu są połykane (pole nie zmienia
/// rodzaju prośby ani sesji powrotu).
public enum RightPeopleKeys: Equatable, Sendable {
  case ask, cancel, close, swallow, pass, field

  public static func route(keyCode: UInt16, field: Bool, command: Bool, shift: Bool, option: Bool, control: Bool,
                           isRepeat: Bool) -> RightPeopleKeys {
    switch keyCode {
    case 53: return field ? .cancel : .close
    case 36, 76:
      guard field else { return .pass }
      if isRepeat || option || control { return .swallow }
      if shift { return command ? .swallow : .field }
      return .ask
    case 48, 125, 126:
      return field ? .swallow : .pass
    default:
      return field ? .field : .pass
    }
  }
}

/// Pytania od osób, które czekają na Ciebie (odczyt skrzynki w tle): jeden wiersz w People, klik otwiera kartę pytania.
public struct RightPeopleWaiting: Equatable, Sendable {
  public var count: Int
  public var questionId: String
  public init(count: Int, questionId: String) { self.count = count; self.questionId = questionId }
}

/// Karta „<imię> opened your invite” (zgoda zapraszającego przy drodze linkiem): nazwa i login do pokazania, `peerId`
/// i `keyId` do `peers/accept`; Connect i Decline to te same akcje co na stronie Multiplayera.
public struct RightPeopleLinkInvite: Equatable, Sendable {
  public var peerId: String
  public var keyId: String?
  public var name: String
  public var login: String
  /// Twój drugi Mac (ten sam login Tailscale albo zamiar „mac”), nie inna osoba.
  public var ownMac: Bool
  public init(peerId: String, keyId: String?, name: String, login: String, ownMac: Bool = false) {
    self.peerId = peerId; self.keyId = keyId; self.name = name; self.login = login; self.ownMac = ownMac
  }
  public var title: String { "\(name) opened your invite" }
  /// Linia pod tytułem: kto (login z Tailscale) i skąd prośba.
  public var detail: String { ownMac ? "Your other Mac · \(login)" : "\(login) · from your invite link" }
  public static let connect = MultiplayerInviteModel.Copy.connect
  public static let decline = "Decline"
  public static let connecting = "Connecting…"
  public static let failed = "That didn’t go through. Try again, or open Settings."
  public static func connectedLine(_ name: String) -> String { "Connected with \(name)." }
}

/// Karta zgody na parę drogą kodem: kod porównuje się w Settings (tam stoi przycisk zgody), pod wcięciem tylko zdanie
/// i „Open Settings”.
public struct RightPeopleCodeConsent: Equatable, Sendable {
  public var peerId: String
  public var name: String
  /// Para czeka na porównanie kodu po tej stronie (`unconfirmed`), nie na przyjęcie prośby.
  public var compare: Bool
  public var title: String { compare ? "Compare the code with \(name)" : "\(name) asks to pair" }
  public static let sentence = "This pairing uses a code, which you compare in Settings."
  public static let button = "Open Settings"
}
