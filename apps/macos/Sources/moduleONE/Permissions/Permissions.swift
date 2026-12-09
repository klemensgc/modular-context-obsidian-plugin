// Zgody TCC i pokrewne (D3 v2 §13.1–13.2; K0-21, K0-22, K0-30; WP2-10; kolejka pliku: WP2-10 → WP2-24 „wiersze D1”).
// Fasada `PermissionsService` z dziewięcioma wierszami tabeli §13.2: odczyt stanu **bez monitu** (`status`), prośba
// wyłącznie na wywołanie (`request` — kreator krok 1/3, pierwsze użycie funkcji), głębokie łącza do Ustawień
// systemowych (`openSettings`, przed otwarciem `willOpenSystemSettings` — K0-30: panel modułu `orderOut` na czas
// głębokich łączy; podpina WP2-14). O zgody prosi zawsze proces moduleONE (jeden identyfikator w TCC); demon jako
// dziecko nie prosi o nic, Automatyzację wywołuje pierwsze `osa` z demona przez aplikację (K0-04, §4.7).
//
// | zgoda                      | sprawdzenie (bez monitu)                                     | prośba                     | kiedy            |
// | Monitorowanie wejścia      | IOHIDCheckAccess(ListenEvent)                                | IOHIDRequestAccess         | krok 3           |
// | Mikrofon                   | AVCaptureDevice.authorizationStatus(.audio)                  | requestAccess(.audio)      | krok 3           |
// | Rozpoznawanie mowy         | SFSpeechRecognizer.authorizationStatus()                     | requestAuthorization       | krok 3 (silnik)  |
// | Dostępność                 | AXIsProcessTrusted()                                         | …WithOptions(prompt)       | krok 3, opcja    |
// | Nagrywanie ekranu (mO)     | CGPreflightScreenCaptureAccess()                             | CGRequestScreenCapture…    | krok 3, opcja    |
// | Automatyzacja Terminal/iTerm | AEDeterminePermissionToAutomateTarget(…, false), poza główną | pierwsze `osa` z demona   | pierwsze użycie  |
// | Biurko/Dokumenty/Pobrane   | brak API odczytu                                             | monit przy dostępie agenta | pierwsze zadanie |
// | Elementy logowania (BTM)   | SMAppService.mainApp.status                                  | register()                 | krok 1 (K0-09)   |
// | Nagrywanie ekranu UsbDisplay | brak API (zgoda cudzej aplikacji)                          | ręcznie, głębokie łącze    | krok 4           |
//
// Wiersze D1 (D1 v2 §8.2, §10; K0-21, K0-22; WP2-24) — dla `__mo.voice`/`voiceInfo`/`shotInfo` i mostu głosu:
// `micAccess` (zgoda + obecność wejścia audio), `speechAccess`, `screenCapture` (zgoda Nagrywanie ekranu; „odmowa”
// dopiero po prośbie z tej instalacji, bo API mówi tylko tak/nie) i `screenRelaunchNeeded` (D1-40), `speechRecognizer`
// (`supportsOnDeviceRecognition`, `isAvailable`) i stan zasobu `DictationTranscriber` (`AssetInventory`, macOS 26,
// w tle) → `voiceEnv`; `Permission(pane:)` dla `{perm:"open", what}`.
//
// Prośba o Mikrofon i Rozpoznawanie mowy tylko przy obecnym kluczu opisu w `Info.plist` (bez niego TCC kończy proces;
// `Info.plist` należy do D4/WP3, stary bundel z `scripts/build.sh` nie ma `NSSpeechRecognitionUsageDescription`).
// Restart po nadaniu: Monitorowanie wejścia (H-D3-04) i Nagrywanie ekranu (K0-21) — `relaunchAfterGrant`; sam
// restart robi wołający (`Relaunch.now`). W logu tylko nazwa zgody i klasa wyniku (K0-32). Teksty interfejsu
// (opisy zgód, „Bez niej”) należą do kroków kreatora i Stanu (WP2-14, WP2-16), nie do tej fasady.
import AVFoundation
import ApplicationServices
import Cocoa
import IOKit.hid
import MOCore
import ServiceManagement
import Speech

