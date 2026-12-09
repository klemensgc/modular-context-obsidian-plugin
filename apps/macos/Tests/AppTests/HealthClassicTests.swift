// Okno „modularOS Health” w nowym wyglądzie, twarda linia: zmianę na Macu uruchamia wyłącznie kliknięcie przycisku.
// (1) źródła okna i arkuszy Ustawień: zero kroju `Onb*` i legendy klawiszy; w oknie Health zero skrótów i ról
// domyślnych, jedno miejsce tworzenia przycisku z ochroną fokusu, pismo maszynowe tylko w pudełku; (2) model strony:
// każdy przycisk zmieniający Maca nie bierze fokusu klawiatury, zapis hooków istnieje tylko po podglądzie, „Report”
// i „Copy” działają tylko z kliknięcia, tekst dla wsparcia jest po redakcji; (3) prawdziwy widok w prawdziwym oknie
// klasycznym: narysowanie (z kartą hooków w podglądzie i rozwiniętymi szczegółami), powrót na wierzch, Enter, spacja,
// ⌘Enter, Enter z klawiatury numerycznej, Tab i Esc nie dają żadnej akcji, okno nie ma przycisku domyślnego.
// Okna powstają przezroczyste (`TestRun`), bez usługi, hooków i schowka.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

private func read(_ path: String) throws -> String {
  try String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)
}

/// Kod bez komentarzy (słowa w komentarzach nie są kodem).
private func code(_ text: String) -> String {
  text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    .map { l -> String in
      guard let r = l.range(of: " // ") else { return l }
      return String(l[..<r.lowerBound])
    }
    .joined(separator: "\n")
}

private func count(_ pattern: String, in text: String) throws -> Int {
  let re = try NSRegularExpression(pattern: pattern)
  return re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
}

private func row(_ id: String, _ label: String, _ level: StatusLevel, _ detail: String, _ fix: StatusFix? = nil,
                 group: StatusGroup = .health) -> StatusRow {
  StatusRow(id: id, group: group, label: label, level: level, detail: detail, fix: fix)
}

/// Strona z jednym problemem: usługa stoi, hooki nieaktualne, w szczegółach ścieżka katalogu domowego.
/// Katalog domowy z danych testu (zmyślony wolumin).
let testHome = "/Volumes/Demo/nora"

func healthOneProblem(home: String = testHome) -> HealthPageVM {
  let health = [row("health.service", "Agents service", .fail, "Stopped. Nothing reaches the widget until it runs.", .retryDaemon),
                row("health.claude", "Claude Code", .ok, "Installed, version 2.1.330."),
                row("health.hooks", "Agent hooks", .warn, "Out of date after an app update.", .updateHooks)]
  let details = [HealthDetail(id: "daemon", title: "Agents service",
                              rows: [row("daemon.state", "State", .fail, "Stopped.", .retryDaemon, group: .daemon),
                                     row("daemon.log", "Log", .info, home + "/.modular-context/dock/dockd.log", group: .daemon)]),
                 HealthDetail(id: "module", title: "moduleONE device",
                              rows: [row("module.driver", "Driver", .fail, "Missing.", .installDriver, group: .module)])]
  return HealthClassic.make(
    verdict: HealthSummary.verdict(health), checked: HealthSummary.checked("14:02"), refreshing: false, health: health,
    setup: [HealthSetupLine(id: "voice", title: "Voice", text: "Mac voice", change: .voice)], details: details,
    healthFix: { r in r.fix.map { RowView.healthTitle($0, row: r.id) } }, detailFix: { r in r.fix.map(RowView.title) },
    deepRunning: false, canRestart: true, redaction: Redaction(home: home, userName: "nora"))
}

func hooksPreview() -> HooksCard {
  var c = HooksCard(mode: .update)
  c.phase = .preview(summary: "1 file changes.", diff: "--- settings.json\n+++ settings.json\n+  \"hooks\": {}", expect: "abc123")
  return c
}

