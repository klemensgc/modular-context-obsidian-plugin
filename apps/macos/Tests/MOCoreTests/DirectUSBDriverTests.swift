// Wykonawca sesji DirectUSB na atrapie (WP2-19; D3 v2 §8.1/§8.4, K0-35, K0-35b; E04-SUMMARY „Profil transportu”):
// utrata urządzenia → `recovering` → nowa sesja (z odstępem 1,5 s, E10-lite), odłączenie → `absent` → ponowne
// podłączenie = nowa sesja po stabilizacji, błąd uwierzytelnienia → `fault` → powrót do Compat (raz), jedna klatka
// w locie — druga czeka (najnowsza zastępuje oczekującą), asercja klatki 720 × 720 baseline 4:2:0 przed kolejką,
// `close` zwalnia urządzenie i odrzuca spóźnione statusy i zegary. Wszystko na `FakeUSBLink` i wykonawcy ręcznym
// (bez wątków, bez sleep); jeden test dymny na prawdziwych kolejkach Dispatch. Wyłączność (`ensureExclusive`) —
// zawsze atrapa: żadnego zatrzymywania UsbDisplay, `launchctl`, `kill` ani IOUSBHost.
import Foundation
import Testing
@testable import MOCore

@Suite struct DirectUSBDriverTests {
  static let px = PixelSize(width: 720, height: 720)
  static let pre: [USBLinkOp] = [.enumerate, .open, .setConfiguration, .claim, .controlIn]
  let j40 = DUSB.jpeg(size: 40_000)
  let j30 = DUSB.jpeg(size: 30_000)
  let j20 = DUSB.jpeg(size: 20_000)

  func streaming(_ h: DriverHarness = DriverHarness()) throws -> DriverHarness {
    h.open()
    #expect(h.driver.report.state == .authenticated)
    try h.submit(j40)
    #expect(h.driver.report.state == .streaming)
    return h
  }

  // MARK: ścieżka szczęśliwa

  @Test func openToSesjaNaKolejceIPierwszaKlatkaToStreaming() throws {
    let h = DriverHarness()
    h.driver.open(h.device)
    #expect(h.fake.calls.isEmpty)  // nic na wątku właściciela: sesja idzie na kolejce
    h.ex.run()
    #expect(h.states == [.detected, .claimed, .authenticated])
    #expect(Array(h.fake.calls.prefix(5)) == Self.pre)
    #expect(h.fake.configured == 1 && h.fake.claimed == 0 && h.fake.authComplete)
    #expect(h.fake.controlInRequests == [[0xC0, 0, 0, 0, 256]])
    #expect(h.exclusiveCalls == 1)
    try h.submit(j40)
    #expect(h.states.last == .streaming)
    #expect(Array(h.fake.outWrites.dropFirst(4)) == [20, 16384, 16384, 7232])  // K0-35a: kawałki 16 KB
    #expect(h.fake.frames.map { [Int($0.frameID), $0.length, Int($0.mediaFormat)] } == [[0, 40_000, 0x10]])
    let r = h.driver.report
    #expect(r.device == h.device && r.params == "v5 chip128 fmt0x10 720×720@60" && r.lastError == nil)
    #expect(h.fallbacks.isEmpty)
    #expect(h.ex.pendingTasks == 0)
  }

  @Test func klatkaPrzedUwierzytelnieniemCzekaNaAuthenticated() throws {
    let h = DriverHarness()
    h.driver.open(h.device)
    try h.driver.submit(j40, pixels: Self.px)  // przed wykonaniem sesji
    #expect(h.fake.calls.isEmpty)
    h.ex.run()
    #expect(h.fake.frames.map(\.length) == [40_000])
    #expect(h.states == [.detected, .claimed, .authenticated, .streaming])
  }

  @Test func ponowneOpenZywejSesjiBezSkutku() throws {
    let h = try streaming()
    h.driver.open(h.device)
    h.ex.run()
    #expect(h.fake.count(.open) == 1)
    #expect(h.driver.report.state == .streaming)
    #expect(h.logs.contains { $0.contains("bez skutku") })
  }

