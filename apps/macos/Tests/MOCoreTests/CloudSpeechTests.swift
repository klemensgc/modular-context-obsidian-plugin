// Głos z chmury (GLOS): żądanie ElevenLabs (model v4 Turbo, `pcm_24000`, klucz tylko w nagłówku), bufory PCM bez
// rozciętej próbki, cache LRU z limitem, trasa chmura → zapas Apple przy błędzie przed pierwszym dźwiękiem, `stop`
// ucisza oba (R4), spóźnione zakończenie starej wypowiedzi pomijane, ranking głosów Apple (premium > neuronowy >
// super-compact > eloquence/formantowy, przy remisie głos domyślny systemu). Bez sieci i bez dźwięku.
import Foundation
import Testing
@testable import MOCore

private final class FakeApple: SpeechSynthesizing {
  var voices: [SpeechVoice] = []
  var spoken: [(text: String, voice: String?, locale: String)] = []
  var stops = 0
  var defaultID: String?
  func defaultVoiceID(locale: String) -> String? { defaultID }
  func speak(_ text: String, voiceID: String?, locale: String) { spoken.append((text, voiceID, locale)) }
  func stop() { stops += 1 }
}

private final class FakeCloud: CloudSpeaking {
  var calls: [(text: String, language: String, key: String)] = []
  var pending: [(CloudSpeechEnd) -> Void] = []
  var stops = 0
  func speak(_ text: String, language: String, key: String, done: @escaping (CloudSpeechEnd) -> Void) {
    calls.append((text, language, key))
    pending.append(done)
  }
  func stop() { stops += 1 }
}

private let key = "sk_" + String(repeating: "c0de", count: 12)
/// Zmyślony identyfikator głosu (kształt `voice_id`: litery i cyfry), nie głos z żadnego konta.
private let demoVoice = "DemoVoice0123456789x"

