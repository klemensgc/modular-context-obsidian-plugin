// Nagrywanie dla mostu głosu (D1 v2 §3.3 `Recorder`; WP2-25 = WP5-11a). `Nagrywarka` trybu Pulpit
// (`Pulpit/Dyktowanie.swift`) przeniesiona do silników tablicy, ta sama mechanika:
//   · `AVAudioEngine.inputNode.installTap` (bufor 4096, `format: nil` = bieżący format wejścia) → `AVAudioConverter`
//     do 16 kHz mono Float32 (downmix) — jeden format dla wszystkich silników niezależnie od urządzenia: SF dostaje
//     bufor 16 kHz (`onChunk`), whisper — próbki Int16 w pamięci (`keepSamples`, `doInt16`), obcięte do `maxSamples`
//     (`VoiceTranscription.maxSamples`: limit silnika + 0,5 s, whisper ≤ 30 s, czego wymaga demon);
//   · na każdy bufor szczyt okna w dBFS (`szczytGlosnosciDb`, bramka ciszy automatu) i poziom 0…1 (`poziomGlosnosci`);
//   · start, stop i restart na własnej szeregowej kolejce (uruchomienie urządzenia Bluetooth trwa do 1–2 s, wątek
//     główny obsługuje dotyk); blok podsłuchu na wątku audio, próbki pod zamkiem;
//   · zmiana konfiguracji wejścia (AirPods A2DP → HFP zmienia częstotliwość, inne urządzenie domyślne) zatrzymuje silnik
//     audio: nowy podsłuch w nowym formacie i start, nagrane próbki zostają; po `Recorder.maxRestarts` zmianach albo
//     gdy wejście zniknęło — `onBroken`;
//   · brak wejścia (0 kanałów) → `.noInput` (`no-mic`); błąd startu urządzenia (zajęte, odmowa HAL) → `.failed` z klasą
//     (domena i kod) do logu — silnik zgłasza `engine-failed`.
// Zgoda Mikrofon: prosi `VoiceBridge` przez `Permissions` przed pierwszym startem (bez klucza
// `NSMicrophoneUsageDescription` w `Info.plist` TCC kończy proces — `VoiceBridge` nie startuje wtedy nagrania).
// Nic tu nie loguje: klasy i liczby loguje silnik (K0-32 — nigdy próbki ani tekst).
import AVFoundation
import MOCore

final class Recorder {
  enum Start: Equatable {
    case ok
    /// Wejście audio bez kanałów (Mac mini bez mikrofonu, odłączony zestaw).
    case noInput
    /// Klasa błędu do logu (domena i kod).
    case failed(String)
  }

  enum Broken: Equatable {
    /// Wejście audio zniknęło w trakcie nagrania.
    case inputGone
    /// Za dużo zmian konfiguracji (`maxRestarts`).
    case tooManyChanges(Int)
    /// Restart po zmianie konfiguracji nie wyszedł (klasa do logu).
    case restartFailed(String)
  }

  /// Najwięcej restartów po zmianie konfiguracji w jednym nagraniu (jak `NAGRYWARKA_RESTARTY` Pulpitu).
  static let maxRestarts = 4

  /// Z wątku audio: bufor 16 kHz mono Float32, szczyt okna (dBFS) i poziom 0…1.
  var onChunk: ((AVAudioPCMBuffer, _ peakDb: Double, _ level: Double) -> Void)?
  /// Z kolejki nagrywarki: numer restartu po zmianie konfiguracji.
  var onRestart: ((Int) -> Void)?
  /// Z kolejki nagrywarki: nagrywanie nie może trwać dalej.
  var onBroken: ((Broken) -> Void)?

