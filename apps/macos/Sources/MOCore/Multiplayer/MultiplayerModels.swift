// Modele odpowiedzi lokalnych tras Multiplayera, które czyta panel Settings › Multiplayer: `GET status`, `GET peers`,
// `GET own`. Jedynym źródłem kształtu są wzorce usługi w `core/packages/daemon/src/multiplayer/testing/contract/`;
// test `MultiplayerContractTests` dekoduje te same pliki (bez kopii po stronie aplikacji). Modele czytają tylko pola,
// których panel używa; nadmiarowe pola usługi są pomijane, brak wymaganego pola = błąd dekodowania.
import Foundation

/// `GET /api/multiplayer/status`.
public struct MultiplayerStatus: Decodable, Equatable, Sendable {
  public var enabled: Bool
  public var listening: Bool
  /// `off` | `listening` | `port-busy` | `no-port` | `no-address`.
  public var gate: String
  public var selfAddress: String?
  public var keyId: String?
  public var words: String?
  public var ownControl: Bool
  public var selfLogin: String?
  /// Jedyny wyłącznik próśb i zaproszeń od osób.
  public var acceptRequests: Bool
  /// Etap 2, opcjonalne: agent, który odpowiada innym — ile osób ma „Always allow”, ile projektów może czytać i ile
  /// odpowiedzi wyszło bez kliknięcia w ostatnich 24 godzinach. nil = starsza usługa.
  public var agent: AgentCounts? = nil
  public struct AgentCounts: Decodable, Equatable, Sendable {
    public var alwaysAllow: Int
    public var projects: Int
    public var answersDay: Int
    public init(alwaysAllow: Int, projects: Int, answersDay: Int) { self.alwaysAllow = alwaysAllow; self.projects = projects; self.answersDay = answersDay }
  }

  public init(enabled: Bool, listening: Bool, gate: String, selfAddress: String? = nil, keyId: String? = nil,
              words: String? = nil, ownControl: Bool = false, selfLogin: String? = nil, acceptRequests: Bool = true) {
    self.enabled = enabled
    self.listening = listening
    self.gate = gate
    self.selfAddress = selfAddress
    self.keyId = keyId
    self.words = words
    self.ownControl = ownControl
    self.selfLogin = selfLogin
    self.acceptRequests = acceptRequests
  }
}

/// Wiersz `GET /api/multiplayer/peers` (`core.peerView`).
public struct MultiplayerPeer: Decodable, Equatable, Sendable, Identifiable {
  public var peerId: String
  public var login: String?
  public var displayName: String
  public var address: String
  /// `invited-out` | `invited-in` | `active` | `paused` | `key-changed`.
  public var state: String
  public var keyId: String?
  public var words: String?
  public var candidateKeyId: String?
  public var candidateWords: String?
  /// `own` = ten Mac przyjmuje prompty od tamtego (rola z ważną pieczęcią); `person` = bez roli.
  public var role: String
  public var sameLogin: Bool
  public var notice: String?
  /// Wersja aplikacji drugiej strony (`1.0.0-beta.5+123`); nil = starsza usługa po tamtej stronie.
  public var version: String?
  /// Pauza, której nie zrobił człowiek: `update` = para sprzed pieczętowania stanu, `check` = stan na dysku nie zgadzał
  /// się z pieczęcią. Tylko do wyświetlenia; znika po wznowieniu.
  public var pausedBy: String?
  /// Para sparowana wcześniej, która znów czeka na porównanie kodu: `update` = Mac z rolą z wersji sprzed pieczęci pary
  /// (jej adres nie był zapieczętowany), `check` = para na dysku nie zgadza się ze swoją pieczęcią (np. zmieniony adres).
  public var untrustedBy: String?
  /// Para zaczęta linkiem z zaproszeniem (tylko do wyświetlenia; nigdy sam link ani jego sekret).
  public var viaLink: Bool?
  /// Dołączenie linkiem, ale tamten Mac odpowiedział innym kluczem niż w linku: para czeka na porównanie kodu.
  public var linkKeyMismatch: Bool?
  /// Etap 1 (wszystkie opcjonalne, starsza usługa ich nie podaje): numer protokołu drugiej strony (nil = jeszcze nie
  /// powiedziała), która strona musi się zaktualizować (`they` | `you`; zasada żyje w usłudze, nie w porównaniu wersji),
  /// tamten Mac usunął parę (`gone`, podpisane pożegnanie), naprawa w toku (`auto` = ten Mac prosi sam,
  /// `waiting-them` = druga osoba widzi kartę) i czy człowiek może zrobić Reconnect w miejscu.
  public var `protocol`: Int?
  public var needsUpdate: String?
  public var gone: Bool?
  public var repair: String?
  public var canReconnect: Bool?
  /// Etap 5 (opcjonalne): zaproszenie z listy Maców tej samej sieci (`viaTailnet`) i zaproszenie, na które tamten Mac
  /// odpowiedział „key changed” (ten Mac postawiony od nowa): czeka, aż tamta osoba zaufa nowemu kluczowi (`trustWait`).
  public var viaTailnet: Bool?
  public var trustWait: Bool?
  /// Etap 2, opcjonalne: „Always allow” (pytania tej osoby idą do agenta, który odpowiada), „Hold answers for review”
  /// i odpowiedzi agenta dla niej bez kliknięcia w ostatnich 24 godzinach.
  public var alwaysAllow: Bool?
  public var holdAnswers: Bool?
  public var agentAnswers24h: Int?

