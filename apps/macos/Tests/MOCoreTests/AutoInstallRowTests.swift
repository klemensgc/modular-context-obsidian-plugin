// Settings › About › „Install updates automatically” (K0-113): shown only for copies that update through Sparkle,
// one toggle in the column (space) and in the classic window.
import Foundation
import Testing
@testable import MOCore

@Suite struct AutoInstallRowTests {
  private let tel = TelemetryAboutInput(status: nil, vault: .none)

  /// The update pane of a downloaded copy (no update from source).
  private var sparkleCopy: AboutUpdatePane {
    AboutUpdatePane.make(enabled: false, background: true, state: .idle, check: nil, checking: false, lastCheck: nil,
                         restore: nil, now: Date(timeIntervalSince1970: 1_800_000_000))
  }

  private func input(_ auto: Bool?, focus: AboutRow? = nil, update: AboutUpdatePane? = nil) -> AboutPaneInput {
    AboutPaneInput(version: "2.6.0", update: update ?? sparkleCopy, autoInstall: auto, telemetry: tel, focus: focus)
  }

  @Test func ukrytyBezSparkle() {
    #expect(AboutPane.rows(input(nil)) == [.updates, .reports, .installId, .report])
    #expect(AboutPane.make(input(nil)).line(.autoInstall) == nil)
    #expect(AboutPane.classic(input(nil)).row(.autoInstall) == nil)
  }

  @Test func zaraPodAktualizacjami() {
    #expect(AboutPane.rows(input(true)) == [.updates, .autoInstall, .reports, .installId, .report])
    #expect(AboutPane.move(input(true, focus: .updates), by: 1) == .autoInstall)
  }

  @Test func kolumnaWlaczony() {
    let m = AboutPane.make(input(true, focus: .autoInstall))
    let l = m.line(.autoInstall)
    #expect(l?.label == "install updates automatically")
    #expect(l?.value == "on")
    #expect(l?.focused == true)
    #expect(m.help.map(\.text) == [AboutPane.autoInstallHelp])
    #expect(AboutPane.action(MPKeyEvent(.space), m) == .setAutoInstall(false))
    #expect(AboutPane.action(MPKeyEvent(.space, isRepeat: true), m) == AboutAction.none)
  }

  @Test func kolumnaWylaczony() {
    let m = AboutPane.make(input(false, focus: .autoInstall))
    #expect(m.line(.autoInstall)?.value == "off")
    #expect(AboutPane.action(MPKeyEvent(.space), m) == .setAutoInstall(true))
  }

  @Test func oknoKlasycznePrzelacznik() {
    let on = AboutPane.classic(input(true)).row(.autoInstall)
    #expect(on?.title == "Install updates automatically")
    #expect(on?.control == .toggle(on: true, action: .setAutoInstall(false)))
    #expect(on?.help.map(\.text) == [AboutPane.autoInstallHelp])
    let off = AboutPane.classic(input(false)).row(.autoInstall)
    #expect(off?.control == .toggle(on: false, action: .setAutoInstall(true)))
  }

  /// Without the update pane the row still stands in its own group, before the reports.
  @Test func bezPaneluAktualizacji() {
    let i = AboutPaneInput(version: "2.6.0", update: nil, autoInstall: true, telemetry: tel)
    #expect(AboutPane.rows(i) == [.autoInstall, .reports, .installId, .report])
    #expect(AboutPane.make(i).groups.first?.map(\.row) == [.autoInstall])
  }
}