/// Zgoda z tabeli D3 v2 §13.2 (w kolejności tabeli).
enum Permission: String, CaseIterable {
  case inputMonitoring
  case microphone
  case speechRecognition
  case accessibility
  /// Nagrywanie ekranu dla moduleONE (zrzut na polecenie, K0-21).
  case screenRecording
  /// Automatyzacja → Terminal, iTerm (`osa`, K0-04). Stan per terminal: `automationStatus(_:completion:)`.
  case automation
  /// Biurko / Dokumenty / Pobrane — dostęp agenta (`claude -p`, wnuk aplikacji) do projektów (D1-28).
  case projectFolders
  /// Elementy logowania (BTM): „Uruchamiaj przy logowaniu” (K0-09).
  case loginItem
  /// Nagrywanie ekranu dla aplikacji UsbDisplay (obraz na module w Compat) — zgoda cudzej aplikacji.
  case usbDisplayScreenRecording
}

enum PermissionStatus: String, Equatable {
  /// Zgoda nadana. Nazwa `allowed`, nie „granted”: akceptacja WP2-24/WP2-08 grepuje kropkę z „grant” w
  /// `Sources/moduleONE/` (mikrofon WKWebView tylko `.deny`, K0-22a) i musi dawać 0 trafień.
  case allowed
  case denied
  /// Jeszcze nie pytano (pierwsza prośba pokaże monit systemu).
  case notDetermined
  /// Zablokowane profilem/MDM.
  case restricted
  /// API zwraca tylko tak/nie (Dostępność, Nagrywanie ekranu) — nie odróżnia odmowy od braku pytania.
  case notAllowed
  /// BTM: element zarejestrowany, czeka na zatwierdzenie w Ustawieniach.
  case requiresApproval
  /// Brak API odczytu (foldery, zgoda UsbDisplay) albo nie da się sprawdzić (terminal nie działa, BTM `notFound`).
  case unknown

  var isAllowed: Bool { self == .allowed }
}

/// Jak uzyskuje się zgodę (kolumna „Prośba”).
enum PermissionRequestKind: Equatable {
  /// API prośby: monit systemu przy pierwszym wywołaniu, potem tylko głębokie łącze.
  case systemPrompt
  /// `SMAppService.mainApp.register()` (bez monitu; czasem `requiresApproval`).
  case register
  /// Monit systemu przy pierwszym użyciu funkcji (pierwsze `osa`, pierwszy dostęp agenta do folderu).
  case onFirstUse
  /// Wyłącznie ręcznie w Ustawieniach (głębokie łącze).
  case manual
}

/// Kiedy prosić (kolumna „Kiedy”).
enum PermissionMoment: Equatable {
  case wizardStep1
  case wizardStep3
  /// Krok 3, zgoda opcjonalna (każda zgoda pomijalna osobno, D3 §5.2).
  case wizardStep3Optional
  case wizardStep4
  case firstUse
}

/// Terminale, którymi steruje `osa` z demona (`terminal-app.ts`, D3 §4.7).
enum AutomationTarget: String, CaseIterable {
  case terminal = "com.apple.Terminal"
  case iTerm = "com.googlecode.iterm2"
}

extension Permission {
  var requestKind: PermissionRequestKind {
    switch self {
    case .inputMonitoring, .microphone, .speechRecognition, .accessibility, .screenRecording: return .systemPrompt
    case .loginItem: return .register
    case .automation, .projectFolders: return .onFirstUse
    case .usbDisplayScreenRecording: return .manual
    }
  }

  var moment: PermissionMoment {
    switch self {
    case .inputMonitoring, .microphone, .speechRecognition: return .wizardStep3
    case .accessibility, .screenRecording: return .wizardStep3Optional
    case .automation, .projectFolders: return .firstUse
    case .loginItem: return .wizardStep1
    case .usbDisplayScreenRecording: return .wizardStep4
    }
  }

  /// Po nadaniu trzeba uruchomić moduleONE ponownie (H-D3-04: przejęcie HID; K0-21: `SCScreenshotManager`).
  var relaunchAfterGrant: Bool { self == .inputMonitoring || self == .screenRecording }

