// Settings › About i informacja o raportach: teksty (jedno źródło w aplikacji), stan przełącznika z powodem
// wyłączenia i wiersz informacji w „What's new”. Czyste funkcje bez AppKit; nic tu nie wysyła i niczego nie zapisuje
// (zapis „informacja pokazana” robi `TelemetryClient.acknowledgeNotice`).
//
// Zasady:
//   · raporty są domyślnie włączone: w budowie, która zbiera, wychodzą od chwili, gdy informacja stanęła na ekranie
//     (linia na pierwszym ekranie „Get started”, wiersz w „What's new” albo oba zdania w Settings › About), bez
//     kliknięcia. Zapis „informacja pokazana” leży w pęku kluczy i w pliku stanu (`TelemetryDefault`);
//   · każde źródło „wyłączone” wygrywa: wpis w pęku z `enabled:false`, `enabled:false` w pliku stanu, plik blokady,
//     zmienna środowiskowa, wyłączenie widziane przez usługę. Pusty albo nieczytelny pęk sam niczego nie wyłącza;
//   · budowa, która nie zbiera (pusty token, obcy kanał, piaskownica: usługa odpowiada `active:false`), mówi
//     „This build sends nothing.” i nie pokazuje informacji;
//   · plik blokady i zmienna środowiskowa wyszarzają przełącznik; każde wyłączenie widziane przez aplikację jest już
//     zapisane w pęku kluczy i w pliku stanu (`TelemetryClient`), więc po usunięciu pliku blokady wiersz wraca do
//     zwykłego „off”, nie do „on”;
//   · `enabled:false` w pliku stanu (polecenie, trasa, instalator) daje zwykłe „off” z `turn on`: gest zdejmuje je
//     z pliku (`TelemetryClient.setByGesture`);
//   · do chwili pokazania informacji nic nie wychodzi.
import Foundation

/// Teksty raportów w aplikacji. `s1` i `s2` to te same dwa zdania co w instalatorze.
public enum TelemetryCopy {
  public static let s1 = "modularOS sends usage and error reports to its authors: which features are used, what failed, and version numbers, tied to a random installation ID."
  public static let s2 = "It never sends your prompts, your code, file names, paths, or the names of your machines and networks."
  /// `s2` jako zdanie samodzielne (pomoc przełącznika).
  public static let never = "modularOS never sends your prompts, your code, file names, paths, or the names of your machines and networks."
  public static let cost = "With this off we only learn about problems you report yourself."

  public static let switchTitle = "send usage and error reports"
  public static let lockFile = "Turned off by a file on this Mac."
  public static func env(_ name: String) -> String { "Turned off by \(name) in your shell." }
  public static let build = "This build sends nothing."
  public static let paused = "Paused by the authors of modularOS. Automatic reports are not sent right now."
  public static let serviceDown = "The agents service is not running. Reports are not sent until it runs."
  public static let notYet = "not yet"

  public static let idTitle = "installation ID"
  public static let idHelp = "Random. Quote it if you write to us about your data."
  public static let idNone = "No installation ID on this Mac. One is made only while reports are on."
  public static let resetTitle = "reset ID?"
  public static let resetText = "This Mac gets a new random ID. Reports sent from now on are not tied to the old one. Nothing that was already sent is deleted."
  /// Reset przy wyłączonych raportach: identyfikator znika, nowy powstanie dopiero przy włączonych.
  public static let resetTextOff = "This Mac's installation ID is removed. A new random one is made only when reports are on. Nothing that was already sent is deleted."
  public static let resetFailed = "The ID was not reset. The agents service did not answer."

  public static let whatWeCollect = "what we collect"
  public static let whatWeCollectURL = "https://github.com/klemensgc/modular-os/blob/main/TELEMETRY.md"

  /// Linia informacji na pierwszym ekranie „Get started” (jedno zdanie) i odnośnik do przełącznika.
  public static let firstLine = "modularOS sends usage and error reports to its authors, never your prompts, code or file names."
  public static var firstLineLink: String { "Turn off in " + AgentCopy.settingsPath(.about) }