  public var id: String { peerId }

  /// Linia wyjaśnienia przy `compare code` pary sparowanej wcześniej (nil = zwykłe pierwsze porównanie).
  public var trustNote: String? {
    guard state == "unconfirmed" else { return nil }
    switch untrustedBy {
    case "update": return "from an older version · compare again"
    case "check": return "changed outside the app · compare again"
    default: return nil
    }
  }

  /// Jedna linia wyjaśnienia przy pauzie, której nie zrobił człowiek (nil = zwykła pauza albo inny stan).
  public var pauseNote: String? {
    guard state == "paused" else { return nil }
    switch pausedBy {
    case "update": return "paused by the update · resume to trust again"
    case "check": return "changed outside the app · resume to trust"
    default: return nil
    }
  }

  public init(peerId: String, login: String? = nil, displayName: String, address: String, state: String,
              keyId: String? = nil, words: String? = nil, candidateKeyId: String? = nil, candidateWords: String? = nil,
              role: String = "person", sameLogin: Bool = true, notice: String? = nil, version: String? = nil,
              pausedBy: String? = nil, untrustedBy: String? = nil, viaLink: Bool? = nil, linkKeyMismatch: Bool? = nil,
              protocol proto: Int? = nil, needsUpdate: String? = nil, gone: Bool? = nil, repair: String? = nil,
              canReconnect: Bool? = nil) {
    self.peerId = peerId
    self.login = login
    self.displayName = displayName
    self.address = address
    self.state = state
    self.keyId = keyId
    self.words = words
    self.candidateKeyId = candidateKeyId
    self.candidateWords = candidateWords
    self.role = role
    self.sameLogin = sameLogin
    self.notice = notice
    self.version = version
    self.pausedBy = pausedBy
    self.untrustedBy = untrustedBy
    self.viaLink = viaLink
    self.linkKeyMismatch = linkKeyMismatch
    self.protocol = proto
    self.needsUpdate = needsUpdate
    self.gone = gone
    self.repair = repair
    self.canReconnect = canReconnect
  }

  /// Reconnect wolno pokazać: usługa mówi `canReconnect`; starsza usługa pola nie ma, więc przycisku też nie.
  public var reconnectable: Bool { canReconnect == true }
}

