// Domknięcia okna „Get started” po stronie aplikacji: `AppDelegate.requestStart` podaje tylko akcje do czystej funkcji
// skutku (każda akcja robi jedną rzecz, start nadzorcy wyłącznie w akcji startu); Connect otwarty przed krokiem 1
// przez prawdziwy kontroler wraca do listy bez startu i bez okna Repair; wykrywanie Claude Code w miejscach volta, asdf
// i nvm; zaznaczenie przykładu w polu „+” tylko we własnym oknie pola; ekrany kroków bez tokenów starego motywu.
// W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private func source(_ rel: String) throws -> String {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  return try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/" + rel), encoding: .utf8)
}

/// Prośba o start w `AppDelegate`: skutek liczy `ServiceStartEffect` (testowany w MOCore), a każda akcja robi tylko
/// swoją rzecz. Gdyby akcja okna „Get started” albo zgody uruchamiała nadzorcę, menu przed gestem ruszyłoby usługę.
@Test func requestStartAkcjePoJednej() throws {
  let text = try source("App/AppDelegate.swift")
  let start = try #require(text.range(of: "let requestStart: (ServiceStartSource) -> Void"))
  let end = try #require(text.range(of: "AppActions.shared.retryDaemon = ", range: start.upperBound..<text.endIndex))
  let block = String(text[start.lowerBound..<end.lowerBound])
  #expect(block.contains("ServiceStartEffect.request(ReadyAppWiring.shared.start, source: source, supervisorStopped: stopped,"))
  #expect(block.contains("allowByGesture: { ReadyAppWiring.shared.allowServiceByGesture() }"))
  #expect(block.contains("showGetStarted: { HubWindow.show(nil) }"))
  #expect(block.contains("start: { sup.start() }"))
  #expect(block.contains("retry: { sup.retry() }"))
  // Nadzorca rusza w tym bloku wyłącznie w akcji startu i ponowienia; żadnego własnego `switch` obok funkcji skutku.
  #expect(block.components(separatedBy: "sup.start()").count == 2)
  #expect(block.components(separatedBy: "sup.retry()").count == 2)
  #expect(!block.contains("switch"))
  #expect(!block.contains("onStartRequest"))
}

/// Każdy start bez usługi (gest albo wybór) przechodzi przez model okna pierwszego uruchomienia zaraz po migawce, zanim
/// cokolwiek może zakończyć `startDaemon` wcześniej: inaczej start z wyborem skończyłby się bez okna.
@Test func probeDonePrzedKazdymWyjsciem() throws {
  let text = try source("App/AppDelegate.swift")
  let fn = try #require(text.range(of: "private func startDaemon(loginEnv env: LoginShellResult"))
  let body = text[fn.upperBound...]
  let probe = try #require(body.range(of: "runFirstLaunch(firstLaunch.probeDone(start, setUpOpen: SetupWindow.isOpen))"))
  // Jedyny wcześniejszy powrót to zamykanie aplikacji (strażnik w pierwszej linii).
  let guardLine = try #require(body.range(of: "guard !terminating else {"))
  let guardEnd = try #require(body.range(of: "\n", range: guardLine.upperBound..<body.endIndex))
  #expect(guardLine.lowerBound < probe.lowerBound)
  let between = body[guardEnd.upperBound..<probe.lowerBound]
  #expect(!between.contains("return"), "powrót przed modelem okna: \(between)")
}

/// Claude Code w typowych miejscach instalacji przez menedżery wersji Node (volta, asdf, nvm) też się liczy; bez
/// uruchamiania czegokolwiek, sama obecność pliku.
@Test func claudeCodeVoltaAsdfNvm() {
  let home = "/h"
  for p in ["/h/.volta/bin/claude", "/h/.asdf/shims/claude", "/h/.nvm/versions/node/v22.1.0/bin/claude",
            "/h/.local/bin/claude"] {
    #expect(HubController.claudeOnDisk(home: home, exists: { $0 == p },
                                       list: { $0 == "/h/.nvm/versions/node" ? ["v20.0.0", "v22.1.0"] : [] }), "\(p)")
  }
  #expect(!HubController.claudeOnDisk(home: home, exists: { _ in false }, list: { _ in ["v22.1.0"] }))
}