  /// Wiersz w „What's new”.
  public static let noticeTitle = "Usage and error reports"
  public static var noticeText: String { s1 + " " + s2 }
  public static let noticeButton = "Settings › About"
  /// Nagłówek „What's new”, gdy instalację wykonał agent (bez informacji w instalatorze) i to jedyna pozycja.
  public static let agentLead = "modularOS was set up by an agent, so it tells you this here, once."
}

/// Odpowiedź `GET /api/telemetry/status` po odczycie (tylko pola, których aplikacja używa; reszta odpada).
public struct TelemetryServiceStatus: Equatable, Sendable {
  /// Czy ta budowa w ogóle zbiera (pusty token, obcy kanał, piaskownica = false).
  public var active: Bool
  public var errorsReason: String?
  public var usageReason: String?
  /// Nazwa zmiennej, która wyłącza (tylko z zamkniętej listy).
  public var envVar: String?
  /// Identyfikator instalacji do pokazania (tylko UUID v4 małymi literami).
  public var installId: String?
  public var offSeen: Bool
  /// Identyfikator wyłączenia zobaczonego przez usługę (ten sam, który usługa zapisała w pliku stanu).
  public var offId: String?

  public init(active: Bool, errorsReason: String? = nil, usageReason: String? = nil, envVar: String? = nil,
              installId: String? = nil, offSeen: Bool = false, offId: String? = nil) {
    self.active = active; self.errorsReason = errorsReason; self.usageReason = usageReason
    self.envVar = envVar; self.installId = installId; self.offSeen = offSeen; self.offId = offId
  }

  private static let uuidV4 = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
  private static let reasonWord = try! NSRegularExpression(pattern: "^[a-z-]{1,24}$")

  public static func validInstallId(_ s: String?) -> String? {
    guard let s, s.utf16.count == 36,
          uuidV4.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil else { return nil }
    return s
  }

  private static func reason(_ v: Any?) -> String? {
    guard let o = v as? [String: Any], let r = o["reason"] as? String,
          reasonWord.firstMatch(in: r, range: NSRange(location: 0, length: r.utf16.count)) != nil else { return nil }
    return r
  }

  /// Odczyt ciała odpowiedzi; `active` musi być prawdziwą wartością logiczną JSON-a, inaczej nil.
  public init?(json o: [String: Any]) {
    guard let a = TelemetryFiles.strictBool(o["active"]) else { return nil }
    active = a
    errorsReason = Self.reason(o["errors"])
    usageReason = Self.reason(o["usage"])
    envVar = (o["envVar"] as? String).flatMap { TelemetryEnv.names.contains($0) ? $0 : nil }
    installId = Self.validInstallId(o["installId"] as? String)
    offSeen = TelemetryFiles.strictBool(o["offSeen"]) == true
    offId = offSeen ? TelemetryFileState.offId(o["offId"]) : nil
  }

  /// Autorzy wstrzymali wysyłkę flagą zdalną (oba strumienie).
  public var remotePaused: Bool { errorsReason == "remote-off" && usageReason == "remote-off" }
}

/// Co mówi wiersz przełącznika i dlaczego. Kolejność jak w bramce usługi: budowa, plik blokady, zmienna, wybór
/// człowieka, potem stan usługi, flaga zdalna i informacja.
public enum TelemetrySwitchReason: Equatable, Sendable {
  case on
  /// Wyłączone gestem albo każdym wyłączeniem, które aplikacja zobaczyła i zapisała (plik stanu, polecenie,
  /// usunięty już plik blokady).
  case off
  case lockFile
  case env(String)
  case paused
  /// Budowa zbiera i nic nie wyłącza, ale informacja nie została jeszcze pokazana: nic nie wychodzi.
  case noticePending
  case buildSendsNothing
  /// Usługa nie odpowiedziała (jeszcze albo wcale).
  case serviceDown
}