/// Wiersz `GET /api/multiplayer/own` (Maki tego samego loginu, do których stąd można pisać).
public struct MultiplayerOwnMac: Decodable, Equatable, Sendable {
  public var peerId: String
  public var displayName: String
  public var address: String
  public var state: String
  public var keyId: String?
  public var words: String?
  public var roleHere: String
}

public enum MultiplayerDecode {
  private struct StatusBody: Decodable {
    var ok: Bool
    var enabled: Bool, listening: Bool, gate: String
    var selfAddress: String?, keyId: String?, words: String?
    var ownControl: Bool
    var selfLogin: String?
    var acceptRequests: Bool
  }
  private struct PeersBody: Decodable { var ok: Bool; var peers: [MultiplayerPeer] }
  private struct OwnBody: Decodable { var ok: Bool; var macs: [MultiplayerOwnMac] }
  private struct ErrorBody: Decodable { var error: String? }

  public static func status(_ d: Data) throws -> MultiplayerStatus {
    let b = try JSONDecoder().decode(StatusBody.self, from: d)
    return MultiplayerStatus(enabled: b.enabled, listening: b.listening, gate: b.gate, selfAddress: b.selfAddress,
                             keyId: b.keyId, words: b.words, ownControl: b.ownControl, selfLogin: b.selfLogin,
                             acceptRequests: b.acceptRequests)
  }

  public static func peers(_ d: Data) throws -> [MultiplayerPeer] { try JSONDecoder().decode(PeersBody.self, from: d).peers }

  public static func own(_ d: Data) throws -> [MultiplayerOwnMac] { try JSONDecoder().decode(OwnBody.self, from: d).macs }

  /// Kod odmowy z ciała `{ok:false, error}`; nil, gdy ciało go nie niesie.
  public static func errorCode(_ d: Data) -> String? { (try? JSONDecoder().decode(ErrorBody.self, from: d))?.error }
}

// MARK: etap 1: dlaczego wiadomość czeka i naprawa pary jednym kliknięciem

/// Naprawa pary jednym kliknięciem: Reconnect w miejscu (`POST peers/reconnect`), prośba o aktualizację do drugiej
/// osoby (zwykłe pytanie `ask-person` ze stałym zdaniem i `note: "update"`) albo własna aktualizacja (droga aktualizacji
/// aplikacji). Bez kodów i bez okna potwierdzenia.
public enum MPPairFix: Equatable, Sendable {
  case reconnect(String)
  case askUpdate(String)
  case update

  /// Słowo na przycisku.
  public func button(name: String) -> String {
    switch self {
    case .reconnect: return "Reconnect"
    case .askUpdate: return name.isEmpty ? "Ask to update" : MultiplayerPane.fit("Ask \(name) to update", "Ask to update", max: 28)
    case .update: return "Update modularOS"
    }
  }

  /// Akcja panelu (nil = poza panelem: droga aktualizacji aplikacji).
  public var action: MPAction? {
    switch self {
    case let .reconnect(id): return .reconnect(id)
    case let .askUpdate(id): return .askUpdate(id)
    case .update: return nil
    }
  }
}

/// Dlaczego moja wiadomość czeka, z tego, co usługa wie (`wait {why, reason}` wiersza i stan pary z `GET peers`).
/// Cztery przyczyny z MULTIPLAYER-OD-NOWA §3: Mac uśpiony albo poza siecią (`offline`), aplikacja albo wejście zamknięte
/// (`closed`), połączenie do odnowienia (`reconnecting`, `confirming`, `gone`, `repair`) i potrzebna aktualizacja
/// (`updateThem`, `updateYou`). nil = przyczyna nieznana (zostaje neutralne „Sending…”).
public enum MPWaitCause: Equatable, Sendable {
  case offline, closed, reconnecting, confirming, gone, repair, updateThem, updateYou

