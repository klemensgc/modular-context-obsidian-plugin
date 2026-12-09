// Linia informacji o raportach na pierwszym ekranie „Get started” przez prawdziwy kontroler okna (`HubController`)
// z atrapami źródeł: zapis „informacja pokazana” powstaje w chwili, gdy linia stanęła na widocznym oknie z listą,
// raz na pokazanie i bez kliknięcia; nie powstaje przy samej przebudowie modelu (okno utworzone, a niewysunięte),
// przy pokazie „How modularOS works”, przy zasłoniętym albo zminimalizowanym oknie, przy sprawdzaniu Maca ani gdy
// informacji nie trzeba. Wiersz w „What's new” tak samo: zapis dopiero, gdy ekran z wierszem stoi na widocznym oknie;
// wiersz stoi do wyjścia z ekranu. Widoczność okna podaje `HubWindow` z prawdziwego stanu okna (tu: atrapa przez
// `windowVisible` i jedno okno utworzone, nigdy nie wysunięte). Nic tu nie wysuwa okien, nie łączy się z usługą i nie
// dotyka pęku kluczy. W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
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

/// Stan raportów widziany przez okno i wszystko, czego okno mogłoby dotknąć.
private final class Reports: @unchecked Sendable {
  var needed = true
  var on = false
  var acks = 0
  var service: FirstLaunchService = .waitsForStart
  var touched: [String] = []
}

private final class NoPost: DaemonPoster, @unchecked Sendable {
  let r: Reports
  init(_ r: Reports) { self.r = r }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    r.touched.append("post")
    DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
  }
}

@MainActor private func controller(_ r: Reports, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in r.touched.append("poster"); return NoPost(r) }
  s.get = { _, path, done in r.touched.append("get " + path); DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
  s.remoteOn = { false }
  s.secretsOn = { false }
  s.pluginOn = { _ in false }
  s.installer = { _ in nil }
  s.hooks = { .missing }
  s.noticeNeeded = { r.needed }
  s.acknowledgeNotice = { r.acks += 1; r.needed = false; r.on = true }
  s.reportsOn = { r.on }
  s.chooseItem = { r.touched.append("choose"); return nil }
  s.obsidianOn = { false }
  s.obsidianVault = { nil }
  s.loadObsidianVault = {}
  s.obsidianVaultChecking = { false }
  s.observeSetup = { _ in UUID() }
  s.unobserveSetup = { _ in }
  s.obsidianFound = { false }
  s.tailscale = { .none }
  s.openPlugins = { r.touched.append("plugins") }
  s.openURL = { _ in r.touched.append("url") }
  s.openTailscale = { r.touched.append("open tailscale") }
  s.service = { _ in r.service }
  s.startService = { r.touched.append("start service") }
  s.openSetUp = { r.touched.append("set up") }
  s.quitCopy = { r.touched.append("quit") }
  s.claudeInstalled = { true }
  s.notchReady = { true }
  s.openPlusExample = { _ in r.touched.append("plus") }
  HubController.sources = s
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = {}
  c.player.reduceMotion = true
  return c
}

extension HubAddFolderTests {
  /// Pierwszy ekran: linia stoi, zapis „pokazana” raz w chwili pokazania, linia zostaje (raporty włączone); okno
  /// niczego nie uruchamia.
  @Test func linijaRaportowZapisujeInformacjeWChwiliPokazania() async {
    let r = Reports(), flags = Mem()
    await MainActor.run {
      let c = controller(r, flags)
      #expect(r.acks == 0, "okno jeszcze nie stoi")
      c.show(nil)
      #expect(c.first.reports == .standard)
      #expect(c.first.reports?.link.action == .hub(.telemetrySettings))
      #expect(r.acks == 0, "model gotowy, okno jeszcze nie stoi na ekranie")
      c.windowVisible = true
      #expect(r.acks == 1, "zapis w chwili pokazania, bez kliknięcia")
      // Przebudowy listy (rozwinięcie „More”) nie zapisują drugi raz; linia zostaje, bo raporty są włączone.
      c.performFirst(.toggleMore)
      c.performFirst(.toggleMore)
      #expect(r.acks == 1)
      #expect(c.first.reports != nil)
      // Ktoś wyłączył raporty w Settings › About: linia znika przy następnej przebudowie.
      r.on = false
      c.performFirst(.toggleMore)
      #expect(c.first.reports == nil)
      #expect(r.touched.filter { ["start service", "set up", "quit", "plus", "url"].contains($0) }.isEmpty)
      c.stop()
    }
  }

