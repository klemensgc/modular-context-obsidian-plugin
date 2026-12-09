// Connect przez prawdziwy kontroler (`ConnectController`) z atrapami CLI hooków i `dockd agent-link`: znacznik gestu
// przełącznika (`AgentSwitch.installedByGesture`) stawia wyłącznie udany zapis polecenia i notki po kliknięciu
// „Connect”, Undo zdejmuje go od razu (przed usunięciem plików), a polecenie zainstalowane wcześniej z Terminala
// (podgląd „już jest”) znacznika nie stawia. Porażka drugiego zapisu zostawia główny przycisk „Next: …”, który prowadzi
// dalej; wynik zapisu, który wraca po zwolnieniu kontrolera, nadal stawia znacznik (i tylko udany zapis). Atrapa nie
// uruchamia żadnego procesu. W zestawie `HubAddFolderTests` (podmienia statyczne `ConnectController.sources`).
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

private final class LinkLog: @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [String] = []
  var installedBefore = false
  var failInstall = false
  /// Zapis (nie podgląd) czeka na ten semafor, gdy ustawiony.
  var hold: DispatchSemaphore?
  func add(_ s: String) { lock.lock(); calls.append(s); lock.unlock() }
  var all: [String] { lock.lock(); defer { lock.unlock() }; return calls }
}

private final class Box: @unchecked Sendable {
  var n = 0
  var c: ConnectController?
  weak var weakC: ConnectController?
}

private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

private let sha = String(repeating: "a", count: 64)

private func hooksDoc(_ call: HooksCall) -> HooksDocument {
  switch call {
  case let .install(d, _, _):
    return HooksDocument(command: .install, dryRun: d, result: d ? .preview : .installed, exitCode: 0, expect: sha,
                         files: [HooksFile(target: "claude", path: "/tmp/atrapa/settings.json", status: .change,
                                           changes: HooksFileChanges(added: ["x"]))], summary: "")
  case let .uninstall(d, _):
    return HooksDocument(command: .uninstall, dryRun: d, result: d ? .preview : .uninstalled, exitCode: 0, expect: sha, summary: "")
  default:
    return HooksDocument(command: .status, result: .ok, exitCode: 0, summary: "")
  }
}

private func linkDoc(_ call: AgentLinkCall, _ log: LinkLog) -> Result<HooksDocument, DaemonCLIFailure> {
  log.add(call.logClass)
  switch call {
  case let .install(d, _):
    if !d, let h = log.hold { h.wait() }
    if !d && log.failInstall { return .failure(.timeout) }
    let result: HooksResult = log.installedBefore ? .unchanged : d ? .preview : .installed
    let files = log.installedBefore ? [] : [HooksFile(target: "command", path: "/tmp/atrapa/.local/bin/modularos", status: .new,
                                                      changes: HooksFileChanges(added: ["command"]))]
    return .success(HooksDocument(command: .install, dryRun: d, result: result, exitCode: 0, expect: sha, files: files, summary: ""))
  case let .uninstall(d, _):
    return .success(HooksDocument(command: .uninstall, dryRun: d, result: d ? .preview : .uninstalled, exitCode: 0, expect: sha, summary: ""))
  case .status:
    return .success(HooksDocument(command: .status, result: .ok, exitCode: 0, summary: ""))
  }
}

@MainActor private func controller(_ log: LinkLog, _ flags: Mem) -> ConnectController {
  var cs = ConnectController.Sources()
  cs.cli = { { call in .success(hooksDoc(call)) } }
  cs.linkCli = { { call in linkDoc(call, log) } }
  cs.recheck = {}
  cs.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  cs.codexDir = { false }
  cs.detectCodex = { done in done(false) }
  cs.terminal = { _, _, done in done(false) }
  cs.showTour = {}
  cs.copy = { _ in }
  ConnectController.sources = cs
  let c = ConnectController(hasNotch: true, storage: flags)
  c.start()
  c.perform(.claude(.found(version: "2.1.330", minOk: true)))
  return c
}

