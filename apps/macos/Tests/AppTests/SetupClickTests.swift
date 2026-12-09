// Okno „Repair modularOS” myszą, prawdziwą drogą: model strony, który rysuje widok (`SetupClassicMacModel.make`,
// `SetupClassicPages.buttons` dla stron zgód, vaulta, Installed i arkusza vaulta), i klik w przycisk (`SetupClassic.press`, ta sama funkcja, którą woła każdy przycisk
// widoku). Akcje są tylko zapisywane (żadnego silnika, usługi ani okna). Do tego okno „Move modularOS to Applications”
// na środku ekranu (okno powstaje, nie jest pokazywane ani zamykane).
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Clicks {
  var done: [SetupAction] = []
  func press(_ b: SetupClassicButton) { SetupClassic.press(b) { done.append($0) } }
}

/// Strona This Mac gotowej aplikacji przed gestem: pomocnik do uruchomienia, Claude Code gotowy, logowanie czeka.
func setupYourMac() -> SetupViewState {
  var m = SetupMacVM()
  m.title = SetupCopy.thingsLeft(2)
  m.rows = [SetupRowVM(id: "claude", title: "Claude Code", detail: "Version 2.1.330.", level: .ok),
            SetupRowVM(id: "claude-login", title: "Signed in to Claude", detail: "Waits for Claude Code.", level: .warn,
                       dimmed: true),
            SetupRowVM(id: "daemon", title: "Agents service", detail: SetupCopy.serviceStartDetail, level: .warn,
                       buttons: [SetupButtonVM(label: SetupCopy.serviceStart, action: .fix(.daemon))])]
  m.fixTakesEnter = false
  var v = SetupViewState()
  v.page = .mac
  v.mac = m
  return v
}

private func button(_ p: SetupClassicMacPage, _ label: String) -> SetupClassicButton? {
  SetupClassicMacModel.allButtons(p).first { $0.label == label }
}

@Suite struct SetupClickTests {
  /// „Start modularOS” przy pomocniku: ta sama akcja co dawny „Start” (`.fix(.daemon)` → `startDaemonFromSetUp` →
  /// gest `.setUpWindow`), jedyna taka w oknie; zdanie o danych pomocnika stoi przy wierszu przed kliknięciem.
  @Test func startModularOSToTenSamGest() throws {
    let p = SetupClassicMacModel.make(setupYourMac().mac)
    let start = try #require(button(p, SetupCopy.Classic.startHelper))
    #expect(start.action == .fix(.daemon) && start.enabled && start.changesMac)
    #expect(SetupClassicMacModel.allButtons(p).filter { $0.action == .fix(.daemon) }.count == 1)
    let row = try #require(p.steps.first { $0.id == "daemon" })
    #expect(row.title == SetupCopy.Classic.helper)
    #expect(row.lines.map(\.text).contains(SetupCopy.serviceStartDetail))
    let c = Clicks()
    c.press(start)
    #expect(c.done == [.fix(.daemon)])
    #expect(ReadyAppStart.waitForSetUp.onStartRequest(from: .setUpWindow) == .allowByGesture)
  }

  /// „Fix everything”: przycisk strony, główny wyglądem, z kroku po kroku w opisie; przed gestem mówi, że uruchomi też
  /// pomocnika. Klik daje dokładnie `.fixEverything`.
  @Test func fixEverythingTylkoKlikiem() throws {
    let p = SetupClassicMacModel.make(setupYourMac().mac)
    let fix = try #require(p.buttons.first { $0.action == .fixEverything })
    #expect(fix.role == .primary && fix.label == SetupCopy.Classic.fixEverything)
    #expect(p.buttonHelp.map(\.text).contains(SetupCopy.Classic.fixEverythingStartsHelper))
    let c = Clicks()
    c.press(fix)
    #expect(c.done == [.fixEverything])
  }

