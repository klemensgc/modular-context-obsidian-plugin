// Głos Glauki z ElevenLabs (GLOS, 14.11): `CloudSpeaking` dla `RoutedSpeech` (MOCore, `CloudSpeech.swift`).
// `POST https://api.elevenlabs.io/v1/text-to-speech/{voice}/stream?output_format=pcm_24000`, model `eleven_v4_turbo`,
// strumień PCM 16-bit LE 24 kHz mono → bufory ok. 100 ms (`PCMChunker`) → `AVAudioPlayerNode` w `AVAudioEngine`
// (mikser sam przelicza 24 kHz na częstotliwość wyjścia). Pierwszy dźwięk po pierwszym buforze, nie po całości.
//   · klucz: tylko w nagłówku `xi-api-key` tego jednego żądania (podaje `RoutedSpeech` z `KeyVault` przy każdej
//     wypowiedzi), w pamięci do końca wypowiedzi; sesja `ephemeral` bez cache HTTP i ciasteczek — nic na dysku;
//   · `stop()` (nowa wypowiedź, klik w głośnik, start nagrania R4, wyłącznik): anuluje żądanie, opróżnia kolejkę
//     buforów i zatrzymuje silnik dźwięku od razu;
//   · błędy: brak pierwszego bajtu w `ElevenLabsTTS.firstAudioTimeoutMs`, sieć, HTTP ≠ 200 → `.failed(klasa,
//     started:)`; przed pierwszym dźwiękiem `RoutedSpeech` mówi to samo głosem Maca; 400/422 z `language_code` →
//     jedno ponowienie bez niego (model, który pola nie zna);
//   · krótki cache (`SpeechAudioCache`, pamięć procesu): pełny dźwięk zdań do 160 znaków, powtórka gra bez sieci.
// Głos: `ElevenLabsTTS.glaukaVoiceID` albo `defaults write com.receptionos.moduleone voice.elevenlabs.voiceId <id>`
// (do odsłuchu właściciela; tylko identyfikator głosu, nie sekret). Log tylko klasami: kody, czasy, liczby bajtów —
// nigdy tekst ani klucz. Wątek główny (delegat sesji na `OperationQueue.main`).
import AVFoundation
import MOCore

final class ElevenLabsSpeaker: NSObject, CloudSpeaking, URLSessionDataDelegate, @unchecked Sendable {   // wątek główny
  static let voiceDefaultsKey = "voice.elevenlabs.voiceId"
  var log: ((String) -> Void)?

