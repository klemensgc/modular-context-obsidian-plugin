// DirectUSB · asercja klatki przed wysłaniem (K0-35b; WP2-19). Panel przyjmuje wyłącznie baseline JPEG 4:2:0
// dokładnie 720 × 720 (E06/E07: 800 × 800 = śmieci na ekranie bez zawieszenia, 4:4:4 wymaga nieznanej komendy
// przełączenia dekodera — ryzyko stall). Pełna walidacja wyjścia kodera (SOF0, 2×2, brak APPn) należy do
// `JPEGEncoder` w WP2-20 (`JPEGEncoderTests`); tu tylko to, co chroni urządzenie przed śmieciami: SOI, EOI, limit
// rozmiaru, pierwszy SOFn = SOF0, wymiary = panel, trzy składowe Y 2×2 + Cb 1×1 + Cr 1×1. Bez dekodowania obrazu,
// bez kopiowania poza nagłówkiem (markery do SOS). Segmenty APPn (np. JFIF) są dozwolone — panel je ignorował (E06).
import Foundation

/// Nagłówek ramki JPEG odczytany z pierwszego segmentu SOFn.
public struct JPEGFrameInfo: Equatable, Sendable {
  /// Marker SOFn (0xC0 = baseline DCT).
  public let sof: UInt8
  public let width: Int
  public let height: Int
  /// Współczynniki próbkowania kolejnych składowych (`H << 4 | V`): 4:2:0 = `[0x22, 0x11, 0x11]`.
  public let sampling: [UInt8]

  public init(sof: UInt8, width: Int, height: Int, sampling: [UInt8]) {
    self.sof = sof
    self.width = width
    self.height = height
    self.sampling = sampling
  }

  public var isBaseline: Bool { sof == 0xC0 }
  public var is420: Bool { sampling == [0x22, 0x11, 0x11] }
}

public enum JPEGFrameCheck {
  /// Markery SOFn (ITU T.81 B.1.1.3): C0–C3, C5–C7, C9–CB, CD–CF; C4 = DHT, C8 = JPG, CC = DAC.
  static func isSOF(_ m: UInt8) -> Bool {
    (0xC0...0xCF).contains(m) && m != 0xC4 && m != 0xC8 && m != 0xCC
  }

  /// Pierwszy SOFn przed SOS; nil = brak SOI, brak SOF przed SOS/EOI albo urwany segment.
  public static func info(_ data: Data) -> JPEGFrameInfo? {
    let b = [UInt8](data.prefix(64 * 1024))  // nagłówki kodera ImageIO mieszczą się z zapasem; dane obrazu po SOS
    guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
    var i = 2
    while i + 1 < b.count {
      guard b[i] == 0xFF else { return nil }
      var m = b[i + 1]
      i += 2
      while m == 0xFF {  // bajty wypełnienia przed markerem
        guard i < b.count else { return nil }
        m = b[i]
        i += 1
      }
      if m == 0x01 || (0xD0...0xD7).contains(m) { continue }  // markery bez długości
      if m == 0xD9 || m == 0xDA { return nil }  // EOI albo SOS bez wcześniejszego SOF
      guard i + 1 < b.count else { return nil }
      let len = Int(b[i]) << 8 | Int(b[i + 1])
      guard len >= 2, i + len <= b.count else { return nil }
      if isSOF(m) {
        guard len >= 8 else { return nil }
        let height = Int(b[i + 3]) << 8 | Int(b[i + 4])
        let width = Int(b[i + 5]) << 8 | Int(b[i + 6])
        let n = Int(b[i + 7])
        guard len >= 8 + 3 * n else { return nil }
        let sampling = (0..<n).map { b[i + 8 + 3 * $0 + 1] }
        return JPEGFrameInfo(sof: m, width: width, height: height, sampling: sampling)
      }
      i += len
    }
    return nil
  }

  /// Rzuca `DirectUSBError.frame(powód)`: `EMPTY`, `TOO_LARGE`, `PIXELS_<w>x<h>` (zadeklarowany rozmiar ≠ panel),
  /// `NO_SOI`, `NO_EOI`, `NO_SOF`, `NOT_BASELINE`, `SIZE_<w>x<h>` (rozmiar w SOF ≠ panel), `SAMPLING`.
  public static func validate(_ data: Data, pixels: PixelSize, panel: PixelSize, maxBytes: Int) throws {
    guard !data.isEmpty else { throw DirectUSBError.frame("EMPTY") }
    guard data.count <= maxBytes else { throw DirectUSBError.frame("TOO_LARGE") }
    guard pixels == panel else { throw DirectUSBError.frame("PIXELS_\(pixels.width)x\(pixels.height)") }
    guard data.count >= 4, data.prefix(2) == Data([0xFF, 0xD8]) else { throw DirectUSBError.frame("NO_SOI") }
    guard data.suffix(2) == Data([0xFF, 0xD9]) else { throw DirectUSBError.frame("NO_EOI") }
    guard let info = info(data) else { throw DirectUSBError.frame("NO_SOF") }
    guard info.isBaseline else { throw DirectUSBError.frame("NOT_BASELINE") }
    guard info.width == panel.width, info.height == panel.height else {
      throw DirectUSBError.frame("SIZE_\(info.width)x\(info.height)")
    }
    guard info.is420 else { throw DirectUSBError.frame("SAMPLING") }
  }
}
