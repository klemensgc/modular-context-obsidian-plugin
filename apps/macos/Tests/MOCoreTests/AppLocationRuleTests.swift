// Reguła miejsca aplikacji (K0-02, D3 v2 §3.1 pkt 3, §14.2; WP2-07): `/Applications` i `~/Applications` dozwolone,
// `/Volumes/…`, `…/AppTranslocation/…` i `~/Downloads/…` → ekran „Przenieś moduleONE do Aplikacji”; binarka spoza
// bundla i `MC_DOCK_DEV=1` = tryb deweloperski; cel przeniesienia; zgodność stałych z regułą CLI w `core`
// (`node-path.ts`, test pominięty z komunikatem, gdy obok nie ma `../core`).
import Foundation
import MOCore
import Testing

private let home = "/Users/jan"

private func verdict(_ path: String, resolvedHome: String? = nil, dev: Bool = false) -> AppLocationVerdict {
  AppLocationRule.classify(bundlePath: path, home: home, resolvedHome: resolvedHome, devOverride: dev)
}

/// `core/packages/daemon/src/node-path.ts` obok repo `ekranik` (workspace moduleone); nil, gdy go nie ma.
private let nodePathTS: String? = {
  let f = URL(fileURLWithPath: #filePath)                       // …/ekranik/Tests/MOCoreTests/AppLocationRuleTests.swift
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("core/packages/daemon/src/node-path.ts").path
  return FileManager.default.fileExists(atPath: f) ? f : nil
}()

@Suite struct AppLocationRuleTests {
  @Test func folderyAplikacjeSaDozwolone() {
    #expect(verdict("/Applications/moduleONE.app") == .allowed)
    #expect(verdict("/Users/jan/Applications/moduleONE.app") == .allowed)
    #expect(verdict("/Applications/moduleONE.app/") == .allowed)                 // końcowy ukośnik
    // Jak `appLocationProblem` w CLI: podfolder i zmieniona nazwa bundla też leżą w folderze Aplikacje.
    #expect(verdict("/Applications/Narzędzia/moduleONE.app") == .allowed)
    #expect(verdict("/Applications/moduleONE 2.app") == .allowed)
  }

  @Test func obrazDyskuTranslokacjaIPobraneToEkranPrzeniesienia() {
    #expect(verdict("/Volumes/moduleONE/moduleONE.app") == .mustMove(.diskImage))
    #expect(verdict("/Volumes/moduleONE 1.0.0/moduleONE.app") == .mustMove(.diskImage))
    #expect(verdict("/private/var/folders/x1/abc/T/AppTranslocation/0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0/d/moduleONE.app")
            == .mustMove(.translocated))
    #expect(verdict("/Users/jan/Downloads/moduleONE.app") == .mustMove(.elsewhere))
    #expect(verdict("/Users/jan/Desktop/moduleONE.app") == .mustMove(.elsewhere))
  }

  @Test func podobneNazwyFolderowNieUdajaAplikacji() {
    #expect(verdict("/ApplicationsX/moduleONE.app") == .mustMove(.elsewhere))
    #expect(verdict("/Users/jan/Applications2/moduleONE.app") == .mustMove(.elsewhere))
    #expect(verdict("/Users/janek/Applications/moduleONE.app") == .mustMove(.elsewhere))      // cudzy katalog domowy
    #expect(verdict("/Applications") == .development)                                         // to nie bundel
    // Translokacja wyklucza nawet pod dozwolonym prefiksem (jak `!p.includes(TRANSLOCATION)` w CLI).
    #expect(verdict("/Users/jan/Applications/AppTranslocation/x/moduleONE.app") == .mustMove(.translocated))
  }

  @Test func katalogDomowyPoRealpath() {
    let resolved = "/Volumes/Dom/jan"
    #expect(AppLocationRule.allowedRoots(home: home, resolvedHome: resolved)
            == ["/Applications/", "/Users/jan/Applications/", "/Volumes/Dom/jan/Applications/"])
    #expect(AppLocationRule.allowedRoots(home: "/Users/jan/", resolvedHome: "/Users/jan") == ["/Applications/", "/Users/jan/Applications/"])
    // Katalog domowy na dysku zewnętrznym: jego ~/Applications jest dozwolone, reszta /Volumes — nie.
    #expect(verdict("/Volumes/Dom/jan/Applications/moduleONE.app", resolvedHome: resolved) == .allowed)
    #expect(verdict("/Volumes/Dom/jan/Downloads/moduleONE.app", resolvedHome: resolved) == .mustMove(.diskImage))
  }

  @Test func binarkaSpozaBundlaIMCDockDevToTrybDeweloperski() {
    #expect(verdict("/Users/jan/src/ekranik/.build/arm64-apple-macosx/debug/moduleONE") == .development)
    #expect(verdict("/Users/jan/Downloads/moduleONE.app", dev: true) == .development)
    #expect(verdict("/Volumes/moduleONE/moduleONE.app", dev: true) == .development)
    #expect(verdict("/Users/jan/Downloads/moduleONE.APP") == .mustMove(.elsewhere))          // rozszerzenie bez wielkości liter
  }

  @Test func celPrzeniesienia() {
    #expect(AppLocationRule.moveDestination(home: home, systemApplicationsWritable: true) == "/Applications/moduleONE.app")
    #expect(AppLocationRule.moveDestination(home: home, systemApplicationsWritable: false) == "/Users/jan/Applications/moduleONE.app")
    #expect(AppLocationRule.moveDestination(home: "/Users/jan/", systemApplicationsWritable: false) == "/Users/jan/Applications/moduleONE.app")
    // Cel zawsze przechodzi własną regułę (po przeniesieniu nie ma drugiego ekranu przeniesienia).
    for writable in [true, false] {
      #expect(verdict(AppLocationRule.moveDestination(home: home, systemApplicationsWritable: writable)) == .allowed)
    }
  }

  @Test func logBezSciezki() {
    #expect(AppLocationVerdict.allowed.logDescription == "allowed")
    #expect(AppLocationVerdict.development.logDescription == "development")
    #expect(AppLocationProblem.allCases.map { AppLocationVerdict.mustMove($0).logDescription }
            == ["must-move disk-image", "must-move translocated", "must-move elsewhere"])
  }

  @Test(.enabled(if: nodePathTS != nil, "brak ../core/packages/daemon/src/node-path.ts — zgodność z CLI niesprawdzona"))
  func staleZgodneZRegulaCLI() throws {
    let ts = try String(contentsOfFile: try #require(nodePathTS), encoding: .utf8)
    #expect(ts.contains(#"export const TRANSLOCATION = "\#(AppLocationRule.translocationMarker)";"#))
    #expect(ts.contains(#"export const APPLICATIONS = "Applications";"#))
    #expect(AppLocationRule.systemApplications == "/Applications")
  }
}
