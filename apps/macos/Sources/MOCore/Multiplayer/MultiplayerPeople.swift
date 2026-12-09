// Lista „people” w Settings › Multiplayer jako dane: podział par na „your Macs” i „people”, wiersz osoby z głową,
// wiersze pod nim i linia klawiszy dla każdego stanu pary drugiej osoby. Rysuje `MultiplayerSettingsView`.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerPeopleTests`):
//   · para ze znanym loginem trafia do „your Macs” tylko przy `sameLogin`; bez loginu (zaproszenie wysłane) decyduje
//     zapamiętany zamiar (pole, w które wpisano adres), a bez zapisu para stoi w „people”;
//   · zaproszenie od innej osoby pokazuje oba kody (jej i tego Maca) z etykietami i ostrzeżenie „another person”;
//     parę zawiera tylko `⌘↵` albo klik, nigdy Enter ani spacja; `decline`, `remove`, `cancel invite` są zawsze
//     wypisane i klikalne;
//   · przy wyłączonym przyjmowaniu (`acceptRequests:false`) zaproszenie od innej osoby nie ma wiersza: ani nazwy,
//     adresu, loginu i kodów od tamtego Maca, ani przyjęcia; pytanie od osoby nie daje `asks you` ani `↵ answer`;
//     pod tytułem stoi sama liczba czekających zaproszeń i pytań, bez niczego od tamtej osoby;
//   · pauza i wyłączenie przyjmowania działają od razu spacją (obniżenie zaufania); wznowienie i włączenie
//     przyjmowania tak jak przyjęcie pary i potwierdzenie klucza: tylko `⌘↵` albo klik, nigdy Enter ani spacja,
//     i wyłącznie z procesu aplikacji (usługa odmawia innym `app-only`);
//   · tekst od drugiej osoby (nazwa, login, adres) jest danymi: bez znaków sterujących i znaków zmiany kierunku
//     pisma, w jednej linii;
//   · kod porównawczy to pole `words` usługi bez przekształceń;
//   · zaproszenie, które przyszło linkiem z tego Maca (`viaLink`), jest kartą „<imię> opened your invite” z loginiem
//     Tailscale i dwoma przyciskami: „Connect” to ta sama zgoda co dziś (`accept`, tylko `⌘↵` albo klik), „Decline”
//     to odmowa; bez słów kodu, bo link przypiął klucz tego Maca;
//   · para dołączona linkiem, której tamten Mac odpowiedział innym kluczem niż w linku (`linkKeyMismatch`), mówi to
//     prostym zdaniem i ma wyłącznie drogę porównania kodu (`confirmPair`); sama nigdy nie staje się aktywna.
import Foundation

/// Karta zaproszenia linkiem w liście osób (widać ją zawsze, nie tylko przy fokusie).
public struct MPLinkCard: Equatable, Sendable {
  public var title: String
  public var detail: String
  public var keys: [MPKey]

  public init(title: String, detail: String, keys: [MPKey]) { self.title = title; self.detail = detail; self.keys = keys }
}

/// Głowa osoby: barwa rzeźby, zarys (przed zawarciem pary), przygaszenie (nieosiągalny Mac).
public struct MPHead: Equatable, Sendable {
  public var metal: String
  public var outline: Bool
  public var faded: Bool

  public init(metal: String, outline: Bool, faded: Bool = false) {
    self.metal = metal
    self.outline = outline
    self.faded = faded
  }
}

public struct MPPersonRow: Equatable, Sendable {
  /// Pusty dla wiersza nowej osoby (jeszcze bez zaproszenia).
  public var peerId: String
  public var name: String
  /// Login z Tailscale po sparowaniu, przedtem adres bez portu.
  public var detail: String
  public var state: String
  public var tone: MPTone
  public var focused: Bool
  public var dimmed: Bool
  public var head: MPHead
  /// Nazwa podana przez tamten Mac, dopóki para nie powstała: 500, `tx2`.
  public var nameQuiet: Bool
  /// Miedziana kropka przed stanem (coś trwa).
  public var dot: Bool
  /// Kursor w nazwie (wiersz nowej osoby z fokusem na nazwie).
  public var editing: Bool
  /// Zaproszenie linkiem z tego Maca: wiersz rysuje się jako karta z przyciskami.
  public var invite: MPLinkCard?

