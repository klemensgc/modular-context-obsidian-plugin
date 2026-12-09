// Koordynator transportu obrazu na atrapach (WP2-11, D3 v2 §8.1–8.2, §3.7, §14.2, K0-35): nigdy dwa aktywne
// backendy; przełączenie czeka na potwierdzenie `close`; drugi `open` przed potwierdzeniem odrzucony; `retry` tylko
// z `fault`/`busy`; status od nie-właściciela ignorowany; `stop` z potwierdzeniem; wybór niezarejestrowanego
// backendu → Compat; uśpienie/wybudzenie. Dwie warstwy: czysty automat `CoordinatorPolicy` (efekty co do sztuki)
// i wykonawca `CoordinatorRunner` nad atrapami transportów (`FakeDisplayTransport`: trzymanie urządzenia do
// potwierdzenia `close`, błędy `open`), plus losowe przebiegi z niezmiennikami. Bez AppKit, IOKit i USB.
import Foundation
import Testing
@testable import MOCore

private typealias Policy = CoordinatorPolicy
private let compat = DisplayTransportKind.usbDisplayCompat
private let direct = DisplayTransportKind.directUSB
private let dev1 = DisplayDeviceInfo(registryID: 0x1_0000_0001, bcdDevice: 0x0200, locationID: 0x0100_0000)
private let dev2 = DisplayDeviceInfo(registryID: 0x1_0000_0002, bcdDevice: 0x0200, locationID: 0x0200_0000)

private func st(_ s: DisplayLinkState, _ surface: DisplaySurface = .none) -> DisplayTransportStatus {
  DisplayTransportStatus(state: s, surface: surface)
}

/// Zdarzenie bez skutku: werdykt `ignored` i zero efektów.
private func noop(_ r: (Policy.Verdict, [Policy.Effect])) -> Bool { r.0 == .ignored && r.1.isEmpty }

/// Efekty bez linii dziennika (te sprawdzane osobno).
private func core(_ fx: [Policy.Effect]) -> [Policy.Effect] {
  fx.filter { if case .log = $0 { return false } else { return true } }
}

/// Automat z właścicielem `kind`, który otworzył `device` i jest w stanie `state`.
private func policy(owner kind: DisplayTransportKind = compat, device: DisplayDeviceInfo = dev1,
                    state: DisplayLinkState = .streaming, available: Set<DisplayTransportKind> = [compat, direct]) -> Policy {
  var p = Policy(available: available)
  _ = p.handle(.start(kind))
  _ = p.handle(.enumerated(kind, [device]))
  _ = p.handle(.status(kind, st(state)))
  return p
}

private let allStates: [DisplayLinkState] = [
  .absent, .detected, .busy(owner: "UsbDisplay"), .busy(owner: "Ekranik (stary)"), .busy(owner: "nieznany"),
  .claimed, .authenticated, .streaming, .recovering(attempt: 1), .recovering(attempt: 3),
  .fault(.driverMissing), .fault(.driverOutdated(found: "1.1.0", need: "1.2.0")), .fault(.screenMissing(seconds: 20)),
  .fault(.accessDenied(code: Int32(bitPattern: 0xE000_02C1))), .fault(.protocolError("params")),
  .fault(.timeout(stage: "auth1_read")), .fault(.unknown("x")),
]

// MARK: - atrapy transportów i wykonawca

/// Atrapa transportu widziana przez `CoordinatorRunner.Port`: urządzenie trzymane od udanego `open` do potwierdzenia
/// `close` (przy `autoConfirm == false` potwierdza dopiero test).
final class FakeDisplayTransport {
  let kind: DisplayTransportKind
  var devices: [DisplayDeviceInfo] = []
  var holding = false
  var opens: [DisplayDeviceInfo] = []
  var enumerations = 0
  var closes = 0
  var openError: Error?
  var autoConfirm = true
  var pendingConfirm: (() -> Void)?

  init(_ kind: DisplayTransportKind) { self.kind = kind }
}

