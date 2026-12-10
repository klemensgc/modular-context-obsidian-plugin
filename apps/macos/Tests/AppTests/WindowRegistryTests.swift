// Jedna droga wysuwania zwykłego okna (`WindowRegistry`) na atrapach okien: atrapa zapisuje wywołania
// `makeKeyAndOrderFront` / `orderFrontRegardless` i nigdy nie trafia na ekran (widoczność jest polem atrapy). Rejestr
// testowy ma własny stan aktywności aplikacji, zegar, ręczny stoper, liczniki aktywacji i dziennik; polityka aktywacji
// procesu testów się nie zmienia (`TestRun`), a rejestr mówi, co chciał ustawić (`wantsRegular`).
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
  override var isOnActiveSpace: Bool { naEkranie }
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

/// Stan otoczenia rejestru testowego: aktywność aplikacji, odłożone bloki (stoper ręczny), aktywacje i linie dziennika.
@MainActor
private final class Otoczenie {
  let zegar = Zegar()
  var active: Bool
  var keyWindow = false
  var odlozone: [(at: TimeInterval, body: () -> Void)] = []
  var force = 0, activate = 0, reactivate = 0, attention = 0
  var linie: [String] = []
  /// Wymuszona aktywacja „działa” (aplikacja staje się aktywna) albo nie (przyszły macOS ją ignoruje).
  var forceWorks = false

  init(active: Bool) { self.active = active }

  /// Przesuwa zegar o `dt` i wykonuje bloki, których czas minął (także te odłożone przez nie).
  func uplyw(_ dt: TimeInterval) {
    zegar.t += dt
    while let i = odlozone.firstIndex(where: { $0.at <= zegar.t }) {
      let b = odlozone.remove(at: i).body
      b()
    }
  }
}

@MainActor
private func rejestr(active: Bool = false) -> (WindowRegistry, Zegar, (Bool) -> Void) {
  let (r, o) = rejestrZOtoczeniem(active: active)
  return (r, o.zegar, { o.active = $0 })
}