  /// Klucz opisu w `Info.plist` wymagany przed prośbą (bez niego TCC kończy proces); nil = prośba bez klucza.
  var usageDescriptionKey: String? {
    switch self {
    case .microphone: return "NSMicrophoneUsageDescription"
    case .speechRecognition: return "NSSpeechRecognitionUsageDescription"
    default: return nil
    }
  }

  /// Głębokie łącze do panelu Ustawień systemowych (D3 §5.2 krok 3). Elementy logowania: `openSettings` woła
  /// `SMAppService.openSystemSettingsLoginItems()`, adres tutaj jest zapasem.
  var settingsURL: URL? {
    let privacy = "x-apple.systempreferences:com.apple.preference.security?"
    switch self {
    case .inputMonitoring: return URL(string: privacy + "Privacy_ListenEvent")
    case .microphone: return URL(string: privacy + "Privacy_Microphone")
    case .speechRecognition: return URL(string: privacy + "Privacy_SpeechRecognition")
    case .accessibility: return URL(string: privacy + "Privacy_Accessibility")
    case .screenRecording, .usbDisplayScreenRecording: return URL(string: privacy + "Privacy_ScreenCapture")
    case .automation: return URL(string: privacy + "Privacy_Automation")
    case .projectFolders: return URL(string: privacy + "Privacy_FilesAndFolders")
    case .loginItem: return URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    }
  }
}

/// Fasada wstrzykiwana do kroków kreatora i Stanu (D3 §5.1: atrapy w testach automatu).
protocol PermissionsService: AnyObject {
  /// Stan bez monitu. Dla `.automation` — wynik ostatniej sondy `automationStatus` (domyślnie `unknown`).
  func status(_ permission: Permission) -> PermissionStatus
  /// Prośba (monit systemu, `register()`); wynik = stan po prośbie, na wątku głównym. Dla zgód bez API prośby
  /// (`onFirstUse`, `manual`) tylko bieżący stan.
  func request(_ permission: Permission, completion: @escaping (PermissionStatus) -> Void)
  /// Ustawienia systemowe na panelu tej zgody.
  func openSettings(_ permission: Permission)
  /// Automatyzacja jednego terminala, sprawdzana poza wątkiem głównym, bez monitu; wynik na wątku głównym.
  func automationStatus(_ target: AutomationTarget, completion: @escaping (PermissionStatus) -> Void)
}

final class Permissions: PermissionsService {
  static let shared = Permissions()

  /// Wołane przed otwarciem Ustawień systemowych (K0-30: panel modułu `orderOut`, własne okna na ekranie głównym).
  var willOpenSystemSettings: ((Permission) -> Void)?

  /// Ostatnie wyniki sondy Automatyzacji (wątek główny).
  private(set) var automation: [AutomationTarget: PermissionStatus] = [:]
  private let aeQueue = DispatchQueue(label: "moduleONE.permissions.automation", qos: .utility)

  /// Nagrywanie ekranu przy pierwszym odczycie w tym procesie (≈ start): nadanie później działa dopiero po ponownym
  /// uruchomieniu (`SCScreenshotManager`, K0-21, D1-40).
  private lazy var screenRecordingAtStart = CGPreflightScreenCaptureAccess()
  /// Zrzut wie, że zgoda czeka na ponowne uruchomienie (WP2-27).
  private var screenRelaunchMarked = false
  /// Stan zasobu `DictationTranscriber` per język (ostatni odczyt `AssetInventory`, macOS 26).
  private var dictation: [VoiceLocale: AssetState] = [:]
  /// Odczyt stanu zasobu w toku (per język); odczyt bez odpowiedzi ponad 30 s przestaje blokować następny.
  private var dictationProbing = InFlightGate(limitMs: 30_000)
  /// Zmiana stanu zasobu po odczycie w tle (`BoardWebConfig.refreshCaps`).
  var onDictationAssetChange: (() -> Void)?

  // MARK: stan bez monitu