@Suite(.serialized) struct HealthClassicTests {
  /// Pada po dodaniu skrótu (`.keyboardShortcut`, `.defaultAction`) do dowolnego przycisku okna Health, po usunięciu
  /// ochrony fokusu z jedynego miejsca, które tworzy przycisk, po drugiej drodze do zapisu hooków i po powrocie kroju
  /// `Onb*`, legendy klawiszy albo pisma maszynowego poza pudełkiem.
  @Test func zrodlaOknaHealthBezSkrotowIOnb() throws {
    let health = try ["Status/StatusWindow.swift", "Status/HealthViews.swift"].map { ($0, code(try read($0))) }
    for (name, c) in health {
      for bad in ["keyboardShortcut", "defaultAction", "cancelAction", "OnbColor", "OnbFont", "OnbLine", "OnbChevron",
                  "SurfaceKeyLine", "onHover", "onAppear", "onTapGesture", ".task", "monospaced", "SurfaceUI.mono",
                  "keyEquivalent: \"\\r\"", "NSButton", "onReceive", "onChange", "onContinuousHover", "onKeyPress",
                  "NotificationCenter"] {
        #expect(!c.contains(bad), "\(name): \(bad)")
      }
    }
    let all = health.map(\.1).joined(separator: "\n")
    // Jedno miejsce, które tworzy przycisk (`HealthButtonView`), i w nim ochrona fokusu z modelu.
    #expect(try count(#"\bButton\s*[({]"#, in: all) == 1, "przycisk spoza HealthButtonView")
    #expect(all.contains(".focusable(HealthClassic.takesKeyboardFocus(button))"))
    #expect(all.contains("HealthClassic.press(button, perform: perform)"))
    // Zapis hooków: jedna droga, z przycisku „Update” / „Install” po podglądzie.
    #expect(try count(#"writeHooks\("#, in: all) == 1)
    #expect(all.contains("case .hooksWrite: model.writeHooks()"))
    // Okno klasyczne i nic nie startuje z narysowania.
    #expect(all.contains("SettingsPanelWindow.classic("))
    // Okna z wymianą klawiszy nie ma (Enter niczego nie uruchamia).
    #expect(!all.contains("install(route") && !all.contains("install(state"))
  }

  /// Arkusze Ustawień (własny projekt, Phone / remote) w nowym wyglądzie: bez kroju `Onb*` i bez legendy klawiszy.
  @Test func arkuszeUstawienBezOnb() throws {
    for name in ["Settings/CustomizeSettingsView.swift", "Remote/RemoteSettingsView.swift"] {
      let c = code(try read(name))
      for bad in ["OnbColor", "OnbFont", "OnbLine", "SurfaceKeyLine", "GlaukaKeyLine"] {
        #expect(!c.contains(bad), "\(name): \(bad)")
      }
    }
  }

