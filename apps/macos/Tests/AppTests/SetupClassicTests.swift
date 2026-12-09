// Okno „Repair modularOS” w nowym wyglądzie, twarda linia: zmianę na Macu uruchamia wyłącznie kliknięcie przycisku.
// (1) źródła okna: zero skrótów klawiszowych i ról domyślnych, zero dawnej legendy klawiszy i kroju `Onb*`, pismo
// maszynowe tylko w pudełku polecenia; (2) prawdziwy widok w prawdziwym oknie klasycznym: Enter, spacja i ⌘Enter
// niczego nie wykonują, okno nie ma przycisku domyślnego, a samo narysowanie strony (z szufladą błędu i podglądem)
// nie daje żadnej akcji; (3) prawdziwe okno przez `SetupWindow.show`: zmiana strony, wysunięcie na wierzch i otwarcie
// nie wołają startu pomocnika; zamknięcie robi to co dotąd (wyjście tej kopii tylko przy wyborze wobec źródeł).
// Okna powstają przezroczyste (`TestRun`), bez silnika, usługi i Terminala.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

/// Pliki okna w nowym wyglądzie (stary model stron `SetupColumn.swift` i kontroler zostają poza listą).
private func windowFiles() throws -> [(String, String)] {
  let setup = sources.appendingPathComponent("Setup")
  let names = try FileManager.default.contentsOfDirectory(atPath: setup.path)
    .filter { $0.hasPrefix("SetupClassic") || $0 == "SetupView.swift" || $0 == "SetupWindow.swift" }
  var out = try names.map { ($0, try String(contentsOf: setup.appendingPathComponent($0), encoding: .utf8)) }
  for n in ["ClassicRow.swift", "ClassicDetails.swift"] {
    out.append((n, try String(contentsOf: sources.appendingPathComponent("UI/" + n), encoding: .utf8)))
  }
  return out
}

/// Kod bez komentarzy (słowa w komentarzach nie są kodem).
private func code(_ text: String) -> String {
  text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
}