final class CoordinatorRig {
  var fakes: [DisplayTransportKind: FakeDisplayTransport] = [:]
  var runner: CoordinatorRunner!
  var lines: [String] = []
  var surfaces: [(DisplayTransportKind?, DisplayTransportStatus)] = []
  var published: [CoordinatorSnapshot] = []
  /// Naruszenia wykluczania (port `open` przy trzymającym urządzenie innym backendzie).
  var violations: [String] = []
  var maxHolding = 0

  init(registered: [DisplayTransportKind] = [compat, direct]) {
    for k in registered { fakes[k] = FakeDisplayTransport(k) }
    let port = CoordinatorRunner.Port(
      enumerate: { [unowned self] k in
        let f = self.fakes[k]!
        f.enumerations += 1
        return f.devices
      },
      open: { [unowned self] k, d in
        let f = self.fakes[k]!
        if let other = self.fakes.values.first(where: { $0.holding && $0.kind != k }) {
          self.violations.append("open \(k.logName) przy trzymającym \(other.kind.logName)")
        }
        if let e = f.openError { throw e }
        f.holding = true
        f.opens.append(d)
        self.maxHolding = max(self.maxHolding, self.fakes.values.filter(\.holding).count)
      },
      close: { [unowned self] k, done in
        let f = self.fakes[k]!
        f.closes += 1
        let confirm = { f.holding = false; done() }
        if f.autoConfirm { confirm() } else { f.pendingConfirm = confirm }
      },
      surface: { [unowned self] k, s in self.surfaces.append((k, s)) },
      log: { [unowned self] in self.lines.append($0) })
    runner = CoordinatorRunner(available: Set(registered), port: port)
    runner.onChange = { [unowned self] in self.published.append($0) }
  }

  func confirm(_ k: DisplayTransportKind) {
    let c = fakes[k]!.pendingConfirm
    fakes[k]!.pendingConfirm = nil
    c?()
  }

  var holders: [DisplayTransportKind] { fakes.values.filter(\.holding).map(\.kind).sorted { $0.rawValue < $1.rawValue } }
}

struct TestRNG: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

@Suite struct CoordinatorPolicyTests {

  // MARK: automat — start, enumeracja, otwarcie

  @Test func startAktywujeJedenBackendIEnumeruje() {
    var p = Policy(available: [compat, direct])
    let (v, fx) = p.handle(.start(compat))
    #expect(v == .accepted)
    #expect(p.phase == .active(compat))
    #expect(p.owner == compat)
    #expect(core(fx) == [.enumerate(compat)])
    #expect(fx.contains(.log("display.backend compat — start")))
    // Ponowny start tego samego backendu nic nie robi.
    #expect(noop(p.handle(.start(compat))))
  }

  @Test func enumeracjaOtwieraPierwszeUrzadzenieRaz() {
    var p = Policy(available: [compat])
    _ = p.handle(.start(compat))
    #expect(p.handle(.enumerated(compat, [])).1.isEmpty)            // bez urządzenia nic się nie otwiera
    let (v, fx) = p.handle(.enumerated(compat, [dev1, dev2]))
    #expect(v == .accepted)
    #expect(core(fx) == [.open(compat, dev1)])
    #expect(p.device == dev1)
    // To samo urządzenie dalej obecne: bez drugiego open.
    #expect(core(p.handle(.enumerated(compat, [dev1])).1).isEmpty)
    #expect(core(p.handle(.presenceChanged).1) == [.enumerate(compat)])
  }

  @Test func odlaczenieZapominaUrzadzenieIPonownePodlaczenieOtwieraOdNowa() {
    var p = policy(state: .streaming)
    _ = p.handle(.status(compat, st(.absent)))
    #expect(p.device == nil)
    #expect(core(p.handle(.enumerated(compat, [dev2])).1) == [.open(compat, dev2)])
    // Zniknięcie z enumeracji (bez statusu) też zapomina urządzenie.
    var q = policy(state: .detected)
    #expect(core(q.handle(.enumerated(compat, [])).1).isEmpty)
    #expect(q.device == nil)
    #expect(core(q.handle(.enumerated(compat, [dev1])).1) == [.open(compat, dev1)])
  }

