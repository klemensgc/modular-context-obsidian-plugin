// Nagłówek 20 B `<IIHHII>` (WP2-18, D3 v2 §8.4 pkt 5): bajt w bajt jak `research/protocol/header.py`
// (wektory `_support.py` + 45 krotek z `pack_frame_header`), przypadki T-H01…T-H08 z `research/tests/test_header.py`.
import Foundation
import Testing
@testable import MOCore

@Suite struct FrameHeaderTests {
  @Test func H01_wektoryBajtWBajt() throws {
    #expect(try FrameHeader.image(length: 0x1234, frameID: 1, mediaFormat: 0x10).bytes == Fx.hex(Fx.vFrame1))
    #expect(try FrameHeader.authCommand(DirectUSBWire.authDevCommand).bytes == Fx.hex(Fx.vAuthDev))
    #expect(try FrameHeader.authCommand(DirectUSBWire.authHostCommand).bytes == Fx.hex(Fx.vAuthHost))
  }

  @Test func wektoryZPackFrameHeader() throws {
    #expect(Fx.headers.count == 45)
    for (length, frameID, mediaFormat, hex) in Fx.headers {
      let h = try FrameHeader.image(length: length, frameID: frameID, mediaFormat: mediaFormat)
      #expect(Fx.toHex(h.bytes) == hex, "length=\(length) frame_id=\(frameID) media_format=\(mediaFormat)")
    }
  }

  @Test func H02_zawsze20B() throws {
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<1000 {
      let h = try FrameHeader.image(
        length: Int.random(in: 1...0xFFFF_FFFF, using: &rng), frameID: Int.random(in: 0...1_000_000, using: &rng),
        mediaFormat: Int.random(in: 0...0xFFFF, using: &rng))
      #expect(h.bytes.count == 20)
    }
    #expect(try FrameHeader.authCommand(DirectUSBWire.authDevCommand).bytes.count == 20)
  }

  @Test func H03_wTeIZPowrotem() throws {
    let h = try FrameHeader(decoding: FrameHeader.image(length: 40515, frameID: 7).bytes)
    #expect(h == FrameHeader(sMagic: 0xA1C6_2B01, length: 40515, frameID: 7, mediaFormat: 0x10, reserve: 0, eMagic: 0xA1C6_2B01))
    #expect(h.isImage)
    #expect(h.authKind == nil)
    #expect(try FrameHeader(decoding: Fx.hex(Fx.vAuthDev)).authKind == .dev)
    #expect(try FrameHeader(decoding: Fx.hex(Fx.vAuthHost)).authKind == .host)
    #expect(try FrameHeader(decoding: Fx.hex(Fx.vAuthHost)).length == 256)
  }

  @Test func H04_frameIDZawijaSie() throws {
    #expect(try FrameHeader.image(length: 1, frameID: 65535).frameID == 0xFFFF)
    #expect(try FrameHeader.image(length: 1, frameID: 65536).frameID == 0)
    #expect(try FrameHeader.image(length: 1, frameID: 70000).frameID == 4464)
  }

  @Test func H05_dlugoscPozaZakresem() {
    for bad in [0, 0x1_0000_0000, -1] {
      #expect(throws: DirectUSBError.self) { try FrameHeader.image(length: bad, frameID: 0) }
    }
    #expect(throws: DirectUSBError.self) { try FrameHeader.image(length: 1, frameID: -1) }
    #expect(throws: DirectUSBError.self) { try FrameHeader.image(length: 1, frameID: 0, mediaFormat: 0x10000) }
  }

  @Test func H06_dekoderZlaDlugosc() {
    for n in [19, 21, 0] {
      #expect(throws: DirectUSBError.self) { try FrameHeader(decoding: Data(count: n)) }
    }
  }

  @Test func H07_nieznanaKomendaAuth() {
    #expect(throws: DirectUSBError.self) { try FrameHeader.authCommand(0xDEAD_BEEF) }
    #expect(throws: DirectUSBError.self) { try FrameHeader.authCommand(DirectUSBWire.frameStartMagic) }
  }

  @Test func H08_littleEndian() throws {
    let b = [UInt8](try FrameHeader.image(length: 0x0102_0304, frameID: 0).bytes)
    #expect(Array(b[4..<8]) == [4, 3, 2, 1])
    #expect(Array(b[0..<4]) == [0x01, 0x2B, 0xC6, 0xA1])
  }

  @Test func eMagicJawnie() throws {
    let h = try FrameHeader.image(length: 5, frameID: 0, eMagic: 0xA1C6_2B00)
    #expect(try FrameHeader(decoding: h.bytes).eMagic == 0xA1C6_2B00)
  }
}