  public init(peerId: String, name: String, detail: String, state: String, tone: MPTone, focused: Bool = false,
              dimmed: Bool = false, head: MPHead, nameQuiet: Bool = false, dot: Bool = false, editing: Bool = false) {
    self.peerId = peerId
    self.name = name
    self.detail = detail
    self.state = state
    self.tone = tone
    self.focused = focused
    self.dimmed = dimmed
    self.head = head
    self.nameQuiet = nameQuiet
    self.dot = dot
    self.editing = editing
    self.invite = nil
  }
}

/// Zamiar zaproszenia i barwa głowy, pamiętane przez aplikację obok jej ustawień (nie w usłudze).
public enum MultiplayerPeopleLook {
  /// Kolejność przydziału barw głów.
  public static let metals = ["patina", "amethyst", "steel", "moss", "garnet", "copper"]
  public static let intentKey = "multiplayer.people.intent"
  public static let metalKey = "multiplayer.people.metal"
  /// Ostatnio wybrany wykonawca prośby do agenta według osoby (rodzaj i projekt; trybu zapisu nigdy).
  public static let answererKey = "multiplayer.people.answerer"
  /// Sesja, do której ostatnio wracała odpowiedź agenta tej osoby (`peerId` → `sid`).
  public static let returnKey = "multiplayer.people.return"

  /// Następna barwa: pierwsza nieużyta, a gdy wszystkie są w użyciu, kolejna po liczbie przydziałów.
  public static func next(used: [String: String]) -> String {
    let taken = Set(used.values)
    return metals.first { !taken.contains($0) } ?? metals[used.count % metals.count]
  }
}

/// Wynik `peers/invite` i `peers/accept`, który panel czyta (`delivered`, `hint`, `peer.peerId`).
public struct MultiplayerPairOutcome: Decodable, Equatable, Sendable {
  public struct Peer: Decodable, Equatable, Sendable {
    public var peerId: String; public var state: String?
    /// Para zaczęta linkiem z zaproszeniem (tylko do wyświetlenia; nigdy sam link ani jego sekret).
    public var viaLink: Bool?
    /// Dołączenie linkiem, ale tamten Mac odpowiedział innym kluczem niż w linku: para czeka na porównanie kodu.
    public var linkKeyMismatch: Bool?
  }
  public var peer: Peer?
  public var delivered: Bool?
  /// `clock-skew` (tamten Mac odrzucił tylko nasz czas) albo `unreachable`; brak = doręczone.
  public var hint: String?

  public static func decode(_ d: Data) -> MultiplayerPairOutcome? { try? JSONDecoder().decode(Self.self, from: d) }
}

extension MultiplayerPane {
  public static let personPlaceholder = "add a person · name.tailnet.ts.net:8443"
  /// Nazwa osoby nadawana przy zaproszeniu: 1–24 znaki.
  public static let personNameMax = 24

  /// Para należy do listy „people” (a nie „your Macs”).
  public static func isPerson(_ p: MultiplayerPeer, intents: [String: String]) -> Bool {
    if p.login != nil { return !p.sameLogin }
    return intents[p.peerId] != "mac"
  }

  /// Zaproszenie od innej osoby przy wyłączonym przyjmowaniu (`acceptRequests:false`): lista go nie rysuje (bez nazwy,
  /// adresu, loginu i kodów podanych przez tamten Mac) i nie da się go przyjąć, dopóki wyłącznik jest wyłączony.
  public static func isHeld(_ p: MultiplayerPeer, _ i: MultiplayerPaneInput) -> Bool {
    p.state == "invited-in" && i.status?.acceptRequests == false && isPerson(p, intents: i.intents)
  }