public struct TelemetryAboutInput: Equatable, Sendable {
  /// nil = usługa jeszcze nie odpowiedziała albo nie odpowiada.
  public var status: TelemetryServiceStatus?
  public var vault: TelemetrySwitchState
  public var lockFile: Bool
  public var fileOff: Bool
  /// Pierwsza zmienna wyłączająca widziana przez aplikację.
  public var envVar: String?
  public var noticeVersionRequired: Int
  /// Plik stanu mówi „informacja pokazana” w wymaganej wersji (zapis niezależny od pęku kluczy).
  public var fileNotice: Bool
  /// Pęk kluczy już odczytany; przed odczytem nic nie jest zbierane i informacja nie jest pokazywana.
  public var vaultReady: Bool

  public init(status: TelemetryServiceStatus?, vault: TelemetrySwitchState, lockFile: Bool = false, fileOff: Bool = false,
              envVar: String? = nil, noticeVersionRequired: Int = TelemetrySchema.noticeVersion, fileNotice: Bool = false,
              vaultReady: Bool = true) {
    self.status = status; self.vault = vault; self.lockFile = lockFile; self.fileOff = fileOff
    self.envVar = envVar; self.noticeVersionRequired = noticeVersionRequired; self.fileNotice = fileNotice
    self.vaultReady = vaultReady
  }

  /// Informacja pokazana w wersji nie starszej niż wymagana: w pęku albo w pliku stanu.
  public var noticeSeen: Bool {
    TelemetryDefault.noticeSeen(vault, fileNotice: fileNotice, required: noticeVersionRequired)
  }

  /// Ktoś wyłączył w aplikacji (wpis w pęku z `enabled:false`).
  public var vaultOff: Bool { TelemetryDefault.vaultOff(vault) }
}

/// Raporty domyślnie włączone: jedna reguła dla aplikacji (zbieranie, ramka do usługi, Settings › About). Wyłączniki
/// z pliku blokady, zmiennych i usługi sprawdza dodatkowo klient; tu tylko pęk kluczy i plik stanu.
///   · wyłączone = wpis w pęku z `enabled:false` albo `enabled:false` w pliku stanu (każde z nich wystarcza);
///   · informacja pokazana = zapis w pęku albo w pliku stanu (w wersji wymaganej przez schemat);
///   · zbiera = pęk odczytany, nic nie wyłącza, informacja pokazana. Brak wpisu i wpis nieczytelny niczego nie
///     wyłączają, ale też nie zastępują zapisu o informacji.
public enum TelemetryDefault {
  public static func vaultOff(_ v: TelemetrySwitchState) -> Bool { v.record?.enabled == false }

  public static func noticeSeen(_ v: TelemetrySwitchState, fileNotice: Bool, required: Int = TelemetrySchema.noticeVersion) -> Bool {
    if fileNotice { return true }
    guard let r = v.record else { return false }
    return r.noticeShown && r.noticeVersion >= required
  }

  public static func noticeSeen(_ v: TelemetrySwitchState, _ f: TelemetryFileState, required: Int = TelemetrySchema.noticeVersion) -> Bool {
    noticeSeen(v, fileNotice: f.noticeSeen(required: required), required: required)
  }

  /// „Informacja pokazana” do ramki stanu: zapis w pęku albo w pliku (wersję porównuje usługa, jak aplikacja).
  public static func frameNoticeShown(_ v: TelemetrySwitchState, _ f: TelemetryFileState) -> Bool {
    v.record?.noticeShown == true || f.noticeShown != nil
  }

  /// Wersja informacji do ramki stanu: najnowsza z pęku i z pliku.
  public static func noticeVersion(_ v: TelemetrySwitchState, _ f: TelemetryFileState) -> Int {
    max(v.record?.noticeVersion ?? 0, f.noticeShown != nil ? f.noticeVersion ?? 0 : 0)
  }

