// Czytanie na głos odpowiedzi Glauki (WP-DESKTOP DT-10; K0-83, dec. 8): syntezator systemowy, głos wg języka profilu
// (`pl` → `pl-PL`, `en` → `en-US`; brak takiego głosu → głos tego samego języka z innego regionu → głos domyślny
// systemu), kolejka jednej wypowiedzi (nowa przerywa poprzednią), skrót do 2 zdań i 400 znaków, wyłącznik
// w Ustawieniach (dymek zostaje niezależnie od niego). Czytane są wyłącznie odpowiedzi na pytania właściciela;
// komentarze Glauki po zdarzeniach (`remark`) — nie, dopóki właściciel ich nie włączy (K0 v1.34, założenia). R4: nigdy
// naraz nagrywanie i mówienie — start nagrania ucisza syntezator, a odpowiedź nie startuje w trakcie nagrania.
// Syntezator za protokołem `SpeechSynthesizing` (w aplikacji `SpeechReader` na `AVSpeechSynthesizer`, w testach
// atrapa). Bez AppKit i AVFoundation. Log tylko klasami (bez tekstu).
import Foundation

/// Głos syntezatora (opis z listy systemowej).
public struct SpeechVoice: Equatable, Sendable {
  public let id: String
  public let name: String
  /// BCP 47, np. `pl-PL`.
  public let language: String
  /// 0 domyślna, 1 rozszerzona, 2 premium.
  public let quality: Int

  public init(id: String, name: String, language: String, quality: Int = 0) {
    self.id = id
    self.name = name
    self.language = language
    self.quality = quality
  }
}

/// Skąd tekst: odpowiedź na pytanie właściciela, komentarz Glauki po zdarzeniu albo krótka odpowiedź z rozmowy
/// z Glauką (`glauka.say`, WP-GLAUKA-ROZMOWA §7.2) — tę ostatnią rządzi `replyVoice`, nie `readAloud`.
public enum SpeechSource: Equatable, Sendable {
  case reply
  case remark
  case glauka
}

/// Głos odpowiedzi Glauki w rozmowie (Settings › Voice, §10): ElevenLabs, głos Maca albo cisza.
public enum ReplyVoice: String, Equatable, Sendable, CaseIterable {
  case cloud, mac, off

  /// Ustawienie bez wyboru (`nil`): ElevenLabs, gdy jest klucz i wybrany głos z chmury, inaczej głos Maca.
  public static func resolved(_ setting: ReplyVoice?, hasKey: Bool, cloudVoice: Bool) -> ReplyVoice {
    setting ?? (hasKey && cloudVoice ? .cloud : .mac)
  }
}

/// Jednorazowa notka przy mowie Glauki („Using Mac voice — …”).
public enum ReplyVoiceNote: String, Equatable, Sendable {
  case noKey = "nokey"
  case dayCap = "daycap"
  /// Klucz zapisany, ale pęk kluczy nie dał go przeczytać (odmowa, inna tożsamość podpisu).
  case unreadable = "unreadable"

  public var text: String {
    switch self {
    case .noKey: return "Using Mac voice — add an ElevenLabs key in " + AgentCopy.settingsPath(.plugins, .voice)
    case .unreadable: return "Using Mac voice — the saved ElevenLabs key can't be read"
    case .dayCap: return "Daily ElevenLabs limit reached — using Mac voice"
    }
  }
}

/// Silnik jednej wypowiedzi Glauki po ustawieniu, kluczu i limicie dziennym (§7.2, G18).
public struct ReplyVoiceRoute: Equatable, Sendable {
  public enum Engine: String, Equatable, Sendable { case cloud, mac, off }
  public var engine: Engine
  public var note: ReplyVoiceNote?

  public init(engine: Engine, note: ReplyVoiceNote? = nil) {
    self.engine = engine
    self.note = note
  }

  /// `voice` po `resolved`; `chars` = długość tekstu do wysłania; `used` = znaki wysłane dziś do ElevenLabs.
  public static func decide(voice: ReplyVoice, hasKey: Bool, chars: Int, used: Int) -> ReplyVoiceRoute {
    switch voice {
    case .off: return ReplyVoiceRoute(engine: .off)
    case .mac: return ReplyVoiceRoute(engine: .mac)
    case .cloud:
      guard hasKey else { return ReplyVoiceRoute(engine: .mac, note: .noKey) }
      guard used + chars <= ElevenLabsBudget.dailyChars else { return ReplyVoiceRoute(engine: .mac, note: .dayCap) }
      return ReplyVoiceRoute(engine: .cloud)
    }
  }

  /// To samo po stanie klucza do pokazania: zapisany, ale nieczytelny klucz daje głos Maca z notką `unreadable`,
  /// nie „add an ElevenLabs key”.
  public static func decide(voice: ReplyVoice, key: KeyStatus, chars: Int, used: Int) -> ReplyVoiceRoute {
    let r = decide(voice: voice, hasKey: key.masked != nil, chars: chars, used: used)
    return r.note == .noKey && key == .unreadable ? ReplyVoiceRoute(engine: .mac, note: .unreadable) : r
  }

