// Głos Glauki z chmury (GLOS, 14.11): ElevenLabs `eleven_v4_turbo` (w polskim teście
// 18/18, ok. 150 ms do mowy, 0,04 USD/1k znaków; `eleven_flash_v2_5` 7/18 i `eleven_multilingual_v2` 11/18 — nie do
// polskiego), strumień `pcm_24000` (16-bit LE, mono, bez nagłówka) do `AVAudioPlayerNode`; zapas = najlepszy głos Apple
// na tym Macu (`SpeechReader`), bez błędu dla użytkownika. Tu logika bez sieci i dźwięku (testy `CloudSpeechTests`):
//   · `ElevenLabsTTS` — model, głos Glauki, ustawienia głosu, żądanie HTTP (klucz tylko w nagłówku `xi-api-key`,
//     nigdy w URL ani w logu), klasy błędów;
//   · `PCMChunker` — kawałki strumienia → bufory parzystej długości (próbka 16-bit nie rozcięta), min. ok. 100 ms;
//   · `SpeechAudioCache` — krótki cache powtarzalnych zdań (tylko pamięć procesu, LRU z limitem bajtów; nic na dysku);
//   · `RoutedSpeech` — `SpeechSynthesizing` nad Apple + chmurą: klucz jest → chmura; błąd przed pierwszym dźwiękiem
//     (brak sieci, 4xx/5xx, limit czasu) → ten sam tekst głosem Apple; `stop()` ucisza oba (R4: start nagrania).
//
// Głos Glauki: jeden dla PL i EN (v4 Turbo mówi w 90+ językach tym samym głosem) — „Veda Sky” (ciepły, spokojny),
// stabilność wyżej niż domyślne 0,5 → spokojniej, tempo 0,96. Zapasowy głos w `alternateVoiceID`.
import Foundation

public enum ElevenLabsTTS {
  public static let model = "eleven_v4_turbo"
  /// „Veda Sky – Warm Healthcare Customer Care” (`0fbdXLXuDBZXm2IHek4L`), głos Glauki dla PL i EN.
  public static let glaukaVoiceID = "0fbdXLXuDBZXm2IHek4L"
  /// „Natural Conversations” — głos na `eleven_v4_turbo` (sprawdzony po polsku).
  public static let alternateVoiceID = "XcXEQzuLXRU9RcfWzEJt"
  public static let outputFormat = "pcm_24000"
  public static let sampleRate = 24_000
  public static let host = "api.elevenlabs.io"
  /// Do pierwszego bajtu dźwięku; dłużej = zapas Apple (raport: 1,5 s; z zapasem na sieć z Polski).
  public static let firstAudioTimeoutMs = 2500

  public struct VoiceSettings: Equatable, Sendable {
    public var stability = 0.55
    public var similarityBoost = 0.8
    public var speed = 0.96
    public init() {}
  }

  /// Identyfikator głosu z `voice_id` ElevenLabs (litery i cyfry, 10…64), inaczej głos Glauki.
  public static func voiceID(_ override: String?) -> String {
    guard let v = override, (10...64).contains(v.count),
          v.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII }) else { return glaukaVoiceID }
    return v
  }

  /// Tekst do wysłania: bez nawiasów kwadratowych i ostrych (v3/v4 czytają je jako znaczniki aktorskie), jedna linia.
  public static func cloudText(_ s: String) -> String {
    var t = s
    for c in ["[", "]", "<", ">"] { t = t.replacingOccurrences(of: c, with: "") }
    return t.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
  }

  /// Ciało `POST /v1/text-to-speech/{voice_id}/stream`. `language` (`pl`|`en`) wymusza język i normalizację liczb;
  /// `includeLanguage: false` po odmowie 400/422 (model bez `language_code`).
  public static func body(text: String, language: String?, includeLanguage: Bool = true,
                          settings: VoiceSettings = VoiceSettings()) -> Data {
    var o: [String: Any] = [
      "text": cloudText(text),
      "model_id": model,
      "voice_settings": ["stability": settings.stability, "similarity_boost": settings.similarityBoost,
                         "speed": settings.speed],
    ]
    if includeLanguage, let l = language, l == "pl" || l == "en" { o["language_code"] = l }
    return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
  }

  public static func url(voiceID: String) -> URL {
    var c = URLComponents()
    c.scheme = "https"
    c.host = host
    c.path = "/v1/text-to-speech/\(voiceID)/stream"
    c.queryItems = [URLQueryItem(name: "output_format", value: outputFormat)]
    return c.url!
  }

  /// Żądanie strumienia PCM. Klucz wyłącznie w nagłówku; bez ciasteczek i bez cache HTTP.
  public static func request(text: String, language: String?, key: String, voiceID: String = glaukaVoiceID,
                             includeLanguage: Bool = true) -> URLRequest {
    var r = URLRequest(url: url(voiceID: voiceID))
    r.httpMethod = "POST"
    r.httpBody = body(text: text, language: language, includeLanguage: includeLanguage)
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.setValue("audio/pcm", forHTTPHeaderField: "Accept")
    r.setValue(key, forHTTPHeaderField: "xi-api-key")
    r.httpShouldHandleCookies = false
    r.cachePolicy = .reloadIgnoringLocalCacheData
    r.timeoutInterval = 15
    return r
  }

  /// Klasa błędu HTTP (do logu i decyzji o ponowieniu bez `language_code`).
  public static func failure(status: Int) -> CloudSpeechFailure {
    switch status {
    case 401, 403: return .auth
    case 400, 422: return .request
    case 429: return .quota
    default: return .server
    }
  }
}

