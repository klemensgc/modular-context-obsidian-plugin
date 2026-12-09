// Głos — czysta logika (D1 v2 §3.2–3.3, §7.7, §9.2, §11; D3 v2 §5.2 krok 3, §13.4; K0-13, K0-22, K0-22a, K0-29c;
// WP2-23 = WP5-9). Bez AppKit, AVFoundation i Speech: nagrywanie (`Recorder`), silniki (`DictationEngine`, `SFEngine`,
// `WhisperDaemonEngine`) i most (`VoiceBridge`) są w celu aplikacji (WP2-25/26) i tylko wykonują to, co tu postanowiono:
//   · `VoiceLogic.chooseEngine` — wybór silnika z `voice.backend` × dostępność × `voice.appleServerConsent` (K0-22,
//     dosłownie szkic D1 §3.2; dźwięk opuszcza Maca wyłącznie przez `sf-server`, a ten tylko przy zgodzie);
//   · `VoiceInfo` — pola `__mo.voice` / `__mo.voiceInfo` (D1 §7.7) z wyboru, zgody Mikrofon i Rozpoznawanie mowy;
//   · `VoiceCapability.describe` — **jedno źródło** tekstów kroku 3 kreatora (WP2.md „Do poprawy” pkt 9);
//   · `VoiceSession` — automat jednego nagrania na aplikację (D1 §3.3) z kontraktem zdarzeń host → strona K0-29c:
//     `state:"busy"` = aplikacja kończy nagranie / rozpoznaje, `error:"busy"` = mikrofon zajęty w drugim widoku,
//     `error:"disconnected"` = moduł odłączony podczas nagrania (wysyłane do okna Maca);
//   · `VoiceHostEvent` — zdarzenie `window.__moVoice(e)` z kodowaniem do literału JS i ścisłym odczytem.
// Log wyłącznie klasami (K0-32): `voice.start engine=…`, `voice.error <kod>` — nigdy tekst ani dźwięk.
import Foundation

// MARK: - ustawienia (K0-13)

/// `voice.backend` (K0-13). Domyślnie `auto`.
public enum VoiceBackend: String, Sendable, CaseIterable {
  case auto
  case speechDevice = "speech-device"
  case speechServer = "speech-server"
  case whisper
  case off

  /// Wartość z `GET /api/config` (`voice.backend`). Brak albo nieznana wartość → `auto` (domyślna K0-13; demon waliduje
  /// zapis, więc nieznana wartość to nowsza wersja — `auto` i tak nie wysyła dźwięku bez zgody).
  public init(setting: Any?) {
    self = (setting as? String).flatMap(VoiceBackend.init(rawValue:)) ?? .auto
  }
}

/// Silnik rozpoznawania (D1 §3.2; nazwy = `voiceInfo.engine`, D1 §7.7).
public enum VoiceEngineKind: String, Sendable, CaseIterable {
  /// macOS 26: SpeechAnalyzer + `DictationTranscriber` na urządzeniu (zasób przez `AssetInventory`).
  case dictation
  /// `SFSpeechRecognizer` z `requiresOnDeviceRecognition`.
  case sfDevice = "sf-device"
  /// `SFSpeechRecognizer` przez serwer Apple — **jedyny** silnik, z którym dźwięk opuszcza Maca (tylko za zgodą).
  case sfServer = "sf-server"
  /// Nagranie w aplikacji, WAV do `POST /api/commander/transcribe` (D1-04).
  case whisper

  /// Limit nagrania (D1-05): 60 s dla silników Apple, 29 s dla whispera (demon przyjmuje ≤30 s).
  public var maxMs: Int { self == .whisper ? 29_000 : 60_000 }
  /// Wyniki w trakcie mówienia (H-D1-13); whisper ich nie daje.
  public var partialResults: Bool { self != .whisper }
  /// Dźwięk wychodzi poza Maca.
  public var leavesMac: Bool { self == .sfServer }
  /// Najdłuższe czekanie na tekst po „stop” (D1 §3.3: serwer Apple 20 s → `engine-failed`; pozostałe — jak strona,
  /// `VOICE_FINISH_MS` 2 min w `dock-page.ts`, żeby zawieszony silnik nie blokował mikrofonu na zawsze).
  public var finishLimitMs: Double { self == .sfServer ? 20_000 : 120_000 }
}

/// Stan zasobu `DictationTranscriber` dla języka (`AssetInventory.status`).
public enum AssetState: String, Sendable, CaseIterable {
  case installed, supported, unsupported, unknown
}

/// Powód braku głosu (`voiceInfo.reason`, D1 §7.7; te same wartości co `VOICE_REASONS` w `dock-page.ts`).
public enum VoiceReason: String, Sendable, CaseIterable {
  case noMic = "no-mic"
  case micDenied = "mic-denied"
  case speechDenied = "speech-denied"
  case modelMissing = "model-missing"
  case serverConsentMissing = "server-consent-missing"
  case whisperUnavailable = "whisper-unavailable"
  case off
  case noEngine = "no-engine"
}