extension HubAddFolderTests {
  @Test func connectStawiaZnacznikGestuTylkoPoKliknieciuAUndoGoZdejmuje() async throws {
    let log = LinkLog(), flags = Mem()
    let saved = await MainActor.run { ConnectController.sources }
    defer { Task { @MainActor in ConnectController.sources = saved } }
    let c = await MainActor.run { controller(log, flags) }
    #expect(await waitFor { !c.flow.previewing && !c.flow.linkPreviewing })
    // Podgląd: plik hooków i polecenie (atrapa bez notki); niczego nie zapisano, znacznika brak.
    #expect(await MainActor.run { c.flow.preview?.files.map(\.target) } == ["claude", "command"])
    #expect(log.all == ["link-preview"])
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    await MainActor.run { c.perform(.connect) }
    #expect(await waitFor { c.flow.linked })
    #expect(log.all == ["link-preview", "link-install"])
    #expect(AgentSwitch(storage: flags).installedByGesture)
    // Undo: znacznik zdjęty przy kliknięciu, potem polecenie i notka, na końcu hooki.
    await MainActor.run { c.perform(.undo) }
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    #expect(await waitFor { c.flow.phase == .rows })
    let calls = log.all
    let a = try #require(calls.firstIndex(of: "link-uninstall-preview")), b = try #require(calls.firstIndex(of: "link-uninstall"))
    #expect(a < b)
    await MainActor.run { c.stop() }
  }

  @Test func polecenieZTerminalaNieStawiaZnacznikaANieudanyZapisTez() async throws {
    let log = LinkLog(), flags = Mem()
    log.installedBefore = true                       // `dockd agent-link install` uruchomione wcześniej z Terminala
    let saved = await MainActor.run { ConnectController.sources }
    defer { Task { @MainActor in ConnectController.sources = saved } }
    let c = await MainActor.run { controller(log, flags) }
    #expect(await waitFor { !c.flow.previewing && !c.flow.linkPreviewing })
    await MainActor.run { c.showAgentLink() }
    #expect(await waitFor { c.flow.linkOnly && !c.flow.linkPreviewing })
    // Bez znacznika gestu ekran prosi o „Set up”, nie pokazuje Undo.
    #expect(await MainActor.run { c.screen.primary } == ConnectButton("Set up", .connect))
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    log.failInstall = true
    await MainActor.run { c.perform(.connect) }
    #expect(await waitFor { if case .failed = c.flow.phase { return true }; return false })
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    #expect(await MainActor.run { c.screen.primary } == ConnectButton("Try again", .connect))
    log.failInstall = false
    await MainActor.run { c.perform(.connect) }
    #expect(await waitFor { c.flow.linked })
    #expect(AgentSwitch(storage: flags).installedByGesture)
    await MainActor.run { c.stop() }
  }
}