  // MARK: jedna klatka w locie

  @Test func jednaKlatkaWLocieDrugaCzeka() throws {
    let h = DriverHarness()
    h.open()
    var fired = false
    var framesAtHook = -1
    h.hooked.beforeBulkWrite = { [j30] _, data in
      guard !fired, data.count == 16_384 else { return }  // pierwszy kawałek JPEG pierwszej klatki
      fired = true
      framesAtHook = h.fake.frames.count
      try h.driver.submit(j30, pixels: Self.px)  // druga klatka w trakcie pierwszej → czeka
    }
    try h.submit(j40)
    #expect(fired && framesAtHook == 0)
    // Druga zaczyna się dopiero po ostatnim kawałku pierwszej (nagłówek 20 B po 7232 B), bez przeplotu.
    #expect(Array(h.fake.outWrites.dropFirst(4)) == [20, 16384, 16384, 7232, 20, 16384, 13616])
    #expect(h.fake.frames.map { [Int($0.frameID), $0.length] } == [[0, 40_000], [1, 30_000]])
    #expect(h.driver.framesSent == 2)
    #expect(!h.fake.desync)
    #expect(h.ex.pendingTasks == 0)
  }

  @Test func najnowszaZastepujeOczekujacaNigdyKolejka() throws {
    let h = DriverHarness()
    h.open()
    var fired = false
    h.hooked.beforeBulkWrite = { [j30, j20] _, data in
      guard !fired, data.count == 16_384 else { return }
      fired = true
      try h.driver.submit(j30, pixels: Self.px)  // czeka…
      try h.driver.submit(j20, pixels: Self.px)  // …i zostaje zastąpiona najnowszą (nigdy nie wychodzi)
    }
    try h.submit(j40)
    #expect(h.fake.frames.map(\.length) == [40_000, 20_000])
    #expect(h.driver.framesSent == 2)  // zastąpiona nie liczy się jako wysłana
    #expect(Array(h.fake.outWrites.dropFirst(4)) == [20, 16384, 16384, 7232, 20, 16384, 3616])
    #expect(h.driver.report.state == .streaming)
  }

  // MARK: odzysk i utrata urządzenia

  @Test func bladTransferuToRecoveringPoOdstepieNowaSesjaIPonownaKlatka() throws {
    let h = try streaming()
    // Zapis nr +2 = pierwszy kawałek JPEG klatki 30 KB → kIOReturnIOError (nie „zniknięcie”).
    h.fake.faults[.init(.bulkWrite, h.fake.count(.bulkWrite) + 2)] = .error
    try h.submit(j30)
    #expect(h.driver.report.state == .recovering(attempt: 1))
    #expect(!h.fake.handleOpen)  // stary uchwyt zwolniony od razu
    let calls = h.fake.calls.count
    h.ex.advance(ms: 1499)  // E10-lite: ~1,5 s stabilizacji przed nową sesją
    #expect(h.fake.calls.count == calls)
    h.ex.advance(ms: 1)
    #expect(h.fake.count(.open) == 2 && h.fake.count(.setConfiguration) == 2)
    #expect(h.fake.controlInRequests.count == 2)  // parametry w nowej sesji przed AUTH (E05)
    #expect(h.driver.report.state == .streaming)  // klatka, która przepadła, idzie ponownie po odzysku
    #expect(h.fake.frames.map(\.length) == [40_000, 30_000])
    #expect(h.states == [.detected, .claimed, .authenticated, .streaming, .recovering(attempt: 1), .claimed, .authenticated, .streaming])
    #expect(h.exclusiveCalls == 2)  // wyłączność przed każdą próbą sesji
    #expect(h.driver.framesSent == 2)  // klatka przerwana błędem się nie liczy
    #expect(h.fallbacks.isEmpty)
  }