/// Stan systemu i ustawień, z którego wynika silnik (D1 §3.2).
public struct VoiceEnv: Equatable, Sendable {
  /// `ProcessInfo.operatingSystemVersion.majorVersion`.
  public var osMajor: Int
  /// Zasób `DictationTranscriber` dla języka (tylko macOS 26+).
  public var dictationAsset: AssetState
  /// `SFSpeechRecognizer(locale).supportsOnDeviceRecognition`.
  public var sfOnDevice: Bool
  /// `SFSpeechRecognizer(locale)?.isAvailable`.
  public var sfAvailable: Bool
  /// Demon ma whisper-cli i model (`commander.transcriptionWav`, D1 §3.5).
  public var whisperOnDaemon: Bool
  /// `voice.appleServerConsent` (K0-13, domyślnie `false`).
  public var serverConsent: Bool
  /// `voice.backend` (K0-13).
  public var backend: VoiceBackend

  public init(osMajor: Int, dictationAsset: AssetState, sfOnDevice: Bool, sfAvailable: Bool, whisperOnDaemon: Bool,
              serverConsent: Bool, backend: VoiceBackend) {
    self.osMajor = osMajor
    self.dictationAsset = dictationAsset
    self.sfOnDevice = sfOnDevice
    self.sfAvailable = sfAvailable
    self.whisperOnDaemon = whisperOnDaemon
    self.serverConsent = serverConsent
    self.backend = backend
  }
}

/// Wynik wyboru: silnik albo powód jego braku (dokładnie jedno z dwóch).
public struct VoiceChoice: Equatable, Sendable {
  public let engine: VoiceEngineKind?
  public let reason: VoiceReason?

  public init(engine: VoiceEngineKind?, reason: VoiceReason?) {
    self.engine = engine
    self.reason = reason
  }

  static func use(_ e: VoiceEngineKind) -> VoiceChoice { VoiceChoice(engine: e, reason: nil) }
  static func none(_ r: VoiceReason) -> VoiceChoice { VoiceChoice(engine: nil, reason: r) }
}

public enum VoiceLogic {
  /// Wybór silnika (K0-22; szkic D1 v2 §3.2 dosłownie). Przy `auto`: `DictationTranscriber` (macOS 26, zasób
  /// zainstalowany) → SF na urządzeniu → serwer Apple **tylko** przy zgodzie → whisper → brak (sam tekst). Wartość jawna
  /// ogranicza łańcuch do jednego członu; niedziałający silnik = powód, nigdy cichy przeskok poza łańcuch.
  public static func chooseEngine(_ e: VoiceEnv) -> VoiceChoice {
    func device() -> VoiceEngineKind? {
      if e.osMajor >= 26 && e.dictationAsset == .installed { return .dictation }
      return e.sfOnDevice ? .sfDevice : nil
    }
    let server: VoiceEngineKind? = (e.serverConsent && e.sfAvailable) ? .sfServer : nil
    let downloadable = e.osMajor >= 26 && e.dictationAsset == .supported
    switch e.backend {
    case .off:
      return .none(.off)
    case .whisper:
      return e.whisperOnDaemon ? .use(.whisper) : .none(.whisperUnavailable)
    case .speechDevice:
      if let d = device() { return .use(d) }
      return .none(downloadable ? .modelMissing : .noEngine)
    case .speechServer:
      if let s = server { return .use(s) }
      return .none(e.serverConsent ? .noEngine : .serverConsentMissing)
    case .auto:
      if let d = device() { return .use(d) }
      if let s = server { return .use(s) }
      if e.whisperOnDaemon { return .use(.whisper) }
      if downloadable { return .none(.modelMissing) }
      return .none(e.sfAvailable && !e.serverConsent ? .serverConsentMissing : .noEngine)
    }
  }

  /// `voice.appleServerConsent` z `GET /api/config`: wyłącznie JSON `true` (liczba 1 czy napis „true” to brak zgody).
  public static func serverConsent(setting: Any?) -> Bool {
    BridgeMessage.strictBool(setting) == true
  }

  /// Hipoteza H-D1-15 (niesprawdzona): SpeechAnalyzer/`DictationTranscriber` nie wymaga zgody Rozpoznawanie mowy —
  /// odmowa tej zgody wyłącza tylko silniki SF. Jeśli sonda pokaże inaczej, zmienia się wyłącznie ta stała.
  public static let dictationNeedsSpeechAccess = false

  // MARK: słownik kontekstowy (D1-06, D1 §7.7)

  /// Najwięcej haseł słownika.
  public static let contextMaxItems = 100
  /// Najdłuższe hasło w jednostkach UTF-16 (jak `.slice(0, 64)` strony).
  public static let contextMaxUnits = 64

