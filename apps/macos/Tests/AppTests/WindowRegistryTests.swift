// Jedna droga wysuwania zwykłego okna (`WindowRegistry`) na atrapach okien: atrapa zapisuje wywołania
// `makeKeyAndOrderFront` / `orderFrontRegardless` i nigdy nie trafia na ekran (widoczność jest polem atrapy). Rejestr
// testowy ma własny stan aktywności aplikacji i zegar; polityka aktywacji procesu testów się nie zmienia (`TestRun`),
// a rejestr mówi, co chciał ustawić (`wantsRegular`).
import AppKit
import Foundation
import MOCore
import Testing
@testable import moduleONE

/// Okno, które nigdy nie wychodzi na ekran: zapisuje wysunięcia, widoczność i klawiatura to pola.
private final class AtrapaOkna: NSWindow {
  var calls: [String] = []
  var naEkranie = false
  var wDoku = false
  var zKlawiatura = false
  override var isVisible: Bool { naEkranie }
  override var isMiniaturized: Bool { wDoku }
  override var isKeyWindow: Bool { zKlawiatura }
  override func makeKeyAndOrderFront(_ sender: Any?) { calls.append("key"); naEkranie = true }
  override func orderFrontRegardless() { calls.append("regardless"); naEkranie = true }
  override func deminiaturize(_ sender: Any?) { calls.append("deminiaturize"); wDoku = false }

  convenience init() {
    self.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80), styleMask: [.titled, .closable],
              backing: .buffered, defer: true)
  }

  /// Zamknięcie z punktu widzenia rejestru: powiadomienie i zniknięcie z ekranu.
  func fakeClose() {
    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: self)
    naEkranie = false
  }
}

/// Zegar testu (sekundy).
private final class Zegar { var t: TimeInterval = 1000 }

@MainActor
private func rejestr(active: Bool = false) -> (WindowRegistry, Zegar, (Bool) -> Void) {
  _ = NSApplication.shared
  let zegar = Zegar()
  var isActive = active
  let r = WindowRegistry(isAppActive: { isActive }, uptime: { zegar.t })
  return (r, zegar, { isActive = $0 })
}

/// Oddaje wątek główny, żeby przeszły odłożone przeliczenia rejestru (`willClose` liczy po zamknięciu).
@MainActor
private func spin() async {
  for _ in 0..<5 { try? await Task.sleep(nanoseconds: 10_000_000) }
}

@MainActor
@Suite("Jedna droga wysuwania okna")
struct WindowRegistryTests {
  /// Klik w menu paska albo w widget przy nieaktywnej aplikacji: okno nad oknami innych aplikacji i ponowienie
  /// `makeKeyAndOrderFront` po aktywacji.
  @Test func gestPrzyNieaktywnejAplikacji() {
    let (r, zegar, setActive) = rejestr()
    let w = AtrapaOkna()
    r.noteInput()
    zegar.t += 0.3
    r.show(w, kind: .settings, place: false)
    #expect(w.calls == ["key", "regardless"])
    #expect(r.pendingWindow === w)
    #expect(r.wantsRegular == true)
    zegar.t += 1
    setActive(true)
    r.didBecomeActive()
    #expect(w.calls == ["key", "regardless", "key"])
    #expect(r.pendingWindow == nil)
    // Ponowienie jest jednorazowe.
    r.didBecomeActive()
    #expect(w.calls.count == 3)
  }

  /// Okno startowe (jawny zakres `.launch`) też wychodzi nad cudze okna.
  @Test func oknoStartowe() {
    let (r, _, _) = rejestr()
    let w = AtrapaOkna()
    r.raising(.launch) { r.show(w, kind: .wizard, place: false) }
    #expect(w.calls == ["key", "regardless"])
  }

