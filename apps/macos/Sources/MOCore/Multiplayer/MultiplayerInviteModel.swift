// Część „Invite someone” strony Multiplayera: link z zaproszeniem po obu stronach.
//   · Zapraszający: „Create invite link” (świadomy gest; gdy Multiplayer jest wyłączony, ten sam klik włącza go jak
//     „Turn on”, a link powstaje, gdy usługa zacznie słuchać), link w ramce, „Copy link” i „New link” (stare linki
//     przestają działać, dopiero potem powstaje nowy).
//   · Zaproszony: pole „Have a link? Paste it here” i „Paste” (schowek czytany dopiero po kliknięciu), także przy
//     wyłączonym Multiplayerze. Link dekoduje się lokalnie (`MultiplayerInviteLink`), karta „Connect with” pokazuje
//     nazwę i Maca w osobnych wierszach; `peers/join` idzie wyłącznie z „Connect”. Przy wyłączonym Multiplayerze ten
//     klik jest też gestem włączenia (jak „Create invite link”), a dołączenie rusza dopiero, gdy usługa słucha; gdy
//     włączenie utknie, jedno zdanie i nic nie wychodzi. Czekające dołączenie dotyczy wyłącznie linku, dla którego
//     kliknięto „Connect”: zmiana pola, „Paste” albo „Cancel” w czasie czekania je zdejmują i nic nie wychodzi.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerInviteModelTests` i `MultiplayerClassicClickTests`):
//   · link żyje tylko w pamięci tego obiektu: nie trafia na dysk, do dziennika ani do telemetrii; opis obiektu
//     (`description`, odbicie) nie zawiera linku; `forget()` (zamknięcie strony) go kasuje;
//   · wklejenie ani otwarcie linku nie dołącza ani nie włącza Multiplayera: dołącza tylko `connect()`, a i to tylko
//     dla karty, którą widać;
//   · odmowy jednym zdaniem prostym językiem, bez kodu usługi; „modularOS didn’t answer” wyłącznie wtedy, gdy milczy
//     własna usługa (drugi Mac, który nie odpowiada, kończy się zdaniem o Tailscale, a para czeka pod Connected);
//   · ponowne wklejenie linku Maca, do którego zaproszenie już czeka: „Already asked…” i ta sama para;
//   · polecenie `modularos` (karta pytania aplikacji) używa tych samych dróg: „Allow” na karcie `do multiplayer.invite`
//     tworzy link i kopiuje go do schowka (`createAndCopy`, gest człowieka), a karta `do multiplayer.join` czyta schowek
//     dopiero po kliknięciu „Paste link” (`pasted`); poleceniu wraca wyłącznie klasa (`joinOutcome`), nigdy link ani nazwa.
import Foundation

