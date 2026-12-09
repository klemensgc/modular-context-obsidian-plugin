// Okno dawnych promptów otwarte na prośbę agenta (`modularos show past-prompts`), w prawdziwym oknie „Get started”
// (`HubWindow(classic:)`) z prawdziwym kontrolerem i atrapą usługi w pamięci. Przyciski naciska prawdziwe zdarzenie myszy
// (wciśnięcie i puszczenie w środku przycisku, położenie z obrazu, który okno rysuje):
//   · „Not now”: ekran zostaje z jednym zdaniem potwierdzenia i „Done”, bez cichego skoku do listy; krok pominięty,
//     zdanie o prośbie agenta zdjęte, `learn-read` nigdy nie pada; „Done” wraca do listy z rozwiniętym „More”, a wiersz
//     zgody pokazuje „Skipped”;
//   · „Allow and read”: postęp odczytu, potem wynik; przed kliknięciem usługa dostaje wyłącznie liczenie (`learn-preview`);
//     po powrocie do listy wiersz zgody pokazuje „Read …” w rozwiniętym „More”;
//   · świeża instalacja, w której jedyną historią jest rozmowa przewodnika (usługa odpowiada `empty`): jedno zdanie,
//     żadnego przycisku zgody, żadnego zdania o prośbie agenta.
// Okno przezroczyste (`TestRun`), nic na porty usługi, nic w katalogu domowym. W zestawie `HubAddFolderTests`
// (podmienia statyczne `HubController.sources`).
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

/// Usługa w pamięci: podgląd z jednym plikiem i jednym projektem (albo pusty), odczyt przechodzi reading → read.
private final class Svc: DaemonPoster, @unchecked Sendable {
  private let lock = NSLock()
  private var opsList: [String] = []
  var empty = false
  var learn: [String: Any] = ["phase": "idle", "consented": false]
  var ops: [String] { lock.lock(); defer { lock.unlock() }; return opsList }

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let op = b["op"] as? String ?? ""
    lock.lock(); opsList.append(op); lock.unlock()
    if op == "learn-read" { learn = ["phase": "reading", "consented": true, "reading": ["done": 1, "total": 3]] }
    var out: [String: Any] = ["ok": true, "learn": learn, "claude": ["available": true]]
    if op == "learn-preview" {
      out["empty"] = empty
      out["sources"] = empty ? [["id": "claude", "path": "/tmp/atrapa", "files": 0, "bytes": 0]]
        : [["id": "claude", "path": "/tmp/atrapa", "files": 1, "bytes": 2048]]
      out["oldest"] = "2026-10-01T00:00:00Z"
      out["projects"] = empty ? [] : [["name": "landing", "path": "/tmp/atrapa/landing", "count": 4]]
    }
    let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
    DispatchQueue.main.async { completion(.response(status: path == OnboardingClient.path ? 200 : 404, body: data)) }
  }
}

private final class Asked: @unchecked Sendable {
  var request: AgentShowRequest? = AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude)
  var cleared: [String] = []
}

@MainActor private func controller(_ svc: Svc, _ asked: Asked, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in svc }
  s.get = { _, path, done in
    let r: LocalHTTPResult = path == "/api/health" ? .response(status: 200, body: Data("{\"ok\":true}".utf8))
      : .response(status: 404, body: Data())
    DispatchQueue.main.async { done(r) }
  }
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
  s.service = { _ in .running }
  s.startService = {}
  s.openSetUp = {}
  s.quitCopy = {}
  s.claudeInstalled = { true }
  s.notchReady = { true }
  s.openPlusExample = { _ in }
  s.openGuide = { _ in }
  s.home = { "/tmp/atrapa-home-" + UUID().uuidString }
  s.showRequest = { $0 == asked.request?.screen ? asked.request : nil }
  s.clearShowRequest = { id in asked.cleared.append(id); if id == asked.request?.screen { asked.request = nil } }
  HubController.sources = s
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  return c
}

private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

