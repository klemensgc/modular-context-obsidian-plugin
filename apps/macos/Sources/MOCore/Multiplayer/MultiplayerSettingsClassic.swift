// Settings › Plugins › Multiplayer w oknie klasycznym jako dane: ten sam `MultiplayerPaneModel` co kolumna
// (`MultiplayerPane`, `MultiplayerPeople`, ekrany pytania, osoby i prośby do agenta), ułożony w części strony
// w porządku dla człowieka:
//   Status (czy Multiplayer działa: jedno zdanie i przełącznik) → Waiting for you (prośby o sparowanie, porównanie
//   kodu, nowy klucz, pytania od osób: zawsze rozwinięte, z kodem i przyciskami, bez fokusu) → Connected (My Macs,
//   People; para z linku, która czeka na drugą stronę, stoi tam neutralnie) → Invite (link, Mac po adresie, „Pair
//   with a code instead”, „Let people reach this Mac”) → This week → Connection details (zwinięte).
// W innych stanach (wyłączony, klucz, Tailscale, port) strona ma część Status, a przy wyłączonym albo startującym
// Multiplayerze także zaproszenie linkiem. Ekrany pytania, osoby i prośby do agenta są jedną częścią z powrotem.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerSettingsClassicTests`):
//   · akcje pochodzą wyłącznie z modelu panelu (te same `MPAction` co wiersze kolumny: `macRow`, `personRow`), więc
//     te same gesty, te same uzbrojenia i te same potwierdzenia co w kolumnie (`MultiplayerPanel.perform`);
//   · każda para stoi dokładnie w jednej części; wycofania (`decline`, `remove`, `cancel invite`) stoją zawsze przy
//     karcie albo w rozwinięciu wiersza, a `retry` przy zdaniu stanu tego wiersza;
//   · zdania okna są pełne (bez łamania na szerokość kolumny i bez słów o klawiszach); kod porównawczy to pole `words`
//     usługi bez przekształceń;
//   · przycisk zgody albo podniesienia zaufania nie bierze fokusu klawiatury (`takesKeyboardFocus`), więc ani Enter,
//     ani spacja go nie uruchomią;
//   · ekran pod stroną (osoba, pytanie od osoby, prośba do agenta) ma te same wiersze, pozycje i bramki co model
//     ekranu; okno zmienia tylko słowa (`screenItems`): pełne zdania bez łamania na szerokość kolumny, stan słowami,
//     bez słów o klawiszach, przy ukrytych wierszach przycisk „Show”. Tekstu od osoby nie zmienia.
import Foundation

/// Część strony Multiplayera w oknie klasycznym.
public enum MPClassicPart: String, Equatable, Sendable, CaseIterable {
  /// Czy Multiplayer działa: zdanie stanu, przełącznik i naprawa.
  case status
  /// Rzeczy czekające na decyzję człowieka (tylko gdy coś czeka).
  case waiting
  /// My Macs i People.
  case connected
  case invite, week, connection
  /// Ekran pytania od osoby, ekran osoby albo prośba do agenta.
  case screen
}

/// Kontrolka strony Multiplayera w oknie klasycznym, nazwana po tym, co robi. Fokus klawiatury rozstrzyga wyłącznie
/// `MultiplayerSettingsClassic.takesKeyboardFocus(_: MPControl)`.
public enum MPControl: Equatable, Sendable {
  /// Przycisk pozycji modelu panelu (karta w Waiting for you, rozwinięcie wiersza, ekran, „Stop”): decyzja po akcji.
  case key(MPAction)
  /// Przełączniki: Multiplayer, Let people reach this Mac, Prompts from your Macs, Questions from people.
  case multiplayerSwitch, reachSwitch, ownPromptsSwitch, questionsSwitch
  /// Link z zaproszeniem: „Create invite link”, „New link”, „Connect” na karcie wklejonego linku; odnośnik
  /// do udostępniania Maca w Tailscale.
  case createLink, newLink, connectLink, tailscaleSharing
  /// Niczego nie zmieniają: kopiowanie, wklejenie do pola, „Cancel” karty linku, rozwinięcie części, powrót z ekranu,
  /// przewinięcie do wiersza „Let people reach this Mac”.
  case copy, paste, cancel, disclosure, back, jump
  /// Ekran pod stroną: „Show” przy ukrytych wierszach (wcześniejsze pytania, kolejne sesje) stawia na nich fokus.
  case reveal
}

/// Pozycja ekranu pod stroną (osoba, pytanie od osoby, prośba do agenta) w oknie klasycznym.
public enum MPScreenItem: Equatable, Sendable {
  /// Wiersz modelu ekranu (pole, cytat, wiersz pytania, lista „Who answers”, kod) ze słowami okna.
  case line(MPLine)
  /// Pełne zdanie: zawija je układ okna, bez łamania na szerokość kolumny i bez słów o klawiszach.
  case sentence(String, MPTone)
  /// Zdanie o ukrytych wierszach i przycisk, który stawia fokus na pierwszym z nich.
  case reveal(String, button: String, focus: MPFocus)
}

/// Jedna część strony: tytuł, wstęp, wiersze modelu panelu (stan, pola, ekran), zdanie stanu i przyciski elementu
/// z fokusem w tej części.
public struct MPClassicGroup: Equatable, Sendable {
  public var part: MPClassicPart
  public var title: String
  public var intro: [String]
  public var lines: [MPLine]
  public var sentence: MPSide?
  public var keys: [MPKey]
  /// Ekran pod stroną: wiersze w słowach okna (`screenItems`) i czas do wygaśnięcia (`Expires in 8:42`).
  public var items: [MPScreenItem] = []
  public var side: MPSide?

