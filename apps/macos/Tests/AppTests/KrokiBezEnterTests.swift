// Okno „Get started”, twarda linia: zgodę i każdą zmianę na Macu uruchamia wyłącznie kliknięcie. (1) czysta funkcja
// decyzji `GetStartedKeys`: każdy przycisk zgody albo zmiany (Allow and read, Connect, przełącznik Codexa, Install
// Claude Code, Undo, Start, Install, Invite…) nie bierze fokusu klawiatury, przyciski nawigacji tak; (2) źródła widoków
// okna: zero `defaultAction`, jedyny skrót to `cancelAction` przy przyciskach bez zmiany, każdy przycisk i przełącznik
// przechodzi przez `getStartedKeys`; (3) prawdziwe okno `HubWindow(classic:)` z prawdziwym kontrolerem i atrapami
// źródeł (usługa w pamięci, CLI hooków, Terminal, instalatory, pomocnik): na liście, w każdym stanie Connect, na Learn,
// Review, This Mac, What's new, Obsidian i Tailscale Enter, Enter z klawiatury numerycznej, spacja, ⌘Enter i Tab+spacja
// nie dają żadnej akcji (licznik akcji widoku pusty, brak `learn-read`, brak zapisu hooków, brak Terminala, brak startu
// usługi). Okno przezroczyste (`TestRun`), nic na porty usługi, nic w katalogu domowym. W zestawie
// `HubAddFolderTests` (podmienia statyczne `HubController.sources` i `ConnectController.sources`).
import AppKit
import Combine
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()

private func source(_ rel: String) throws -> String {
  try String(contentsOf: root.appendingPathComponent("Sources/" + rel), encoding: .utf8)
}

/// Kod bez komentarzy (słowa w komentarzach nie są kodem).
private func code(_ text: String) -> String {
  text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined(separator: "\n")
}

/// Widoki okna „Get started” z przyciskami (przewodnik i pokaz sprawdzane osobno, bez zmiany ich plików).
private let windowViews = ["moduleONE/Hub/HubClassicParts.swift", "moduleONE/Hub/HubClassicView.swift",
                           "moduleONE/Hub/FirstLaunchListView.swift", "moduleONE/Onboarding/ConnectView.swift"]

// MARK: - atrapy

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Wszystko, co mogłoby coś zmienić na Macu albo wyjść poza okno.
private final class Touches: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  func hit(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
  var log: [String] { lock.lock(); defer { lock.unlock() }; return items }
  func clear() { lock.lock(); items.removeAll(); lock.unlock() }
}

/// Usługa w pamięci: `/api/onboarding` odpowiada stanem Learn i podglądem z dwoma plikami promptów.
private final class Service: DaemonPoster, @unchecked Sendable {
  let t: Touches
  var learn: [String: Any] = ["phase": "idle", "consented": false]
  init(_ t: Touches) { self.t = t }

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let op = b["op"] as? String ?? ""
    t.hit("op " + op)
    var out: [String: Any] = ["ok": true, "learn": learn, "claude": ["available": true]]
    if op == "learn-preview" {
      out["empty"] = false
      out["sources"] = [["id": "claude", "path": "/tmp/atrapa", "files": 2, "bytes": 2048]]
      out["projects"] = [["name": "atrapa", "path": "/tmp/atrapa", "count": 2]]
    }
    let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
    DispatchQueue.main.async { completion(.response(status: path == OnboardingClient.path ? 200 : 404, body: data)) }
  }
}

private func hooksDoc(_ call: HooksCall) -> HooksDocument {
  let dry: Bool
  let result: HooksResult
  switch call {
  case let .install(d, _, _): dry = d; result = d ? .preview : .installed
  case let .uninstall(d, _): dry = d; result = d ? .preview : .uninstalled
  default: dry = true; result = .ok
  }
  let file = HooksFile(target: "claude", path: "/tmp/atrapa/settings.json", status: .change, diff: "+ hook",
                       changes: HooksFileChanges(added: ["x"]))
  return HooksDocument(command: .install, dryRun: dry, result: result, exitCode: 0, expect: String(repeating: "a", count: 64),
                       files: [file], error: nil, summary: "", backups: [])
}