  private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(ElevenLabsTTS.sampleRate),
                                     channels: 1, interleaved: false)!
  private let cache = SpeechAudioCache()
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var current: Utterance?

  private lazy var session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.urlCache = nil
    c.httpCookieStorage = nil
    c.httpShouldSetCookies = false
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.timeoutIntervalForRequest = 10
    c.timeoutIntervalForResource = 30
    c.waitsForConnectivity = false
    return URLSession(configuration: c, delegate: self, delegateQueue: .main)
  }()

  private final class Utterance {
    let text: String
    let language: String
    var key: String
    let voiceID: String
    let cacheKey: String
    var done: ((CloudSpeechEnd) -> Void)?
    var task: URLSessionDataTask?
    var status: Int?
    var chunker = PCMChunker()
    var includeLanguage = true
    var started = false
    var scheduled = 0
    var played = 0
    var completed = false
    var collected: Data?
    var bytes = 0
    var firstAudio: DispatchWorkItem?
    let t0 = DispatchTime.now().uptimeNanoseconds

    init(text: String, language: String, key: String, voiceID: String, done: @escaping (CloudSpeechEnd) -> Void) {
      self.text = text
      self.language = language
      self.key = key
      self.voiceID = voiceID
      cacheKey = SpeechAudioCache.key(text: text, language: language, voiceID: voiceID)
      self.done = done
    }

    var ms: UInt64 { (DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000 }
  }

  var voiceID: String { ElevenLabsTTS.voiceID(UserDefaults.standard.string(forKey: ElevenLabsSpeaker.voiceDefaultsKey)) }

  // MARK: CloudSpeaking

  func speak(_ text: String, language: String, key: String, done: @escaping (CloudSpeechEnd) -> Void) {
    stop()
    let u = Utterance(text: text, language: language, key: key, voiceID: voiceID, done: done)
    current = u
    if let pcm = cache.get(u.cacheKey) {
      log?("speech.cloud cache bytes=\(pcm.count)")
      u.completed = true
      guard schedule(pcm, u) else { return end(u, .failed(.audio, started: false)) }
      return
    }
    if SpeechAudioCache.cacheable(text) { u.collected = Data() }
    request(u)
  }

  func stop() {
    if let u = current {
      current = nil
      u.task?.cancel()
      end(u, .cancelled)
    }
    player?.stop()
    if engine?.isRunning == true { engine?.stop() }
  }

  // MARK: żądanie

  /// Tylko uprząż testu głosu (WP-GLAUKA-ROZMOWA §13.1, atrapa serwera na 127.0.0.1): adres zamiast
  /// `api.elevenlabs.io`. Ustawiane wyłącznie kodem uprzęży, nigdy z ustawień ani zmiennych środowiska.
  var testEndpoint: URL?

  private func request(_ u: Utterance) {
    var r = ElevenLabsTTS.request(text: u.text, language: u.language, key: u.key, voiceID: u.voiceID,
                                  includeLanguage: u.includeLanguage)
    if let e = testEndpoint, e.host == "127.0.0.1", var c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false) {
      c.scheme = "http"
      c.host = "127.0.0.1"
      c.port = e.port
      r.url = c.url
    }
    let t = session.dataTask(with: r)
    u.task = t
    u.status = nil
    u.firstAudio?.cancel()
    let w = DispatchWorkItem { [weak self, weak u] in
      guard let self, let u, self.current === u, !u.started else { return }
      u.task?.cancel()
      self.log?("speech.cloud timeout ms=\(u.ms)")
      self.end(u, .failed(.timeout, started: false))
    }
    u.firstAudio = w
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ElevenLabsTTS.firstAudioTimeoutMs), execute: w)
    t.resume()
  }

  func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let u = current, u.task === dataTask else { return completionHandler(.cancel) }
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    u.status = code
    completionHandler(code == 200 ? .allow : .cancel)
  }

  func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard let u = current, u.task === dataTask, u.status == 200 else { return }
    u.bytes += data.count
    if u.collected != nil {
      u.collected?.append(data)
      if (u.collected?.count ?? 0) > cache.maxBytes { u.collected = nil }
    }
    for chunk in u.chunker.push(data) {
      guard schedule(chunk, u) else {
        u.task?.cancel()
        return end(u, .failed(.audio, started: u.started))
      }
    }
  }

  func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let u = current, u.task === task else { return }
    let status = u.status ?? 0
    if status != 0 && status != 200 {
      let f = ElevenLabsTTS.failure(status: status)
      if f == .request && u.includeLanguage && !u.started {
        log?("speech.cloud http=\(status) retry-without-language")
        u.includeLanguage = false
        u.chunker = PCMChunker()
        return request(u)
      }
      log?("speech.cloud http=\(status) ms=\(u.ms)")
      return end(u, .failed(f, started: u.started))
    }
    if let e = error as NSError? {
      let f: CloudSpeechFailure = e.code == NSURLErrorTimedOut ? .timeout : .network
      log?("speech.cloud error=\(f.rawValue) code=\(e.code) ms=\(u.ms)")
      return end(u, .failed(f, started: u.started))
    }
    if let rest = u.chunker.flush(), !schedule(rest, u) { return end(u, .failed(.audio, started: u.started)) }
    u.completed = true
    log?("speech.cloud ok bytes=\(u.bytes) ms=\(u.ms)")
    if let all = u.collected, !all.isEmpty { cache.put(u.cacheKey, all) }
    u.collected = nil
    checkDone(u)
  }

  // MARK: odtwarzanie

  private func ensureEngine() -> Bool {
    if engine == nil {
      let e = AVAudioEngine()
      let p = AVAudioPlayerNode()
      e.attach(p)
      e.connect(p, to: e.mainMixerNode, format: format)
      engine = e
      player = p
    }
    guard let e = engine else { return false }
    if !e.isRunning {
      do { try e.start() } catch {
        log?("speech.cloud audio-start failed")
        return false
      }
    }
    return true
  }

  /// Bufor PCM 16-bit LE → Float32 do odtwarzacza. false = silnik dźwięku nie ruszył.
  private func schedule(_ pcm: Data, _ u: Utterance) -> Bool {
    let frames = pcm.count / 2
    guard frames > 0 else { return true }
    guard ensureEngine(), let p = player,
          let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
          let dst = buf.floatChannelData?[0] else { return false }
    buf.frameLength = AVAudioFrameCount(frames)
    pcm.withUnsafeBytes { raw in
      for i in 0..<frames {
        dst[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
      }
    }
    u.scheduled += 1
    p.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self, weak u] _ in
      DispatchQueue.main.async {
        guard let self, let u else { return }
        u.played += 1
        self.checkDone(u)
      }
    }
    if !u.started {
      u.started = true
      u.firstAudio?.cancel()
      log?("speech.cloud first-audio ms=\(u.ms)")
      p.play()
    }
    return true
  }

  private func checkDone(_ u: Utterance) {
    guard current === u, u.completed, u.played >= u.scheduled else { return }
    end(u, u.scheduled > 0 ? .finished : .failed(.server, started: false))
  }

  private func end(_ u: Utterance, _ e: CloudSpeechEnd) {
    if current === u {
      current = nil
      player?.stop()
      if engine?.isRunning == true { engine?.stop() }
    }
    u.firstAudio?.cancel()
    u.firstAudio = nil
    u.key = ""
    u.collected = nil
    let d = u.done
    u.done = nil
    d?(e)
  }
}