  @Test func statusWlascicielaIdzieDoPaneluTakzeBezZmianyStanu() {
    var p = policy(state: .streaming)
    let s = st(.streaming, .screen(7))
    let (_, fx1) = p.handle(.status(compat, s))
    #expect(core(fx1) == [.surface(compat, s)])
    let (_, fx2) = p.handle(.status(compat, s))
    #expect(fx2 == [.surface(compat, s)])                               // ten sam stan: bez linii, panel tak
    let (_, fx3) = p.handle(.status(compat, st(.detected)))
    #expect(fx3.contains(.log("display.link compat streaming → detected")))
  }

  // MARK: wykluczanie i przełączanie

  @Test func przelaczenieCzekaNaPotwierdzenieClose() {
    var p = policy(owner: compat, state: .streaming)
    let (v, fx) = p.handle(.select(direct))
    #expect(v == .accepted)
    #expect(core(fx) == [.close(compat)])
    #expect(p.phase == .closing(compat, next: direct))
    #expect(p.owner == compat)                                           // stary trzyma urządzenie do potwierdzenia
    #expect(p.active == nil)
    // Przed potwierdzeniem: nic od nowego backendu nie otwiera urządzenia.
    #expect(core(p.handle(.enumerated(direct, [dev1])).1).isEmpty)
    #expect(core(p.handle(.status(direct, st(.streaming))).1).isEmpty)
    #expect(core(p.handle(.presenceChanged).1).isEmpty)
    // Potwierdzenie od innego backendu niż zamykany (spóźnione, obce) nie zwalnia urządzenia.
    #expect(noop(p.handle(.closed(direct))))
    #expect(p.phase == .closing(compat, next: direct))
    // Potwierdzenie → panel bez właściciela, nowy backend enumeruje, dopiero potem open.
    let (_, fx2) = p.handle(.closed(compat))
    #expect(core(fx2) == [.surface(nil, .idle), .enumerate(direct)])
    #expect(p.phase == .active(direct))
    #expect(core(p.handle(.enumerated(direct, [dev1])).1) == [.open(direct, dev1)])
  }

  @Test func drugiOpenPrzedPotwierdzeniemOdrzucony() {
    var p = policy(owner: compat, state: .streaming)
    _ = p.handle(.select(direct))
    // Drugie przełączenie, start, retry, obecność i enumeracja w trakcie zamykania: bez open i bez drugiego close.
    var fx: [Policy.Effect] = []
    for e: Policy.Event in [.select(direct), .start(direct), .retry, .presenceChanged, .enumerated(compat, [dev1]),
                            .enumerated(direct, [dev1]), .status(compat, st(.streaming)), .didWake] {
      fx += core(p.handle(e).1)
    }
    #expect(fx.isEmpty)
    #expect(p.phase == .closing(compat, next: direct))
    // Zmiana celu w trakcie zamykania: tylko zapamiętana (werdykt deferred), wciąż bez efektów.
    let (v, fx2) = p.handle(.select(compat))
    #expect(v == .deferred)
    #expect(core(fx2).isEmpty)
    #expect(p.phase == .closing(compat, next: compat))
    // Jedno potwierdzenie → dokładnie jedna enumeracja ostatniego celu; spóźnione drugie potwierdzenie bez skutku.
    #expect(core(p.handle(.closed(compat)).1) == [.surface(nil, .idle), .enumerate(compat)])
    #expect(noop(p.handle(.closed(compat))))
    #expect(noop(p.handle(.closed(direct))))
  }

  @Test func statusOdNieWlascicielaIgnorowany() {
    var p = policy(owner: compat, state: .detected)
    let before = p.link
    for s in allStates {
      #expect(noop(p.handle(.status(direct, st(s)))))
      #expect(noop(p.handle(.openFailed(direct, .unknown("x")))))
    }
    #expect(p.link == before)
    #expect(p.owner == compat)
  }

