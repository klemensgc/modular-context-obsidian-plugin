// Mikrofon widgetu przy wcięciu (WP-DESKTOP DT-8; K0-82, dec. 7): tylko klik — pierwszy klik startuje nagranie,
// drugi kończy i oddaje tekst Glauce (komendant, DT-9). Bez skrótu klawiszowego i bez słowa wywołującego. Ten automat
// nie nagrywa: zamienia kliknięcia i zdarzenia `VoiceSession` (właściciel `VoiceOwner.widget`) na polecenia dla
// `VoiceBridge` i na stan rysowany przez widok (`DictationRow`): fala (ostatnie poziomy), czas, pierwsze słowa, notka po
// błędzie. Start zawsze najpierw ucisza czytanie na głos (R4: syntezator nie mówi, gdy mikrofon nagrywa). Teksty
// interfejsu po angielsku. Bez AppKit; zegar i identyfikatory przychodzą z zewnątrz.
import Foundation

/// Faza przycisku mikrofonu widgetu.
public enum WidgetMicState: Equatable, Sendable {
  /// Nic nie trwa: klik startuje.
  case idle
  /// Start wysłany (monit zgody albo uzbrajanie silnika): klik kończy.
  case starting
  /// Nagrywa (zdarzenia `rec`): klik kończy.
  case recording
  /// Rozpoznaje po „stop” (`state:"busy"`): klik bez skutku.
  case transcribing
  /// Tekst oddany Glauce, czeka na odpowiedź planu: klik bez skutku.
  case thinking

  /// Klik w tej fazie kończy nagranie.
  public var stopsOnClick: Bool { self == .starting || self == .recording }
  /// Mikrofon w użyciu (start, nagranie albo rozpoznawanie).
  public var busy: Bool { self != .idle && self != .thinking }
}

/// Krótka notka pod mikrofonem po nieudanym nagraniu (EN; kod zostaje w logu, tekst rozpoznania nigdy).
public enum WidgetVoiceNotice: Equatable, Sendable {
  case micBusy
  case nothingHeard
  case micDenied
  case speechDenied
  case noMic
  case modelMissing
  case serverConsentMissing
  case unavailable
  case engineFailed
  case stopped

  /// Notka dla kodu `__moVoice`; nil = bez komunikatu (odmowy samego mostu strony nie dotyczą widgetu).
  public init?(_ code: VoiceErrorCode) {
    switch code {
    case .busy: self = .micBusy
    case .nothingHeard: self = .nothingHeard
    case .micDenied: self = .micDenied
    case .speechDenied: self = .speechDenied
    case .noMic: self = .noMic
    case .modelMissing: self = .modelMissing
    case .serverConsentMissing: self = .serverConsentMissing
    case .whisperUnavailable, .off, .noEngine: self = .unavailable
    case .engineFailed: self = .engineFailed
    case .disconnected: self = .stopped
    case .noGesture, .untrustedServer, .tooLong: return nil
    }
  }

  /// Notka o brakującym modelu mowy; `voicePage` = strona Settings › Plugins › Voice jest w oknie Ustawień.
  public static func modelMissingText(voicePage: Bool) -> String {
    "The speech model isn't on this Mac yet. " + (voicePage ? AgentCopy.speechModelMissing : "You can type instead.")
  }
  /// Strona Settings › Plugins › Voice jest w oknie Ustawień (dodatek Voice włączony); testy podmieniają.
  nonisolated(unsafe) public static var voicePageShown: () -> Bool = { Plugins(storage: UserDefaults.standard).isOn(.voice) }

  public var text: String {
    switch self {
    case .micBusy: return "The microphone is busy."
    case .nothingHeard: return "I didn't catch that."
    case .micDenied: return "Microphone access is off. Turn it on in System Settings."
    case .speechDenied: return "Speech Recognition is off. Turn it on in System Settings."
    case .noMic: return "No microphone found."
    // Przycisk pobrania stoi w Settings › Plugins › Voice, a ta strona istnieje tylko przy włączonym dodatku Voice.
    // Mikrofon działa też bez niego (Glauka, odpowiedź w karcie z dodatkiem Dictation), więc wtedy zdanie nie wskazuje
    // miejsca.
    case .modelMissing: return Self.modelMissingText(voicePage: Self.voicePageShown())
    case .serverConsentMissing: return "Voice needs Apple's servers. Allow it in Settings."
    case .unavailable: return "Voice isn't available on this Mac."
    case .engineFailed: return "Voice stopped. Try again."
    case .stopped: return "Recording stopped."
    }
  }
}

/// Polecenie automatu dla aplikacji (`WidgetVoice`).
public enum WidgetVoiceAction: Equatable, Sendable {
  /// Ucisz czytanie na głos (zawsze przed startem nagrania).
  case silenceSpeech
  /// `VoiceBridge.widgetStart`.
  case start(VoiceStart)
  /// `VoiceBridge.widgetStop`.
  case stop(rid: String)
  /// `VoiceBridge.widgetCancel`.
  case cancel(rid: String)
  /// Tekst do Glauki: `POST /api/commander/plan` (DT-9); `cutAtLimit` — nagranie ucięte limitem `maxMs`.
  case ask(String, cutAtLimit: Bool)
}

/// Automat mikrofonu widgetu. Wartość; widok czyta pola, aplikacja wykonuje `WidgetVoiceAction`.
public struct WidgetVoiceModel: Equatable, Sendable {
  /// Liczba słupków fali (makieta `Notch-dyktowanie`: 22).
  public static let bars = 22