  @Test func utrataUchwytuPrzyUrzadzeniuWRejestrzeToRecoveringINowaSesja() throws {
    // Wybudzenie = jak unplug (E10-lite), ale urządzenie wciąż w rejestrze: kIOReturnNotResponding bez odłączenia.
    let h = try streaming()
    let n = h.hooked.bulkWrites
    h.hooked.beforeBulkWrite = { i, _ in
      if i == n + 1 { throw USBLinkError(.bulkWrite, IOReturnCode.notResponding) }
    }
    try h.submit(j30)
    #expect(h.driver.report.state == .recovering(attempt: 1))
    #expect(!h.states.contains(.absent))  // koordynator nie zapomina urządzenia
    #expect(!h.fake.handleOpen)
    h.ex.advance(ms: 1500)
    #expect(h.fake.count(.open) == 2)
    #expect(h.driver.report.state == .streaming)
    #expect(Array(h.states.suffix(5)) == [.recovering(attempt: 1), .detected, .claimed, .authenticated, .streaming])
    #expect(h.fake.frames.map(\.length) == [40_000, 30_000])
  }

  @Test func powtarzanaUtrataUchwytuPrzyObecnymUrzadzeniuKonczySieFault() throws {
    let h = DriverHarness()
    h.hooked.beforeBulkWrite = { _, _ in throw USBLinkError(.bulkWrite, IOReturnCode.notResponding) }
    h.open()
    #expect(h.driver.report.state == .recovering(attempt: 1))
    for k in 2...3 {
      h.ex.advance(ms: 1500)
      #expect(h.driver.report.state == .recovering(attempt: k))
    }
    h.ex.advance(ms: 1500)
    #expect(h.driver.report.state == .fault(.protocolError("gone-while-present")))
    #expect(h.fallbacks == [.protocolError("gone-while-present")])
    #expect(h.fake.count(.open) == 4)
    h.ex.advance(ms: 60_000)  // bez restartów w ciemno
    #expect(h.fake.count(.open) == 4 && h.fallbacks.count == 1 && h.ex.pendingTasks == 0)
  }

  @Test func uwierzytelnienieDzialaAKazdaKlatkaPadaToFaultPoTrzechOdzyskach() throws {
    // D3 §8.4 pkt 6: próba odzysku = kroki 2–5 (do pierwszej udanej klatki), więc samo `authenticated` serii nie
    // zeruje — bez tego cykl „AUTH → klatka pada → odzysk co 1,5 s” trwałby w nieskończoność.
    let h = DriverHarness()
    h.hooked.beforeBulkWrite = { _, data in
      if data.count == 16_384 { throw USBLinkError(.bulkWrite, IOReturnCode.ioError) }  // kawałek JPEG, nigdy AUTH
    }
    h.open()
    try h.submit(j40)
    #expect(h.driver.report.state == .recovering(attempt: 1))
    for _ in 1...3 {
      h.ex.advance(ms: 1500)  // odzysk udany (AUTH), ponowiona klatka znów pada
    }
    let fault = DirectUSBFault.protocolError("usb.bulkWrite:frame_payload")
    #expect(h.driver.report.state == .fault(fault))
    #expect(h.fallbacks == [DisplayFault(fault)])
    #expect(h.fake.count(.open) == 4 && !h.fake.handleOpen)
    #expect(h.driver.framesSent == 0)
    h.ex.advance(ms: 60_000)
    #expect(h.fake.count(.open) == 4 && h.ex.pendingTasks == 0 && h.fallbacks.count == 1)
  }

  @Test func odlaczenieToAbsentAPonownePodlaczenieToNowaSesjaPoOdstepie() throws {
    let h = try streaming()
    h.driver.deviceRemoved(registryID: 0xDEAD)  // spóźnione powiadomienie po innym uchwycie: bez skutku
    h.ex.run()
    #expect(h.driver.report.state == .streaming)
    h.fake.unplug()
    h.driver.deviceRemoved(registryID: h.device.registryID)  // kIOMessageServiceIsTerminated
    h.ex.run()
    #expect(h.driver.report.state == .absent)
    #expect(!h.fake.handleOpen)
    h.fake.replug()
    let calls = h.fake.calls.count
    h.driver.open(h.device)  // koordynator: obecność → enumeracja → nowe `open`
    h.ex.run()
    #expect(h.driver.report.state == .detected)  // odstęp stabilizacji po utracie, jeszcze bez USB
    #expect(h.fake.calls.count == calls)
    h.ex.advance(ms: 1500)
    #expect(h.fake.count(.open) == 2 && h.fake.controlInRequests.count == 2 && h.fake.authComplete)
    #expect(h.driver.report.state == .streaming)  // ostatnia klatka na świeżo zasilonym panelu
    #expect(h.fake.frames.count == 2)
    #expect(h.fallbacks.isEmpty)
  }