/// Zaznaczenie przykładu w polu „+” nie idzie przez globalną akcję aplikacji (trafiłaby w przypadkowe okno): tylko do
/// edytora we własnym oknie pola, a bez okna nic.
@MainActor @Test func zaznaczenieTylkoWOkniePola() throws {
  let text = try source("Widget/PlusAgentView.swift")
  #expect(!text.contains("NSApp.sendAction"))
  #expect(text.contains("host.selectAll()"))
  let h = PlusFieldHost()
  #expect(!h.selectAll(), "bez okna pole nie zaznacza niczego")
  let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered,
                   defer: true)
  h.window = w
  #expect(!h.selectAll(), "fokus poza edytorem tekstu: nic")
}

/// Ekrany kroków okna „Get started” (wspólne klocki, nagłówki i Connect) rysują się tokenami okien klasycznych:
/// żadnego `OnbColor` ani `OnbFont` starego motywu.
@Test func ekranyKrokowBezStaregoMotywu() throws {
  for f in ["Hub/HubClassicParts.swift", "Hub/HubClassicView.swift", "Onboarding/ConnectView.swift"] {
    let t = try source(f)
    #expect(!t.contains("OnbColor"), "\(f): OnbColor")
    #expect(!t.contains("OnbFont"), "\(f): OnbFont")
  }
}

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Calls: @unchecked Sendable {
  var starts = 0
  var setUps = 0
}

private final class Down: DaemonPoster, @unchecked Sendable {
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
  }
}

@MainActor private func controller(_ k: Calls, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in Down() }
  s.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  s.remoteOn = { false }
  s.secretsOn = { false }
  s.pluginOn = { _ in false }
  s.installer = { _ in nil }
  s.hooks = { .missing }
  s.noticeNeeded = { false }
  s.acknowledgeNotice = {}
  s.chooseItem = { nil }
  s.obsidianOn = { false }
  s.obsidianVault = { nil }
  s.loadObsidianVault = {}
  s.obsidianVaultChecking = { false }
  s.observeSetup = { _ in UUID() }
  s.unobserveSetup = { _ in }
  s.obsidianFound = { false }
  s.tailscale = { .none }
  s.openPlugins = {}
  s.openURL = { _ in }
  s.openTailscale = {}
  s.service = { _ in .waitsForStart }
  s.startService = { k.starts += 1 }
  s.openSetUp = { k.setUps += 1 }
  s.quitCopy = {}
  s.claudeInstalled = { true }
  s.notchReady = { true }
  s.openPlusExample = { _ in }
  HubController.sources = s
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = {}
  return c
}

extension HubAddFolderTests {
  /// Connect otwarty z menu przed krokiem 1: „Back to Start modularOS” pokazuje listę z krokiem „Start modularOS”
  /// w tym samym oknie. Nic nie startuje usługi, okno Repair się nie otwiera, a krzyżyk okna niczego nie zapisuje.
  @Test func connectPrzedKrokiem1WracaDoListy() async throws {
    let k = Calls(), flags = Mem()
    let saved = ConnectController.sources
    ConnectController.sources.recheck = {}
    defer { ConnectController.sources = saved }
    await MainActor.run {
      let c = controller(k, flags)
      ConnectScreen.serviceWaitsForStart = { true }
      c.show(.connect)
      #expect(!c.listShown && c.model.selected == .connect)
      c.connectPerform(.backToStart)
      #expect(c.listShown, "powrót do listy")
      #expect(c.first.steps.first?.button?.action == .startService)
      #expect(k.starts == 0 && k.setUps == 0)
      ConnectScreen.serviceWaitsForStart = { false }
      HubController.sources = HubController.Sources()
    }
    try? await Task.sleep(nanoseconds: 150_000_000)
    #expect(k.starts == 0 && k.setUps == 0)
    #expect(flags.d[Flags.Key.hooksSkipped.rawValue] == nil)
  }
}