extension HubAddFolderTests {
  /// Drugi zapis nie wyszedł: główny przycisk „Next: set up with Claude” zostaje i kliknięty prowadzi do kroku 3.
  @Test func porazkaDrugiegoZapisuZostawiaPrzyciskDalej() async throws {
    let log = LinkLog(), flags = Mem()
    log.failInstall = true
    let saved = await MainActor.run { ConnectController.sources }
    defer { Task { @MainActor in ConnectController.sources = saved } }
    // Usługa mówi, że Claude Code jest na Macu (plik wzorcowy `/api/health`): ekran po podłączeniu prowadzi do kroku 3.
    let health = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../../core/packages/daemon/src/hooks/fixtures/api-health.json").standardized)
    let c = await MainActor.run { () -> ConnectController in
      let c = controller(log, flags)
      var cs = ConnectController.sources
      cs.get = { _, path, done in
        DispatchQueue.main.async { done(path == "/api/health" ? .response(status: 200, body: health) : .response(status: 404, body: Data())) }
      }
      ConnectController.sources = cs
      return c
    }
    let next = Box()
    await MainActor.run { c.meetGuide = { next.n += 1 } }
    #expect(await waitFor { !c.flow.previewing && !c.flow.linkPreviewing })
    await MainActor.run { c.perform(.connect) }
    #expect(await waitFor { c.flow.phase == .connected && !c.flow.linking && c.flow.problem != nil
      && c.screen.primary?.event == .meetGuide })
    let primary = try #require(await MainActor.run { c.screen.primary })
    #expect(primary.label == "Next: set up with Claude" && primary.enabled)
    #expect(await MainActor.run { c.screen.quietLink } == ConnectLink("Try again", .connect))
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    await MainActor.run { c.perform(primary.event) }
    #expect(next.n == 1)
    #expect(FirstRun.connectDone(storage: flags))
    await MainActor.run { c.stop() }
  }

  /// Okno zamknięte (kontroler zwolniony) przed końcem zapisu polecenia i notki: udany wynik i tak stawia znacznik
  /// gestu; nieudany — nie.
  @Test func wynikZapisuPoZwolnieniuKontroleraNiePrzepada() async throws {
    for fail in [false, true] {
      let log = LinkLog(), flags = Mem()
      let hold = DispatchSemaphore(value: 0)
      log.hold = hold
      log.failInstall = fail
      let saved = await MainActor.run { ConnectController.sources }
      let holder = Box()
      await MainActor.run { holder.c = controller(log, flags); holder.weakC = holder.c }
      #expect(await waitFor { holder.c.map { !$0.flow.previewing && !$0.flow.linkPreviewing } ?? false })
      await MainActor.run { holder.c?.perform(.connect) }
      #expect(await waitFor { log.all.contains("link-install") })
      await MainActor.run { holder.c?.stop(); holder.c = nil }
      #expect(await waitFor { holder.weakC == nil }, "kontroler zwolniony przed wynikiem")
      hold.signal()
      if fail {
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!AgentSwitch(storage: flags).installedByGesture)
      } else {
        #expect(await waitFor { AgentSwitch(storage: flags).installedByGesture })
      }
      await MainActor.run { ConnectController.sources = saved }
    }
  }

  /// Odmowa polecenia na ekranie Connect: klik w „Show changes” przy cichym zdaniu otwiera podgląd zmian (to samo, co
  /// zapisze Connect) i nie wysyła żadnego zdarzenia do automatu, więc niczego nie zapisuje.
  @Test func showChangesPrzyOdmowieOtwieraPodglad() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    _ = f.handle(.previewOutput(.success(HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0, expect: sha,
      files: [HooksFile(target: "claude", path: "/tmp/atrapa/settings.json", status: .change, diff: "+ hooks",
                        changes: HooksFileChanges(added: ["x"]))], summary: ""))))
    _ = f.handle(link: .previewOutput(.success(HooksDocument(command: .install, dryRun: true, result: .refused, exitCode: 2,
      error: DaemonCLIErrorInfo(kind: "refusal", code: "foreign-file", path: NSHomeDirectory() + "/.local/bin/modularos"),
      summary: ""))))
    let s = ConnectScreen.make(f)
    let l = s.quietLink
    #expect(s.quiet?.contains("can't be added") == true)
    #expect(l?.label == "Show changes" && l?.event == nil)
    #expect(l.map(ConnectView.press) == .view, "klik tylko pokazuje arkusz")
    #expect(s.diff == "+ hooks")
  }

  /// Odświeżenie ścieżki aplikacji przy starcie: tylko po instalacji gestem i nie z kopii App Translocation.
  @Test func odswiezeniePolecenianTylkoPoGescieIBezTranslokacji() {
    #expect(AgentLinkRefresh.shouldRun(installedByGesture: true, appPath: "/Applications/moduleONE.app"))
    #expect(!AgentLinkRefresh.shouldRun(installedByGesture: false, appPath: "/Applications/moduleONE.app"))
    #expect(!AgentLinkRefresh.shouldRun(installedByGesture: true,
                                        appPath: "/private/var/folders/xy/T/AppTranslocation/0A1B/d/moduleONE.app"))
  }
}