  @Test func zniknieciePrzyZapisieBezUrzadzeniaWRejestrzeToAbsent() throws {
    let h = try streaming()
    h.fake.faults[.init(.bulkWrite, h.fake.count(.bulkWrite) + 1)] = .gone  // atrapa „odłącza się” przy zapisie
    try h.submit(j30)
    #expect(h.driver.report.state == .absent)
    #expect(!h.states.contains(.recovering(attempt: 1)))
    let calls = h.fake.calls.count
    h.ex.advance(ms: 60_000)
    #expect(h.fake.calls.count == calls)  // czeka na nowe pojawienie się (koordynator), nie odpytuje USB
  }

  // MARK: powrót do Compat

  @Test func bladUwierzytelnieniaPoProbachOdzyskuToFaultIPowrotDoCompat() throws {
    let f = DUSB.fake()
    f.phase1Mode = .wrong
    let h = DriverHarness(fake: f)
    h.open()
    #expect(h.driver.report.state == .recovering(attempt: 1))
    for k in 2...3 {
      h.ex.advance(ms: 1500)
      #expect(h.driver.report.state == .recovering(attempt: k))
    }
    h.ex.advance(ms: 1500)
    let fault = DirectUSBFault.protocolError("auth1:RESPONSE_MISMATCH")
    #expect(h.driver.report.state == .fault(fault))
    #expect(h.fallbacks == [DisplayFault(fault)])
    #expect(!f.handleOpen && f.count(.open) == 4)
    let calls = f.calls.count
    h.ex.advance(ms: 60_000)
    #expect(f.calls.count == calls && h.fallbacks.count == 1 && h.ex.pendingTasks == 0)
    // Stan po `fault` mówi, czemu — bez treści transferu (etap i powód).
    #expect(h.driver.report.lastError == "auth faza 1: RESPONSE_MISMATCH")
    // Klatka przy `fault` czeka (nie idzie na USB); koordynator i tak przełącza na Compat.
    try h.submit(j40)
    #expect(f.calls.count == calls)
  }

  @Test func zlyKluczToNatychmiastFaultIPowrot() throws {
    var c = DUSB.testAuth()
    c.publicKey = try RSAPublicKey(pem: Fx.test1024SPKIPEM)
    let h = DriverHarness(auth: c)
    h.open()
    #expect(h.driver.report.state == .fault(.protocolError("auth-config")))
    #expect(h.fallbacks == [.protocolError("auth-config")])
    #expect(h.fake.count(.open) == 1 && !h.fake.handleOpen)
  }

  @Test func busyUsbDisplayINieznanyToPowrotStaryEkranikBez() {
    for (owner, back) in [("UsbDisplay", true), ("Ekranik (stary)", false), ("przerwane", false)] {
      let h = DriverHarness()
      h.ownership = .busy(owner: owner)
      h.open()
      #expect(h.driver.report.state == .busy(owner: owner))
      #expect(h.fallbacks == (back ? [.unknown("busy:\(owner)")] : []))
      #expect(h.fake.count(.open) == 0)  // wyłączność przed `open`
    }
    let f = DUSB.fake()
    f.heldByOther = true  // interfejs 0 trzyma inny proces → kIOReturnExclusiveAccess
    let h = DriverHarness(fake: f)
    h.open()
    #expect(h.driver.report.state == .busy(owner: "nieznany"))
    #expect(h.fallbacks == [.unknown("busy:nieznany")])
    #expect(!f.handleOpen)
  }