  /// `context` z `{voice:"start"}` po stronie hosta — te same reguły co `voiceContext()` w `dock-page.ts`: tylko napisy,
  /// białe znaki zwinięte do jednej spacji, obcięte brzegi, najwyżej 64 jednostki UTF-16 (bez rozcinania pary
  /// zastępczej), puste pominięte, bez powtórzeń, najwyżej 100 haseł. Brak / `null` → `[]`; inny typ niż tablica → nil.
  public static func context(_ raw: Any?) -> [String]? {
    guard let raw = raw, !(raw is NSNull) else { return [] }
    guard let list = raw as? [Any] else { return nil }
    var out: [String] = []
    var seen = Set<String>()
    for item in list {
      guard out.count < contextMaxItems else { break }
      guard let s = item as? String else { continue }
      let cut = trimmed(prefixUTF16(collapsed(s), contextMaxUnits))
      if !cut.isEmpty, seen.insert(cut).inserted { out.append(cut) }
    }
    return out
  }

  private static func isSpace(_ u: Unicode.Scalar) -> Bool { u.properties.isWhitespace || u == "\u{FEFF}" }

  private static func collapsed(_ s: String) -> String {
    var out = String.UnicodeScalarView()
    var inSpace = false
    for u in s.unicodeScalars {
      if isSpace(u) {
        if !inSpace { out.append(" ") }
        inSpace = true
      } else {
        out.append(u)
        inSpace = false
      }
    }
    return trimmed(String(out))
  }

  private static func trimmed(_ s: String) -> String {
    let u = Array(s.unicodeScalars)
    guard let a = u.firstIndex(where: { !isSpace($0) }), let b = u.lastIndex(where: { !isSpace($0) }) else { return "" }
    var v = String.UnicodeScalarView()
    v.append(contentsOf: u[a...b])
    return String(v)
  }

  private static func prefixUTF16(_ s: String, _ max: Int) -> String {
    var v = String.UnicodeScalarView()
    var units = 0
    for u in s.unicodeScalars {
      let n = u.utf16.count
      if units + n > max { break }
      v.append(u)
      units += n
    }
    return String(v)
  }
}

// MARK: - `__mo.voice` i `__mo.voiceInfo` (D1 §7.7)

/// Zgoda Mikrofon (`AVCaptureDevice.authorizationStatus(for: .audio)` + obecność urządzenia wejściowego).
public enum MicAccess: String, Sendable, CaseIterable {
  case granted
  /// Jeszcze nie pytano — prośba systemu przy pierwszym nagraniu albo w kreatorze; głos uznany za dostępny.
  case undetermined
  /// Odmowa albo ograniczenie (`restricted`).
  case denied
  /// Brak urządzenia wejściowego.
  case absent
}

/// Zgoda Rozpoznawanie mowy (`SFSpeechRecognizer.authorizationStatus()`; `restricted` → `denied`).
public enum SpeechAccess: String, Sendable, CaseIterable {
  case granted, undetermined, denied
}

/// Zdolność głosu dla strony: `__mo.voice` i `__mo.voiceInfo` (D1 §7.7), także jako treść `__moCaps`.
public struct VoiceInfo: Equatable, Sendable {
  public let backend: VoiceBackend
  /// Silnik, którego host użyje (albo użyłby, gdyby nie `reason`).
  public let engine: VoiceEngineKind?
  /// Dlaczego mikrofon jest wygaszony; nil = głos działa.
  public let reason: VoiceReason?

  public init(backend: VoiceBackend, engine: VoiceEngineKind?, reason: VoiceReason?) {
    self.backend = backend
    self.engine = engine
    self.reason = reason
  }

  /// `__mo.voice`.
  public var usable: Bool { engine != nil && reason == nil }
  /// `voiceInfo.maxMs` (D1-05); bez silnika — domyślne 60 s strony.
  public var maxMs: Int { engine?.maxMs ?? 60_000 }
  /// `voiceInfo.partial`.
  public var partial: Bool { usable && engine?.partialResults == true }

