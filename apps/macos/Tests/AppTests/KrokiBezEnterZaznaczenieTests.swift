// Pole „+” z przykładowym zdaniem, przypadek pozytywny: gdy edytor tekstu stoi jako pierwszy odbiorca we własnym oknie
// pola, `PlusFieldHost.selectAll` zaznacza cały przykład (pisanie zastępuje go, zamiast dopisywać się na końcu).
// Okno przezroczyste (`TestRun`), bez wcięcia i bez usługi.
import AppKit
import Testing
@testable import moduleONE

@MainActor @Test func zaznaczeniePrzykladuWOkniePolaObejmujeCalyTekst() throws {
  let example = "Summarise what changed in this folder since yesterday"
  let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered,
                   defer: false)
  w.isReleasedWhenClosed = false
  let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
  editor.string = example
  editor.setSelectedRange(NSRange(location: example.utf16.count, length: 0))
  w.contentView?.addSubview(editor)
  w.stageKeyAndFront()
  #expect(w.makeFirstResponder(editor))
  #expect(w.firstResponder === editor)
  let h = PlusFieldHost()
  h.window = w
  #expect(h.selectAll())
  #expect(editor.selectedRange() == NSRange(location: 0, length: example.utf16.count), "\(editor.selectedRange())")
  w.close()
}