  /// Przyczyna oczekującej wiadomości. Stan pary wygrywa z ostatnią próbą: para usunięta po tamtej stronie albo
  /// potrzebna aktualizacja nie minie sama, choćby ostatnia próba trafiła na uśpiony Mac.
  public static func of(why: String?, reason: String?, peer: MultiplayerPeer?) -> MPWaitCause? {
    // „Za stary” zgadnięty tylko z wersji przy parowaniu (protokół jeszcze nieznany), a odczyt, który by go sprawdził,
    // nie dotarł do tamtego Maca: najpierw prawdziwy powód (uśpiony, zamknięty) — mógł się już zaktualizować.
    if let p = peer, p.protocol == nil, p.needsUpdate == "they" {
      if why == "offline" { return .offline }
      if why == "closed" { return .closed }
    }
    if let c = ofPeer(peer) { return c }
    if why == "update" || reason == "update-needed" { return .updateThem }
    if why == "repair" || reason == "not-paired" { return .repair }
    switch why {
    case "offline"?: return .offline
    case "closed"?: return .closed
    default: return nil
    }
  }

  /// Stan pary niezależny od wiadomości (do wiersza osoby i końca rozmowy): aktualizacja, rozłączenie, naprawa w toku.
  public static func ofPeer(_ p: MultiplayerPeer?) -> MPWaitCause? {
    guard let p else { return nil }
    switch p.needsUpdate {
    case "you"?: return .updateYou
    case "they"?: return .updateThem
    default: break
    }
    if p.gone == true { return .gone }
    switch p.repair {
    case "auto"?: return .reconnecting
    case "waiting-them"?: return .confirming
    default: return nil
    }
  }

  /// Przycisk przy przyczynie (nil = czeka samo). Reconnect tylko przy `canReconnect` z usługi.
  public func fix(_ peerId: String, peer: MultiplayerPeer?) -> MPPairFix? {
    switch self {
    case .gone, .repair: return peer?.reconnectable == true ? .reconnect(peerId) : nil
    case .updateThem: return .askUpdate(peerId)
    case .updateYou: return .update
    case .offline, .closed, .reconnecting, .confirming: return nil
    }
  }

  /// Zdanie w rozmowie pod moją wiadomością (jedno; mówi też, że wiadomość czeka). Zbyt długie imię = zdanie bez imienia.
  public func sentence(_ name: String) -> String {
    let n = { (named: String, plain: String) in name.isEmpty ? plain : MultiplayerPane.fit(named, plain, max: 60) }
    switch self {
    case .offline: return n("\(name)’s Mac is asleep or offline · sends when it’s back", "Their Mac is asleep or offline · sends when it’s back")
    case .closed: return n("modularOS isn’t open on \(name)’s Mac · sends when it opens", "modularOS isn’t open on their Mac · sends when it opens")
    case .reconnecting: return n("Reconnecting with \(name)…", "Reconnecting…")
    case .confirming: return n("Waiting for \(name) to confirm the connection", "Waiting for them to confirm the connection")
    case .gone: return n("\(name) disconnected", "They disconnected")
    case .repair: return "This connection needs a repair"
    case .updateThem: return n("\(name) needs to update modularOS", "They need to update modularOS")
    case .updateYou: return n("Update modularOS to keep talking to \(name)", "Update modularOS to keep talking")
    }
  }

  /// Wiersz osoby (People pod wcięciem, Settings): krótki stan pary.
  public var state: String {
    switch self {
    case .gone, .repair: return "Disconnected"
    case .reconnecting, .confirming: return "Reconnecting…"
    case .updateThem, .updateYou: return "Needs an update"
    case .offline, .closed: return ""
    }
  }

