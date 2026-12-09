// Głos — czysta logika silników i mostu w aplikacji (D1 v2 §3.2–3.5, §7.7, §11; K0-13, K0-14, K0-22, K0-32; WP2-25 =
// WP5-11a; WP2-26 = WP5-11b). Uzupełnia `VoiceLogic.swift` (WP2-23) o to, co wykonanie w `Sources/moduleONE/Voice/`
// musi rozstrzygnąć, zanim dotknie mikrofonu, sieci albo `Speech`:
//   · `VoiceDaemonSettings.from` — `voice.backend`, `voice.appleServerConsent` z `GET /api/config` (nieudany odczyt =
//     brak zgody) i `commander.transcriptionWav` z `GET /api/capabilities` (odczyt co 60 s i po zmianie stanu demona);
//     `VoiceInfo.settingsUnread` — do pierwszego odczytu bez powodów wymyślonych z wartości domyślnych;
//   · `VoiceEnginePlan.make` — który silnik naprawdę ruszy dla `VoiceEngineKind` z `chooseEngine`; druga, niezależna
//     bramka K0-22: `sf-server` (jedyny tor, którym dźwięk opuszcza Maca) **tylko** przy zgodzie w chwili startu,
//     `sf-device` nigdy nie spada na serwer, whisper tylko pod lokalnym adresem demona, `dictation` tylko z silnikiem
//     (`DictationEngine`, macOS 26, WP2-26);
//   · `VoiceTranscription` — odpowiedź `POST /api/commander/transcribe` (`WynikTranskrypcji` z trybu Pulpit) →
//     wejście `VoiceSession`, limit próbek nagrania;
//   · `SpeechErrorClass` — błąd `SFSpeechRecognizer` (domena i kod) → wejście automatu (anulowanie, cisza, awaria);
//   · WP2-26: `DictationTranscript` — tekst nagrania z wyników `DictationTranscriber` (ostateczne dopisywane, zmienny
//     zastępowany) i `SpeechModelDownload` — pobieranie zasobu `DictationTranscriber` (`VoiceAssets`) dla wiersza Stanu.
// Bez AVFoundation i Speech (cel testów widzi tylko MOCore). Log nie powstaje tutaj (K0-32: wykonanie loguje klasy).
import Foundation

// MARK: - ustawienia z demona (K0-13, K0-14)

/// Ustawienia głosu spoza Maca, z których `VoiceBridge` buduje `BoardVoiceSettings`.
public struct VoiceDaemonSettings: Equatable, Sendable {
  public var backend: VoiceBackend
  /// `voice.appleServerConsent` (K0-13, domyślnie `false`).
  public var serverConsent: Bool
  /// Demon ma whisper-cli i model (`commander.transcriptionWav`, D1 §3.5).
  public var whisperOnDaemon: Bool

  public init(backend: VoiceBackend, serverConsent: Bool, whisperOnDaemon: Bool) {
    self.backend = backend
    self.serverConsent = serverConsent
    self.whisperOnDaemon = whisperOnDaemon
  }

  /// Wartości domyślne K0-13 (bez odczytu z demona): `auto`, bez zgody, bez whispera.
  public static let defaults = VoiceDaemonSettings(backend: .auto, serverConsent: false, whisperOnDaemon: false)

  /// Z odczytów (nil = brak odpowiedzi 200 albo nieczytelne ciało):
  ///   · `backend`: `/api/config` → `commander.voice.backend` z `/api/capabilities` (to samo ustawienie, trasa bez peer
  ///     guard) → poprzednia wartość;
  ///   · `serverConsent`: wyłącznie z `/api/config` (trasa fail-closed K0-14); bez odczytu — `false` (fail-closed jak
  ///     trasa: nieudany odczyt to brak zgody, nie zgoda z poprzedniego odczytu — inaczej zgoda cofnięta w czasie, gdy
  ///     peer guard odmawia, dalej wysyłałaby dźwięk do Apple; chwilowa odmowa `lsof` gasi tylko `sf-server`);
  ///   · `whisperOnDaemon`: `commander.transcriptionWav == true`; demon nieosiągalny = whisper niedostępny.
  public static func from(config: DaemonConfigView?, capabilities: APICapabilities?,
                          previous: VoiceDaemonSettings = .defaults) -> VoiceDaemonSettings {
    var s = previous
    if let c = config {
      s.backend = VoiceBackend(setting: c.voiceBackend)
      s.serverConsent = c.appleServerConsent == true
    } else {
      s.serverConsent = false
      if let b = capabilities?.commander?.voiceBackend { s.backend = VoiceBackend(setting: b) }
    }
    s.whisperOnDaemon = capabilities?.commander?.transcriptionWav == true
    return s
  }
}

