// Pokaz „How modularOS works” przez prawdziwy kontroler okna „Get started” (`HubController`) z atrapami źródeł:
// pierwsze otwarcie na nowej instalacji pokazuje pokaz przed listą; „Skip” i ostatnie „Get started” prowadzą do listy
// i zapisują znacznik obejrzenia, po którym pokaz nie wraca sam; pokaz niczego nie uruchamia i nie zmienia żadnego
// ustawienia poza znacznikiem (usługa, pole „+”, okno Set Up, pęk kluczy, sieć); zegar pokazu stoi po wyjściu z pokazu
// i po zamknięciu okna; odnośnik po kroku Connect otwiera pokaz zamiast starego przewodnika. „Show first-launch again”
// (Settings › About) idzie tą samą drogą. W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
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

/// Wszystko, co mogłoby coś uruchomić albo czegoś dotknąć: usługa (POST, GET), pomocnik, pole „+”, okno Set Up,
/// instalatory, Tailscale, przeglądarka, sejf (pęk kluczy), stary przewodnik.
private final class Touches: @unchecked Sendable {
  var log: [String] = []
  var closes = 0
  func hit(_ s: String) { log.append(s) }
}

private final class Recording: DaemonPoster, @unchecked Sendable {
  let t: Touches
  init(_ t: Touches) { self.t = t }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    t.hit("post")
    DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
  }
}

@MainActor private func controller(_ t: Touches, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in t.hit("poster"); return Recording(t) }
  s.get = { _, path, done in t.hit("get " + path); DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  s.remoteOn = { false }
  s.secretsOn = { t.hit("secrets"); return false }
  s.pluginOn = { _ in false }
  s.installer = { _ in t.hit("installer"); return nil }
  s.hooks = { .missing }
  s.noticeNeeded = { false }
  s.acknowledgeNotice = { t.hit("notice") }
  s.chooseItem = { t.hit("choose"); return nil }
  s.obsidianOn = { false }
  s.obsidianVault = { nil }
  s.loadObsidianVault = { t.hit("vault") }
  s.obsidianVaultChecking = { false }
  s.observeSetup = { _ in UUID() }
  s.unobserveSetup = { _ in }
  s.obsidianFound = { false }
  s.tailscale = { t.hit("tailscale"); return .none }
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
  HubController.sources = s
  ConnectController.sources.showTour = { t.hit("old guide") }
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = { t.closes += 1 }
  c.player.reduceMotion = false
  // Okno stoi na ekranie (w aplikacji podaje to `HubWindow` z prawdziwego stanu okna po wysunięciu).
  c.windowVisible = true
  return c
}

/// Kopia ustawień do porównania (wartości jako tekst).
private func snapshot(_ m: Mem) -> [String: String] { m.d.mapValues { "\($0)" } }

extension HubAddFolderTests {
  /// Pierwsze otwarcie listy na nowej instalacji: pokaz pierwszy; „Skip” → lista; pokaz nie wraca sam.
  @Test func pokazPierwszyPotemListaINieWracaSam() async throws {
    let t = Touches(), flags = Mem()
    await MainActor.run {
      let c = controller(t, flags)
      c.show(nil)
      c.openTourIfPending()
      #expect(c.tour?.slide == .dots && c.listShown)
      #expect(c.player.timerRunning, "animacja planszy rusza sama")
      c.tourSkip()
      #expect(c.tour == nil && c.listShown && HowItWorksSeen.seen(flags))
      #expect(!c.player.timerRunning)
      // Następne otwarcie okna: od razu lista.
      let again = controller(t, flags)
      again.show(nil)
      again.openTourIfPending()
      #expect(again.tour == nil)
    }
  }

