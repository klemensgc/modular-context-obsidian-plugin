// Cisza w przebiegu testów: klawisz bez odbiorcy w dowolnym oknie, panelu albo kontrolerze trafia do licznika
// `TestRun.unhandledKeys`, a nie do systemowego `noResponder(for:)` ani do alertu `NSWindow.doCommand(by:)`. Zwykła
// aplikacja niczego nie podmienia: instalacja zależy wyłącznie od `TestRun.isActive`. Strażnik źródeł: gołe dźwięki
// tylko w `TestRun.swift`.
import AppKit
import Foundation
import ObjectiveC
import Testing
@testable import moduleONE

/// Czy wyciszenie stało już w chwili załadowania pakietu testów (zapisuje inicjalizator obrazu niżej).
private nonisolated(unsafe) var quietAtLoad = false

/// Inicjalizator obrazu pakietu testów: dyld woła go przy załadowaniu pakietu (z kodem aplikacji) do procesu, przed
/// pierwszym testem. Odczyt `TestRun.isActive` wykrywa przebieg po obrazach i instaluje wyciszenie, więc test, który
/// buduje surowe `NSWindow` i nie dotyka `TestRun`, też nie dochodzi do dźwięku alertu, niezależnie od kolejności
/// testów. W pliku wykonywalnym aplikacji ten sam zapis się nie linkuje (ld: odwołanie do zmiennej w sekcji
/// inicjalizatorów), dlatego stoi tu, w pakiecie testów, a nie w `TestRun.swift`. `@section` i `@used` są od Swift 6.3;
/// starszy kompilator pomija ten blok i wyciszenie instaluje się przy pierwszym odczycie `TestRun.isActive`.
#if compiler(>=6.3)
@section("__DATA,__mod_init_func") @used
private let quietOnLoad: @convention(c) () -> Void = {
  quietAtLoad = TestRun.isActive && TestRun.quietIMP != nil && TestRun.quietCommandIMP != nil
}
#endif

private let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources")

private func swiftSources() throws -> [(name: String, text: String)] {
  let e = try #require(FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil))
  var out: [(String, String)] = []
  for case let u as URL in e where u.pathExtension == "swift" {
    out.append((u.lastPathComponent, try String(contentsOf: u, encoding: .utf8)))
  }
  return out
}

/// Responder z własnym `noResponder(for:)`, który notuje, że doszło do „oryginału”.
private final class OwnNoResponderA: NSResponder {
  var original = 0
  @objc dynamic override func noResponder(for eventSelector: Selector) { original += 1 }
}

private final class OwnNoResponderB: NSResponder {
  var original = 0
  @objc dynamic override func noResponder(for eventSelector: Selector) { original += 1 }
}

private final class QuietController: NSWindowController {}

/// Widok, który przyjmuje fokus i sam nie obsługuje klawiszy.
private final class FocusView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

/// Kontroler, który obsługuje `cancel:` (Escape w oknie).
private final class CancelController: NSWindowController {
  var cancels = 0
  @objc func cancel(_ sender: Any?) { cancels += 1 }
}

@MainActor
private func keyDown(_ w: NSWindow, code: UInt16, chars: String, mods: NSEvent.ModifierFlags = []) -> NSEvent {
  NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w.windowNumber,
                   context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                   keyCode: code)!
}

@MainActor
@Suite("Cisza w przebiegu testów")
struct TestRunSoundTests {
  /// Nieobsłużony Enter, spacja i cmd+Enter w oknie, panelu i oknie z kontrolerem: licznik rośnie o każdy klawisz,
  /// a `NSResponder.noResponder(for:)` to licznik, nie implementacja systemowa.
  @Test func nieobsluzonyKlawiszIdzieDoLicznika() throws {
    _ = NSApplication.shared
    #expect(TestRun.isActive)
    let sel = #selector(NSResponder.noResponder(for:))
    let imp = try #require(TestRun.quietIMP, "podmiana nie zainstalowana")
    #expect(method_getImplementation(try #require(class_getInstanceMethod(NSResponder.self, sel))) == imp)
    let cmd = #selector(NSResponder.doCommand(by:))
    let cmdIMP = try #require(TestRun.quietCommandIMP, "podmiana poleceń okna nie zainstalowana")
    for cls in [NSResponder.self, NSWindow.self, NSView.self, NSWindowController.self] {
      #expect(method_getImplementation(try #require(class_getInstanceMethod(cls, cmd))) == cmdIMP, "\(cls)")
    }

    let rect = NSRect(x: 0, y: 0, width: 160, height: 100)
    let w = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    let p = NSPanel(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    let c = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    let ctl = QuietController(window: c)
    for x in [w, p, c] { x.isReleasedWhenClosed = false; TestRun.conceal(x) }
    #expect(c.nextResponder === ctl, "ostatni w łańcuchu jest kontroler, nie okno")

    let before = TestRun.unhandledKeys
    for x in [w, p, c] {
      x.sendEvent(keyDown(x, code: 36, chars: "\r"))
      x.sendEvent(keyDown(x, code: 49, chars: " "))
      x.sendEvent(keyDown(x, code: 36, chars: "\r", mods: .command))
    }
    #expect(TestRun.unhandledKeys - before == 9)

    // Escape i cmd+kropka w widocznym oknie (także z kontrolerem i z widokiem jako pierwszym responderem): polecenie
    // `cancel:` bez odbiorcy idzie do licznika.
    let v = FocusView(frame: rect)
    let f = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    f.isReleasedWhenClosed = false
    f.contentView = v
    let esc = TestRun.unhandledKeys
    for x in [w, c, f] {
      x.stageFrontRegardless()
      if x === f { #expect(f.makeFirstResponder(v) && f.firstResponder === v) }
      x.sendEvent(keyDown(x, code: 53, chars: "\u{1b}"))
      x.sendEvent(keyDown(x, code: 47, chars: ".", mods: .command))
      x.orderOut(nil)
    }
    #expect(TestRun.unhandledKeys - esc == 6)
    _ = ctl
  }

  /// Polecenie z odbiorcą dochodzi do niego jak dotąd (Escape → `cancel:` w kontrolerze okna), bez licznika.
  @Test func polecenieZOdbiorcaDzialaJakDotad() {
    _ = NSApplication.shared
    let c = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 100), styleMask: [.titled], backing: .buffered,
                     defer: false)
    c.isReleasedWhenClosed = false
    let ctl = CancelController(window: c)
    c.stageFrontRegardless()
    let before = TestRun.unhandledKeys
    c.sendEvent(keyDown(c, code: 53, chars: "\u{1b}"))
    c.orderOut(nil)
    #expect(ctl.cancels == 1)
    #expect(TestRun.unhandledKeys == before)
  }