/// Kontroler okna z atrapami wszystkich źródeł; ConnectController z atrapą CLI hooków i Terminala.
@MainActor private func controller(_ t: Touches, _ svc: Service, _ flags: Mem, codex: Bool) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in svc }
  s.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  s.remoteOn = { false }
  s.secretsOn = { t.hit("secrets"); return false }
  s.pluginOn = { _ in true }
  s.installer = { id in t.hit("installer " + id.rawValue); return nil }
  s.hooks = { .missing }
  s.noticeNeeded = { false }
  s.acknowledgeNotice = {}
  s.chooseItem = { t.hit("choose"); return nil }
  s.obsidianOn = { false }
  s.obsidianVault = { "/tmp/atrapa-vault" }
  s.loadObsidianVault = {}
  s.obsidianVaultChecking = { false }
  s.observeSetup = { _ in UUID() }
  s.unobserveSetup = { _ in }
  s.obsidianFound = { true }
  s.tailscale = { .none }
  s.openPlugins = { t.hit("plugins") }
  s.openURL = { _ in t.hit("url") }
  s.openTailscale = { t.hit("open tailscale") }
  s.service = { _ in .waitsForStart }
  s.startService = { t.hit("start service") }
  s.openSetUp = { t.hit("set up") }
  s.quitCopy = { t.hit("quit") }
  s.claudeInstalled = { true }
  s.notchReady = { true }
  s.openPlusExample = { _ in t.hit("plus") }
  s.openGuide = { _ in t.hit("guide field") }
  s.home = { "/tmp/atrapa-home-" + UUID().uuidString }
  HubController.sources = s
  var cs = ConnectController.Sources()
  cs.cli = { { call in
    if case let .install(dry, _, _) = call { t.hit(dry ? "hooks preview" : "hooks write") }
    if case let .uninstall(dry, _) = call { t.hit(dry ? "hooks undo preview" : "hooks undo") }
    return .success(hooksDoc(call))
  } }
  cs.recheck = {}
  cs.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  cs.codexDir = { codex }
  cs.detectCodex = { done in done(codex) }
  cs.terminal = { _, _, done in t.hit("terminal"); done(false) }
  cs.showTour = { t.hit("old guide") }
  cs.copy = { _ in }
  ConnectController.sources = cs
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.presentDelete = { _, _ in t.hit("delete sheet") }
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

@MainActor private func send(_ w: NSWindow, _ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) {
  guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: w.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
  _ = w.performKeyEquivalent(with: e)
  w.sendEvent(e)
  RunLoop.current.run(until: Date().addingTimeInterval(0.03))
}

/// Enter, Enter z klawiatury numerycznej, spacja, ⌘Enter (obie klawiatury).
@MainActor private func plainKeys(_ w: NSWindow) {
  for (chars, code, mods) in [("\r", UInt16(36), NSEvent.ModifierFlags()), ("\u{3}", 76, []), (" ", 49, []),
                              ("\r", 36, [.command]), ("\u{3}", 76, [.command]), ("\r", 36, [])] {
    send(w, chars, code, mods)
  }
}

/// Tab (kilka razy), po każdym spacja i Enter.
@MainActor private func tabKeys(_ w: NSWindow) {
  for _ in 0..<6 {
    send(w, "\t", 48, [])
    send(w, " ", 49, [])
    send(w, "\r", 36, [])
  }
}

/// Skutki poza oknem, których klawisz nie może wywołać (podgląd hooków i odczyty usługi nie są zmianą).
private let forbidden = ["start service", "hooks write", "hooks undo", "terminal", "op learn-read", "op learn-delete",
                         "op learn-stop", "delete sheet", "installer obsidian", "installer tailscale", "url",
                         "open tailscale", "set up", "quit", "plus", "guide field", "choose"]