  /// Zaproszony jako własny Mac, a po przyjęciu ma cudzy login: stoi w „people” z jedną bursztynową linią.
  static func misfiled(_ p: MultiplayerPeer, intents: [String: String]) -> Bool {
    intents[p.peerId] == "mac" && p.login != nil && !p.sameLogin
  }

  /// Tekst od drugiej osoby jako dane: bez znaków sterujących (C0, C1) i znaków zmiany kierunku pisma, w jednej linii.
  public static func clean(_ s: String) -> String {
    var out = String.UnicodeScalarView()
    for u in s.unicodeScalars {
      let v = u.value
      if v == 0x0A || v == 0x0D || v == 0x09 { out.append(" "); continue }
      if v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x061C || (0x200B...0x200F).contains(v)
        || (0x2028...0x202E).contains(v) || (0x2060...0x2069).contains(v) || v == 0xFEFF || (0xE0000...0xE007F).contains(v) {
        continue
      }
      out.append(u)
    }
    return String(out)
  }

  /// Ostatnia zmiana formatu wiadomości w sieci: 1.1.0-beta.2 (parowanie linkiem z zaproszeniem). Od niej
  /// `schema.ts` i `peer-gate.ts` usługi są bez zmian, więc dwa Maki od tej wersji w górę rozmawiają ze sobą w pełni,
  /// choćby różniły się wersją. Jedyna znana niezgodność to Mac sprzed niej: nie przyjmie dołączenia linkiem. Od 2.6.1
  /// każda aktualizacja podnosi wersję, więc ostrzeżenie przy samej różnicy wersji świeciłoby przy prawie każdej parze.
  /// Podnieś tę stałą razem z następną niezgodną zmianą formatu w sieci.
  public static let wireFormatSince = "1.1.0-beta.2"

  /// Wersja drugiej strony i porównanie z wersją tego Maca (`1.0.0-beta.5+123`: wersja i numer budowy). Bursztyn
  /// (i zdanie „ask … to update” pod nim) tylko wtedy, gdy któraś strona jest sprzed `wireFormatSince` albo wersji
  /// drugiej strony nie da się odczytać; inna wersja od tej granicy w górę to wiersz zwykły. Wersja drugiej strony
  /// zapisuje się przy parowaniu, więc może być starsza niż to, co tamten Mac ma dziś.
  public static func versionLine(peer: String?, mine: String?) -> (String, MPTone) {
    guard let peer, !peer.isEmpty else { return ("unknown · older than yours", .amber) }
    let short = { (v: String) in String(v.split(separator: "+", maxSplits: 1).first ?? Substring(v)) }
    // nil = nieczytelna; true = sprzed ostatniej zmiany formatu w sieci.
    let older = { (v: String) -> Bool? in
      ReleaseVersion.compare(short(v), wireFormatSince).map { $0 == .orderedAscending }
    }
    let theirs = clean(peer)
    // Własna wersja nieczytelna (np. budowa deweloperska) nie przesądza: decyduje wersja drugiej strony.
    let ok = older(theirs) == false && (mine.flatMap(older) ?? false) == false
    let tone: MPTone = ok ? .tx2 : .amber
    guard let mine, !mine.isEmpty else { return (short(theirs), tone) }
    if theirs == mine { return ("\(short(theirs)) · same as yours", .tx2) }
    if short(theirs) == short(mine) { return ("\(short(theirs)) · other build", tone) }
    // „yours beta.5”: tylko człon, którym wersje się różnią, gdy reszta jest wspólna (wartość mieści 28 znaków).
    let m = short(mine), t = short(theirs)
    let mp = m.split(separator: "-", maxSplits: 1), tp = t.split(separator: "-", maxSplits: 1)
    let tail = mp.count == 2 && tp.count == 2 && mp[0] == tp[0] ? String(mp[1]) : m
    return ("\(t) · yours \(tail)", tone)
  }

  /// Wiersz pod wierszem mieści 40 znaków: zdanie z imieniem, a gdy imię jest za długie, to samo bez imienia.
  static func fit(_ named: String, _ plain: String, max: Int = 40) -> String { named.count <= max ? named : plain }