struct CloudSpeechTests {
  @Test func zadanieElevenLabs() throws {
    let r = ElevenLabsTTS.request(text: "Gotowe [szept]. <b>Dwa</b> agenty.", language: "pl", key: key, voiceID: demoVoice)
    #expect(r.httpMethod == "POST")
    #expect(r.url?.absoluteString
      == "https://api.elevenlabs.io/v1/text-to-speech/\(demoVoice)/stream?output_format=pcm_24000")
    #expect(ElevenLabsTTS.request(text: "x", language: nil, key: key).url?.absoluteString
      == "https://api.elevenlabs.io/v1/text-to-speech/\(ElevenLabsTTS.glaukaVoiceID)/stream?output_format=pcm_24000")
    #expect(r.value(forHTTPHeaderField: "xi-api-key") == key)
    #expect(!(r.url?.absoluteString.contains(key) ?? true))
    let body = try #require(r.httpBody)
    #expect(!String(decoding: body, as: UTF8.self).contains(key))
    let o = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(o["model_id"] as? String == "eleven_v4_turbo")
    #expect(o["language_code"] as? String == "pl")
    #expect(o["text"] as? String == "Gotowe szept. bDwa/b agenty.")
    let vs = try #require(o["voice_settings"] as? [String: Any])
    #expect((vs["stability"] as? Double ?? 0) > 0.5 && (vs["speed"] as? Double ?? 1) < 1)
    let noLang = ElevenLabsTTS.request(text: "x", language: "pl", key: key, includeLanguage: false)
    let o2 = try #require(JSONSerialization.jsonObject(with: noLang.httpBody!) as? [String: Any])
    #expect(o2["language_code"] == nil)
    #expect(r.httpShouldHandleCookies == false)
  }

  @Test func glosIKlasyBledow() {
    #expect(ElevenLabsTTS.voiceID(nil) == ElevenLabsTTS.glaukaVoiceID)
    #expect(ElevenLabsTTS.voiceID(demoVoice) == demoVoice)
    #expect(ElevenLabsTTS.voiceID("../../v1/user") == ElevenLabsTTS.glaukaVoiceID)          // tylko litery i cyfry
    #expect(ElevenLabsTTS.failure(status: 401) == .auth && ElevenLabsTTS.failure(status: 403) == .auth)
    #expect(ElevenLabsTTS.failure(status: 422) == .request && ElevenLabsTTS.failure(status: 429) == .quota)
    #expect(ElevenLabsTTS.failure(status: 503) == .server)
    #expect(ElevenLabsTTS.model != "eleven_flash_v2_5" && ElevenLabsTTS.model != "eleven_multilingual_v2")
  }

  @Test func buforyPCMParzysteIMinimum() {
    var c = PCMChunker(minBytes: 10)
    #expect(c.push(Data(count: 7)).isEmpty)
    let out = c.push(Data(count: 6))                                        // 13 bajtów → 12 + reszta 1
    #expect(out.map(\.count) == [12])
    #expect(c.push(Data(count: 2)).isEmpty)
    #expect(c.flush()?.count == 2)                                          // 3 bajty → 2, nieparzysty odrzucony
    #expect(c.flush() == nil)
    #expect(PCMChunker.defaultMinBytes == 4800)                             // 100 ms przy 24 kHz
    #expect(PCMChunker.durationMs(bytes: 48_000) == 1000)
  }

  @Test func cacheLRUZLimitem() {
    let c = SpeechAudioCache(maxEntries: 2, maxBytes: 10)
    c.put("a", Data(count: 4))
    c.put("b", Data(count: 4))
    _ = c.get("a")                                                          // a świeższe niż b
    c.put("c", Data(count: 4))
    #expect(c.get("b") == nil && c.get("a") != nil && c.get("c") != nil)
    c.put("d", Data(count: 8))                                              // limit bajtów wypycha resztę
    #expect(c.count == 1 && c.bytes == 8)
    c.put("big", Data(count: 11))
    #expect(c.get("big") == nil)
    #expect(SpeechAudioCache.cacheable("Gotowe.") && !SpeechAudioCache.cacheable(String(repeating: "x", count: 161)))
    #expect(SpeechAudioCache.key(text: "a", language: "pl", voiceID: "v") != SpeechAudioCache.key(text: "a", language: "en", voiceID: "v"))
  }

  @Test func trasaChmuraIZapasApple() {
    let apple = FakeApple()
    let cloud = FakeCloud()
    var k: String? = key
    let r = RoutedSpeech(apple: apple, cloud: cloud, cloudKey: { k })
    var finished = 0
    var engines: [(SpeechEngineKind, CloudSpeechFailure?)] = []
    r.onFinish = { finished += 1 }
    r.onEngine = { engines.append(($0, $1)) }
    r.speak("Gotowe.", voiceID: "pl.zosia", locale: "pl-PL")
    #expect(cloud.calls.count == 1 && cloud.calls[0].language == "pl" && cloud.calls[0].key == key)
    #expect(apple.spoken.isEmpty && r.lastEngine == .cloud)
    cloud.pending[0](.finished)
    #expect(finished == 1)

    // błąd przed pierwszym dźwiękiem → ten sam tekst głosem Apple, bez błędu dla użytkownika
    r.speak("Done.", voiceID: "en.samantha", locale: "en-US")
    cloud.pending[1](.failed(.network, started: false))
    #expect(apple.spoken.count == 1 && apple.spoken[0].text == "Done." && apple.spoken[0].voice == "en.samantha")
    #expect(r.lastEngine == .apple && engines.last?.0 == .apple && engines.last?.1 == .network)

    // błąd po pierwszym dźwięku → koniec, bez powtórki
    r.speak("Trzy.", voiceID: nil, locale: "pl-PL")
    cloud.pending[2](.failed(.network, started: true))
    #expect(apple.spoken.count == 1 && finished == 2)

    // brak klucza → od razu Apple, chmura nietknięta
    k = nil
    r.speak("Cztery.", voiceID: nil, locale: "pl-PL")
    #expect(cloud.calls.count == 3 && apple.spoken.count == 2 && engines.last?.1 == nil)
  }

  @Test func stopUciszaObaIPomijaSpoznione() {
    let apple = FakeApple()
    let cloud = FakeCloud()
    let r = RoutedSpeech(apple: apple, cloud: cloud, cloudKey: { key })
    var finished = 0
    r.onFinish = { finished += 1 }
    r.speak("Raz.", voiceID: nil, locale: "pl-PL")
    let stopsBefore = cloud.stops
    r.stop()
    #expect(cloud.stops == stopsBefore + 1 && apple.stops >= 1)
    cloud.pending[0](.failed(.timeout, started: false))                    // spóźnione: bez zapasu i bez końca
    #expect(apple.spoken.isEmpty && finished == 0)
    r.speak("Dwa.", voiceID: nil, locale: "pl-PL")
    cloud.pending[0](.finished)                                             // koniec poprzedniej nie gasi nowej
    #expect(finished == 0)
    cloud.pending[1](.finished)
    #expect(finished == 1)
  }

  @Test func koordynatorPrzezTraseR4() {
    let apple = FakeApple()
    let cloud = FakeCloud()
    let r = RoutedSpeech(apple: apple, cloud: cloud, cloudKey: { key })
    let c = SpeechCoordinator(synth: r, language: "pl")
    r.onFinish = { c.finished() }
    #expect(c.say("Zamknięte. Dwa agenty pracują. Trzecie."))
    #expect(cloud.calls.last?.text == "Zamknięte. Dwa agenty pracują.")
    c.recordingStarted()
    #expect(!c.speaking && cloud.stops >= 1)
    #expect(!c.say("Nie teraz."))
    #expect(cloud.calls.count == 1)
    c.recordingEnded()
    c.enabled = false
    #expect(!c.say("Wyłączone."))
    #expect(cloud.calls.count == 1)
  }

  @Test func rankingGlosowApple() {
    let eddy = SpeechVoice(id: "com.apple.eloquence.en-US.Eddy", name: "Eddy", language: "en-US")
    let fred = SpeechVoice(id: "com.apple.speech.synthesis.voice.Fred", name: "Fred", language: "en-US")
    let sam = SpeechVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US")
    let zoe = SpeechVoice(id: "com.apple.voice.premium.en-US.Zoe", name: "Zoe", language: "en-US", quality: 2)
    let zosia = SpeechVoice(id: "com.apple.voice.super-compact.pl-PL.Zosia", name: "Zosia", language: "pl-PL")
    let zosiaE = SpeechVoice(id: "com.apple.voice.enhanced.pl-PL.Zosia", name: "Zosia", language: "pl-PL", quality: 1)
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: [eddy, fred, sam]) == sam)            // nie alfabetycznie
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: [eddy, fred, sam, zoe]) == zoe)
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: [zosia, zosiaE]) == zosiaE)
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: [zosia]) == zosia)
    let alex = SpeechVoice(id: "com.apple.voice.compact.en-US.Alex", name: "Alex", language: "en-US")
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: [alex, sam], preferred: sam.id) == sam)
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: [alex, sam]) == alex)
    #expect(SpeechPolicy.family(eddy.id) == 0 && SpeechPolicy.family(zosia.id) == 1 && SpeechPolicy.family(sam.id) == 3)
  }

  @Test func koordynatorPodajeGlosDomyslnySystemu() {
    let apple = FakeApple()
    apple.voices = [SpeechVoice(id: "com.apple.voice.compact.en-US.Alex", name: "Alex", language: "en-US"),
                    SpeechVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US")]
    apple.defaultID = "com.apple.voice.compact.en-US.Samantha"
    let c = SpeechCoordinator(synth: RoutedSpeech(apple: apple, cloud: nil), language: "en")
    #expect(c.say("Done."))
    #expect(apple.spoken.last?.voice == "com.apple.voice.compact.en-US.Samantha")
  }
}