  /// Kolejność powodów: `off` (wyłączone w ustawieniach) → `no-mic` → `mic-denied` → zgoda Rozpoznawanie mowy (odmowa
  /// wyłącza silniki SF i łańcuch szuka dalej, D1 §10; gdy nic nie zostaje, a wybrany byłby SF → `speech-denied`;
  /// gdy silnika nie było i bez tej odmowy, zostaje powód sprzed niej) → powód z `chooseEngine`.
  public static func make(_ e: VoiceEnv, mic: MicAccess, speech: SpeechAccess) -> VoiceInfo {
    let first = VoiceLogic.chooseEngine(e)
    if first.reason == .off { return VoiceInfo(backend: e.backend, engine: nil, reason: .off) }
    var choice = first
    if speech == .denied {
      var noSF = e
      noSF.sfOnDevice = false
      noSF.sfAvailable = false
      if VoiceLogic.dictationNeedsSpeechAccess, noSF.dictationAsset == .installed { noSF.dictationAsset = .unknown }
      let second = VoiceLogic.chooseEngine(noSF)
      let needsSpeech = first.engine.map { $0 == .sfDevice || $0 == .sfServer || ($0 == .dictation && VoiceLogic.dictationNeedsSpeechAccess) } ?? false
      if second.engine != nil { choice = second } else if needsSpeech { choice = .none(.speechDenied) }
    }
    switch mic {
    case .absent: return VoiceInfo(backend: e.backend, engine: choice.engine, reason: .noMic)
    case .denied: return VoiceInfo(backend: e.backend, engine: choice.engine, reason: .micDenied)
    case .granted, .undetermined: return VoiceInfo(backend: e.backend, engine: choice.engine, reason: choice.reason)
    }
  }

  /// `{voice, voiceInfo:{backend, engine, reason, maxMs, partial}}` do `MoHostInfo.script(extra:)` i `__moCaps`
  /// (`engine`/`reason` = `null`, gdy brak).
  public var fields: [String: Any] {
    let info: [String: Any] = [
      "backend": backend.rawValue,
      "engine": engine.map { $0.rawValue as Any } ?? NSNull(),
      "reason": reason.map { $0.rawValue as Any } ?? NSNull(),
      "maxMs": maxMs,
      "partial": partial,
    ]
    return ["voice": usable, "voiceInfo": info]
  }
}

// MARK: - krok 3 kreatora (K0-22: „kreator mówi, który wariant działa na tym Macu”)

/// Wariant głosu na tym Macu (D1 §3.2, tabela dla kreatora).
public enum VoiceVariant: String, Sendable, CaseIterable {
  case deviceReady = "device-ready"
  case deviceDownload = "device-download"
  case serverConsent = "server-consent"
  case whisper
  case textOnly = "text-only"
}

/// Akcja pod tekstem wariantu.
public enum VoiceSummaryAction: Equatable, Sendable {
  /// „Pobierz” → `VoiceAssets.install` (WP2-26).
  case download
  /// Przełącznik „Pozwól wysyłać nagrania do Apple” → `POST /api/config {voice:{appleServerConsent}}`; `on` = stan obecny.
  case serverConsent(on: Bool)
}

/// Opis kroku 3 kreatora: wariant, tekst i akcja.
public struct VoiceSummary: Equatable, Sendable {
  public let variant: VoiceVariant
  public let action: VoiceSummaryAction?

  public init(variant: VoiceVariant, action: VoiceSummaryAction?) {
    self.variant = variant
    self.action = action
  }

  /// Tekst wariantu (pl dosłownie z D1 v2 §3.2; en — tłumaczenie; język nazwany w tekście = język rozpoznawania,
  /// bo `language` wybiera też locale `pl-PL`/`en-US`, D1 §3.3).
  public func text(language: String) -> String {
    let en = language == "en"
    switch variant {
    case .deviceReady:
      return en ? "Voice works on this Mac without sending recordings."
        : "Głos działa na tym Macu bez wysyłania nagrań."
    case .deviceDownload:
      return en ? "Download the speech model (English, one time). Recordings stay on this Mac."
        : "Pobierz model mowy (polski, jednorazowo). Nagrania zostaną na tym Macu."
    case .serverConsent:
      return en ? "On this Mac only Apple's servers recognise English. Turn this on if you agree to recordings being sent to Apple."
        : "Na tym Macu polski rozpoznają tylko serwery Apple. Włącz, jeśli zgadzasz się na wysyłanie nagrań do Apple."
    case .whisper:
      return en ? "Voice through whisper on this Mac (advanced)."
        : "Głos przez whisper na tym Macu (zaawansowane)."
    case .textOnly:
      return en ? "Voice is not available on this Mac — you type your commands."
        : "Głos jest niedostępny na tym Macu — polecenia wpisujesz."
    }
  }

  /// Etykieta akcji (przycisk albo przełącznik; tekst przełącznika z D3 v2 §5.2 krok 3).
  public func actionLabel(language: String) -> String? {
    let en = language == "en"
    switch action {
    case .download?: return en ? "Download" : "Pobierz"
    case .serverConsent?: return en ? "Allow sending recordings to Apple" : "Pozwól wysyłać nagrania do Apple"
    case nil: return nil
    }
  }
}