  /// Ostatnia plansza: „Get started” prowadzi do listy i zapisuje obejrzenie; zamknięcie okna w trakcie też.
  @Test func pokazGetStartedIZamkniecie() async throws {
    let t = Touches(), flags = Mem()
    await MainActor.run {
      let c = controller(t, flags)
      c.show(nil)
      c.openTourIfPending()
      for i in 1..<6 { c.tourNext(); #expect(c.tour?.slide == HowItWorksSlide.allCases[i] && c.player.slide == HowItWorksSlide.allCases[i]) }
      #expect(c.tour?.primary == "Get started")
      c.tourNext()
      #expect(c.tour == nil && c.listShown && HowItWorksSeen.seen(flags))

      let other = Mem()
      let d = controller(t, other)
      d.show(nil)
      d.openTourIfPending()
      d.tourNext()
      d.windowClosing()
      #expect(HowItWorksSeen.seen(other) && !d.player.timerRunning, "zamknięcie w trakcie: obejrzany, zegar stoi")
      d.stop()
      #expect(!d.player.timerRunning)
    }
  }

  /// Zegar pokazu stoi, gdy okna nie widać (zasłonięte albo zminimalizowane) i gdy okno pokazuje ekran kroku; wraca
  /// po odsłonięciu. W ukrytym trybie kolumny `showTour` nie uruchamia zegara.
  @Test func zegarStoiPrzyZaslonietymOknieINaEkranieKroku() async throws {
    let t = Touches(), flags = Mem()
    await MainActor.run {
      let c = controller(t, flags)
      c.show(nil)
      c.showTour()
      #expect(c.player.timerRunning)
      c.windowVisible = false
      #expect(!c.player.timerRunning, "zasłonięte albo zminimalizowane okno: zegar stoi")
      c.windowVisible = true
      #expect(c.player.timerRunning)
      // Ekran kroku (np. menu Health Check › This Mac) przy trwającym pokazie.
      c.show(.thisMac)
      #expect(!c.listShown && !c.player.timerRunning, "ekran kroku: zegar stoi")
      c.stop()

      let col = controller(t, Mem())
      col.classic = false
      col.showTour()
      #expect(col.tour == nil && !col.player.timerRunning, "kolumna nie rysuje pokazu, więc zegar nie rusza")
    }
  }

  /// Pokaz niczego nie uruchamia i nie dotyka usługi, pola „+”, okna Set Up, pęku kluczy ani sieci; zmienia wyłącznie
  /// znacznik obejrzenia. Pada, gdy którakolwiek plansza albo przycisk pokazu sięgnie po coś z tej listy.
  @Test func pokazNiczegoNieUruchamiaINieZmienia() async throws {
    let t = Touches(), flags = Mem()
    flags.set(true, forKey: ConnectKeys.connectDone)
    flags.set(true, forKey: "hub.firstAgentSeen")
    flags.set("x", forKey: "some.other.setting")
    let before = snapshot(flags)
    await MainActor.run {
      let c = controller(t, flags)
      t.log.removeAll()
      c.showTour()
      for _ in 0..<5 { c.tourNext() }
      #expect(t.log.isEmpty, "pokaz dotknął: \(t.log)")
      c.player.freeze(.superagent, at: 4_100)
      c.player.freeze(.plus, at: 3_100)
      #expect(t.log.isEmpty, "klatki dotknęły: \(t.log)")
      c.tourNext()
      c.performFirst(.howItWorks)
      c.tourSkip()
      c.windowClosing()
      let risky = t.log.filter { ["post", "start service", "plus", "set up", "secrets", "installer", "quit", "old guide", "url"]
        .contains($0) }
      #expect(risky.isEmpty, "\(risky)")
      #expect(t.closes == 0, "pokaz nie zamyka okna")
    }
    var after = snapshot(flags)
    #expect(after.removeValue(forKey: HowItWorksSeen.key) == "true")
    #expect(after == before, "pokaz zmienił ustawienia: \(after) vs \(before)")
  }

  /// Ograniczony ruch: plansza stoi na kadrze końcowym, zegar nie rusza.
  @Test func pokazOgraniczonyRuchKadrKoncowy() async throws {
    let t = Touches(), flags = Mem()
    await MainActor.run {
      let c = controller(t, flags)
      c.player.reduceMotion = true
      c.showTour()
      #expect(!c.player.timerRunning)
      #expect(c.player.frame == HowItWorksDemo.frame(.dots, ms: HowItWorksDemo.endMs(.dots)))
      c.tourNext()
      #expect(c.player.frame == HowItWorksDemo.frame(.allow, ms: HowItWorksDemo.endMs(.allow)))
      #expect(!c.player.timerRunning)
    }
  }

  /// Odnośnik „How modularOS works · 1 min” po kroku Connect: pokaz w tym samym oknie, bez starego przewodnika
  /// i bez zamykania okna. Odnośnik na liście: to samo.
  @Test func odnosnikiOtwierajaPokaz() async throws {
    let t = Touches(), flags = Mem()
    await MainActor.run {
      let c = controller(t, flags)
      c.perform(.goTo(.connect))
      t.log.removeAll()
      c.connectPerform(.tour)
      #expect(c.tour?.slide == .dots && c.listShown)
      #expect(!t.log.contains("old guide") && t.closes == 0)
      c.tourSkip()
      c.performFirst(.howItWorks)
      #expect(c.tour?.slide == .dots)
      #expect(!t.log.contains("start service"))
    }
  }

  /// „Show first-launch again”: na Macu, który już wszystko przeszedł, pokaz od planszy 1, potem lista; żadne
  /// ustawienie się nie zmienia (znacznik obejrzenia już stoi), nic nie startuje i nic się nie zatrzymuje.
  @Test func showFirstLaunchAgainNiczegoNieKasuje() async throws {
    let t = Touches(), flags = Mem()
    HowItWorksSeen.mark(flags)
    flags.set(true, forKey: ConnectKeys.connectDone)
    flags.set(true, forKey: "hub.firstAgentSeen")
    let before = snapshot(flags)
    await MainActor.run {
      let c = controller(t, flags)
      c.show(nil)
      c.openTourIfPending()
      #expect(c.tour == nil, "obejrzany pokaz nie staje sam")
      t.log.removeAll()
      c.showTour()                                         // to samo, co robi HubWindow.showFirstLaunchAgain
      #expect(c.tour?.slide == .dots)
      for _ in 0..<6 { c.tourNext() }
      #expect(c.tour == nil && c.listShown)
      #expect(!t.log.contains { ["start service", "post", "set up", "quit", "secrets"].contains($0) }, "\(t.log)")
      c.windowClosing()
    }
    #expect(snapshot(flags) == before)
  }

  /// Settings › About › „Show first-launch again” prawdziwą drogą: wiersz strony About, klik w jego przycisk, akcja
  /// kontrolera Ustawień, okno „Get started” z pokazem od planszy 1. Niczego nie uruchamia (usługa, okno Repair, pole
  /// „+”), nie zmienia żadnego ustawienia, a zamknięcie okna wraca do zwykłego stanu.
  @Test func showFirstLaunchAgainPrawdziwaAkcja() async throws {
    let t = Touches(), flags = Mem()
    HowItWorksSeen.mark(flags)
    flags.set(true, forKey: ConnectKeys.connectDone)
    flags.set(true, forKey: "hub.firstAgentSeen")
    let before = snapshot(flags)
    let savedConnect = ConnectController.sources
    var cs = ConnectController.Sources()
    cs.cli = { nil }
    cs.recheck = {}
    cs.get = { _, path, done in t.hit("get " + path); DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
    cs.codexDir = { false }
    cs.detectCodex = { done in done(false) }
    cs.terminal = { _, _, done in t.hit("terminal"); done(false) }
    cs.showTour = { t.hit("old guide") }
    cs.copy = { _ in }
    await MainActor.run {
      _ = controller(t, flags)                           // atrapy źródeł okna „Get started”
      ConnectController.sources = cs
      let savedStorage = HubWindow.storage
      HubWindow.storage = flags
      defer { HubWindow.storage = savedStorage }
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pokaz-about-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
      let pluginFlags = Mem()
      pluginFlags.set(false, forKey: "experimental.multiplayer")
      let sc = SettingsController(store: store, plugins: Plugins(storage: pluginFlags, widget: store))
      sc.telemetryInput = { TelemetryAboutInput(status: nil, vault: .none) }
      sc.actions.selectPage(.about)
      let row = sc.state.aboutClassic?.rows.first { $0.id == "firstLaunch" }
      let button = row?.buttons.first
      #expect(button?.action == .showFirstLaunch)
      #expect(HubWindow.openController == nil)
      t.log.removeAll()
      if let b = button { AboutClassicView.click(b.action, sc.actions.about) }
      let hc = HubWindow.openController
      #expect(hc != nil, "okno Get started się nie otworzyło")
      #expect(hc?.tour?.slide == .dots && hc?.listShown == true)
      for _ in 0..<6 { hc?.tourNext() }
      #expect(hc?.tour == nil && hc?.listShown == true)
      #expect(!t.log.contains { ["start service", "set up", "quit", "secrets", "plus", "old guide",
                                 "terminal"].contains($0) }, "\(t.log)")
      HubWindow.close()
      #expect(HubWindow.openController == nil)
      ConnectController.sources = savedConnect
      HubController.sources = HubController.Sources()
      try? FileManager.default.removeItem(at: dir)
    }
    #expect(snapshot(flags) == before)
  }
}
