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
              pausedBy: String? = nil, untrustedBy: String? = nil, viaLink: Bool? = nil, linkKeyMismatch: Bool? = nil) {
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
  }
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