  @Test func wyborNiezarejestrowanegoBackenduSpadaNaCompat() {
    var p = Policy(available: [compat])
    let (_, fx) = p.handle(.start(direct))
    #expect(p.phase == .active(compat))
    #expect(fx.contains(.log("display.backend compat — start (direct niedostępny)")))
    #expect(p.selected == direct)
    #expect(p.resolve(direct) == compat)
    #expect(noop(p.handle(.select(direct))))               // już Compat — bez przełączania
    #expect(Policy(available: [compat, direct]).resolve(direct) == direct)
  }

  // MARK: retry

  @Test func retryTylkoZFaultIBusy() {
    for s in allStates {
      var p = policy(state: s)
      let (v, fx) = p.handle(.retry)
      if s.isRetryable {
        #expect(v == .accepted, "\(s)")
        #expect(core(fx) == [.close(compat)], "\(s)")
        #expect(p.phase == .closing(compat, next: compat), "\(s)")
        // Nowy uchwyt: potwierdzenie → enumeracja → open (nowa sesja), mimo że urządzenie to samo.
        #expect(core(p.handle(.closed(compat)).1) == [.surface(nil, .idle), .enumerate(compat)], "\(s)")
        #expect(core(p.handle(.enumerated(compat, [dev1])).1) == [.open(compat, dev1)], "\(s)")
      } else {
        guard case .rejected = v else { Issue.record("retry z \(s) przyjęte"); continue }
        #expect(fx.isEmpty, "\(s)")
        #expect(p.phase == .active(compat), "\(s)")
      }
    }
    var idle = Policy(available: [compat])
    #expect(idle.handle(.retry).1.isEmpty)
  }

  @Test func poFaultNicSieSamoNieOtwiera() {
    var p = Policy(available: [compat])
    _ = p.handle(.start(compat))
    _ = p.handle(.enumerated(compat, [dev1]))
    let (_, fx) = p.handle(.openFailed(compat, .accessDenied(code: 5)))
    #expect(p.link.state == .fault(.accessDenied(code: 5)))
    #expect(core(fx) == [.surface(compat, st(.fault(.accessDenied(code: 5))))])
    // Ta sama enumeracja, obecność, inne urządzenie — bez open (tylko jawne retry).
    #expect(core(p.handle(.enumerated(compat, [dev1])).1).isEmpty)
    #expect(core(p.handle(.presenceChanged).1) == [.enumerate(compat)])
    #expect(core(p.handle(.enumerated(compat, [dev2])).1).isEmpty)
    #expect(core(p.handle(.retry).1) == [.close(compat)])
  }

  // MARK: stop

  @Test func stopZamykaIPotwierdza() {
    var p = policy(state: .streaming)
    #expect(core(p.handle(.stop).1) == [.close(compat)])
    #expect(p.phase == .closing(compat, next: nil))
    #expect(core(p.handle(.stop).1).isEmpty)                            // drugi stop bez drugiego close
    #expect(core(p.handle(.closed(compat)).1) == [.surface(nil, .idle), .stopped])
    #expect(p.phase == .idle)
    #expect(p.owner == nil)
    #expect(p.device == nil)
    #expect(p.link == .idle)
    var idle = Policy(available: [compat])
    #expect(core(idle.handle(.stop).1) == [.stopped])
  }

  @Test func stopWTrakciePrzelaczeniaNieOtwieraNowego() {
    var p = policy(owner: compat)
    _ = p.handle(.select(direct))
    #expect(p.handle(.stop).0 == .deferred)
    #expect(core(p.handle(.closed(compat)).1) == [.surface(nil, .idle), .stopped])
    #expect(p.phase == .idle)
    // Start po stopie w trakcie zamykania: cel wraca (bez otwierania przed potwierdzeniem).
    var q = policy(owner: compat)
    _ = q.handle(.stop)
    #expect(core(q.handle(.start(direct)).1).isEmpty)
    #expect(core(q.handle(.closed(compat)).1) == [.surface(nil, .idle), .enumerate(direct)])
  }

