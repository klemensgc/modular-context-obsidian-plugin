// Typy transportu obrazu (WP2-11, D3 v2 §8.2–8.3, §3.2, K0-35, K0-35b): odwzorowanie automatu DirectUSB z WP2-18
// 1:1, profil urządzenia zgodny z E03/E04 i z `DirectUSBProfile`, reguła Compat (tabela D3 §8.3), wiersz modułu
// menu statusu, flaga backendu ↔ rodzaj transportu. Czyste wartości, bez AppKit, IOKit i USB.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct DisplayLinkStateTests {

  // MARK: K0-35b

  @Test func stanDirectUSBOdwzorowany1do1() {
    let pairs: [(DirectUSBState, DisplayLinkState)] = [
      (.absent, .absent), (.detected, .detected), (.busy(owner: "UsbDisplay"), .busy(owner: "UsbDisplay")),
      (.busy(owner: "Ekranik (stary)"), .busy(owner: "Ekranik (stary)")), (.claimed, .claimed),
      (.authenticated, .authenticated), (.streaming, .streaming), (.recovering(attempt: 1), .recovering(attempt: 1)),
      (.recovering(attempt: 3), .recovering(attempt: 3)),
      (.fault(.accessDenied(code: Int32(bitPattern: 0xE000_02C5))), .fault(.accessDenied(code: Int32(bitPattern: 0xE000_02C5)))),
      (.fault(.protocolError("params")), .fault(.protocolError("params"))),
      (.fault(.timeout(stage: "auth1_read")), .fault(.timeout(stage: "auth1_read"))),
      (.fault(.unknown("x")), .fault(.unknown("x"))),
    ]
    for (d, expected) in pairs {
      #expect(DisplayLinkState(d) == expected, "\(d)")
      // Te same nazwy stanów w dzienniku (przyczyny fault mają własny, krótszy zapis klasy).
      if !expected.isFault { #expect(DisplayLinkState(d).description == d.description, "\(d)") }
    }
  }

  @Test func urzadzenieUSBTamIZPowrotem() {
    let u = USBDeviceInfo(registryID: 0x1_0000_0001, vid: 0x33C3, pid: 0x0E05, bcdDevice: 0x0100, locationID: 0x0100_0000)
    let d = DisplayDeviceInfo(u)
    #expect(d == DisplayDeviceInfo(registryID: 0x1_0000_0001, bcdDevice: 0x0100, locationID: 0x0100_0000))
    #expect(d.usbDeviceInfo() == u)
    #expect(d.description == "id=0x100000001 loc=0x01000000 bcd=0x0100")
  }

  // MARK: profil (E03/E04/E07, K0-35a)

  @Test func profilModulZgodnyZPomiaramiIZDirectUSB() {
    let p = DeviceProfile.moduleONE
    #expect(p.vid == 0x33C3 && p.pid == 0x0E05)
    #expect(UInt32(p.vid) == MODUL_PRODUCENT && UInt32(p.pid) == MODUL_PRODUKT)
    #expect(p.touchVid == 0x27C0 && p.touchPid == 0x0859)
    #expect(p.iface == 0 && p.epOut == 0x01 && p.epIn == 0x81 && p.maxPacket == 512)
    #expect(p.panelPixels == PixelSize(width: 720, height: 720))
    #expect(p.compatScreenPoints == CGSize(width: 800, height: 800))
    #expect(p.designWidth == 720 && p.jpegQuality == 0.6 && p.fps == 30)
    #expect(p.chunkBytes == 16 * 1024)
    #expect(p.matches(vid: 0x33C3, pid: 0x0E05) && !p.matches(vid: 0x27C0, pid: 0x0859))
    // K0-35b: wspólne pola = profil automatu WP2-18; `directUSB` daje dokładnie `DirectUSBProfile.moduleONE`.
    let d = DirectUSBProfile.moduleONE
    #expect(d.vid == p.vid && d.pid == p.pid && d.interface == p.iface && d.epOut == p.epOut && d.epIn == p.epIn)
    #expect(d.maxPacket == p.maxPacket && d.panel == p.panelPixels && d.chunkBytes == p.chunkBytes)
    #expect(p.directUSB == d)
  }

  // MARK: reguła Compat (D3 §8.3)

  private func inputs(
    opened: Bool = true, usb: Bool = true, driver: UsbDisplayDriverState = .running(version: "1.2.0"),
    expected: String? = "1.2.0", screen: CGDirectDisplayID? = nil, noScreenFor: Double? = nil
  ) -> CompatLinkRule.Inputs {
    CompatLinkRule.Inputs(opened: opened, usbPresent: usb, driver: driver, expectedDriverVersion: expected,
                          screen: screen, noScreenFor: noScreenFor)
  }

  @Test func compatBezUSBAlboPrzedOpenToAbsentNiezaleznieOdEkranow() {
    for screen in [nil, CGDirectDisplayID(7)] {
      for driver: UsbDisplayDriverState in [.notInstalled, .outdated(found: "1.0"), .installed(version: "1.2.0"), .running(version: "1.2.0")] {
        #expect(CompatLinkRule.state(inputs(usb: false, driver: driver, screen: screen)) == .absent)
        #expect(CompatLinkRule.state(inputs(opened: false, driver: driver, screen: screen)) == .absent)
        #expect(CompatLinkRule.status(inputs(usb: false, driver: driver, screen: screen)).surface == .none)
      }
    }
  }

  @Test func compatSterownikBrakujacyAlboPrzestarzalyToFault() {
    #expect(CompatLinkRule.state(inputs(driver: .notInstalled)) == .fault(.driverMissing))
    #expect(CompatLinkRule.state(inputs(driver: .outdated(found: "1.1.0"))) == .fault(.driverOutdated(found: "1.1.0", need: "1.2.0")))
    #expect(CompatLinkRule.state(inputs(driver: .outdated(found: nil), expected: nil)) == .fault(.driverOutdated(found: "?", need: "?")))
    // Licznik 20 s nie biegnie bez sterownika (instrukcja to „zainstaluj”, nie „nadaj zgodę UsbDisplay”).
    #expect(!CompatLinkRule.waitsForScreen(inputs(driver: .notInstalled)))
    #expect(CompatLinkRule.state(inputs(driver: .notInstalled, noScreenFor: 99)) == .fault(.driverMissing))
  }

  @Test func compatCzekanieNaEkranI20s() {
    for driver: UsbDisplayDriverState in [.installed(version: "1.2.0"), .running(version: "1.10.0")] {
      #expect(CompatLinkRule.waitsForScreen(inputs(driver: driver)))
      #expect(CompatLinkRule.state(inputs(driver: driver)) == .detected)
      #expect(CompatLinkRule.state(inputs(driver: driver, noScreenFor: 0)) == .detected)
      #expect(CompatLinkRule.state(inputs(driver: driver, noScreenFor: 19.9)) == .detected)
      #expect(CompatLinkRule.state(inputs(driver: driver, noScreenFor: 20)) == .fault(.screenMissing(seconds: 20)))
    }
    #expect(CompatLinkRule.screenMissingSeconds == 20)
  }

  @Test func compatEkranModuluToStreamingZPowierzchnia() {
    // Ekran ma pierwszeństwo także przed przestarzałym sterownikiem i po 20 s (zachowanie sprzed WP2-11).
    for driver: UsbDisplayDriverState in [.running(version: "1.2.0"), .installed(version: "1.2.0"), .outdated(found: "1.0")] {
      let s = CompatLinkRule.status(inputs(driver: driver, screen: 42, noScreenFor: 25), diagnostics: ["rule": "vendor"])
      #expect(s.state == .streaming)
      #expect(s.surface == .screen(42))
      #expect(s.diagnostics == ["rule": "vendor"])
      #expect(!CompatLinkRule.waitsForScreen(inputs(driver: driver, screen: 42)))
    }
    // Poza streamingiem powierzchni nie ma.
    #expect(CompatLinkRule.status(inputs(driver: .running(version: "1.2.0"))).surface == .none)
  }

  // MARK: stany, błędy, wiersz modułu

  @Test func retryTylkoZFaultIBusyWgStanu() {
    let retryable: [DisplayLinkState] = [.busy(owner: "nieznany"), .fault(.driverMissing), .fault(.unknown("x"))]
    let other: [DisplayLinkState] = [.absent, .detected, .claimed, .authenticated, .streaming, .recovering(attempt: 2)]
    let all = retryable.allSatisfy { $0.isRetryable }
    let none = !other.contains { $0.isRetryable }
    #expect(all)
    #expect(none)
    #expect(DisplayFault.driverMissing.isDriver && DisplayFault.driverOutdated(found: "1", need: "2").isDriver)
    #expect(!DisplayFault.screenMissing(seconds: 20).isDriver && !DisplayFault.timeout(stage: "x").isDriver)
  }

  @Test func bladCzasownikaDajePrzyczyneFault() {
    #expect(DisplayTransportError.failed(.timeout(stage: "open")).fault == .timeout(stage: "open"))
    #expect(DisplayTransportError.unavailable(.directUSB).fault == .unknown("unavailable:direct"))
    #expect(DisplayTransportError.unsupported("sendFrame").fault == .unknown("unsupported:sendFrame"))
    #expect(DisplayTransportError.notOpen("authenticate").fault == .unknown("notOpen:authenticate"))
    #expect(DisplayFault.accessDenied(code: Int32(bitPattern: 0xE000_02C1)).description == "accessDenied(0xe00002c1)")
  }

  @Test func wierszModuluWMenuStatusu() {
    typealias I = DisplayIndicator
    #expect(I.of(kind: nil, state: .streaming, imageProof: true) == .absent)
    #expect(I.of(kind: .usbDisplayCompat, state: .absent, imageProof: true) == .absent)
    #expect(I.of(kind: .usbDisplayCompat, state: .streaming, imageProof: true) == .okCompat)
    #expect(I.of(kind: .directUSB, state: .streaming, imageProof: true) == .okDirect)
    #expect(I.of(kind: .usbDisplayCompat, state: .streaming, imageProof: false) == .unconfirmed)  // K0-31
    #expect(I.of(kind: .usbDisplayCompat, state: .fault(.driverMissing), imageProof: true) == .noDriver)
    #expect(I.of(kind: .usbDisplayCompat, state: .fault(.driverOutdated(found: "1", need: "2")), imageProof: false) == .noDriver)
    for s: DisplayLinkState in [.detected, .busy(owner: "UsbDisplay"), .claimed, .authenticated, .recovering(attempt: 1),
                                .fault(.screenMissing(seconds: 20)), .fault(.timeout(stage: "x"))] {
      #expect(I.of(kind: .usbDisplayCompat, state: s, imageProof: true) == .unconfirmed, "\(s)")
    }
  }

  @Test func flagaBackenduIRodzajTransportu() {
    #expect(DisplayTransportKind(.compat) == .usbDisplayCompat)
    #expect(DisplayTransportKind(.direct) == .directUSB)
    for k in DisplayTransportKind.allCases { #expect(DisplayTransportKind(k.backend) == k) }
    #expect(DisplayTransportKind(Flags.defaultBackend) == .usbDisplayCompat)    // compat do PASS E10-lite (K0-35)
    #expect(DisplayTransportKind.usbDisplayCompat.logName == "compat")
    #expect(DisplayTransportKind.directUSB.logName == "direct")
  }
}
