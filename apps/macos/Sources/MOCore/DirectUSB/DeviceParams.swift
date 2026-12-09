// DirectUSB · odpowiedź „get parameter” (control IN 0xC0/0, D3 v2 §8.4 pkt 3; WP2-18). Lustro
// `research/protocol/params.py`. Układ zmierzony na 33c3:0e05 (E04, 25.10.2026, odpowiedź 160 B):
//   0…15    osiem u16 LE: version, chipid, media_format, media_bus, mode_num, width, height, fps;
//   16…143  EDID 1.3 panelu (128 B);
//   144…159 16 B, HIPOTEZA: u16 LE 800, 800 na offsetach 148/150 = rozdzielczość ekranu wirtualnego UsbDisplay.
// Parser niczego nie odrzuca poza za krótką odpowiedzią; zgodność z panelem sprawdza `validate` (inny format albo
// wymiary → `fault(.protocolError("params"))` w automacie).
import Foundation

public struct PixelSize: Equatable, Sendable {
  public let width: Int
  public let height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }
}

/// Minimalny odczyt EDID 1.x (`parse_edid`): producent, kod produktu, wersja, nazwa, tryb z pierwszego DTD.
public struct EDIDInfo: Equatable, Sendable {
  public let manufacturer: String
  public let productCode: UInt16
  public let week: Int
  public let year: Int
  public let version: String
  public let checksumOK: Bool
  public let name: String?
  public let preferredMode: PixelSize?
  public let pixelClockKHz: Int?

  public init(_ edid: Data) throws {
    guard edid.count == DeviceParams.edidLength else { throw DirectUSBError.params("EDID musi mieć 128 B") }
    let e = [UInt8](edid)
    let mfg = Int(e[8]) << 8 | Int(e[9])
    manufacturer = String([10, 5, 0].map { Character(UnicodeScalar(UInt8(((mfg >> $0) & 0x1F) + 64))) })
    productCode = UInt16(e[10]) | UInt16(e[11]) << 8
    week = Int(e[16])
    year = 1990 + Int(e[17])
    version = "\(e[18]).\(e[19])"
    checksumOK = e.reduce(0) { ($0 + Int($1)) & 0xFF } == 0
    var name: String?
    var mode: PixelSize?
    var clock: Int?
    for off in [54, 72, 90, 108] {
      let d = Array(e[off..<off + 18])
      let pixelClock = Int(d[0]) | Int(d[1]) << 8
      if pixelClock != 0 {
        if mode == nil {
          mode = PixelSize(width: Int(d[2]) | (Int(d[4]) & 0xF0) << 4, height: Int(d[5]) | (Int(d[7]) & 0xF0) << 4)
          clock = pixelClock * 10
        }
      } else if d[3] == 0xFC {
        let text = d[5..<18].split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: false).first ?? []
        name = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
      }
    }
    self.name = name
    self.preferredMode = mode
    self.pixelClockKHz = clock
  }
}

/// Parametry urządzenia + cała surowa odpowiedź (bez przycinania).
public struct DeviceParams: Equatable, Sendable {
  public static let edidOffset = 16
  public static let edidLength = 128
  static let edidHeader: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

  public let version: UInt16
  public let chipID: UInt16
  public let mediaFormat: UInt16
  public let mediaBus: UInt16
  public let modeNum: UInt16
  public let width: UInt16
  public let height: UInt16
  public let fps: UInt16
  public let raw: Data

  /// < 16 B → `shortResponse(stage: "parameters", expected: 16, got: n)` (E-01).
  public static func parse(_ raw: Data) throws -> DeviceParams {
    guard raw.count >= DirectUSBWire.paramsMinLength else {
      throw DirectUSBError.shortResponse(stage: "parameters", expected: DirectUSBWire.paramsMinLength, got: raw.count)
    }
    return DeviceParams(raw: Data(raw))
  }

  private init(raw: Data) {
    let b = [UInt8](raw.prefix(DirectUSBWire.paramsMinLength))
    func u16(_ i: Int) -> UInt16 { UInt16(b[2 * i]) | UInt16(b[2 * i + 1]) << 8 }
    version = u16(0)
    chipID = u16(1)
    mediaFormat = u16(2)
    mediaBus = u16(3)
    modeNum = u16(4)
    width = u16(5)
    height = u16(6)
    fps = u16(7)
    self.raw = raw
  }

  public var responseLength: Int { raw.count }
  /// Bajty po 16 B pól (na 0e05: EDID + 16 B).
  public var tail: Data { Data(raw.dropFirst(DirectUSBWire.paramsMinLength)) }

  /// 128 B EDID, jeśli odpowiedź go niesie (nagłówek 00 FF…FF 00 na offsecie 16); inaczej nil.
  public var edid: Data? {
    guard raw.count >= Self.edidOffset + Self.edidLength else { return nil }
    let block = Data(raw.dropFirst(Self.edidOffset).prefix(Self.edidLength))
    return Array(block.prefix(8)) == Self.edidHeader ? block : nil
  }

  public var edidChecksumOK: Bool? { edid.map { $0.reduce(0) { ($0 + Int($1)) & 0xFF } == 0 } }

  public var edidInfo: EDIDInfo? { edid.flatMap { try? EDIDInfo($0) } }

  /// Bajty po EDID (na 0e05: 16 B); puste, gdy EDID brak.
  public var afterEDID: Data {
    guard edid != nil else { return Data() }
    return Data(raw.dropFirst(Self.edidOffset + Self.edidLength))
  }

  /// HIPOTEZA (E04-SUMMARY): u16 LE na offsetach 4 i 6 bloku po EDID = ekran wirtualny UsbDisplay (800 × 800).
  public var virtualScreenHint: PixelSize? {
    let a = [UInt8](afterEDID)
    guard a.count >= 8 else { return nil }
    let w = Int(a[4]) | Int(a[5]) << 8
    let h = Int(a[6]) | Int(a[7]) << 8
    return w > 0 && h > 0 ? PixelSize(width: w, height: h) : nil
  }

  public var size: PixelSize { PixelSize(width: Int(width), height: Int(height)) }

  /// Lista niezgodności (pusta = zgodne), kolejność jak `check_parameters`.
  public func mismatches(expected: PixelSize? = nil) -> [String] {
    var out: [String] = []
    if mediaFormat != DirectUSBWire.mediaFormatJPEG {
      out.append(String(format: "media_format=0x%x, oczekiwano 0x10 (JPEG)", mediaFormat))
    }
    if width == 0 || height == 0 || width > 8192 || height > 8192 { out.append("rozmiar nieprawdopodobny: \(width)x\(height)") }
    if fps == 0 { out.append("fps=0") }
    if let e = expected, size != e { out.append("rozmiar \(width)x\(height), oczekiwano \(e.width)x\(e.height)") }
    return out
  }

  /// Zgodność z panelem modułu (D3 §8.4 pkt 3): JPEG 0x10 i dokładnie `panel` (720 × 720, E04); inaczej `params`.
  public func validate(panel: PixelSize) throws {
    let problems = mismatches(expected: panel)
    if let first = problems.first { throw DirectUSBError.params(first) }
  }
}