struct VoicePaneTests {
  @Test func bramkaBetterVoice() {
    #expect(BetterVoiceGate.shouldShow(from: .microphone, to: .hooks, seen: false, keyPresent: false))
    #expect(!BetterVoiceGate.shouldShow(from: .microphone, to: .hooks, seen: true, keyPresent: false))
    #expect(!BetterVoiceGate.shouldShow(from: .microphone, to: .hooks, seen: false, keyPresent: true))
    #expect(!BetterVoiceGate.shouldShow(from: .hooks, to: .microphone, seen: false, keyPresent: false))
    #expect(!BetterVoiceGate.shouldShow(from: .hooks, to: .hooks, seen: false, keyPresent: false))
  }

  @Test func ekranBetterVoice() {
    let none = OnboardingScreen.betterVoice(VoiceKeyPane())
    #expect(none.title == "Better voice (optional)")
    #expect(none.progress == 3 && none.canGoBack)                       // v2: ekran 3 z 10 (jak test mikrofonu)
    #expect(!none.primary.enabled && none.primary.action == .betterVoice(.done))
    #expect(none.link == OnbButton("Skip", style: .secondary, action: .betterVoice(.skip)))
    let has = OnboardingScreen.betterVoice(VoiceKeyPane(key: .stored(masked: "sk_…••••", superagent: false)))
    #expect(has.primary.enabled && has.link == nil)
    if case let .betterVoice(p) = has.body { #expect(p.usesCloud && !p.key.superagent) } else { Issue.record("body") }
  }

  @Test func teksty() {
    var p = VoiceKeyPane()
    #expect(VoicePaneCopy.providerSub(p).contains("Needs your ElevenLabs API key"))
    p.key = .stored(masked: "sk_…••••", superagent: false)
    #expect(VoicePaneCopy.providerSub(p).contains("sent to ElevenLabs"))
    p.cloudVoice = false
    #expect(VoicePaneCopy.providerSub(p).contains("Nothing leaves this Mac") && !p.usesCloud)
    p.invalid = .characters
    #expect(VoicePaneCopy.keySub(p).hasPrefix("That doesn't look like"))
    #expect(VoicePaneCopy.keySub(VoiceKeyPane(key: .unreadable)).contains("Remove it"))
    #expect(VoicePaneCopy.testLine(.idle) == nil)
    #expect(VoicePaneCopy.testLine(.fellBack(.auth)) == "ElevenLabs refused the key. Played with this Mac's voice.")
    #expect(VoicePaneCopy.testLine(.fellBack(.timeout))?.hasPrefix("ElevenLabs didn't answer") == true)
    #expect(VoicePaneCopy.testLine(.playing(.cloud)) == "Playing with ElevenLabs…")
    #expect(VoicePaneCopy.sample(language: "pl").hasPrefix("Cześć") && VoicePaneCopy.sample(language: "en").hasPrefix("Hi"))
  }
}