  public init(part: MPClassicPart, title: String, intro: [String] = [], lines: [MPLine] = [], sentence: MPSide? = nil,
              keys: [MPKey] = []) {
    self.part = part; self.title = title; self.intro = intro; self.lines = lines; self.sentence = sentence; self.keys = keys
  }
}

/// Zdanie albo wiersz z wartością pod kartą lub w rozwinięciu wiersza pary.
public struct MPClassicNote: Equatable, Sendable {
  public enum Style: String, Equatable, Sendable {
    /// Zwykłe zdanie.
    case text
    /// Ostrzeżenie (bursztyn).
    case warning
    /// Kod do porównania (krój maszynowy, wyraźnie).
    case code
    /// Kod, którego już się nie porównuje (przekreślony).
    case oldCode
    /// Etykieta i wartość (Mac, Version, Address).
    case value
  }

  public var style: Style
  public var label: String?
  public var text: String
  public var tone: MPTone
  /// Dopisek po prawej („compare this”).
  public var right: String?

  public init(_ style: Style, _ text: String, label: String? = nil, tone: MPTone = .tx2, right: String? = nil) {
    self.style = style; self.text = text; self.label = label; self.tone = tone; self.right = right
  }
}

/// Para na stronie: karta decyzji (Waiting for you), wiersz Maca albo osoby (Connected) albo para z linku, która
/// czeka na drugą stronę (neutralnie, bez głowy osoby).
public struct MPClassicEntry: Equatable, Sendable {
  public enum Kind: String, Equatable, Sendable { case mac, person, pending }

  public var peerId: String
  public var kind: Kind
  /// Fokus wiersza w panelu (klik stawia go jak dotąd).
  public var focus: MPFocus
  public var name: String
  /// Adres bez portu albo login.
  public var detail: String
  public var state: String
  public var tone: MPTone
  public var dimmed: Bool
  public var head: MPHead?
  public var dot: Bool
  /// Pierwsze zdanie karty (pełne).
  public var title: String
  /// Zdania i kody: na karcie zawsze, przy wierszu tylko w rozwinięciu.
  public var notes: [MPClassicNote]
  /// Przyciski karty (zawsze) albo rozwinięcia wiersza; te same pozycje co linia klawiszy wiersza w kolumnie.
  public var keys: [MPKey]
  public var focused: Bool

  public init(peerId: String, kind: Kind, focus: MPFocus, name: String, detail: String, state: String, tone: MPTone,
              dimmed: Bool = false, head: MPHead? = nil, dot: Bool = false, title: String = "", notes: [MPClassicNote] = [],
              keys: [MPKey] = [], focused: Bool = false) {
    self.peerId = peerId; self.kind = kind; self.focus = focus; self.name = name; self.detail = detail; self.state = state
    self.tone = tone; self.dimmed = dimmed; self.head = head; self.dot = dot; self.title = title; self.notes = notes
    self.keys = keys; self.focused = focused
  }
}

/// Pary i przełączniki strony przy nasłuchującym Multiplayerze (liczone z wejścia panelu w `MultiplayerPane.make`).
public struct MPClassicLists: Equatable, Sendable {
  public var waiting: [MPClassicEntry] = []
  public var pending: [MPClassicEntry] = []
  public var macs: [MPClassicEntry] = []
  public var people: [MPClassicEntry] = []
  public var ownControl = false
  /// Włączenie promptów z własnych Maków uzbrojone: skutek i przycisk zatwierdzenia pod przełącznikiem.
  public var ownArmed = false
  public var macsNotes: [MPClassicNote] = []
  public var acceptRequests = true
  public var peopleNotes: [MPClassicNote] = []
  /// Wiersz zdania „This Mac has a new key” (szczegóły połączenia).
  public var newKey = false

  public init() {}

  public var all: [MPClassicEntry] { waiting + pending + macs + people }
}

public struct MPClassicPage: Equatable, Sendable {
  /// Ekran pod stroną (pytanie, osoba, prośba do agenta): powrót przyciskiem do strony.
  public var screen: Bool
  /// Stan po prawej (ekran) i hamulec pracy agenta.
  public var state: String
  public var stateTone: MPTone
  public var brake: MPBrake?
  public var groups: [MPClassicGroup]
  /// Przełącznik Multiplayera w części Status: nil = bez przełącznika (stan naprawy), inaczej czy włączony.
  public var switchOn: Bool?
  /// Pary i przełączniki strony przy nasłuchu (nil w innych stanach).
  public var lists: MPClassicLists?
  /// Wiersz z fokusem (zdanie stanu i przyciski `group.keys` stoją przy nim).
  public var focus: MPFocus = .title

  public func group(_ p: MPClassicPart) -> MPClassicGroup? { groups.first { $0.part == p } }
}

public enum MultiplayerSettingsClassic {
  public static let backWord = "‹ Multiplayer"

  public enum Copy {
    public static let status = "Multiplayer"
    public static let waiting = "Waiting for you"
    public static let connected = "Connected"
    public static let myMacs = "My Macs"
    public static let people = "People"
    public static let invite = "Invite"
    public static let week = "This week"
    public static let connection = "Connection details"
    public static let questions = "Questions from people"
    public static let ownPrompts = "Prompts from your Macs"
    public static let noOne = "No one yet. Invite someone below."
    public static let macsHere = "Paired Macs also show next to the dots at the notch while Other Macs is on. Click one to see its agents."
    public static let addMac = "Add one of your Macs"
    public static let addMacHelp = "Turn on Multiplayer on your other Mac, signed in to the same Tailscale account. Type its address here and click Invite, then check that both Macs show the same code."
    public static let codeIntro = [
      "Pair with one person you trust without a link.",
      "Both Macs need Tailscale and must be shared with each other there. Type their Mac’s address below and click Invite.",
      "Then call them and read your codes to each other: the words and the digits must match.",
    ]
    public static let ownArmed = "Prompts from your Macs that have a role are typed straight into your agents’ terminals here. No one is asked."
  }

