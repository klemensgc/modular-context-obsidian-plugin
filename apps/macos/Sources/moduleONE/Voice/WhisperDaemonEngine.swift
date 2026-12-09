// Silnik whisper przez demona dla mostu głosu (D1 v2 §3.1, §3.3, §3.5; D1-04, D1-05; K0-22; WP2-25 = WP5-11a).
// Nagranie w aplikacji (`Recorder`: 16 kHz mono Int16 w pamięci, najwyżej 29 s + 0,5 s), po „stop” WAV RIFF PCM 16 bit
// (`wav`) jako `{audio:<base64>, mimeType:"audio/wav"}` do `POST /api/commander/transcribe` lokalnego demona —
// to samo żądanie i odczyt odpowiedzi co dyktowanie trybu Pulpit (`zadanieTranskrypcji`, `wyslijDoTranskrypcji`,
// `sesjaDockd` z `DyktowanieLogika.swift`: `X-MC-Dock: 1`, JSON, bez `Origin`, bez proxy i ciasteczek, limit 110 s).
// Adres = port strony tablicy (`BoardWebConfig.origin`, ten sam demon co `/api/capabilities`), wyłącznie host lokalny
// (`adresTranskrypcji`; inny host → `VoiceEnginePlan` `whisper-unavailable`, dźwięk nie wychodzi). Demon przyjmuje
// WAV bez ffmpeg, gdy ma whisper-cli i model (`commander.transcriptionWav`); język nagrania idzie w polu `language`
// (przełącznik kapsuły Glauki), a bez niego usługa bierze ustawienie globalne (K0-14).
// Bez wyników częściowych i bez słownika (whisper-cli nie przyjmuje go z tej trasy). Odpowiedź →
// `VoiceTranscription.input` (503/brak demona → `whisper-unavailable`, 422 → `nothing-heard`, reszta → `engine-failed`).
// Długość limitu pilnuje automat (`VoiceEngineKind.whisper.maxMs` = 29 s). Mikrofon zniknął w trakcie → wysyłka tego,
// co nagrano (jak „stop” po stronie silnika). Kodowanie WAV i base64 (ok. 1,2 MB dla 29 s) na kolejce nagrywarki.
// Wywołania i `sink` na wątku głównym. Log tylko klasami i liczbami (K0-32): sekundy nagrania, kod wyniku, czas —
// nigdy próbki, base64 ani tekst transkrypcji.
import AVFoundation
import Foundation
import MOCore

/// Nagrywarka silnika: `Recorder` albo atrapa bez mikrofonu (testy).
protocol WhisperRecording: AnyObject {
  var onChunk: ((AVAudioPCMBuffer, _ peakDb: Double, _ level: Double) -> Void)? { get set }
  var onRestart: ((Int) -> Void)? { get set }
  var onBroken: ((Recorder.Broken) -> Void)? { get set }
  func start(_ done: @escaping (Recorder.Start) -> Void)
  func stop(_ done: (([Int16]) -> Void)?)
}

extension Recorder: WhisperRecording {}

final class WhisperDaemonEngine: VoiceEngine {
  /// Nowa nagrywarka z górną granicą liczby próbek.
  typealias MakeRecorder = (_ maxSamples: Int) -> WhisperRecording
  /// Wysyłka gotowego żądania do usługi; wynik na dowolnej kolejce.
  typealias Post = (URLRequest, @escaping (WynikTranskrypcji) -> Void) -> URLSessionDataTask?

  let kind = VoiceEngineKind.whisper
  /// Wspólna sesja HTTP do demona (bez pamięci podręcznej, ciasteczek i proxy).
  static let http = sesjaDockd()

  private let address: URL
  private let sink: (VoiceInput) -> Void
  private let makeRecorder: MakeRecorder
  private let post: Post
  private var recorder: WhisperRecording?
  private var request: URLSessionDataTask?
  private var heardFirst = false
  /// Język tego nagrania (`pl`/`en`) z `start(locale:)`: przełącznik w kapsule Glauki wybiera go dla jednego nagrania.
  private var language: String?
  private var finishing = false
  private var done = false