// MARK: - przed pierwszym odczytem ustawień

extension VoiceInfo {
  /// Ustawienia demona jeszcze nieodczytane (start aplikacji, demon wstaje chwilę po niej): `VoiceInfo` z domyślnych
  /// K0-13 (bez zgody, bez whispera) dałoby powód, który odsyła właściciela do ustawienia (`server-consent-missing`,
  /// `whisper-unavailable`), choć prawdy jeszcze nie znamy — wtedy `no-engine`. Silnik bez demona (`dictation`,
  /// `sf-device`) i powody z tego Maca (`no-mic`, `mic-denied`, `speech-denied`, `model-missing`) zostają.
  public func settingsUnread() -> VoiceInfo {
    guard reason == .serverConsentMissing || reason == .whisperUnavailable else { return self }
    return VoiceInfo(backend: backend, engine: nil, reason: .noEngine)
  }
}

// MARK: - który silnik rusza (K0-22)

/// Wykonanie `VoiceEngineCommand.start` dla silnika z `chooseEngine`.
public enum VoiceEnginePlan: Equatable, Sendable {
  /// `DictationTranscriber` (macOS 26, `DictationEngine`, WP2-26).
  case dictation
  /// `SFSpeechRecognizer`; `onDevice` = `requiresOnDeviceRecognition` (false = serwer Apple, tylko za zgodą).
  case speech(onDevice: Bool)
  /// Nagranie w aplikacji, WAV do `POST /api/commander/transcribe` lokalnego demona.
  case whisperDaemon
  /// Silnik nie rusza — kod `__moVoice {state:"error"}`.
  case refused(VoiceErrorCode)

  /// Druga bramka po `VoiceInfo` (ustawienia mogły się zmienić między `__mo` a startem): `sf-server` bez zgody →
  /// `server-consent-missing`; whisper bez lokalnego adresu demona → `whisper-unavailable`; `dictation` bez silnika
  /// (`dictationReady == false`: system przed macOS 26) → `no-engine`.
  public static func make(_ kind: VoiceEngineKind, serverConsent: Bool, dictationReady: Bool,
                          localDaemon: Bool) -> VoiceEnginePlan {
    switch kind {
    case .dictation: return dictationReady ? .dictation : .refused(.noEngine)
    case .sfDevice: return .speech(onDevice: true)
    case .sfServer: return serverConsent ? .speech(onDevice: false) : .refused(.serverConsentMissing)
    case .whisper: return localDaemon ? .whisperDaemon : .refused(.whisperUnavailable)
    }
  }

  /// Dźwięk wychodzi poza Maca (tylko `speech(onDevice: false)`).
  public var leavesMac: Bool { self == .speech(onDevice: false) }
}

// MARK: - whisper w demonie (D1 §3.5, D1-04)

public enum VoiceTranscription {
  /// Ile próbek 16 kHz trzyma nagrywarka: limit silnika (`maxMs`, automat zatrzymuje nagranie) + 0,5 s zapasu na takt
  /// zegara; whisper najwyżej 30 s (demon odrzuca dłuższe PCM, `commanderPcmToWav`).
  public static func maxSamples(_ kind: VoiceEngineKind, hz: Int = DYKT_HZ) -> Int {
    let ms = min(kind.maxMs + 500, kind == .whisper ? 30_000 : Int.max)
    return ms * hz / 1000
  }

  /// Wynik `POST /api/commander/transcribe` → wejście automatu; nil = anulowane przez nas (bez zdarzenia).
  /// 503 / brak demona → `whisper-unavailable`; 422 (pusto, za krótko) → `nothing-heard`; 409 (trwa inna
  /// transkrypcja), inny kod, limit czasu → `engine-failed`. Tekst przycina `VoiceSession` (pusty = `nothing-heard`).
  public static func input(_ w: WynikTranskrypcji) -> VoiceInput? {
    switch w {
    case let .tekst(t): return .result(t)
    case .nieRozpoznano: return .failed(.nothingHeard)
    case .brakWhispera, .brakDockd: return .failed(.whisperUnavailable)
    case .zajete, .blad: return .failed(.engineFailed)
    case .anulowane: return nil
    }
  }