  /// Zdanie stanu części Status (pełne, bez łamania na szerokość kolumny).
  public static func statusSentence(_ state: String, lines: [MPLine] = []) -> String {
    switch state {
    case "on · listening": return "On. Macs and people you pair with reach this Mac over Tailscale."
    case "experimental · off":
      return "Off. Nothing listens and nothing is sent until you turn it on. It works over Tailscale."
    case "on · starting": return "On and starting. The service takes this Mac’s key when it starts."
    case "on · no address": return "Tailscale is off or signed out on this Mac. modularOS only reads its status."
    case "off · service too old": return "Update modularOS on this Mac first."
    case "reset key?":
      return "This Mac gets a new key and a new code. Every paired Mac asks to compare the whole code again, and every role that takes prompts is off until then."
    case "off · key unreadable": return "This Mac’s key can’t be read from Keychain. Nothing is sent or taken until it can."
    case "off · key missing":
      return "This Mac’s key is missing from Keychain. Nothing is sent or taken until you reset it; paired Macs then compare the code again."
    case "off · key not saved": return "The key couldn’t be saved to the Keychain. Nothing is sent or taken until it is."
    case "off · not saved":
      return "Off now: nothing is sent or taken. The Keychain hasn’t saved it yet, so after a restart it stays off until it does."
    case "off · copy not verified": return "This copy of modularOS can’t be verified. Install it again; nothing is sent."
    case "off · service still on": return "Turned off here. Waiting for the service to report that it stopped listening."
    default:
      if state.hasPrefix("on · port ") {
        return "Another program holds the port this Mac listens on. Quit it, then check again."
      }
      // Zdania pisane już w całości (odczyt pęku kluczy) albo stan, którego tabela nie zna.
      let texts = lines.compactMap { if case let .text(t, _) = $0 { return t } else { return nil } }
      return texts.isEmpty ? stateWord(state) : texts.joined(separator: " ")
    }
  }

  /// Przełącznik Multiplayera w stanie strony: nil, gdy stan ma tylko naprawę (klucz, pęk, usługa).
  static func switchState(_ m: MultiplayerPaneModel, listening: Bool) -> Bool? {
    if listening { return true }
    if m.keys.contains(where: { $0.action == .turnOn }) { return false }
    if m.keys.contains(where: { $0.action == .turnOff }) { return true }
    return nil
  }

  /// Część, do której należy wiersz z fokusem (tam stoją jego przyciski i zdanie stanu).
  public static func part(of f: MPFocus, lists: MPClassicLists? = nil) -> MPClassicPart {
    switch f {
    case .title: return .status
    case .field, .personField, .personName: return .invite
    case .ownControl, .peopleSwitch: return .connected
    case let .mac(id), let .person(id):
      return lists?.waiting.contains { $0.peerId == id } == true ? .waiting : .connected
    case .question, .askField, .asked, .answerer, .codexProject, .codexAccess, .choice: return .screen
    }
  }

  /// Przyciski z linii klawiszy: bez samego ruchu fokusu (mysz klika wiersz) i bez kopiowania polecenia Tailscale
  /// (zastępuje je wiersz „Let people reach this Mac”; polecenie wraca przy błędzie, z własnym „Copy”).
  public static func buttons(_ keys: [MPKey]) -> [MPKey] {
    keys.filter {
      switch $0.action {
      case .move, .copyCommand: return false
      default: return true
      }
    }
  }

  /// Czy przycisk strony może dostać fokus klawiatury (Tab, potem spacja albo Enter). Zgoda, podniesienie zaufania,
  /// włączenie i każda zmiana pary nigdy: wyłącznie kliknięcie. W razie wątpliwości: nie.
  public static func takesKeyboardFocus(_ a: MPAction) -> Bool {
    switch a {
    case .copyCommand, .copyAddress, .copyAnswer, .copyText, .checkAgain, .cancel, .back, .later, .leavePerson, .move:
      return true
    default:
      return false
    }
  }

  /// Fokus klawiatury każdej kontrolki strony: jedyne miejsce decyzji (widok stawia `.mpControl(_:)` i nic więcej).
  /// Przełączniki, link z zaproszeniem, „Connect” i każda pozycja zgody z modelu panelu nigdy; zwykły fokus mają
  /// wyłącznie kontrolki, które niczego nie zmieniają. Bez gałęzi domyślnej: nowa kontrolka wymaga decyzji tutaj.
  public static func takesKeyboardFocus(_ c: MPControl) -> Bool {
    switch c {
    case let .key(a): return takesKeyboardFocus(a)
    case .copy, .paste, .cancel, .disclosure, .back, .jump, .reveal: return true
    case .multiplayerSwitch, .reachSwitch, .ownPromptsSwitch, .questionsSwitch, .createLink, .newLink, .connectLink,
         .tailscaleSharing:
      return false
    }
  }

  /// Zdanie pod poleceniem w kolumnie („w Terminalu”): w oknie klasycznym polecenie zastępuje wiersz Tailscale.
  public static let terminalHint = "you run this once in Terminal, on each Mac"

  /// Słowo na przycisku: słowo pozycji z wielką literą; samo `esc` to „Back”.
  public static func word(_ k: MPKey) -> String {
    if k.action == .turnOn { return "Turn on Multiplayer" }
    if k.action == .turnOff { return "Turn off Multiplayer" }
    if case .ownControl(true) = k.action { return "Turn on prompts from your Macs" }
    if let w = screenWord(k) { return w }
    let w = k.word.isEmpty ? (k.stroke == .esc ? "back" : k.label) : k.word
    return w.prefix(1).uppercased() + w.dropFirst()
  }