  /// Bez gestu (polecenie z terminala, zdarzenie w tle) okno nie wychodzi nad okna innych aplikacji i nie czeka na
  /// aktywację: aplikacja nie zabiera pierwszego planu Terminalowi.
  @Test func bezGestuBezWysuwaniaNadCudzeOkna() {
    let (r, zegar, _) = rejestr()
    let w = AtrapaOkna()
    r.show(w, kind: .settings, place: false)
    #expect(w.calls == ["key"])
    #expect(r.pendingWindow == nil)
    // Zdarzenie wejścia sprzed kilku sekund nie jest już gestem.
    r.noteInput()
    zegar.t += WindowRaise.gestureWindow + 1
    let w2 = AtrapaOkna()
    r.show(w2, kind: .report, place: false)
    #expect(w2.calls == ["key"])
    // Zakres jawny kończy się razem z blokiem.
    r.raising(.gesture) {}
    let w3 = AtrapaOkna()
    r.show(w3, kind: .vault, place: false)
    #expect(w3.calls == ["key"])
  }

  /// Aplikacja aktywna: zwykłe wysunięcie, bez `orderFrontRegardless`.
  @Test func aktywnaAplikacja() {
    let (r, _, _) = rejestr(active: true)
    let w = AtrapaOkna()
    r.raising(.gesture) { r.show(w, kind: .settings, place: false) }
    #expect(w.calls == ["key"])
    #expect(r.pendingWindow == nil)
  }

  /// Ponowienie tylko krótko po wysunięciu i tylko dla okna bez klawiatury.
  @Test func ponowienieTylkoKrotko() {
    let (r, zegar, _) = rejestr()
    let w = AtrapaOkna()
    r.raising(.gesture) { r.show(w, kind: .settings, place: false) }
    zegar.t += WindowRaise.retryWindow + 1
    r.didBecomeActive()
    #expect(w.calls == ["key", "regardless"])
    let k = AtrapaOkna()
    r.raising(.gesture) { r.show(k, kind: .about, place: false) }
    k.zKlawiatura = true
    r.didBecomeActive()
    #expect(k.calls == ["key", "regardless"])
  }

  /// Zminimalizowane okno wraca z Docka przed wysunięciem.
  @Test func zminimalizowane() {
    let (r, _, _) = rejestr()
    let w = AtrapaOkna()
    w.wDoku = true
    r.raising(.gesture) { r.show(w, kind: .gallery, place: false) }
    #expect(w.calls == ["deminiaturize", "key", "regardless"])
  }

  /// Panel spoza polityki (`front`): ta sama droga, bez zmiany polityki aktywacji.
  @Test func frontBezPolityki() {
    let (r, _, _) = rejestr()
    let p = AtrapaOkna()
    r.raising(.gesture) { r.front(p) }
    #expect(p.calls == ["key", "regardless"])
    #expect(r.wantsRegular == nil)
    #expect(r.openCount == 0)
  }

  /// Zgłoszenie, zgody Glauki, galeria, okno warstw i Sejf liczą się do polityki: zamknięcie jednego zwykłego okna
  /// nie przestawia aplikacji na `.accessory`, gdy inne jest widoczne.
  @Test func oknaSpozaDawnegoRejestruLiczaSie() async {
    let (r, _, _) = rejestr()
    let kinds: [WindowKind] = [.report, .glaukaPermissions, .gallery, .desk, .vault, .settings]
    let windows = kinds.map { _ in AtrapaOkna() }
    for (w, k) in zip(windows, kinds) { r.show(w, kind: k, place: false) }
    #expect(r.openCount == kinds.count)
    for (i, w) in windows.dropLast().enumerated() {
      w.fakeClose()
      await spin()
      #expect(r.openCount == kinds.count - i - 1)
      #expect(r.wantsRegular == true)
    }
    windows.last?.fakeClose()
    await spin()
    #expect(r.openCount == 0)
    #expect(r.wantsRegular == false)
  }

  /// „Get started” i przewodnik mają osobne klucze: zamknięcie jednego zostawia `.regular` przy widocznym drugim.
  @Test func getStartedIPrzewodnikOsobno() async {
    #expect(WindowKind.wizard != WindowKind.guide)
    let (r, _, _) = rejestr()
    let hub = AtrapaOkna(), guide = AtrapaOkna()
    r.show(hub, kind: .wizard, place: false)
    r.show(guide, kind: .guide, place: false)
    guide.fakeClose()
    await spin()
    #expect(hub.isVisible)
    #expect(r.openCount == 1)
    #expect(r.wantsRegular == true)
    hub.fakeClose()
    await spin()
    #expect(r.wantsRegular == false)
  }
}
