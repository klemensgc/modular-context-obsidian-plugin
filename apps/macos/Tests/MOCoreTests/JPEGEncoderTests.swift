// Koder klatek DirectUSB (WP2-20; D3 v2 §8.5, §14.2; K0-35b, K0-35d, K0-36): rdzeń `FrameJPEG` (MOCore), którego
// używa `JPEGEncoder` aplikacji. Wymagania K0-35d: baseline SOF0, dokładnie 720 × 720, 4:2:0 (Y 2×2, Cb/Cr 1×1), bez
// progresji (jeden skan), ≤ 4 MiB, SOI/EOI; jakość 0,6 z profilu. Segmenty APPn są DOPUSZCZALNE (K0-35d: koder PIL
// z APP0/JFIF działał na panelu) — żaden test kodera nie wymaga ich braku; osobno sprawdzane jest tylko, że
// `stripMetadata` niczego poza segmentami metadanych nie zmienia. Wyjście przechodzi asercję transportu
// (`JPEGFrameCheck`, `DirectUSBDriver.submit` na `FakeUSBLink`). Prawdziwy ImageIO, obrazy syntetyczne, bez WebKit.
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MOCore

enum JPEGFx {
  static let panel = PixelSize(width: 720, height: 720)

  /// Wzór testowy w rozmiarze `w × h`: siatka barw + cienkie linie (tekst tablicy ma ostre krawędzie).
  static func pattern(_ w: Int = 720, _ h: Int = 720, seed: Int = 0, alpha: Bool = false,
                      space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
    let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)!
    let cell = max(1, w / 24)
    for y in stride(from: 0, to: h, by: cell) {
      for x in stride(from: 0, to: w, by: cell) {
        let v = (x / cell * 7 + y / cell * 13 + seed * 31) % 256
        ctx.setFillColor(CGColor(srgbRed: CGFloat(v) / 255, green: CGFloat((v * 3) % 256) / 255,
                                 blue: CGFloat((255 - v)) / 255, alpha: 1))
        ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
      }
    }
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    for i in stride(from: 0, to: w, by: max(2, w / 60)) { ctx.fill(CGRect(x: i, y: 0, width: 1, height: h)) }
    return ctx.makeImage()!
  }

  /// Markery przed SOS (bez danych obrazu): `[(marker, długość segmentu)]`.
  static func segments(_ d: Data) -> [(UInt8, Int)] {
    let b = [UInt8](d)
    var out: [(UInt8, Int)] = []
    var i = 2
    while i + 3 < b.count, b[i] == 0xFF {
      let m = b[i + 1]
      let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
      out.append((m, len))
      if m == 0xDA { break }
      i += 2 + len
    }
    return out
  }

  /// Liczba skanów (SOS). W danych entropijnych 0xFF jest zawsze z 0x00 albo RSTn, więc FF DA = prawdziwy marker.
  static func scans(_ d: Data) -> Int {
    let b = [UInt8](d)
    var n = 0
    var i = 0
    while i + 1 < b.count {
      if b[i] == 0xFF, b[i + 1] == 0xDA { n += 1 }
      i += 1
    }
    return n
  }

  /// Dane od SOS do końca (obraz bez nagłówków).
  static func scanData(_ d: Data) -> Data? {
    let b = [UInt8](d)
    var i = 0
    while i + 1 < b.count {
      if b[i] == 0xFF, b[i + 1] == 0xDA { return Data(b[i...]) }
      i += 1
    }
    return nil
  }

  /// Dekodowanie ImageIO → (szerokość, wysokość, piksele RGBA sRGB).
  static func decode(_ d: Data) -> (Int, Int, [UInt8])? {
    guard let src = CGImageSourceCreateWithData(d as CFData, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else { return nil }
    let (w, h) = (img.width, img.height)
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ok: Bool = px.withUnsafeMutableBytes { raw in
      guard let ctx = CGContext(
        data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return false }
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    return ok ? (w, h, px) : nil
  }

  /// Średnia składowych RGB.
  static func mean(_ px: [UInt8]) -> (Double, Double, Double) {
    var r = 0.0, g = 0.0, b = 0.0
    let n = Double(px.count / 4)
    for i in stride(from: 0, to: px.count, by: 4) {
      r += Double(px[i]); g += Double(px[i + 1]); b += Double(px[i + 2])
    }
    return (r / n, g / n, b / n)
  }

  /// Surowe wyjście ImageIO (bez `stripMetadata`) — do porównań.
  static func rawImageIO(_ img: CGImage, quality: Double = 0.6) -> Data {
    let buf = NSMutableData()
    let dst = CGImageDestinationCreateWithData(buf as CFMutableData, FrameJPEG.uti, 1, nil)!
    CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    _ = CGImageDestinationFinalize(dst)
    return buf as Data
  }
}

@Suite struct JPEGEncoderTests {
  let panel = JPEGFx.panel

  // MARK: profil panelu (K0-35d)

  @Test func klatka720x720BaselineSOF0Probkowanie420() throws {
    let jpeg = try FrameJPEG.encode(JPEGFx.pattern())
    let info = try #require(JPEGFrameCheck.info(jpeg))
    #expect(info.sof == 0xC0)  // baseline DCT, nie SOF1/SOF2
    #expect(info.isBaseline)
    #expect(info.width == 720 && info.height == 720)
    #expect(info.sampling == [0x22, 0x11, 0x11])  // Y 2×2, Cb 1×1, Cr 1×1 = 4:2:0
    #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))  // SOI
    #expect(jpeg.suffix(2) == Data([0xFF, 0xD9]))  // EOI
    #expect(jpeg.count <= 4 * 1024 * 1024)
    #expect(JPEGFx.scans(jpeg) == 1)  // bez progresji: jeden skan
    #expect(!JPEGFx.segments(jpeg).contains { [0xC1, 0xC2, 0xC3, 0xC9, 0xCA, 0xCB].contains($0.0) })
    try JPEGFrameCheck.validate(jpeg, pixels: panel, panel: panel, maxBytes: 4 * 1024 * 1024)
    let (w, h, _) = try #require(JPEGFx.decode(jpeg))
    #expect(w == 720 && h == 720)
  }

  @Test func profilJakosciIRozmiaru() throws {
    #expect(DeviceProfile.moduleONE.jpegQuality == 0.6)
    #expect(DeviceProfile.moduleONE.panelPixels == panel)
    #expect(DirectUSBProfile.moduleONE.maxFrameBytes == 4 * 1024 * 1024)
    let img = JPEGFx.pattern()
    let byDefault = try FrameJPEG.encode(img)
    let explicit = try FrameJPEG.encode(img, quality: 0.6)
    #expect(byDefault == explicit)  // domyślna jakość = 0,6
    let q90 = try FrameJPEG.encode(img, quality: 0.9)
    #expect(byDefault.count < q90.count)  // jakość naprawdę trafia do ImageIO
    #expect(byDefault.count < 200_000)  // rząd wielkości jak w E07 (~40 KB przy q60 dla tablicy)
  }

  @Test func migawka1440INiekwadratowaNormalizowanaDo720() throws {
    for (w, h) in [(1440, 1440), (721, 720), (360, 360), (720, 1440)] {
      let jpeg = try FrameJPEG.encode(JPEGFx.pattern(w, h))
      let info = try #require(JPEGFrameCheck.info(jpeg))
      #expect(info.width == 720 && info.height == 720, "wejście \(w)×\(h)")
      #expect(info.is420 && info.isBaseline)
    }
    let n = try FrameJPEG.normalize(JPEGFx.pattern(1440, 1440), to: panel)
    #expect(n.width == 720 && n.height == 720)
    #expect(n.alphaInfo == .noneSkipLast)
    #expect((n.colorSpace?.name as String?) == (CGColorSpace.sRGB as String))
  }

  @Test func innaPrzestrzenBarwIAlfaNaCzarnymTle() throws {
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let jp3 = try FrameJPEG.encode(JPEGFx.pattern(space: p3))
    #expect(JPEGFrameCheck.info(jp3)?.is420 == true)
    // Przezroczyste wejście: alfa złożona na czarnym tle (JPEG bez alfy), nie śmieci.
    let ctx = CGContext(data: nil, width: 720, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let clear = ctx.makeImage()!
    let (_, _, px) = try #require(JPEGFx.decode(try FrameJPEG.encode(clear)))
    let (r, g, b) = JPEGFx.mean(px)
    #expect(r < 4 && g < 4 && b < 4)
  }

  @Test func wiernoscKoloru() throws {
    let gray = try FrameJPEG.solid(red: 0.5, green: 0.5, blue: 0.5, panel: panel)
    let (w, h, px) = try #require(JPEGFx.decode(try FrameJPEG.encode(gray)))
    #expect(w == 720 && h == 720)
    let (r, g, b) = JPEGFx.mean(px)
    for v in [r, g, b] { #expect(abs(v - 128) < 4) }
  }

  // MARK: identyczność klatek (FrameScheduler)

  @Test func tenSamObrazTeSameBajtyIInnyObrazInnySkrot() throws {
    let a1 = try FrameJPEG.encode(JPEGFx.pattern(seed: 1))
    let a2 = try FrameJPEG.encode(JPEGFx.pattern(seed: 1))
    let b = try FrameJPEG.encode(JPEGFx.pattern(seed: 2))
    #expect(a1 == a2)
    #expect(FrameDigest(of: a1) == FrameDigest(of: a2))
    #expect(FrameDigest(of: a1) != FrameDigest(of: b))
    // Migawka 1440 px (okno Retina): deterministyczna także po normalizacji z supersamplingiem.
    let r1 = try FrameJPEG.encode(JPEGFx.pattern(1440, 1440))
    let r2 = try FrameJPEG.encode(JPEGFx.pattern(1440, 1440))
    #expect(r1 == r2)
  }

  // MARK: asercja transportu (K0-35b)

  @Test func wyjsciePrzechodziAsercjeTransportuISesjeNaAtrapie() throws {
    let jpeg = try FrameJPEG.encode(JPEGFx.pattern())
    let h = DriverHarness()
    h.open()
    try h.submit(jpeg)
    #expect(h.driver.report.state == .streaming)
    #expect(h.fake.frames.last?.length == jpeg.count)
    #expect(h.fake.frames.last?.mediaFormat == 0x10)
  }

  @Test func walidacjaPoKodowaniu() {
    // Limit rozmiaru i profil panelu sprawdza koder przed oddaniem klatki (nie dopiero transport).
    #expect(throws: FrameJPEG.Failure.invalid("TOO_LARGE")) {
      try FrameJPEG.encode(JPEGFx.pattern(), maxBytes: 1000)
    }
    #expect(FrameJPEG.Failure.invalid("SAMPLING").description == "invalid(SAMPLING)")
  }

  // MARK: APPn dopuszczalne (K0-35d) i metadane

  @Test func surowyImageIOZAPPnTezPrzechodziWalidacje() throws {
    let raw = JPEGFx.rawImageIO(JPEGFx.pattern())
    try JPEGFrameCheck.validate(raw, pixels: panel, panel: panel, maxBytes: 4 * 1024 * 1024)
    #expect(JPEGFrameCheck.info(raw)?.is420 == true)
  }

  @Test func stripMetadataZmieniaTylkoSegmentyMetadanych() throws {
    let raw = JPEGFx.rawImageIO(JPEGFx.pattern(seed: 3))
    let out = FrameJPEG.stripMetadata(raw)
    let kept = JPEGFx.segments(out).map(\.0)
    let before = JPEGFx.segments(raw).map(\.0)
    // Wszystko poza APP1–APP15 i COM zostaje w tej samej kolejności (APP0, DQT, SOF0, DHT, DRI, SOS).
    #expect(kept == before.filter { !((0xE1...0xEF).contains($0) || $0 == 0xFE) })
    #expect(JPEGFx.scanData(out) == JPEGFx.scanData(raw))  // dane obrazu bajt w bajt
    let (_, _, p1) = try #require(JPEGFx.decode(raw))
    let (_, _, p2) = try #require(JPEGFx.decode(out))
    #expect(p1 == p2)
    #expect(FrameJPEG.stripMetadata(out) == out)  // idempotentne
  }

  @Test func stripMetadataNaSyntetycznym() {
    let app1: [UInt8] = [0xFF, 0xE1, 0x00, 0x06] + Array("Exif".utf8)
    let com: [UInt8] = [0xFF, 0xFE, 0x00, 0x04, 0x41, 0x42]
    let app0: [UInt8] = [0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46]
    let sos: [UInt8] = [0xFF, 0xDA, 0x00, 0x02, 0x12, 0xFF, 0x00, 0x34, 0xFF, 0xE1, 0x56, 0xFF, 0xD9]
    let soi: [UInt8] = [0xFF, 0xD8]
    let input = Data(soi + app0 + app1 + [0xFF] + com + sos)  // bajt wypełnienia przed COM
    #expect(FrameJPEG.stripMetadata(input) == Data(soi + app0 + sos))  // FF E1 w danych skanu zostaje
    // Nieczytelna struktura → bez zmian.
    for bad in [Data([0xFF]), Data([0x00, 0x01, 0x02, 0x03]), Data(soi + [0xFF, 0xE1, 0x00, 0x40, 0x01]),
                Data(soi + [0x12, 0x34]), Data(soi + [0xFF, 0xD9])] {
      #expect(FrameJPEG.stripMetadata(bad) == bad)
    }
  }

  // MARK: klatka ambient (D3 §3.7)

  @Test func klatkaAmbientCzarnaWProfilu() throws {
    let a = try FrameJPEG.ambientFrame()
    try JPEGFrameCheck.validate(a, pixels: panel, panel: panel, maxBytes: 4 * 1024 * 1024)
    let (w, h, px) = try #require(JPEGFx.decode(a))
    #expect(w == 720 && h == 720)
    var maxChannel: UInt8 = 0
    for (i, v) in px.enumerated() where i % 4 != 3 { maxChannel = max(maxChannel, v) }
    #expect(maxChannel <= 2)  // jednolita czerń, bez treści
    #expect(a.count < 20_000)
  }
}