  @Test func regulaPowrotu() {
    #expect(DirectUSBFallback.reason(for: .fault(.timeout(stage: "auth1_read"))) == .timeout(stage: "auth1_read"))
    #expect(DirectUSBFallback.reason(for: .fault(.accessDenied(code: IOReturnCode.notPrivileged))) == .accessDenied(code: IOReturnCode.notPrivileged))
    #expect(DirectUSBFallback.reason(for: .busy(owner: "Ekranik (stary)")) == nil)
    for s: DirectUSBState in [.absent, .detected, .claimed, .authenticated, .streaming, .recovering(attempt: 2)] {
      #expect(DirectUSBFallback.reason(for: s) == nil)
    }
  }

  // MARK: close i epoki

  @Test func closeWTrakcieOdzyskuZwalniaIOdrzucaSpoznioneZegary() throws {
    let h = try streaming()
    h.fake.faults[.init(.bulkWrite, h.fake.count(.bulkWrite) + 1)] = .timeout
    try h.submit(j30)
    #expect(h.driver.report.state == .recovering(attempt: 1))
    let calls = h.fake.calls.count
    let delivered = h.states.count
    h.driver.close()
    #expect(h.driver.report == .idle && !h.driver.isOpen)
    #expect(h.tokens.allSatisfy { $0.isCancelled })
    h.ex.advance(ms: 10_000)
    #expect(h.fake.calls.count == calls)  // zegar odzysku starej sesji nic nie robi
    #expect(h.states.count == delivered && h.fallbacks.isEmpty)
    #expect(throws: DirectUSBError.state(verb: "sendFrame", state: "closed")) {
      try h.driver.submit(self.j40, pixels: Self.px)
    }
    h.driver.close()  // idempotentne
    #expect(h.fake.calls.count == calls)
  }

  @Test func closeZwalniaUrzadzenieSynchronicznie() throws {
    let h = try streaming()
    #expect(h.fake.handleOpen)
    let syncs = h.ex.syncCalls
    h.driver.close()
    #expect(h.ex.syncCalls == syncs + 1)  // na kolejce sesji, po powrocie zwolnione (K0-35)
    #expect(!h.fake.handleOpen && h.fake.claimed == nil)
    #expect(h.fake.calls.last == .close)
  }

  @Test func dostawyStarejSesjiPoCloseOdrzucone() {
    let h = DriverHarness()
    h.driver.open(h.device)
    h.ex.run(deliver: false)  // sesja zestawiona, statusy jeszcze w drodze do wątku właściciela
    #expect(h.fake.authComplete)
    h.driver.close()
    h.ex.flush()
    #expect(h.states.isEmpty && h.driver.report == .idle)
    #expect(!h.fake.handleOpen)
  }

  @Test func closeIPonowneOpenUniewazniajaTokenWylacznosci() throws {
    let h = DriverHarness()
    h.open()
    #expect(h.tokens.count == 1 && !h.tokens[0].isCancelled)
    h.driver.close()
    #expect(h.tokens[0].isCancelled)
    h.open()  // po close bez utraty: bez odstępu
    #expect(h.tokens.count == 2 && !h.tokens[1].isCancelled)
    #expect(h.driver.report.state == .authenticated)
    #expect(h.fake.count(.open) == 2)
  }

  // MARK: asercja klatki (K0-35b)

  @Test func klatkaPozaProfilemOdrzuconaPrzedKolejka() throws {
    let h = DriverHarness()
    h.open()
    let writes = h.fake.count(.bulkWrite)
    let big = DUSB.jpeg(width: 800, height: 800, size: 30_000)
    #expect(throws: DirectUSBError.frame("PIXELS_800x800")) {
      try h.driver.submit(big, pixels: PixelSize(width: 800, height: 800))
    }
    #expect(throws: DirectUSBError.frame("SIZE_800x800")) { try h.driver.submit(big, pixels: Self.px) }
    #expect(throws: DirectUSBError.frame("NO_EOI")) { try h.driver.submit(self.j40.dropLast(2), pixels: Self.px) }
    #expect(throws: DirectUSBError.frame("EMPTY")) { try h.driver.submit(Data(), pixels: Self.px) }
    h.ex.run()
    #expect(h.fake.count(.bulkWrite) == writes && h.ex.pendingTasks == 0)
    #expect(h.driver.report.state == .authenticated)
  }

  // MARK: status dla koordynatora (K0-35b) i kody IOReturn

  @Test func statusTransportuJedenDoJednego() {
    let panel = Self.px
    let cases: [(DirectUSBState, Bool)] = [
      (.absent, false), (.detected, false), (.busy(owner: "UsbDisplay"), false), (.claimed, false),
      (.authenticated, true), (.streaming, true), (.recovering(attempt: 2), true),
      (.fault(.timeout(stage: "auth1_read")), false),
    ]
    for (st, offscreen) in cases {
      let s = DirectUSBReport(state: st, framesSent: 7, lastError: "frame_payload: usb.bulkWrite 0xe00002d6 po 0 B")
        .transportStatus(panel: panel)
      #expect(s.state == DisplayLinkState(st))
      #expect(s.surface == (offscreen ? .offscreen(pixels: panel) : .none))
      #expect(s.diagnostics["backend"] == "direct" && s.diagnostics["frames"] == "7")
      #expect(s.diagnostics["error"]?.contains("0xe00002d6") == true)
    }
  }

  @Test func kodyIOReturnBezZmian() {
    let host = "IOUSBHostErrorDomain"
    // NSError.code z IOReturn bywa ujemnym Int (0xE00002C5 jako Int32) albo dodatnim (UInt32 rozszerzony) — bity te same.
    #expect(IOReturnBridge.code(domain: host, code: Int(IOReturnCode.exclusiveAccess), hostDomain: host) == IOReturnCode.exclusiveAccess)
    #expect(IOReturnBridge.code(domain: host, code: 0xE000_02D6, hostDomain: host) == IOReturnCode.timeout)
    #expect(IOReturnBridge.code(domain: host, code: 0xE000_5000, hostDomain: host) == IOReturnCode.pipeStalled)
    #expect(IOReturnBridge.code(domain: "NSMachErrorDomain", code: Int(IOReturnCode.noDevice), hostDomain: host) == IOReturnCode.noDevice)
    #expect(IOReturnBridge.code(domain: "Foundation._GenericObjCError", code: 0, hostDomain: host) == IOReturnCode.error)
    #expect(USBLinkError(.claim, IOReturnBridge.code(domain: host, code: 0xE000_02C5, hostDomain: host)).isExclusive)
    #expect(USBLinkError(.bulkWrite, IOReturnBridge.code(domain: host, code: 0xE000_02ED, hostDomain: host)).isGone)
  }

  // MARK: prawdziwe kolejki (dymny)

  @Test func prawdziweKolejkiDispatchBezZakleszczenia() throws {
    let owner = DispatchQueue(label: "test.wp2-19.owner")
    let ex = DispatchDirectUSBExecutor(label: "test.wp2-19.session", owner: owner)
    let f = DUSB.fake()
    let d = DirectUSBDriver(
      link: f, executor: ex, auth: DUSB.testAuth(), ensureExclusive: { _ in .free }, devices: { [] })
    let ready = DispatchSemaphore(value: 0)
    let streaming = DispatchSemaphore(value: 0)
    d.onStatus = { r in
      if r.state == .authenticated { ready.signal() }
      if r.state == .streaming { streaming.signal() }
    }
    owner.sync { d.open(f.info) }
    #expect(ready.wait(timeout: .now() + 10) == .success)
    try owner.sync {
      for _ in 0..<5 { try d.submit(self.j40, pixels: Self.px) }
    }
    #expect(streaming.wait(timeout: .now() + 10) == .success)
    owner.sync { d.close() }  // `sync` z kolejką sesji: po powrocie urządzenie zwolnione
    #expect(!f.handleOpen)
    #expect((1...5).contains(f.frames.count) && !f.desync)
    #expect(!ex.isOnQueue)
  }
}

