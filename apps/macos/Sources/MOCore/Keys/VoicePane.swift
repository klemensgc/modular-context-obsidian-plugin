// Klucz głosu w Ustawieniach › Voice i na ekranie onboardingu „Better voice (optional)” (GLOS, 14.11) jako dane:
// dostawca (ElevenLabs / głos Maca), stan klucza (maska `sk_…••••` + Remove, nigdy wartość), przełącznik „Allow
// superagent to use this key” (domyślnie wyłączony), wynik „Test voice”. Teksty po angielsku (K0-87). Okna rysują
// to w `Sources/moduleONE/{Settings,Onboarding}`; samo pole na klucz (`SecureField`) żyje tylko w widoku i oddaje
// tekst prosto do sejfu — wartość nie przechodzi przez `OnbAction`, stan ani log. Bez AppKit.
import Foundation

/// Wynik przycisku „Test voice”.
public enum VoiceTestState: Equatable, Sendable {
  case idle
  /// Pierwsza wypowiedź jeszcze trwa.
  case playing(SpeechEngineKind)
  /// Zagrał głos Maca zamiast chmury (powód: klasa błędu chmury; nil = brak klucza albo wybrany głos Maca).
  case fellBack(CloudSpeechFailure?)
}

/// Stan sekcji klucza głosu.
public struct VoiceKeyPane: Equatable, Sendable {
  public var provider: KeyProvider
  /// Ustawienia › Voice: głos z chmury (a nie Maca).
  public var cloudVoice: Bool
  public var key: KeyStatus
  public var test: VoiceTestState
  /// Ostatni zapis z pola nie przeszedł (zły format) — podpis pod polem.
  public var invalid: KeyFormatProblem?

  public init(provider: KeyProvider = .elevenlabs, cloudVoice: Bool = true, key: KeyStatus = .none,
              test: VoiceTestState = .idle, invalid: KeyFormatProblem? = nil) {
    self.provider = provider
    self.cloudVoice = cloudVoice
    self.key = key
    self.test = test
    self.invalid = invalid
  }

  /// Wypowiedzi pójdą do chmury.
  public var usesCloud: Bool { cloudVoice && key.masked != nil }
}

public enum VoicePaneCopy {
  public static let sectionLead = "How Glauka sounds, and when she speaks."
  public static let readAloudTitle = "Read replies aloud"
  public static let readAloudSub = "Glauka reads her answers through the Mac speakers. The bubble stays either way."
  public static let remarksTitle = "Read Glauka's remarks aloud"
  public static let remarksSub = "Also the few words after an agent finishes or asks. Off by default."
  public static let providerTitle = "Voice"
  public static let keyTitle = "ElevenLabs API key"
  public static let keyPlaceholder = "Paste API key"
  public static let superagentTitle = "Allow superagent to use this key"
  public static let superagentSub = "Glauka can ask modularOS to speak with this key. She never sees the key itself."
  public static let testLabel = "Test voice"
  public static let betterTitle = "Better voice (optional)"
  public static let betterLead = "Glauka can read her replies in a natural voice from ElevenLabs. Paste your API key, or skip and keep the voice on this Mac."
  public static let betterSmall = "The key stays in this Mac's keychain, readable only by modularOS. Agents never see it. Replies Glauka reads aloud are sent to ElevenLabs."

  public static let providers: [(id: String, label: String)] = [("cloud", "ElevenLabs"), ("mac", "This Mac")]

  // WP-GLAUKA-ROZMOWA §10: głos odpowiedzi Glauki, nasłuch po odpowiedzi, dziennik pracy demona.
  public static let replyVoiceTitle = "Glauka's voice"
  public static let replyVoices: [(id: String, label: String)] = [("cloud", "ElevenLabs"), ("mac", "Mac"), ("off", "Off")]
  public static let cloudPrivacy = "Glauka's short spoken reply is sent to ElevenLabs to be read aloud. Nothing else is sent."
  public static let keepListeningTitle = "Keep listening after a reply"
  public static let keepListeningSub = "After Glauka speaks, the microphone stays open for 6 seconds so you can go on. A click stops her."
  public static let journalTitle = "Keep a work journal"
  public static let journalSub = "Local text files in ~/.modular-context/journal. When you ask Glauka about your work, the entries she needs go to your model (Claude Code or Codex) with your question."