/// Link zrobiony na tym Macu: tekst do skopiowania. Opis i odbicie nie pokazują tekstu (żaden zrzut stanu go nie wyniesie).
public struct MPMadeLink: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public let text: String
  public let expiresAtMs: Int64

  public init(text: String, expiresAtMs: Int64) { self.text = text; self.expiresAtMs = expiresAtMs }

  public var description: String { "invite link (hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Stan strony zapraszającego.
public enum MPInviteStage: Equatable, Sendable {
  case none
  /// Czeka na odpowiedź usługi albo na włączenie Multiplayera.
  case making
  case made(MPMadeLink)
  case failed(String)
}

public final class MultiplayerInviteModel {
  public enum Copy {
    public static let intro = "Invite one person you trust. They paste your link in modularOS on their Mac, and you click Connect when they ask."
    public static let create = "Create invite link"
    public static let making = "Creating a link…"
    public static let made = "Send this link to one person. It works once and expires in 24 hours."
    public static let copyLink = "Copy link"
    public static let copied = "Copied"
    public static let newLink = "New link"
    public static let pasteTitle = "Have a link? Paste it here"
    public static let paste = "Paste"
    public static let connect = "Connect"
    public static let cancel = "Cancel"
    public static let codeToggle = "Pair with a code instead"
    public static let sent = "Sent. They see your request and click Connect on their Mac."
    public static let nameLabel = "Name"
    public static let macLabel = "Mac"
    public static let cardHead = "Connect with"
    public static let cardSafe = "Nothing is shared until they click Connect on their Mac too."
    public static func turnsOn(_ name: String) -> String { "Connect turns on Multiplayer on this Mac and asks \(name) to pair." }
    public static let notOn = "Multiplayer couldn’t be turned on on this Mac. Nothing was sent."
    public static let newer = "This link is from a newer modularOS. Update this Mac, then paste it again."

    public static let used = "This link was already used. Ask them for a new one."
    public static let expired = "This link has expired. Ask them for a new one."
    public static let invalid = "This isn’t a valid invite link. Copy the whole link and try again."
    public static let update = "The other Mac needs an update."
    public static let own = "This is your own invite link. Send it to someone else."
    public static let noTailscale = "This Mac isn’t connected to Tailscale. Open Tailscale, sign in, then try again."
    public static let unreachable = "Their Mac can’t be reached over Tailscale yet. modularOS keeps trying while it’s open."
    public static let clocks = "Your Mac’s clock and theirs are more than a minute apart. Set both to automatic time."
    public static let notAccepting = "They aren’t taking invites right now. Ask them to check Multiplayer on their Mac."
    public static let alreadyTrying = "Already asked. modularOS keeps trying while it’s open."
    public static let alreadySent = "Already asked. They see your request and click Connect on their Mac."
    public static let listed = "This Mac is already in your list."
    /// Wyłącznie brak odpowiedzi WŁASNEJ usługi: trasy czekające na drugi Mac mają w kliencie dłuższy limit niż usługa
    /// (`LocalMultiplayerTransport.peerWaitTimeoutMs`), więc milczący drugi Mac kończy się `unreachable`, nie tym zdaniem.
    public static let noService = "modularOS didn’t answer. Try again."
    public static let failed = "That didn’t work. Try again."
    public static let notStopped = "The old link couldn’t be stopped. Try again."

    // Karty pytania aplikacji dla polecenia `modularos do multiplayer.join` (po kliknięciu „Paste link”).
    public static let terminalPaste = "Paste link"
    public static let terminalRetryHead = "Paste the invite link again?"
    public static let terminalNoLink = "There’s no invite link on the clipboard. Copy the whole link, then click Paste link."
    public static func terminalConnectHead(_ name: String) -> String { "Connect with \(name)?" }
    public static func terminalConnectCard(host: String, turnsOn: Bool) -> String {
      turnsOn ? "\(host) · from the link you pasted. Connect also turns on Multiplayer and lets them reach this Mac."
              : "\(host) · from the link you pasted."
    }
    /// Jedyne zdania karty po „Paste link” bez linku do użycia.
    public static let terminalRetryReasons: Set<String> = [terminalNoLink, newer, update, expired, invalid]
  }

  /// Wynik ostatniego dołączenia z karty (`connect`): dla polecenia `modularos` wyłącznie klasa, bez nazwy i linku.
  public enum JoinOutcome: Equatable, Sendable {
    /// Prośba poszła (albo czeka na drugi Mac poza zasięgiem): czeka na „Connect” po tamtej stronie.
    case sent
    /// Ten Mac jest już na liście.
    case listed
    /// Link nie do użycia (zużyty, wygasły, zły, własny, inna wersja, tamten nie przyjmuje zaproszeń).
    case badLink
    /// Ten Mac nie jest gotowy (Tailscale, zegar, Multiplayer się nie włączył, własna usługa milczy).
    case notReady
  }

  public private(set) var stage: MPInviteStage = .none
  public private(set) var copied = false
  /// Pole „Have a link? Paste it here”.
  public private(set) var field = ""
  /// Karta „Connect with …” dla odczytanego linku.
  public private(set) var card: MultiplayerInviteLink?
  /// Zdanie pod polem (odmowa albo wynik dołączenia).
  public private(set) var sentence: MPSide?
  public private(set) var joining = false
  /// „Pair with a code instead” rozwinięte.
  public var codeOpen = false { didSet { if codeOpen != oldValue { onChange?() } } }
  /// Etap 5: link robiony dla jednego konta Tailscale (z listy Maców tej sieci); nil = link dla kogokolwiek. Jego prośba
  /// o parę wchodzi tu bez drugiego kliknięcia. Ustawiany tuż przed `create`, kasowany przy `forget`.
  public var forLogin: String?
  /// Link poproszony przy wyłączonym albo jeszcze niesłuchającym Multiplayerze.
  public private(set) var waitingForOn = false
  /// „Connect” kliknięte przy wyłączonym albo jeszcze niesłuchającym Multiplayerze: dołączenie czeka na nasłuch.
  public private(set) var waitingToJoin = false
  /// Link karty, na której kliknięto „Connect” w czasie czekania: przy nasłuchu dołącza tylko on.
  private var pendingJoin: MultiplayerInviteLink?
  /// Nazwa osoby, do której poszła prośba z linku (po „Connect”).
  public private(set) var asked: String?
  /// Wynik ostatniego „Connect” (nil = jeszcze nie ma albo pole zmieniono od tego czasu).
  public private(set) var joinOutcome: JoinOutcome?
  /// Link do skopiowania, gdy powstanie: „Allow” na karcie `do multiplayer.invite` (gest człowieka) prosi o link
  /// i o schowek naraz.
  public private(set) var copyWhenMade = false
  public var onChange: (() -> Void)?
  /// Po wysłaniu dołączenia (odświeżenie listy osób).
  public var onJoined: (() -> Void)?

  private let client: MultiplayerClient
  private let copy: (String) -> Void
  private let now: () -> Date
  private let log: (String) -> Void
  /// Numer bieżącej strony: odpowiedź, która przyszła po `forget()`, nie wraca na ekran.
  private var epoch = 0

  public init(client: MultiplayerClient, copy: @escaping (String) -> Void, now: @escaping () -> Date = Date.init,
              log: @escaping (String) -> Void = { _ in }) {
    self.client = client
    self.copy = copy
    self.now = now
    self.log = log
  }

  /// Nazwa z linku i Mac (host) do dwóch osobnych wierszy karty: nazwa nie może udawać hosta.
  public var cardName: String? { card.map { MultiplayerPane.clean($0.displayName) } }
  public var cardHost: String? { card.map { MultiplayerPane.clean($0.host) } }

  /// Coś z linku czeka na ekranie (link, karta, zdanie albo prośba w drodze): strona pokazuje część linku także w stanie,
  /// w którym sama by jej nie proponowała.
  public var pending: Bool { stage != .none || card != nil || sentence != nil || waitingToJoin || asked != nil }

  // MARK: zapraszający

  /// Klik „Create invite link”. `on` = przełącznik zapisany; `listening` = usługa słucha. Przy wyłączonym Multiplayerze
  /// ten klik jest gestem włączenia (`turnOn`, zapis `switch-v1`), a link powstaje po `listening(true)`.
  public func create(on: Bool, listening: Bool, turnOn: () -> Void) {
    guard stage != .making else { return }
    copied = false
    if !on { turnOn() }
    guard on, listening else {
      waitingForOn = true
      set(.making)
      return
    }
    make()
  }

  /// Kliknięcie „Allow” na karcie `do multiplayer.invite`: ten sam gest co „Create invite link”, a gotowy link od razu
  /// trafia do schowka (jak „Copy link”). Link istniejący już na stronie idzie do schowka bez nowego.
  public func createAndCopy(on: Bool, listening: Bool, turnOn: () -> Void) {
    if case .made = stage { copyLink(); return }
    copyWhenMade = true
    create(on: on, listening: listening, turnOn: turnOn)
  }

  /// Odczyt strony: usługa słucha (`yes`) albo włączenie utknęło (`stuck`: zdanie dla stanu, w którym usługa sama nie
  /// zacznie słuchać). Link i dołączenie poproszone wcześniej ruszają przy nasłuchu; przy utknięciu kończą się tym
  /// jednym zdaniem i nic nie wychodzi.
  public func listening(_ yes: Bool, stuck: String? = nil) {
    if yes {
      if waitingForOn { waitingForOn = false; make() }
      if waitingToJoin {
        let clicked = pendingJoin
        stopWaiting()
        if let clicked, currentCard() == clicked { join() }
      }
      return
    }
    guard let why = stuck else { return }
    if waitingForOn { waitingForOn = false; copyWhenMade = false; set(.failed(why)) }
    if waitingToJoin {
      stopWaiting()
      joinOutcome = .notReady
      sentence = MPSide(text: why, tone: .amber)
      onChange?()
    }
  }

  /// Klik „New link”: najpierw wszystkie otwarte linki przestają działać, dopiero potem powstaje nowy.
  public func newLink() {
    guard case .made = stage else { return }
    copied = false
    set(.making)
    let e = epoch
    client.revokeLinks { [weak self] r in
      guard let self, self.epoch == e else { return }
      if case .ok = r { self.make() } else {
        self.log("mp.link.revoke failed")
        self.copyWhenMade = false
        self.set(.failed(Copy.notStopped))
      }
    }
  }

  /// Klik „New link” na stronie, gdzie linku nie widać: stare linki przestają działać, a nowy od razu idzie do schowka
  /// (ten sam gest człowieka co „Copy invite link”).
  public func newLinkAndCopy() {
    guard case .made = stage else { return }
    copyWhenMade = true
    newLink()
  }

  /// Klik „Copy link”.
  public func copyLink() {
    guard case let .made(l) = stage else { return }
    copy(l.text)
    copied = true
    onChange?()
  }

  private func make() {
    set(.making)
    let e = epoch
    client.link(forLogin: forLogin) { [weak self] r in
      guard let self, self.epoch == e else { return }
      switch r {
      case let .success(v):
        self.log("mp.link.made")
        let copyNow = self.copyWhenMade
        self.copyWhenMade = false
        self.set(.made(MPMadeLink(text: v.link, expiresAtMs: v.expiresAt)))
        if copyNow { self.copyLink() }
      case let .failure(err):
        self.log("mp.link.failed \(Self.logCode(err))")
        self.copyWhenMade = false
        self.set(.failed(Self.makeRefusal(err)))
      }
    }
  }

  static func makeRefusal(_ e: MultiplayerCallError) -> String {
    switch e {
    case .unreachable: return Copy.noService
    case let .refused(_, code) where code == "no-address": return Copy.noTailscale
    default: return Copy.failed
    }
  }

  static func logCode(_ e: MultiplayerCallError) -> String {
    switch e {
    case .unreachable: return "unreachable"
    case .badShape: return "bad-shape"
    case let .refused(s, c): return "\(s) \(c ?? "-")"
    }
  }

  // MARK: zaproszony

  /// Tekst w polu (pisanie albo wklejenie z klawiatury): karta, gdy to poprawny link; nic nie idzie do usługi.
  public func setField(_ text: String) {
    // Inny tekst w polu to inna karta: czekające „Connect” nie przechodzi na nią.
    stopWaiting()
    field = text
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    sentence = nil
    asked = nil
    joinOutcome = nil
    if t.isEmpty { card = nil; onChange?(); return }
    let ms = Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
    if let l = MultiplayerInviteLink.decode(t, nowMs: ms) {
      card = l
    } else {
      card = nil
      sentence = MPSide(text: Self.unreadable(t, nowMs: ms), tone: .amber)
    }
    onChange?()
  }

  /// Klik „Paste”: schowek czytany dopiero teraz.
  public func paste(_ read: () -> String?) {
    setField(read() ?? "")
  }

  /// Schowek przeczytany po kliknięciu „Paste link” na karcie `do multiplayer.join`.
  public enum Pasted: Equatable, Sendable {
    /// Link do karty „Connect with” (tekst idzie potem do pola i do `peers/join`, nigdy do polecenia).
    case link(MultiplayerInviteLink, text: String)
    /// Bez linku do użycia: jedno zdanie z `Copy.terminalRetryReasons`.
    case noLink(String)
  }

  /// Odczyt schowka z karty polecenia: pusty schowek albo inny tekst = `terminalNoLink`; link, którego nie da się użyć,
  /// ma swoje zdanie (inna wersja, wygasły, zły).
  public static func pasted(_ raw: String?, now: Date = Date()) -> Pasted {
    let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let ms = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
    if let l = MultiplayerInviteLink.decode(t, nowMs: ms) { return .link(l, text: t) }
    guard t.hasPrefix("modularos://join#") else { return .noLink(Copy.terminalNoLink) }
    return .noLink(unreadable(t, nowMs: ms))
  }

  /// Zdanie dla linku, którego nie da się użyć: inna wersja (aktualizacja tego Maca albo tamtego), wygasły, zły.
  static func unreadable(_ t: String, nowMs: Int64) -> String {
    if let v = MultiplayerInviteLink.version(t), v != 1 { return v > 1 ? Copy.newer : Copy.update }
    return MultiplayerInviteLink.isExpired(t, nowMs: nowMs) ? Copy.expired : Copy.invalid
  }

  /// Link z adresu `modularos://`: tylko karta, nigdy dołączenie. Dziś nikt tego nie woła (schemat nie jest
  /// zarejestrowany); zostaje jako jedyne wejście, którym taki adres miałby trafić na kartę.
  public func open(_ text: String) {
    guard !joining else { return }
    setField(text)
  }

  /// Klik „Cancel” na karcie (także gdy „Connect” czeka na nasłuch: wtedy nic nie wyjdzie).
  public func cancelCard() {
    field = ""
    card = nil
    sentence = nil
    asked = nil
    stopWaiting()
    onChange?()
  }

  /// Zdejmuje czekające dołączenie (nic nie wyjdzie przy nasłuchu). Dołączenia już w drodze nie dotyka.
  private func stopWaiting() {
    guard waitingToJoin else { return }
    waitingToJoin = false
    joining = false
    pendingJoin = nil
  }

  /// Klik „Connect” przy znanym stanie strony. `on` = przełącznik zapisany; `listening` = usługa słucha. Przy
  /// wyłączonym Multiplayerze ten klik jest gestem włączenia (`turnOn`, zapis `switch-v1`), a `peers/join` idzie
  /// dopiero po `listening(true)`.
  public func connect(on: Bool, listening: Bool, turnOn: () -> Void) {
    guard card != nil, !joining else { return }
    if on && listening { connect(); return }
    guard let clicked = currentCard() else { setField(field); return }
    if !on { turnOn() }
    pendingJoin = clicked
    waitingToJoin = true
    joining = true
    sentence = nil
    onChange?()
  }

  /// Klik „Connect” przy słuchającej usłudze: jedyna droga do `peers/join`, i tylko z linkiem karty, którą widać.
  public func connect() {
    guard card != nil, !joining else { return }
    join()
  }

  /// Karta, którą widać, jeśli tekst pola nadal daje ten sam link (np. nie wygasł w międzyczasie).
  private func currentCard() -> MultiplayerInviteLink? {
    guard let l = card, MultiplayerInviteLink.decode(field.trimmingCharacters(in: .whitespacesAndNewlines), now: now()) == l
    else { return nil }
    return l
  }

  private func join() {
    guard let l = currentCard() else { setField(field); return }
    let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
    joining = true
    sentence = nil
    onChange?()
    let e = epoch
    client.join(link: text) { [weak self] r in
      guard let self, self.epoch == e else { return }
      self.joining = false
      switch r {
      case let .ok(d):
        let o = MultiplayerPairOutcome.decode(d)
        let again = (try? JSONDecoder().decode(JoinAgain.self, from: d))?.already == true
        self.log("mp.join ok hint=\(o?.hint ?? "-")\(again ? " already" : "")")
        self.field = ""
        self.card = nil
        self.joinOutcome = .sent
        self.asked = MultiplayerPane.clean(l.displayName)
        self.sentence = Self.joined(hint: o?.hint, delivered: o?.delivered ?? true, already: again)
        self.onChange?()
        self.onJoined?()
      case let .refused(s, code):
        self.log("mp.join refused \(s) \(code ?? "-")")
        self.joinOutcome = Self.joinOutcome(code: code)
        self.refuse(Self.joinRefusal(status: s, code: code))
      case .failed:
        self.log("mp.join unreachable")
        self.joinOutcome = .notReady
        self.refuse(Copy.noService)
      }
    }
  }

  /// `already` z `peers/join`: link Maca, do którego zaproszenie już czeka (ta sama para, bez drugiej).
  private struct JoinAgain: Decodable { var already: Bool? }

  /// Zdanie po dołączeniu: doręczone, czeka z powodem (drugi Mac poza zasięgiem, zegary) albo „już poproszone”.
  static func joined(hint: String?, delivered: Bool, already: Bool) -> MPSide {
    if hint == "clock-skew" { return MPSide(text: Copy.clocks, tone: .amber) }
    if already { return delivered ? MPSide(text: Copy.alreadySent, tone: .tx2) : MPSide(text: Copy.alreadyTrying, tone: .amber) }
    if hint == "unreachable" { return MPSide(text: Copy.unreachable, tone: .amber) }
    return MPSide(text: Copy.sent, tone: .tx2)
  }

  private func refuse(_ text: String) {
    card = nil
    sentence = MPSide(text: text, tone: .amber)
    onChange?()
  }

  /// Odmowa `peers/join` → klasa wyniku dla polecenia (zdanie dla człowieka daje `joinRefusal`).
  public static func joinOutcome(code: String?) -> JoinOutcome {
    switch code {
    case "duplicate": return .listed
    case "no-address", "clock-skew", "unreachable": return .notReady
    default: return .badLink
    }
  }

  /// Odmowa `peers/join` → jedno zdanie.
  public static func joinRefusal(status: Int, code: String?) -> String {
    switch code {
    case "link-used": return Copy.used
    case "link-expired": return Copy.expired
    case "link-invalid", "bad-link", "bad-request": return Copy.invalid
    case "update-needed": return Copy.update
    case "own-link": return Copy.own
    case "no-address": return Copy.noTailscale
    case "not-accepting": return Copy.notAccepting
    case "clock-skew": return Copy.clocks
    case "unreachable": return Copy.unreachable
    case "duplicate": return Copy.listed
    default: return Copy.failed
    }
  }

  // MARK: zamknięcie strony

  /// Strona zniknęła (okno zamknięte albo inna sekcja): link, pole i karta znikają z pamięci; spóźniona odpowiedź
  /// usługi nie wraca na ekran.
  public func forget() {
    epoch += 1
    forLogin = nil
    stage = .none
    copied = false
    field = ""
    card = nil
    sentence = nil
    joining = false
    waitingForOn = false
    waitingToJoin = false
    pendingJoin = nil
    asked = nil
    joinOutcome = nil
    copyWhenMade = false
    codeOpen = false
    onChange?()
  }

  private func set(_ s: MPInviteStage) {
    stage = s
    onChange?()
  }
}