  /// Bez pokazania nie ma zapisu: zasłonięte okno, pokaz „How modularOS works” przed listą, sprawdzanie Maca,
  /// informacja niepotrzebna. Zapis pada dopiero, gdy linia naprawdę stanie.
  @Test func linijaRaportowBezZapisuDopokiNieStanieNaEkranie() async {
    let r = Reports(), flags = Mem()
    await MainActor.run {
      let c = controller(r, flags)
      c.windowVisible = false
      c.show(nil)
      #expect(r.acks == 0, "okno zasłonięte")
      c.windowVisible = true
      #expect(r.acks == 1, "okno widać: linia stoi")
      c.stop()

      let t = Reports(), tf = Mem()
      let d = controller(t, tf)
      d.show(nil)
      d.windowVisible = true
      #expect(t.acks == 1)
      let u = Reports(), uf = Mem()
      let e = controller(u, uf)
      e.windowVisible = true
      e.showTour()
      #expect(u.acks == 0, "pokaz zamiast listy")
      e.tourSkip()
      #expect(u.acks == 1, "lista po pokazie")
      d.stop(); e.stop()

      let v = Reports(), vf = Mem()
      v.service = .checking
      let f = controller(v, vf)
      f.windowVisible = true
      f.show(nil)
      #expect(f.first.reports == nil && v.acks == 0, "sprawdzanie Maca: bez linii")
      v.service = .waitsForStart
      f.performFirst(.toggleMore)
      #expect(f.first.reports != nil && v.acks == 1)
      f.stop()

      let w = Reports(), wf = Mem()
      w.needed = false
      let g = controller(w, wf)
      g.windowVisible = true
      g.show(nil)
      #expect(g.first.reports == nil && w.acks == 0, "informacji nie trzeba (wyłączone albo już pokazana)")
      g.stop()
    }
  }

  /// „What's new”: wiersz zapisuje informację w chwili pokazania i stoi do wyjścia z ekranu.
  @Test func wierszWhatsNewZapisujeWChwiliPokazania() async {
    let r = Reports(), flags = Mem()
    await MainActor.run {
      let c = controller(r, flags)
      c.show(.whatsNew)
      #expect(r.acks == 0, "ekran zbudowany, okno jeszcze nie stoi")
      c.windowVisible = true
      #expect(r.acks == 1)
      func hasRow() -> Bool {
        guard case let .items(_, rows)? = c.model.screen?.blocks.first else { return false }
        return rows.contains { $0.title == TelemetryCopy.noticeTitle }
      }
      #expect(hasRow())
      c.select(.whatsNew)
      #expect(r.acks == 1, "przebudowa tego samego ekranu")
      #expect(hasRow(), "wiersz stoi do wyjścia z ekranu")
      c.stop()
    }
  }

  /// F1: okno utworzone, ale nigdy niewysunięte, nie zapisuje — ani linia na liście, ani wiersz w „What's new”.
  /// Prawdziwe `HubWindow(classic:)` bez wysuwania: widoczność z prawdziwego stanu okna (`syncVisible`) daje false.
  @Test func oknoUtworzoneNiepokazaneNieZapisuje() async {
    let r = Reports(), flags = Mem()
    await MainActor.run {
      let c = controller(r, flags)
      #expect(!c.windowVisible, "kontroler zaczyna od okna, którego nie widać")
      let hw = HubWindow(classic: c)
      c.show(nil)
      hw.syncVisible()
      #expect(!HubWindow.visible(hw.window) && !c.windowVisible)
      #expect(c.first.reports == .standard, "linia jest w modelu")
      #expect(r.acks == 0, "okno utworzone, niewysunięte: bez zapisu")
      c.show(.whatsNew)
      hw.syncVisible()
      #expect(r.acks == 0, "„What's new” w niewysuniętym oknie: bez zapisu")
      hw.window.close()
      HubController.sources = HubController.Sources()
    }
  }

  /// F1: pokazane zapisuje raz (kolejne powiadomienia o widoczności i przebudowy nie dokładają zapisu); okno
  /// zminimalizowane albo zasłonięte w całości przed pokazaniem nie zapisuje nic — na liście i w „What's new”.
  @Test func pokazaneZapisujeRazZminimalizowaneNie() async {
    await MainActor.run {
      // Lista: zapis raz.
      let r = Reports(), flags = Mem()
      r.needed = true
      let c = controller(r, flags)
      c.show(nil)
      c.windowVisible = true
      // Odpowiedź usługi po zapisie mogłaby jeszcze przez chwilę mówić „informacja potrzebna”.
      r.needed = true
      c.performFirst(.toggleMore)
      c.windowVisible = true
      c.performFirst(.toggleMore)
      #expect(r.acks == 1, "pokazane: zapis raz")
      c.stop()

      // Lista w oknie zminimalizowanym (powiadomienie o minimalizacji przed wysunięciem): bez zapisu.
      let m = Reports(), mf = Mem()
      let d = controller(m, mf)
      d.windowVisible = false
      d.show(nil)
      d.performFirst(.toggleMore)
      #expect(d.first.reports != nil && m.acks == 0, "zminimalizowane: bez zapisu")
      d.stop()

      // „What's new”: pokazane zapisuje raz, zminimalizowane nie.
      let w = Reports(), wf = Mem()
      let e = controller(w, wf)
      e.show(.whatsNew)
      e.windowVisible = true
      w.needed = true
      e.select(.whatsNew)
      e.windowVisible = false
      e.windowVisible = true
      #expect(w.acks == 1, "„What's new” pokazane: zapis raz")
      e.stop()

      let x = Reports(), xf = Mem()
      let f = controller(x, xf)
      f.windowVisible = false
      f.show(.whatsNew)
      f.select(.whatsNew)
      #expect(x.acks == 0, "„What's new” w zminimalizowanym oknie: bez zapisu")
      f.stop()
    }
  }
}