extension HubAddFolderTests {
  /// Prawdziwe okno „Get started”: na każdym ekranie z przyciskiem zgody albo zmiany na Macu klawisze nie dają żadnej
  /// akcji. Pada po przywróceniu `.keyboardShortcut(.defaultAction)` na stopce ekranu kroku (Learn) albo Connect.
  @Test func klawiszeNieWyrazajaZgodyAniZmianyWOknieGetStarted() async throws {
    let t = Touches(), flags = Mem()
    let svc = Service(t)
    HowItWorksSeen.mark(flags)
    let savedConnect = ConnectController.sources
    var pressed: [GetStartedPress] = []
    let (c, hw) = await MainActor.run { () -> (HubController, HubWindow) in
      let c = controller(t, svc, flags, codex: false)
      HubClassicRoot.pressed = { pressed.append($0) }
      let hw = HubWindow(classic: c)
      hw.window.stageKeyAndFront()
      return (c, hw)
    }

    /// Klawisze na bieżącym ekranie: bez przycisku domyślnego, bez żadnej akcji widoku i bez skutku poza oknem.
    func check(_ name: String, tab: Bool = true) async {
      await MainActor.run {
        settle(hw.window)
        #expect(hw.window.defaultButtonCell == nil, "\(name): przycisk domyślny okna")
        t.clear(); pressed.removeAll()
        plainKeys(hw.window)
        #expect(pressed.isEmpty, "\(name): Enter / spacja / ⌘Enter → \(pressed)")
        if tab {
          tabKeys(hw.window)
          #expect(pressed.filter(GetStartedKeys.changesMac).isEmpty, "\(name): Tab+spacja → \(pressed)")
        }
      }
      try? await Task.sleep(nanoseconds: 200_000_000)
      let hits = t.log.filter { forbidden.contains($0) }
      #expect(hits.isEmpty, "\(name): \(hits)")
    }

    // Lista: krok 1 „Start” (uruchamia usługę), sekcja „More” z „Install” Obsidiana i Tailscale, „Invite”.
    await MainActor.run { c.show(nil); c.performFirst(.toggleMore) }
    #expect(await waitFor { c.listShown && c.first.steps.first?.button?.action == .startService })
    #expect(await MainActor.run { c.first.more.contains { $0.button?.action == .hub(.installTailscale) } })
    await check("lista")
    #expect(await MainActor.run { c.listShown && c.tour == nil }, "klawisze nie zmieniły ekranu listy")

    // Connect bez Claude Code i bez Codexa: „Install Claude Code” (Terminal) jako przycisk główny.
    await MainActor.run {
      c.perform(.goTo(.connect))
      c.connect.perform(.claude(.missing))
      c.connect.perform(.daemon(running: true))
    }
    #expect(await waitFor { c.connect.screen.primary?.event == .installClaude })
    await check("Connect: Install Claude Code")

    // Connect z Codexem: „Connect” (zapis hooków) główny, „Install Claude Code” obok, przełącznik Codexa.
    await MainActor.run { c.connect.perform(.codexDetected(true)) }
    #expect(await waitFor {
      c.connect.screen.primary?.event == .connect && c.connect.screen.primary?.enabled == true
        && c.connect.screen.secondary?.event == .installClaude && c.connect.screen.codex != nil
    })
    await check("Connect: Codex i Install Claude Code")

    // Connect z Claude Code: „Connect” główny i włączony.
    await MainActor.run { c.connect.perform(.claude(.found(version: "2.1.0", minOk: true))) }
    #expect(await waitFor { c.connect.screen.primary?.event == .connect && c.connect.screen.primary?.enabled == true })
    await check("Connect: Connect")
    #expect(await MainActor.run { c.connect.flow.phase == .rows }, "klawisze nie zapisały hooków")

    // Connect po zapisie (kliknięcie przez kontroler): „Undo” w odnośnikach.
    await MainActor.run { c.connectPerform(.connect) }
    #expect(await waitFor { c.connect.screen.links.contains { $0.event == .undo } })
    await check("Connect: podłączony (Undo)")

    // Learn: zgoda na odczyt dawnych promptów („Allow and read”).
    await MainActor.run { c.perform(.goTo(.learn)) }
    #expect(await waitFor { c.model.screen?.primary?.action == .allowRead && c.model.screen?.primary?.enabled == true })
    await check("Learn: Allow and read")
    #expect(!t.log.contains("op learn-read"))

    // This Mac: Restart, Undo (hooki), Uninstall, Check for updates.
    await MainActor.run { c.perform(.goTo(.thisMac)) }
    #expect(await waitFor { c.model.selected == .thisMac && c.model.screen != nil })
    await check("This Mac")

    // What's new, Obsidian, Tailscale.
    for step in [HubStepID.whatsNew, .obsidian, .tailscale] {
      await MainActor.run { c.perform(.goTo(step)) }
      #expect(await waitFor { c.model.selected == step && c.model.screen != nil })
      await check(step.rawValue)
    }

    // Review z notatkami: „Delete everything…” i „Open your vault”.
    svc.learn = ["phase": "learned", "consented": true, "learned": ["prompts": 12, "projects": 2, "seen": true]]
    await MainActor.run { c.perform(.goTo(.review)); c.poll() }
    #expect(await waitFor { c.model.screen?.links.contains { $0.action == .deleteAll } == true })
    await check("Review")

    // Sprzątanie: okno, licznik i źródła.
    await MainActor.run {
      HubClassicRoot.pressed = nil
      hw.window.close()
      ConnectController.sources = savedConnect
      HubController.sources = HubController.Sources()
    }
  }

  /// Okno klasyczne nie jest kolumną z klawiaturą okna (`HubPanel`): reguła „świeże ⌘↵” z `HubKeys` jest w nim martwa.
  @Test func oknoKlasyczneBezKlawiaturyKolumny() async throws {
    let t = Touches(), flags = Mem()
    let svc = Service(t)
    await MainActor.run {
      let c = controller(t, svc, flags, codex: false)
      let hw = HubWindow(classic: c)
      #expect(hw.host == nil)
      #expect(!(hw.window is HubPanel))
      hw.window.close()
      HubController.sources = HubController.Sources()
    }
  }
}