  /// Sekcja „people”: tytuł z wyłącznikiem (`acceptRequests`), wiersze osób, pole dodania osoby.
  static func peopleLines(_ i: MultiplayerPaneInput, _ st: MultiplayerStatus, people: [MultiplayerPeer]) -> ([MPLine], [MPKey]?) {
    var lines: [MPLine] = []
    var keys: [MPKey]?
    let on = st.acceptRequests
    lines.append(.title("people", right: "questions from people · \(on ? "on" : "off")", tone: on ? .tx2 : .dim, focus: .peopleSwitch))
    if on && i.notificationsOff { lines.append(.text("notifications are off · check here", .dim)) }
    if !on {
      lines.append(.text("no questions or invites get in · pairs kept", .tx2))
      // Zaproszenia, które usługa przyjęła przed wyłączeniem: sama liczba, bez niczego od tamtej osoby.
      let held = i.peers.filter { isHeld($0, i) }.count
      if held == 1 { lines.append(.text("1 invite waits · turn on to see it", .dim)) }
      if held > 1 { lines.append(.text("\(held) invites wait · turn on to see them", .dim)) }
      let asks = heldQuestions(i, people: people)
      if asks == 1 { lines.append(.text("1 question waits · turn on to see it", .dim)) }
      if asks > 1 { lines.append(.text("\(asks) questions wait · turn on to see them", .dim)) }
      let reqs = heldQuestions(i, people: people, agent: true)
      if reqs == 1 { lines.append(.text("1 request waits · turn on to see it", .dim)) }
      if reqs > 1 { lines.append(.text("\(reqs) requests wait · turn on to see them", .dim)) }
    }
    for p in people {
      let focused = i.focus == .person(p.peerId)
      let (row, sub, k) = personRow(p, focused: focused, input: i, status: st)
      lines.append(.person(row))
      if focused { lines += sub; keys = k }
    }
    lines.append(.input(i.personField, placeholder: personPlaceholder, focused: i.focus == .personField, focus: .personField))
    if let address = normalizeAddress(i.personField) {
      let name = personName(i, address: address)
      lines.append(.person(MPPersonRow(peerId: "", name: name, detail: "", state: "not invited yet", tone: .tx2,
                                       focused: i.focus == .personName, head: MPHead(metal: "patina", outline: true),
                                       editing: i.focus == .personName)))
    }
    if showsPersonHelp(i, people: people) { lines += personSteps }
    return (lines, keys)
  }

  /// Nazwa nowej osoby: wpisana po `⇥` albo pierwszy człon adresu.
  public static func personName(_ i: MultiplayerPaneInput, address: String) -> String {
    let typed = i.personName.trimmingCharacters(in: .whitespaces)
    return typed.isEmpty ? suggestedName(address) : typed
  }

  static func peopleKeys(_ i: MultiplayerPaneInput, _ st: MultiplayerStatus, people: [MultiplayerPeer]) -> [MPKey] {
    switch i.focus {
    case .peopleSwitch:
      // Wyłączenie (obniżenie) spacją od razu; włączenie przyjmowania podnosi zaufanie, więc tylko `⌘↵` albo klik.
      let toggle = st.acceptRequests ? MPKey(.space, "space", "turn off", .acceptRequests(false))
                                     : MPKey(.cmdEnter, "⌘↵", "turn on", .acceptRequests(true))
      return [toggle, MPKey(.down, "↑↓", "person", .move(1))]
    case .personField:
      if normalizeAddress(i.personField) != nil {
        return [MPKey(.enter, "↵", "invite", .invitePerson), MPKey(.tab, "⇥", "name", .editName)]
      }
      return [MPKey(.enter, "↵", "invite", .invitePerson), MPKey(.up, "↑↓", people.isEmpty ? "row" : "person", .move(-1))]
    case .personName:
      return [MPKey(.enter, "↵", "invite", .invitePerson), MPKey(.tab, "⇥", "address", .editAddress)]
    default:
      return []
    }
  }