@Suite struct JPEGFrameCheckTests {
  static let panel = PixelSize(width: 720, height: 720)

  func check(_ d: Data) throws {
    try JPEGFrameCheck.validate(d, pixels: Self.panel, panel: Self.panel, maxBytes: 4 * 1024 * 1024)
  }

  /// JPEG z markerów: SOI, opcjonalny APP0, SOFn z próbkowaniem, SOS, dane, EOI.
  func jpeg(sof: UInt8 = 0xC0, w: Int = 720, h: Int = 720, sampling: [UInt8] = [0x22, 0x11, 0x11], app0: Bool = true)
    -> Data
  {
    var b: [UInt8] = [0xFF, 0xD8]
    if app0 { b += [0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0] }
    b += [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x01]  // szczątkowy DQT (długość 4) — parser go przeskakuje
    b += [0xFF, sof, 0x00, UInt8(8 + 3 * sampling.count), 8, UInt8(h >> 8), UInt8(h & 0xFF), UInt8(w >> 8), UInt8(w & 0xFF)]
    b += [UInt8(sampling.count)]
    for (i, s) in sampling.enumerated() { b += [UInt8(i + 1), s, 0] }
    b += [0xFF, 0xDA, 0x00, 0x08, 1, 1, 0, 0, 0x3F, 0x00] + [0x12, 0x34, 0x56] + [0xFF, 0xD9]
    return Data(b)
  }