// MARK: - funkcja decyzji i źródła

@Suite struct KrokiBezEnterTests {
  /// Każdy przycisk zgody albo zmiany na Macu w oknie: wyłącznie kliknięcie. Pada po dopuszczeniu fokusu któremuś.
  @Test func przyciskiZgodyIZmianyBezFokusu() {
    let changing: [GetStartedPress] = [
      .hub(.allowRead), .hub(.continueReading), .hub(.learnStart), .hub(.build), .hub(.deleteAll), .hub(.deleteRead),
      .hub(.toggleProject("/p")), .hub(.chooseScope(.all)), .hub(.allProjectsOff),
      .hub(.openTerminal), .hub(.openNotesTerminal), .hub(.installClaude), .hub(.installObsidian),
      .hub(.installTailscale), .hub(.cancelInstall(.obsidian)), .hub(.downloadPage(.tailscale)), .hub(.openTailscale),
      .hub(.restartService), .hub(.restartApp), .hub(.undoHooks), .hub(.uninstall), .hub(.checkUpdates),
      .hub(.chooseObsidianVault), .hub(.addToObsidian), .hub(.startVaultFromMaterial), .hub(.toggleAdvisor("a", true)),
      .hub(.addFolder), .hub(.stop), .hub(.tryAgain), .hub(.checkAgain),
      .connect(.connect), .connect(.toggleCodex(true)), .connect(.toggleCodex(false)), .connect(.installClaude),
      .connect(.startSession), .connect(.startCodexSession), .connect(.undo), .connect(.openSetup),
      .first(.startService), .first(.quitCopy), .first(.hub(.installObsidian)), .first(.hub(.installTailscale)),
      .first(.hub(.openTailscale)), .invite, .onb(.openStatus),
    ]
    for p in changing {
      #expect(GetStartedKeys.changesMac(p) && !GetStartedKeys.takesKeyboardFocus(p), "\(p)")
    }
    let navigation: [GetStartedPress] = [
      .hub(.next), .hub(.notNow), .hub(.skip), .hub(.doneForNow), .hub(.showList), .hub(.goTo(.learn)), .hub(.gotIt),
      .hub(.skipItem(.obsidian)), .hub(.close), .hub(.openProjects), .hub(.projectsDone),
      .connect(.notNow), .connect(.done), .connect(.continueSetup), .connect(.tour), .connect(.meetGuide),
      .connect(.backToStart), .first(.connect), .first(.toggleMore), .first(.howItWorks), .first(.showTailscale),
      .onb(.copy("x")), .onb(.showChanges), .view,
    ]
    for p in navigation {
      #expect(!GetStartedKeys.changesMac(p) && GetStartedKeys.takesKeyboardFocus(p), "\(p)")
    }
  }

