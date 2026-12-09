// Arkusz zgód Glauki na wspólnym wzorze prośby o uprawnienie, klikany prawdziwą drogą: przyciski wiersza wołają
// `PermissionRowActions.run` (to samo wywołanie co przycisk w widoku), a stopka „Not now” i „Done” to akcje okna.
// „Open Settings” otwiera stronę Prywatności tego samego uprawnienia, o które pyta wiersz. Żadna prośba o uprawnienie
// nie pada przy starcie aplikacji: arkusz wołają tylko pierwsze Talk i pierwsze Look. Nic nie prosi systemu, okno
// nie jest pokazywane.
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private final class Calls {
  var log: [String] = []
  var actions: GlaukaPermissionsActions {
    GlaukaPermissionsActions(allow: { self.log.append("allow \($0.rawValue)") },
                             openSettings: { self.log.append("settings \($0.rawValue)") },
                             restartNow: { self.log.append("restart") }, done: { self.log.append("done") })
  }
}

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources")

struct PermissionSheetAppTests {
  @Test func klikWWierszuIStopce() {
    let c = Calls()
    let sheet = GlaukaConsentSheet.make(.talk, [.microphone: .notAsked, .speech: .denied])
    let v = GlaukaPermissionsView(sheet: sheet, actions: c.actions)
    for r in sheet.model.rows { if let a = r.action { v.rowActions.run(a, id: r.id) } }
    #expect(c.log == ["allow microphone", "settings speech"])
    let look = GlaukaConsentSheet.make(.look, [.screen: .needsRelaunch])
    let lv = GlaukaPermissionsView(sheet: look, actions: c.actions)
    lv.rowActions.run(look.model.rows[0].action!, id: look.model.rows[0].id)
    #expect(c.log.last == "restart")
    // Stopka: „Not now” i „Done” zamykają arkusz (Done zawsze aktywny; zgody nie blokują zamknięcia).
    let body = (v.body as Any) as? PermissionSheetView
    #expect(body != nil)
    body?.notNow()
    body?.done()
    #expect(c.log.suffix(2) == ["done", "done"])
    // Nadane: bez przycisku.
    let all = GlaukaConsentSheet.make(.talk, [.microphone: .allowed, .speech: .allowed]).model
    #expect(all.rows.allSatisfy { $0.action == nil && $0.trailingText == "Allowed" })
  }

  @Test func openSettingsTaSamaStronaCoWiersz() {
    for item in GlaukaConsentItem.allCases {
      let opened = GlaukaPermissionsSheet.permission(item).settingsURL?.absoluteString
      #expect(opened == GlaukaConsentSheet.kind(item).settingsURL.absoluteString, "\(item)")
    }
    #expect(Permission.accessibility.settingsURL == PermissionAskKind.accessibility.settingsURL)
    #expect(Permission.inputMonitoring.settingsURL == PermissionAskKind.inputMonitoring.settingsURL)
  }

  @Test func zadnaProsbaOUprawnienieNaStarcie() throws {
    // Start aplikacji nie woła arkusza ani prośby o zgody Glauki.
    for f in ["moduleONE/main.swift", "moduleONE/App/AppDelegate.swift"] {
      let s = try String(contentsOf: sources.appendingPathComponent(f), encoding: .utf8)
      for zakaz in ["GlaukaPermissionsSheet", "PermissionSheetView", "Permissions.shared.request("] {
        #expect(!s.contains(zakaz), "\(f): \(zakaz)")
      }
    }
    // Arkusz pokazują wyłącznie pierwsze Talk i pierwsze Look (sterownik postaci), nikt inny.
    let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    var callers: [String] = []
    while let u = e?.nextObject() as? URL {
      guard u.pathExtension == "swift", u.lastPathComponent != "GlaukaPermissionsSheet.swift" else { continue }
      let s = try String(contentsOf: u, encoding: .utf8)
      if s.contains("GlaukaPermissionsSheet.ifNeeded(") || s.contains("GlaukaPermissionsSheet.show(") {
        callers.append(u.lastPathComponent)
      }
    }
    #expect(callers == ["GlaukaPetController.swift"])
    // Arkusz pokazuje się tylko raz na użycie i tylko, gdy czegoś brakuje.
    #expect(!GlaukaConsent.needsSheet(.talk, [:], shownBefore: true))
    #expect(!GlaukaConsent.needsSheet(.talk, [.microphone: .allowed, .speech: .allowed], shownBefore: false))
  }
}