  // MARK: uśpienie i wybudzenie (D3 §3.7)

  @Test func wybudzeniePoStreamingIZFaultToRetry() {
    var p = policy(state: .streaming)
    _ = p.handle(.willSleep)
    _ = p.handle(.status(compat, st(.fault(.timeout(stage: "frame_payload")))))
    #expect(core(p.handle(.didWake).1) == [.close(compat)])
    // Bez streamingu przed uśpieniem: tylko ponowna enumeracja, fault zostaje.
    var q = policy(state: .detected)
    _ = q.handle(.willSleep)
    _ = q.handle(.status(compat, st(.fault(.screenMissing(seconds: 20)))))
    #expect(core(q.handle(.didWake).1) == [.enumerate(compat)])
    // Streaming przed i po: enumeracja, bez zamykania.
    var r = policy(state: .streaming)
    _ = r.handle(.willSleep)
    #expect(core(r.handle(.didWake).1) == [.enumerate(compat)])
    // Flaga uśpienia jednorazowa: kolejne wybudzenie z fault nie ponawia.
    var s = policy(state: .streaming)
    _ = s.handle(.willSleep)
    _ = s.handle(.didWake)
    _ = s.handle(.status(compat, st(.fault(.unknown("x")))))
    #expect(core(s.handle(.didWake).1) == [.enumerate(compat)])
  }

  // MARK: wykonawca na atrapach

  @Test func wykonawcaOtwieraIZamykaWlasciwyTransport() {
    let rig = CoordinatorRig()
    rig.fakes[compat]!.devices = [dev1]
    rig.fakes[direct]!.devices = [dev1]
    #expect(rig.runner.send(.start(compat)) == .accepted)
    #expect(rig.fakes[compat]!.opens == [dev1])
    #expect(rig.holders == [compat])
    #expect(rig.runner.holder == compat)
    rig.runner.send(.status(compat, st(.streaming, .screen(3))))
    #expect(rig.runner.snapshot.status.state == .streaming)
    #expect(rig.surfaces.last?.0 == compat)
    // Przełączenie z natychmiastowym potwierdzeniem: close starego przed open nowego, nigdy dwa naraz.
    rig.runner.send(.select(direct))
    #expect(rig.fakes[compat]!.closes == 1)
    #expect(rig.fakes[direct]!.opens == [dev1])
    #expect(rig.holders == [direct])
    #expect(rig.maxHolding == 1)
    #expect(rig.violations.isEmpty)
    #expect(rig.runner.policy.phase == .active(direct))
    #expect(rig.surfaces.contains { $0.0 == nil && $0.1 == .idle })
  }

  @Test func wykonawcaCzekaNaOdlozonePotwierdzenie() {
    let rig = CoordinatorRig()
    rig.fakes[compat]!.devices = [dev1]
    rig.fakes[direct]!.devices = [dev1]
    rig.fakes[compat]!.autoConfirm = false
    rig.runner.send(.start(compat))
    rig.runner.send(.select(direct))
    #expect(rig.fakes[compat]!.closes == 1)
    #expect(rig.fakes[direct]!.opens.isEmpty)
    #expect(rig.fakes[direct]!.enumerations == 0)
    // Kolejne prośby w czasie czekania: bez drugiego close i bez open.
    #expect(rig.runner.send(.select(direct)) == .ignored)
    rig.runner.send(.presenceChanged)
    rig.runner.send(.retry)
    #expect(rig.fakes[compat]!.closes == 1)
    #expect(rig.fakes[direct]!.opens.isEmpty)
    #expect(rig.holders == [compat])
    rig.confirm(compat)
    #expect(rig.fakes[direct]!.opens == [dev1])
    #expect(rig.holders == [direct])
    #expect(rig.violations.isEmpty)
    // Podwójne potwierdzenie (spóźniony done) nie zmienia niczego.
    rig.confirm(compat)
    #expect(rig.runner.policy.phase == .active(direct))
  }

