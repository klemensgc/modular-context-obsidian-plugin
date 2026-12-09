// Silnik dyktowania macOS 26 dla mostu głosu (D1 v2 §3.2–3.3 `DictationEngine`, §11; D1-02, D1-06; H-D1-12, H-D1-13,
// H-D1-15; K0-22, K0-32; WP2-26 = WP5-11b): SpeechAnalyzer + `DictationTranscriber` na urządzeniu — dźwięk zostaje
// na Macu, bez sieci; jedyny silnik Apple z polskim na urządzeniu (sonda D1 §0.2). Wszystkie symbole pod
// `@available(macOS 26, *)` przy celu `.macOS(.v14)`; `VoiceEngines.make` tworzy go tylko pod `#available`.
//   · moduł: `VoiceAssets.transcriber(locale)` = `DictationTranscriber(locale:, preset: .progressiveLongDictation)` —
//     ten sam preset co odczyt stanu zasobu w `Permissions` (wyniki zmienne = `partial`, interpunkcja);
//   · start: `AssetInventory.status` jeszcze raz (zasób mógł zniknąć od `__mo`) — inny niż `installed` →
//     `model-missing` (i ponowny odczyt stanu dla `__moCaps`); język zarezerwowany dla aplikacji
//     (`VoiceAssets.reserve`; bez rezerwacji analizator odmawia modułu, `assetLocaleNotAllocated`) — odmowa →
//     `model-missing` i ponowny odczyt stanu (zasób niezarezerwowany = `supported`, łańcuch idzie dalej); potem od razu
//     `Recorder` (16 kHz mono Float32, ten sam
//     co SF i whisper) i równolegle przygotowanie analizatora: format z `SpeechAnalyzer.bestAvailableAudioFormat
//     (compatibleWith:considering:)`, słownik `{voice:"start", context}` jako `AnalysisContext.contextualStrings
//     [.general]` (D1-06; odmowa słownika nie zatrzymuje nagrania), `prepareToAnalyze`, `start(inputSequence:)`;
//     bufory sprzed gotowości analizatora czekają w `DictationFeed` (pierwsze słowa nie giną, limit uzbrajania
//     automatu liczy się od pierwszego bufora, nie od wczytania modelu); konwersja `AVAudioConverter` na wątku audio;
//   · wyniki `transcriber.results` → `DictationTranscript` (ostateczne dopisywane, zmienny zastępowany) → `partial`
//     (automat tnie do co ≥150 ms);
//   · `finish` → nagrywarka staje, wejście zamknięte, `finalizeAndFinishThroughEndOfInput()` → koniec `results` =
//     `result` (z nieustalonym ogonem); czekanie ogranicza automat (`finishLimitMs` 2 min);
//   · błąd analizatora albo wyników → `SpeechErrorClass` (po „stop” słowa do tej pory są wynikiem, reszta →
//     `engine-failed`); wejście audio zniknęło / za dużo zmian → koniec jak „stop” (jak `SFEngine`);
//   · `cancel` → `cancelAndFinishNow()`, bez wyniku.
// Zgoda Rozpoznawanie mowy: HIPOTEZA H-D1-15 (`VoiceLogic.dictationNeedsSpeechAccess == false`) — most o nią nie
// prosi; klucz `NSSpeechRecognitionUsageDescription` w `Info.plist` i tak wymagany (bez niego `no-engine`, bo TCC
// zakończyłby proces, gdyby hipoteza była fałszywa). Wywołania i `sink` na wątku głównym. Log tylko klasami (K0-32):
// silnik, język, kody błędów, liczby — nigdy tekst rozpoznania, słownik ani dźwięk.
import AVFoundation
import MOCore
import Speech

