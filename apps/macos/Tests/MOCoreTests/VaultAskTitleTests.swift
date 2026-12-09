// Karta pytania o sekret: kto prosi i o co w całości. „Allow” tylko na to, co widać — pełny opis proszącego i prośby
// mieści się w `VaultAskTitle.maxLines` wierszach przy liczniku oczekujących; pomiar kolumnami kroju mono (7,2 pt).
import CoreGraphics
import Testing
@testable import MOCore

@Suite struct VaultAskTitleTests {
  let mono: (String) -> CGFloat = { CGFloat($0.count) * SurfaceTokens.charWidth }

  @Test func ktoProsiIOcoWCalosci() {
    let human = VaultSubject(kind: .human, agent: nil, pid: 98_765, startedAt: VaultFix.t0, label: nil, cwd: nil)
    let r = VaultFix.request(["rec_1"], reveal: true, subject: human)
    #expect(VaultAskTitle.verb(r) == "asks to print a secret")
    for n in [2, 12] {
      let counter = VaultCopy.counter(1, of: n)
      let w = VaultAskTitle.width(card: SurfaceTokens.width, counter: counter, measure: mono)
      let lines = VaultAskTitle.lines("A terminal command asks to print a secret", width: w, measure: mono)
      #expect(lines == 2, "\(n) oczekujących: tytuł zawija się na dwa wiersze, nic nie ucięte")
      #expect(VaultAskTitle.allowVisible(r, card: SurfaceTokens.width, counter: counter, measure: mono), "\(n): Allow aktywne")
    }
  }

  @Test func allowNieaktywneGdyOpisSieNieMiesci() {
    let r = VaultFix.request(["rec_1"], reveal: true,
                             subject: VaultSubject(kind: .human, agent: nil, pid: 1, startedAt: VaultFix.t0, label: nil, cwd: nil))
    #expect(!VaultAskTitle.allowVisible(r, card: 120, counter: "1 of 12", measure: mono), "słowo szersze niż wiersz: bez Allow")
    #expect(!VaultAskTitle.allowVisible(r, card: 110, counter: nil, measure: mono), "więcej niż \(VaultAskTitle.maxLines) wiersze: bez Allow")
    #expect(VaultAskTitle.lines("a bb ccc", width: 4 * SurfaceTokens.charWidth, measure: mono) == 2)
  }
}
