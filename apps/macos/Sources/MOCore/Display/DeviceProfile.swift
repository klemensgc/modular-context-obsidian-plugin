// Profil urządzenia moduleONE (D3 v2 §8.2, K0-35, K0-35a, K0-35b; WP2-11): tylko nasz moduł, nie „każdy ArtInChip”.
// Wartości ZAOBSERWOWANE na urządzeniu: E03 — iface 0 vendor 0xFF,
// bulk OUT 0x01 / IN 0x81, wMaxPacketSize 512; E04 — panel 720 × 720 @ 60, JPEG (`media_format 0x10`); E07 —
// 30 FPS płynnie, q60 ≈ q85, 800 × 800 daje śmieci (zawsze dokładnie 720 × 720). UsbDisplay wystawia hostowi
// wirtualny ekran 800 × 800 pt (Compat, `pageZoom = 800/720`). Kawałki 16 KB w aplikacji (K0-35a).
// K0-35b: `DeviceProfile.moduleONE` = `DirectUSBProfile.moduleONE` z WP2-18 w polach wspólnych (sprawdza test);
// `directUSB` daje profil automatu dla WP2-19 z tych samych liczb.
import CoreGraphics
import Foundation

public struct DeviceProfile: Equatable, Sendable {
  /// USB modułu (ArtInChip) = `MODUL_PRODUCENT`/`MODUL_PRODUKT` z `ModuleSelection.swift`.
  public let vid: UInt16
  public let pid: UInt16
  /// Dotyk WCH (HID na wyłączność, `TouchInput`), niezależny od transportu (D3 §8.1).
  public let touchVid: UInt16
  public let touchPid: UInt16
  public let iface: UInt8
  public let epOut: UInt8
  public let epIn: UInt8
  public let maxPacket: Int
  /// Panel w pikselach: render i JPEG dokładnie tego rozmiaru (DirectUSB).
  public let panelPixels: PixelSize
  /// Wirtualny ekran hosta UsbDisplay (Compat) w punktach.
  public let compatScreenPoints: CGSize
  /// Szerokość projektu strony (`pageZoom = szerokość / designWidth`, K0-29).
  public let designWidth: Int
  /// `kCGImageDestinationLossyCompressionQuality` (K0-36).
  public let jpegQuality: Double
  public let chunkBytes: Int
  /// Górny rytm klatek DirectUSB (K0-36; po HW-13 może spaść do 15).
  public let fps: Int

  public init(
    vid: UInt16, pid: UInt16, touchVid: UInt16, touchPid: UInt16, iface: UInt8, epOut: UInt8, epIn: UInt8,
    maxPacket: Int, panelPixels: PixelSize, compatScreenPoints: CGSize, designWidth: Int, jpegQuality: Double,
    chunkBytes: Int, fps: Int
  ) {
    self.vid = vid
    self.pid = pid
    self.touchVid = touchVid
    self.touchPid = touchPid
    self.iface = iface
    self.epOut = epOut
    self.epIn = epIn
    self.maxPacket = maxPacket
    self.panelPixels = panelPixels
    self.compatScreenPoints = compatScreenPoints
    self.designWidth = designWidth
    self.jpegQuality = jpegQuality
    self.chunkBytes = chunkBytes
    self.fps = fps
  }

  public static let moduleONE = DeviceProfile(
    vid: 0x33C3, pid: 0x0E05, touchVid: 0x27C0, touchPid: 0x0859,
    iface: 0, epOut: 0x01, epIn: 0x81, maxPacket: 512,                              // E03 (ZAOBSERWOWANE)
    panelPixels: PixelSize(width: 720, height: 720),                                  // E04: 720×720@60, JPEG 0x10
    compatScreenPoints: CGSize(width: 800, height: 800),                              // E04: wirtualny ekran UsbDisplay
    designWidth: 720, jpegQuality: 0.6, chunkBytes: 16 * 1024, fps: 30)

  /// Czy para vid/pid to nasz moduł.
  public func matches(vid: UInt16, pid: UInt16) -> Bool { vid == self.vid && pid == self.pid }

  /// Profil automatu `DirectUSBSession` (WP2-18) z liczb tego profilu; limity czasu i budżety zostają z
  /// `DirectUSBProfile` (lustro badań).
  public var directUSB: DirectUSBProfile {
    var p = DirectUSBProfile()
    p.vid = vid
    p.pid = pid
    p.interface = iface
    p.epOut = epOut
    p.epIn = epIn
    p.maxPacket = maxPacket
    p.panel = panelPixels
    p.chunkBytes = chunkBytes
    return p
  }
}