@available(macOS 26, *)
final class DictationEngine: VoiceEngine {
  let kind = VoiceEngineKind.dictation
  private let sink: (VoiceInput) -> Void
  private var recorder: Recorder?
  private var analyzer: SpeechAnalyzer?
  private var feed: DictationFeed?
  private var reader: Task<Void, Never>?
  private var transcript = DictationTranscript()
  private var lastPartial = ""
  private var heardFirst = false
  /// `analyzer.start(inputSequence:)` za nami.
  private var analyzing = false
  /// Podsłuch zdjęty po „stop”, wejście zamknięte.
  private var inputEnded = false
  private var finishing = false
  private var done = false
  /// Start silnika (ms `Touch.now`): etapy startu w logu z czasem — przy przekroczeniu limitu uzbrajania widać, który
  /// etap nie wrócił (zasób, mikrofon, analizator).
  private var startedAt = 0.0

  init(sink: @escaping (VoiceInput) -> Void) {
    self.sink = sink
  }

  func start(locale: VoiceLocale, context: [String]) {
    guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
      return fail(.noEngine, "brak NSSpeechRecognitionUsageDescription w Info.plist")
    }
    let module = VoiceAssets.transcriber(locale)
    startedAt = Touch.now()
    log("voice.engine dictation start (\(locale.rawValue), słownik \(context.count))")
    let ref = DictationRef(self)
    Task {
      let state = Permissions.assetState(await AssetInventory.status(forModules: [module]))
      let refused = state == .installed ? await VoiceAssets.reserve(locale) : nil
      DispatchQueue.main.async {
        ref.engine?.checked(state, refused: refused, module: module, locale: locale, context: context)
      }
    }
  }

  func finish() {
    guard !done, !finishing else { return }
    finishing = true
    guard let rec = recorder else { return }              // stan zasobu w toku: `checked` zakończy
    rec.stop { [weak self] _ in DispatchQueue.main.async { self?.inputStopped() } }
  }

  func cancel() {
    guard !done else { return }
    done = true
    recorder?.stop()
    stopAnalysis()
    release()
  }

  // MARK: start

  private func checked(_ state: AssetState, refused: String?, module: DictationTranscriber, locale: VoiceLocale,
                       context: [String]) {
    guard !done else { return }
    guard state == .installed else {
      _ = Permissions.shared.dictationAsset(locale)       // `__mo.voiceInfo` mogło się zestarzeć → odczyt i `__moCaps`
      return fail(.modelMissing, "zasób \(locale.rawValue) — \(state.rawValue)")
    }
    if let refused {
      _ = Permissions.shared.dictationAsset(locale)       // odczyt powtórzy rezerwację; odmowa → `supported` w `__mo`
      return fail(.modelMissing, "zasób \(locale.rawValue) — rezerwacja języka odrzucona (\(refused))")
    }
    guard !finishing else { return fail(.nothingHeard, "stop przed startem nagrania") }
    log("voice.engine dictation zasób gotowy (\(sinceStart()) ms)")
    let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let feed = DictationFeed(continuation)
    let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .lingering))
    self.feed = feed
    self.analyzer = analyzer
    let ref = DictationRef(self)
    reader = Task {
      do {
        for try await r in module.results {
          let text = String(r.text.characters)
          let isFinal = r.isFinal
          DispatchQueue.main.async { ref.engine?.recognized(text, isFinal: isFinal) }
        }
        DispatchQueue.main.async { ref.engine?.ended(nil) }
      } catch {
        let e = DictationError(error)
        DispatchQueue.main.async { ref.engine?.ended(e) }
      }
    }

    let rec = Recorder(keepSamples: false, maxSamples: 0)
    rec.onChunk = { [weak self] buf, peak, level in
      feed.append(buf)                                   // wątek audio; konwersja i kolejka w `DictationFeed`
      DispatchQueue.main.async { self?.chunk(peak: peak, level: level) }
    }
    rec.onRestart = { n in DispatchQueue.main.async { log("voice.engine dictation wejście audio zmienione (\(n))") } }
    rec.onBroken = { [weak self] b in DispatchQueue.main.async { self?.broken(b) } }
    recorder = rec
    rec.start { [weak self] st in DispatchQueue.main.async { self?.recorderStarted(st) } }

    Task {
      let failure = await DictationEngine.prepare(analyzer, module: module, feed: feed, input: stream, context: context)
      DispatchQueue.main.async { ref.engine?.prepared(failure) }
    }
  }

  /// Przygotowanie analizatora (poza wątkiem głównym); nil = analizuje, inaczej klasa błędu do logu.
  private static func prepare(_ analyzer: SpeechAnalyzer, module: DictationTranscriber, feed: DictationFeed,
                              input: AsyncStream<AnalyzerInput>, context: [String]) async -> String? {
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: Recorder.format) else {
      return "brak formatu analizatora"
    }
    guard feed.setFormat(format) else { return "konwerter \(Int(format.sampleRate)) Hz" }
    if !context.isEmpty {
      let ctx = AnalysisContext()
      ctx.contextualStrings[.general] = context
      do {
        try await analyzer.setContext(ctx)
      } catch {
        let c = DictationError(error).logClass
        DispatchQueue.main.async { log("voice.engine dictation słownik pominięty (\(c))") }
      }
    }
    do {
      try await analyzer.prepareToAnalyze(in: format)
      try await analyzer.start(inputSequence: input)
    } catch {
      return DictationError(error).logClass
    }
    return nil
  }

  private func prepared(_ failure: String?) {
    guard !done else { return }
    if let failure { return fail(.engineFailed, "analizator nie ruszył (\(failure))") }
    log("voice.engine dictation analizator gotowy (\(sinceStart()) ms)")
    analyzing = true
    if inputEnded { finalize() }
  }

  // MARK: zdarzenia

  private func recorderStarted(_ st: Recorder.Start) {
    guard !done else { return }
    switch st {
    case .ok: log("voice.engine dictation mikrofon ruszył (\(sinceStart()) ms)")   // `engineStarted` przy pierwszym buforze
    case .noInput: fail(.noMic, "brak wejścia audio")
    case let .failed(why): fail(.engineFailed, "mikrofon nie ruszył (\(why))")
    }
  }

  private func sinceStart() -> Int { max(0, Int((Touch.now() - startedAt).rounded())) }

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
    log("voice.engine dictation mikrofon przerwał (\(VoiceEngines.describe(b))) — koniec nagrania")
    finish()
  }

  /// Podsłuch zdjęty: ostatni bufor jest już w `feed`.
  private func inputStopped() {
    guard !done else { return }
    inputEnded = true
    feed?.close()
    if analyzing { finalize() }
  }

  private func finalize() {
    guard let a = analyzer else { return }
    let ref = DictationRef(self)
    Task {
      do {
        try await a.finalizeAndFinishThroughEndOfInput()  // koniec `results` → `ended(nil)`
      } catch {
        let e = DictationError(error)
        DispatchQueue.main.async { ref.engine?.ended(e) }
      }
    }
  }

  private func recognized(_ text: String, isFinal: Bool) {
    guard !done else { return }
    transcript.add(text, isFinal: isFinal)
    let t = transcript.text
    guard t != lastPartial else { return }
    lastPartial = t
    sink(.partial(t))
  }

  /// Koniec wyników: po „stop” (albo gdy analizator skończył sam) — tekst; błąd → klasa.
  private func ended(_ error: DictationError?) {
    guard !done else { return }
    done = true
    recorder?.stop()
    let text = transcript.text
    if let e = error {
      log("voice.engine dictation błąd \(e.logClass)\(finishing ? " po stop" : "")")
      stopAnalysis()
      release()
      let input = SpeechErrorClass.input(domain: e.domain, code: e.code, finishing: finishing, lastPartial: text)
      if let c = TelemetryErrorClass.speech(domain: e.domain, code: e.code, input: input) { Telemetry.noteError(site: .voice, class: c) }
      sink(input ?? .failed(.engineFailed))               // anulowanie, którego most nie zlecił = awaria silnika
      return
    }
    log("voice.engine dictation wynik (\(finishing ? "po stop" : "sam"), \(text.count) zn.)")
    if !finishing { stopAnalysis() }
    release()
    sink(.result(text))
  }

  private func fail(_ code: VoiceErrorCode, _ why: String) {
    guard !done else { return }
    done = true
    recorder?.stop()
    stopAnalysis()
    log("voice.engine dictation — \(why) → \(code.rawValue)")
    release()
    sink(.failed(code))
  }

  /// Wejście zamknięte bez czekających buforów, analizator przerwany, czytanie wyników zakończone.
  private func stopAnalysis() {
    feed?.abort()
    reader?.cancel()
    if let a = analyzer { Task { await a.cancelAndFinishNow() } }
  }

  private func release() {
    reader = nil
    analyzer = nil
    feed = nil
  }
}