public enum CloudSpeechFailure: String, Equatable, Sendable {
  /// 401/403: klucz odrzucony (zły, cofnięty, bez uprawnienia TTS).
  case auth
  /// 400/422: zła prośba (model, język, głos).
  case request
  /// 429: limit konta.
  case quota
  /// 5xx i inne kody.
  case server
  /// Brak sieci, DNS, TLS, zerwane połączenie.
  case network
  /// Brak pierwszego dźwięku w `firstAudioTimeoutMs`.
  case timeout
  /// Odtwarzacz nie ruszył.
  case audio
}

/// Koniec wypowiedzi z chmury.
public enum CloudSpeechEnd: Equatable, Sendable {
  case finished
  case cancelled
  /// `started` = część dźwięku już zagrała (wtedy bez zapasu — nie mówimy dwa razy).
  case failed(CloudSpeechFailure, started: Bool)
}

/// Syntezator chmurowy (w aplikacji `ElevenLabsSpeaker`). Wątek główny; `done` dokładnie raz, na wątku głównym.
public protocol CloudSpeaking: AnyObject {
  func speak(_ text: String, language: String, key: String, done: @escaping (CloudSpeechEnd) -> Void)
  func stop()
}

/// Który silnik powiedział ostatnią wypowiedź.
public enum SpeechEngineKind: String, Equatable, Sendable {
  case cloud, apple
}

// MARK: - strumień PCM

/// Kawałki z sieci → bufory 16-bit LE parzystej długości, co najmniej `minBytes` (poza ostatnim).
public struct PCMChunker: Equatable, Sendable {
  /// 100 ms przy 24 kHz mono 16-bit.
  public static let defaultMinBytes = ElevenLabsTTS.sampleRate / 10 * 2
  public let minBytes: Int
  private var pending = Data()

  public init(minBytes: Int = PCMChunker.defaultMinBytes) {
    self.minBytes = max(2, minBytes - minBytes % 2)
  }

  public mutating func push(_ d: Data) -> [Data] {
    pending.append(d)
    guard pending.count >= minBytes else { return [] }
    let n = pending.count - pending.count % 2
    let out = Data(pending.prefix(n))
    pending = Data(pending.dropFirst(n))
    return [out]
  }

  /// Reszta na końcu strumienia (nieparzysty ostatni bajt odrzucony).
  public mutating func flush() -> Data? {
    let n = pending.count - pending.count % 2
    defer { pending = Data() }
    return n > 0 ? Data(pending.prefix(n)) : nil
  }

  /// Czas trwania PCM w ms.
  public static func durationMs(bytes: Int, sampleRate: Int = ElevenLabsTTS.sampleRate) -> Int {
    bytes / 2 * 1000 / max(1, sampleRate)
  }
}

// MARK: - cache

/// Krótki cache powtarzalnych zdań („Done.”, „Gotowe, dwa agenty pracują.”): tylko pamięć procesu, LRU z limitem
/// liczby wpisów i bajtów; do cache trafia tylko krótki tekst i tylko pełny, dokończony dźwięk.
public final class SpeechAudioCache {
  public static let maxTextChars = 160
  public let maxEntries: Int
  public let maxBytes: Int
  private var map: [String: Data] = [:]
  private var order: [String] = []
  public private(set) var bytes = 0