  /// Czekające pytania (`agent: false`) albo prośby do agenta (`agent: true`) od osób z listy, liczone przy
  /// wyłączonym przyjmowaniu (sama liczba, nic od osoby).
  static func heldQuestions(_ i: MultiplayerPaneInput, people: [MultiplayerPeer], agent: Bool = false) -> Int {
    let elapsed = max(0, i.now - i.inboxAt)
    let ids = Set(people.map(\.peerId))
    return i.inbox.filter {
      $0.peerId.map(ids.contains) == true && (agent ? $0.isOpenAgentRequest : $0.isOpenQuestion) && $0.remainingMs - elapsed > 0
    }.count
  }

  /// Najstarsza rzecz tej osoby, która czeka tutaj (pytanie albo prośba do agenta), czas do jej wygaśnięcia w chwili
  /// `now` i czy to prośba do agenta.
  public static func waitingQuestion(_ peerId: String, _ i: MultiplayerPaneInput) -> (id: String, left: Double, agent: Bool)? {
    let elapsed = max(0, i.now - i.inboxAt)
    return i.inbox.filter { $0.peerId == peerId && $0.isOpenItem && $0.remainingMs - elapsed > 0 }
      .min { $0.deliveredAt < $1.deliveredAt }
      .map { ($0.id, $0.remainingMs - elapsed, $0.kind == "ask-agent") }
  }