/// Słaby uchwyt silnika dla zadań w tle: powrót zawsze przez główną kolejkę, tam `engine` czytany i używany.
@available(macOS 26, *)
private struct DictationRef: @unchecked Sendable {
  weak var engine: DictationEngine?
  init(_ e: DictationEngine) { engine = e }
}

/// Domena i kod błędu `Speech` (bez opisu — opis błędu może nieść fragment nagrania, K0-32).
private struct DictationError: Sendable {
  let domain: String
  let code: Int
  init(_ error: Error) {
    let e = error as NSError
    domain = e.domain
    code = e.code
  }
  var logClass: String { SpeechErrorClass.logClass(domain: domain, code: code) }
}

/// Wejście analizatora z wątku audio: bufory `Recorder.format` → format analizatora (`AVAudioConverter`, gdy inny).
/// Do ustalenia formatu bufory czekają w kolejności; zamknięcie przed ustaleniem formatu kończy strumień zaraz po
/// oddaniu czekających. Wszystko pod zamkiem (wątek audio, zadanie przygotowania, wątek główny).
@available(macOS 26, *)
final class DictationFeed: @unchecked Sendable {
  private let lock = NSLock()
  private let continuation: AsyncStream<AnalyzerInput>.Continuation
  private var target: AVAudioFormat?
  private var converter: AVAudioConverter?
  private var waiting: [AVAudioPCMBuffer] = []
  private var closed = false
  private var finished = false

