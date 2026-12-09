// Lease widza (K0-31, D3 v2 §3.6–3.7, §14.2; WP2-08): okno — widoczność, okluzja, blokada i uśpienie ekranu; moduł —
// `streaming` bez dowodu obrazu → `ready:false`, dotyk ≤30 min → `true`, „Widzę tablicę” ważne do odłączenia;
// zamknięcie → `ready:false` od razu; harmonogram wysyłek (zmiana od razu, `ready:true` co 8 s); identyfikatory
// widza zgodne z `VIEWER_ID_RE` demona (porównanie z `core`, gdy jest obok) i trwałe w magazynie.
import Foundation
import MOCore
import Testing

private let ok = ViewerScreenState()
private let min = 60_000.0

private func module(_ state: DisplayLinkState = .streaming, owner: DisplayTransportKind? = .usbDisplayCompat,
                    shown: Bool = true, touch: Double = 1e12, seen: Bool = false) -> ModuleViewerInput {
  ModuleViewerInput(owner: owner, state: state, boardShown: shown, msSinceTouch: touch, confirmedSeen: seen)
}

private let allStates: [DisplayLinkState] = [
  .absent, .detected, .busy(owner: "UsbDisplay"), .claimed, .authenticated, .streaming, .recovering(attempt: 1),
  .fault(.screenMissing(seconds: 20)), .fault(.driverMissing),
]

@Suite struct ViewerLeaseTests {
  // MARK: okno Maca

  @Test func oknoWidocznoscOkluzjaBlokada() {
    let open = WindowViewerInput(open: true, visible: true, occlusionVisible: true)
    #expect(ViewerLeaseRule.windowReady(open, screen: ok))
    #expect(!ViewerLeaseRule.windowReady(WindowViewerInput(open: true, visible: false, occlusionVisible: true), screen: ok))   // zminimalizowane
    #expect(!ViewerLeaseRule.windowReady(WindowViewerInput(open: true, visible: true, occlusionVisible: false), screen: ok))   // zasłonięte
    #expect(!ViewerLeaseRule.windowReady(.closed, screen: ok))
    #expect(!ViewerLeaseRule.windowReady(WindowViewerInput(open: false, visible: true, occlusionVisible: true), screen: ok))  // w trakcie zamykania
    #expect(!ViewerLeaseRule.windowReady(open, screen: ViewerScreenState(locked: true)))
    #expect(!ViewerLeaseRule.windowReady(open, screen: ViewerScreenState(asleep: true)))
  }

  // MARK: moduł

  @Test func modulStreamingBezDowoduToReadyFalse() {
    #expect(!ViewerLeaseRule.moduleReady(module(.streaming), screen: ok))
    #expect(!ViewerLeaseRule.moduleReady(module(.streaming, owner: .directUSB), screen: ok))
    #expect(!ViewerLeaseRule.moduleReady(module(.streaming, touch: 31 * min), screen: ok))
  }

  @Test func dotykDo30MinToDowod() {
    #expect(ViewerLeaseRule.touchProofMs == 30 * min)
    #expect(ViewerLeaseRule.moduleReady(module(touch: 0), screen: ok))
    #expect(ViewerLeaseRule.moduleReady(module(touch: 10 * min), screen: ok))
    #expect(ViewerLeaseRule.moduleReady(module(touch: 30 * min - 1), screen: ok))
    #expect(!ViewerLeaseRule.moduleReady(module(touch: 30 * min), screen: ok))
    #expect(!ViewerLeaseRule.moduleReady(module(touch: -1), screen: ok))
    #expect(ViewerLeaseRule.moduleReady(module(owner: .directUSB, touch: 5 * min), screen: ok))
  }

  @Test func widzeTabliceToDowodBezDotyku() {
    #expect(ViewerLeaseRule.moduleReady(module(touch: 1e12, seen: true), screen: ok))
    #expect(ViewerLeaseRule.imageProof(msSinceTouch: 1e12, confirmedSeen: true))
    #expect(!ViewerLeaseRule.imageProof(msSinceTouch: 1e12, confirmedSeen: false))
  }