public enum VoiceCapability {
  /// Co działa na tym Macu (tabela D1 §3.2 „przy `auto`”), niezależnie od jawnej wartości `voice.backend` — kreator
  /// opisuje zdolność Maca, a `chooseEngine` stosuje ustawienie. Pierwszy pasujący wiersz:
  /// `device-ready` (silnik na urządzeniu) → `device-download` (macOS 26, zasób do pobrania; kreator poleca pobranie,
  /// nawet gdy działa zapas) → `server-consent` (serwer Apple dostępny, a whisper nie zastąpi go bez zgody) → `whisper`
  /// → `text-only`. Zgodne z `chooseEngine` przy `auto` (test macierzowy w `VoiceLogicTests`).
  public static func describe(_ e: VoiceEnv) -> VoiceSummary {
    let device = (e.osMajor >= 26 && e.dictationAsset == .installed) || e.sfOnDevice
    if device { return VoiceSummary(variant: .deviceReady, action: nil) }
    if e.osMajor >= 26 && e.dictationAsset == .supported { return VoiceSummary(variant: .deviceDownload, action: .download) }
    if e.sfAvailable && (e.serverConsent || !e.whisperOnDaemon) {
      return VoiceSummary(variant: .serverConsent, action: .serverConsent(on: e.serverConsent))
    }
    if e.whisperOnDaemon { return VoiceSummary(variant: .whisper, action: nil) }
    return VoiceSummary(variant: .textOnly, action: nil)
  }
}

// MARK: - zdarzenia host → strona (`window.__moVoice(e)`, D1 §7.7, K0-29c)

/// Pole `which` (`{voice:"start", which}`): komu strona odda tekst.
public enum VoiceTarget: String, Sendable, CaseIterable {
  case task, chat, pet, ask
}

/// Język rozpoznawania (`{voice:"start", lang}`).
public enum VoiceLocale: String, Sendable, CaseIterable {
  case plPL = "pl-PL"
  case enUS = "en-US"

  /// Z `language` (K0-13): `en` → `en-US`, inaczej `pl-PL`.
  public init(language: String) { self = language == "en" ? .enUS : .plPL }
}

/// Kod `error` w `__moVoice` (D1 §7.7, §11; + `disconnected` z K0-29c). Odmowy samego mostu (`no-gesture`,
/// `untrusted-server`) strona przyjmuje bez komunikatu (`VOICE_SILENT`).
public enum VoiceErrorCode: String, Sendable, CaseIterable {
  /// Mikrofon zajęty nagraniem innego widoku (K0-29c; to **nie** `state:"busy"`).
  case busy
  case noGesture = "no-gesture"
  case untrustedServer = "untrusted-server"
  case noMic = "no-mic"
  case micDenied = "mic-denied"
  case speechDenied = "speech-denied"
  case modelMissing = "model-missing"
  case serverConsentMissing = "server-consent-missing"
  case whisperUnavailable = "whisper-unavailable"
  case off
  case noEngine = "no-engine"
  /// Przy `state:"text"`: nagranie ucięte limitem (tekst jest).
  case tooLong = "too-long"
  case nothingHeard = "nothing-heard"
  case engineFailed = "engine-failed"
  /// Moduł odłączony podczas nagrania — do okna Maca (K0-29c, D1 §11 „Moduł odłączony — nagranie anulowane”).
  case disconnected

  public init(_ r: VoiceReason) { self = VoiceErrorCode(rawValue: r.rawValue) ?? .noEngine }
}

/// Treść zdarzenia `__moVoice`.
public enum VoiceEvent: Equatable, Sendable {
  /// `state:"rec"` — aplikacja nagrywa; poziom 0…1 i czas od startu.
  case recording(level: Double?, elapsedMs: Int)
  /// `state:"partial"` — słowa do tej pory (pokazuje je tylko launcher).
  case partial(String)
  /// `state:"busy"` — aplikacja kończy nagranie i rozpoznaje (K0-29c; strona: „Transcribing…”).
  case finishing
  /// `state:"text"` — wynik; `cutAtLimit` → `error:"too-long"` obok tekstu.
  case text(String, cutAtLimit: Bool)
  /// `state:"error"`.
  case error(VoiceErrorCode)
  /// `state:"idle"`.
  case idle

  public var state: String {
    switch self {
    case .recording: return "rec"
    case .partial: return "partial"
    case .finishing: return "busy"
    case .text: return "text"
    case .error: return "error"
    case .idle: return "idle"
    }
  }
}

/// Zdarzenie `window.__moVoice({rid, which, state, text?, level?, elapsedMs?, error?})`.
public struct VoiceHostEvent: Equatable, Sendable {
  public let rid: String
  public let which: VoiceTarget
  public let event: VoiceEvent

  public init(rid: String, which: VoiceTarget, event: VoiceEvent) {
    self.rid = rid
    self.which = which
    self.event = event
  }

  /// Obiekt zdarzenia (do `HostScript.call(.moVoice, …)`).
  public var payload: [String: Any] {
    var o: [String: Any] = ["rid": rid, "which": which.rawValue, "state": event.state]
    switch event {
    case let .recording(level, ms):
      o["elapsedMs"] = max(0, ms)
      if let l = level, l.isFinite { o["level"] = (min(1, max(0, l)) * 1000).rounded() / 1000 }
    case let .partial(t):
      o["text"] = t
    case let .text(t, cut):
      o["text"] = t
      if cut { o["error"] = VoiceErrorCode.tooLong.rawValue }
    case let .error(code):
      o["error"] = code.rawValue
    case .finishing, .idle:
      break
    }
    return o
  }

