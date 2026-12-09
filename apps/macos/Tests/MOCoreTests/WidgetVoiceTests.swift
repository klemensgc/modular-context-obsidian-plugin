// Widget jako właściciel nagrania (WP-DESKTOP DT-8; K0-82, R3): macierz „jedno nagranie na aplikację” z trzema
// właścicielami (moduł, okno Maca, widget — drugi start z innego → `busy`), odłączenie modułu nie kończy nagrania
// widgetu, `BoardSurface` zostaje z dwiema wartościami (osobny `VoiceOwner`), automat mikrofonu widgetu (klik = start,
// drugi klik = stop, start ucisza czytanie, tekst → Glauka, błędy → notka EN, cudze `rid` pomijane), strażnik źródeł
// aplikacji (`getUserMedia`, `.grant` w `Sources/moduleONE` → 0).
import Foundation
import Testing
@testable import MOCore

private final class Rig {
  private var s: VoiceSession
  init(_ now: @escaping @Sendable () -> Double) { s = VoiceSession(now: now) }
  func handle(_ i: VoiceInput) -> [VoiceEffect] { s.handle(i) }
  var phase: VoicePhase { s.phase }
}

private func usable(_ e: VoiceEngineKind = .dictation) -> VoiceInfo { VoiceInfo(backend: .auto, engine: e, reason: nil) }
private func start(_ rid: String) -> VoiceStart { VoiceStart(rid: rid, which: .ask, lang: .enUS, context: []) }
private func ev(_ e: VoiceEvent, _ rid: String) -> VoiceHostEvent { VoiceHostEvent(rid: rid, which: .ask, event: e) }

private let owners: [VoiceOwner] = [.module, .window, .widget]

struct WidgetVoiceTests {
  // MARK: właściciel nagrania

  @Test func powierzchnieTablicyBezZmianWidgetOsobno() {
    #expect(BoardSurface.allCases.count == 2)
    #expect(VoiceOwner.module == .board(.module))
    #expect(VoiceOwner.window == .board(.window))
    #expect(VoiceOwner.widget.surface == nil)
    #expect(owners.map(\.name) == ["module", "window", "widget"])
    #expect(Set(owners).count == 3)
  }

  @Test func jednoNagranieNaAplikacjeTrzechWlascicieli() {
    for first in owners {
      for second in owners {
        let clock = TestClock(0)
        let s = Rig(clock.now)
        #expect(s.handle(.start(start("aaaaaaaa"), from: first, info: usable())).first == .engine(.start(.dictation, .enUS, context: [])))
        let out = s.handle(.start(start("bbbbbbbb"), from: second, info: usable()))
        // Drugi start (inne `rid`) z dowolnego właściciela → `busy` do niego; trwające nagranie nietknięte.
        #expect(out == [.send(second, ev(.error(.busy), "bbbbbbbb")), .log("voice.error busy")], "\(first.name) → \(second.name)")
        #expect(s.phase.take?.view == first)
        // Powtórzony start tego samego nagrania przez właściciela — bez skutku.
        #expect(s.handle(.start(start("aaaaaaaa"), from: first, info: usable())) == [.log("voice.ignore start")])
        // Stop / cancel od nie-właściciela nic nie robi.
        if second != first {
          #expect(s.handle(.stop(rid: "aaaaaaaa", from: second)) == [.log("voice.ignore stop")])
          #expect(s.handle(.cancel(rid: "aaaaaaaa", from: second)) == [.log("voice.ignore cancel")])
        }
      }
    }
  }

  @Test func wynikTylkoDoWidgetu() {
    let clock = TestClock(0)
    let s = Rig(clock.now)
    _ = s.handle(.start(start("widget01"), from: .widget, info: usable()))
    clock.t = 80
    #expect(s.handle(.engineStarted) == [.send(.widget, ev(.recording(level: nil, elapsedMs: 80), "widget01"))])
    clock.t = 400
    _ = s.handle(.audio(peakDb: -20, level: 0.5))
    clock.t = 900
    #expect(s.handle(.stop(rid: "widget01", from: .widget)) == [.engine(.finish), .send(.widget, ev(.finishing, "widget01"))])
    let out = s.handle(.result("Close the done agents"))
    #expect(out == [.send(.widget, ev(.text("Close the done agents", cutAtLimit: false), "widget01")), .log("voice.text")])
    #expect(!out.contains { if case let .send(o, _) = $0 { return o != .widget }; return false })
  }