@MainActor
private func rejestrZOtoczeniem(active: Bool = false) -> (WindowRegistry, Otoczenie) {
  _ = NSApplication.shared
  let o = Otoczenie(active: active)
  var a = WindowRegistry.Actions()
  a.force = { o.force += 1; if o.forceWorks { o.active = true } }
  a.activate = { o.activate += 1 }
  a.reactivate = { o.reactivate += 1 }
  a.attention = { o.attention += 1 }
  let r = WindowRegistry(isAppActive: { o.active }, uptime: { o.zegar.t }, eventAge: { nil }, frontmost: { .other },
                         hasKeyWindow: { o.keyWindow },
                         schedule: { d, b in o.odlozone.append((o.zegar.t + d, b)) },
                         sink: { o.linie.append($0) }, actions: a)
  return (r, o)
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

  /// Bez człowieka (zdarzenie w tle): okno widoczne nad cudzymi oknami, ale żadnej prośby o aktywację, bez ponowienia
  /// po aktywacji; jedno podskoczenie w Docku.
  @Test func bezCzlowiekaBezAktywacji() {
    let (r, o) = rejestrZOtoczeniem()
    let w = AtrapaOkna()
    r.show(w, kind: .settings, place: false)
    #expect(w.calls == ["key", "regardless"])
    #expect(r.pendingWindow == nil)
    #expect(o.force == 0 && o.activate == 0 && o.attention == 1)
    // Zdarzenie wejścia sprzed kilku sekund nie jest już gestem.
    r.noteInput()
    o.zegar.t += WindowRaise.gestureWindow + 1
    let w2 = AtrapaOkna()
    r.show(w2, kind: .report, place: false)
    #expect(o.force == 0)
    // Zakres jawny kończy się razem z blokiem.
    r.raising(.gesture) {}
    let w3 = AtrapaOkna()
    r.show(w3, kind: .vault, place: false)
    #expect(o.force == 0)
    // Jawne tło bije świeże kliknięcie.
    r.noteInput()
    let w4 = AtrapaOkna()
    r.raising(.programmatic, source: .service) { r.show(w4, kind: .wizard, place: false) }
    #expect(o.force == 0)
    // Kontrola bez człowieka niczego nie ponawia; linia dziennika mówi `cause=programmatic`.
    o.uplyw(1)
    #expect(o.reactivate == 0 && o.attention == 4)
    #expect(o.linie.count == 4)
    #expect(o.linie.allSatisfy { $0.contains("cause=programmatic") && $0.contains("follow=none") })
    #expect(o.linie.last?.contains("what=wizard cause=programmatic src=service") == true)
  }

  /// Polecenie z terminala (`modularos show`): wymuszona aktywacja, okno z klawiaturą i nad cudzymi oknami, linia
  /// dziennika `cause=command src=terminal`.
  @Test func polecenieZTerminala() {
    let (r, o) = rejestrZOtoczeniem()
    o.forceWorks = true
    let w = AtrapaOkna()
    r.raising(.command, source: .terminal) { r.show(w, kind: .settings, place: false) }
    #expect(o.force == 1)
    #expect(w.calls == ["key", "regardless"])
    #expect(w.collectionBehavior.contains(.moveToActiveSpace))
    w.zKlawiatura = true
    o.uplyw(WindowRaise.verifyDelay)
    #expect(o.force == 1, "drugie wymuszenie tylko przy nadal nieaktywnej aplikacji")
    #expect(!w.collectionBehavior.contains(.moveToActiveSpace), "bieżący pulpit tylko na czas wysunięcia")
    #expect(o.linie == ["lifecycle.window raise what=settings cause=command src=terminal steps=regularPolicy,forceActivate,"
                        + "toActiveSpace,keyAndFront,frontRegardless,retryOnActivation before=inactive/other "
                        + "after=active,key,space follow=none ms=500"])
  }

  /// Wymuszona aktywacja zgubiona (śledzenie menu): drugi raz w następnym obrocie pętli razem z `makeKeyAndOrderFront`.
  @Test func drugieWymuszenie() {
    let (r, o) = rejestrZOtoczeniem()
    let w = AtrapaOkna()
    r.raising(.gesture, source: .menu) { r.show(w, kind: .settings, place: false) }
    o.uplyw(0)
    #expect(o.force == 2)
    #expect(w.calls == ["key", "regardless", "key"])
  }

  /// Drabina: aplikacja nadal nieaktywna po 0,5 s → drugi szczebel aktywacji i ponowne wysunięcie; po kolejnych
  /// 0,5 s nadal nic → podskoczenie w Docku; jedna linia z całą drabiną.
  @Test func drabinaAwaryjna() {
    let (r, o) = rejestrZOtoczeniem()
    let w = AtrapaOkna()
    r.raising(.gesture, source: .hotkey) { r.show(w, kind: .glaukaPermissions, place: false) }
    o.uplyw(WindowRaise.verifyDelay)
    #expect(o.reactivate == 1)
    #expect(w.calls.suffix(2) == ["key", "regardless"])
    #expect(o.linie.isEmpty)
    o.uplyw(WindowRaise.verifyDelay)
    #expect(o.attention == 1)
    #expect(o.linie.count == 1)
    #expect(o.linie.first?.contains("cause=gesture src=hotkey") == true)
    #expect(o.linie.first?.contains("after=inactive,nokey") == true)
    #expect(o.linie.first?.hasSuffix("follow=reactivate,attention ms=1000") == true)
    o.uplyw(5)
    #expect(o.linie.count == 1 && o.reactivate == 1 && o.attention == 1)
  }

  /// Aplikacja aktywna, ale klawiatura nigdzie: jeszcze raz `makeKeyAndOrderFront`; inne nasze okno z klawiaturą
  /// zostaje (wybór człowieka).
  @Test func ponowneKlucze() {
    let (r, o) = rejestrZOtoczeniem(active: true)
    let w = AtrapaOkna()
    r.raising(.gesture) { r.show(w, kind: .settings, place: false) }
    o.uplyw(WindowRaise.verifyDelay)
    #expect(w.calls == ["key", "key"])
    #expect(o.linie.first?.contains("follow=rekey") == true)
    let w2 = AtrapaOkna()
    o.keyWindow = true
    r.raising(.gesture) { r.show(w2, kind: .about, place: false) }
    o.uplyw(WindowRaise.verifyDelay)
    #expect(w2.calls == ["key"])
  }

  /// Zamiar niesiony przez drogę asynchroniczną: 20 s później nadal gest człowieka; po `intentWindow` wygasa.
  @Test func zamiarNiesiony() {
    let (r, o) = rejestrZOtoczeniem()
    r.noteInput(.menu)
    let intent = r.intent()
    #expect(intent.cause == .gesture && intent.source == .menu)
    o.zegar.t += 20
    let w = AtrapaOkna()
    r.raising(intent) { r.show(w, kind: .wizard, place: false) }
    #expect(o.force == 1)
    o.zegar.t += WindowRaise.intentWindow + 1
    let w2 = AtrapaOkna()
    r.raising(intent) { r.show(w2, kind: .report, place: false) }
    #expect(o.force == 1)
    o.uplyw(2)
    #expect(o.linie.contains { $0.contains("what=report cause=programmatic expired src=menu") })
  }

  /// `carrying`: blok wywołany po odpowiedzi usługi ma zamiar z chwili kliknięcia; bez człowieka nie niesie nic.
  @Test func carryingNiesieZamiar() {
    let (r, o) = rejestrZOtoczeniem()
    r.noteInput(.click)
    let later = r.carrying { (_: Int) in r.show(AtrapaOkna(), kind: .update, place: false) }
    o.zegar.t += 10
    later(1)
    #expect(o.force == 1)
    o.zegar.t += 10
    let bezCzlowieka = r.carrying { (_: Int) in r.show(AtrapaOkna(), kind: .vault, place: false) }
    bezCzlowieka(1)
    #expect(o.force == 1)
    #expect(r.currentCause == .programmatic)
  }

  /// Alert w nieaktywnej aplikacji: polityka `.regular`, wymuszona aktywacja, bieżący pulpit i `orderFrontRegardless`
  /// w pierwszym obrocie pętli modalnej; na czas pętli zakres jest pusty, po niej przeliczona polityka.
  @Test func alertModalny() {
    let (r, o) = rejestrZOtoczeniem()
    let a = AtrapaOkna()
    var wewnatrz: WindowRaiseCause?
    var wynik = 0
    r.raising(.gesture, source: .menu) {
      wynik = r.modal(a, what: "quitBusy") { () -> Int in
        wewnatrz = r.currentCause
        o.uplyw(0)                                 // pierwszy obrót pętli modalnej
        return 7
      }
    }
    #expect(wynik == 7)
    #expect(wewnatrz == .programmatic)
    #expect(o.force == 2)
    #expect(a.calls == ["regardless"])
    #expect(r.wantsRegular == false, "po alercie bez okien z powrotem .accessory")
    // Alert bez człowieka: bez aktywacji, z podskoczeniem.
    let b = AtrapaOkna()
    r.raising(.programmatic, source: .timer) { _ = r.modal(b, what: "relaunchBusy") { 0 } }
    #expect(o.force == 2 && o.attention == 1)
  }

  /// Arkusz: okno-rodzic najpierw na wierzch (także spod cudzej aplikacji), potem arkusz.
  @Test func arkuszWysuwaRodzica() {
    let (r, o) = rejestrZOtoczeniem()
    let host = AtrapaOkna()
    r.show(host, kind: .settings, place: false)
    host.calls = []
    var kolejnosc: [String] = []
    r.raising(.gesture, source: .click) {
      r.sheet(on: host, what: "multiplayerRemove") { kolejnosc = host.calls; kolejnosc.append("sheet") }
    }
    #expect(kolejnosc == ["key", "regardless", "sheet"])
    #expect(o.force == 1)
  }

  /// Menu: wybór pozycji liczy się przed akcją (`willSendAction` → `noteInput(.menu)`).
  @Test func pozycjaMenuPrzedAkcja() {
    let (r, o) = rejestrZOtoczeniem()
    r.noteInput(.menu)
    let w = AtrapaOkna()
    r.show(w, kind: .settings, place: false)
    #expect(o.force == 1)
    o.uplyw(1)
    o.uplyw(1)
    #expect(o.linie.first?.contains("cause=gesture src=menu") == true)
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

/// Start z logowania nie jest gestem człowieka: okna startowe bez wymuszonej aktywacji (bez zabierania klawiatury).
@Test func startZLogowaniaRozpoznany() {
  func open(_ prop: OSType?) -> NSAppleEventDescriptor {
    let e = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                   targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                   transactionID: AETransactionID(kAnyTransactionID))
    if let prop { e.setParam(NSAppleEventDescriptor(enumCode: prop), forKeyword: keyAEPropData) }
    return e
  }
  #expect(AppDelegate.launchedAtLogin(open(keyAELaunchedAsLogInItem)))
  #expect(!AppDelegate.launchedAtLogin(open(nil)))
  #expect(!AppDelegate.launchedAtLogin(open(keyAELaunchedAsServiceItem)))
  #expect(!AppDelegate.launchedAtLogin(nil))
  let reopen = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEReopenApplication, targetDescriptor: nil,
                                      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
  #expect(!AppDelegate.launchedAtLogin(reopen))
}