  /// Dwie linie pod wierszem pytania w Settings (kolumna, najwyżej 44 znaki): przyczyna i że wiadomość czeka.
  public func lines(_ name: String) -> [String] {
    let n = { (named: String, plain: String) in name.isEmpty ? plain : MultiplayerPane.fit(named, plain, max: 44) }
    switch self {
    case .offline: return [n("\(name)’s Mac is asleep or offline", "their Mac is asleep or offline"), "it sends when it’s back, within 24 h"]
    case .closed: return [n("modularOS isn’t open on \(name)’s Mac", "modularOS isn’t open on their Mac"), "it sends when it opens, within 24 h"]
    case .reconnecting: return [n("reconnecting with \(name)…", "reconnecting…"), "it sends once the pair works again"]
    case .confirming: return [n("waiting for \(name) to confirm the connection", "waiting for them to confirm the connection"),
                              "it sends once they do"]
    case .gone: return [n("\(name) disconnected", "they disconnected"), "it waits for Reconnect"]
    case .repair: return ["this connection needs a repair", "it waits for Reconnect"]
    case .updateThem: return [n("\(name) needs to update modularOS", "they need to update modularOS"), "it sends once they update"]
    case .updateYou: return [n("update modularOS to keep talking to \(name)", "update modularOS to keep talking"), "it sends once you update"]
    }
  }
}

/// Prośba o aktualizację: stałe zdanie (MULTIPLAYER-OD-NOWA §8, reguła 4). Starsze wydanie pokaże je jak każde pytanie.
public enum MPUpdateRequest {
  public static let text = "Could you update modularOS? Mine is newer and some things between us won’t work until you do. moduleone.ai/os"
  public static let note = "update"
}

extension MultiplayerClient {
  /// Reconnect w miejscu (tylko proces aplikacji): ta sama para, klucz i rozmowa; tamten Mac dostaje zwykłe zaproszenie.
  /// 200 `{ok, peer, state}` ze stanem `active` | `waiting-for-them` | `unreachable` | `update-needed`.
  public func reconnect(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "peers/reconnect", ["peerId": peerId], done)
  }

  /// Podgląd prośby o aktualizację: zwykłe pytanie do osoby ze stałym zdaniem i znacznikiem `note: "update"` (usługa
  /// zdejmuje go dla starszego wydania).
  public func previewUpdateRequest(to peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "outbox/preview", ["to": peerId, "kind": MPAskKind.person.wire, "quote": MPUpdateRequest.text,
                                    "note": MPUpdateRequest.note], done)
  }
}

extension MultiplayerClient {
  /// Prośba o aktualizację jednym gestem: podgląd stałego zdania, potem wysyłka dokładnie tego podglądu. Zdanie nie ma
  /// czego maskować; gdy usługa jednak coś zamaskuje albo zablokuje, nic nie wychodzi (409 `preview-changed`).
  public func askUpdate(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    previewUpdateRequest(to: peerId) { [weak self] r in
      guard let self else { return }
      guard case let .ok(d) = r else { done(r); return }
      guard let p = MultiplayerQuestionPreview.decode(d), !p.blocked, p.hits == 0, let token = p.token else {
        done(.refused(status: 409, code: "preview-changed"))
        return
      }
      self.sendQuestion(previewToken: token, confirm: nil) { r2, _ in done(r2) }
    }
  }
}

public enum MPPairFixCopy {
  /// Zdanie po Reconnect ze stanu w odpowiedzi usługi (`state`); nil = odmowa (zdanie daje zwykła droga odmów).
  public static func reconnected(_ r: MultiplayerCallResult, name: String) -> String? {
    guard case let .ok(d) = r else { return nil }
    let state = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["state"] as? String
    let n = { (named: String, plain: String) in MultiplayerPane.fit(named, plain, max: 44) }
    switch state {
    case "active"?: return n("Connected with \(name) again.", "Connected again.")
    case "waiting-for-them"?: return n("Asked \(name) to connect again.", "Asked them to connect again.")
    case "update-needed"?: return n("Update modularOS first, then reconnect.", "Update modularOS first.")
    default: return n("\(name)’s Mac wasn’t reached. It tries again.", "Their Mac wasn’t reached. It tries again.")
    }
  }

  public static func askedUpdate(_ name: String) -> String {
    MultiplayerPane.fit("Asked \(name) to update.", "Asked them to update.", max: 44)
  }
}