  /// `address` = `adresTranskrypcji(strona:)` strony tablicy (tylko host lokalny).
  init(address: URL, sink: @escaping (VoiceInput) -> Void,
       makeRecorder: @escaping MakeRecorder = { Recorder(keepSamples: true, maxSamples: $0) },
       post: @escaping Post = { wyslijDoTranskrypcji($0, sesja: WhisperDaemonEngine.http, koniec: $1) }) {
    self.address = address
    self.sink = sink
    self.makeRecorder = makeRecorder
    self.post = post
  }

  /// `locale` idzie z nagraniem jako jego język; `context` bez użycia (whisper bez słownika).
  func start(locale: VoiceLocale, context: [String]) {
    language = locale == .enUS ? "en" : "pl"
    let rec = makeRecorder(VoiceTranscription.maxSamples(.whisper))
    rec.onChunk = { [weak self] _, peak, level in DispatchQueue.main.async { self?.chunk(peak: peak, level: level) } }
    rec.onRestart = { n in DispatchQueue.main.async { log("voice.engine whisper wejście audio zmienione (\(n))") } }
    rec.onBroken = { [weak self] b in DispatchQueue.main.async { self?.broken(b) } }
    recorder = rec
    log("voice.engine whisper start")
    rec.start { [weak self] st in DispatchQueue.main.async { self?.recorderStarted(st) } }
  }

  func finish() {
    guard !done, !finishing, let rec = recorder else { return }
    finishing = true
    let address = self.address
    let language = self.language
    rec.stop { [weak self] samples in
      // Kolejka nagrywarki: WAV i JSON z base64 poza wątkiem głównym.
      let seconds = Double(samples.count) / Double(DYKT_HZ)
      let req = samples.isEmpty ? nil : zadanieTranskrypcji(adres: address, wavDane: wav(samples), jezyk: language)
      DispatchQueue.main.async { self?.send(req, seconds: seconds) }
    }
  }

  func cancel() {
    guard !done else { return }
    done = true
    recorder?.stop(nil)
    request?.cancel()
    request = nil
  }

  // MARK: zdarzenia

  private func recorderStarted(_ st: Recorder.Start) {
    guard !done else { return }
    switch st {
    case .ok: break                                      // `engineStarted` przy pierwszym buforze
    case .noInput: fail(.noMic, "brak wejścia audio")
    case let .failed(why): fail(.engineFailed, "mikrofon nie ruszył (\(why))")
    }
  }

  private func chunk(peak: Double, level: Double) {
    guard !done, !finishing else { return }
    if !heardFirst {
      heardFirst = true
      sink(.engineStarted)
    }
    sink(.audio(peakDb: peak, level: level))
  }

  private func broken(_ b: Recorder.Broken) {
    guard !done, !finishing else { return }
    log("voice.engine whisper mikrofon przerwał (\(VoiceEngines.describe(b))) — wysyłam nagrane")
    finish()
  }

  private func send(_ req: URLRequest?, seconds: Double) {
    guard !done else { return }
    guard let req else { return fail(.nothingHeard, "puste nagranie") }
    let t0 = Touch.now()
    log("voice.engine whisper → demon (\(String(format: "%.1f", seconds)) s nagrania)")
    request = post(req) { [weak self] w in
      let input = VoiceTranscription.input(w)
      DispatchQueue.main.async {
        guard let self, !self.done else { return }
        self.done = true
        self.request = nil
        log("voice.engine whisper ← demon \(VoiceEngines.describe(input)) w \(Int(Touch.now() - t0)) ms")
        self.sink(input ?? .failed(.engineFailed))         // anulowanie, którego most nie zlecił (499) = awaria
      }
    }
  }

  private func fail(_ code: VoiceErrorCode, _ why: String) {
    guard !done else { return }
    done = true
    recorder?.stop(nil)
    request?.cancel()
    request = nil
    log("voice.engine whisper — \(why) → \(code.rawValue)")
    sink(.failed(code))
  }
}
