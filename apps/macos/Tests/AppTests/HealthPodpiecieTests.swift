// App-layer wiring of the Health and voice fixes, on the real `StatusModel` and `WhisperDaemonEngine`:
// - Health reads microphone readiness from the same source as dictation (permission plus an audio input), so a Mac
//   without any microphone shows „No microphone found” instead of „allowed”;
// - a probe answer is accepted by its own probe ticket even after a lighter read started later, a probe replaced by a
//   newer one is not, and „Checked” is the time the probe answer was accepted;
// - the local recognition engine sends the language passed to `start(locale:)` with the recording.
// Only the service reads, the clock, the recorder and the request sender are stand-ins: no microphone, no network.
import AppKit
import AVFoundation
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// Waits off the main thread while the main queue runs the model's callbacks.
private func waitFor(_ s: Double = 5, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

/// Lets everything already queued on the main queue run.
private func drainMain() async {
  var done = false
  await MainActor.run { DispatchQueue.main.async { done = true } }
  _ = await waitFor { done }
}

/// Service stand-in: keeps every read with its completion; the test answers them in any order.
private final class Reads: @unchecked Sendable {
  struct Call { let batch: Int; let path: String; let done: (LocalHTTPResult) -> Void }
  var calls: [Call] = []
  var batch = 0

  /// Answers every read of `batch` (the probe with no response, the rest with an empty JSON object).
  func answer(_ batch: Int) {
    let mine = calls.filter { $0.batch == batch }
    calls.removeAll { $0.batch == batch }
    for c in mine {
      c.done(c.path.contains("probe=1") ? .failed(timeout: false) : .response(status: 200, body: Data("{}".utf8)))
    }
  }
}

private final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 0) }

private final class FakeRecorder: WhisperRecording {
  var onChunk: ((AVAudioPCMBuffer, _ peakDb: Double, _ level: Double) -> Void)?
  var onRestart: ((Int) -> Void)?
  var onBroken: ((Recorder.Broken) -> Void)?
  func start(_ done: @escaping (Recorder.Start) -> Void) {}
  func stop(_ done: (([Int16]) -> Void)?) { done?([1, 2, 3, 4]) }
}

private final class Sent: @unchecked Sendable { var bodies: [[String: Any]] = [] }

@MainActor
@Suite(.serialized)
struct HealthPodpiecieTests {
  init() { _ = NSApplication.shared }

  @Test func healthTakesTheMicrophoneFromTheDictationSource() {
    let model = StatusModel.shared
    defer { StatusModel.sources = StatusModel.Sources() }
    StatusModel.sources.mic = { .absent }
    #expect(model.healthInput().microphone == .noDevice, "no audio input must not read as allowed")
    let voice = HealthSummary.rows(HealthInput(microphone: model.healthInput().microphone)).first { $0.id == "health.voice" }
    #expect(voice?.detail == HealthSummary.noMicrophone, "voice row: \(voice?.detail ?? "-")")
    StatusModel.sources.mic = { .granted }
    #expect(model.healthInput().microphone == .allowed)
    StatusModel.sources.mic = { .denied }
    #expect(model.healthInput().microphone == .denied)
  }

  @Test func probeAnswerIsAcceptedByItsTicketAndCheckedIsTheProbeTime() async {
    let reads = Reads(), clock = Clock()
    let model = StatusModel.shared
    StatusModel.sources.get = { _, path, _, _, done in reads.calls.append(.init(batch: reads.batch, path: path, done: done)) }
    StatusModel.sources.now = { clock.t }
    defer { StatusModel.sources = StatusModel.Sources() }
    let checkedBefore = model.checkedAt

    // Refresh with a probe (1), then a light read (2) before the probe answers.
    reads.batch = 1
    model.refresh(probe: true)
    reads.batch = 2
    model.refresh(probe: false)
    #expect(reads.calls.contains { $0.batch == 1 && $0.path == "/api/health?probe=1" })

    clock.t = Date(timeIntervalSince1970: 100)
    reads.answer(2)
    #expect(await waitFor { model.updatedAt == Date(timeIntervalSince1970: 100) })
    #expect(model.checkedAt == checkedBefore, "a light read moved „Checked”")
    #expect(model.refreshing, "the probe is still running")

    clock.t = Date(timeIntervalSince1970: 200)
    reads.answer(1)
    #expect(await waitFor { model.checkedAt == Date(timeIntervalSince1970: 200) },
            "the probe answer was dropped because a lighter read started later (checked=\(String(describing: model.checkedAt)))")
    #expect(model.updatedAt == Date(timeIntervalSince1970: 100), "the older light read replaced the newer one")
    #expect(!model.refreshing)

    // Two probes: the newer one answers first; the older one arriving later does not move „Checked”.
    reads.batch = 3
    model.refresh(probe: true)
    reads.batch = 4
    model.refresh(probe: true)
    clock.t = Date(timeIntervalSince1970: 300)
    reads.answer(4)
    #expect(await waitFor { model.checkedAt == Date(timeIntervalSince1970: 300) })
    clock.t = Date(timeIntervalSince1970: 400)
    reads.answer(3)
    await drainMain()
    #expect(model.checkedAt == Date(timeIntervalSince1970: 300), "a replaced probe was accepted")
    model.stop()
  }

  @Test func localEngineSendsTheLanguageFromStart() async throws {
    let address = try #require(URL(string: "http://127.0.0.1:1/api/commander/transcribe"))
    for (locale, code) in [(VoiceLocale.enUS, "en"), (.plPL, "pl")] {
      let sent = Sent()
      let engine = WhisperDaemonEngine(address: address, sink: { _ in }, makeRecorder: { _ in FakeRecorder() },
                                       post: { req, _ in
                                         let o = req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
                                         sent.bodies.append(o as? [String: Any] ?? [:])
                                         return nil
                                       })
      engine.start(locale: locale, context: [])
      engine.finish()
      #expect(await waitFor { !sent.bodies.isEmpty }, "nothing sent for \(locale)")
      #expect(sent.bodies.first?["language"] as? String == code,
              "\(locale): body keys \(sent.bodies.first.map { $0.keys.sorted() } ?? [])")
      engine.cancel()
    }
  }
}