  /// `window.__moVoice && window.__moVoice({…});` (literał przez `JSONSerialization`).
  public var script: String? { HostScript.call(.moVoice, payload) }

  /// Ścisły odczyt obiektu zdarzenia (np. z `JSONSerialization`): poprawne `rid` i `which`, znany `state`, przy
  /// `error` znany kod, przy `text`/`partial` napis. Wartości K0-29c: `state:"busy"` → `.finishing`,
  /// `state:"error", error:"busy"` → `.error(.busy)`, `state:"error", error:"disconnected"` → `.error(.disconnected)`.
  public static func parse(_ any: Any) -> VoiceHostEvent? {
    guard let o = any as? [String: Any], let rid = o["rid"] as? String, BridgeMessage.isRid(rid),
          let ws = o["which"] as? String, let which = VoiceTarget(rawValue: ws),
          let state = o["state"] as? String else { return nil }
    let ev: VoiceEvent
    switch state {
    case "rec":
      guard let ms = o["elapsedMs"] as? NSNumber, BridgeMessage.strictBool(ms) == nil else { return nil }
      var level: Double?
      if let l = o["level"] {
        guard let n = l as? NSNumber, BridgeMessage.strictBool(n) == nil else { return nil }
        level = n.doubleValue
      }
      ev = .recording(level: level, elapsedMs: ms.intValue)
    case "partial":
      guard let t = o["text"] as? String else { return nil }
      ev = .partial(t)
    case "busy":
      ev = .finishing
    case "text":
      guard let t = o["text"] as? String else { return nil }
      var cut = false
      if let e = o["error"] {
        guard (e as? String) == VoiceErrorCode.tooLong.rawValue else { return nil }
        cut = true
      }
      ev = .text(t, cutAtLimit: cut)
    case "error":
      guard let e = o["error"] as? String, let code = VoiceErrorCode(rawValue: e) else { return nil }
      ev = .error(code)
    case "idle":
      ev = .idle
    default:
      return nil
    }
    return VoiceHostEvent(rid: rid, which: which, event: ev)
  }
}

// MARK: - automat nagrania (D1 §3.3 `VoiceBridge`: jedno nagranie na aplikację)

/// Właściciel jedynego nagrania na aplikację (K0-82, WP-DESKTOP DT-8): powierzchnia tablicy (moduł albo okno Maca, czyli
/// `BoardSurface` — kontrakt `__mo.surface`, dwie wartości, bez zmian) albo widget przy wcięciu. Widget nie jest
/// powierzchnią tablicy: nie ma strony ani `__moVoice`, zdarzenia odbiera natywnie (`WidgetVoice`). Stałe `.module`
/// i `.window` trzymają dosłowne `from: .module` / `.window` w kodzie i testach bez zmian.
public enum VoiceOwner: Hashable, Sendable {
  case board(BoardSurface)
  case widget

  public static let module = VoiceOwner.board(.module)
  public static let window = VoiceOwner.board(.window)

  /// Powierzchnia tablicy (nil dla widgetu).
  public var surface: BoardSurface? {
    if case let .board(s) = self { return s }
    return nil
  }

  /// Nazwa do logu (klasa, K0-32): `module` | `window` | `widget`.
  public var name: String { surface?.rawValue ?? "widget" }
}

/// Trwające nagranie: właściciel = (widok, `rid`).
public struct VoiceTake: Equatable, Sendable {
  public let view: VoiceOwner
  public let rid: String
  public let which: VoiceTarget
  public let engine: VoiceEngineKind
  public let locale: VoiceLocale
  /// Chwila startu (ms zegara sesji).
  public let startedAt: Double
  /// Najgłośniejsze okno do tej pory (dBFS; −120 przed pierwszym buforem) — bramka ciszy.
  public internal(set) var peakDb: Double = -120
  /// Zatrzymane limitem `engine.maxMs` (wynik z `error:"too-long"`).
  public internal(set) var cutAtLimit = false
  /// Od kiedy czeka na tekst (`finishing`).
  public internal(set) var finishingSince: Double?
  var lastLevelAt: Double = -.infinity
  var lastPartialAt: Double = -.infinity
}

public enum VoicePhase: Equatable, Sendable {
  case idle
  /// Silnik startuje (`VoiceEngineCommand.start` wysłane).
  case arming(VoiceTake)
  case recording(VoiceTake)
  /// Po „stop” albo limicie: silnik kończy i rozpoznaje.
  case finishing(VoiceTake)