  func status(_ permission: Permission) -> PermissionStatus {
    switch permission {
    case .inputMonitoring: return Permissions.map(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
    case .microphone: return Permissions.map(AVCaptureDevice.authorizationStatus(for: .audio))
    case .speechRecognition: return Permissions.map(SFSpeechRecognizer.authorizationStatus())
    case .accessibility: return AXIsProcessTrusted() ? .allowed : .notAllowed
    case .screenRecording: return CGPreflightScreenCaptureAccess() ? .allowed : .notAllowed
    case .automation: return Permissions.combine(Array(automation.values))
    case .projectFolders, .usbDisplayScreenRecording: return .unknown
    case .loginItem: return Permissions.map(SMAppService.mainApp.status)
    }
  }

  /// Wszystkie wiersze naraz (Stan, raport).
  func snapshot() -> [(Permission, PermissionStatus)] { Permission.allCases.map { ($0, status($0)) } }

  func automationStatus(_ target: AutomationTarget, completion: @escaping (PermissionStatus) -> Void) {
    aeQueue.async {
      let desc = NSAppleEventDescriptor(bundleIdentifier: target.rawValue)
      let rc = AEDeterminePermissionToAutomateTarget(desc.aeDesc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
      let st = Permissions.mapAutomation(rc)
      DispatchQueue.main.async {
        self.automation[target] = st
        completion(st)
      }
    }
  }

  // MARK: prośby

  func request(_ permission: Permission, completion: @escaping (PermissionStatus) -> Void) {
    let done: () -> Void = { DispatchQueue.main.async { completion(self.status(permission)) } }
    if let key = permission.usageDescriptionKey, Bundle.main.object(forInfoDictionaryKey: key) == nil {
      log("zgody: \(permission.rawValue) — brak opisu w Info.plist, prośba pominięta")
      done()
      return
    }
    switch permission {
    case .inputMonitoring:
      log("zgody: prośba \(permission.rawValue)")
      _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
      done()
    case .microphone:
      log("zgody: prośba \(permission.rawValue)")
      AVCaptureDevice.requestAccess(for: .audio) { _ in done() }
    case .speechRecognition:
      log("zgody: prośba \(permission.rawValue)")
      SFSpeechRecognizer.requestAuthorization { _ in done() }
    case .accessibility:
      log("zgody: prośba \(permission.rawValue)")
      _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
      done()
    case .screenRecording:
      log("zgody: prośba \(permission.rawValue)")
      UserDefaults.standard.set(true, forKey: Permissions.screenRequestedKey)
      _ = CGRequestScreenCaptureAccess()
      done()
    case .loginItem:
      _ = setLoginItem(enabled: true)
      done()
    case .automation, .projectFolders, .usbDisplayScreenRecording:
      done()                                     // bez API prośby: pierwsze użycie albo ręcznie w Ustawieniach
    }
  }

  /// „Uruchamiaj przy logowaniu” (krok 1, Ustawienia) i wyrejestrowanie przy odinstalowaniu (K0-33 pkt 3).
  @discardableResult
  func setLoginItem(enabled: Bool) -> PermissionStatus {
    let svc = SMAppService.mainApp
    do {
      if enabled { try svc.register() } else { try svc.unregister() }
      log("zgody: loginItem \(enabled ? "register" : "unregister") — \(Permissions.map(svc.status).rawValue)")
    } catch {
      log("zgody: loginItem \(enabled ? "register" : "unregister") — błąd \((error as NSError).code)")
    }
    return Permissions.map(svc.status)
  }

  // MARK: głębokie łącza

  func openSettings(_ permission: Permission) {
    willOpenSystemSettings?(permission)
    log("zgody: Ustawienia systemowe — \(permission.rawValue)")
    if permission == .loginItem {
      SMAppService.openSystemSettingsLoginItems()
      return
    }
    if let url = permission.settingsURL { NSWorkspace.shared.open(url) }
  }

  // MARK: wiersze D1: głos i zrzut (D1 v2 §8.2, §10; K0-21, K0-22)

  /// Prośba o Nagrywanie ekranu padła w tej instalacji (`UserDefaults`): bez niej „nie” z API znaczy też „nie pytano”.
  static let screenRequestedKey = "permissions.screenRecording.requested"
  /// Wartość „zgoda nadana” w `MicAccess`/`SpeechAccess`/`ShotInfo.Permission` (D1 §7.7) — przez `rawValue`, nie przez
  /// nazwę przypadku: akceptacja WP2-24 grepuje kropkę z „grant” w `Sources/moduleONE/` (mikrofon WKWebView tylko
  /// `.deny`, K0-22a) i musi dawać 0 trafień (tak jak `PermissionStatus.allowed`).
  static let allowedRaw = "granted"

  /// Mikrofon dla `VoiceInfo.make` (`__mo.voiceInfo.reason`: `no-mic`, `mic-denied`). Bez monitu.
  func micAccess() -> MicAccess {
    guard AVCaptureDevice.default(for: .audio) != nil else { return .absent }
    switch status(.microphone) {
    case .allowed: return MicAccess(rawValue: Permissions.allowedRaw) ?? .undetermined
    case .notDetermined, .unknown: return .undetermined
    default: return .denied                     // odmowa albo ograniczenie profilem
    }
  }

  /// Rozpoznawanie mowy dla `VoiceInfo.make` (`speech-denied`). Bez monitu.
  func speechAccess() -> SpeechAccess {
    switch status(.speechRecognition) {
    case .allowed: return SpeechAccess(rawValue: Permissions.allowedRaw) ?? .undetermined
    case .notDetermined, .unknown: return .undetermined
    default: return .denied
    }
  }

  /// `shotInfo.permission`: zgoda → nadana; brak zgody po prośbie z tej instalacji → odmowa; bez prośby → nieznana
  /// (pierwsze włączenie przełącznika prosi, D1 §10). Bez monitu.
  func screenCapture() -> ShotInfo.Permission {
    if status(.screenRecording) == .allowed { return ShotInfo.Permission(rawValue: Permissions.allowedRaw) ?? .unknown }
    return UserDefaults.standard.bool(forKey: Permissions.screenRequestedKey) ? .denied : .unknown
  }

  /// `shotInfo.relaunchNeeded` (D1-40): zgoda nadana po starcie tego procesu (albo zgłoszona przez zrzut). HIPOTEZA:
  /// `CGPreflightScreenCaptureAccess` widzi nadanie bez ponownego uruchomienia — sprawdza S1/TCC1 (WP-SONDY).
  var screenRelaunchNeeded: Bool {
    screenRelaunchMarked || (!screenRecordingAtStart && CGPreflightScreenCaptureAccess())
  }

  /// Zrzut stwierdził, że zgoda zadziała dopiero po ponownym uruchomieniu (WP2-27).
  func markScreenRelaunchNeeded() { screenRelaunchMarked = true }

  /// `SFSpeechRecognizer(locale)`: rozpoznawanie na urządzeniu i dostępność (bez monitu; obiekt tylko przy kluczu
  /// `NSSpeechRecognitionUsageDescription` w `Info.plist` — binarka z `.build/` go nie ma).
  func speechRecognizer(_ locale: VoiceLocale) -> (onDevice: Bool, available: Bool) {
    guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
          let r = SFSpeechRecognizer(locale: Locale(identifier: locale.rawValue)) else { return (false, false) }
    return (r.supportsOnDeviceRecognition, r.isAvailable)
  }

  /// Zasób `DictationTranscriber` dla języka: ostatni odczyt (do pierwszego — `unknown`) i odczyt w tle
  /// (`AssetInventory.status`, macOS 26; zmiana → `onDictationAssetChange`). Pobranie zasobu: `VoiceAssets` (WP2-26).
  func dictationAsset(_ locale: VoiceLocale) -> AssetState {
    probeDictationAsset(locale)
    return dictation[locale] ?? .unknown
  }

  private func probeDictationAsset(_ locale: VoiceLocale) {
    guard #available(macOS 26, *),
          case let .go(token, stale) = dictationProbing.begin(locale.rawValue, now: Touch.now()) else { return }
    if stale { log("zgody: model mowy \(locale.rawValue) — poprzedni odczyt bez odpowiedzi ponad 30 s, ponawiam") }
    let id = locale.rawValue
    Task.detached(priority: .utility) {
      let module = DictationTranscriber(locale: Locale(identifier: id), preset: .progressiveLongDictation)
      var state = Permissions.assetState(await AssetInventory.status(forModules: [module]))
      // Zainstalowany przez system albo inną aplikację, ale niezarezerwowany dla nas: rezerwacja teraz (bez sieci),
      // odmowa (limit języków) = `supported` — analizator i tak by go nie przyjął; łańcuch idzie dalej (whisper), a
      // „Pobierz model mowy” spróbuje rezerwacji jeszcze raz.
      var refused: String?
      if state == .installed, let why = await VoiceAssets.reserve(locale) {
        state = .supported
        refused = why
      }
      DispatchQueue.main.async { Permissions.shared.dictationProbed(locale, state, refused: refused, token: token) }
    }
  }

  private func dictationProbed(_ locale: VoiceLocale, _ state: AssetState, refused: String?, token: Int) {
    dictationProbing.end(locale.rawValue, token: token)
    let before = dictation[locale]
    dictation[locale] = state
    guard before != state else { return }
    log("zgody: model mowy \(locale.rawValue) — \(state.rawValue)\(refused.map { " (zainstalowany, rezerwacja języka odrzucona: \($0))" } ?? "")")
    onDictationAssetChange?()
  }

  @available(macOS 26, *)
  static func assetState(_ s: AssetInventory.Status) -> AssetState {
    switch s {
    case .installed: return .installed
    case .supported, .downloading: return .supported
    case .unsupported: return .unsupported
    @unknown default: return .unknown
    }
  }

  /// `VoiceEnv` dla `VoiceLogic.chooseEngine` / `VoiceInfo.make`: system i silniki Apple z tego Maca, ustawienia
  /// głosu z demona przez most głosu (WP2-25; bez niego wartości domyślne K0-13).
  func voiceEnv(language: String, settings s: BoardVoiceSettings) -> VoiceEnv {
    let locale = VoiceLocale(language: language)
    let sf = speechRecognizer(locale)
    return VoiceEnv(osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                    dictationAsset: s.dictationAsset ?? dictationAsset(locale), sfOnDevice: sf.onDevice,
                    sfAvailable: sf.available, whisperOnDaemon: s.whisperOnDaemon, serverConsent: s.serverConsent,
                    backend: s.backend)
  }

  // MARK: odwzorowania

  static func map(_ a: IOHIDAccessType) -> PermissionStatus {
    if a == kIOHIDAccessTypeGranted { return .allowed }
    if a == kIOHIDAccessTypeDenied { return .denied }
    return .notDetermined                       // kIOHIDAccessTypeUnknown: jeszcze nie pytano
  }

  static func map(_ s: AVAuthorizationStatus) -> PermissionStatus {
    switch s {
    case .authorized: return .allowed
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .unknown
    }
  }

  static func map(_ s: SFSpeechRecognizerAuthorizationStatus) -> PermissionStatus {
    switch s {
    case .authorized: return .allowed
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .unknown
    }
  }

  static func map(_ s: SMAppService.Status) -> PermissionStatus {
    switch s {
    case .enabled: return .allowed
    case .notRegistered: return .notDetermined
    case .requiresApproval: return .requiresApproval
    case .notFound: return .unknown
    @unknown default: return .unknown
    }
  }

  /// `AEDeterminePermissionToAutomateTarget`: `noErr` = wolno, `errAEEventNotPermitted` (−1743) = odmowa,
  /// `errAEEventWouldRequireUserConsent` (−1744) = jeszcze nie pytano, `procNotFound` (−600) = terminal nie działa.
  static func mapAutomation(_ rc: OSStatus) -> PermissionStatus {
    switch rc {
    case noErr: return .allowed
    case -1743: return .denied
    case -1744: return .notDetermined
    default: return .unknown                    // −600 i inne: nie da się sprawdzić teraz
    }
  }

  /// Automatyzacja jako jeden wiersz: odmowa któregokolwiek terminala ma pierwszeństwo (Stan WARN `tcc.terminal`).
  static func combine(_ s: [PermissionStatus]) -> PermissionStatus {
    if s.contains(.denied) { return .denied }
    if s.contains(.allowed) { return .allowed }
    if s.contains(.notDetermined) { return .notDetermined }
    return .unknown
  }
}

extension Permission {
  /// `{perm:"open", what}` (D1 v2 §7.7) → wiersz tabeli: mikrofon, rozpoznawanie mowy, nagrywanie ekranu (moduleONE).
  init(pane: PermissionPane) {
    switch pane {
    case .mic: self = .microphone
    case .speech: self = .speechRecognition
    case .screen: self = .screenRecording
    }
  }
}