  public static func replyVoiceSub(_ v: ReplyVoice, hasKey: Bool) -> String {
    switch v {
    case .cloud: return hasKey ? cloudPrivacy : cloudPrivacy + " Until you add a key, Glauka uses this Mac's voice."
    case .mac: return "The voice built into macOS. Nothing leaves this Mac."
    case .off: return "Glauka answers in text only."
    }
  }

  public static func providerSub(_ p: VoiceKeyPane) -> String {
    if !p.cloudVoice { return "The voice built into macOS. Nothing leaves this Mac." }
    if p.key.masked == nil { return "Natural voice. Needs your ElevenLabs API key; until then Glauka uses this Mac's voice." }
    return "Natural voice. Replies Glauka reads aloud are sent to ElevenLabs."
  }

  public static func keySub(_ p: VoiceKeyPane) -> String {
    if let bad = p.invalid {
      switch bad {
      case .empty: return "Paste the key first."
      case .tooShort, .tooLong, .characters: return "That doesn't look like an API key. Copy it again from ElevenLabs."
      }
    }
    switch p.key {
    case .none: return "Kept in the macOS keychain. Only modularOS can read it."
    case .stored: return "In the keychain. Only modularOS can read it."
    case .unreadable: return "modularOS can't read the saved key, so Glauka uses this Mac's voice. Remove it and paste it again."
    }
  }

  public static func testLine(_ t: VoiceTestState) -> String? {
    switch t {
    case .idle: return nil
    case .playing(.cloud): return "Playing with ElevenLabs…"
    case .playing(.apple): return "Playing with this Mac's voice…"
    case .fellBack(nil): return "Played with this Mac's voice."
    case .fellBack(.auth?): return "ElevenLabs refused the key. Played with this Mac's voice."
    case .fellBack(.quota?): return "ElevenLabs quota is used up. Played with this Mac's voice."
    case .fellBack(.network?), .fellBack(.timeout?): return "ElevenLabs didn't answer. Played with this Mac's voice."
    case .fellBack(_?): return "ElevenLabs didn't work. Played with this Mac's voice."
    }
  }

  /// Zdanie „Test voice” w języku czytania.
  public static func sample(language: String) -> String {
    language == "en" ? "Hi, it's Glauka. This is how I sound when I read your replies."
      : "Cześć, tu Glauka. Tak brzmię, kiedy czytam ci odpowiedzi."
  }
}

/// Akcje ekranu „Better voice” i sekcji klucza (bez wartości klucza — ta idzie z pola prosto do sejfu).
public enum BetterVoiceAction: Equatable, Sendable {
  /// „Continue” albo „Skip”: ekran opcjonalny zamknięty, onboarding idzie dalej.
  case done
  case skip
  case test
  case remove
  case superagent(Bool)
}

/// Kiedy pokazać „Better voice (optional)”: raz, po teście mikrofonu (przejście kroku 2 → 3 do przodu), gdy klucza
/// jeszcze nie ma. Zapamiętane „widziane” = nie wraca po restarcie ani przy „Run setup again”.
public enum BetterVoiceGate {
  public static let seenKey = "onboarding.betterVoiceSeen"

  public static func shouldShow(from: OnboardingStep, to: OnboardingStep, seen: Bool, keyPresent: Bool) -> Bool {
    from == .microphone && to == .hooks && !seen && !keyPresent
  }
}

extension OnboardingScreen {
  /// Ekran „Better voice (optional)” (pasek postępu jak krok 2, strzałka wstecz wraca do testu mikrofonu).
  public static func betterVoice(_ pane: VoiceKeyPane) -> OnboardingScreen {
    let has = pane.key.masked != nil
    return OnboardingScreen(
      step: .microphone, canGoBack: true, title: VoicePaneCopy.betterTitle, lead: VoicePaneCopy.betterLead,
      body: .betterVoice(pane), small: VoicePaneCopy.betterSmall, smallLink: nil, note: nil,
      primary: OnbButton("Continue", enabled: has, action: .betterVoice(.done)),
      link: has ? nil : OnbButton("Skip", style: .secondary, action: .betterVoice(.skip)),
      diff: nil)
  }
}