  init(_ continuation: AsyncStream<AnalyzerInput>.Continuation) {
    self.continuation = continuation
  }

  /// Bufor z nagrywarki (wątek audio).
  func append(_ buf: AVAudioPCMBuffer) {
    lock.lock(); defer { lock.unlock() }
    guard !closed else { return }
    if target == nil { waiting.append(buf); return }
    yield(buf)
  }

  /// Format analizatora; false = konwersja z `Recorder.format` niemożliwa.
  func setFormat(_ format: AVAudioFormat) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !finished else { return true }
    if format != Recorder.format {
      guard let c = AVAudioConverter(from: Recorder.format, to: format) else { return false }
      converter = c
    }
    target = format
    for b in waiting { yield(b) }
    waiting = []
    if closed { finishLocked() }
    return true
  }

  /// Koniec wejścia po zdjęciu podsłuchu (strumień kończy się teraz albo po ustaleniu formatu).
  func close() {
    lock.lock(); defer { lock.unlock() }
    closed = true
    if target != nil { finishLocked() }
  }

  /// Anulowanie: koniec strumienia bez czekających buforów.
  func abort() {
    lock.lock(); defer { lock.unlock() }
    closed = true
    waiting = []
    finishLocked()
  }

  private func finishLocked() {
    guard !finished else { return }
    finished = true
    continuation.finish()
  }

  private func yield(_ buf: AVAudioPCMBuffer) {
    guard !finished else { return }
    guard let c = converter, let t = target else {
      continuation.yield(AnalyzerInput(buffer: buf))
      return
    }
    let capacity = AVAudioFrameCount(Double(buf.frameLength) * t.sampleRate / buf.format.sampleRate) + 64
    guard let out = AVAudioPCMBuffer(pcmFormat: t, frameCapacity: capacity) else { return }
    var fed = false
    var err: NSError?
    let st = c.convert(to: out, error: &err) { _, status in
      if fed { status.pointee = .noDataNow; return nil }
      fed = true
      status.pointee = .haveData
      return buf
    }
    guard st != .error, out.frameLength > 0 else { return }
    continuation.yield(AnalyzerInput(buffer: out))
  }
}
