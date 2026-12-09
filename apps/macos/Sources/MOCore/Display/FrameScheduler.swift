// Tor klatek DirectUSB — logika bez AppKit i WebKit (D3 v2 §3.7, §8.5; K0-35b, K0-35d, K0-36; WP2-20):
//   · `FrameScheduler` — rytm migawek tablicy: co ≤ 33 ms (30 FPS z `DeviceProfile.fps`), dopóki klatki się różnią
//     albo był dotyk w ostatnich 2 s; po 2 s ciszy (identyczne klatki, bez dotyku) → 1 FPS, a każda klatka 1 FPS idzie
//     na panel (sonda zdrowia transferu — brak ACK, E04-SUMMARY); różnica albo dotyk → z powrotem 30 FPS; identyczny
//     skrót przy 30 FPS → bez wysyłki. Jedna migawka w toku (migawka + kodowanie); „jedna klatka USB w locie + jedna
//     najnowsza oczekująca” robi transport (`DirectUSBDriver`, WP2-19), więc tu nie ma drugiej kolejki. Blokada ekranu
//     albo uśpienie ekranów → jedna klatka „ambient” (bez treści sesji) i wstrzymanie do odblokowania (D3 §3.7);
//     wejście łącza w `authenticated` (pierwsza klatka sesji, odzysk, nowe `open`) i odblokowanie → klatka idzie
//     niezależnie od skrótu (panel po nowej sesji nie ma obrazu).
//   · `FrameDigest` — identyczność klatek = SHA-256 bajtów JPEG (D3 §8.5).
//   · `FrameJPEG` — rdzeń kodera: normalizacja migawki do dokładnie 720 × 720 px (sRGB, bez alfy, czarne tło,
//     interpolacja wysoka — supersampling, gdy okno daje 1440 px), ImageIO `public.jpeg` z
//     `kCGImageDestinationLossyCompressionQuality` 0,6 (ImageIO daje baseline SOF0 i 4:2:0 przy tej jakości —
//     sprawdzone sondą 26.10: 4:4:4 dopiero przy 1,0), usunięcie metadanych (APP1–APP15, COM; APP0/JFIF zostaje, jak
//     w JPEG-ach PIL z E06/E07) i walidacja `JPEGFrameCheck` (SOI/EOI, SOF0, 720 × 720, 4:2:0, ≤ 4 MiB — K0-35b/35d;
//     APPn są dopuszczalne, K0-35d). ImageIO wstawia też DRI (restart co rząd MCU) — dekoder panelu widział dotąd
//     tylko JPEG-i PIL bez DRI (HIPOTEZA do HW-12/HW-13, dziennik WP2-20).
//   · `RenderStats` — pomiar HW-13 (E02 w nowej formie): czasy migawki i kodowania (p50/p95), liczniki, CPU procesu.
// ODSTĘPSTWO formy od listy plików wiersza WP2-20 (do akceptacji orkiestratora): rdzeń kodera JPEG siedzi tu, nie
// w `moduleONE/Display/DirectUSB/JPEGEncoder.swift`, bo `MOCoreTests` linkuje wyłącznie `MOCore`, a akceptacja
// wymaga `JPEGEncoderTests` na prawdziwym koderze; nowy plik w MOCore byłby poza listą. `JPEGEncoder` w aplikacji
// to kolejka kodowania (jedno w toku) nad `FrameJPEG`. Czas w milisekundach od startu systemu (`Touch.now()`).
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

// MARK: - skrót klatki

/// SHA-256 bajtów JPEG (D3 §8.5: „identyczność = SHA-256 bajtów JPEG”).
public struct FrameDigest: Hashable, Sendable, CustomStringConvertible {
  public let bytes: [UInt8]

  public init(of data: Data) { bytes = Array(SHA256.hash(data: data)) }

  /// Pierwsze 8 cyfr szesnastkowych (do dziennika; skrót nie odsłania treści).
  public var description: String { bytes.prefix(4).map { String(format: "%02x", $0) }.joined() }
}

// MARK: - rytm

public struct FrameScheduler: Equatable, Sendable {
  public struct Config: Equatable, Sendable {
    /// Odstęp migawek przy zmianach / po dotyku (≤ 33 ms przy 30 FPS).
    public var activeIntervalMs: Double
    /// Odstęp migawek w bezczynności (1 FPS).
    public var idleIntervalMs: Double
    /// Tyle ciszy (bez zmiany treści i bez dotyku) przechodzi w 1 FPS.
    public var quietMs: Double
    /// Jak często w bezczynności sprawdzać dotyk (odpowiedź na dotyk bez czekania na klatkę 1 FPS).
    public var touchPollMs: Double

