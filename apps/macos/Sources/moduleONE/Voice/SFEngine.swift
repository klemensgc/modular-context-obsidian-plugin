// Silnik `SFSpeechRecognizer` dla mostu głosu (D1 v2 §3.2–3.3, §10, §11; K0-22; WP2-25 = WP5-11a): `sf-device`
// (`requiresOnDeviceRecognition = true`, dźwięk zostaje na Macu) albo `sf-server` (serwery Apple — **jedyny** tor, którym
// dźwięk opuszcza Maca). Który z nich i czy w ogóle, rozstrzyga `VoiceEnginePlan.make` w `VoiceBridge` (zgoda
// `voice.appleServerConsent` sprawdzana w chwili startu); tutaj dodatkowo: `sf-device` bez `supportsOnDeviceRecognition`
// → `no-engine` (nigdy cichy przeskok na serwer), `onDevice` ustawia `requiresOnDeviceRecognition` wprost.
//   · `SFSpeechAudioBufferRecognitionRequest`: wyniki częściowe (`partial` do automatu, ten tnie je do co ≥150 ms),
//     `contextualStrings` = słownik `{voice:"start", context}` (D1-06), interpunkcja, podpowiedź `dictation`;
//   · dźwięk z `Recorder` (16 kHz mono Float32, ten sam format po zmianie wejścia); pierwszy bufor = `engineStarted`,
//     każdy bufor = `audio(peakDb:level:)`;
//   · `finish` → nagrywarka staje, `endAudio()` → wynik `isFinal` = `result`; czekanie ogranicza automat
//     (`VoiceEngineKind.finishLimitMs`: serwer 20 s → `engine-failed`);
//   · błąd zadania → `SpeechErrorClass` (po „stop” słowa rozpoznane do tej pory są wynikiem; cisza → `nothing-heard`;
//     anulowanie, którego nie zlecił most, i reszta → `engine-failed`);
//   · wejście audio zniknęło albo za dużo zmian w trakcie → koniec nagrania jak „stop” po stronie silnika: SF oddaje
//     to, co usłyszał (automat stosuje bramkę ciszy do wyniku przed „stop”).
// Wywołania i `sink` na wątku głównym (`SFSpeechRecognizer.queue` = główna kolejka). Log tylko klasami (K0-32): silnik,
// kody błędów, liczby — nigdy tekst rozpoznania ani dźwięk.
import AVFoundation
import MOCore
import Speech

final class SFEngine: VoiceEngine {
  let kind: VoiceEngineKind
  private let onDevice: Bool
  private let sink: (VoiceInput) -> Void
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var recorder: Recorder?
  private var heardFirst = false
  private var finishing = false
  private var done = false
  private var lastPartial: String?
  /// Start silnika (ms `Touch.now`) — czas do ruszenia mikrofonu w logu.
  private var startedAt = 0.0

  /// `onDevice == false` = serwery Apple (tylko po `VoiceEnginePlan.make` ze zgodą).
  init(onDevice: Bool, sink: @escaping (VoiceInput) -> Void) {
    self.onDevice = onDevice
    self.kind = onDevice ? .sfDevice : .sfServer
    self.sink = sink
  }