  /// Każdy przycisk prawdziwych ekranów Learn i Connect, który wyraża zgodę albo pisze, jest bez fokusu.
  @Test func ekranyLearnIConnectPrzyciskiZgodyBezFokusu() {
    var f = LearnFlow()
    _ = f.handle(.opened)
    _ = f.handle(.preview(LearnPreview(sources: [.init(id: "claude", path: "/p", files: 2, bytes: 10)])))
    let learn = LearnScreen.make(f)
    #expect(learn.primary?.action == .allowRead)
    if let p = learn.primary { #expect(!GetStartedKeys.takesKeyboardFocus(.hub(p.action))) }
    var flow = ConnectFlow(hasNotch: true, codexFound: true, codexChoice: true)
    _ = flow.handle(.claude(.missing))
    let s = ConnectScreen.make(flow, serviceWaits: false)
    #expect(s.primary?.event == .connect && s.secondary?.event == .installClaude)
    for b in [s.primary, s.secondary].compactMap({ $0 }) { #expect(!GetStartedKeys.takesKeyboardFocus(.connect(b.event))) }
  }

  /// Źródła widoków okna: żadnej roli domyślnej, jedyny skrót to `cancelAction` (przyciski bez zmiany), a każdy przycisk
  /// i przełącznik przechodzi przez `getStartedKeys`. Pada po przywróceniu `.keyboardShortcut(.defaultAction)` na stopce
  /// Learn albo Connect, po dodaniu skrótu do dowolnego przycisku albo po nowym przycisku bez ochrony.
  @Test func zrodlaOknaBezRoliDomyslnej() throws {
    for f in windowViews {
      let c = code(try source(f))
      #expect(!c.contains("defaultAction"), "\(f): defaultAction")
      #expect(!c.contains(".return"), "\(f): skrót Return")
      let shortcuts = c.components(separatedBy: ".keyboardShortcut(").count - 1
      let cancels = c.components(separatedBy: ".keyboardShortcut(.cancelAction)").count - 1
      #expect(shortcuts == cancels, "\(f): skrót inny niż cancelAction")
      let buttons = (try NSRegularExpression(pattern: #"\b(Button|Toggle)\s*[({]"#))
        .numberOfMatches(in: c, range: NSRange(c.startIndex..., in: c))
      let guarded = c.components(separatedBy: ".getStartedKeys(").count - 1
      #expect(buttons > 0 && guarded >= buttons, "\(f): przycisków \(buttons), z ochroną \(guarded)")
    }
    // Skrót `cancelAction` stoi wyłącznie przy przyciskach bez zmiany: „‹ Get started” i „Close” arkusza zmian.
    let view = code(try source("moduleONE/Hub/HubClassicView.swift"))
    #expect(view.contains(".keyboardShortcut(.cancelAction)\n      .getStartedKeys(.hub(.showList))"))
    // Decyzja w jednym miejscu: modyfikator woła wyłącznie `GetStartedKeys.takesKeyboardFocus`.
    let parts = code(try source("moduleONE/Hub/HubClassicParts.swift"))
    #expect(parts.contains("if GetStartedKeys.takesKeyboardFocus(press) { content } else { content.focusable(false) }"))
    for f in windowViews {
      let n = code(try source(f)).components(separatedBy: ".focusable(").count - 1
      #expect(n == (f == "moduleONE/Hub/HubClassicParts.swift" ? 1 : 0), "\(f): fokus poza funkcją decyzji")
    }
  }

  /// Krok 3 nie ma już ekranu przewodnika w oknie (pole „+” otwiera się wprost). Pokaz: jedyny skrót to „Next” /
  /// „Get started” planszy, które niczego nie zmieniają.
  @Test func przewodnikIPokazBezSkrotowZmiany() throws {
    #expect((try? source("moduleONE/Hub/AgentGuideScreenView.swift")) == nil, "ekran przewodnika wrócił do okna")
    let tour = code(try source("moduleONE/Hub/HowItWorksView.swift"))
    let lines = tour.components(separatedBy: "\n")
    let idx = lines.indices.filter { lines[$0].contains(".keyboardShortcut(") }
    #expect(idx.count == 1, "pokaz: \(idx.count) skrótów")
    if let i = idx.first {
      #expect(lines[i].contains(".defaultAction") && i > 0 && lines[i - 1].contains("action: next"), "skrót pokazu poza „Next”")
    }
  }

  /// Reguła kolumny (`HubKeys`, okno pod ukrytym przełącznikiem `hub.classic` = false): zgoda wyłącznie świeżym ⌘↵;
  /// Enter, spacja i powtórzony albo automatyczny ⌘↵ zgody nie wyrażają.
  @Test func kolumnaZgodaTylkoSwiezymCmdEnter() {
    let consent = HubLine(id: "allow", kind: .consent(.allowRead), label: "Allow and read")
    var nav = HubNav()
    nav.screen = .step
    nav.focus = "allow"
    for (k, rep) in [(HubKey.enter, false), (.space, false), (.commandEnter, true), (.enter, true)] {
      var n = nav
      #expect(HubKeys.route(k, isRepeat: rep, nav: &n, lines: [consent]) == nil, "\(k) rep=\(rep)")
    }
    var n = nav
    #expect(HubKeys.route(.commandEnter, isRepeat: false, nav: &n, lines: [consent]) == .perform(.allowRead))
    let write = HubLine(id: "connect", kind: .connectWrite(.connect), label: "Connect")
    nav.focus = "connect"
    for (k, rep) in [(HubKey.enter, false), (.space, false), (.commandEnter, true)] {
      var m = nav
      #expect(HubKeys.route(k, isRepeat: rep, nav: &m, lines: [write]) == nil, "\(k) rep=\(rep)")
    }
  }
}