  public static func collecting(_ v: TelemetrySwitchState, ready: Bool, _ f: TelemetryFileState,
                                required: Int = TelemetrySchema.noticeVersion) -> Bool {
    ready && !vaultOff(v) && !f.off && noticeSeen(v, f, required: required)
  }
}

public enum TelemetryAbout {
  public static func reason(_ i: TelemetryAboutInput) -> TelemetrySwitchReason {
    if i.status?.active == false { return .buildSendsNothing }
    if i.lockFile { return .lockFile }
    if let e = i.envVar ?? i.status?.envVar { return .env(e) }
    if i.vaultOff || i.fileOff { return .off }
    guard let s = i.status else { return .serviceDown }
    if s.offSeen { return .off }
    if s.remotePaused { return .paused }
    if !i.vaultReady || !i.noticeSeen { return .noticePending }
    return .on
  }
}

/// Wariant wiersza informacji: osoba aktualizująca albo instalacja bez informacji w instalatorze (agent, `--json`).
public enum TelemetryNoticeVariant: String, Equatable, Sendable {
  case update, agentInstall
}

public enum TelemetryNotice {
  /// Znacznik w pamięci aplikacji: ta instalacja zaczęła się od pierwszego uruchomienia tej aplikacji.
  public static let freshInstallKey = "telemetry.freshInstall"

  public static func markFreshInstall(_ s: FlagStorage) { s.set(true, forKey: freshInstallKey) }

  public static func variant(_ s: FlagStorage) -> TelemetryNoticeVariant {
    (s.object(forKey: freshInstallKey) as? Bool) == true ? .agentInstall : .update
  }

  /// Czy linia informacji ma stanąć: usługa potwierdziła, że budowa zbiera, nic nie wyłącza, a informacji nie
  /// pokazano w wymaganej wersji (ani w pęku, ani w pliku stanu). Także przy pustym i nieczytelnym pęku: człowiek
  /// dostaje informację z przełącznikiem pod ręką, zanim cokolwiek wyjdzie. Wyłączony przełącznik nie potrzebuje
  /// informacji (nic nie wychodzi); włącza go tylko gest w Ustawieniach, gdzie oba zdania stoją przy przełączniku.
  public static func needed(_ i: TelemetryAboutInput) -> Bool {
    guard i.status?.active == true, i.vaultReady, !i.lockFile, !i.fileOff, !i.vaultOff, i.envVar == nil,
          i.status?.envVar == nil, i.status?.offSeen != true else { return false }
    return !i.noticeSeen
  }

  /// Wiersz w „What's new” (przycisk prowadzi do Settings › About).
  public static func item() -> WhatsNewItem {
    WhatsNewItem(level: 0, title: TelemetryCopy.noticeTitle, text: TelemetryCopy.noticeText,
                 action: HubButton(TelemetryCopy.noticeButton, .telemetrySettings))
  }
}

/// Ekran z informacją o raportach („What's new”, pierwszy ekran „Get started”): zapis „informacja pokazana” powstaje
/// w chwili, gdy wiersz stanął na ekranie, i tylko raz na jedno pokazanie (do wyjścia z ekranu).
public struct TelemetryNoticeScreen: Equatable, Sendable {
  public private(set) var onScreen = false

  public init() {}

  /// Ekran zbudowany z tym wariantem wiersza; nil = wiersza na ekranie nie ma. true = wiersz właśnie stanął:
  /// zapisz „informacja pokazana” teraz (kolejne przebudowy tego samego ekranu dają false).
  @discardableResult public mutating func shown(_ variant: TelemetryNoticeVariant?) -> Bool {
    guard variant != nil, !onScreen else { return false }
    onScreen = true
    return true
  }

  /// Wyjście z ekranu: następne pokazanie wiersza znowu zapisze informację. true = wiersz stał.
  @discardableResult public mutating func leave() -> Bool {
    defer { onScreen = false }
    return onScreen
  }
}