  func start(locale: VoiceLocale, context: [String]) {
    guard let r = SFSpeechRecognizer(locale: Locale(identifier: locale.rawValue)) else {
      return fail(.noEngine, "brak rozpoznawania dla \(locale.rawValue)")
    }
    if onDevice && !r.supportsOnDeviceRecognition { return fail(.noEngine, "bez rozpoznawania na urządzeniu") }
    guard r.isAvailable else { return fail(.engineFailed, "rozpoznawanie niedostępne") }
    r.queue = .main
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    req.requiresOnDeviceRecognition = onDevice
    req.contextualStrings = context
    req.addsPunctuation = true
    req.taskHint = .dictation
    recognizer = r
    request = req
    task = r.recognitionTask(with: req) { [weak self] result, error in self?.recognized(result, error) }

    let rec = Recorder(keepSamples: false, maxSamples: 0)
    rec.onChunk = { [weak self, weak req] buf, peak, level in
      req?.append(buf)                                   // `append` wolno z dowolnego wątku
      DispatchQueue.main.async { self?.chunk(peak: peak, level: level) }
    }
    rec.onRestart = { [kind] n in DispatchQueue.main.async { log("voice.engine \(kind.rawValue) wejście audio zmienione (\(n))") } }
    rec.onBroken = { [weak self] b in DispatchQueue.main.async { self?.broken(b) } }
    recorder = rec
    startedAt = Touch.now()
    log("voice.engine \(kind.rawValue) start (\(locale.rawValue), słownik \(context.count))")
    rec.start { [weak self] st in DispatchQueue.main.async { self?.recorderStarted(st) } }
  }

  func finish() {
    guard !done, !finishing else { return }
    finishing = true
    // `endAudio` dopiero po zdjęciu podsłuchu (kolejka nagrywarki): ostatni bufor jest już w żądaniu.
    recorder?.stop { [weak self] _ in DispatchQueue.main.async { self?.request?.endAudio() } }
  }

  func cancel() {
    guard !done else { return }
    done = true
    recorder?.stop()
    task?.cancel()
    release()
  }

  // MARK: zdarzenia

  private func recorderStarted(_ st: Recorder.Start) {
    guard !done else { return }
    switch st {
    case .ok:                                            // `engineStarted` przy pierwszym buforze
      log("voice.engine \(kind.rawValue) mikrofon ruszył (\(max(0, Int((Touch.now() - startedAt).rounded()))) ms)")
    case .noInput: fail(.noMic, "brak wejścia audio")
    case let .failed(why): fail(.engineFailed, "mikrofon nie ruszył (\(why))")
    }
  }

  private func chunk(peak: Double, level: Double) {
    guard !done else { return }
    if !heardFirst {
      heardFirst = true
      sink(.engineStarted)
    }
    sink(.audio(peakDb: peak, level: level))
  }

  private func broken(_ b: Recorder.Broken) {
    guard !done, !finishing else { return }
    log("voice.engine \(kind.rawValue) mikrofon przerwał (\(VoiceEngines.describe(b))) — koniec nagrania")
    finish()
  }

  private func recognized(_ result: SFSpeechRecognitionResult?, _ error: Error?) {
    guard !done else { return }
    if let res = result {
      let text = res.bestTranscription.formattedString
      if res.isFinal {
        done = true
        recorder?.stop()
        log("voice.engine \(kind.rawValue) wynik (\(finishing ? "po stop" : "sam"), \(text.count) zn.)")
        release()
        sink(.result(text))
        return
      }
      lastPartial = text
      sink(.partial(text))
      return
    }
    guard let e = error as NSError? else { return }
    done = true
    recorder?.stop()
    log("voice.engine \(kind.rawValue) błąd \(SpeechErrorClass.logClass(domain: e.domain, code: e.code))\(finishing ? " po stop" : "")")
    let input = SpeechErrorClass.input(domain: e.domain, code: e.code, finishing: finishing, lastPartial: lastPartial)
    if let c = TelemetryErrorClass.speech(domain: e.domain, code: e.code, input: input) { Telemetry.noteError(site: .voice, class: c) }
    release()
    sink(input ?? .failed(.engineFailed))                 // anulowanie, którego most nie zlecił = awaria silnika
  }

  private func fail(_ code: VoiceErrorCode, _ why: String) {
    guard !done else { return }
    done = true
    recorder?.stop()
    task?.cancel()
    log("voice.engine \(kind.rawValue) — \(why) → \(code.rawValue)")
    release()
    sink(.failed(code))
  }

  private func release() {
    task = nil
    request = nil
    recognizer = nil
  }
}
