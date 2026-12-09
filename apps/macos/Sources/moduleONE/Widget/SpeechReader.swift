// Syntezator systemowy dla czytania odpowiedzi Glauki (WP-DESKTOP DT-10; K0-83): `AVSpeechSynthesizer` za protokołem
// `SpeechSynthesizing` (polityka: `SpeechCoordinator` w MOCore). Od GLOS to zapas pod `RoutedSpeech` (głos z chmury
// `ElevenLabsSpeaker`, gdy jest klucz) i ostatnia deska offline; wybór głosu przedkłada premium/rozszerzone i głosy
// neuronowe nad `super-compact`/formantowe (`SpeechPolicy.family`). Lista głosów bez głosów „nowinkowych” i osobistych;
// jakość domyślna/rozszerzona/premium → 0/1/2. Brak głosu dla locale → `AVSpeechSynthesisVoice(language:)`, a bez
// niego głos domyślny systemu. Delegat zgłasza koniec tylko bieżącej wypowiedzi (przerwana poprzednia nie gasi
// głośnika nowej). Wątek główny. Log tylko klasami (tekst nigdy).
import AVFoundation
import MOCore

final class SpeechReader: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate, @unchecked Sendable {   // wątek główny
  private let synth = AVSpeechSynthesizer()
  private var current: AVSpeechUtterance?
  /// Koniec bieżącej wypowiedzi (dokończona albo przerwana).
  var onFinish: (() -> Void)?

  override init() {
    super.init()
    synth.delegate = self
  }

  var voices: [SpeechVoice] {
    AVSpeechSynthesisVoice.speechVoices().compactMap { v in
      if v.voiceTraits.contains(.isNoveltyVoice) || v.voiceTraits.contains(.isPersonalVoice) { return nil }
      let q: Int
      switch v.quality {
      case .premium: q = 2
      case .enhanced: q = 1
      default: q = 0
      }
      return SpeechVoice(id: v.identifier, name: v.name, language: v.language, quality: q)
    }
  }

  /// Głos domyślny systemu dla locale (remis jakości w `SpeechPolicy.chooseVoice`, GLOS).
  func defaultVoiceID(locale: String) -> String? {
    AVSpeechSynthesisVoice(language: locale)?.identifier
  }

  func speak(_ text: String, voiceID: String?, locale: String) {
    if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    let u = AVSpeechUtterance(string: text)
    u.voice = voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AVSpeechSynthesisVoice(language: locale)
    u.prefersAssistiveTechnologySettings = false
    current = u
    synth.speak(u)
  }

  func stop() {
    current = nil
    if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
  }

  // MARK: AVSpeechSynthesizerDelegate

  func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    ended(utterance)
  }

  func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    ended(utterance)
  }

  private func ended(_ u: AVSpeechUtterance) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.current === u else { return }
      self.current = nil
      self.onFinish?()
    }
  }
}