@MainActor private func settle(_ w: NSWindow) {
  for _ in 0..<6 { w.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
}

/// Przyciski stopki ekranu kroku (od lewej: główny, potem drugorzędne) odczytane z obrazu okna: stopka stoi przy dolnej
/// krawędzi, przyciski to długie poziome odcinki koloru innego niż tło (wypełnienie albo górna krawędź obrysu).
/// Drzewo dostępności SwiftUI w procesie testów jest puste, więc położenie bierzemy z tego, co okno naprawdę rysuje.
@MainActor private func footerButtons(_ w: NSWindow) -> [NSRect] {
  settle(w)
  guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return [] }
  v.cacheDisplay(in: v.bounds, to: rep)
  let scale = CGFloat(rep.pixelsWide) / v.bounds.width
  func lum(_ x: Int, _ y: Int) -> CGFloat {
    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
    return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
  }
  // Wiersze z największą liczbą odcinków: górna i dolna krawędź przycisków (wnętrze obrysu rozbija się na litery).
  var rows: [(runs: [ClosedRange<Int>], y: CGFloat)] = []
  for yPt in stride(from: CGFloat(12), through: 90, by: 0.5) {
    let py = rep.pixelsHigh - 1 - Int(yPt * scale)
    guard py >= 0, py < rep.pixelsHigh else { continue }
    let bg = lum(Int(8 * scale), py)
    var runs: [ClosedRange<Int>] = [], from: Int?
    for px in 0..<rep.pixelsWide {
      let on = abs(lum(px, py) - bg) > 0.08
      if on, from == nil { from = px }
      if !on, let f = from { if CGFloat(px - f) / scale >= 40 { runs.append(f...(px - 1)) }; from = nil }
    }
    rows.append((runs, yPt))
  }
  let most = rows.map(\.runs.count).max() ?? 0
  let band = rows.filter { $0.runs.count == most && most > 0 }
  guard let lo = band.map(\.y).min(), let hi = band.map(\.y).max(), let first = band.first else { return [] }
  return first.runs.map { r in NSRect(x: CGFloat(r.lowerBound) / scale, y: lo, width: CGFloat(r.count) / scale, height: hi - lo) }
}

/// Prawdziwe kliknięcie myszą (wciśnięcie i puszczenie) w środek prostokąta w układzie okna.
@MainActor private func click(_ w: NSWindow, at r: NSRect) {
  let p = NSPoint(x: r.midX, y: r.midY)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                     pressure: type == .leftMouseDown ? 1 : 0) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
  }
  settle(w)
}

/// Klik w `index`-ty przycisk stopki; zwraca naciśnięcia widoku, które wywołał (pusta lista = nic nie trafiło).
@MainActor private func clickFooter(_ w: NSWindow, _ index: Int) -> [GetStartedPress] {
  let b = footerButtons(w)
  guard index < b.count else { return [] }
  var got: [GetStartedPress] = []
  HubClassicRoot.pressed = { got.append($0) }
  defer { HubClassicRoot.pressed = nil }
  click(w, at: b[index])
  return got
}

@MainActor private func learnRow(_ c: HubController) -> FirstLaunchRow? { c.first.more.first { $0.id == HubStepID.learn.rawValue } }

/// Okno na kroku Learn otwarte tak jak przez `modularos show past-prompts` (`HubWindow.show(.learn)` → `show(.learn)`).
@MainActor private func openAsked(_ svc: Svc, _ asked: Asked, _ flags: Mem) -> (HubController, HubWindow) {
  HowItWorksSeen.mark(flags)
  let c = controller(svc, asked, flags)
  let hw = HubWindow(classic: c)
  hw.window.stageKeyAndFront()
  c.show(.learn)
  return (c, hw)
}

@MainActor private func close(_ hw: HubWindow) {
  hw.window.close()
  HubController.sources = HubController.Sources()
}

extension HubAddFolderTests {
  /// „Not now” klikiem w oknie otwartym przez agenta: potwierdzenie z „Done” zamiast cichego skoku do listy. Pada po
  /// powrocie do `[.skip, .next]` dla prośby agenta albo gdy cokolwiek przed kliknięciem prosi usługę o odczyt.
  @Test func notNowKlikiemZostajeZPotwierdzeniem() async throws {
    let svc = Svc(), asked = Asked(), flags = Mem()
    let (c, hw) = await MainActor.run { openAsked(svc, asked, flags) }
    #expect(await waitFor { c.model.screen?.primary?.action == .allowRead && c.model.screen?.primary?.enabled == true })
    let consent = try #require(await MainActor.run { c.model.screen })
    let sentence = try #require(asked.request?.sentence)
    #expect(consent.blocks.first == .notice(sentence, .none), "\(consent.allText)")
    #expect(consent.allText.contains { $0.contains("1 session file · ") }, "\(consent.allText)")
    #expect(consent.allText.contains { $0.hasSuffix("to today · 1 project") }, "\(consent.allText)")
    #expect(!svc.ops.contains("learn-read"), "odczyt przed kliknięciem")
    #expect(consent.allText.contains(HubCopy.nextIfValue) && !consent.allText.contains { $0.contains(HubCopy.nextIfGuide) },
            "trwająca rozmowa nie dostanie promptów: bez tej obietnicy")