@Suite(.serialized) struct SetupClassicTests {
  /// Pada po dodaniu skrótu (`.keyboardShortcut`, `.defaultAction`) do „Start modularOS”, „Fix everything”, „Run” czy
  /// dowolnego przycisku okna; po powrocie legendy klawiszy, kroju `Onb*` albo pisma maszynowego poza pudełkiem.
  @Test func zrodlaOknaBezSkrotowILegendy() throws {
    let files = try windowFiles()
    #expect(files.count >= 8, "\(files.map(\.0))")
    for (name, text) in files {
      let c = code(text)
      for bad in ["keyboardShortcut", "defaultAction", "cancelAction", "OnbColor", "OnbFont", "SetupKeyLineView",
                  "SurfaceKeyLine", "SetupKeys", "onHover", "onAppear", "onTapGesture", "SurfaceUI.body", "SurfaceUI.mono"] {
        #expect(!c.contains(bad), "\(name): \(bad)")
      }
      if name != "ClassicRow.swift" { #expect(!c.contains("monospaced"), "\(name): pismo maszynowe") }
    }
    let row = try #require(files.first { $0.0 == "ClassicRow.swift" }?.1)
    #expect(code(row).components(separatedBy: "monospaced").count == 2, "monospaced tylko w ClassicUI.command")
    // Dawna klawiatura okna nie istnieje.
    let column = try String(contentsOf: sources.appendingPathComponent("Setup/SetupColumn.swift"), encoding: .utf8)
    #expect(!code(column).contains("enum SetupKeys"))
    let window = try #require(files.first { $0.0 == "SetupWindow.swift" }?.1)
    #expect(!code(window).contains("install"), "okno bez trasy klawiszy")
  }

  /// Prawdziwy widok w prawdziwym oknie klasycznym: rysowanie, Enter, spacja, ⌘Enter i Tab nie dają żadnej akcji.
  @Test @MainActor func klawiszeNicNieUruchamiaja() throws {
    var done: [SetupAction] = []
    var s = setupYourMac()
    s.mac.drawer = SetupDrawerVM(step: .claude, stepTitle: "Claude Code", commands: ["install"], why: "", output: ["boom"],
                                 time: "", mode: .finished, message: SetupCopy.commandFailed, canRetry: true, failed: true,
                                 details: "Exit code: 7")
    for state in [setupYourMac(), s] {
      let w = SettingsPanelWindow.classic(size: WindowTokens.Classic.size, title: SetupCopy.Classic.windowTitle)
      let host = SetupClassicHost(rootView: AnyView(SetupView(state: state, perform: { done.append($0) })))
      w.contentView = host
      w.stageKeyAndFront()
      for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      #expect(w.defaultButtonCell == nil)
      for (chars, code, mods) in [("\r", UInt16(36), NSEvent.ModifierFlags()), (" ", 49, []), ("\r", 36, [.command]),
                                  ("\u{3}", 76, []), ("\t", 48, []), (" ", 49, [])] {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
        _ = w.performKeyEquivalent(with: e)
        w.sendEvent(e)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      #expect(done.isEmpty, "\(done)")
      w.close()
    }
  }

  /// Prawdziwe okno: otwarcie, zmiana strony w pasku bocznym, powrót na wierzch i ponowne otwarcie nie wołają startu
  /// pomocnika ani żadnej zmiany na Macu; zamknięcie przy zwykłym starcie nie kończy aplikacji.
  @Test @MainActor func otwarcieIZmianaStronyNicNieStartuja() async throws {
    var starts = 0
    var quits = 0
    let c = SetupController.shared
    try #require(!c.hasEngine, "testy nie uruchamiają silnika instalacji")
    let before = (AppActions.shared.startDaemonFromSetUp, c.closeState, c.terminateApp)
    defer {
      AppActions.shared.startDaemonFromSetUp = before.0
      c.closeState = before.1
      c.terminateApp = before.2
    }
    AppActions.shared.startDaemonFromSetUp = { starts += 1 }
    c.closeState = { (.normal, false) }
    c.terminateApp = { quits += 1 }
    let w = SetupWindow.show(page: .mac)
    #expect(w.window.title == SetupCopy.Classic.windowTitle)
    #expect(w.window.styleMask.contains(.titled) && w.window.styleMask.contains(.closable))
    for p in SetupPage.sidebar { SetupClassic.select(p) { c.perform($0) } }
    SetupWindow.bringToFront()
    SetupWindow.show(page: .vault)
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(starts == 0)
    SetupWindow.close()
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(!SetupWindow.isOpen && quits == 0)
  }

  /// Zamknięcie okna czerwonym przyciskiem robi to co dotąd: przy wyborze wobec źródeł (bez decyzji albo „Keep the source
  /// build”) kończy tę kopię, przy przepięciu w toku i przy zwykłym starcie nie.
  @Test @MainActor func zamkniecieJakDotad() async throws {
    let c = SetupController.shared
    try #require(!c.hasEngine, "testy nie uruchamiają silnika instalacji")
    let before = (c.closeState, c.terminateApp)
    defer { c.closeState = before.0; c.terminateApp = before.1 }
    let cases: [(ReadyAppStart, Bool, Int)] = [(.chooseFirst, false, 1), (.keepSource, false, 1), (.chooseFirst, true, 0),
                                               (.waitForSetUp, false, 0), (.normal, false, 0)]
    for (start, busy, want) in cases {
      var quits = 0
      c.closeState = { (start, busy) }
      c.terminateApp = { quits += 1 }
      let w = SetupWindow.show(page: .mac)
      w.window.performClose(nil)
      try await Task.sleep(nanoseconds: 150_000_000)
      #expect(quits == want, "\(start) busy=\(busy)")
      #expect(!SetupWindow.isOpen)
    }
  }

  /// Gotowa aplikacja: prośba o stronę zgód otwiera „Your vault”, gdzie stoją przełączniki; budowa ze źródeł bez zmian.
  @Test func stronaZgodNieJestStartowaWGotowejAplikacji() {
    #expect(SetupWindow.startPage(.permissions, mode: .readyApp) == .vault)
    #expect(SetupWindow.startPage(.vault, mode: .readyApp) == .vault)
    #expect(SetupWindow.startPage(.permissions, mode: .sourceBuild) == .permissions)
    #expect(SetupPage.sidebar.first == .mac)
  }

  /// Zapisana ramka poza ekranem: okno staje na środku (nie dziedziczy ramki dawnej kolumny: inna nazwa autozapisu).
  @Test @MainActor func oknoZawszeNaEkranie() throws {
    #expect(SetupWindow.autosave != "moduleONE.setup.column")
    let w = NSWindow(contentRect: NSRect(x: -50_000, y: -50_000, width: 760, height: 520), styleMask: [.titled],
                     backing: .buffered, defer: true)
    w.setFrame(NSRect(x: -50_000, y: -50_000, width: 760, height: 520), display: false)
    UserDefaults.standard.removeObject(forKey: "NSWindow Frame " + SetupWindow.autosave)
    SetupWindow.place(w)
    let screens = NSScreen.screens.map(\.visibleFrame)
    if !screens.isEmpty { #expect(SettingsWindow.onScreen(w.frame, screens: screens), "\(w.frame)") }
  }
}
