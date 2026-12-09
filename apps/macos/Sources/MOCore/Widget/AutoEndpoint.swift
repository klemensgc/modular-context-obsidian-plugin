// Pętla głosu Glauki bez klikania (WP-GLAUKA-ROZMOWA §7.1–7.2, G11): koniec nagrania po ciszy, nasłuch po odpowiedzi
// (FOLLOW) i bezpieczniki, bez których szum pokoju albo halucynacja rozpoznawania nakręca rozmowę samą siebie i zużywa
// `claude -p` oraz znaki ElevenLabs.
//   · `AutoEndpoint` — próbki poziomu z nagrania (`VoiceHostEvent.recording(level, ms)`, poziom 0…1 = RMS w dBFS,
//     −50 dB → 0, 0 dB → 1, jak `poziomGlosnosci`): mowa = poziom > −40 dBFS przez > 400 ms (pierwsze 250 ms okna
//     pomijane: klik i ogon głośnika); 29 s → stop (limit). Autopilot etap 1 (projekt §4 w. 1, 5): nagranie zaczęte
//     kliknięciem NIE kończy się ciszą — koniec tylko drugim klikiem, Enterem albo limitem; 3 s bez mowy od startu =
//     `checkHearing` raz (zdanie „I can't hear you” z nazwą mikrofonu, nagranie trwa). FOLLOW: po mowie cisza ≥ 1,2 s
//     → stop, 6 s bez mowy → cichy koniec (nagranie anulowane, odpowiedź zostaje na ekranie);
//   · `GlaukaLoopGuard` — 2 puste okna FOLLOW z rzędu albo 3 pytania z FOLLOW bez kliknięcia/dotyku → nasłuch po
//     odpowiedzi wyłączony do następnego kliknięcia;
//   · `WhisperNoise` — transkrypt z FOLLOW krótszy niż 2 słowa (poza frazami zgody/odmowy) albo równy znanej
//     halucynacji whispera = puste okno, nic nie idzie do planu.
// Mikrofon w FOLLOW otwiera się dopiero po końcu mowy + 400 ms ogona głośnika (R4: nigdy naraz mowa i nagranie).
// Czyste typy, zegar i poziomy z zewnątrz.
import Foundation

public struct AutoEndpoint: Equatable, Sendable {
  public enum Mode: Equatable, Sendable {
    /// Nagranie zaczęte kliknięciem: koniec drugim klikiem, Enterem albo limitem (cisza nie kończy).
    case click
    /// Nasłuch po odpowiedzi: jak `click`, a do tego 6 s bez mowy = cichy koniec.
    case follow
  }

  public enum Decision: Equatable, Sendable {
    /// Nagrywaj dalej.
    case keep
    /// Mowa właśnie wykryta (raz na nagranie; FOLLOW → REC).
    case heard
    /// Koniec mowy (cisza po mowie) albo limit: stop i rozpoznanie.
    case stop
    /// FOLLOW bez mowy: anuluj nagranie bez notki.
    case quiet
  }

  /// Poziom odpowiadający −40 dBFS (skala 0…1: −50 dB → 0).
  public static let speechLevel = level(dbfs: -40)
  public static let minSpeechMs = 400
  public static let ignoreFirstMs = 250
  public static let silenceMs = 1200
  public static let maxMs = 29_000
  /// Kliknięte nagranie: po tylu ms bez mowy pada „I can't hear you” (projekt §4 w. 5).
  public static let hearCheckMs = 3000
  /// Okno nasłuchu po odpowiedzi.
  public static let followWindowMs = 6000
  /// Ogon głośnika po końcu mowy, zanim mikrofon się otworzy.
  public static let speakerTailMs = 400

  /// dBFS → poziom 0…1 (−50 dB = 0, 0 dB = 1).
  public static func level(dbfs: Double) -> Double { min(1, max(0, (dbfs + 50) / 50)) }

  public let mode: Mode
  public private(set) var heard = false
  /// Początek bieżącej serii głośnych próbek (ms nagrania).
  private var loudSince: Int?
  /// Ostatnia głośna próbka po wykrytej mowie.
  private var lastLoud: Int?
  public private(set) var done = false
  /// `checkHearing` już zgłosiło ciszę w tym nagraniu.
  public private(set) var warned = false