  /// Wiersz osoby, wiersze pod nim (gdy ma fokus) i linia klawiszy.
  static func personRow(_ p: MultiplayerPeer, focused: Bool, input i: MultiplayerPaneInput, status st: MultiplayerStatus)
    -> (MPPersonRow, [MPLine], [MPKey]) {
    let n = clean(p.displayName)
    let host = clean(MultiplayerPane.host(p.address).replacingOccurrences(of: ":\(MultiplayerAddress.servePort)", with: ""))
    let login = clean(p.login ?? "—")
    let metal = i.metals[p.peerId] ?? "patina"
    var row = MPPersonRow(peerId: p.peerId, name: n, detail: login, state: "", tone: .tx2, focused: focused,
                          head: MPHead(metal: metal, outline: false))
    var sub: [MPLine] = []
    var keys: [MPKey] = []
    let words = p.words ?? "—"
    let move = MPKey(.down, "↑↓", "person", .move(1))
    let remove = MPKey(.cmdDelete, "⌘⌫", "remove", .remove(p.peerId), keeps: true)
    let hint = i.undelivered[p.peerId]
    if misfiled(p, intents: i.intents) { sub.append(.warning("not your Tailscale login · now in people")) }
    switch p.state {
    case "invited-out":
      row.detail = host
      row.head.outline = true
      keys = [MPKey(.cmdDelete, "⌘⌫", "cancel invite", .cancelInvite(p.peerId), keeps: true), move]
      if p.viaLink == true, hint == nil {
        // Dołączenie linkiem: klucz tamtego Maca przypiął link, więc bez kodu; czeka na „Connect” po tamtej stronie.
        row.state = "waiting for them"; row.tone = .tx; row.dot = true
        sub += [.sub(fit("joined with \(n)’s link · they click Connect", "joined with their link · they click Connect"),
                     right: nil, tone: .tx2, strong: false)]
      } else if hint == "clock-skew" {
        row.state = "clocks differ"; row.tone = .amber
        sub += [.sub("their clocks are more than 60 s apart", right: nil, tone: .tx2, strong: false),
                .sub("set both Macs to automatic time", right: nil, tone: .tx2, strong: false),
                .sub("nothing gets through until they agree", right: nil, tone: .dim, strong: false)]
      } else if hint != nil {
        row.state = "invited · not reached"; row.tone = .dim; row.dimmed = true; row.head.faded = true
        sub += [.sub("they get the invite when their Mac wakes", right: nil, tone: .tx2, strong: false),
                .sub("or the Macs aren’t shared both ways yet", right: nil, tone: .tx2, strong: false)]
      } else {
        row.state = "invited"; row.tone = .tx; row.dot = true
        sub += [.sub(fit("waiting for \(n) to accept on their Mac", "waiting for them to accept on their Mac"), right: nil,
                     tone: .tx2, strong: false),
                .sub("call them · they must see this code:", right: nil, tone: .tx2, strong: false),
                .labeled("your code", st.words ?? "—", right: nil, tone: .tx, strong: true),
                .sub("then they read their code to you", right: nil, tone: .tx2, strong: false)]
      }
    case "invited-in" where p.viaLink == true:
      // Ktoś otworzył link z tego Maca: karta z loginem Tailscale; „Connect” = ta sama zgoda co dziś (`accept`).
      row.detail = host
      row.head.outline = true
      row.state = "opened your invite"; row.tone = .amber
      keys = [MPKey(.cmdEnter, "⌘↵", "connect", .accept(p.peerId)),
              MPKey(.cmdDelete, "⌘⌫", "decline", .decline(p.peerId), keeps: true)]
      let mac = host.isEmpty || host == "—" ? n : host
      row.invite = MPLinkCard(title: "\(n) opened your invite",
                              detail: "\(mac) · \(login) · asks to connect with this Mac.", keys: keys)
    case "invited-in":
      row.detail = host
      row.head.outline = true
      row.nameQuiet = true
      row.state = "asks to pair"; row.tone = .amber
      sub += [.warning("another person · \(login)"),
              .sub("not your Tailscale login · not your Mac", right: nil, tone: .tx2, strong: false),
              .labeled("their code", words, right: nil, tone: .tx, strong: true),
              .labeled("your code", st.words ?? "—", right: nil, tone: .tx, strong: true),
              .sub("call them · they read you their code and", right: nil, tone: .tx2, strong: false),
              .sub("you read them yours · words and digits", right: nil, tone: .tx2, strong: false),
              .sub("if any part differs, decline", right: nil, tone: .tx2, strong: false),
              .sub("paired, they can ask you at once", right: nil, tone: .dim, strong: false),
              .sub("nothing runs here · you type each answer", right: nil, tone: .dim, strong: false)]
      keys = [MPKey(.cmdEnter, "⌘↵", "codes match · pair", .accept(p.peerId)),
              MPKey(.cmdDelete, "⌘⌫", "decline", .decline(p.peerId), keeps: true)]
    case "unconfirmed":
      // Tamta osoba przyjęła zaproszenie: nic nie wychodzi ani nie wchodzi, dopóki człowiek tu nie porówna jej kodu.
      row.head.outline = true
      row.state = "compare code"; row.tone = .amber
      if p.linkKeyMismatch == true {
        // Link przypiął inny klucz niż ten, którym tamten Mac odpowiedział: tylko porównanie kodu, nigdy sama zgoda.
        row.state = "key doesn’t match the link"
        sub += [.warning("their Mac answered with a different key"),
                .sub("than the one in the link · call them and", right: nil, tone: .tx2, strong: false),
                .sub("compare codes before you pair", right: nil, tone: .tx2, strong: false)]
      }
      // Para sparowana wcześniej: kod dowodzi klucza, nie adresu, więc pod powodem cały adres z portem.
      if let note = p.trustNote { sub += [.sub(note, right: nil, tone: .tx, strong: false)] + MultiplayerPane.addressSubRows(p.address) }
      sub += [.warning("another person · \(login)"),
              .labeled("their code", words, right: nil, tone: .tx, strong: true),
              .sub(fit("must match the code \(n) read to you", "must match the code they read to you"), right: nil,
                   tone: .tx2, strong: false),
              .sub(fit("if any part differs, remove \(n)", "if any part differs, remove them"), right: nil, tone: .tx2, strong: false),
              .sub(fit("paired, \(n) can ask you at once", "paired, they can ask you at once"), right: nil, tone: .dim, strong: false)]
      keys = [MPKey(.cmdEnter, "⌘↵", "codes match · pair", .confirmPair(p.peerId)), remove]
    case "key-changed":
      row.state = "key changed"; row.tone = .amber
      sub += [.labeled("old", words, right: "don’t compare", tone: .dim, strong: false, struck: true),
              .labeled("new", p.candidateWords ?? "—", right: "compare this", tone: .tx, strong: true),
              .sub(fit("call \(n) · compare the whole new code", "call them · compare the whole new code"), right: nil,
                   tone: .tx2, strong: false),
              .sub("questions both ways wait until then", right: nil, tone: .tx2, strong: false)]
      keys = [MPKey(.cmdEnter, "⌘↵", "confirm new key", .confirmKey(p.peerId)), remove]
    case "paused":
      row.state = "paused"; row.tone = .dim; row.dimmed = true
      if let note = p.pauseNote { sub.append(.sub(note, right: nil, tone: .tx, strong: false)) }
      sub += [.sub(fit("questions from \(n)", "questions from them", max: 32), right: "paused", tone: .tx2, strong: false),
              .sub("refused until you resume · pair is kept", right: nil, tone: .tx2, strong: false),
              .sub("answers you wait for still come back", right: nil, tone: .dim, strong: false)]
      keys = [MPKey(.cmdEnter, "⌘↵", "resume", .resume(p.peerId)), remove, move]
    default:
      if hint != nil {
        row.state = "paired · not told yet"; row.tone = .tx2
        sub += [.sub("their Mac was not reached · it shows you", right: nil, tone: .tx2, strong: false),
                .sub("as invited until it hears from this Mac", right: nil, tone: .tx2, strong: false)]
      } else {
        row.state = "paired"; row.tone = .tx2
        if st.acceptRequests, let q = waitingQuestion(p.peerId, i) {
          row.state = "\(q.agent ? "asks your agent" : "asks you") · \(MultiplayerQuestionPane.clock(q.left))"; row.tone = .amber
        }
        let (v, vt) = versionLine(peer: p.version, mine: i.selfVersion)
        sub += [.labeled("Mac", host, right: nil, tone: .tx2, strong: false),
                .labeled("code", words, right: nil, tone: .tx2, strong: false),
                .labeled("version", v, right: nil, tone: vt, strong: false)]
        if vt == .amber {
          sub.append(.sub(fit("ask \(n) to update · things may fail", "ask them to update · things may fail"), right: nil,
                          tone: .dim, strong: false))
        }
        sub.append(.sub(fit("questions from \(n)", "questions from them", max: 36), right: st.acceptRequests ? "on" : "off",
                        tone: .tx2, strong: false))
      }
      keys = [MPKey(.space, "space", "pause", .pause(p.peerId)), remove, move]
      // Pytanie do osoby: tylko do pary, o której tamten Mac wie, i tylko przy włączonym przyjmowaniu (ekran osoby
      // pokazuje jej odpowiedzi). Gdy jej pytanie czeka, `↵` odpowiada, a `⇥` pyta (`↑↓` działa dalej, ale nie mieści
      // się w linii).
      // Prośba do agenta osoby to drugie działanie (`⇥`); na ekranie osoby `⇥` przechodzi do ekranu jej agenta.
      if hint == nil, st.acceptRequests, let q = waitingQuestion(p.peerId, i) {
        keys = [MPKey(.enter, "↵", q.agent ? "review" : "answer", .openQuestion(q.id)), MPKey(.tab, "⇥", "ask", .ask(p.peerId)),
                MPKey(.space, "space", "pause", .pause(p.peerId)), remove]
      } else if hint == nil, st.acceptRequests {
        // `↑↓ person` działa dalej, ale nie mieści się w linii obok dwóch działań. Imię stoi w wierszu, więc napis jest
        // krótki: `ask Nora’s agent` nie mieści się w kolumnie obok `space pause` i `⌘⌫ remove` (widok go ucina).
        keys = [MPKey(.enter, "↵", "ask", .ask(p.peerId)), MPKey(.tab, "⇥", "ask agent", .askAgent(p.peerId)),
                MPKey(.space, "space", "pause", .pause(p.peerId)), remove]
      }
    }
    if !st.acceptRequests { row.dimmed = true }
    return (row, sub, keys)
  }
}