  /// Krok, który czeka (albo nie ma zgody): przycisk widoczny i nieaktywny, zdanie mówi dlaczego; klik nic nie robi.
  @Test func czekajacyKrokMaNieaktywnyPrzycisk() throws {
    let p = SetupClassicMacModel.make(setupYourMac().mac)
    let row = try #require(p.steps.first { $0.id == "claude-login" })
    #expect(row.mark == .waits && row.title == SetupCopy.Classic.signedIn)
    #expect(row.lines.map(\.text).contains("Waits for Claude Code."))
    let b = try #require(row.buttons.first)
    #expect(!b.enabled && b.label == SetupCopy.Classic.signIn)
    let c = Clicks()
    c.press(b)
    #expect(c.done.isEmpty)
    // Bez zgody: znak uwagi i to samo zdanie co dotąd.
    var vm = setupYourMac().mac
    vm.rows[1].detail = SetupCopy.needsConsent
    let q = try #require(SetupClassicMacModel.make(vm).steps.first { $0.id == "claude-login" })
    #expect(q.mark == .attention && q.stateLabel == SetupCopy.Classic.stateNeedsPermission && q.buttons.first?.enabled == false)
  }

  /// Podgląd kroku: polecenia w pudełku przed uruchomieniem, „Run” i „Cancel”; nic nie rusza, dopóki człowiek nie kliknie.
  @Test func podgladCzekaNaRun() throws {
    var s = setupYourMac()
    s.mac.drawer = SetupDrawerVM(step: .claude, stepTitle: "Claude Code", commands: ["curl -fsSL https://claude.ai/install.sh | bash"],
                                 why: "Installs Claude Code.", output: [], time: "About 1–2 min", mode: .preview)
    let p = SetupClassicMacModel.make(s.mac)
    let d = try #require(p.steps.first { $0.id == "claude" }?.drawer)
    #expect(d.kind == .preview && d.lead.first?.text == SetupCopy.Classic.willRun)
    #expect(d.box == "$ curl -fsSL https://claude.ai/install.sh | bash")
    #expect(d.buttons.map(\.label) == [SetupCopy.run, SetupCopy.Classic.cancel])
    #expect(d.buttons.map(\.action) == [.run(.claude), .stop])
    let c = Clicks()
    c.press(d.buttons[0])
    #expect(c.done == [.run(.claude)])
  }

  /// Błąd kroku: zdanie po ludzku, „Try again”, szczegóły (kod, polecenia, wyjście) i „Copy details” z tym samym tekstem,
  /// który składa `SetupMacVMBuilder.drawer`.
  @Test func bladKrokuMaZdanieISzczegoly() throws {
    var s = setupYourMac()
    let details = "modularOS setup · Claude Code (claude)\nExit code: 7\n$ install\nOutput (last lines):\nboom\nFull log: "
      + SetupCopy.logFolder
    s.mac.drawer = SetupDrawerVM(step: .claude, stepTitle: "Claude Code", commands: ["install"], why: "", output: ["boom"],
                                 time: "", mode: .finished, message: SetupCopy.commandFailed, canRetry: true, failed: true,
                                 details: details)
    let d = try #require(SetupClassicMacModel.make(s.mac).steps.first { $0.id == "claude" }?.drawer)
    #expect(d.kind == .failed && d.lead == [ClassicLine(SetupCopy.commandFailed, .red)])
    #expect(d.details == details)
    #expect(d.buttons.contains(SetupClassicButton(label: SetupCopy.Classic.tryAgain, action: .fix(.claude))))
    let copy = try #require(d.buttons.first { $0.label == SetupCopy.Classic.copyDetails })
    #expect(copy.action == .copy(details))
  }

  /// Terminal: zdanie, co się dzieje, i „Check again” po powrocie (kończy czekanie i sprawdza od nowa, jak dawne „Stop”).
  @Test func terminalMaCheckAgain() throws {
    var s = setupYourMac()
    s.mac.drawer = SetupDrawerVM(step: .claudeLogin, stepTitle: "Signed in to Claude", commands: [], why: "", output: [],
                                 time: "", mode: .terminal, message: SetupCopy.terminalOpened)
    let d = try #require(SetupClassicMacModel.make(s.mac).steps.first { $0.id == "claude-login" }?.drawer)
    #expect(d.lead.first?.text == SetupCopy.terminalOpened)
    #expect(d.buttons == [SetupClassicButton(label: SetupCopy.Classic.checkAgain, action: .stop)])
  }

