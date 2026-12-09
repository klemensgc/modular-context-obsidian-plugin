// Okno „Get started” przez prawdziwy kontroler (`HubController.performFirst`) z atrapami źródeł: pomocnik startuje
// wyłącznie po „Start modularOS” (nie po pokazaniu listy, odczycie, rozwinięciu „More”, kliknięciu innego kroku,
// naprawie, zamknięciu okna); „Show me” odsuwa okno i otwiera pole „+” z przykładowym zdaniem, a przy niegotowym
// wcięciu zostaje i mówi dlaczego; zamknięcie listy przed krokiem Connect niczego nie zapisuje (nie jest „Not now”).
// W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Calls: @unchecked Sendable {
  var starts = 0
  var setUps = 0
  var quits = 0
  var examples: [String] = []
  var closes = 0
  var notchReady = true
  var service = FirstLaunchService.waitsForStart
}

/// Usługa, która nie odpowiada (pomocnik nie działa): każde żądanie kończy się błędem po cichu.
private final class Down: DaemonPoster, @unchecked Sendable {
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
  }
}

@MainActor private func firstController(_ k: Calls, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in Down() }
  s.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  s.remoteOn = { false }
  s.secretsOn = { false }
  s.pluginOn = { _ in false }
  s.installer = { _ in nil }
  s.hooks = { .current }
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
  s.service = { _ in k.service }
  s.startService = { k.starts += 1 }
  s.openSetUp = { k.setUps += 1 }
  s.quitCopy = { k.quits += 1 }
  s.claudeInstalled = { true }
  s.notchReady = { k.notchReady }
  s.openPlusExample = { k.examples.append($0) }
  HubController.sources = s
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = { k.closes += 1 }
  return c
}

private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

extension HubAddFolderTests {
  /// Nic poza „Start modularOS” nie uruchamia pomocnika; „Start” idzie raz do drogi zgody gestem.
  @Test func pierwszeOknoPomocnikTylkoPoStart() async throws {
    let k = Calls(), flags = Mem()
    let c = await MainActor.run { firstController(k, flags) }
    await MainActor.run {
      c.show(nil)
      c.poll()
      c.performFirst(.toggleMore)
      c.performFirst(.showTailscale)
      c.performFirst(.toggleMore)
      c.performFirst(.hub(.skipItem(.obsidian)))
      c.performFirst(.repair)
      c.performFirst(.chooseSource)
      c.performFirst(.quitCopy)
      c.show(nil)
      c.windowClosing()
    }
    await settle()
    #expect(k.starts == 0, "pomocnik ruszył bez kliknięcia Start")
    #expect(k.setUps == 2, "okno Set Up tylko na żądanie (naprawa, wybór)")
    #expect(k.quits == 1, "„Quit this copy” kończy tę kopię")
    // Zamknięcie listy przed Connect nie jest „Not now”: nic nie zapisuje.
    #expect(flags.d[ConnectKeys.connectDone] == nil && flags.d[Flags.Key.hooksSkipped.rawValue] == nil)
    let step1 = await MainActor.run { c.first.steps.first }
    #expect(step1?.button?.action == .startService && step1?.button?.primary == true)
    await MainActor.run { c.performFirst(.startService) }
    #expect(k.starts == 1)
    // Błąd startu: zdanie i „Try again” w tym samym wierszu (ta sama droga).
    await MainActor.run {
      k.service = .failed(HubCopy.failLaunch)
      c.serviceChanged()
    }
    let failed = await MainActor.run { c.first.steps.first }
    #expect(failed?.text == HubCopy.failLaunch && failed?.button?.label == HubCopy.tryAgain)
    await MainActor.run { c.performFirst(.startService) }
    #expect(k.starts == 2)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// „Show me”: okno się odsuwa, pole „+” dostaje przykładowe zdanie; niegotowe wcięcie — okno zostaje ze zdaniem.
  @Test func pierwszeOknoShowMe() async throws {
    let k = Calls(), flags = Mem()
    k.service = .running
    k.notchReady = false
    let c = await MainActor.run { firstController(k, flags) }
    await MainActor.run { c.show(nil); c.performFirst(.showMe) }
    await settle()
    let row = await MainActor.run { c.first.steps.last }
    #expect(row?.text == HubCopy.notchNotReady && k.closes == 0 && k.examples.isEmpty)
    k.notchReady = true
    await MainActor.run { c.performFirst(.showMe) }
    await settle()
    #expect(k.closes == 1 && k.examples == [HubCopy.firstAgentExample] && k.starts == 0)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// Po kroku Connect krzyżyk działa jak „Not now” (jak dotąd).
  @Test func pierwszeOknoKrzyzykPoConnectJakNotNow() async throws {
    let k = Calls(), flags = Mem()
    k.service = .running
    let saved = ConnectController.sources
    ConnectController.sources.recheck = {}
    defer { ConnectController.sources = saved }
    let c = await MainActor.run { firstController(k, flags) }
    await MainActor.run { c.show(nil); c.performFirst(.connect); c.windowClosing() }
    await settle()
    #expect(flags.d[ConnectKeys.connectDone] as? Bool == true)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }
}

/// Start gotowej aplikacji w `AppDelegate`: okno Set Up otwiera się tylko z akcji na żądanie (`AppActions.openSetup`),
/// nigdy z drogi startu; okno „Get started” powstaje w `applicationDidFinishLaunching` (przed sondą powłoki, której
/// wynik wraca dopiero przez kolejkę główną).
@Test func appDelegateNieOtwieraSetUpSamo() throws {
  let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/App/AppDelegate.swift")
  let text = try String(contentsOf: src, encoding: .utf8)
  let calls = text.components(separatedBy: "SetupWindow.show(").count - 1
  #expect(calls == 1, "SetupWindow.show w AppDelegate: \(calls)")
  let wiring = "AppActions.shared.openSetup = { page in SetupWindow.show(page: page) }"
  #expect(text.components(separatedBy: wiring).count == 2)
  // Poza tym jednym podpięciem akcji „na żądanie” AppDelegate nie sięga do okna Repair / Set Up żadną drogą: ani przez
  // akcję (`openSetup?(`, `openSetup!(`, `openSetup(`), ani przez okno, kontroler czy stronę wprost.
  let rest = text.replacingOccurrences(of: wiring, with: "")
  for banned in ["openSetup", "SetupWindow.show", "SetupWindow.open", "SetupWindow(", "SetupController.shared.show",
                 "SetupController.shared.open", "showSetup", "startPage("] {
    #expect(!rest.contains(banned), "AppDelegate otwiera okno Repair drogą: \(banned)")
  }
  let launch = try #require(text.range(of: "func applicationDidFinishLaunching"))
  let end = try #require(text.range(of: "// MARK: kroki 5–7, 10: demon"))
  let body = text[launch.upperBound..<end.lowerBound]
  #expect(body.contains("runFirstLaunch(firstLaunch.launched())"))
}
