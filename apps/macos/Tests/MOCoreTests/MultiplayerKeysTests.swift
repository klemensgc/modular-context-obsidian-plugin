// Zdarzenie klawiatury panelu Settings › Multiplayer z prawdziwych stałych SwiftUI: widok przepisuje `KeyPress` przez
// `MPKeyEvent.from(key: k.key.character, …)`, więc tu te same `KeyEquivalent` dają te same klawisze i tę samą drogę
// w `MPKeyRoute`. Bez okna i bez aplikacji.
import SwiftUI
import Testing
@testable import MOCore

@Suite struct MultiplayerKeysTests {
  @Test func stalaSwiftUIDajeTenSamKlawisz() {
    #expect(MPKeyEvent.key(for: KeyEquivalent.space.character) == .space)
    #expect(MPKeyEvent.key(for: KeyEquivalent.return.character) == .enter)
    #expect(MPKeyEvent.key(for: KeyEquivalent.delete.character) == .delete)
    #expect(MPKeyEvent.key(for: KeyEquivalent.escape.character) == .escape)
    #expect(MPKeyEvent.key(for: KeyEquivalent.tab.character) == .tab)
    #expect(MPKeyEvent.key(for: KeyEquivalent.upArrow.character) == .up)
    #expect(MPKeyEvent.key(for: KeyEquivalent.downArrow.character) == .down)
    #expect(MPKeyEvent.key(for: "a") == .character)
  }

  @Test func spacjaWPoluJestZnakiemPozaPolemSkrotem() {
    let space = MPKeyEvent.from(key: KeyEquivalent.space.character, characters: " ")
    #expect(MPKeyRoute.of(space, textField: true) == .type(" "))
    #expect(MPKeyRoute.of(space, textField: false) == .press(.space))
    var held = space
    held.isRepeat = true
    #expect(MPKeyRoute.of(held, textField: true) == .type(" "))
    #expect(MPKeyRoute.of(held, textField: false) == .swallow)
  }

  @Test func klawiszeFunkcyjneNieSaTekstem() {
    // Strzałki w bok, Home, End, F1: znaki z obszaru prywatnego nie trafiają do pola.
    for c in [KeyEquivalent.leftArrow, .rightArrow, .home, .end, .pageUp, .pageDown, .deleteForward] {
      let e = MPKeyEvent.from(key: c.character, characters: String(c.character))
      #expect(MPKeyRoute.of(e, textField: true) == .ignore)
    }
    #expect(MPKeyRoute.of(MPKeyEvent.from(key: "\u{F704}", characters: "\u{F704}"), textField: true) == .ignore)
    #expect(MPKeyRoute.of(.text("ż"), textField: true) == .type("ż"))
  }

  @Test func enterIUsuwanie() {
    let ret = KeyEquivalent.return.character
    #expect(MPKeyRoute.of(.from(key: ret, characters: "\r"), textField: true) == .press(.enter))
    #expect(MPKeyRoute.of(.from(key: ret, characters: "\r", command: true), textField: true) == .press(.cmdEnter))
    #expect(MPKeyRoute.of(.from(key: ret, characters: "\r", shift: true), textField: true) == .press(.shiftEnter))
    #expect(MPKeyRoute.of(.from(key: ret, characters: "\r", command: true, isRepeat: true), textField: true) == .swallow)
    let del = KeyEquivalent.delete.character
    #expect(MPKeyRoute.of(.from(key: del, characters: "\u{7F}"), textField: true) == .backspace)
    #expect(MPKeyRoute.of(.from(key: del, characters: "\u{7F}", command: true), textField: true) == .press(.cmdDelete))
    #expect(MPKeyRoute.of(.from(key: "v", characters: "v", command: true), textField: true) == .paste)
    #expect(MPKeyRoute.of(.from(key: "w", characters: "w", command: true), textField: true) == .ignore)
  }
}