  /// Po wypowiedzi: trasa przez ElevenLabs, po której pęk kluczy odmówił odczytu (stan `unreadable`), poszła głosem
  /// Maca — z notką `unreadable` i bez liczenia znaków do limitu dziennego.
  public func after(key: KeyStatus) -> ReplyVoiceRoute {
    engine == .cloud && key == .unreadable ? ReplyVoiceRoute(engine: .mac, note: .unreadable) : self
  }
}

/// Licznik znaków wysłanych do ElevenLabs w dniu roboczym (granica 05:00 jak dziennik demona). Bezpiecznik pętli,
/// nie budżet: plan cenowy właściciela nieznany. Zapis w `widget-settings.json` (sama data i liczba, bez treści).
public struct ElevenLabsBudget: Equatable, Sendable {
  public static let dailyChars = 30_000
  /// Dzień roboczy zaczyna się o 05:00 (`DAY_CUTOFF_HOUR` demona).
  public static let dayCutoffHour = 5

  /// `RRRR-MM-DD` dnia roboczego chwili `date` w strefie `calendar`.
  public static func workDay(_ date: Date, calendar: Calendar = .current) -> String {
    let shifted = date.addingTimeInterval(-Double(dayCutoffHour) * 3600)
    let c = calendar.dateComponents([.year, .month, .day], from: shifted)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  public var day: String
  public var chars: Int

  public init(day: String = "", chars: Int = 0) {
    self.day = day
    self.chars = chars
  }

  /// Znaki dziś (inny dzień roboczy w liczniku = 0).
  public func used(today: String) -> Int { day == today ? chars : 0 }

  /// Dolicz wysłane znaki (zmiana dnia zeruje licznik).
  public func adding(_ n: Int, today: String) -> ElevenLabsBudget {
    ElevenLabsBudget(day: today, chars: used(today: today) + max(0, n))
  }
}

public enum SpeechPolicy {
  public static let maxSentences = 2
  public static let maxChars = 400

  /// Locale głosu dla `language` profilu demona (`commander.voice.language`, K0-13).
  public static func locale(forLanguage language: String) -> String {
    language == "en" ? "en-US" : "pl-PL"
  }

  /// Głos: dokładne locale → ten sam język z innego regionu → nil (głos domyślny systemu). W grupie: najwyższa
  /// jakość (premium > rozszerzona > domyślna), potem rodzina głosu (`family`: neuronowe Apple przed `super-compact`,
  /// a te przed syntezą formantową i `eloquence` — GLOS: przy samych głosach jakości domyślnej wybór alfabetyczny
  /// dawał robotycznego „Eddy” zamiast Samanthy), potem głos domyślny systemu dla locale (`preferred`), potem nazwa.
  public static func chooseVoice(locale: String, from voices: [SpeechVoice], preferred: String? = nil) -> SpeechVoice? {
    func norm(_ s: String) -> String { s.replacingOccurrences(of: "_", with: "-").lowercased() }
    func best(_ list: [SpeechVoice]) -> SpeechVoice? {
      list.sorted { a, b in
        if a.quality != b.quality { return a.quality > b.quality }
        let fa = family(a.id), fb = family(b.id)
        if fa != fb { return fa > fb }
        let pa = a.id == preferred, pb = b.id == preferred
        if pa != pb { return pa }
        return a.name < b.name
      }.first
    }
    let want = norm(locale)
    if let v = best(voices.filter({ norm($0.language) == want })) { return v }
    let base = want.split(separator: "-").first.map(String.init) ?? want
    return best(voices.filter { norm($0.language).split(separator: "-").first.map(String.init) == base })
  }

  /// Rodzina głosu Apple z identyfikatora: 3 neuronowy/zwykły (`com.apple.voice.compact|enhanced|premium`, Siri),
  /// 2 nieznany, 1 `super-compact`, 0 formantowy (`com.apple.speech.synthesis.voice.*`) i `eloquence`.
  public static func family(_ id: String) -> Int {
    let i = id.lowercased()
    if i.contains("eloquence") || i.hasPrefix("com.apple.speech.synthesis.voice") { return 0 }
    if i.contains("super-compact") { return 1 }
    if i.hasPrefix("com.apple.voice.") || i.contains("siri") || i.contains("ttsbundle") { return 3 }
    return 2
  }