  @Test func odlaczenieModuluNieKonczyNagraniaWidgetu() {
    let clock = TestClock(0)
    let s = Rig(clock.now)
    _ = s.handle(.start(start("widget01"), from: .widget, info: usable()))
    _ = s.handle(.engineStarted)
    #expect(s.handle(.viewGone(.module, disconnected: true)) == [])
    #expect(s.handle(.viewGone(.window, disconnected: false)) == [])
    #expect(s.phase.take?.view == .widget)
    // Widget znika → nagranie anulowane bez wyniku i bez `disconnected` do okna.
    #expect(s.handle(.viewGone(.widget, disconnected: false)) == [.engine(.cancel), .log("voice.cancel view-gone")])
    #expect(s.phase == .idle)
  }

  @Test func odlaczenieModuluNadalDoOknaGdyModulNagrywa() {
    let s = Rig(TestClock(0).now)
    _ = s.handle(.start(start("module01"), from: .module, info: usable()))
    #expect(s.handle(.viewGone(.module, disconnected: true))
      == [.engine(.cancel), .log("voice.cancel view-gone"), .send(.window, ev(.error(.disconnected), "module01"))])
  }

  @Test func limitMaxMsDlaWidgetuJakDlaTablicy() {
    for engine in [VoiceEngineKind.dictation, .whisper] {
      let clock = TestClock(0)
      let s = Rig(clock.now)
      _ = s.handle(.start(start("widget01"), from: .widget, info: usable(engine)))
      _ = s.handle(.engineStarted)
      clock.t = 1000
      _ = s.handle(.audio(peakDb: -20, level: 0.5))
      clock.t = Double(engine.maxMs)
      #expect(s.handle(.tick) == [.log("voice.limit"), .engine(.finish), .send(.widget, ev(.finishing, "widget01"))])
      #expect(s.handle(.result("Long")) .first == .send(.widget, ev(.text("Long", cutAtLimit: true), "widget01")))
    }
  }

  @Test func niedostepnyGlosDoWidgetu() {
    let s = Rig(TestClock(0).now)
    let info = VoiceInfo(backend: .auto, engine: .dictation, reason: .micDenied)
    #expect(s.handle(.start(start("widget01"), from: .widget, info: info))
      == [.send(.widget, ev(.error(.micDenied), "widget01")), .log("voice.error mic-denied")])
  }

  // MARK: automat mikrofonu widgetu

  @Test func klikStartDrugiKlikStop() {
    var m = WidgetVoiceModel()
    #expect(m.state == .idle)
    let a = m.click(newRid: "widget01", lang: .plPL, context: ["Quarterly deck", "Quarterly deck"])
    #expect(a == [.silenceSpeech, .start(VoiceStart(rid: "widget01", which: .ask, lang: .plPL, context: ["Quarterly deck"]))])
    #expect(m.state == .starting)
    _ = m.receive(ev(.recording(level: nil, elapsedMs: 50), "widget01"))
    #expect(m.state == .recording)
    _ = m.receive(ev(.recording(level: 0.4, elapsedMs: 4200), "widget01"))
    _ = m.receive(ev(.partial("Close the quarterly deck agent and"), "widget01"))
    #expect(m.clock == "0:04")
    #expect(m.partial == "Close the quarterly deck agent and")
    #expect(m.wave.count == WidgetVoiceModel.bars && m.wave.first == 0.4)
    #expect(m.click(newRid: "zzzzzzzz", lang: .plPL) == [.stop(rid: "widget01")])
    #expect(m.state == .transcribing)
    #expect(m.click(newRid: "zzzzzzzz", lang: .plPL) == [])       // rozpoznaje: klik bez skutku
    _ = m.receive(ev(.finishing, "widget01"))
    #expect(m.receive(ev(.text("Close the quarterly deck agent", cutAtLimit: false), "widget01"))
      == [.ask("Close the quarterly deck agent", cutAtLimit: false)])
    #expect(m.state == .thinking)
    #expect(m.click(newRid: "zzzzzzzz", lang: .plPL) == [])       // czeka na Glaukę
    m.answered()
    #expect(m.state == .idle)
  }

  @Test func startZawszeUciszaCzytanie() {
    var m = WidgetVoiceModel()
    #expect(m.click(newRid: "widget01", lang: .enUS).first == .silenceSpeech)
  }

  @Test func klikWTrakcieUzbrajaniaKonczy() {
    var m = WidgetVoiceModel()
    _ = m.click(newRid: "widget01", lang: .enUS)
    #expect(m.click(newRid: "widget02", lang: .enUS) == [.stop(rid: "widget01")])
  }

  @Test func cudzeRidPomijaneIZlyRidOdrzucony() {
    var m = WidgetVoiceModel()
    #expect(m.click(newRid: "BAD", lang: .enUS) == [])
    #expect(m.state == .idle)
    _ = m.click(newRid: "widget01", lang: .enUS)
    #expect(m.receive(ev(.text("not mine", cutAtLimit: false), "other999")) == [])
    #expect(m.state == .starting)
  }

  @Test func bledyDajaNotkeIWracajaDoSpoczynku() {
    let cases: [(VoiceErrorCode, WidgetVoiceNotice?)] = [
      (.busy, .micBusy), (.nothingHeard, .nothingHeard), (.micDenied, .micDenied), (.speechDenied, .speechDenied),
      (.noMic, .noMic), (.modelMissing, .modelMissing), (.serverConsentMissing, .serverConsentMissing),
      (.whisperUnavailable, .unavailable), (.off, .unavailable), (.noEngine, .unavailable), (.engineFailed, .engineFailed),
      (.disconnected, .stopped), (.noGesture, nil), (.untrustedServer, nil),
    ]
    for (code, notice) in cases {
      var m = WidgetVoiceModel()
      _ = m.click(newRid: "widget01", lang: .enUS)
      #expect(m.receive(ev(.error(code), "widget01")) == [])
      #expect(m.state == .idle && m.rid == nil)
      #expect(m.notice == notice, "\(code)")
      if let n = notice { #expect(!n.text.isEmpty && n.text.unicodeScalars.allSatisfy { $0.isASCII }) }
      _ = m.click(newRid: "widget02", lang: .enUS)
      #expect(m.notice == nil)
    }
  }

  @Test func falaNajwyzej22Slupki() {
    var m = WidgetVoiceModel()
    _ = m.click(newRid: "widget01", lang: .enUS)
    for i in 0..<40 { _ = m.receive(ev(.recording(level: Double(i) / 40, elapsedMs: i * 150), "widget01")) }
    #expect(m.levels.count == WidgetVoiceModel.bars)
    #expect(m.levels.last == 39.0 / 40)
    _ = m.receive(ev(.recording(level: 7, elapsedMs: 9000), "widget01"))
    #expect(m.levels.last == 1)
  }

  @Test func znikniecieWidgetuAnulujeNagranie() {
    var m = WidgetVoiceModel()
    _ = m.click(newRid: "widget01", lang: .enUS)
    #expect(m.gone() == [.cancel(rid: "widget01")])
    #expect(m == WidgetVoiceModel())
    #expect(m.gone() == [])
  }

  // MARK: strażnik (K0-22a, DT-zwiad §0 pkt 1: zakres `Sources/moduleONE`)

  @Test func aplikacjaBezGetUserMediaIGrant() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = root.appendingPathComponent("Sources/moduleONE")
    let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
    var hits: [String] = []
    for case let url as URL in files where url.pathExtension == "swift" {
      let text = try String(contentsOf: url, encoding: .utf8)
      for (i, line) in text.components(separatedBy: "\n").enumerated()
      where line.contains("getUserMedia") || line.contains(".grant") {
        hits.append("\(url.lastPathComponent):\(i + 1)")
      }
    }
    #expect(hits.isEmpty, "\(hits)")
  }
}
