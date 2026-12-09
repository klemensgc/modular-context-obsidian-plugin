// Wspólny wzór prośby o uprawnienie macOS: stan wiersza wybiera przycisk (Allow, Open Settings, Reopen) albo napis
// „Allowed”, „Open Settings” prowadzi na stronę Prywatności właściwą dla uprawnienia, arkusz Glauki mapuje swoje stany
// na ten wzór bez zmiany tego, co sprawdza.
import Foundation
import Testing
@testable import MOCore

struct PermissionAskTests {
  private func row(_ s: PermissionAskState) -> PermissionRowModel {
    PermissionRowModel(id: "x", title: "Microphone", why: "So Glauka hears you.", state: s)
  }

  @Test func stanWierszaWybieraPrzycisk() {
    #expect(row(.ask).action == .allow && row(.ask).actionTitle == "Allow" && row(.ask).stateLine == nil)
    #expect(row(.askInSettings).action == .openSettings && row(.askInSettings).actionTitle == "Open Settings")
    #expect(row(.askInSettings).stateLine == PermissionCopy.askInSettingsLine)
    #expect(row(.denied).action == .openSettings && row(.denied).stateLine == PermissionCopy.deniedLine)
    #expect(row(.needsReopen).action == .reopen && row(.needsReopen).actionTitle == "Reopen modularOS")
    // Nadane: bez przycisku, sam napis „Allowed”.
    #expect(row(.allowed).action == nil && row(.allowed).actionTitle == nil && row(.allowed).trailingText == "Allowed")
    for s in [PermissionAskState.ask, .askInSettings, .denied, .needsReopen] { #expect(row(s).trailingText == nil) }
  }

  @Test func openSettingsProwadziNaStronePrywatnosci() {
    let base = "x-apple.systempreferences:com.apple.preference.security?"
    let expected: [PermissionAskKind: String] = [
      .microphone: base + "Privacy_Microphone", .speechRecognition: base + "Privacy_SpeechRecognition",
      .screenRecording: base + "Privacy_ScreenCapture", .accessibility: base + "Privacy_Accessibility",
      .inputMonitoring: base + "Privacy_ListenEvent",
    ]
    for k in PermissionAskKind.allCases { #expect(k.settingsURL.absoluteString == expected[k], "\(k)") }
    #expect(PermissionAskKind.allCases.filter(\.needsReopenAfterGrant) == [.screenRecording, .inputMonitoring])
  }

  @Test func arkuszGlaukiNaWspolnymWzorze() {
    #expect(GlaukaConsentSheet.kind(.microphone) == .microphone)
    #expect(GlaukaConsentSheet.kind(.speech) == .speechRecognition)
    #expect(GlaukaConsentSheet.kind(.screen) == .screenRecording)
    let talk = GlaukaConsentSheet.make(.talk, [.microphone: .allowed, .speech: .notAsked]).model
    #expect(talk.rows.map(\.state) == [.allowed, .ask])
    #expect(talk.rows.allSatisfy { !$0.why.isEmpty }, "każdy wiersz mówi, po co jest zgoda")
    #expect(talk.lead.hasPrefix(PermissionCopy.lead))
    // Zaufanie: arkusz mówi, kiedy nagrywa i kiedy patrzy.
    #expect(talk.lead.contains("Nothing is recorded until you click Speak."))
    let look = GlaukaConsentSheet.make(.look, [.screen: .denied]).model
    #expect(look.rows.map(\.state) == [.denied] && look.lead.contains("only when you ask"))
  }
}