    public init(fps: Int = DeviceProfile.moduleONE.fps, idleFps: Int = 1, quietMs: Double = 2000, touchPollMs: Double = 50) {
      activeIntervalMs = 1000 / Double(max(1, fps))
      idleIntervalMs = 1000 / Double(max(1, idleFps))
      self.quietMs = quietMs
      self.touchPollMs = touchPollMs
    }

    /// 30 FPS / 1 FPS / 2 s (D3 §8.5, `DeviceProfile.moduleONE.fps`; po HW-13 górny rytm może spaść do 15).
    public static let moduleONE = Config()
  }

  public enum Rate: Equatable, Sendable { case active, idle }

  /// Co zrobić teraz.
  public enum Action: Equatable, Sendable {
    /// Migawka (i kodowanie); wynik przez `captured`/`captureFailed`.
    case capture
    /// Klatka „ambient” (blokada albo uśpienie ekranów), potem wstrzymanie.
    case ambient
    /// Następne pytanie za tyle milisekund.
    case wait(ms: Double)
    /// Nic do zrobienia do zmiany wejścia (łącze bez wysyłki, blokada po klatce ambient, migawka w toku).
    case stopped
  }

  /// Co zrobić z gotową klatką.
  public enum Decision: Hashable, Sendable {
    /// Pierwsza klatka sesji łącza albo po odblokowaniu — niezależnie od skrótu.
    case first
    /// Inna niż ostatnio wysłana.
    case changed
    /// Ta sama co na panelu, ale w rytmie 1 FPS — idzie jako sonda zdrowia transferu.
    case probe
    /// Ta sama co na panelu przy 30 FPS — bez wysyłki.
    case skip
    /// Wynik nieaktualny (łącze bez wysyłki, blokada w trakcie migawki, migawka spoza rytmu).
    case dropped

    public var send: Bool { self == .first || self == .changed || self == .probe }
  }

  public let config: Config
  /// Transport przyjmuje klatki (powierzchnia `.offscreen`: `authenticated`/`streaming`/`recovering`).
  public private(set) var linkUp = false
  /// Ekran Maca zablokowany albo ekrany uśpione.
  public private(set) var locked = false
  /// Migawka albo kodowanie w toku (najwyżej jedno naraz).
  public private(set) var capturing = false
  private var lastCaptureAt: Double?
  private var lastChangeAt = -Double.infinity
  private var lastTouchAt = -Double.infinity
  private var lastDigest: FrameDigest?
  private var sentDigest: FrameDigest?
  private var forceSend = true
  private var ambientDue = false

  public init(config: Config = .moduleONE) {
    self.config = config
  }

  static let toleranceMs = 0.01

  /// 30 FPS przy zmianach, po dotyku i przed pierwszą klatką sesji; inaczej 1 FPS.
  public func rate(now: Double) -> Rate {
    forceSend || now - max(lastChangeAt, lastTouchAt) < config.quietMs ? .active : .idle
  }

  // MARK: wejścia

  /// Czy transport przyjmuje klatki. Przejście w „tak” = nowa sesja łącza: pierwsza klatka niezależnie od skrótu
  /// (przy blokadzie — klatka ambient), migawka od razu.
  public mutating func setLink(up: Bool) {
    guard up != linkUp else { return }
    linkUp = up
    if up { linkReady() }
  }

  /// Łącze weszło w `authenticated` (pierwsza klatka sesji, po odzysku albo po ponownym `open`): panel nie ma obrazu.
  public mutating func linkReady() {
    forceSend = true
    lastCaptureAt = nil
    if locked { ambientDue = true }
  }

  /// Blokada ekranu / uśpienie ekranów. Wejście: jedna klatka ambient (gdy łącze przyjmuje klatki), potem nic do
  /// odblokowania; trwająca migawka zostanie odrzucona. Wyjście: świeża klatka od razu, 30 FPS przez `quietMs`.
  public mutating func setLocked(_ l: Bool, now: Double) {
    guard l != locked else { return }
    locked = l
    if l {
      ambientDue = linkUp
    } else {
      ambientDue = false
      forceSend = true
      lastChangeAt = now
      lastCaptureAt = nil
    }
  }

  /// Ostatni dotyk modułu (`Touch.lastAt`); wołane przed każdym `next` — starsze wartości bez skutku.
  public mutating func touch(at t: Double) {
    if t > lastTouchAt { lastTouchAt = t }
  }

  // MARK: krok

