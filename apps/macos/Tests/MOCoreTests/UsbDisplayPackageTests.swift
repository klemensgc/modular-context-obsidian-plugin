// Opis sterownika `UsbDisplay.json` (D3 v2 §2.5, §7.1, §14.2; D4 v2 §2; K0-34; WP2-10): dekodowanie pól D4 v2 §2
// (brak pola → błąd z nazwą pola, zły typ / zła wartość → błąd, nieznane pola pomijane), przypięty Team ID,
// porównanie wersji jako liczb (1.2.0 vs 1.10.0) i czysta funkcja stanu sterownika
// `notInstalled | outdated | installed | running`. Bez dysku poza katalogiem tymczasowym testu, bez LaunchServices.
import Foundation
@testable import MOCore
import Testing

/// Dokładnie przykład z D4 v2 §2 (wartości z `vendor.lock` i checkpointu 05).
private let wzorzecD4 = #"""
{"bundleID":"com.artinchip.usbdisplay","pkgId":"com.artinchip.usbdisplay","version":"1.2.0","teamID":"HMU42KYSV9",
 "sha256":"ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78","file":"UsbDisplayV1.2.0.pkg"}
"""#

private func obiekt(_ json: String) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
}

private func dane(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: o) }

private func blad(_ data: Data) -> UsbDisplayPackageError? {
  do { _ = try UsbDisplayPackage.decode(data); return nil } catch { return error as? UsbDisplayPackageError }
}

private func zPolem(_ pole: String, _ wartosc: Any) throws -> Data {
  var o = try obiekt(wzorzecD4)
  o[pole] = wartosc
  return try dane(o)
}

private final class Tmp {
  let dir: URL
  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-usbdisplay-\(UUID().uuidString)/Contents/Resources")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent()) }
  func zapisz(_ nazwa: String, _ tresc: Data) throws { try tresc.write(to: dir.appendingPathComponent(nazwa)) }
}

@Suite struct UsbDisplayPackageTests {
  // MARK: dekodowanie

  @Test func wzorzecD4Dekoduje() throws {
    let p = try UsbDisplayPackage.decode(Data(wzorzecD4.utf8))
    #expect(p == UsbDisplayPackage(bundleID: "com.artinchip.usbdisplay", pkgId: "com.artinchip.usbdisplay", version: "1.2.0",
                                   teamID: "HMU42KYSV9",
                                   sha256: "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78",
                                   file: "UsbDisplayV1.2.0.pkg"))
    #expect(p.teamID == UsbDisplayPackage.pinnedTeamID)
    #expect(UsbDisplayPackage.pinnedTeamID == "HMU42KYSV9")                 // K0-34 dosłownie
    #expect(p.driverVersion == DriverVersion(strict: "1.2.0"))
    #expect(UsbDisplayPackage.resourceName == "UsbDisplay.json")
    // Nazwy pól = klucze wzorca D4 (żadnego pola mniej ani więcej).
    #expect(Set(try obiekt(wzorzecD4).keys) == Set(UsbDisplayPackage.fieldNames))
  }

  @Test(arguments: UsbDisplayPackage.fieldNames)
  func brakPolaToBladZNazwaPola(_ pole: String) throws {
    var o = try obiekt(wzorzecD4)
    o[pole] = nil
    #expect(blad(try dane(o)) == .missingField(pole))
  }

  @Test(arguments: UsbDisplayPackage.fieldNames)
  func nullAlboLiczbaZamiastTekstuToBlad(_ pole: String) throws {
    #expect(blad(try zPolem(pole, NSNull())) == .invalidField(pole))
    #expect(blad(try zPolem(pole, 7)) == .invalidField(pole))
  }

  @Test func nieJSONAlboNieObiektToUszkodzony() {
    #expect(blad(Data()) == .corrupt)
    #expect(blad(Data("{\"bundleID\":".utf8)) == .corrupt)
    #expect(blad(Data("[]".utf8)) == .corrupt)
    #expect(blad(Data("\"UsbDisplay\"".utf8)) == .corrupt)
    #expect(blad(Data([0xEF, 0xBB, 0xBF, 0xFF])) == .corrupt)
  }

  @Test func nieznanePolaSaPomijane() throws {
    let p = try UsbDisplayPackage.decode(try zPolem("note", "dodane później"))
    #expect(p.version == "1.2.0")
  }

  @Test func zleWartosciPol() throws {
    let zle: [(String, String)] = [
      ("bundleID", ""), ("bundleID", "usbdisplay"), ("bundleID", "com.artinchip.usbdisplay\n"), ("bundleID", "com/artinchip"),
      ("pkgId", ""), ("pkgId", "com.artinchip..usbdisplay"),
      ("version", ""), ("version", "1"), ("version", "1.2.0-beta"), ("version", "v1.2.0"), ("version", "1.2.0\n"),
      ("version", "1.2.3.4.5"), ("version", "1.2.1234567890"),
      ("teamID", "hmu42kysv9"), ("teamID", "HMU42KYSV"), ("teamID", "HMU42KYSV9\n"), ("teamID", "(HMU42KYSV9)"),
      ("teamID", "ABCDE12345"),                                             // poprawny kształt, inny zespół: przypięcie K0-34
      ("sha256", "CE38B4E35992745D0701034B5C5A4729892951A49A6FA30A380361CE339C2D78"),
      ("sha256", "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d7"),
      ("sha256", "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78\n"),
      ("sha256", "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d7g"),
      ("file", ""), ("file", "UsbDisplayV1.2.0.dmg"), ("file", "drivers/UsbDisplayV1.2.0.pkg"), ("file", "../UsbDisplayV1.2.0.pkg"),
      ("file", "/Applications/UsbDisplayV1.2.0.pkg"), ("file", "..pkg"), ("file", "-x.pkg"), ("file", "Usb\nDisplay.pkg"),
      ("file", ".pkg"),
    ]
    for (pole, wartosc) in zle {
      #expect(blad(try zPolem(pole, wartosc)) == .invalidField(pole), "\(pole)=\(wartosc.debugDescription)")
    }
    // Dopuszczalne warianty.
    #expect(blad(try zPolem("version", "1.10.0")) == nil)
    #expect(blad(try zPolem("version", "1.2")) == nil)
    #expect(blad(try zPolem("file", "UsbDisplay V1.3.0.pkg")) == nil)
  }

  @Test func opisyBezSciezek() {
    let wszystkie: [UsbDisplayPackageError] = [.missingFile, .unreadable, .corrupt, .missingField("sha256"),
                                               .invalidField("teamID"), .missingPackage]
    for e in wszystkie {
      #expect(e.description.hasPrefix("usbdisplay-json: "))
      #expect(!e.description.contains("/"))
    }
  }

  // MARK: plik w zasobach

  @Test func ladowanieZZasobow() throws {
    let t = try Tmp()
    #expect(throws: UsbDisplayPackageError.missingFile) { try UsbDisplayPackage.load(resourcesDirectory: t.dir) }
    try t.zapisz("UsbDisplay.json", Data(wzorzecD4.utf8))
    #expect(throws: UsbDisplayPackageError.missingPackage) { try UsbDisplayPackage.load(resourcesDirectory: t.dir) }
    try t.zapisz("UsbDisplayV1.2.0.pkg", Data("atrapa".utf8))
    let p = try UsbDisplayPackage.load(resourcesDirectory: t.dir)
    #expect(p.file == "UsbDisplayV1.2.0.pkg")
    #expect(p.packageURL(in: t.dir) == t.dir.appendingPathComponent("UsbDisplayV1.2.0.pkg"))  // bez podkatalogu drivers/
    try t.zapisz("UsbDisplay.json", Data("{".utf8))
    #expect(throws: UsbDisplayPackageError.corrupt) { try UsbDisplayPackage.load(resourcesDirectory: t.dir) }
    try t.zapisz("UsbDisplay.json", try zPolem("teamID", "ABCDE12345"))
    #expect(throws: UsbDisplayPackageError.invalidField("teamID")) { try UsbDisplayPackage.load(resourcesDirectory: t.dir) }
  }

  @Test func katalogZamiastPlikuToNieczytelny() throws {
    let t = try Tmp()
    try FileManager.default.createDirectory(at: t.dir.appendingPathComponent("UsbDisplay.json"), withIntermediateDirectories: true)
    #expect(throws: UsbDisplayPackageError.unreadable) { try UsbDisplayPackage.load(resourcesDirectory: t.dir) }
  }

  // MARK: wersje

  @Test func wersjePorownywaneJakoLiczby() throws {
    let v120 = try #require(DriverVersion(strict: "1.2.0"))
    let v1100 = try #require(DriverVersion(strict: "1.10.0"))
    let v199 = try #require(DriverVersion(strict: "1.9.9"))
    #expect(v120 < v1100)                                                    // nie leksykograficznie („1.10” < „1.2”)
    #expect(!(v1100 < v120))
    #expect(v199 < v1100)
    #expect(v120 < v199)
    #expect(try #require(DriverVersion(strict: "1.2")) == v120)              // brakujący składnik = 0
    #expect(!(try #require(DriverVersion(strict: "1.2")) < v120))
    #expect(v120 < (try #require(DriverVersion(strict: "1.2.0.1"))))
    #expect(try #require(DriverVersion(strict: "2.0")) > v1100)
    #expect(v1100.description == "1.10.0")
    #expect("1.10.0" < "1.2.0")                                              // dla porządku: tekstowo byłoby odwrotnie
  }

  @Test func wersjaZnalezionejAplikacjiLagodnie() {
    #expect(DriverVersion(lenient: "1.2.0")?.parts == [1, 2, 0])
    #expect(DriverVersion(lenient: " 1.3 ")?.parts == [1, 3])
    #expect(DriverVersion(lenient: "1.2.0 (beta)")?.parts == [1, 2, 0])
    #expect(DriverVersion(lenient: "1.2.0-rc1")?.parts == [1, 2, 0])
    #expect(DriverVersion(lenient: "1.10")?.parts == [1, 10])
    #expect(DriverVersion(lenient: "") == nil)
    #expect(DriverVersion(lenient: "beta") == nil)
    #expect(DriverVersion(lenient: "v1.2.0") == nil)
    #expect(DriverVersion(lenient: "1234567890") == nil)                     // składnik > 9 cyfr
    #expect(DriverVersion(strict: "1.2.0 (beta)") == nil)                    // JSON tylko ściśle
  }

  // MARK: stan sterownika (D3 §7.1)

  @Test func stanSterownika() throws {
    let ocz = try #require(DriverVersion(strict: "1.2.0"))
    let app = "/Applications/UsbDisplay.app"
    func stan(_ v: String?, running: Bool = false, expected: DriverVersion? = ocz, found: Bool = true) -> UsbDisplayDriverState {
      UsbDisplayDriverState.detect(found: found ? UsbDisplayFound(path: app, version: v) : nil, running: running, expected: expected)
    }
    #expect(stan(nil, found: false) == .notInstalled)
    #expect(stan(nil, running: true, found: false) == .notInstalled)
    #expect(stan("1.1.9") == .outdated(found: "1.1.9"))
    #expect(stan("1.2.0") == .installed(version: "1.2.0"))
    #expect(stan("1.2") == .installed(version: "1.2"))
    #expect(stan("1.10.0") == .installed(version: "1.10.0"))                 // nowsza (1.10 > 1.2) — nie „przestarzała”
    #expect(stan("1.2.0", running: true) == .running(version: "1.2.0"))
    #expect(stan("1.1.0", running: true) == .outdated(found: "1.1.0"))       // działa, ale stara: „Zainstaluj”
    #expect(stan(nil) == .outdated(found: nil))                              // brak CFBundleShortVersionString
    #expect(stan("nieznana") == .outdated(found: "nieznana"))
    #expect(stan("1.0.0", expected: nil) == .installed(version: "1.0.0"))    // bez UsbDisplay.json: bez „przestarzałej”
    #expect(stan("1.0.0", running: true, expected: nil) == .running(version: "1.0.0"))
  }

  @Test func potrzebaInstalacjiIKlasaDoLogu() {
    #expect(UsbDisplayDriverState.notInstalled.needsInstall)
    #expect(UsbDisplayDriverState.outdated(found: "1.1.0").needsInstall)
    #expect(!UsbDisplayDriverState.installed(version: "1.2.0").needsInstall)
    #expect(!UsbDisplayDriverState.running(version: "1.2.0").needsInstall)
    #expect(UsbDisplayDriverState.outdated(found: nil).logClass == "outdated(?)")
    #expect(UsbDisplayDriverState.running(version: "1.2.0").logClass == "running(1.2.0)")
  }
}