  /// Stan z wielką literą (`on · listening` → `On · listening`).
  public static func stateWord(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

  /// Napis kolumny (`from an older version · compare again`) jako zdania okna.
  public static func sentence(_ s: String) -> String {
    let parts = s.components(separatedBy: " · ").map { $0.prefix(1).uppercased() + $0.dropFirst() }
    var out = parts.joined(separator: ". ")
    if let last = out.last, !".!?:…".contains(last) { out += "." }
    return out
  }

  /// Przyciski i zdanie wiersza z fokusem. Przy zdaniu stoją wszystkie pozycje (także `retry` i wycofania).
  static func focusKeys(_ m: MultiplayerPaneModel) -> (MPSide?, [MPKey]) {
    let s = m.sentence.map { MPSide(text: $0.text, tone: $0.tone) }
    var keys = m.keys
    if m.sentence != nil, let extra = m.sentenceKeys {
      for k in extra where !keys.contains(k) { keys.append(k) }
    }
    return (s, buttons(keys))
  }

  public static func page(_ m: MultiplayerPaneModel) -> MPClassicPage {
    let (sentence, keys) = focusKeys(m)
    if m.title.contains(" › ") {
      let crumb = m.title.components(separatedBy: " › ").last ?? m.title
      var g = MPClassicGroup(part: .screen, title: crumb, lines: m.lines,
                             sentence: sentence.map { MPSide(text: screenSentence($0.text), tone: $0.tone) }, keys: keys)
      g.items = screenItems(m)
      g.side = m.side.map { MPSide(text: screenSide($0.text), tone: $0.tone) }
      return MPClassicPage(screen: true, state: m.state, stateTone: m.stateTone, brake: m.brake, groups: [g],
                           switchOn: nil, lists: nil, focus: m.focus)
    }
    guard let lists = m.classic else {
      return MPClassicPage(screen: false, state: m.state, stateTone: m.stateTone, brake: m.brake,
                           groups: [status(m, sentence: sentence, keys: keys)], switchOn: switchState(m, listening: false),
                           lists: nil, focus: m.focus)
    }

    // Status: przełącznik (wyłączenie od razu) i zdanie; `retry` tylko przy zdaniu na tym wierszu.
    var status = MPClassicGroup(part: .status, title: Copy.status, intro: [statusSentence(m.state)],
                                keys: [MPKey(.space, "space", "turn off", .turnOff)])
    var invite = MPClassicGroup(part: .invite, title: Copy.invite, intro: Copy.codeIntro,
                                lines: m.lines.filter(isInviteLine))
    var connected = MPClassicGroup(part: .connected, title: Copy.connected)
    var waiting = MPClassicGroup(part: .waiting, title: Copy.waiting)
    let connection = MPClassicGroup(part: .connection, title: Copy.connection,
                                    lines: m.lines.filter(isConnectionLine),
                                    keys: [MultiplayerPane.resetKey]
                                      + (m.state == "on · listening" ? [] : [MPKey(.cmdR, "⌘R", "check again", .checkAgain)]))
    switch part(of: m.focus, lists: lists) {
    case .status:
      status.sentence = sentence
      status.keys += keys.filter { $0.action == .retry }
    case .invite: invite.sentence = sentence; invite.keys = keys
    case .connected: connected.sentence = sentence; connected.keys = keys
    case .waiting: waiting.sentence = sentence; waiting.keys = keys
    case .week, .connection, .screen: break
    }
    var groups = [status]
    if !lists.waiting.isEmpty { groups.append(waiting) }
    groups += [connected, invite, MPClassicGroup(part: .week, title: Copy.week), connection]
    return MPClassicPage(screen: false, state: m.state, stateTone: m.stateTone, brake: m.brake, groups: groups,
                         switchOn: true, lists: lists, focus: m.focus)
  }

  /// Wiersze kolumny, które strona pokazuje w części Invite: pole Maca po adresie, pole osoby i wiersz nowej osoby.
  static func isInviteLine(_ l: MPLine) -> Bool {
    switch l {
    case .field, .input: return true
    case let .person(r): return r.peerId.isEmpty
    default: return false
    }
  }

  /// Wiersze kolumny dla szczegółów połączenia: ten Mac, adres, login, kod, polecenie Tailscale, zdania o kluczu.
  static func isConnectionLine(_ l: MPLine) -> Bool {
    switch l {
    case .kv, .address, .command: return true
    default: return false
    }
  }

  /// Stan bez nasłuchu: jedno zdanie, przełącznik (gdy stan go ma) i przyciski naprawy. Polecenie Tailscale zostaje
  /// jako wiersz „Let people reach this Mac”.
  static func status(_ m: MultiplayerPaneModel, sentence: MPSide?, keys: [MPKey]) -> MPClassicGroup {
    var g = MPClassicGroup(part: .status, title: Copy.status, sentence: sentence, keys: keys)
    g.intro = [statusSentence(m.state, lines: m.lines)]
    g.lines = m.lines.filter { if case .command = $0 { return true } else { return false } }
    return g
  }

  // MARK: pary strony (z wejścia panelu)

  /// Pary na stronie: karty decyzji, pary z linku czekające na drugą stronę, Maki i osoby. Klawisze z `macRow`
  /// i `personRow` (te same akcje co kolumna), zdania pełne dla okna.
  static func lists(_ i: MultiplayerPaneInput, _ st: MultiplayerStatus, macs: [MultiplayerPeer],
                    people: [MultiplayerPeer]) -> MPClassicLists {
    var l = MPClassicLists()
    l.ownControl = st.ownControl
    l.ownArmed = i.ownControlArmed && !st.ownControl && i.focus == .ownControl
    l.acceptRequests = st.acceptRequests
    l.newKey = i.newKey && !i.peers.isEmpty
    l.macsNotes = [MPClassicNote(.text, Copy.macsHere, tone: .dim)]
    if !st.ownControl, macs.contains(where: { $0.role == "own" }) {
      l.macsNotes.append(MPClassicNote(.text, "Off for every Mac. The roles below are kept.", tone: .dim))
    }
    l.peopleNotes = peopleNotes(i, st, people: people)
    for p in macs {
      let (e, waits) = macEntry(p, i, st)
      if waits { l.waiting.append(e) } else { l.macs.append(e) }
    }
    for p in people {
      let (e, place) = personEntry(p, i, st)
      switch place {
      case .waiting: l.waiting.append(e)
      case .pending: l.pending.append(e)
      default: l.people.append(e)
      }
    }
    return l
  }

  private static func peopleNotes(_ i: MultiplayerPaneInput, _ st: MultiplayerStatus, people: [MultiplayerPeer]) -> [MPClassicNote] {
    var n: [MPClassicNote] = []
    if st.acceptRequests {
      if i.notificationsOff { n.append(MPClassicNote(.text, "Notifications are off, so check here.", tone: .dim)) }
      return n
    }
    n.append(MPClassicNote(.text, "No questions or invites get in. Pairs are kept."))
    // Zaproszenia przyjęte przed wyłączeniem: sama liczba, bez niczego od tamtej osoby.
    let held = i.peers.filter { MultiplayerPane.isHeld($0, i) }.count
    let asks = MultiplayerPane.heldQuestions(i, people: people)
    let reqs = MultiplayerPane.heldQuestions(i, people: people, agent: true)
    for (count, one, many) in [(held, "invite", "invites"), (asks, "question", "questions"), (reqs, "request", "requests")] where count > 0 {
      n.append(MPClassicNote(.text, count == 1 ? "1 \(one) waits. Turn on Questions from people to see it."
                                              : "\(count) \(many) wait. Turn on Questions from people to see them.", tone: .dim))
    }
    return n
  }

  /// Wiersz albo karta własnego Maca; `true` = czeka na decyzję człowieka (Waiting for you).
  static func macEntry(_ p: MultiplayerPeer, _ i: MultiplayerPaneInput, _ st: MultiplayerStatus) -> (MPClassicEntry, Bool) {
    let focus = MPFocus.mac(p.peerId)
    let focused = i.focus == focus
    let armed = i.roleArmed == p.peerId
    let remoteOff = i.remoteOff.contains(p.peerId)
    let (row, _, k) = MultiplayerPane.macRow(p, focused: focused, armed: armed, ownControl: st.ownControl, remoteOff: remoteOff)
    let n = row.name
    let login = MultiplayerPane.clean(p.login ?? "—")
    let words = p.words ?? "—"
    var e = MPClassicEntry(peerId: p.peerId, kind: .mac, focus: focus, name: n, detail: row.host, state: row.state,
                           tone: row.tone, dimmed: row.dimmed, keys: buttons(k), focused: focused)
    switch p.state {
    case "invited-in" where p.viaLink == true:
      // Twój drugi Mac otworzył link z tego Maca: „Connect” jak przy osobie, bez kroku porównania kodu (kod w szczegółach).
      e.tone = .amber
      e.title = "\(n) opened your invite"
      e.notes = [MPClassicNote(.text, "Same Tailscale login · \(login)."),
                 MPClassicNote(.value, words, label: "Its code")]
      return (e, true)
    case "invited-in":
      // Twój drugi Mac prosi po adresie: kod i te same dwa przyciski.
      e.tone = .amber
      e.title = "\(n) asks to pair with this Mac"
      e.notes = [MPClassicNote(.text, "Same Tailscale login · \(login)."),
                 MPClassicNote(.code, words, label: "Code", tone: .tx),
                 MPClassicNote(.text, "Check that \(n) shows this same code, all words and digits. If any part differs, decline.")]
      return (e, true)
    case "unconfirmed":
      e.title = "Compare the code with \(n)"
      var notes: [MPClassicNote] = []
      if let note = p.trustNote {
        notes.append(MPClassicNote(.text, sentence(note), tone: .tx))
        if p.untrustedBy == "update" { notes.append(MPClassicNote(.text, "Then allow its prompts here again.")) }
        notes.append(MPClassicNote(.value, MultiplayerPane.carried(p.address) ?? "—", label: "Address"))
      }
      notes.append(p.sameLogin ? MPClassicNote(.text, "Same Tailscale login · \(login).")
                               : MPClassicNote(.warning, "Another person · \(login)", tone: .amber))
      notes += [MPClassicNote(.code, words, label: "Code", tone: .tx),
                MPClassicNote(.text, "\(n) accepted. Pair only if it shows this same code, all words and digits. If any part differs, remove it.")]
      e.notes = notes
      return (e, true)
    case "key-changed":
      e.title = "\(n) has a new key"
      e.notes = [MPClassicNote(.oldCode, words, label: "Old code", tone: .dim, right: "don’t compare"),
                 MPClassicNote(.code, p.candidateWords ?? "—", label: "New code", tone: .tx, right: "compare this"),
                 MPClassicNote(.text, "Compare the whole new code with the code on \(n). Its role is off until then.")]
      return (e, true)
    case "invited-out":
      e.notes = [MPClassicNote(.text, "Waiting for someone at \(n) to accept."),
                 MPClassicNote(.code, st.words ?? "—", label: "This Mac’s code", tone: .tx),
                 MPClassicNote(.text, "\(n) shows this Mac’s code. All of it, words and digits, must match.")]
    case "paused":
      var notes: [MPClassicNote] = []
      if let note = p.pauseNote { notes.append(MPClassicNote(.text, sentence(note), tone: .tx)) }
      notes.append(MPClassicNote(.value, words, label: "Its code"))
      e.notes = notes
    case _ where !p.sameLogin:
      e.notes = [MPClassicNote(.warning, "Another person · \(login)", tone: .amber), MPClassicNote(.value, words, label: "Its code")]
    default:
      let own = p.role == "own"
      var notes = [MPClassicNote(.value, own ? "on" : "off", label: "Prompts here")]
      if !own && remoteOff && !armed { notes.append(MPClassicNote(.text, "\(n) gave up its role here.", tone: .dim)) }
      notes.append(MPClassicNote(armed ? .code : .value, words, label: "Its code", tone: armed ? .tx : .tx2))
      if armed {
        // Zatwierdzenie stoi pod zdaniami skutku, niżej niż przycisk, który uzbroił: podwójny klik nie nadaje roli.
        notes.append(MPClassicNote(.text, "Check this whole code on \(n) first. Its prompts are typed straight into your agents’ terminals here. No one is asked."))
      }
      // Ukryty przy wcięciu (tylko widok; para i role bez zmian): ciche słowo, przywraca menu ikony modularOS.
      if hiddenInNotch(p.peerId) { notes.append(MPClassicNote(.text, NotchVisibilityCopy.hiddenWord, tone: .dim)) }
      e.notes = notes
    }
    return (e, false)
  }

  /// Mac ukryty przy wcięciu (`NotchVisibility`).
  static func hiddenInNotch(_ peerId: String) -> Bool { NotchVisibilityStore.shared.value.macHidden(peerId) }

  enum Place { case waiting, pending, people }

  /// Wiersz, karta osoby albo para z linku czekająca na drugą stronę.
  static func personEntry(_ p: MultiplayerPeer, _ i: MultiplayerPaneInput, _ st: MultiplayerStatus) -> (MPClassicEntry, Place) {
    let focus = MPFocus.person(p.peerId)
    let focused = i.focus == focus
    let (row, _, k) = MultiplayerPane.personRow(p, focused: focused, input: i, status: st)
    let n = row.name
    let login = MultiplayerPane.clean(p.login ?? "—")
    let words = p.words ?? "—"
    let hint = i.undelivered[p.peerId]
    var e = MPClassicEntry(peerId: p.peerId, kind: .person, focus: focus, name: n, detail: row.detail, state: row.state,
                           tone: row.tone, dimmed: row.dimmed, head: row.head, dot: row.dot, keys: buttons(k), focused: focused)
    var notes: [MPClassicNote] = []
    if MultiplayerPane.misfiled(p, intents: i.intents) {
      notes.append(MPClassicNote(.warning, "Not your Tailscale login, so it is now in People.", tone: .amber))
    }
    switch p.state {
    case "invited-out" where p.viaLink == true && i.intents[p.peerId] == nil:
      // Dołączenie linkiem: do przyjęcia po tamtej stronie nie wiadomo, czy to Twój Mac, czy osoba. Bez głowy osoby.
      e.kind = .pending; e.head = nil
      e.title = "Waiting for \(n) to accept"
      e.state = hint == nil ? "waiting for \(n) to accept" : row.state
      notes.append(MPClassicNote(.text, "You opened \(n)’s invite link. Once \(n) clicks Connect, it shows under My Macs if it is one of your Macs, or under People."))
      notes += hintNotes(hint)
      e.notes = notes
      return (e, .pending)
    case "invited-out":
      if hint != nil {
        notes += hintNotes(hint)
      } else {
        notes += [MPClassicNote(.text, "Waiting for \(n) to accept on their Mac. Call them: they must see this code."),
                  MPClassicNote(.code, st.words ?? "—", label: "Your code", tone: .tx),
                  MPClassicNote(.text, "Then they read their code to you.")]
      }
    case "invited-in" where p.viaLink == true:
      e.title = row.invite?.title ?? "\(n) opened your invite"
      notes.append(MPClassicNote(.text, row.invite?.detail ?? ""))
      e.keys = buttons(row.invite?.keys ?? k)
      e.notes = notes
      return (e, .waiting)
    case "invited-in":
      e.title = "\(n) asks to pair"
      notes += [MPClassicNote(.warning, "Another person · \(login). Not your Tailscale login, not your Mac.", tone: .amber),
                MPClassicNote(.code, words, label: "Their code", tone: .tx),
                MPClassicNote(.code, st.words ?? "—", label: "Your code", tone: .tx),
                MPClassicNote(.text, "Call them: they read you their code and you read them yours, words and digits. If any part differs, decline."),
                MPClassicNote(.text, "Once paired, they can ask you at once. Nothing runs here: you type each answer.", tone: .dim)]
      e.notes = notes
      return (e, .waiting)
    case "unconfirmed":
      e.title = p.linkKeyMismatch == true ? "\(n)’s key doesn’t match the link" : "Compare codes with \(n)"
      if p.linkKeyMismatch == true {
        notes.append(MPClassicNote(.warning, "Their Mac answered with a different key than the one in the link. Call them and compare codes before you pair.", tone: .amber))
      }
      if let note = p.trustNote {
        notes += [MPClassicNote(.text, sentence(note), tone: .tx),
                  MPClassicNote(.value, MultiplayerPane.carried(p.address) ?? "—", label: "Address")]
      }
      notes += [MPClassicNote(.warning, "Another person · \(login)", tone: .amber),
                MPClassicNote(.code, words, label: "Their code", tone: .tx),
                MPClassicNote(.text, "It must match the code \(n) read to you. If any part differs, remove \(n)."),
                MPClassicNote(.text, "Once paired, \(n) can ask you at once.", tone: .dim)]
      e.notes = notes
      return (e, .waiting)
    case "key-changed":
      e.title = "\(n) has a new key"
      notes += [MPClassicNote(.oldCode, words, label: "Old code", tone: .dim, right: "don’t compare"),
                MPClassicNote(.code, p.candidateWords ?? "—", label: "New code", tone: .tx, right: "compare this"),
                MPClassicNote(.text, "Call \(n) and compare the whole new code. Questions both ways wait until then.")]
      e.notes = notes
      return (e, .waiting)
    case "paused":
      if let note = p.pauseNote { notes.append(MPClassicNote(.text, sentence(note), tone: .tx)) }
      notes.append(MPClassicNote(.text, "Questions from \(n) are refused until you resume. The pair is kept, and answers you wait for still come back."))
    default:
      if hint != nil {
        notes.append(MPClassicNote(.text, "Their Mac was not reached. It shows you as invited until it hears from this Mac."))
      } else {
        let host = MultiplayerPane.clean(MultiplayerPane.host(p.address).replacingOccurrences(of: ":\(MultiplayerAddress.servePort)", with: ""))
        let (v, vt) = MultiplayerPane.versionLine(peer: p.version, mine: i.selfVersion)
        notes += [MPClassicNote(.value, host, label: "Mac"), MPClassicNote(.value, words, label: "Code"),
                  MPClassicNote(.value, v, label: "Version", tone: vt)]
        if vt == .amber { notes.append(MPClassicNote(.text, "Ask \(n) to update; things may fail.", tone: .dim)) }
        notes.append(MPClassicNote(.value, st.acceptRequests ? "on" : "off", label: "Questions"))
        if st.acceptRequests, let q = MultiplayerPane.waitingQuestion(p.peerId, i) {
          // Pytanie albo prośba do agenta czeka: karta na górze strony z tymi samymi przyciskami co wiersz.
          e.title = q.agent ? "\(n) asks your agent" : "\(n) asks you a question"
          e.notes = notes
          return (e, .waiting)
        }
      }
    }
    e.notes = notes
    return (e, .people)
  }

  private static func hintNotes(_ hint: String?) -> [MPClassicNote] {
    switch hint {
    case nil: return []
    case "clock-skew"?:
      return [MPClassicNote(.text, "Their clock and this Mac’s are more than 60 seconds apart. Set both Macs to automatic time; nothing gets through until they agree.")]
    default:
      return [MPClassicNote(.text, "They get the invite when their Mac wakes, or the Macs aren’t shared both ways yet.")]
    }
  }

  // MARK: ekran pod stroną (osoba, pytanie od osoby, prośba do agenta) w słowach okna

  /// Słowo przycisku ekranu, gdy słowo pozycji kolumny jest dla okna za krótkie albo niejasne; nil = słowo pozycji.
  static func screenWord(_ k: MPKey) -> String? {
    switch k.action {
    case .sendAnswer: return "Send answer"
    case .sendDecline: return "Decline"
    case .cycleReturn: return "Change where the answer goes"
    case .openProject, .chooseProject: return k.word == "change" ? "Change project" : "Choose project"
    case .openAccess: return "Change access"
    case .leavePerson: return "Back"
    default: return nil
    }
  }

  /// Słowa stanu ekranu, które okno mówi pełniej (`asks you` → `Asks you a question`).
  static let screenStates: [String: String] = [
    "asks you": "Asks you a question", "asks your agent": "Asks your agent", "decline?": "Declining",
    "project?": "Choose a project", "access?": "Choose access", "working": "Agent working",
    "stop not confirmed": "Stop not confirmed", "key changed": "Key changed", "not paired": "Not paired",
  ]

  /// Stan ekranu po prawej od powrotu: słowa zamiast skrótu (`answered · 7:17` → `Answered at 7:17`,
  /// `asks you · 1 of 2` → `Asks you a question (1 of 2)`).
  public static func screenState(_ s: String) -> String {
    let parts = s.components(separatedBy: " · ")
    guard let first = parts.first, !first.isEmpty else { return s }
    var out = screenStates[first] ?? stateWord(first)
    for p in parts.dropFirst() {
      if isClock(p) { out += " at \(p)" } else if p.range(of: #"^\d+ of \d+$"#, options: .regularExpression) != nil {
        out += " (\(p))"
      } else { out += ", \(p)" }
    }
    return out
  }

  /// `expires 8:42` → `Expires in 8:42`.
  public static func screenSide(_ s: String) -> String {
    s.hasPrefix("expires ") ? "Expires in " + s.dropFirst("expires ".count) : sentence(s)
  }

  private static func isClock(_ s: String) -> Bool { s.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil }

  /// Zdania kolumny, które mówiły o klawiszach: w oknie to samo zdanie słowami przycisku.
  static let screenPhrases: [String: String] = [
    "Enter alone won’t send a changed text": "The text changed, so it leaves only when you click Send as shown.",
    MultiplayerPersonPane.cancelHeldLine: "Canceling isn’t saved yet. Click Cancel question to save it.",
    "not sent · it waits there for your ↵": "Not sent. It waits in that session until you send it yourself.",
  ]

  /// Zdanie kolumny jako zdanie okna: najpierw zdania o klawiszach, potem chwile (`asked 7:15 · seen 7:16` →
  /// `Asked at 7:15, seen at 7:16.`), reszta jak `sentence`.
  public static func screenSentence(_ t: String) -> String {
    if let p = screenPhrases[t] { return p }
    let parts = t.components(separatedBy: " · ")
    let times = parts.map { p -> String? in
      let w = p.components(separatedBy: " ")
      guard w.count == 2, isClock(w[1]) else { return nil }
      return "\(w[0]) at \(w[1])"
    }
    if !parts.isEmpty, times.allSatisfy({ $0 != nil }) {
      let s = times.compactMap { $0 }.joined(separator: ", ")
      return s.prefix(1).uppercased() + s.dropFirst() + "."
    }
    return sentence(t)
  }

  /// Słowo wiersza wysłanego pytania z dalszym członem (`answered` + `7:17` → `Answered at 7:17`,
  /// `seen` + `8:02 left` → `Seen, 8:02 left to answer`).
  static func askedWord(_ word: String, _ rest: String?) -> String {
    let w: String
    switch word {
    case "queued": w = "Waiting to be delivered"
    case "delivered": w = "Delivered, not read yet"
    case "seen": w = "Read"
    case "refused": w = "Not delivered"
    case "working": w = "Agent working"
    default: w = stateWord(word)
    }
    guard let rest, !rest.isEmpty else { return w }
    if rest.hasSuffix(" left") { return "\(w), \(rest)" }
    return isClock(rest) ? "\(w) at \(rest)" : "\(w), \(rest)"
  }

  /// Słowa wierszy wyboru i listy „who answers”, które okno pisze wielką literą (nazw sesji i projektów nie zmienia).
  static let screenValues: Set<String> = [
    "idle", "working", "unknown", "done", "read only", "can change files", "not installed", "default", "none yet",
    "no project yet", "new Codex task", "not known", "new Codex task",
  ]

  private static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
  private static func capKnown(_ s: String) -> String { screenValues.contains(s) ? cap(s) : s }

  /// Wiersz modelu ekranu w słowach okna; tekst od osoby (pytanie, odpowiedź, powód, nazwy) zostaje bez zmian.
  static func screenLine(_ l: MPLine) -> MPLine {
    switch l {
    case let .title(t, right, tone, focus): return .title(cap(t), right: right, tone: tone, focus: focus)
    case let .draft(t, placeholder, focused, cursor, marks, markTone):
      return .draft(t, placeholder: cap(placeholder) + "…", focused: focused, cursor: cursor, marks: marks, markTone: markTone)
    case let .answerField(t, placeholder, focused):
      return .answerField(t, placeholder: cap(placeholder.replacingOccurrences(of: " · optional", with: " (optional)")),
                          focused: focused)
    case var .asked(r):
      r.word = askedWord(r.word, r.rest)
      r.rest = nil
      return .asked(r)
    case let .signed(sign, t, signTone, tone) where ["→", "■", "•"].contains(sign):
      // Zdanie przy znaku bez kropki: po masce kończy się wartością `[redacted:…]`, którą kropka by zaciemniła.
      let w = screenSentence(t)
      return .signed(sign, w.hasSuffix(".") && !t.hasSuffix(".") ? String(w.dropLast()) : w, sign: signTone, tone: tone)
    case let .shield(t):
      let p = "verified by Tailscale · "
      return .shield(t.hasPrefix(p) ? "Verified by Tailscale as " + t.dropFirst(p.count) : cap(t))
    case let .valueRow(t, value): return .valueRow(cap(t), value: value)
    case var .choice(r):
      r.label = r.label.map(cap)
      r.name = capKnown(r.name)
      r.value = capKnown(r.value)
      return .choice(r)
    case var .answerer(r):
      r.name = capKnown(r.name)
      r.detail = capKnown(r.detail)
      r.state = capKnown(r.state)
      return .answerer(r)
    case let .kv(key, value, strong): return .kv(key: key, value: capKnown(value), strong: strong)
    default: return l
    }
  }

  /// Wiersze ekranu pod stroną w słowach okna: wiersze łamane na szerokość kolumny sklejone w jedno zdanie (`joins`),
  /// każdy tekst jako pełne zdanie, a zdanie o ukrytych wierszach (`↑ to see it`) z przyciskiem „Show”.
  public static func screenItems(_ m: MultiplayerPaneModel) -> [MPScreenItem] {
    let shown = m.lines.compactMap { l -> MPFocus? in
      switch l {
      case let .asked(r): return .asked(r.id)
      case let .answerer(r): return MultiplayerAgentRequestPane.codexRow == r.id ? nil : .answerer(r.id)
      default: return nil
      }
    }
    let rows = m.focusOrder.filter { f in
      switch f {
      case .asked: return true
      case let .answerer(id): return id != MultiplayerAgentRequestPane.codexRow
      default: return false
      }
    }
    let lastShown = rows.lastIndex { shown.contains($0) } ?? -1
    var out: [MPScreenItem] = []
    var i = 0
    while i < m.lines.count {
      guard case .text(var t, let tone) = m.lines[i] else {
        out.append(.line(screenLine(m.lines[i])))
        i += 1
        continue
      }
      let whole = m.whole[i]
      while i + 1 < m.lines.count, m.joins.contains(i + 1), case let .text(next, _) = m.lines[i + 1] {
        t += " " + next
        i += 1
      }
      if let whole { t = whole }
      i += 1
      if let r = t.range(of: " · ↑ to see") {
        if let f = rows.first(where: { !shown.contains($0) }) {
          out.append(.reveal(sentence(String(t[..<r.lowerBound]) + " above"), button: "Show", focus: f))
        }
        continue
      }
      if let r = t.range(of: " · ↓ to see") {
        if let f = rows.indices.first(where: { $0 > lastShown }).map({ rows[$0] }) {
          out.append(.reveal(sentence(String(t[..<r.lowerBound]) + " below"), button: "Show", focus: f))
        }
        continue
      }
      out.append(.sentence(screenSentence(t), tone))
    }
    return out
  }

  static func isTitle(_ l: MPLine, _ t: String) -> Bool {
    if case let .title(x, _, _, _) = l { return x == t }
    return false
  }
}