  @Test func wykonawcaBladOpenToFaultIRetryNowymUchwytem() {
    let rig = CoordinatorRig(registered: [compat])
    rig.fakes[compat]!.devices = [dev1]
    rig.fakes[compat]!.openError = DisplayTransportError.failed(.accessDenied(code: Int32(bitPattern: 0xE000_02E2)))
    rig.runner.send(.start(compat))
    #expect(rig.runner.snapshot.status.state == .fault(.accessDenied(code: Int32(bitPattern: 0xE000_02E2))))
    #expect(rig.fakes[compat]!.opens.isEmpty)
    // Inny błąd niż DisplayTransportError: klasa typu, bez treści.
    struct Obcy: Error {}
    rig.fakes[compat]!.openError = Obcy()
    #expect(rig.runner.send(.retry) == .accepted)
    #expect(rig.fakes[compat]!.closes == 1)
    #expect(rig.runner.snapshot.status.state == .fault(.unknown("Obcy")))
    rig.fakes[compat]!.openError = nil
    #expect(rig.runner.send(.retry) == .accepted)
    #expect(rig.fakes[compat]!.opens == [dev1])
    #expect(rig.runner.send(.retry) != .accepted)                       // po udanym open: stan absent, nie fault
  }

  @Test func wykonawcaStopCompletionPoPublikacji() {
    let rig = CoordinatorRig(registered: [compat])
    rig.fakes[compat]!.devices = [dev1]
    rig.fakes[compat]!.autoConfirm = false
    rig.runner.send(.start(compat))
    var seen: [CoordinatorPolicy.Phase] = []
    var calls = 0
    rig.runner.stop {
      calls += 1
      seen.append(rig.runner.snapshot.phase)
      seen.append(rig.published.last!.phase)
    }
    #expect(calls == 0)                                                  // czeka na potwierdzenie close
    rig.confirm(compat)
    #expect(calls == 1)
    #expect(seen == [.idle, .idle])                                      // stan idle opublikowany PRZED completion
    #expect(rig.holders.isEmpty)
    // Stop bez właściciela: completion od razu.
    var again = 0
    rig.runner.stop { again += 1 }
    #expect(again == 1)
  }

  @Test func wykonawcaBezPonownegoWejscia() {
    // Potwierdzenie close synchronicznie w środku efektu i status wysłany z portu: skrzynka, nie rekurencja.
    let rig = CoordinatorRig()
    rig.fakes[compat]!.devices = [dev1]
    rig.fakes[direct]!.devices = [dev2]
    var depth = 0, maxDepth = 0
    let base = rig.runner.port
    let port = CoordinatorRunner.Port(
      enumerate: { k in depth += 1; maxDepth = max(maxDepth, depth); defer { depth -= 1 }; return base.enumerate(k) },
      open: { k, d in depth += 1; maxDepth = max(maxDepth, depth); defer { depth -= 1 }; try base.open(k, d) },
      close: { k, done in depth += 1; maxDepth = max(maxDepth, depth); defer { depth -= 1 }; base.close(k, done) },
      surface: base.surface, log: base.log)
    let r = CoordinatorRunner(available: [compat, direct], port: port)
    r.send(.start(compat))
    #expect(r.send(.select(direct)) == .accepted)
    #expect(r.policy.phase == .active(direct))
    #expect(rig.fakes[direct]!.opens == [dev2])
    #expect(maxDepth == 1)
    #expect(rig.violations.isEmpty)
  }

  // MARK: losowe przebiegi z niezmiennikami

