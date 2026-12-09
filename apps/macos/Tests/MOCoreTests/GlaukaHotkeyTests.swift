// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §4 „Skrót ⌥V”, doprecyzowanie koordynatora 1): skrót „Look”
// rejestrowany tylko przy `commander.glauka.draft`, zmiana w Ustawieniach, kolizja (kombinacja zajęta), zdanie o
// zabranym znaku raz na kombinację (sonda 17.11: ⌥V na Polski Pro wpisuje √).
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaHotkeyTests {
  @Test func noDraftNoRegistration() {
    var p = GlaukaHotkeyPlan()
    #expect(p.update(setting: .optionV, draftAvailable: false) == .none)
    #expect(p.update(setting: .optionV, draftAvailable: true) == .register(.optionV))
    #expect(p.registered(.optionV, status: .registered(takes: nil)) == nil)
    #expect(p.update(setting: .optionV, draftAvailable: true) == .none)
    // Usługa straciła `draft` (stara wersja po restarcie): skrót zdjęty.
    #expect(p.update(setting: .optionV, draftAvailable: false) == .unregister)
  }

  @Test func change() {
    var p = GlaukaHotkeyPlan()
    _ = p.update(setting: .optionV, draftAvailable: true)
    let takes = GlaukaHotkey.optionV.takesCharacterSentence(typed: "√")
    #expect(p.registered(.optionV, status: .registered(takes: takes)) == "⌥V types √ on this keyboard. Glauka takes it now. Change in Settings.")
    #expect(p.update(setting: .controlOptionG, draftAvailable: true) == .register(.controlOptionG))
    #expect(p.registered(.controlOptionG, status: .registered(takes: nil)) == nil)
    #expect(p.registered == .controlOptionG)
    // Off w Ustawieniach.
    #expect(p.update(setting: nil, draftAvailable: true) == .unregister)
    // Powrót do ⌥V: rejestracja jeszcze raz, zdanie o znaku już nie (padło raz).
    #expect(p.update(setting: .optionV, draftAvailable: true) == .register(.optionV))
    #expect(p.registered(.optionV, status: .registered(takes: takes)) == nil)
  }

  @Test func collision() {
    var p = GlaukaHotkeyPlan()
    _ = p.update(setting: .commandShiftL, draftAvailable: true)
    #expect(p.registered(.commandShiftL, status: .failed(code: -9878)) == "This shortcut is taken by another app. Pick another one.")
    #expect(p.registered == nil && p.collided == .commandShiftL)
    // Ta sama zajęta kombinacja przy kolejnej migawce: bez ponawiania (nie młóci Carbon co sekundę).
    #expect(p.update(setting: .commandShiftL, draftAvailable: true) == .none)
    // Inna kombinacja: rejestracja.
    #expect(p.update(setting: .controlOptionV, draftAvailable: true) == .register(.controlOptionV))
    #expect(p.registered(.controlOptionV, status: .registered(takes: nil)) == nil && p.collided == nil)
  }

  @Test func storageAndDisplay() {
    #expect(GlaukaHotkey.parse("opt+v") == .optionV && GlaukaHotkey.optionV.display == "⌥V")
    #expect(GlaukaHotkey.parse("ctrl+opt+g")?.display == "⌃⌥G")
    #expect(GlaukaHotkey.parse("cmd+z") == nil)
    #expect(GlaukaHotkey.commandShiftL.takesCharacterSentence(typed: "L") == nil)   // z ⌘ nie wpisuje tekstu
  }

  // MARK: Galeria 1A — ⌥G pokaż/schowaj (projekt §3)

  @Test func galeriaDwaSkrotyRozneId() {
    #expect(GlaukaHotkey.lookId != GlaukaHotkey.toggleId)
    #expect(GlaukaHotkey.toggleDefault.display == "⌥G" && GlaukaHotkey.toggleDefault.storage == "opt+g")
    #expect(WidgetSettings.defaults.toggleHotkey == .optionG)
    #expect(WidgetSettings.defaults.lookHotkey != WidgetSettings.defaults.toggleHotkey)
  }

  @Test func galeriaOdmowaRownegoSkrotu() {
    #expect(GlaukaHotkey.conflict(.optionV, other: .optionV, otherIsLook: true) == "Already used for Look.")
    #expect(GlaukaHotkey.conflict(.optionG, other: .optionG, otherIsLook: false) == "Already used for Show and hide.")
    #expect(GlaukaHotkey.conflict(.optionG, other: .optionV, otherIsLook: true) == nil)
    #expect(GlaukaHotkey.conflict(.controlOptionG, other: .optionG, otherIsLook: false) == nil, "inny zestaw modyfikatorów")
    #expect(GlaukaHotkey.conflict(nil, other: .optionV, otherIsLook: true) == nil)
  }

  @Test func galeriaZdanieOZabranymZnaku() {
    #expect(GlaukaHotkey.toggleSub(.optionG, typed: "©") == "⌥G types © on this keyboard. Glauka takes it now.")
    #expect(GlaukaHotkey.toggleSub(.optionG, typed: nil) == "⌥G shows or hides Glauka.")
    #expect(GlaukaHotkey.toggleSub(nil, typed: nil).hasPrefix("No shortcut."))
    #expect(GlaukaHotkey.optionG.takenSentence() == "⌥G is taken by another app. Pick another.")
  }

  @Test func galeriaZapisIOdczyt() {
    var s = WidgetSettings.defaults
    let raw = String(decoding: s.encoded(), as: UTF8.self)
    #expect(!raw.contains("toggleHotkey"), "domyślny ⌥G nie trafia do pliku")
    s.toggleHotkey = nil
    #expect(WidgetSettings.decode(s.encoded()).toggleHotkey == nil)
    s.toggleHotkey = .controlOptionG
    #expect(WidgetSettings.decode(s.encoded()).toggleHotkey == .controlOptionG)
    // kolizja w pliku: Look wygrywa, Show/Hide wyłączony
    let zly = Data(#"{"lookHotkey":"opt+g","toggleHotkey":"opt+g"}"#.utf8)
    let d = WidgetSettings.decode(zly)
    #expect(d.lookHotkey == .optionG && d.toggleHotkey == nil)
  }

  @Test func galeriaPlanTogglaBezUslugi() {
    // ⌥G nie czeka na usługę: rejestruje się przy włączonej postaci, zdejmuje przy wyłączonej.
    var p = GlaukaHotkeyPlan()
    #expect(p.update(setting: .optionG, draftAvailable: true) == .register(.optionG))
    _ = p.registered(.optionG, status: .registered(takes: nil))
    #expect(p.update(setting: .optionG, draftAvailable: false) == .unregister)
  }
}