  /// Tekst do przeczytania: bez znaczników Markdown, jedna linia, najwyżej 2 zdania i 400 znaków (cięcie na granicy
  /// słowa, z „…”). Pusty wynik = nic do czytania.
  public static func shorten(_ text: String) -> String {
    var t = text
    for mark in ["`", "**", "__", "#", "> "] { t = t.replacingOccurrences(of: mark, with: "") }
    t = t.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    // Zdania: koniec na . ! ? … i spacji (albo końcu tekstu).
    var sentences: [String] = []
    var current = ""
    let chars = Array(t)
    for (i, c) in chars.enumerated() {
      current.append(c)
      let end = c == "." || c == "!" || c == "?" || c == "…"
      if end && (i + 1 == chars.count || chars[i + 1] == " ") {
        sentences.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
        if sentences.count == maxSentences { break }
      }
    }
    if sentences.count < maxSentences {
      let rest = current.trimmingCharacters(in: .whitespaces)
      if !rest.isEmpty { sentences.append(rest) }
    }
    var out = sentences.joined(separator: " ")
    if out.count > maxChars {
      let cut = String(out.prefix(maxChars - 1))
      let atWord = cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut
      out = atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—-")) + "…"
    }
    return out
  }
}

/// Syntezator (w aplikacji `RoutedSpeech` nad `SpeechReader` i `ElevenLabsSpeaker`). Wywołania na wątku głównym.
public protocol SpeechSynthesizing: AnyObject {
  /// Głosy dostępne w systemie.
  var voices: [SpeechVoice] { get }
  /// Głos domyślny systemu dla locale (`AVSpeechSynthesisVoice(language:)`), remis w `chooseVoice`.
  func defaultVoiceID(locale: String) -> String?
  /// Mów `text` głosem `voiceID` (nil → głos domyślny dla `locale`, a bez niego — systemu).
  func speak(_ text: String, voiceID: String?, locale: String)
  /// Przerwij natychmiast (bez szkody, gdy nic nie mówi).
  func stop()
}

extension SpeechSynthesizing {
  public func defaultVoiceID(locale: String) -> String? { nil }
}

/// Polityka czytania nad syntezatorem: wyłącznik, źródło, nagrywanie, kolejka jednej wypowiedzi.
public final class SpeechCoordinator {
  private let synth: SpeechSynthesizing
  /// Czytanie odpowiedzi (Ustawienia › Voice, domyślnie włączone). Wyłączenie przerywa bieżącą wypowiedź.
  public var enabled: Bool {
    didSet { if !enabled { stop() } }
  }
  /// Czytanie komentarzy Glauki po zdarzeniach (domyślnie wyłączone, K0 v1.34).
  public var readRemarks = false
  /// `language` profilu demona (`pl` | `en`).
  public var language: String
  /// Mikrofon nagrywa (R4).
  public private(set) var recording = false
  /// Syntezator mówi (stan głośnika w dymku).
  public private(set) var speaking = false {
    didSet { if speaking != oldValue { onSpeakingChange?(speaking) } }
  }
  public var onSpeakingChange: ((Bool) -> Void)?
  /// Linie logu (klasy, bez tekstu).
  public var log: ((String) -> Void)?

  public init(synth: SpeechSynthesizing, enabled: Bool = true, language: String = "pl") {
    self.synth = synth
    self.enabled = enabled
    self.language = language
  }

  /// Przeczytaj `text` (zastępuje bieżącą wypowiedź). false = nic nie powiedziane (wyłącznik, źródło, nagrywanie,
  /// pusty tekst). `.glauka` pomija wyłącznik `enabled` (rządzi nim `replyVoice` po stronie wołającego), `language`
  /// (`pl`|`en`) nadpisuje język profilu na tę jedną wypowiedź (Glauka mówi w języku pytania).
  @discardableResult
  public func say(_ text: String, source: SpeechSource = .reply, language override: String? = nil) -> Bool {
    guard enabled || source == .glauka else { return false }
    guard source != .remark || readRemarks else { return false }
    guard !recording else { log?("speech.skip recording"); return false }
    let short = SpeechPolicy.shorten(text)
    guard !short.isEmpty else { return false }
    if speaking { synth.stop() }
    let lang = override == "pl" || override == "en" ? override! : language
    let locale = SpeechPolicy.locale(forLanguage: lang)
    let voice = SpeechPolicy.chooseVoice(locale: locale, from: synth.voices, preferred: synth.defaultVoiceID(locale: locale))
    speaking = true
    synth.speak(short, voiceID: voice?.id, locale: locale)
    log?("speech.say locale=\(locale) voice=\(voice == nil ? "default" : "match") chars=\(short.count)")
    return true
  }

  /// Start nagrania: syntezator milknie od razu i nic nie zacznie mówić do `recordingEnded`.
  public func recordingStarted() {
    recording = true
    stop()
  }

  public func recordingEnded() {
    recording = false
  }

  /// Ucisz teraz (klik w głośnik, wyłącznik, start nagrania).
  public func stop() {
    synth.stop()
    speaking = false
  }

  /// Syntezator skończył albo został przerwany (delegat).
  public func finished() {
    speaking = false
  }
}