  public init(mode: Mode) { self.mode = mode }

  /// Kliknięte nagranie: true raz, gdy od startu minęły 3 s bez wykrytej mowy (`I can't hear you`; nagranie trwa).
  /// Osobno od `sample`, żeby `Decision` (używane też przez nasłuch modułu) się nie zmieniało.
  public mutating func checkHearing(ms: Int) -> Bool {
    guard mode == .click, !heard, !warned, !done, ms >= AutoEndpoint.hearCheckMs else { return false }
    warned = true
    return true
  }

  /// Kolejna próbka: poziom 0…1 i czas od startu nagrania (ms). Po `stop`/`quiet` zawsze `keep` (decyzja raz).
  public mutating func sample(level: Double?, ms: Int) -> Decision {
    guard !done else { return .keep }
    if ms >= AutoEndpoint.maxMs { done = true; return .stop }
    let loud = (level ?? 0) > AutoEndpoint.speechLevel && ms >= AutoEndpoint.ignoreFirstMs
    if !heard {
      if loud {
        let since = loudSince ?? ms
        loudSince = since
        if ms - since > AutoEndpoint.minSpeechMs {
          heard = true
          lastLoud = ms
          return .heard
        }
      } else {
        loudSince = nil
      }
      if mode == .follow && ms >= AutoEndpoint.followWindowMs { done = true; return .quiet }
      return .keep
    }
    if loud { lastLoud = ms; return .keep }
    // Kliknięte nagranie: pauza w mowie nie kończy (koniec drugim klikiem, Enterem albo limitem).
    if mode == .click { return .keep }
    if let l = lastLoud, ms - l >= AutoEndpoint.silenceMs { done = true; return .stop }
    return .keep
  }
}

/// Bezpieczniki nasłuchu po odpowiedzi (§7.2). Kliknięcie albo dotyk zeruje oba liczniki i znowu pozwala słuchać.
public struct GlaukaLoopGuard: Equatable, Sendable {
  public static let maxEmptyWindows = 2
  public static let maxAutoQuestions = 3

  public private(set) var emptyWindows = 0
  public private(set) var autoQuestions = 0

  public init() {}

  /// Wolno otworzyć FOLLOW po następnej odpowiedzi.
  public var allowsFollow: Bool {
    emptyWindows < GlaukaLoopGuard.maxEmptyWindows && autoQuestions < GlaukaLoopGuard.maxAutoQuestions
  }

  /// Klik, dotyk albo pisanie: człowiek jest przy Macu.
  public mutating func touched() {
    emptyWindows = 0
    autoQuestions = 0
  }

  /// FOLLOW skończył się bez mowy albo z szumem.
  public mutating func emptyWindow() { emptyWindows += 1 }

  /// Pytanie zadane z FOLLOW (bez kliknięcia).
  public mutating func autoQuestion() {
    emptyWindows = 0
    autoQuestions += 1
  }

  /// Klasa do logu: `off` (wyłączony bezpiecznikiem) albo nil.
  public var offReason: String? {
    if emptyWindows >= GlaukaLoopGuard.maxEmptyWindows { return "off" }
    if autoQuestions >= GlaukaLoopGuard.maxAutoQuestions { return "cap" }
    return nil
  }
}

/// Typowe halucynacje whispera na ciszy i szumie (PL i EN) i reguła „za krótko” dla transkryptu z FOLLOW.
public enum WhisperNoise {
  public static let phrases = [
    "Dziękuję.", "Dziękuję za uwagę.", "Napisy wykonane przez…", "Thank you.", "Thanks for watching.", "Subtitles by…",
  ]

  /// Transkrypt z FOLLOW nie idzie do planu: halucynacja (także z dopiskiem po „przez”/„by”) albo < 2 słowa,
  /// chyba że to fraza zgody lub odmowy (§6.4).
  public static func isNoise(_ text: String) -> Bool {
    let n = GlaukaConfirm.normalize(text)
    if n.isEmpty { return true }
    for p in phrases {
      let pn = GlaukaConfirm.normalize(p)
      if p.hasSuffix("…") ? n.hasPrefix(pn) : n == pn { return true }
    }
    if GlaukaConfirm.isPhrase(text) { return false }
    return n.split(separator: " ").count < 2
  }
}