  public mutating func next(now: Double) -> Action {
    guard linkUp else { return .stopped }
    if locked {
      guard ambientDue else { return .stopped }
      ambientDue = false
      return .ambient  // po odblokowaniu `forceSend` — klatka tablicy wraca niezależnie od skrótu
    }
    if capturing { return .stopped }
    let r = rate(now: now)
    let interval = r == .active ? config.activeIntervalMs : config.idleIntervalMs
    // Tolerancja 0,01 ms: zegar i timery nie trafiają w termin co do ułamka (bez dodatkowej milisekundy czekania).
    if let last = lastCaptureAt, now - last < interval - Self.toleranceMs {
      let due = interval - (now - last)
      return .wait(ms: max(1, r == .idle ? min(due, config.touchPollMs) : due))
    }
    capturing = true
    lastCaptureAt = now
    return .capture
  }

  /// Klatka gotowa (skrót bajtów JPEG). Rytm liczony z chwili przed zmianą: identyczna klatka w bezczynności = sonda.
  public mutating func captured(_ d: FrameDigest, now: Double) -> Decision {
    guard capturing else { return .dropped }
    capturing = false
    guard linkUp, !locked else { return .dropped }
    let idleProbe = rate(now: now) == .idle
    if d != lastDigest {
      lastDigest = d
      lastChangeAt = now
    }
    if forceSend {
      forceSend = false
      sentDigest = d
      return .first
    }
    if d != sentDigest {
      sentDigest = d
      return .changed
    }
    return idleProbe ? .probe : .skip
  }

  /// Migawka albo kodowanie się nie udały — następna próba w zwykłym rytmie (bez pętli ponowień).
  public mutating func captureFailed() {
    capturing = false
  }
}

// MARK: - koder JPEG (rdzeń)

public enum FrameJPEG {
  public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
    case context
    case encoder
    /// Wynik poza profilem panelu (`JPEGFrameCheck`: `NO_SOF`, `NOT_BASELINE`, `SAMPLING`, `SIZE_…`, `TOO_LARGE` …).
    case invalid(String)

    public var description: String {
      switch self {
      case .context: return "context"
      case .encoder: return "encoder"
      case let .invalid(r): return "invalid(\(r))"
      }
    }
  }

  public static let uti = "public.jpeg" as CFString

  /// Dokładnie `panel` pikseli, sRGB 8 bitów bez alfy na czarnym tle, interpolacja wysoka (1440 → 720 =
  /// supersampling). Ten sam obraz wejściowy → te same piksele (stały format = stały skrót klatki).
  public static func normalize(_ image: CGImage, to panel: PixelSize) throws -> CGImage {
    let rect = CGRect(x: 0, y: 0, width: panel.width, height: panel.height)
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil, width: panel.width, height: panel.height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure.context }
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    ctx.fill(rect)
    ctx.interpolationQuality = .high
    ctx.draw(image, in: rect)
    guard let out = ctx.makeImage() else { throw Failure.context }
    return out
  }

  /// Klatka dla panelu: normalizacja → ImageIO (jakość `quality`) → bez metadanych → walidacja profilu.
  public static func encode(
    _ image: CGImage, panel: PixelSize = DeviceProfile.moduleONE.panelPixels,
    quality: Double = DeviceProfile.moduleONE.jpegQuality, maxBytes: Int = DirectUSBProfile.moduleONE.maxFrameBytes
  ) throws -> Data {
    let img = try normalize(image, to: panel)
    let buf = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(buf as CFMutableData, uti, 1, nil) else { throw Failure.encoder }
    CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw Failure.encoder }
    let out = stripMetadata(buf as Data)
    do {
      try JPEGFrameCheck.validate(out, pixels: panel, panel: panel, maxBytes: maxBytes)
    } catch let DirectUSBError.frame(reason) {
      throw Failure.invalid(reason)
    }
    return out
  }

  /// Bez segmentów metadanych przed SOS: APP1–APP15 (Exif, XMP, ICC, Photoshop) i COM; APP0 (JFIF), tablice, SOF,
  /// DRI i dane obrazu bez zmian. Nieczytelna struktura → dane bez zmian (walidacja i tak ją odrzuci).
  public static func stripMetadata(_ jpeg: Data) -> Data {
    let b = [UInt8](jpeg)
    guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return jpeg }
    var out = [UInt8](b[0..<2])
    out.reserveCapacity(b.count)
    var i = 2
    while i + 1 < b.count {
      guard b[i] == 0xFF else { return jpeg }
      var j = i + 1
      while j < b.count, b[j] == 0xFF { j += 1 }  // bajty wypełnienia przed markerem
      guard j < b.count else { return jpeg }
      let m = b[j]
      if m == 0xDA {  // SOS: dalej dane obrazu do EOI — bez zmian
        out += b[(j - 1)...]
        return Data(out)
      }
      if m == 0x01 || (0xD0...0xD7).contains(m) {  // markery bez długości
        out += [0xFF, m]
        i = j + 1
        continue
      }
      if m == 0xD9 { return jpeg }  // EOI przed SOS
      guard j + 2 < b.count else { return jpeg }
      let len = Int(b[j + 1]) << 8 | Int(b[j + 2])
      guard len >= 2, j + 1 + len <= b.count else { return jpeg }
      if !((0xE1...0xEF).contains(m) || m == 0xFE) { out += [0xFF] + b[j...(j + len)] }
      i = j + 1 + len
    }
    return jpeg
  }

  /// Jednolita klatka `panel` (sRGB 0…1).
  public static func solid(red: Double, green: Double, blue: Double, panel: PixelSize) throws -> CGImage {
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil, width: panel.width, height: panel.height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure.context }
    ctx.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: panel.width, height: panel.height))
    guard let img = ctx.makeImage() else { throw Failure.context }
    return img
  }

  /// Klatka „ambient” przy blokadzie (D3 §3.7): czarna, bez żadnej treści tablicy i sesji — strona tablicy nie ma
  /// wejścia „wygaszacz na żądanie hosta” (D1 v2 go nie definiuje), więc host nie renderuje strony pod blokadą.
  public static func ambientFrame(panel: PixelSize = DeviceProfile.moduleONE.panelPixels,
                                  quality: Double = DeviceProfile.moduleONE.jpegQuality) throws -> Data {
    try encode(try solid(red: 0, green: 0, blue: 0, panel: panel), panel: panel, quality: quality)
  }
}

