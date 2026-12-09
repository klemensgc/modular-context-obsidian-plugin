// „Cancel Update” w oknie postępu: identyfikator przebiegu, Cancel w czasie przygotowania (skrypt nie rusza),
// Cancel po starcie skryptu (znacznik z identyfikatorem, aplikacja nie zamyka się do podmiany), nieudany zapis znacznika.
import Foundation
import Testing
@testable import MOCore

private func tmpDir() -> String {
  var t = Array("/private/tmp/mo-run-control.XXXXXX".utf8CString)
  return t.withUnsafeMutableBufferPointer { String(cString: mkdtemp($0.baseAddress!)!) }
}

@Suite struct GitUpdateRunControlTests {
  /// Ta sama kolejność co `GitUpdater.startInstall` → przygotowanie poza wątkiem głównym → `launch` na głównym.
  /// Przygotowanie trwa, użytkownik klika Cancel od razu: instalator nie startuje ani razu.
  @Test @MainActor func cancelPrzyOpoznionymPrzygotowaniuNieStartujeInstalatora() async {
    let dir = tmpDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
    let cancelFile = (dir as NSString).appendingPathComponent("anuluj")
    let rc = GitUpdateRunControl(cancelFile: cancelFile)
    var starts = 0
    rc.begin()
    let run = rc.id
    let prepared = Task.detached { try? await Task.sleep(nanoseconds: 300_000_000) }   // env powłoki, kopia skryptu
    #expect(rc.cancel() == .cancelled)
    await prepared.value
    if rc.mayLaunch(run: run) { starts += 1 }
    #expect(starts == 0)
    #expect(rc.phase == .ended && !rc.mayQuitForUpdate)
    #expect(!FileManager.default.fileExists(atPath: cancelFile))
  }

  @Test func cancelPoStarcieZapisujeIdentyfikatorIBlokujeZamkniecie() throws {
    let dir = tmpDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
    let cancelFile = (dir as NSString).appendingPathComponent("anuluj")
    let rc = GitUpdateRunControl(cancelFile: cancelFile)
    rc.begin(id: "przebieg-1")
    #expect(rc.mayLaunch(run: "przebieg-1") && rc.mayQuitForUpdate)
    #expect(!rc.mayLaunch(run: "przebieg-1"))                                     // drugi start tego samego przebiegu nie przechodzi
    #expect(rc.cancel() == .cancelling)
    #expect(try String(contentsOfFile: cancelFile, encoding: .utf8) == "przebieg-1\n")
    #expect(!rc.mayQuitForUpdate)                                  // „@@ zamknij” po Cancel: aplikacja zostaje
    #expect(rc.cancel() == .cancelling)                            // drugi klik nic nie psuje
    rc.end()
    #expect(rc.cancel() == .ignored)
    rc.begin()                                                     // następny przebieg: własny identyfikator, bez anulowania
    #expect(rc.id != "przebieg-1" && !rc.cancelRequested && rc.mayLaunch(run: rc.id) && rc.mayQuitForUpdate)
  }

  @Test func nieudanyZapisZnacznikaNieUdajeAnulowania() {
    let rc = GitUpdateRunControl(cancelFile: "/private/tmp/mo-run-control-brak-\(getpid())/nie-ma/anuluj")
    rc.begin()
    #expect(rc.mayLaunch(run: rc.id))
    #expect(rc.cancel() == .notDelivered)
    #expect(!rc.cancelRequested && rc.mayQuitForUpdate)
  }

  /// Cancel, a zaraz potem nowy przebieg: spóźnione przygotowanie anulowanego przebiegu nie startuje skryptu za nowy.
  @Test func spoznionePrzygotowanieAnulowanegoPrzebieguNieStartuje() {
    let dir = tmpDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
    let rc = GitUpdateRunControl(cancelFile: (dir as NSString).appendingPathComponent("anuluj"))
    rc.begin(id: "przebieg-1")
    #expect(rc.cancel() == .cancelled)
    rc.begin(id: "przebieg-2")
    #expect(!rc.mayLaunch(run: "przebieg-1"))
    #expect(rc.mayLaunch(run: "przebieg-2"))
    #expect(!rc.mayLaunch(run: "przebieg-2"))
  }
}