  @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
  func losowePrzebiegiNigdyDwaAktywne(seed: UInt64) {
    var rng = TestRNG(state: seed &* 0x2545_F491_4F6C_DD1D)
    let rig = CoordinatorRig()
    let kinds: [DisplayTransportKind] = [compat, direct]
    let lists: [[DisplayDeviceInfo]] = [[], [dev1], [dev2], [dev1, dev2]]
    for k in kinds {
      rig.fakes[k]!.devices = lists.randomElement(using: &rng)!
      rig.fakes[k]!.autoConfirm = Bool.random(using: &rng)
    }
    rig.runner.send(.start(kinds.randomElement(using: &rng)!))
    for step in 0..<1500 {
      let k = kinds.randomElement(using: &rng)!
      switch Int.random(in: 0..<11, using: &rng) {
      case 0: rig.runner.send(.select(k))
      case 1: rig.runner.send(.retry)
      case 2: rig.runner.send(.stop)
      case 3: rig.runner.send(.start(k))
      case 4:
        rig.fakes[k]!.devices = lists.randomElement(using: &rng)!
        rig.runner.send(.presenceChanged)
      case 5:
        let before = rig.runner.policy
        let s = st(allStates.randomElement(using: &rng)!)
        rig.runner.send(.status(k, s))
        if rig.runner.policy.active != k { #expect(rig.runner.policy == before, "krok \(step): status nie-właściciela") }
      case 6: rig.confirm(k)
      case 7: rig.fakes[k]!.autoConfirm.toggle()
      case 8: rig.fakes[k]!.openError = Bool.random(using: &rng) ? DisplayTransportError.failed(.timeout(stage: "open")) : nil
      case 9: rig.runner.send(Bool.random(using: &rng) ? .willSleep : .didWake)
      default: rig.runner.send(.enumerated(k, rig.fakes[k]!.devices))
      }
      // Niezmienniki po każdym kroku.
      #expect(rig.holders.count <= 1, "krok \(step): dwa backendy trzymają urządzenie")
      if let h = rig.holders.first { #expect(rig.runner.policy.owner == h, "krok \(step): urządzenie trzyma nie-właściciel") }
      if rig.runner.policy.owner == nil { #expect(rig.holders.isEmpty, "krok \(step): bez właściciela coś trzyma urządzenie") }
      if case .closing = rig.runner.policy.phase {} else {
        #expect(rig.fakes.values.allSatisfy { $0.pendingConfirm == nil }, "krok \(step): potwierdzenie poza zamykaniem")
      }
    }
    #expect(rig.violations.isEmpty, "\(rig.violations.prefix(3))")
    #expect(rig.maxHolding <= 1)
    // Żywotność: po potwierdzeniu wszystkiego wybór dociera do właściwego backendu.
    for k in kinds {
      rig.fakes[k]!.autoConfirm = true
      rig.fakes[k]!.openError = nil
      rig.fakes[k]!.devices = [dev1]
    }
    for k in kinds { rig.confirm(k) }
    let target = kinds.randomElement(using: &rng)!
    rig.runner.send(.start(target))
    rig.runner.send(.select(target))
    for k in kinds { rig.confirm(k) }
    #expect(rig.runner.policy.phase == .active(target))
    // Odłączenie i ponowne podłączenie: urządzenie zapomniane, nowy open (także po fault — nowa sesja).
    rig.runner.send(.status(target, st(.absent)))
    rig.runner.send(.presenceChanged)
    #expect(rig.holders == [target])
    #expect(rig.fakes[target]!.opens.last == dev1)
  }

  // MARK: migawka i wiersz modułu

  @Test func migawkaIWierszModulu() {
    var p = policy(owner: compat, state: .streaming)
    #expect(CoordinatorSnapshot(p).indicator(imageProof: true) == .okCompat)
    #expect(CoordinatorSnapshot(p).indicator(imageProof: false) == .unconfirmed)
    _ = p.handle(.status(compat, st(.fault(.driverMissing))))
    #expect(CoordinatorSnapshot(p).indicator(imageProof: true) == .noDriver)
    _ = p.handle(.select(direct))
    #expect(CoordinatorSnapshot(p).indicator(imageProof: true) == .absent)   // w trakcie zamykania: niepodłączony
    #expect(CoordinatorSnapshot(Policy(available: [compat])).indicator(imageProof: true) == .absent)
  }
}