// MARK: - pomiar (HW-13)

/// Czasy i liczniki toru klatek w oknie pomiaru (D3 §8.5: „koszt takeSnapshot + normalizacja + kodowanie (ms/klatkę,
/// p50/p95) i CPU procesu przy 30 FPS i 1 FPS”; próg: p95 ≤ 25 ms/klatkę, CPU ≤ 15 % przy 30 FPS). Same liczby.
public struct RenderStats: Equatable, Sendable {
  public private(set) var snapshotMs: [Double] = []
  public private(set) var encodeMs: [Double] = []
  public private(set) var captures = 0
  public private(set) var failures = 0
  public private(set) var sent: [Decision: Int] = [:]
  /// Ile ostatnich próbek trzymać (okno ~1 min przy 30 FPS).
  public let capacity: Int

  public typealias Decision = FrameScheduler.Decision

  public init(capacity: Int = 2048) {
    self.capacity = max(1, capacity)
  }

  public mutating func record(snapshotMs s: Double, encodeMs e: Double) {
    captures += 1
    snapshotMs.append(s)
    encodeMs.append(e)
    if snapshotMs.count > capacity { snapshotMs.removeFirst(snapshotMs.count - capacity) }
    if encodeMs.count > capacity { encodeMs.removeFirst(encodeMs.count - capacity) }
  }

  public mutating func recordFailure() { failures += 1 }

  public mutating func record(_ d: Decision) { sent[d, default: 0] += 1 }

  public mutating func reset() { self = RenderStats(capacity: capacity) }

  /// Percentyl metodą najbliższej rangi (p w 0…100); pusta próba → nil.
  public static func percentile(_ xs: [Double], _ p: Double) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    let rank = Int((p / 100 * Double(s.count)).rounded(.up))
    return s[min(max(rank, 1), s.count) - 1]
  }

  /// Całkowity koszt klatki (migawka + kodowanie) dla progu p95 ≤ 25 ms.
  public var totalMs: [Double] { zip(snapshotMs, encodeMs).map(+) }

  /// Jedna linia do dziennika: rytm, liczniki, p50/p95, CPU procesu (`cpuMs` w oknie `wallMs`).
  public func summary(wallMs: Double, cpuMs: Double?) -> String {
    func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
    let secs = max(wallMs, 1) / 1000
    let out = sent[.first, default: 0] + sent[.changed, default: 0] + sent[.probe, default: 0]
    var s = "migawki \(captures) (\(String(format: "%.1f", Double(captures) / secs))/s), wysłane \(out)"
    s += " [first \(sent[.first, default: 0]), changed \(sent[.changed, default: 0]), probe \(sent[.probe, default: 0])"
    s += ", skip \(sent[.skip, default: 0]), dropped \(sent[.dropped, default: 0])], błędy \(failures)"
    s += ", migawka p50/p95 \(f(Self.percentile(snapshotMs, 50)))/\(f(Self.percentile(snapshotMs, 95))) ms"
    s += ", kodowanie p50/p95 \(f(Self.percentile(encodeMs, 50)))/\(f(Self.percentile(encodeMs, 95))) ms"
    s += ", razem p95 \(f(Self.percentile(totalMs, 95))) ms"
    if let cpuMs { s += ", CPU procesu \(String(format: "%.1f", cpuMs / max(wallMs, 1) * 100)) %" }
    return s
  }
}