  /// Wybór wobec budowy ze źródeł: te same fazy, przyciski i akcje co dotąd; zdanie o zamknięciu okna zostaje.
  @Test func wyborWobecZrodel() throws {
    let phases: [SourceChoiceFlow.Phase] = [.ask, .kept, .switched, .failed(.backupFailed)]
    for ph in phases {
      var s = setupYourMac()
      s.mac.choice = SourceChoiceVMBuilder.make(phase: ph, evidence: [.serviceRunning], home: "/Users/demo")
      if ph != .switched {
        s.mac.rows = []
        s.mac.title = SetupCopy.sourceTitle
        s.mac.lead = SetupCopy.sourceLead
      }
      let p = SetupClassicMacModel.make(s.mac)
      let row = try #require(p.steps.first { $0.id == "source-build" })
      #expect(row.buttons.map(\.action) == s.mac.choice?.buttons.map(\.action), "\(ph)")
      if ph != .switched {
        #expect(p.lead.first?.text.contains("Closing this window quits this copy.") == true)
        #expect(SetupClassic.windowTitle(s, base: SetupCopy.Classic.windowTitle) == SetupCopy.Classic.chooseTitle)
        #expect(p.buttons.isEmpty, "bez Fix everything przy wyborze")
      }
    }
  }

  /// Strony zgód, vaulta, Installed i arkusz vaulta: każda dawna akcja (`SetupColumnModel`) ma klikalny przycisk albo
  /// przełącznik w nowym wyglądzie (przy budowie ze źródeł; gotowa aplikacja: `SetupClassicPagesTests`).
  @Test func pozostaleStronyMajaPrzyciski() {
    var perm = SetupPermissionsVM()
    perm.tech = [.init(id: .claude, title: "Set up Claude Code", body: "Installs Claude Code.", on: true, doneInTerminal: false,
                       advanced: false)]
    perm.data = [.init(id: .files, title: "Folders I choose", body: "Reads folders.", on: true, doneInTerminal: false,
                       advanced: false)]
    perm.folders = ["/Users/demo/Notes"]
    var states: [SetupViewState] = []
    var a = SetupViewState()
    a.page = .permissions
    a.permissions = perm
    states.append(a)
    var b = SetupViewState()
    b.page = .vault
    b.vault.sources = SetupVaultVMBuilder.sources(consents: [.files], folders: ["/Users/demo/Notes"], c: SetupChecklist(),
                                                  home: "/Users/demo")
    states.append(b)
    var c = SetupViewState()
    c.page = .installed
    c.installed.rows = [.init(id: "claude|t", what: "Claude Code", when: "Nov 15, 12:04", canUndo: true, copy: "rm -f x")]
    states.append(c)
    var d = c
    d.installed.confirm = ("Claude Code", ["rm -f x"])
    states.append(d)
    var e = SetupViewState()
    e.page = .mac
    e.vaultSheet = SetupVaultSheetVM(createNew: true, name: "My vault", path: "/Users/demo/Vaults/My vault")
    states.append(e)
    for s in states {
      let old = SetupColumnModel.make(s)
      let acts = SetupClassicPages.buttons(s, readyApp: false).map(\.action)
        + SetupClassicPages.toggles(s, readyApp: false).map(\.action)
      for k in old.keys + old.lines.flatMap(\.keys) {
        if case .nav = k.action { continue }
        #expect(acts.contains(k.action), "\(s.page) \(k.action)")
      }
    }
  }
}

@Suite struct MoveToApplicationsTests {
  @Test @MainActor func oknoNaSrodkuEkranu() throws {
    let w = MoveToApplicationsWindow(problem: .diskImage).window
    let screen = try #require(w.screen ?? NSScreen.main)
    let v = screen.visibleFrame
    #expect(abs(w.frame.midX - v.midX) <= 1, "\(w.frame) w \(v)")
    #expect(w.frame.minY > v.minY + 40 && w.frame.maxY < v.maxY)
  }
}
