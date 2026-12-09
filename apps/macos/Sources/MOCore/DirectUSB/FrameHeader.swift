// DirectUSB · stałe przewodu i nagłówek 20 B `<IIHHII>` (D3 v2 §8.4 pkt 5, K0-35; WP2-18). Lustro bajt w bajt
// `research/protocol/header.py` i `constants.py` (little-endian, bez wyrównania):
//
// | off | typ | pole         | obraz            | komenda auth            |
// |  0  | u32 | s_magic      | 0xA1C62B01       | 0xA1C62B10 / 0xA1C62B11 |
// |  4  | u32 | length       | długość JPEG     | 256                     |
// |  8  | u16 | frame_id     | licznik & 0xFFFF | 0                       |
// | 10  | u16 | media_format | 0x10             | 0                       |
// | 12  | u32 | reserve      | 0                | 0                       |
// | 16  | u32 | e_magic      | 0xA1C62B01       | powtórzenie komendy     |
import Foundation

/// Stałe protokołu ArtInChip USB Display (upstream em3499 + pomiar E04–E07 na 33c3:0e05, 25.10.2026).
public enum DirectUSBWire {
  public static let frameStartMagic: UInt32 = 0xA1C6_2B01
  public static let authDevCommand: UInt32 = 0xA1C6_2B10
  public static let authHostCommand: UInt32 = 0xA1C6_2B11
  /// Pole `length` komend AUTH_DEV / AUTH_HOST.
  public static let authLengthField: UInt32 = 256
  public static let mediaFormatJPEG: UInt16 = 0x10
  public static let headerLength = 20
  /// Blok RSA 2048 bit.
  public static let rsaSize = 256
  /// Długość wyzwania jak upstream (245 = teoretyczna granica PKCS#1 v1.5 dla 256 B).
  public static let challengeRange: ClosedRange<Int> = 1...244
  public static let challengeAbsoluteMax = rsaSize - 11
  /// Control IN „get parameter”: bmRequestType 0xC0, bRequest 0, wValue 0, wIndex 0, wLength 256 → 160 B (E04).
  public static let paramsRequestType: UInt8 = 0xC0
  public static let paramsRequest: UInt8 = 0
  public static let paramsWLength = 256
  public static let paramsMinLength = 16
}

/// Nagłówek ramki obrazu albo komendy uwierzytelnienia (20 B).
public struct FrameHeader: Equatable, Sendable {
  public enum AuthKind: Equatable, Sendable { case dev, host }

  public let sMagic: UInt32
  public let length: UInt32
  public let frameID: UInt16
  public let mediaFormat: UInt16
  public let reserve: UInt32
  public let eMagic: UInt32

  public init(sMagic: UInt32, length: UInt32, frameID: UInt16, mediaFormat: UInt16, reserve: UInt32, eMagic: UInt32) {
    self.sMagic = sMagic
    self.length = length
    self.frameID = frameID
    self.mediaFormat = mediaFormat
    self.reserve = reserve
    self.eMagic = eMagic
  }

  /// Nagłówek klatki (`pack_frame_header`). `frameID` maskowany & 0xFFFF (zawijanie licznika to nie błąd).
  public static func image(
    length: Int, frameID: Int, mediaFormat: Int = Int(DirectUSBWire.mediaFormatJPEG),
    eMagic: UInt32 = DirectUSBWire.frameStartMagic
  ) throws -> FrameHeader {
    guard (1...0xFFFF_FFFF).contains(length) else { throw DirectUSBError.header("length=\(length) poza 1..0xFFFFFFFF") }
    guard frameID >= 0 else { throw DirectUSBError.header("frame_id=\(frameID) ujemny") }
    guard (0...0xFFFF).contains(mediaFormat) else { throw DirectUSBError.header("media_format=\(mediaFormat) poza u16") }
    return FrameHeader(
      sMagic: DirectUSBWire.frameStartMagic, length: UInt32(length), frameID: UInt16(frameID & 0xFFFF),
      mediaFormat: UInt16(mediaFormat), reserve: 0, eMagic: eMagic)
  }

  /// Komenda AUTH_DEV / AUTH_HOST (`pack_auth_command`): length = 256, e_magic = powtórzenie komendy.
  public static func authCommand(_ command: UInt32) throws -> FrameHeader {
    guard command == DirectUSBWire.authDevCommand || command == DirectUSBWire.authHostCommand else {
      throw DirectUSBError.header(String(format: "komenda 0x%08x spoza AUTH_DEV/AUTH_HOST", command))
    }
    return FrameHeader(
      sMagic: command, length: DirectUSBWire.authLengthField, frameID: 0, mediaFormat: 0, reserve: 0, eMagic: command)
  }

  /// Dekoder diagnostyczny (`unpack_header`, testy i atrapa). Nie wymusza magiców.
  public init(decoding data: Data) throws {
    guard data.count == DirectUSBWire.headerLength else {
      throw DirectUSBError.header("nagłówek musi mieć 20 B, ma \(data.count) B")
    }
    let b = [UInt8](data)
    func u32(_ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24 }
    func u16(_ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    self.init(sMagic: u32(0), length: u32(4), frameID: u16(8), mediaFormat: u16(10), reserve: u32(12), eMagic: u32(16))
  }

  /// 20 B little-endian.
  public var bytes: Data {
    var out = [UInt8]()
    out.reserveCapacity(DirectUSBWire.headerLength)
    func put32(_ v: UInt32) { for s in stride(from: 0, to: 32, by: 8) { out.append(UInt8(truncatingIfNeeded: v >> UInt32(s))) } }
    func put16(_ v: UInt16) { out.append(UInt8(truncatingIfNeeded: v)); out.append(UInt8(truncatingIfNeeded: v >> 8)) }
    put32(sMagic)
    put32(length)
    put16(frameID)
    put16(mediaFormat)
    put32(reserve)
    put32(eMagic)
    return Data(out)
  }

  public var isImage: Bool { sMagic == DirectUSBWire.frameStartMagic }

  public var authKind: AuthKind? {
    switch sMagic {
    case DirectUSBWire.authDevCommand: return .dev
    case DirectUSBWire.authHostCommand: return .host
    default: return nil
    }
  }
}