  public var take: VoiceTake? {
    switch self {
    case .idle: return nil
    case let .arming(t), let .recording(t), let .finishing(t): return t
    }
  }
}

/// Polecenie dla silnika (wykonuje `VoiceBridge` w aplikacji).
public enum VoiceEngineCommand: Equatable, Sendable {
  case start(VoiceEngineKind, VoiceLocale, context: [String])
  /// Zakończ nagranie i oddaj tekst (`VoiceInput.result`).
  case finish
  /// Przerwij bez wyniku.
  case cancel
}

public enum VoiceEffect: Equatable, Sendable {
  /// Zdarzenie do właściciela: powierzchnia tablicy → `evaluateJavaScript(event.script)` (widok nieobecny → host je
  /// pomija); widget → natywnie (`WidgetVoice`).
  case send(VoiceOwner, VoiceHostEvent)
  case engine(VoiceEngineCommand)
  /// Linia logu — tylko klasy (K0-32).
  case log(String)
}

public enum VoiceInput: Equatable, Sendable {
  /// `{voice:"start"}` przyjęte przez most (gest i zaufany demon sprawdził `BridgeRules`); `info` = bieżące `VoiceInfo`.
  case start(VoiceStart, from: VoiceOwner, info: VoiceInfo)
  case stop(rid: String, from: VoiceOwner)
  case cancel(rid: String, from: VoiceOwner)
  /// Silnik ruszył (pierwszy bufor dźwięku).
  case engineStarted
  /// Bufor z `Recorder`: szczyt okna (dBFS, `szczytGlosnosciDb`) i poziom 0…1 (`poziomGlosnosci`).
  case audio(peakDb: Double, level: Double)
  case partial(String)
  /// Tekst końcowy silnika.
  case result(String)
  case failed(VoiceErrorCode)
  /// Takt zegara (limity); `VoiceBridge` woła co ≤250 ms, gdy coś trwa.
  case tick
  /// Widok zniknął: odłączenie modułu (`disconnected`), zamknięcie okna albo nawigacja/przeładowanie strony.
  case viewGone(VoiceOwner, disconnected: Bool)
}

/// Automat jednego nagrania na aplikację (D1 §3.3, §9.2; K0-29c). Wyniki wyłącznie do widoku-właściciela; drugie
/// `start` z dowolnego widoku → `error:"busy"`; „stop” → `state:"busy"`, potem tekst albo `nothing-heard` (bramka
/// ciszy z trybu Pulpit: < 0,3 s albo szczyt < −45 dBFS); limit `engine.maxMs` → zatrzymanie z wynikiem
/// (`error:"too-long"` obok tekstu); `cancel` i zniknięcie widoku → bez wyniku; odłączenie modułu → do okna Maca
/// `error:"disconnected"`. Zegar wstrzyknięty (ms, monotoniczny).
public struct VoiceSession: Sendable {
  /// Odstęp zdarzeń `rec` (poziom) i `partial` do strony (D1-36: co ≥150 ms).
  public static let updateIntervalMs: Double = 150
  /// Silnik, który nie ruszył w tym czasie → `engine-failed`.
  public static let armLimitMs: Double = 5_000

  public private(set) var phase: VoicePhase = .idle
  private let now: @Sendable () -> Double

  public init(now: @escaping @Sendable () -> Double) {
    self.now = now
  }

