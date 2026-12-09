// DriverBundle (WP-PAKIET P-5): build bez sterownika UsbDisplay (`make-app.sh --bez-sterownika`, tryb „Notch only”)
// nie jest „uszkodzoną instalacją”. Reguła: `bundled` (jest `UsbDisplay.json` i pkg) · `notBundled`
// (`BUILDINFO.usbDisplayPkg == "none"` i brak `UsbDisplay.json`) · `broken` (reszta). Czysta logika plus jeden
// przypadek z katalogiem tymczasowym (`UsbDisplayPackage.load` + `BuildInfoLoad.load`), bez LaunchServices.
import Foundation
@testable import MOCore
import Testing

private let pakiet = UsbDisplayPackage(bundleID: "com.artinchip.usbdisplay", pkgId: "com.artinchip.usbdisplay",
                                       version: "1.2.0", teamID: "HMU42KYSV9",
                                       sha256: "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78",
                                       file: "UsbDisplayV1.2.0.pkg")
private let bez = BuildInfo(buildNumber: 1, usbDisplayPkg: BuildInfo.noDriver)
private let ze = BuildInfo(buildNumber: 1, usbDisplayPkg: "1.2.0")

@Suite struct DriverBundleTests {
  @Test func zwyklyBuildZeSterownikiem() {
    for b in [ze, BuildInfo(buildNumber: 1), nil] as [BuildInfo?] {
      let r = DriverBundle.evaluate(buildInfo: b, package: .success(pakiet))
      #expect(r == .bundled(pakiet) && r.allowsModuleMode && r.problem == nil && r.logClass == "bundled")
    }
  }

  @Test func buildBezSterownikaToNieUszkodzonaInstalacja() {
    let r = DriverBundle.evaluate(buildInfo: bez, package: .failure(.missingFile))
    #expect(r == .notBundled && !r.allowsModuleMode && r.problem == nil && r.logClass == "notBundled")
    #expect(DriverBundle.notBundledMessage.hasPrefix("This build has no moduleONE driver."))
    #expect(DriverBundle.notBundledMessage.contains("scripts/zbuduj.sh --sterownik <pkg>"))
  }

  @Test func brakPlikuBezDeklaracjiNadalUszkodzony() {
    // Starszy BUILDINFO (bez klucza), deklaracja „1.2.0” i brak BUILDINFO: brak UsbDisplay.json = uszkodzona instalacja.
    for b in [ze, BuildInfo(buildNumber: 1), nil] as [BuildInfo?] {
      let r = DriverBundle.evaluate(buildInfo: b, package: .failure(.missingFile))
      #expect(r == .broken(.missingFile) && !r.allowsModuleMode && r.problem == .missingFile)
    }
    #expect(DriverBundle.evaluate(buildInfo: ze, package: .failure(.missingPackage)) == .broken(.missingPackage))
  }

  @Test func deklaracjaNoneZPlikiemSterownikaToRozjazd() {
    // make-app.sh zakazuje UsbDisplay.json w buildzie bez sterownika — obecny plik (dobry albo zły) = broken.
    let cases: [Result<UsbDisplayPackage, UsbDisplayPackageError>] =
      [.success(pakiet), .failure(.missingPackage), .failure(.corrupt), .failure(.unreadable), .failure(.invalidField("teamID"))]
    for p in cases {
      let r = DriverBundle.evaluate(buildInfo: bez, package: p)
      #expect(r == .broken(.presentInNoDriverBuild) && !r.allowsModuleMode)
    }
    #expect(UsbDisplayPackageError.presentInNoDriverBuild.description == "usbdisplay-json: obecny w buildzie bez sterownika")
  }

  @Test func zasobyZDyskuJakWBundluBezSterownika() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-driver-bundle-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(#"{"buildNumber":3,"usbDisplayPkg":"none"}"#.utf8).write(to: dir.appendingPathComponent(BUILDINFO_FILE))
    func pkg() -> Result<UsbDisplayPackage, UsbDisplayPackageError> {
      do { return .success(try UsbDisplayPackage.load(resourcesDirectory: dir)) } catch {
        return .failure(error as? UsbDisplayPackageError ?? .unreadable)
      }
    }
    let info = BuildInfoLoad.load(resourcesDirectory: dir).info
    #expect(DriverBundle.evaluate(buildInfo: info, package: pkg()) == .notBundled)
    try Data("{}".utf8).write(to: dir.appendingPathComponent(UsbDisplayPackage.resourceName))
    #expect(DriverBundle.evaluate(buildInfo: info, package: pkg()) == .broken(.presentInNoDriverBuild))
  }
}