  /// Każdy przycisk, który coś na Macu zmienia albo uruchamia, nie bierze fokusu klawiatury; reszta bierze.
  @Test func przyciskiZmieniajaceMacaBezFokusu() throws {
    let p = healthOneProblem()
    let buttons = HealthClassic.allButtons(p, hooks: HealthClassic.hooks(hooksPreview()))
    #expect(buttons.count >= 8, "\(buttons.map(\.label))")
    let changing = buttons.filter(\.changesMac)
    #expect(Set(changing.map(\.action)) == [.fix(row: "health.service", .retryDaemon), .fix(row: "daemon.state", .retryDaemon),
                                            .fix(row: "module.driver", .installDriver), .deepCheck, .restartService, .hooksWrite])
    for b in buttons { #expect(HealthClassic.takesKeyboardFocus(b) == !b.changesMac, "\(b.label)") }
    // Każda naprawa, która coś zmienia, jest tak oznaczona (nowa naprawa musi przejść przez ten wybór).
    for f in [StatusFix.retryDaemon, .installDriver, .installUpdate, .downloadSpeechModel, .enableWidget, .calibrate,
              .retryTransport, .retryDirect, .confirmImage] {
      #expect(HealthButton(label: "x", action: .fix(row: "r", f)).changesMac, "\(f)")
    }
  }

  /// Karta hooków: zapis tylko w fazie podglądu (podgląd zmian w pudełku nad przyciskiem), jako jedyny przycisk zapisu;
  /// w innych fazach przycisku zapisu nie ma. Klik w „Update” daje dokładnie `.hooksWrite`.
  @Test func kartaHookowZapisujeTylkoPoPodgladzie() throws {
    let card = HealthClassic.hooks(hooksPreview())
    #expect(card.diff?.contains("+++ settings.json") == true)
    let write = try #require(card.buttons.first { $0.action == .hooksWrite })
    #expect(write.role == .primary && write.changesMac && !HealthClassic.takesKeyboardFocus(write))
    #expect(card.buttons.filter { $0.action == .hooksWrite }.count == 1)
    var done: [HealthAction] = []
    HealthClassic.press(write) { done.append($0) }
    #expect(done == [.hooksWrite])
    for phase: HooksCard.Phase in [.idle, .previewing, .writing, .done("Done."), .failed("No.")] {
      var c = HooksCard(mode: .install)
      c.phase = phase
      let vm = HealthClassic.hooks(c)
      #expect(!vm.buttons.contains { $0.action == .hooksWrite } && vm.diff == nil, "\(phase)")
    }
    // Nieaktywny przycisk: klik nic nie robi.
    var off = write
    off.enabled = false
    HealthClassic.press(off) { done.append($0) }
    #expect(done == [.hooksWrite])
  }

  /// „Report” i „Copy” działają tylko z kliknięcia: „Report” daje tylko otwarcie menu, „Copy” kopiuje dokładnie tekst
  /// z pudełka, a ten jest po redakcji (bez katalogu domowego i nazwy konta).
  @Test func reportICopyTylkoKlikiem() throws {
    let p = healthOneProblem()
    let report = try #require(p.footer.first { $0.action == .report })
    #expect(!report.changesMac)
    var done: [HealthAction] = []
    HealthClassic.press(report) { done.append($0) }
    #expect(done == [.report])
    #expect(!p.supportText.contains(testHome) && !p.supportText.isEmpty)
    #expect(p.supportText.contains("[daemon] FAIL State — Stopped."))
    #expect(p.supportText.contains("~/.modular-context/dock/dockd.log"), "\(p.supportText)")
    // Restart usługi tylko przy usłudze, która nie działa.
    #expect(p.footerTrailing.map(\.action) == [.restartService])
  }

  /// Okno to zwykłe okno klasyczne: pasek tytułu, czerwone zamknięcie, stała szerokość, bez przycisku domyślnego.
  @Test @MainActor func oknoKlasyczne() throws {
    UserDefaults.standard.removeObject(forKey: "NSWindow Frame " + StatusWindow.autosave)
    let w = StatusWindow.makeWindow()
    defer { w.close() }
    #expect(w.isClassic && w.title == HealthSummary.title)
    #expect(w.styleMask.contains(.titled) && w.styleMask.contains(.closable))
    #expect(w.contentMaxSize.width == StatusWindowSize.width)
    #expect(w.defaultButtonCell == nil)
    #expect(StatusWindow.autosave != "moduleONE.status")
  }

  /// Prawdziwy widok w prawdziwym oknie klasycznym: narysowanie (zdrowe, z problemem, z kartą hooków w podglądzie
  /// i rozwiniętymi szczegółami), powrót na wierzch i klawisze nie dają żadnej akcji ani zmiany schowka.
  @Test @MainActor func klawiszeIOtwarcieNicNieUruchamiaja() throws {
    var done: [HealthAction] = []
    let healthy = HealthClassic.make(
      verdict: HealthSummary.verdict([]), checked: nil, refreshing: false,
      health: [row("health.service", "Agents service", .ok, "Running.")], setup: [], details: [],
      healthFix: { _ in nil }, detailFix: { _ in nil }, deepRunning: false, canRestart: true, redaction: Redaction())
    let pasteboard = NSPasteboard.general.changeCount
    for (page, hooks, open) in [(healthy, nil as HealthHooksVM?, false), (healthOneProblem(), HealthClassic.hooks(hooksPreview()), true),
                                (healthOneProblem(), HealthClassic.hooks(hooksPreview()), false)] {
      let w = StatusWindow.makeWindow()
      let host = StatusHost(rootView: AnyView(HealthPage(page: page, hooks: hooks, perform: { done.append($0) }, detailsOpen: open)))
      w.contentView = host
      w.stageKeyAndFront()
      for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      #expect(w.defaultButtonCell == nil)
      for (chars, code, mods) in [("\r", UInt16(36), NSEvent.ModifierFlags()), (" ", 49, []), ("\r", 36, [.command]),
                                  ("\u{3}", 76, []), ("\t", 48, []), (" ", 49, []), ("\u{1b}", 53, []), ("\r", 36, [])] {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
        _ = w.performKeyEquivalent(with: e)
        w.sendEvent(e)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      // Powrót okna na wierzch (także jawne powiadomienie, którego okno testowe samo nie dostaje).
      w.orderOut(nil)
      w.stageKeyAndFront()
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w)
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
      // „Details for support”: rozwinięcie i zwinięcie (ten sam widok, zmieniony stan rozwinięcia).
      for o in [!open, open] {
        host.rootView = AnyView(HealthPage(page: page, hooks: hooks, perform: { done.append($0) }, detailsOpen: o))
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
      }
      #expect(done.isEmpty, "\(done)")
      w.close()
    }
    #expect(NSPasteboard.general.changeCount == pasteboard)
  }
}