  /// Wyciszenie stoi od załadowania pakietu testów (inicjalizator obrazu), nie dopiero od pierwszego testu, który
  /// dotknie `TestRun`.
  @Test func wyciszenieStoiOdZaladowaniaPakietu() {
    #if compiler(>=6.3)
    #expect(quietAtLoad, "inicjalizator obrazu nie zainstalował wyciszenia przy załadowaniu pakietu testów")
    #else
    #expect(TestRun.isActive && TestRun.quietIMP != nil && TestRun.quietCommandIMP != nil)
    #endif
  }

  /// Ścieżka instalacji zależy wyłącznie od `active`: false nie zmienia klasy (oryginał woła się dalej), true
  /// podmienia ją na licznik, który oryginału nie woła.
  @Test func instalacjaTylkoWPrzebieguTestow() {
    let sel = #selector(NSResponder.noResponder(for:))
    let keyDown = #selector(NSResponder.keyDown(with:))

    let a = OwnNoResponderA()
    #expect(!TestRun.installQuiet(active: false, on: OwnNoResponderA.self))
    let before = TestRun.unhandledKeys
    (a as NSResponder).noResponder(for: keyDown)
    #expect(a.original == 1, "zwykła aplikacja: implementacja klasy działa jak dotąd")
    #expect(TestRun.unhandledKeys == before)

    let b = OwnNoResponderB()
    #expect(TestRun.installQuiet(active: true, on: OwnNoResponderB.self))
    (b as NSResponder).noResponder(for: keyDown)
    (b as NSResponder).noResponder(for: sel)
    #expect(b.original == 0, "podmiana nie woła oryginału")
    #expect(TestRun.unhandledKeys == before + 1, "liczy tylko klawisze")
  }

  /// Wykrycie przebiegu nadal tylko po obrazach, a instalacja ma w źródłach aplikacji jedno wywołanie (poza
  /// definicją): w `TestRun.swift`, z wynikiem tego wykrycia.
  @Test func instalacjaPrzyWykryciuPoObrazach() throws {
    var calls: [String] = []
    for (name, text) in try swiftSources() {
      for line in text.split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("//") || l.hasPrefix("///") || !l.contains("installQuiet(") || l.contains("func installQuiet(") { continue }
        calls.append("\(name): \(l)")
      }
    }
    #expect(calls == ["TestRun.swift: installQuiet(active: active)"])
    let text = try #require(try swiftSources().first { $0.name == "TestRun.swift" }?.text)
    #expect(text.contains("let active = detect(images: loadedImages())"))
    #expect(!TestRun.detect(images: ["/Applications/modularOS.app/Contents/MacOS/moduleONE",
                                     "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"]))
  }

  /// Dźwięki aplikacji w przebiegu testów nic nie grają (licznik pominiętych rośnie).
  @Test func dzwiekiAplikacjiMilczaWTestach() {
    let before = TestRun.mutedSounds
    TestRun.beep()
    #expect(!TestRun.play(NSSound(named: "Tink")))
    #expect(!TestRun.play(named: "Tink"))
    #expect(TestRun.mutedSounds == before + 3)
  }

  /// Gołe dźwięki tylko w `TestRun.swift`: `NSSound.beep` (także bez nawiasu, jako referencja), `NSBeep(`,
  /// `AudioServicesPlaySystemSound`, `AudioServicesPlayAlertSound`, `NSSound.init(` i `NSSound(` (dźwięk po nazwie:
  /// `TestRun.play(named:)`; jedyny dozwolony zapis `NSSound(` poza tym plikiem to argument
  /// `TestRun.play(NSSound(...))`, który też nic nie gra w testach).
  @Test func goleDzwiekiTylkoPrzezPrzelacznik() throws {
    var bad: [String] = []
    for (name, text) in try swiftSources() where name != "TestRun.swift" {
      for line in text.split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("//") { continue }
        if ["NSSound.beep", "NSBeep(", "AudioServicesPlaySystemSound", "AudioServicesPlayAlertSound", "NSSound.init("]
          .contains(where: { l.contains($0) }) { bad.append("\(name): \(l)") }
        if l.replacingOccurrences(of: "TestRun.play(NSSound(", with: "").contains("NSSound(") { bad.append("\(name): \(l)") }
      }
    }
    #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
  }
}