  @Test func baseline420Dokladnie720Przechodzi() throws {
    try check(jpeg())
    try check(jpeg(app0: false))
    try check(DUSB.jpeg(size: 40_000))
    #expect(JPEGFrameCheck.info(jpeg()) == JPEGFrameInfo(sof: 0xC0, width: 720, height: 720, sampling: [0x22, 0x11, 0x11]))
  }

  @Test func odrzucaInnyRozmiarProgresywnyIProbkowanie() {
    #expect(throws: DirectUSBError.frame("SIZE_800x800")) { try check(jpeg(w: 800, h: 800)) }
    #expect(throws: DirectUSBError.frame("SIZE_720x719")) { try check(jpeg(h: 719)) }
    #expect(throws: DirectUSBError.frame("NOT_BASELINE")) { try check(jpeg(sof: 0xC2)) }
    #expect(throws: DirectUSBError.frame("NOT_BASELINE")) { try check(jpeg(sof: 0xC1)) }
    #expect(throws: DirectUSBError.frame("SAMPLING")) { try check(jpeg(sampling: [0x11, 0x11, 0x11])) }  // 4:4:4
    #expect(throws: DirectUSBError.frame("SAMPLING")) { try check(jpeg(sampling: [0x21, 0x11, 0x11])) }  // 4:2:2
    #expect(throws: DirectUSBError.frame("SAMPLING")) { try check(jpeg(sampling: [0x22])) }  // skala szarości
  }

  @Test func odrzucaUszkodzone() {
    #expect(throws: DirectUSBError.frame("EMPTY")) { try check(Data()) }
    #expect(throws: DirectUSBError.frame("NO_SOI")) { try check(Data([0x00, 0xD8, 0xFF, 0xD9])) }
    #expect(throws: DirectUSBError.frame("NO_EOI")) { try check(jpeg().dropLast(1)) }
    #expect(throws: DirectUSBError.frame("NO_SOF")) { try check(Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 0xFF, 0xD9])) }
    #expect(throws: DirectUSBError.frame("NO_SOF")) { try check(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x7F, 0xFF, 0xFF, 0xD9])) }  // urwany segment
    #expect(throws: DirectUSBError.frame("TOO_LARGE")) {
      try JPEGFrameCheck.validate(jpeg(), pixels: Self.panel, panel: Self.panel, maxBytes: 16)
    }
    #expect(JPEGFrameCheck.info(Data([0xFF, 0xD8])) == nil)
  }

  @Test func bajtyWypelnieniaIMarkeryBezDlugosci() throws {
    var b = [UInt8](jpeg(app0: false))
    b.insert(contentsOf: [0xFF, 0xFF, 0xFF, 0xD0], at: 2)  // wypełnienie + RST0 przed DQT
    try check(Data(b))
  }
}
