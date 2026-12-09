// Pytanie aplikacji przy wcięciu (kontrakt N17 §8) i szara linia śladu po zmianie: protokoły, które wykonawca `app.do`
// woła, a widget rysuje. Karta: zdanie o wołającym, `card`, jeden przycisk `button`, cichy odnośnik „Not now”, nazwa
// folderu w osobnym szarym wierszu. Bez klawiszy: przycisk czynny po `AgentCopy.buttonDelayMs`, karta czeka
// `AgentCopy.askSeconds`; brak kliknięcia to `timeout`, nigdy zgoda. „Not now” jest czynne od razu. Jedna karta na
// ekranie, 3 w kolejce, 1 na sesję; po „Not now” 10 minut odmowy dla tej sesji (`coolingDown`). Wyłączony widget =
// `noNotch`. Linia śladu składa się wyłącznie z `AgentCopy.trail` (etykieta operacji i wartość, bez `personal` i `secret`).
// Tą samą kartą pyta też sama aplikacja (`AppAsk(offer:)`, propozycja dźwięku i banerów): teksty z `AgentCopy`, drugi
// przycisk opcjonalny, te same zasady przerwy, terminu i braku klawiszy. Tak samo stoi karta przed oknem wyboru folderu
// (`AppAsk(addFolderId:from:)`): „Choose folder…” i „Not now”, systemowe okno dopiero po kliknięciu. Dalsze karty
// `multiplayer.join` po kliknięciu „Paste link” (`AppAsk(joinConnectId:…)` z nazwą i Makiem z linku, `AppAsk(joinRetryId:…)`
// ze zdaniem o schowku bez linku) składa aplikacja wyłącznie z `MultiplayerInviteModel.Copy` i z linku, który człowiek
// wkleił kliknięciem; wołający nie daje im żadnego tekstu. Karta może mieć własny, krótszy czas (`seconds`), żeby obie
// karty jednego wywołania zmieściły się w jego terminie.
import Foundation

/// Krok karty `multiplayer.join` po kliknięciu „Paste link”.
public enum AppAskJoinStep: Equatable, Sendable {
  /// Link ze schowka: kogo dotyczy i czy „Connect” coś włączy (Multiplayer albo „Let people reach this Mac”).
  case connect(name: String, host: String, turnsOn: Bool)
  /// Schowek bez linku, którego da się użyć: jedno zdanie z `MultiplayerInviteModel.Copy` i „Paste link” jeszcze raz.
  case retry(reason: String)
}

/// Treść karty pytania.
public struct AppAsk: Equatable, Sendable {
  public var id: String
  public var caller: AgentCaller
  /// Zdanie o wołającym (`AgentCopy.caller`).
  public var sentence: String
  public var card: String
  public var button: String
  /// Nazwa folderu po skróceniu (`AgentCopy.folderLine`).
  public var folder: String
  public var sid8: String
  /// Karta, którą stawia sama aplikacja (propozycja po okresie używania); nil = prośba agenta z listy operacji.
  public var offer: UsageOfferCard? = nil
  /// Drugi przycisk karty (tylko karta aplikacji).
  public var second: String? = nil
  /// Karta „Choose folder…” przed systemowym oknem wyboru folderu (`modularos show add-folder`).
  public var folderPick = false
  /// Dalsza karta `multiplayer.join` (nil = karta z listy operacji albo karta aplikacji).
  public var join: AppAskJoinStep? = nil
  /// Czas karty w sekundach (nil = `AgentCopy.askSeconds`).
  public var seconds: Int? = nil

  public init(id: String, from: AppOpsCaller, spec: AgentOpSpec) {
    self.id = id
    self.caller = from.agent
    self.sentence = AgentCopy.caller(from.agent)
    self.card = spec.card ?? ""
    self.button = spec.button ?? ""
    self.folder = AgentCopy.folderLine(from.folder)
    self.sid8 = from.sid8
  }

  /// Karta aplikacji: wszystkie teksty z `AgentCopy` (`UsageOfferCard`), bez wiersza agenta i bez folderu. `caller`
  /// nie trafia na kartę (zdanie to `offer.sentence`).
  public init(offer: UsageOfferCard) {
    self.id = UsageOffer.askId
    self.caller = .terminal
    self.sentence = offer.sentence
    self.card = offer.card
    self.button = offer.button
    self.folder = ""
    self.sid8 = UsageOffer.askSession
    self.offer = offer
    self.second = offer.second
  }

