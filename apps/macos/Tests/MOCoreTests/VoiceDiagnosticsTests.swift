// Dyktowanie po błędzie: mikrofon widgetu (`WidgetVoiceModel`) i automat nagrania (`VoiceSession`) połączone jak
// w `WidgetVoice.run` + `VoiceBridge.feed`, silnik = atrapa sterowana wejściami automatu. Błąd silnika w połowie
// nagrania i brak startu silnika (limit uzbrajania) wracają do spoczynku, a następne kliknięcie startuje nowe
// nagranie. Każde zakończone nagranie daje linię `voice.diag` z samymi klasami i liczbami — bez tekstu rozpoznania.
// Do tego `InFlightGate`: zawieszony odczyt w tle przestaje blokować po limicie, spóźniony wynik nie zdejmuje nowszego.
import Foundation
import Testing
@testable import MOCore

private final class Clock: @unchecked Sendable {
  var t = 0.0
}

/// Widget + automat + atrapa silnika; `lines` = linie `voice.diag`, `starts` = polecenia startu silnika.
private final class Rig {
  let clock = Clock()
  var session: VoiceSession
  var mic = WidgetVoiceModel()
  var diag = VoiceDiagnostics()
  var lines: [String] = []
  var starts = 0
  var finishes = 0
  var asked: [String] = []
  private var n = 0

  init() {
    let c = clock
    session = VoiceSession(now: { c.t })
  }

  func click(at t: Double) {
    clock.t = t
    n += 1
    run(mic.click(newRid: "rid\(n)abcdef", lang: VoiceLocale(language: "pl"), context: []))
  }

  func engine(_ input: VoiceInput, at t: Double) {
    clock.t = t
    feed(input)
  }

  private func run(_ actions: [WidgetVoiceAction]) {
    for a in actions {
      switch a {
      case let .start(s): feed(.start(s, from: .widget, info: VoiceInfo(backend: .auto, engine: .dictation, reason: nil)))
      case let .stop(rid): feed(.stop(rid: rid, from: .widget))
      case let .cancel(rid): feed(.cancel(rid: rid, from: .widget))
      case let .ask(text, _): asked.append(text); mic.answered()
      case .silenceSpeech: break
      }
    }
  }

  private func feed(_ input: VoiceInput) {
    let take = session.phase.take
    let fx = session.handle(input)
    let ended = take != nil && session.phase == .idle
    for e in fx {
      switch e {
      case let .send(.widget, ev): run(mic.receive(ev))
      case .engine(.start): starts += 1
      case .engine(.finish): finishes += 1
      default: break
      }
    }
    if ended, let t = take { lines.append(diag.ended(engine: t.engine, effects: fx, startedAt: t.startedAt, now: clock.t)) }
  }
}

struct VoiceDiagnosticsTests {
  @Test func bladWPolowieIBrakStartuKolejneDyktowanieStartuje() {
    let r = Rig()
    // 1. błąd silnika w połowie nagrania
    r.click(at: 0)
    r.engine(.engineStarted, at: 200)
    r.engine(.audio(peakDb: -12, level: 0.6), at: 600)
    r.engine(.partial("Nora, przypomnij"), at: 800)
    r.engine(.failed(.engineFailed), at: 1500)
    #expect(r.mic.state == .idle && r.mic.notice == .engineFailed && r.session.phase == .idle)
    #expect(r.lines.last == "voice.diag end=engine-failed engine=dictation ms=1500 streak=1 takes=1 failures=1 text-ago-s=none")

    // 2. następne kliknięcie startuje nowe nagranie i oddaje tekst
    r.click(at: 3000)
    #expect(r.starts == 2 && r.mic.state == .starting)
    r.engine(.engineStarted, at: 3100)
    r.engine(.audio(peakDb: -10, level: 0.7), at: 3600)
    r.click(at: 4200)                                                   // drugi klik = stop
    #expect(r.finishes == 1 && r.mic.state == .transcribing)
    r.engine(.result("Nora, przypomnij Samowi o raporcie"), at: 4500)
    #expect(r.asked == ["Nora, przypomnij Samowi o raporcie"] && r.mic.state == .idle)
    #expect(r.lines.last == "voice.diag end=text engine=dictation ms=1500 streak=0 takes=2 failures=1 text-ago-s=0")

    // 3. silnik nie ruszył (limit uzbrajania) — też wraca do spoczynku, seria błędów w logu
    r.click(at: 10_000)
    r.engine(.tick, at: 10_000 + VoiceSession.armLimitMs)
    #expect(r.mic.state == .idle && r.mic.notice == .engineFailed)
    #expect(r.lines.last == "voice.diag end=engine-failed/arm engine=dictation ms=5000 streak=1 takes=3 failures=2 text-ago-s=11")
    r.click(at: 16_000)
    #expect(r.starts == 4 && r.mic.state == .starting)

    // linie diagnostyki bez słów nagrania i słownika
    for l in r.lines { #expect(!l.contains("Nora") && !l.contains("Samowi") && !l.contains("raport")) }
  }

  @Test func anulowanieICiszaNieWydluzajaSerii() {
    let r = Rig()
    r.click(at: 0)
    r.engine(.failed(.noMic), at: 100)
    r.click(at: 1000)
    r.click(at: 1100)                                                  // stop zanim silnik ruszył = „nothing-heard”
    r.click(at: 2000)
    r.engine(.engineStarted, at: 2100)
    r.run(cancelAt: 2500)
    #expect(r.lines.map { $0.components(separatedBy: " ")[1] } == ["end=no-mic", "end=nothing-heard", "end=cancelled"])
    #expect(r.diag.streak == 1 && r.diag.failures == 1 && r.diag.takes == 3)
  }

  @Test func zawieszonyOdczytPrzestajeBlokowacPoLimicie() {
    var g = InFlightGate(limitMs: 30_000)
    #expect(g.begin("pl-PL", now: 0) == .go(token: 1, stale: false))
    #expect(g.begin("pl-PL", now: 29_999) == .busy)
    #expect(g.begin("en-US", now: 10) == .go(token: 2, stale: false))   // inny język — osobno
    #expect(g.begin("pl-PL", now: 30_000) == .go(token: 3, stale: true))
    g.end("pl-PL", token: 1)                                            // spóźniony wynik starego odczytu
    #expect(g.begin("pl-PL", now: 30_001) == .busy)
    g.end("pl-PL", token: 3)
    #expect(g.begin("pl-PL", now: 30_002) == .go(token: 4, stale: false))
  }
}

private extension Rig {
  /// Widget znika w trakcie nagrania (`WidgetVoice.widgetHidden`): anulowanie bez wyniku.
  func run(cancelAt t: Double) {
    clock.t = t
    run(mic.gone())
  }
}