  public mutating func handle(_ input: VoiceInput) -> [VoiceEffect] {
    let t = now()
    switch input {
    case let .start(s, view, info):
      if let take = phase.take {
        // Powtórzony start tego samego nagrania (ten sam widok i `rid`) — bez skutku; inaczej `busy` zakończyłoby po
        // stronie strony jej własne, trwające nagranie.
        if take.view == view && take.rid == s.rid { return [.log("voice.ignore start")] }
        return [.send(view, VoiceHostEvent(rid: s.rid, which: s.which, event: .error(.busy))), .log("voice.error busy")]
      }
      guard info.usable, let engine = info.engine else {
        let code = info.reason.map(VoiceErrorCode.init) ?? .noEngine
        return [.send(view, VoiceHostEvent(rid: s.rid, which: s.which, event: .error(code))), .log("voice.error \(code.rawValue)")]
      }
      phase = .arming(VoiceTake(view: view, rid: s.rid, which: s.which, engine: engine, locale: s.lang, startedAt: t))
      return [.engine(.start(engine, s.lang, context: s.context)), .log("voice.start engine=\(engine.rawValue)")]

    case .engineStarted:
      guard case var .arming(take) = phase else { return [] }
      take.lastLevelAt = t
      phase = .recording(take)
      return [.send(take.view, event(take, .recording(level: nil, elapsedMs: elapsed(take, t))))]

    case let .audio(peak, level):
      guard case var .recording(take) = phase else { return [] }
      if peak.isFinite { take.peakDb = max(take.peakDb, peak) }
      var out: [VoiceEffect] = []
      if t - take.lastLevelAt >= VoiceSession.updateIntervalMs {
        take.lastLevelAt = t
        out.append(.send(take.view, event(take, .recording(level: level, elapsedMs: elapsed(take, t)))))
      }
      phase = .recording(take)
      return out + limits(t)

    case let .partial(text):
      guard case var .recording(take) = phase, take.engine.partialResults else { return [] }
      guard t - take.lastPartialAt >= VoiceSession.updateIntervalMs else { return [] }
      take.lastPartialAt = t
      phase = .recording(take)
      return [.send(take.view, event(take, .partial(text)))]

    case let .stop(rid, view):
      guard let take = phase.take, take.view == view, take.rid == rid else { return phase == .idle ? [] : [.log("voice.ignore stop")] }
      return stop(take, at: t)

    case let .cancel(rid, view):
      guard let take = phase.take, take.view == view, take.rid == rid else { return phase == .idle ? [] : [.log("voice.ignore cancel")] }
      phase = .idle
      return [.engine(.cancel), .log("voice.cancel")]

    case let .result(text):
      switch phase {
      case .idle, .arming:
        return []
      case let .recording(take):
        // Silnik zakończył sam (np. koniec wypowiedzi): ta sama bramka ciszy co przy „stop”.
        phase = .idle
        if !heard(take, at: t) { return nothingHeard(take) }
        return deliver(take, text)
      case let .finishing(take):
        phase = .idle
        return deliver(take, text)
      }

    case let .failed(code):
      guard let take = phase.take else { return [] }
      phase = .idle
      return [.send(take.view, event(take, .error(code))), .log("voice.error \(code.rawValue)")]

    case .tick:
      return limits(t)

    case let .viewGone(view, disconnected):
      guard let take = phase.take, take.view == view else { return [] }
      phase = .idle
      var out: [VoiceEffect] = [.engine(.cancel), .log("voice.cancel view-gone")]
      if view == .module && disconnected {
        out.append(.send(.window, event(take, .error(.disconnected))))
      }
      return out
    }
  }

  // MARK: pomocnicze

  private func event(_ take: VoiceTake, _ e: VoiceEvent) -> VoiceHostEvent {
    VoiceHostEvent(rid: take.rid, which: take.which, event: e)
  }

  private func elapsed(_ take: VoiceTake, _ t: Double) -> Int {
    let ms = t - take.startedAt
    return ms.isFinite ? max(0, Int(ms.rounded())) : 0
  }

  /// Bramka ciszy (`ocenaNagrania` trybu Pulpit: < 0,3 s albo szczyt < −45 dBFS → nic nie słychać).
  private func heard(_ take: VoiceTake, at t: Double) -> Bool {
    ocenaNagrania(sekundy: (t - take.startedAt) / 1000, szczytDb: take.peakDb) == .mowa
  }

  private func nothingHeard(_ take: VoiceTake) -> [VoiceEffect] {
    [.engine(.cancel), .send(take.view, event(take, .error(.nothingHeard))), .log("voice.error nothing-heard")]
  }

  private func deliver(_ take: VoiceTake, _ text: String) -> [VoiceEffect] {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty { return [.send(take.view, event(take, .error(.nothingHeard))), .log("voice.error nothing-heard")] }
    return [.send(take.view, event(take, .text(clean, cutAtLimit: take.cutAtLimit))),
            .log(take.cutAtLimit ? "voice.text too-long" : "voice.text")]
  }

  private mutating func stop(_ take: VoiceTake, at t: Double) -> [VoiceEffect] {
    switch phase {
    case .idle, .finishing:
      return []
    case .arming:
      phase = .idle
      return nothingHeard(take)
    case .recording:
      if !heard(take, at: t) {
        phase = .idle
        return nothingHeard(take)
      }
      var f = take
      f.finishingSince = t
      phase = .finishing(f)
      return [.engine(.finish), .send(take.view, event(take, .finishing))]
    }
  }

  private mutating func limits(_ t: Double) -> [VoiceEffect] {
    switch phase {
    case .idle:
      return []
    case let .arming(take):
      guard t - take.startedAt >= VoiceSession.armLimitMs else { return [] }
      phase = .idle
      return [.engine(.cancel), .send(take.view, event(take, .error(.engineFailed))), .log("voice.error engine-failed arm")]
    case var .recording(take):
      guard t - take.startedAt >= Double(take.engine.maxMs) else { return [] }
      take.cutAtLimit = true
      phase = .recording(take)
      return [.log("voice.limit")] + stop(take, at: t)
    case let .finishing(take):
      guard let since = take.finishingSince, t - since >= take.engine.finishLimitMs else { return [] }
      phase = .idle
      return [.engine(.cancel), .send(take.view, event(take, .error(.engineFailed))), .log("voice.error engine-failed finish")]
    }
  }
}