  /// Format wyjścia (16 kHz mono Float32, nieprzeplatany).
  static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(DYKT_HZ), channels: 1, interleaved: false)!

  private let queue = DispatchQueue(label: "moduleONE.voice.audio", qos: .userInitiated)
  private let engine = AVAudioEngine()
  private let lock = NSLock()
  private let keepSamples: Bool
  private let maxSamples: Int
  private var samples: [Int16] = []
  // Tylko kolejka:
  private var observer: NSObjectProtocol?
  private var stopped = false
  private var restarts = 0
  /// Podsłuch założony (bez niego `stop` nie dotyka `inputNode` — samo utworzenie węzła wejścia budzi urządzenie).
  private var tapped = false

  /// `keepSamples` = próbki Int16 w pamięci (whisper); `maxSamples` = górna granica liczby próbek.
  init(keepSamples: Bool, maxSamples: Int) {
    self.keepSamples = keepSamples
    self.maxSamples = max(0, maxSamples)
  }

  /// Start; `done` raz, na kolejce nagrywarki. Po `stop` — `.failed("zatrzymana")`.
  func start(_ done: @escaping (Start) -> Void) {
    queue.async {
      guard !self.stopped else { done(.failed("zatrzymana")); return }
      if self.keepSamples { self.lock.lock(); self.samples.reserveCapacity(self.maxSamples); self.lock.unlock() }
      // Obserwator przed startem: zmiana konfiguracji wywołana samym startem (AirPods) też dociera.
      self.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: self.engine,
                                                             queue: nil) { [weak self] _ in
        guard let self else { return }
        self.queue.async { self.afterChange() }
      }
      let r = self.run()
      if r != .ok { self.halt() }
      done(r)
    }
  }

  /// Zatrzymanie (wielokrotne bez szkody); `done` dostaje nagrane próbki (puste bez `keepSamples`), na kolejce
  /// nagrywarki — po zdjęciu podsłuchu, więc żaden bufor nie przyjdzie już po nim.
  func stop(_ done: (([Int16]) -> Void)? = nil) {
    queue.async {
      self.halt()
      self.lock.lock(); let s = self.samples; self.samples = []; self.lock.unlock()
      done?(s)
    }
  }

  // MARK: tylko kolejka

  private func run() -> Start {
    let input = engine.inputNode
    let src = input.outputFormat(forBus: 0)
    guard src.channelCount > 0, src.sampleRate > 0 else { return .noInput }
    let dst = Recorder.format
    guard let converter = AVAudioConverter(from: src, to: dst) else { return .failed("konwerter \(Int(src.sampleRate)) Hz") }
    converter.downmix = true
    // format: nil = bieżący format wejścia. Podany jawnie, a już nieaktualny (urządzenie zmieniło częstotliwość między
    // odczytem a installTap), kończy się wyjątkiem ObjC i końcem procesu. Bufor w innym formacie niż konwerter (zmiana
    // w locie, restart w drodze) pomijamy.
    input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buf, _ in
      guard let self, buf.format.sampleRate == src.sampleRate, buf.format.channelCount == src.channelCount else { return }
      let capacity = AVAudioFrameCount(Double(buf.frameLength) * dst.sampleRate / src.sampleRate) + 64
      guard let out = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: capacity) else { return }
      var fed = false
      var err: NSError?
      let st = converter.convert(to: out, error: &err) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return buf
      }
      guard st != .error, let ch = out.floatChannelData, out.frameLength > 0 else { return }
      let f = UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))
      let s16 = doInt16(f)
      if self.keepSamples {
        self.lock.lock()
        let room = self.maxSamples - self.samples.count
        if room > 0 { self.samples.append(contentsOf: s16.prefix(room)) }
        self.lock.unlock()
      }
      self.onChunk?(out, szczytGlosnosciDb(s16), poziomGlosnosci(f))
    }
    tapped = true
    engine.prepare()
    do { try engine.start() } catch {
      input.removeTap(onBus: 0)
      tapped = false
      let e = error as NSError
      return .failed("\(e.domain) \(e.code)")
    }
    return .ok
  }

  /// `AVAudioEngineConfigurationChange`: silnik audio już stoi. Nowy podsłuch w nowym formacie i start.
  private func afterChange() {
    guard !stopped else { return }
    restarts += 1
    if engine.isRunning { engine.stop() }
    if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
    guard restarts <= Recorder.maxRestarts else { halt(); onBroken?(.tooManyChanges(restarts)); return }
    switch run() {
    case .ok: onRestart?(restarts)
    case .noInput: halt(); onBroken?(.inputGone)
    case let .failed(why): halt(); onBroken?(.restartFailed(why))
    }
  }

  private func halt() {
    stopped = true
    if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
    if engine.isRunning { engine.stop() }
    if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
  }
}