  public init(maxEntries: Int = 32, maxBytes: Int = 8 * 1024 * 1024) {
    self.maxEntries = maxEntries
    self.maxBytes = maxBytes
  }

  public static func key(text: String, language: String, voiceID: String, model: String = ElevenLabsTTS.model) -> String {
    "\(model)|\(voiceID)|\(language)|\(text)"
  }

  public static func cacheable(_ text: String) -> Bool { !text.isEmpty && text.count <= maxTextChars }

  public func get(_ k: String) -> Data? {
    guard let d = map[k] else { return nil }
    touch(k)
    return d
  }

  public func put(_ k: String, _ d: Data) {
    guard !d.isEmpty, d.count <= maxBytes else { return }
    if let old = map[k] { bytes -= old.count }
    map[k] = d
    bytes += d.count
    touch(k)
    while order.count > maxEntries || bytes > maxBytes, let oldest = order.first {
      order.removeFirst()
      if let o = map.removeValue(forKey: oldest) { bytes -= o.count }
    }
  }

  public var count: Int { map.count }

  public func removeAll() {
    map = [:]
    order = []
    bytes = 0
  }

  private func touch(_ k: String) {
    order.removeAll { $0 == k }
    order.append(k)
  }
}

// MARK: - trasa: chmura albo Apple

/// `SpeechSynthesizing` nad głosem Apple i chmurą. Klucz podaje wołający przy każdej wypowiedzi (`cloudKey`: dostawca
/// w Ustawieniach + `KeyVault`, `for: .app`); nil = Apple. Błąd chmury przed pierwszym dźwiękiem → ten sam tekst
/// głosem Apple (użytkownik nie widzi błędu, log klasą). Wątek główny.
public final class RoutedSpeech: SpeechSynthesizing {
  private let apple: SpeechSynthesizing
  private let cloud: CloudSpeaking?
  /// Klucz dla tej wypowiedzi (nil = głos Apple).
  public var cloudKey: () -> String?
  /// Koniec wypowiedzi z chmury (koniec Apple zgłasza jego adapter — wołający łączy oba w `SpeechCoordinator.finished`).
  public var onFinish: (() -> Void)?
  /// Silnik wypowiedzi i czy to zapas po błędzie chmury (przycisk „Test voice”).
  public var onEngine: ((SpeechEngineKind, _ fellBack: CloudSpeechFailure?) -> Void)?
  public var log: ((String) -> Void)?
  public private(set) var lastEngine: SpeechEngineKind?
  private var token = 0

  public init(apple: SpeechSynthesizing, cloud: CloudSpeaking?, cloudKey: @escaping () -> String? = { nil }) {
    self.apple = apple
    self.cloud = cloud
    self.cloudKey = cloudKey
  }

  public var voices: [SpeechVoice] { apple.voices }

  public func defaultVoiceID(locale: String) -> String? { apple.defaultVoiceID(locale: locale) }

  public func speak(_ text: String, voiceID: String?, locale: String) {
    silence()
    let t = token
    guard let cloud, let key = cloudKey() else {
      useApple(text, voiceID: voiceID, locale: locale, after: nil)
      return
    }
    lastEngine = .cloud
    onEngine?(.cloud, nil)
    cloud.speak(text, language: RoutedSpeech.language(locale: locale), key: key) { [weak self] end in
      guard let self, t == self.token else { return }
      switch end {
      case .finished, .cancelled:
        self.onFinish?()
      case let .failed(f, started):
        self.log?("speech.cloud failed=\(f.rawValue) started=\(started ? 1 : 0)")
        if started { self.onFinish?() } else { self.useApple(text, voiceID: voiceID, locale: locale, after: f) }
      }
    }
  }

  public func stop() { silence() }

  private func silence() {
    token += 1
    cloud?.stop()
    apple.stop()
  }

  private func useApple(_ text: String, voiceID: String?, locale: String, after failure: CloudSpeechFailure?) {
    lastEngine = .apple
    onEngine?(.apple, failure)
    apple.speak(text, voiceID: voiceID, locale: locale)
  }

  /// `pl-PL` → `pl`, `en-US` → `en` (inne → `pl`, jak `SpeechPolicy.locale`).
  public static func language(locale: String) -> String {
    locale.lowercased().hasPrefix("en") ? "en" : "pl"
  }
}