  /// Odpowiedź HTTP albo błąd sieci (`NSURLErrorDomain`) → wejście automatu (testy bez `URLSession`).
  public static func input(status: Int, body: Data?) -> VoiceInput? { input(wynikTranskrypcji(status: status, dane: body)) }
  public static func input(urlErrorCode: Int) -> VoiceInput? { input(wynikBleduSieci(kod: urlErrorCode)) }
}

// MARK: - błędy `SFSpeechRecognizer` (D1 §11)

/// Klasa błędu zadania rozpoznawania. HIPOTEZA (kody niepublikowane, z obserwacji `Speech` na macOS 13–15; do sondy
/// V1 właściciela): `kAFAssistantErrorDomain` 216 i `kLSRErrorDomain` 301 = zadanie anulowane, 1110 = nie wykryto mowy,
/// 203 = serwer nic nie rozpoznał; reszta (sieć, usługa lokalna) = awaria silnika.
public enum SpeechErrorClass {
  static let cancelled: Set<String> = ["kAFAssistantErrorDomain#216", "kLSRErrorDomain#301"]
  static let silence: Set<String> = ["kAFAssistantErrorDomain#1110", "kAFAssistantErrorDomain#203"]

  /// Błąd zadania → wejście automatu; nil = pominąć (anulowanie). Po „stop” (`finishing`) błąd, przed którym przyszły
  /// słowa (`lastPartial`), oddaje te słowa jako wynik — silnik je już rozpoznał, a cisza na końcu nie jest awarią.
  public static func input(domain: String, code: Int, finishing: Bool, lastPartial: String?) -> VoiceInput? {
    let key = "\(domain)#\(code)"
    if cancelled.contains(key) { return nil }
    if finishing, let p = lastPartial, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .result(p) }
    return .failed(silence.contains(key) ? .nothingHeard : .engineFailed)
  }

  /// Klasa do logu (K0-32: domena i kod, nigdy opis — `localizedDescription` może nieść fragment nagrania).
  public static func logClass(domain: String, code: Int) -> String {
    let short = domain.hasPrefix("kAFAssistant") ? "af" : domain.hasPrefix("kLSR") ? "lsr" : "inne"
    return "\(short)#\(code)"
  }
}

// MARK: - `DictationTranscriber` (macOS 26, D1 §3.3; WP2-26)

/// Tekst jednego nagrania z `DictationTranscriber.results` (preset `progressiveLongDictation`: wyniki zmienne
/// „volatile” i ostateczne kolejnych odcinków). Wynik ostateczny dopisywany do tekstu, wynik zmienny zastępuje
/// poprzedni zmienny (dotyczy tego samego, jeszcze nieustalonego odcinka) i znika przy ostatecznym. Odcinki niosą
/// własne odstępy, więc sklejanie bez separatora (jak przykład Apple); brzegi przycina `VoiceSession`.
public struct DictationTranscript: Equatable, Sendable {
  public private(set) var finalized = ""
  public private(set) var volatile = ""

  public init() {}

  public mutating func add(_ text: String, isFinal: Bool) {
    if isFinal {
      finalized += text
      volatile = ""
    } else {
      volatile = text
    }
  }

  /// Słowa do tej pory (`partial`) i wynik po „stop” (zmienny ogon, którego silnik nie zdążył ustalić, też jest tekstem).
  public var text: String { finalized + volatile }
}

/// Pobieranie zasobu `DictationTranscriber` dla języka (`VoiceAssets.install`, D1 §3.3): wymaga sieci, przerwane =
/// ponowne pobranie od początku (`AssetInventory` nie wznawia, H-D1-12).
public enum SpeechModelDownload: Equatable, Sendable {
  case idle
  /// W toku; `fraction` 0…1 z `AssetInstallationRequest.progress`.
  case running(fraction: Double)
  /// Ostatnia próba nie wyszła (klasa błędu w logu); „Pobierz” wolno ponowić.
  case failed

  /// Procent do wiersza Stanu (0…100, w dół; poza zakresem i NaN — przycięte).
  public var percent: Int? {
    guard case let .running(f) = self else { return nil }
    return f.isFinite ? Int((min(1, max(0, f)) * 100).rounded(.down)) : 0
  }
}