  public private(set) var state: WidgetMicState = .idle
  /// `rid` trwającego nagrania (zdarzenia z innym `rid` są pomijane).
  public private(set) var rid: String?
  /// Ostatnie poziomy 0…1, najstarszy pierwszy, najwyżej `bars`.
  public private(set) var levels: [Double] = []
  /// Czas od startu (ms, z automatu nagrania).
  public private(set) var elapsedMs = 0
  /// Pierwsze słowa (tylko silniki z wynikami częściowymi).
  public private(set) var partial: String?
  /// Notka po ostatnim nieudanym nagraniu; znika przy następnym kliknięciu.
  public private(set) var notice: WidgetVoiceNotice?
  /// Nagranie zaczęte bez kliknięcia (nasłuch po odpowiedzi Glauki, WP-GLAUKA-ROZMOWA §7.1): koniec po ciszy liczy
  /// aplikacja (`AutoEndpoint`), a nieudany koniec jest cichy (bez notki „I didn't catch that.”).
  public private(set) var auto = false

  public init() {}

  /// Start bez kliknięcia (FOLLOW). Tylko w spoczynku; jak klik — najpierw ucisza mowę (R4).
  public mutating func startAuto(newRid: String, lang: VoiceLocale, context: [String] = []) -> [WidgetVoiceAction] {
    guard state == .idle, BridgeMessage.isRid(newRid) else { return [] }
    let fx = click(newRid: newRid, lang: lang, context: context)
    guard !fx.isEmpty else { return [] }
    auto = true
    return fx.map { a in
      if case let .start(s) = a {
        return .start(VoiceStart(rid: s.rid, which: s.which, lang: s.lang, context: s.context, auto: true))
      }
      return a
    }
  }

  /// Klik w mikrofon. `newRid` = świeży identyfikator (`^[a-z0-9]{8,32}$`), `context` = słownik (np. nazwy agentów).
  public mutating func click(newRid: String, lang: VoiceLocale, context: [String] = []) -> [WidgetVoiceAction] {
    switch state {
    case .idle:
      guard BridgeMessage.isRid(newRid) else { return [] }
      state = .starting
      auto = false
      rid = newRid
      levels = []
      elapsedMs = 0
      partial = nil
      notice = nil
      let ctx = VoiceLogic.context(context) ?? []
      return [.silenceSpeech, .start(VoiceStart(rid: newRid, which: .ask, lang: lang, context: ctx))]
    case .starting, .recording:
      guard let r = rid else { state = .idle; return [] }
      state = .transcribing
      return [.stop(rid: r)]
    case .transcribing, .thinking:
      return []
    }
  }

  /// Klik kapsuły coś zmienia: w spoczynku zaczyna nagranie, w nagraniu kapsuły (`ownsRecording`) je kończy. W trakcie
  /// rozpoznawania i przy cudzym nagraniu klik niczego nie zaczyna (rozmowa nie może pokazać nagrywania).
  public func capsuleClickActs(ownsRecording: Bool) -> Bool {
    state == .idle || (ownsRecording && state.stopsOnClick)
  }

  /// Zdarzenie automatu nagrania dla właściciela `widget`.
  public mutating func receive(_ e: VoiceHostEvent) -> [WidgetVoiceAction] {
    guard let r = rid, e.rid == r else { return [] }
    switch e.event {
    case let .recording(level, ms):
      if state == .starting { state = .recording }
      guard state == .recording else { return [] }
      elapsedMs = max(0, ms)
      if let l = level, l.isFinite {
        levels.append(min(1, max(0, l)))
        if levels.count > WidgetVoiceModel.bars { levels.removeFirst(levels.count - WidgetVoiceModel.bars) }
      }
      return []
    case let .partial(text):
      guard state == .recording else { return [] }
      partial = text
      return []
    case .finishing:
      state = .transcribing
      return []
    case let .text(text, cut):
      rid = nil
      state = .thinking
      partial = nil
      return [.ask(text, cutAtLimit: cut)]
    case let .error(code):
      rid = nil
      state = .idle
      partial = nil
      notice = auto ? nil : WidgetVoiceNotice(code)
      return []
    case .idle:
      rid = nil
      state = .idle
      return []
    }
  }

  /// Odpowiedź planu przyszła (albo plan padł): mikrofon znowu gotowy.
  public mutating func answered() {
    if state == .thinking { state = .idle }
  }

  /// Widget znika (wyłączony, ekran bez wcięcia): trwające nagranie anulowane bez wyniku.
  public mutating func gone() -> [WidgetVoiceAction] {
    defer { self = WidgetVoiceModel() }
    guard let r = rid, state.busy else { return [] }
    return [.cancel(rid: r)]
  }

  /// Czas jak w makiecie: `0:04`.
  public var clock: String {
    let s = elapsedMs / 1000
    return "\(s / 60):" + String(format: "%02d", s % 60)
  }

  /// Słupki fali do rysowania: zawsze `bars` wartości, brakujące (początek nagrania) jako cisza na końcu.
  public var wave: [Double] {
    levels + Array(repeating: 0, count: max(0, WidgetVoiceModel.bars - levels.count))
  }
}

/// Klucz głosu z chmury dla mowy widgetu i Glauki. Bez dodatku Voice albo bez wyboru głosu z chmury (`cloudVoice`)
/// sejf kluczy nie jest pytany wcale (odczyt wartości z pęku kluczy może pokazać monit).
public enum CloudVoiceKey {
  public static func key(voicePlugin: Bool, cloudVoice: Bool, read: () -> String?) -> String? {
    guard voicePlugin, cloudVoice else { return nil }
    return read()
  }
}
