// Agent Gallery, pakiet 1A (projekt §1.1): Look z silnikiem bez wyników częściowych (whisper). O tym, czy ktoś mówi,
// decyduje poziom dźwięku; po głosie nagranie jest kończone i przepisywane, nigdy kasowane.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaLookNoPartialsTests {
  private let shotLook = GlaukaLookPayload(shot: "n1", text: "ok", frontApp: nil, noImage: false)

  private func started(livePartials: Bool = false) -> GlaukaLookSession {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image", livePartials: livePartials)
    _ = s.shotReady(name: "n1", text: "ok", frontApp: nil, now: 0)
    return s
  }

  @Test func silenceWithoutVoiceSendsShotOnly() {
    var s = started()
    #expect(s.tick(now: 2_999).isEmpty)
    #expect(s.tick(now: 3_000) == [.stopListening, .submit(message: "", look: shotLook)])
  }

  @Test func voiceThenSilenceFinishesNotCancels() {
    var s = started()
    s.voice(now: 1_000)
    #expect(s.tick(now: 2_400).isEmpty)
    s.voice(now: 2_900)
    #expect(s.tick(now: 3_100).isEmpty)          // głos był: brak wysyłki samego zrzutu po 3 s
    #expect(s.tick(now: 4_400) == [.finishListening])
    #expect(s.phase == .transcribing)
    #expect(s.tick(now: 5_000).isEmpty)          // żadnego submit przed tekstem
  }

  @Test func finalTextGoesToPrompt() {
    var s = started()
    s.voice(now: 500)
    _ = s.tick(now: 2_000)
    #expect(s.phase == .transcribing)
    #expect(s.finalText("fix this, keep", now: 3_000) == [.stopListening, .submit(message: "fix this, keep", look: shotLook)])
    #expect(s.words == 3)
  }

  @Test func manualSendAfterVoiceWaitsForText() {
    var s = started()
    s.voice(now: 400)
    #expect(s.requestSend(now: 900) == [.finishListening])
    #expect(s.trigger(now: 950, serviceLook: "image").isEmpty)    // drugie ⌥V w trakcie przepisywania: nic
    #expect(s.enter(isRepeat: false, now: 960).isEmpty)
  }

  @Test func noTextAfterTimeoutSendsShotWithSentence() {
    var s = started()
    s.voice(now: 400)
    _ = s.requestSend(now: 500)
    #expect(s.tick(now: 12_499).isEmpty)
    #expect(s.tick(now: 12_500) == [.stopListening, .submit(message: "", look: shotLook),
                                     .say(GlaukaLookSession.noTextSentence)])
  }

  @Test func escapeCancels() {
    var s = started()
    s.voice(now: 400)
    #expect(s.cancel() == [.stopListening, .deleteShot])
    #expect(s.phase == .idle)
  }

  @Test func livePartialsEngineUnchanged() {
    var s = started(livePartials: true)
    s.voice(now: 400)
    s.heard("fix this", now: 600)
    #expect(s.tick(now: 3_000).isEmpty)                     // słowa są: brak samego zrzutu
    #expect(s.tick(now: 5_000).isEmpty)                     // cisza nie kończy przy wynikach częściowych
    #expect(s.requestSend(now: 5_100) == [.stopListening, .submit(message: "fix this", look: shotLook)])
  }
}
