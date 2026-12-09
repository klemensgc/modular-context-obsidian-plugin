// Parametry urządzenia (WP2-18, D3 v2 §8.4 pkt 3, §14.2): wzorzec 160 B w kształcie E04 (16 B pól + EDID 128 B
// + 16 B ogona; EDID zmyślony), `media_format 0x10`, 720 × 720, 60 FPS; zła długość / inny format → błąd. Przypadki
// T-P01…T-P06 z `research/tests/test_params.py`.
import Foundation
import Testing
@testable import MOCore

@Suite struct DeviceParamsTests {
  let panel = PixelSize(width: 720, height: 720)

  @Test func odpowiedz160B() throws {
    let p = try DeviceParams.parse(Fx.hex(Fx.params720))
    #expect(p.responseLength == 160)
    #expect([p.version, p.chipID, p.mediaFormat, p.mediaBus, p.modeNum] == [5, 128, 0x10, 0, 1])
    #expect(p.mediaFormat == DirectUSBWire.mediaFormatJPEG)
    #expect(p.size == PixelSize(width: 720, height: 720))
    #expect(p.fps == 60)
    #expect(p.mismatches(expected: panel).isEmpty)
    #expect(p.mismatches(expected: PixelSize(width: 800, height: 800)).count == 1)
    try p.validate(panel: panel)
    #expect(p.edid?.count == 128)
    #expect(p.edidChecksumOK == true)
    let info = try #require(p.edidInfo)
    #expect(info.manufacturer == "TST")
    #expect(info.productCode == 0x0001)
    #expect(info.name == "Test Panel")
    #expect(info.version == "1.3")
    #expect(info.preferredMode == PixelSize(width: 720, height: 720))
    #expect(info.pixelClockKHz == 40000)
    #expect(p.afterEDID.count == 16)
    #expect(p.virtualScreenHint == PixelSize(width: 800, height: 800))  // HIPOTEZA: ekran wirtualny UsbDisplay
  }

  @Test func P01_wektor800() throws {
    let p = try DeviceParams.parse(Fx.hex(Fx.vPar800))
    #expect([p.version, p.chipID, p.mediaFormat, p.mediaBus, p.modeNum, p.width, p.height, p.fps] == [1, 128, 0x10, 0, 1, 800, 800, 60])
    #expect(p.mismatches(expected: PixelSize(width: 800, height: 800)).isEmpty)
    #expect(p.tail.isEmpty)
    #expect(p.edid == nil)
  }

  @Test func P02_wektor480ZOczekiwanym720() throws {
    let w = try DeviceParams.parse(Fx.hex(Fx.vPar480)).mismatches(expected: panel)
    #expect(w.count == 1)
    #expect(w[0].contains("480x480"))
  }

  @Test func P03_krotkaOdpowiedz() throws {
    for n in [0, 1, 15] {
      #expect(throws: DirectUSBError.shortResponse(stage: "parameters", expected: 16, got: n)) {
        try DeviceParams.parse(Fx.hex(Fx.vPar800).prefix(n))
      }
    }
    _ = try DeviceParams.parse(Fx.hex(Fx.vPar800).prefix(16))
  }

  @Test func P04_dlugieOdpowiedziZachowujaOgon() throws {
    for total in [160, 256] {
      let raw = Fx.hex(Fx.vPar800) + Data(repeating: 0xEE, count: total - 16)
      let p = try DeviceParams.parse(raw)
      #expect(p.width == 800)
      #expect(p.tail == Data(repeating: 0xEE, count: total - 16))
      #expect(p.edid == nil)  // brak nagłówka EDID → nil
    }
  }

  @Test func P05_innyFormatToBladProfilu() throws {
    var raw = [UInt8](Fx.hex(Fx.params720))
    raw[4] = 0x11
    let p = try DeviceParams.parse(Data(raw))
    #expect(p.mismatches().contains { $0.contains("0x11") })
    #expect(throws: DirectUSBError.self) { try p.validate(panel: panel) }
  }

  @Test func zlyRozmiarPaneluToBladProfilu() throws {
    #expect(throws: DirectUSBError.self) { try DeviceParams.parse(Fx.hex(Fx.vPar800)).validate(panel: panel) }
  }

  @Test func P06_pulapkaLittleEndian() throws {
    #expect(Array(Fx.hex(Fx.vPar800)[10..<12]) == [0x20, 0x03])
    #expect(try DeviceParams.parse(Fx.hex(Fx.vPar800)).width == 800)  // nie 8195
  }

  @Test func kolejnoscNiezgodnosci() throws {
    var raw = [UInt8](Fx.hex(Fx.vPar800))
    raw[4] = 0x11; raw[10] = 0; raw[11] = 0; raw[12] = 0x28; raw[13] = 0x23; raw[14] = 0; raw[15] = 0  // 0×9000, fps 0
    let w = try DeviceParams.parse(Data(raw)).mismatches(expected: panel)
    #expect(w.count == 4)
    #expect(w[0].contains("media_format"))
    #expect(w[1].contains("nieprawdopodobny"))
    #expect(w[2] == "fps=0")
    #expect(w[3].contains("oczekiwano 720x720"))
  }

  @Test func zlaSumaKontrolnaEDID() throws {
    var raw = [UInt8](Fx.hex(Fx.params720))
    raw[16 + 127] ^= 0x01
    #expect(try DeviceParams.parse(Data(raw)).edidChecksumOK == false)
  }
}