  @Test func tylkoStreamingZWlascicielemITablicaNaModule() {
    for s in allStates where s != .streaming {
      #expect(!ViewerLeaseRule.moduleReady(module(s, touch: 0, seen: true), screen: ok), "\(s)")
    }
    #expect(!ViewerLeaseRule.moduleReady(module(.streaming, owner: nil, touch: 0, seen: true), screen: ok))
    #expect(!ViewerLeaseRule.moduleReady(module(.streaming, shown: false, touch: 0, seen: true), screen: ok))   // Pulpit, kalibracja
    #expect(!ViewerLeaseRule.moduleReady(module(touch: 0, seen: true), screen: ViewerScreenState(locked: true)))
    #expect(!ViewerLeaseRule.moduleReady(module(touch: 0, seen: true), screen: ViewerScreenState(asleep: true)))
  }

  // MARK: „Widzę tablicę” ważne do odłączenia

  @Test func potwierdzenieWazneDoOdlaczenia() {
    var c = ImageConfirmation()
    do { let v = c.confirm(owner: .usbDisplayCompat, state: .detected); #expect(!v) }         // karta dopiero przy streaming
    #expect(!c.confirmed)
    do { let v = c.confirm(owner: .usbDisplayCompat, state: .streaming); #expect(v) }
    #expect(c.confirmed)
    // Ten sam tor: przejściowe stany go nie kasują.
    for s: DisplayLinkState in [.recovering(attempt: 2), .fault(.timeout(stage: "bulk")), .busy(owner: "x"), .claimed, .authenticated, .streaming] {
      c.observe(owner: .usbDisplayCompat, state: s)
      #expect(c.confirmed, "\(s)")
    }
    // Odłączenie kasuje.
    c.observe(owner: .usbDisplayCompat, state: .absent)
    #expect(!c.confirmed)
    c.observe(owner: .usbDisplayCompat, state: .streaming)
    #expect(!c.confirmed)                                                    // ponowne podłączenie = nowa karta
    do { let v = c.confirm(owner: .usbDisplayCompat, state: .streaming); #expect(v) }
    // Zniknięcie ekranu modułu (Compat `detected`) kasuje.
    c.observe(owner: .usbDisplayCompat, state: .detected)
    #expect(!c.confirmed)
  }

  @Test func zmianaWlascicielaKasujePotwierdzenie() {
    var c = ImageConfirmation()
    do { let v = c.confirm(owner: .usbDisplayCompat, state: .streaming); #expect(v) }
    c.observe(owner: .directUSB, state: .streaming)
    #expect(!c.confirmed)
    do { let v = c.confirm(owner: .directUSB, state: .streaming); #expect(v) }
    c.observe(owner: nil, state: .absent)
    #expect(!c.confirmed)
    do { let v = c.confirm(owner: nil, state: .streaming); #expect(!v) }
  }

  // MARK: harmonogram wysyłek

  @Test func zamkniecieToReadyFalseOdRazu() {
    var s = ViewerLeaseSchedule()
    do { let v = s.shouldSend(.window, ready: true, nowMs: 0); #expect(v) }
    do { let v = s.shouldSend(.window, ready: true, nowMs: 100); #expect(!v) }
    do { let v = s.shouldSend(.window, ready: false, nowMs: 101); #expect(v) }                 // zamknięcie okna: od razu
    #expect(s.lastSent(.window) == false)
  }

  @Test func odnowienieCo8sTylkoDlaReadyTrue() {
    var s = ViewerLeaseSchedule()
    #expect(ViewerLeaseRule.heartbeatMs == 8_000)
    do { let v = s.shouldSend(.module, ready: true, nowMs: 1_000); #expect(v) }
    do { let v = s.shouldSend(.module, ready: true, nowMs: 8_999); #expect(!v) }
    do { let v = s.shouldSend(.module, ready: true, nowMs: 9_000); #expect(v) }
    do { let v = s.shouldSend(.module, ready: true, nowMs: 9_001); #expect(!v) }
    do { let v = s.shouldSend(.module, ready: false, nowMs: 9_002); #expect(v) }
    do { let v = s.shouldSend(.module, ready: false, nowMs: 60_000); #expect(!v) }             // false bez zmiany — nic
    do { let v = s.shouldSend(.module, ready: true, nowMs: 60_001); #expect(v) }
  }

  @Test func pierwszaOcenaZawszeWysylanaIPowierzchnieNiezalezne() {
    var s = ViewerLeaseSchedule()
    #expect(s.lastSent(.window) == nil)
    do { let v = s.shouldSend(.window, ready: false, nowMs: 0); #expect(v) }
    do { let v = s.shouldSend(.module, ready: true, nowMs: 0); #expect(v) }
    do { let v = s.shouldSend(.window, ready: false, nowMs: 1); #expect(!v) }
    s.reset()
    #expect(s.lastSent(.module) == nil)
    do { let v = s.shouldSend(.window, ready: false, nowMs: 2); #expect(v) }
  }

  // MARK: identyfikator widza i ciało

  @Test func identyfikatorWidza() {
    #expect(ViewerLeaseRule.viewerId(for: .window, random: 0) == "mo-window-0000000000000000")
    #expect(ViewerLeaseRule.viewerId(for: .module, random: .max) == "mo-module-ffffffffffffffff")
    #expect(ViewerLeaseRule.viewerId(for: .window, random: 0xabc) == "mo-window-0000000000000abc")
    for s in BoardSurface.allCases {
      for r: UInt64 in [0, 1, 0xdead_beef, .max] {
        let id = ViewerLeaseRule.viewerId(for: s, random: r)
        #expect(ViewerLeaseRule.isValidViewerId(id, for: s))
        #expect((16...128).contains(id.utf8.count))
      }
    }
    #expect(!ViewerLeaseRule.isValidViewerId("mo-window-0000000000000abc", for: .module))
    #expect(!ViewerLeaseRule.isValidViewerId("mo-window-0000000000000ABC", for: .window))
    #expect(!ViewerLeaseRule.isValidViewerId("mo-window-000000000000abc", for: .window))
    #expect(!ViewerLeaseRule.isValidViewerId("mo-window-0000000000000abc\n", for: .window))
    #expect(ViewerLeaseRule.storageKey(.window) != ViewerLeaseRule.storageKey(.module))
  }

  @Test func identyfikatorTrwalyWMagazynie() {
    let m = PamiecFlag()
    var calls = 0
    let next: () -> UInt64 = { calls += 1; return UInt64(calls) * 0x1111 }
    let w1 = ViewerLeaseRule.storedViewerId(.window, storage: m, random: next)
    let w2 = ViewerLeaseRule.storedViewerId(.window, storage: m, random: next)
    #expect(w1 == w2 && calls == 1)                                          // losowany raz
    let mod = ViewerLeaseRule.storedViewerId(.module, storage: m, random: next)
    #expect(mod != w1 && mod.hasPrefix("mo-module-") && calls == 2)
    m.set("zepsuty", forKey: ViewerLeaseRule.storageKey(.window))
    let w3 = ViewerLeaseRule.storedViewerId(.window, storage: m, random: next)
    #expect(w3 != "zepsuty" && ViewerLeaseRule.isValidViewerId(w3, for: .window) && calls == 3)
    #expect(m.object(forKey: ViewerLeaseRule.storageKey(.window)) as? String == w3)
  }

  @Test func cialoPostApiViewer() throws {
    for ready in [true, false] {
      let body = ViewerLeaseRule.body(viewerId: "mo-window-0000000000000abc", ready: ready)
      let o = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(Set(o.keys) == ["viewerId", "ready"])
      #expect(o["viewerId"] as? String == "mo-window-0000000000000abc")
      let n = try #require(o["ready"] as? NSNumber)
      #expect(CFGetTypeID(n) == CFBooleanGetTypeID() && n.boolValue == ready)   // demon: typeof ready === "boolean"
    }
  }

  /// `VIEWER_ID_RE` z `core/packages/daemon/src/core/dock-server.ts` (gdy repo `core` jest obok).
  @Test func identyfikatorPrzechodziVIEWER_ID_RE() throws {
    let f = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("core/packages/daemon/src/core/dock-server.ts")
    guard let src = try? String(contentsOf: f, encoding: .utf8) else {
      print("ViewerLeaseTests.identyfikatorPrzechodziVIEWER_ID_RE: brak ../core — pominięte")
      return
    }
    let decl = try #require(src.components(separatedBy: "\n").first { $0.contains("const VIEWER_ID_RE = /") })
    let body = try #require(decl.range(of: #"/\^.*\$/"#, options: .regularExpression).map { String(decl[$0]).dropFirst().dropLast() })
    #expect(body == "^[A-Za-z0-9_-]{16,128}$")
    let re = try NSRegularExpression(pattern: String(body))
    for s in BoardSurface.allCases {
      let id = ViewerLeaseRule.viewerId(for: s, random: 0x0123_4567_89ab_cdef)
      #expect(re.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil, "\(id)")
    }
    #expect(src.contains("viewerTimeoutMs ?? 20_000"))                      // lease 20 s > odnowienie 8 s
  }
}
