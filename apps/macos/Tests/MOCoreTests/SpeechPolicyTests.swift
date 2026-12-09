// Czytanie na głos (WP-DESKTOP DT-10; K0-83, R4, R11): wybór głosu z listy atrapy (brak `pl-PL` → ten sam język
// z innego regionu → głos domyślny), skrót do 2 zdań i 400 znaków, start nagrania woła `stop` syntezatora i blokuje
// mówienie do końca nagrania, wyłącznik = zero wywołań `speak`, komentarze Glauki nieczytane domyślnie, kolejka jednej
// wypowiedzi.
import Foundation
import Testing
@testable import MOCore

private final class FakeSynth: SpeechSynthesizing {
  var voices: [SpeechVoice]
  var spoken: [(text: String, voice: String?, locale: String)] = []
  var stops = 0
  init(_ voices: [SpeechVoice]) { self.voices = voices }
  func speak(_ text: String, voiceID: String?, locale: String) { spoken.append((text, voiceID, locale)) }
  func stop() { stops += 1 }
}

private let zosia = SpeechVoice(id: "pl.zosia", name: "Zosia", language: "pl-PL", quality: 0)
private let zosiaPremium = SpeechVoice(id: "pl.zosia.premium", name: "Zosia (Premium)", language: "pl-PL", quality: 2)
private let samantha = SpeechVoice(id: "en.samantha", name: "Samantha", language: "en-US", quality: 1)
private let daniel = SpeechVoice(id: "en.daniel", name: "Daniel", language: "en-GB", quality: 2)

struct SpeechPolicyTests {
  @Test func locale() {
    #expect(SpeechPolicy.locale(forLanguage: "pl") == "pl-PL")
    #expect(SpeechPolicy.locale(forLanguage: "en") == "en-US")
    #expect(SpeechPolicy.locale(forLanguage: "de") == "pl-PL")   // demon zna tylko pl|en; reszta = domyślne pl
  }

  @Test func wyborGlosu() {
    let all = [samantha, daniel, zosia, zosiaPremium]
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: all) == zosiaPremium)    // najlepsza jakość
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: all) == samantha)        // dokładne locale wygrywa z jakością
    #expect(SpeechPolicy.chooseVoice(locale: "en-US", from: [daniel, zosia]) == daniel)  // ten sam język, inny region
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: [samantha, daniel]) == nil)  // brak pl → głos domyślny
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: [SpeechVoice(id: "x", name: "X", language: "pl_PL")])?.id == "x")
    #expect(SpeechPolicy.chooseVoice(locale: "pl-PL", from: []) == nil)
  }

  @Test func skrotDoDwochZdan() {
    #expect(SpeechPolicy.shorten("Closed Quarterly deck. Two agents still work. Third sentence.") == "Closed Quarterly deck. Two agents still work.")
    #expect(SpeechPolicy.shorten("  Tests **passed**,\n 5 of 5 ") == "Tests passed, 5 of 5")
    #expect(SpeechPolicy.shorten("Version 1.2 is out! Great?") == "Version 1.2 is out! Great?")
    #expect(SpeechPolicy.shorten("`npm test` done.") == "npm test done.")
    #expect(SpeechPolicy.shorten("   ") == "")
  }

  @Test func skrotDo400Znakow() {
    let long = String(repeating: "word ", count: 200)
    let s = SpeechPolicy.shorten(long)
    #expect(s.count <= SpeechPolicy.maxChars)
    #expect(s.hasSuffix("…"))
    #expect(!s.contains("wor…"))                                  // cięcie na granicy słowa
  }

  @Test func czytaOdpowiedzWlasciwymGlosem() {
    let synth = FakeSynth([samantha, zosia])
    let c = SpeechCoordinator(synth: synth, language: "pl")
    #expect(c.say("Zamknięte. Dwa agenty pracują. Trzecie zdanie."))
    #expect(synth.spoken.count == 1)
    #expect(synth.spoken[0].text == "Zamknięte. Dwa agenty pracują.")
    #expect(synth.spoken[0].voice == "pl.zosia" && synth.spoken[0].locale == "pl-PL")
    #expect(c.speaking)
    c.language = "en"
    #expect(c.say("Done."))
    #expect(synth.spoken.last?.voice == "en.samantha")
    #expect(synth.stops == 1)                                     // nowa wypowiedź przerywa poprzednią
  }

  @Test func brakGlosuJezykaToGlosDomyslny() {
    let synth = FakeSynth([samantha])
    let c = SpeechCoordinator(synth: synth, language: "pl")
    #expect(c.say("Gotowe."))
    #expect(synth.spoken[0].voice == nil && synth.spoken[0].locale == "pl-PL")
  }

  @Test func startNagraniaUciszaIBlokuje() {
    let synth = FakeSynth([samantha])
    let c = SpeechCoordinator(synth: synth, language: "en")
    var states: [Bool] = []
    c.onSpeakingChange = { states.append($0) }
    _ = c.say("One. Two.")
    c.recordingStarted()
    #expect(synth.stops == 1)
    #expect(!c.speaking)
    #expect(!c.say("While recording."))                           // R4: nic nie mówi w trakcie nagrania
    #expect(synth.spoken.count == 1)
    c.recordingEnded()
    #expect(c.say("After."))
    #expect(states == [true, false, true])
  }

  @Test func wylacznikZeroSpeak() {
    let synth = FakeSynth([samantha])
    let c = SpeechCoordinator(synth: synth, enabled: false, language: "en")
    #expect(!c.say("Hello."))
    #expect(!c.say("Hello.", source: .remark))
    #expect(synth.spoken.isEmpty)
    c.enabled = true
    _ = c.say("Hi.")
    c.enabled = false                                             // wyłączenie w trakcie przerywa
    #expect(synth.stops == 1 && !c.speaking)
    #expect(!c.say("Again."))
    #expect(synth.spoken.count == 1)
  }

  @Test func komentarzeGlaukiDomyslnieNieczytane() {
    let synth = FakeSynth([samantha])
    let c = SpeechCoordinator(synth: synth, language: "en")
    #expect(!c.say("Tests passed, 5 of 5.", source: .remark))
    #expect(synth.spoken.isEmpty)
    c.readRemarks = true
    #expect(c.say("Tests passed, 5 of 5.", source: .remark))
  }

  @Test func pustyTekstBezSpeak() {
    let synth = FakeSynth([])
    let c = SpeechCoordinator(synth: synth, language: "en")
    #expect(!c.say("  \n "))
    #expect(synth.spoken.isEmpty)
    c.finished()
    #expect(!c.speaking)
  }
}