  /// Karta przed oknem wyboru folderu: zdanie o wołającym i „Choose folder…” z `AgentCopy`, bez treści i bez folderu.
  /// Stoi w wierszu agenta wołającego (`sid8`); systemowe okno otwiera dopiero kliknięcie przycisku.
  public init(addFolderId id: String, from: AppOpsCaller) {
    self.id = id
    self.caller = from.agent
    self.sentence = AgentCopy.addFolderAsk(from.agent)
    self.card = ""
    self.button = AgentCopy.chooseFolder
    self.folder = ""
    self.sid8 = from.sid8
    self.folderPick = true
  }
}

extension AppAsk {
  /// Karta po wklejeniu linku: „Connect with <nazwa>?”, Mac z linku i to, co „Connect” włączy. Nazwa i host po
  /// oczyszczeniu (`MultiplayerPane.clean`): z linku, który człowiek wkleił kliknięciem.
  public init(joinConnectId id: String, from: AppOpsCaller, name: String, host: String, turnsOn: Bool, seconds: Int? = nil) {
    let n = MultiplayerPane.clean(name)
    let h = MultiplayerPane.clean(host)
    self.id = id
    self.caller = from.agent
    self.sentence = MultiplayerInviteModel.Copy.terminalConnectHead(n)
    self.card = MultiplayerInviteModel.Copy.terminalConnectCard(host: h, turnsOn: turnsOn)
    self.button = MultiplayerInviteModel.Copy.connect
    self.folder = ""
    self.sid8 = from.sid8
    self.join = .connect(name: n, host: h, turnsOn: turnsOn)
    self.seconds = seconds
  }

  /// Karta po „Paste link” bez linku do użycia: jedno zdanie (`MultiplayerInviteModel.Copy.terminalRetryReasons`) i ten
  /// sam przycisk jeszcze raz. Zdanie spoza listy daje kartę, która nie stanie (`AppAskFace.fromList`).
  public init(joinRetryId id: String, from: AppOpsCaller, reason: String, seconds: Int? = nil) {
    self.id = id
    self.caller = from.agent
    self.sentence = MultiplayerInviteModel.Copy.terminalRetryHead
    self.card = reason
    self.button = MultiplayerInviteModel.Copy.terminalPaste
    self.folder = ""
    self.sid8 = from.sid8
    self.join = .retry(reason: reason)
    self.seconds = seconds
  }
}

/// Odpowiedź na kartę.
public enum AppAskAnswer: String, Equatable, Sendable {
  /// Kliknięcie przycisku karty.
  case clicked
  /// „Not now”.
  case notNow
  /// Brak kliknięcia w czasie karty.
  case timeout
  /// Kolejka pełna albo sesja ma już kartę.
  case busy
  /// Widget wyłączony: nie ma gdzie zapytać.
  case noNotch
  /// Odmowa bez kliknięcia: ta sama sesja dostała „Not now” w ciągu `AppAskLimits.coolDownSeconds`.
  case coolingDown
}

/// Limity kolejki kart.
public enum AppAskLimits {
  public static let onScreen = 1
  public static let queued = 3
  public static let perSession = 1
  /// Odmowa dla sesji po „Not now” (s).
  public static let coolDownSeconds = 600
  /// Odliczanie bursztynowe dopiero w ostatnich sekundach karty (wcześniej szare).
  public static let amberSeconds = 30
}

/// Szara linia śladu po zastosowanej zmianie: operacja z listy i nowa wartość. Tekst składa wyłącznie
/// `AgentCopy.trail` z etykiety operacji; wartość `personal` i `secret` nie stoi w linii, a akcja (`kind: do`) i pusta
/// wartość dają zdanie bez „to …”.
public struct AppAskTrailLine: Equatable, Sendable {
  public var caller: AgentCaller
  public var key: AgentOpKey
  public var value: String

  public init(caller: AgentCaller, key: AgentOpKey, value: String) {
    self.caller = caller
    self.key = key
    self.value = value
  }

  /// Zdanie linii (`AgentCopy.trail`); zgłoszenie agenta: `AgentCopy.reportTrail` z samym numerem.
  public var text: String {
    if key == .aboutReport { return AgentCopy.reportTrail(caller, code: ReportCode.valid(value) ? value : nil) }
    let spec = AgentOperations.spec(key)
    let shown = spec.kind == .set && !value.isEmpty && spec.value == .plain && spec.opClass != .secret ? value : nil
    return AgentCopy.trail(caller, label: spec.label, value: shown)
  }
}

/// Kto pokazuje kartę (widget przy wcięciu).
public protocol AppAskPresenting: AnyObject {
  /// Pokazuje kartę i woła `done` dokładnie raz. Tylko kliknięcie przycisku to `.clicked`.
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void)
  /// Szara linia przy wcięciu po zastosowanej zmianie (tekst składa `AppAskTrailLine.text`).
  func showTrail(_ line: AppAskTrailLine)
}
