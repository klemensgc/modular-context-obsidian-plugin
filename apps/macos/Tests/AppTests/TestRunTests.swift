// Przełącznik przebiegu testów (`TestRun`): w testach okna powstają i są dla logiki widoczne, ale na ekranie są
// przezroczyste; zwykła aplikacja trybu nie włącza (wykrycie tylko po obrazach testowych załadowanych do procesu).
// Strażnik źródeł: każde wysunięcie okna i każda aktywacja w kodzie aplikacji idzie przez przełącznik, a każdy alert,
// panel modalny i arkusz przez `Modals`.
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import moduleONE

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

private func swiftFiles() throws -> [(name: String, text: String)] {
  let e = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
  var out: [(String, String)] = []
  for case let u as URL in e where u.pathExtension == "swift" {
    out.append((u.lastPathComponent, try String(contentsOf: u, encoding: .utf8)))
  }
  return out
}

@MainActor
@Suite("Przełącznik przebiegu testów")
struct TestRunTests {
  /// Ten proces jest przebiegiem testów, a obrazy zwykłej aplikacji (te same, bez testowych) trybu nie włączają.
  @Test func wykrycieTylkoPoObrazachTestowych() {
    let images = TestRun.loadedImages()
    #expect(TestRun.isActive)
    #expect(TestRun.detect(images: images))
    let app = images.filter { !$0.contains(".xctest/") && !$0.contains("Testing.framework/") && !$0.contains("XCTest.framework/") }
    #expect(!app.isEmpty)
    #expect(!TestRun.detect(images: app))
    #expect(!TestRun.detect(images: ["/Applications/modularOS.app/Contents/MacOS/moduleONE",
                                     "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
                                     "/usr/lib/swift/libswiftCore.dylib"]))
    #expect(TestRun.detect(images: ["/tmp/x/moduleONEPackageTests.xctest/Contents/MacOS/moduleONEPackageTests"]))
  }

  /// Wysunięte okno jest dla logiki widoczne, a na ekranie przezroczyste (także według serwera okien).
  @Test func wysunieteOknoPrzezroczyste() throws {
    _ = NSApplication.shared
    let p = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 120, height: 80), styleMask: [.borderless],
                    backing: .buffered, defer: false)
    p.isReleasedWhenClosed = false
    p.stageFrontRegardless()
    defer { p.orderOut(nil) }
    #expect(p.isVisible)
    #expect(p.alphaValue == 0)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(p.windowNumber)) as? [[String: Any]]
    if let alpha = info?.first?[kCGWindowAlpha as String] as? Double { #expect(alpha == 0, "serwer okien: alpha") }
  }

  /// Przełącznik nie czyta środowiska, ustawień ani argumentów — tylko obrazy załadowane do procesu.
  @Test func przelacznikBezSrodowiska() throws {
    let text = try #require(try swiftFiles().first { $0.name == "TestRun.swift" }?.text)
    for banned in ["ProcessInfo", "environment", "UserDefaults", "CommandLine", "getenv"] {
      #expect(!text.contains(banned), "TestRun.swift: \(banned)")
    }
  }

  /// Gołe `orderFrontRegardless()` / `makeKeyAndOrderFront` tylko w przełączniku i w oknie migawki stojącym poza
  /// wszystkimi ekranami; każda aktywacja (kooperatywna, wymuszona, „od” innej aplikacji) i podskoczenie w Docku tylko
  /// w przełączniku. Alerty nie mają już wyjątku: idą przez `Modals` i `WindowRegistry.modal`.
  @Test func wysuniecieOknaTylkoPrzezPrzelacznik() throws {
    let bad = WysuniecieOkien.goleWywolania(try swiftFiles())
    #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
  }

  /// Strażnik gołych wywołań pada na aktywacji i podskoczeniu poza przełącznikiem.
  @Test func straznikPadaNaGolejAktywacji() {
    #expect(WysuniecieOkien.goleWywolania([("SingleInstance.swift", "    other.activate(options: [])")]).isEmpty)
    for l in ["    NSApp.activate()", "    NSApp.activate(ignoringOtherApps: true)", "    app.activate(ignoringOtherApps: true)",
              "    NSRunningApplication.current.activate(from: f, options: [])",
              "    NSRunningApplication.current.activate(options: [.activateAllWindows])",
              "    NSApp.requestUserAttention(.criticalRequest)", "    w.makeKeyAndOrderFront(nil)", "    w.orderFrontRegardless()"] {
      #expect(WysuniecieOkien.goleWywolania([("Relaunch.swift", l)]).count == 1, "\(l)")
    }
    #expect(WysuniecieOkien.goleWywolania([("TestRun.swift", "    NSApp.requestUserAttention(t)")]).isEmpty)
    #expect(WysuniecieOkien.goleWywolania([("Relaunch.swift", "    // NSApp.activate()")]).isEmpty)
  }

  /// Alerty, panele plików i arkusze tylko przez `Modals` (jedna droga: rodzic albo alert na wierzch, bieżący pulpit).
  @Test func modalTylkoPrzezModals() throws {
    let bad = WysuniecieOkien.goleModale(try swiftFiles())
    #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    #expect(try swiftFiles().contains { $0.name == "Modals.swift" })
  }

  /// Strażnik modali pada na gołym `runModal`, `beginSheetModal` i `beginSheet` poza `Modals.swift`.
  @Test func straznikPadaNaGolymModalu() {
    #expect(WysuniecieOkien.goleModale([("Relaunch.swift", "    return a.runModal() == .alertFirstButtonReturn")]).count == 1)
    #expect(WysuniecieOkien.goleModale([("Nowe.swift", "    p.beginSheetModal(for: w, completionHandler: done)")]).count == 1)
    #expect(WysuniecieOkien.goleModale([("Nowe.swift", "    parent.beginSheet(sheet)")]).count == 1)
    #expect(WysuniecieOkien.goleModale([("Modals.swift", "    a.runModal()")]).isEmpty)
    #expect(WysuniecieOkien.goleModale([("Nowe.swift", "    // a.runModal()")]).isEmpty)
  }

  /// Pozycja menu liczy się jako gest przed akcją (`willSendAction`); `didSendAction` przychodzi po wysunięciu okna.
  @Test func menuPrzedAkcja() throws {
    for (name, text) in try swiftFiles() {
      for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        #expect(!line.contains("didSendActionNotification"), "\(name): \(line)")
      }
    }
    let reg = try #require(try swiftFiles().first { $0.name == "WindowRegistry.swift" }?.text)
    #expect(reg.contains("NSMenu.willSendActionNotification"))
  }

  /// Jedna droga wysuwania zwykłego okna: `stageKeyAndFront` / `stageFrontRegardless` / `TestRun.activateApp` tylko
  /// w `WindowRegistry` (i w przełączniku). Wyjątki to panele (nieaktywujące, nad paskiem menu albo poza ekranem)
  /// i okno aktualizacji w trybie cichym; każdy z powodem i z listą dozwolonych wywołań.
  @Test func zwykleOknoTylkoJednaDroga() throws {
    let bad = WysuniecieOkien.naruszenia(try swiftFiles())
    #expect(bad.isEmpty, "\(bad.joined(separator: "\n"))")
    // Każdy wyjątek jeszcze istnieje (martwy wyjątek to dziura w strażniku).
    let names = Set(try swiftFiles().map(\.name))
    for name in WysuniecieOkien.wyjatki.keys { #expect(names.contains(name), "wyjątek bez pliku: \(name)") }
  }

  /// Strażnik pada na gołym wysunięciu zwykłego okna poza jedną drogą (i na samej aktywacji obok niego).
  @Test func straznikPadaNaGolymWysunieciu() {
    let src = """
      static func show() {
        TestRun.activateApp()
        w.window.stageKeyAndFront()
      }
      """
    #expect(WysuniecieOkien.naruszenia([("ReportWindow.swift", src)]).count == 2)
    #expect(WysuniecieOkien.naruszenia([("Nowe.swift", "    p.stageFrontRegardless()")]).count == 1)
    // Wyjątek obejmuje tylko wymienione wywołania: panel z dozwolonym `stageFrontRegardless` nie może `stageKeyAndFront`.
    #expect(WysuniecieOkien.naruszenia([("NotchPanel.swift", "    stageKeyAndFront()")]).count == 1)
    #expect(WysuniecieOkien.naruszenia([("NotchPanel.swift", "    stageFrontRegardless()")]).isEmpty)
    #expect(WysuniecieOkien.naruszenia([("Nowe.swift", "    // w.stageKeyAndFront()")]).isEmpty)
    // Wymuszona aktywacja, aktywacja „od” i podskoczenie w Docku też tylko w rejestrze.
    #expect(WysuniecieOkien.naruszenia([("ReportWindow.swift", "    TestRun.forceActivateApp()")]).count == 1)
    #expect(WysuniecieOkien.naruszenia([("Modals.swift", "    TestRun.activateFrom(app)")]).count == 1)
    #expect(WysuniecieOkien.naruszenia([("GitUpdater.swift", "    TestRun.requestAttention(.informationalRequest)")]).count == 1)
    #expect(WysuniecieOkien.naruszenia([("WindowRegistry.swift", "    TestRun.forceActivateApp()")]).isEmpty)
  }

  /// Jeden rodzaj okna (`WindowKind`) pokazuje najwyżej jeden plik: wspólny klucz dwóch różnych okien gubi widoczne
  /// okno w polityce aktywacji (zastąpiony wpis przestaje się liczyć).
  @Test func rodzajOknaWJednymPliku() throws {
    var files: [String: Set<String>] = [:]
    let re = try NSRegularExpression(pattern: #"WindowRegistry\.shared\.show\([^\n]*kind: \.([A-Za-z]+)"#)
    for (name, text) in try swiftFiles() {
      let ns = text as NSString
      for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        files[ns.substring(with: m.range(at: 1)), default: []].insert(name)
      }
    }
    let shared = files.filter { $0.value.count > 1 }.map { "\($0.key): \($0.value.sorted())" }
    #expect(shared.isEmpty, "\(shared)")
    #expect(files["wizard"] == ["HubWindow.swift"])
    #expect(files["guide"] == ["OnboardingWindow.swift"])
    for k in ["report", "glaukaPermissions", "gallery", "desk", "vault"] { #expect(files[k] != nil, "\(k)") }
  }
}

/// Strażnik źródeł jednej drogi wysuwania zwykłego okna.
enum WysuniecieOkien {
  static let wywolania = ["stageKeyAndFront(", "stageFrontRegardless(", "TestRun.activateApp(", "TestRun.forceActivateApp(",
                          "TestRun.activateFrom(", "TestRun.requestAttention("]

  /// Plik → dozwolone wywołania i powód.
  static let wyjatki: [String: (Set<String>, String)] = [
    "WindowRegistry.swift": (Set(wywolania), "jedna droga"),
    "TestRun.swift": (Set(wywolania), "przełącznik przebiegu testów (definicje)"),
    "NotchPanel.swift": (["stageFrontRegardless("], "panel wcięcia, nieaktywujący, poziom nad paskiem menu"),
    "RightSurfacePanel.swift": (["stageFrontRegardless("], "karty pod wcięciem, panel nieaktywujący"),
    "WidgetController.swift": (["stageFrontRegardless("], "panel widgetu, nieaktywujący"),
    "GlaukaCornersPanel.swift": (["stageFrontRegardless("], "rogi Glauki, panel nieaktywujący"),
    "GlaukaPetPanel.swift": (["stageFrontRegardless("], "postać Glauki, panel nieaktywujący"),
    "GlaukaPetController.swift": (["stageFrontRegardless("], "panele Glauki, nieaktywujące"),
    "GlaukaDraftCardView.swift": (["stageFrontRegardless("], "karta szkicu, panel nieaktywujący"),
    "GlaukaPerspectivePill.swift": (["stageKeyAndFront("], "pigułka perspektywy, panel bez aktywacji aplikacji"),
    "UpdateCard.swift": (["stageFrontRegardless("], "karta aktualizacji pod wcięciem, panel nieaktywujący"),
    "VaultAskPanel.swift": (["stageFrontRegardless("], "pytanie Sejfu, panel nieaktywujący"),
    "Pulpit.swift": (["stageFrontRegardless("], "panele Pulpitu, nieaktywujące"),
    "Dyktowanie.swift": (["stageFrontRegardless("], "pigułka dyktowania, panel nieaktywujący"),
    "ModuleBoard.swift": (["stageFrontRegardless("], "panel tablicy na ekranie modułu"),
    "BoardKeyboard.swift": (["stageFrontRegardless(", "stageKeyAndFront("],
                            "niewidoczny KeyDrop i powrót klawiatury do własnego okna, które ją przed chwilą miało"),
    "GitUpdater.swift": (["stageFrontRegardless("], "okno aktualizacji w trybie cichym: na wierzchu bez aktywacji"),
  ]

  /// Gołe wysunięcia (poza przełącznikiem i oknem migawki poza ekranami) i gołe aktywacje (tylko w przełączniku).
  static func goleWywolania(_ files: [(name: String, text: String)]) -> [String] {
    let orderAllowed: Set<String> = ["TestRun.swift", "WebSnapshotSource.swift"]
    // Aktywacja CUDZEJ aplikacji (`other.activate(options:)`: druga kopia, powrót klawiatury) nie jest wysunięciem.
    let activate = ["NSApp.activate(", ".activate(ignoringOtherApps", ".activate(from:", "NSRunningApplication.current.activate(",
                    "requestUserAttention("]
    var bad: [String] = []
    for (name, text) in files {
      for line in text.split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("//") { continue }
        if (l.contains("orderFrontRegardless()") || l.contains("makeKeyAndOrderFront("))
          && !orderAllowed.contains(name) { bad.append("\(name): \(l)") }
        if activate.contains(where: { l.contains($0) }) && name != "TestRun.swift" { bad.append("\(name): \(l)") }
        if l.contains("NSApp.setActivationPolicy(") && name == "WindowRegistry.swift" { bad.append("\(name): \(l)") }
      }
    }
    return bad
  }

  /// `runModal(` / `beginSheetModal(` / `.beginSheet(` poza `Modals.swift`.
  static func goleModale(_ files: [(name: String, text: String)]) -> [String] {
    var bad: [String] = []
    for (name, text) in files where name != "Modals.swift" {
      for line in text.split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("//") { continue }
        if ["runModal(", "beginSheetModal(", ".beginSheet("].contains(where: { l.contains($0) }) { bad.append("\(name): \(l)") }
      }
    }
    return bad
  }

  static func naruszenia(_ files: [(name: String, text: String)]) -> [String] {
    var bad: [String] = []
    for (name, text) in files {
      let allowed = wyjatki[name]?.0 ?? []
      for line in text.split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("//") { continue }
        for c in wywolania where l.contains(c) && !allowed.contains(c) { bad.append("\(name): \(l)") }
      }
    }
    return bad
  }
}