    // Stopka: „Allow and read” (0), „Not now” (1).
    #expect(await MainActor.run { footerButtons(hw.window).count } == 2)
    #expect(await MainActor.run { clickFooter(hw.window, 1) } == [.hub(.notNow)], "klik nie trafił w Not now")
    #expect(await waitFor { c.model.screen?.blocks.contains(.notice(HubCopy.learnSkippedConfirm, .empty)) == true })
    let confirm = try #require(await MainActor.run { c.model.screen })
    #expect(await MainActor.run { !c.listShown && c.model.selected == .learn }, "okno nie skoczyło do listy")
    #expect(confirm.primary == HubButton(HubCopy.done, .next) && confirm.secondary.isEmpty && confirm.links.isEmpty,
            "\(confirm.allText)")
    #expect(!confirm.allText.contains { $0.contains("Claude asked") }, "zdanie o prośbie zostało po decyzji")
    #expect(asked.cleared.contains(LearnScreen.agentScreen))
    #expect(HubFlags.load(flags).skipped.contains(.learn), "„Not now” zapisuje pominięcie (odmowa 7 dni w AppShow)")
    #expect(!svc.ops.contains("learn-read"), "„Not now” nie czyta")

    #expect(await MainActor.run { footerButtons(hw.window).count } == 1)
    #expect(await MainActor.run { clickFooter(hw.window, 0) } == [.hub(.next)], "klik nie trafił w Done")
    #expect(await waitFor { c.listShown && c.first.moreOpen })
    #expect(await MainActor.run { learnRow(c)?.mark == .skipped && learnRow(c)?.text == HubCopy.learnSkippedRow },
            "wiersz zgody widoczny ze stanem Skipped")
    #expect(!svc.ops.contains("learn-read"))
    await MainActor.run { close(hw) }
  }

  /// „Allow and read” klikiem w oknie otwartym przez agenta: postęp, potem wynik; po powrocie wiersz „Read …” widoczny.
  @Test func allowAndReadKlikiemPokazujePostepIWynik() async throws {
    let svc = Svc(), asked = Asked(), flags = Mem()
    let (c, hw) = await MainActor.run { openAsked(svc, asked, flags) }
    #expect(await waitFor { c.model.screen?.primary?.action == .allowRead && c.model.screen?.primary?.enabled == true })
    #expect(svc.ops.filter { $0 != "status" && $0 != "learn-preview" }.isEmpty, "przed kliknięciem tylko liczenie: \(svc.ops)")

    #expect(await MainActor.run { clickFooter(hw.window, 0) } == [.hub(.allowRead)], "klik nie trafił w Allow and read")
    #expect(await waitFor { svc.ops.contains("learn-read") })
    #expect(await waitFor { c.model.screen?.blocks.contains { if case .progress = $0 { return true }; return false } == true })
    #expect(await MainActor.run { c.model.screen?.title == HubCopy.readingTitle && !c.listShown })
    #expect(asked.cleared.contains(LearnScreen.agentScreen))

    svc.learn = ["phase": "read", "consented": true,
                 "collection": ["prompts": 1, "projects": 1, "from": "2026-10-01T00:00:00Z", "to": "2026-11-01T00:00:00Z"]]
    await MainActor.run { c.poll() }
    #expect(await waitFor { c.model.screen?.title == HubCopy.readTitle })
    let read = try #require(await MainActor.run { c.model.screen })
    #expect(read.lead?.contains("1 from 1 project,") == true, "\(read.lead ?? "-")")

    await MainActor.run { c.perform(.showList) }
    #expect(await waitFor { c.listShown && c.first.moreOpen })
    let rowText = await MainActor.run { learnRow(c)?.text ?? "-" }
    #expect(rowText == HubCopy.learnRead(1) && rowText.contains("1 past prompt "), "\(rowText)")
    await MainActor.run { close(hw) }
  }

  /// Jedyną historią jest rozmowa przewodnika: usługa liczy zero plików (`empty`), ekran mówi to jednym zdaniem, bez
  /// przycisku zgody i bez zdania o prośbie agenta.
  @Test func samaRozmowaPrzewodnikaBezZgody() async throws {
    let svc = Svc(), asked = Asked(), flags = Mem()
    svc.empty = true
    let (c, hw) = await MainActor.run { openAsked(svc, asked, flags) }
    #expect(await waitFor { c.model.screen?.blocks.contains(.notice(HubCopy.nothingToRead, .empty)) == true })
    let s = try #require(await MainActor.run { c.model.screen })
    let buttons = ([s.primary].compactMap { $0 } + s.secondary + s.links).map(\.action)
    #expect(!buttons.contains(.allowRead), "\(s.allText)")
    #expect(!s.allText.contains { $0.contains("Claude asked") || $0.contains("session file") || $0.contains("project") },
            "\(s.allText)")
    let drawn = await MainActor.run { footerButtons(hw.window).count }
    #expect(drawn == 2, "stopka: Continue i Check again, bez Allow and read: \(drawn)")
    #expect(!svc.ops.contains("learn-read"))
    await MainActor.run { close(hw) }
  }
}
