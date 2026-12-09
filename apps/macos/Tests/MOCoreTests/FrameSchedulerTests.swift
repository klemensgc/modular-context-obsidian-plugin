// Rytm klatek DirectUSB (WP2-20; D3 v2 §8.5, §3.7, §14.2; K0-36): identyczny skrót → bez wysyłki przy 30 FPS, po 2 s
// ciszy → 1 FPS (każda klatka 1 FPS idzie jako sonda zdrowia transferu), dotyk albo zmiana → 30 FPS, jedna migawka
// w toku, pierwsza klatka sesji łącza i po odblokowaniu niezależnie od skrótu, blokada → jedna klatka ambient
// i wstrzymanie. Na wirtualnym zegarze (bez wątków i sleep). „Jedna klatka USB w locie + jedna oczekująca” należy do
// transportu (`DirectUSBDriverTests` z WP2-19) — tu przebieg rytm → `DirectUSBDriver` na `FakeUSBLink` pokazuje, że
// tor nie wysyła na USB klatek identycznych i nie przeplata zapisów. Plus `RenderStats` (pomiar HW-13) i `FrameDigest`.
import Foundation
import Testing
@testable import MOCore

/// Przebieg pętli `WebSnapshotSource` na wirtualnym zegarze: migawka + kodowanie trwa `captureMs`, treść klatki
/// w chwili migawki daje `content(t)`, dotyki `touches` (ms).
struct SchedulerSim {
  var s: FrameScheduler
  var now: Double = 0
  var captureMs: Double = 5
  var touches: [Double] = []
  var content: (Double) -> Int = { _ in 0 }
  /// (chwila końca migawki, decyzja)
  var log: [(t: Double, d: FrameScheduler.Decision)] = []
  var ambient: [Double] = []
  var maxInFlight = 0

  init(config: FrameScheduler.Config = .moduleONE, linkUp: Bool = true) {
    s = FrameScheduler(config: config)
    s.setLink(up: linkUp)
  }

  static func digest(_ n: Int) -> FrameDigest { FrameDigest(of: Data("klatka-\(n)".utf8)) }

  mutating func run(until end: Double) {
    var guardSteps = 0
    while now < end {
      guardSteps += 1
      precondition(guardSteps < 1_000_000)
      for t in touches where t <= now { s.touch(at: t) }
      switch s.next(now: now) {
      case .capture:
        maxInFlight = max(maxInFlight, s.capturing ? 1 : 0)
        let seen = content(now)
        // W trakcie migawki kolejne pytania dają `.stopped` (jedna w toku).
        if s.next(now: now) != .stopped { maxInFlight = 2 }
        now += captureMs
        log.append((now, s.captured(Self.digest(seen), now: now)))
      case .ambient:
        ambient.append(now)
      case let .wait(ms):
        now += ms
      case .stopped:
        now = end
      }
    }
  }

  func decisions(from a: Double, to b: Double) -> [FrameScheduler.Decision] {
    log.filter { $0.t >= a && $0.t < b }.map(\.d)
  }

  func captures(from a: Double, to b: Double) -> Int { decisions(from: a, to: b).count }
}

@Suite struct FrameSchedulerTests {
  let cfg = FrameScheduler.Config.moduleONE

  @Test func konfiguracjaZProfilu() {
    #expect(abs(cfg.activeIntervalMs - 1000.0 / 30) < 1e-9)
    #expect(cfg.activeIntervalMs <= 33.4)
    #expect(cfg.idleIntervalMs == 1000)
    #expect(cfg.quietMs == 2000)
    #expect(DeviceProfile.moduleONE.fps == 30)
    let c15 = FrameScheduler.Config(fps: 15)
    #expect(abs(c15.activeIntervalMs - 1000.0 / 15) < 1e-9)
    #expect(FrameScheduler.Config(fps: 0).activeIntervalMs == 1000)  // bez dzielenia przez zero
  }

  // MARK: identyczny skrót → bez wysyłki (30 FPS)

  @Test func identycznySkrotBezWysylkiPrzy30FPS() {
    var sim = SchedulerSim()
    sim.run(until: 1900)
    let d = sim.log.map(\.d)
    #expect(d.first == .first)
    #expect(Array(d.dropFirst()).allSatisfy { $0 == .skip })
    #expect(d.count >= 50)  // ~30/s przez 1,9 s mimo braku wysyłki (migawki trwają dalej)
    // Odstęp migawek w 30 FPS: nigdy krócej niż 33,3 ms.
    let starts = sim.log.map { $0.t - sim.captureMs }
    for (a, b) in zip(starts, starts.dropFirst()) { #expect(b - a >= cfg.activeIntervalMs - 1e-6) }
  }

  @Test func zmianaTresciIdzieOdRazu() {
    var s = FrameScheduler()
    s.setLink(up: true)
    let a = SchedulerSim.digest(1), b = SchedulerSim.digest(2)
    #expect(s.next(now: 0) == .capture)
    #expect(s.captured(a, now: 5) == .first)
    #expect(s.next(now: 10) == .wait(ms: cfg.activeIntervalMs - 10))
    #expect(s.next(now: 34) == .capture)
    #expect(s.captured(a, now: 39) == .skip)
    #expect(s.next(now: 68) == .capture)
    #expect(s.captured(b, now: 73) == .changed)
    #expect(s.next(now: 102) == .capture)
    #expect(s.captured(b, now: 107) == .skip)
    #expect(s.next(now: 136) == .capture)
    #expect(s.captured(a, now: 141) == .changed)  // powrót do poprzedniej treści to też zmiana względem panelu
  }

  // MARK: 2 s ciszy → 1 FPS

  @Test func po2sCiszy1FPSIKazdaKlatkaToSonda() {
    var sim = SchedulerSim()
    sim.run(until: 12_000)
    // Do 2 s: 30 FPS bez wysyłki; od ~2 s: 1 FPS, każda klatka wysłana jako sonda zdrowia.
    #expect(sim.captures(from: 0, to: 2000) >= 55)
    let idle = sim.decisions(from: 3000, to: 12_000)
    #expect((8...10).contains(idle.count))
    #expect(idle.allSatisfy { $0 == .probe })
    let ts = sim.log.filter { $0.t >= 3000 }.map(\.t)
    for (a, b) in zip(ts, ts.dropFirst()) { #expect(abs((b - a) - 1000) < 1e-6) }
    #expect(sim.s.rate(now: sim.now) == .idle)
  }

  @Test func ciszaLiczonaOdOstatniejZmiany() {
    // Treść zmienia się do 1500 ms, potem stoi: 1 FPS dopiero 2 s po ostatniej zmianie (≈3500 ms).
    var sim = SchedulerSim()
    sim.content = { t in t < 1500 ? Int(t / 100) : 99 }
    sim.run(until: 6000)
    #expect(sim.captures(from: 1500, to: 3400) >= 50)
    #expect(sim.captures(from: 3600, to: 6000) <= 3)
    #expect(sim.decisions(from: 0, to: 1500).filter { $0 == .changed }.count >= 13)
  }

  @Test func bezczynnoscSprawdzaDotykCo50ms() {
    var s = FrameScheduler()
    s.setLink(up: true)
    #expect(s.next(now: 0) == .capture)
    _ = s.captured(SchedulerSim.digest(0), now: 5)
    // 2,5 s później: rytm 1 FPS, ale pytanie najpóźniej co `touchPollMs`.
    #expect(s.rate(now: 2600) == .idle)
    #expect(s.next(now: 2600) == .capture)
    _ = s.captured(SchedulerSim.digest(0), now: 2605)
    #expect(s.next(now: 2610) == .wait(ms: cfg.touchPollMs))
    #expect(s.next(now: 3580) == .wait(ms: 20))
  }

  // MARK: dotyk → 30 FPS

  @Test func dotykWracaDo30FPS() {
    var sim = SchedulerSim()
    sim.touches = [6000]
    sim.run(until: 10_000)
    // Przed dotykiem 1 FPS; dotyk w 6000 → migawka najpóźniej po 50 ms, potem 30 FPS przez 2 s mimo braku zmian.
    #expect(sim.captures(from: 4000, to: 6000) <= 3)
    let after = sim.log.filter { $0.t >= 6000 }
    #expect(after.first.map { $0.t - sim.captureMs - 6000 } ?? 999 <= cfg.touchPollMs)
    #expect(sim.captures(from: 6000, to: 8000) >= 55)
    // Identyczne → bez wysyłki (migawka rozpoczęta tuż przed odczytem dotyku może jeszcze być sondą 1 FPS).
    let afterTouch = sim.decisions(from: 6000 + 2 * sim.captureMs, to: 8000)
    #expect(afterTouch.count >= 55)
    #expect(afterTouch.allSatisfy { $0 == .skip })
    #expect(sim.captures(from: 8100, to: 10_000) <= 2)  // po 2 s od dotyku znów 1 FPS
  }

  @Test func staryDotykBezSkutku() {
    var s = FrameScheduler()
    s.setLink(up: true)
    _ = s.next(now: 0)
    _ = s.captured(SchedulerSim.digest(0), now: 5)
    s.touch(at: 100)
    s.touch(at: 50)  // starszy odczyt `Touch.lastAt` nie cofa dotyku
    #expect(s.rate(now: 2099) == .active)
    #expect(s.rate(now: 2101) == .idle)
  }

  // MARK: jedna migawka w toku

  @Test func jednaMigawkaWToku() {
    var s = FrameScheduler()
    s.setLink(up: true)
    #expect(s.next(now: 0) == .capture)
    #expect(s.capturing)
    for t in stride(from: 0.0, through: 5000, by: 250) { #expect(s.next(now: t) == .stopped) }
    s.captureFailed()
    #expect(!s.capturing)
    #expect(s.next(now: 5000) == .capture)  // po nieudanej migawce następna w zwykłym rytmie
    var sim = SchedulerSim()
    sim.touches = Array(stride(from: 0.0, to: 5000, by: 40))
    sim.captureMs = 45  // migawka dłuższa niż odstęp 30 FPS
    sim.run(until: 5000)
    #expect(sim.maxInFlight == 1)
  }

  @Test func wynikBezMigawkiOdrzucony() {
    var s = FrameScheduler()
    s.setLink(up: true)
    #expect(s.captured(SchedulerSim.digest(1), now: 0) == .dropped)
  }

  // MARK: łącze

  @Test func laczeBezWysylkiStoiIPierwszaKlatkaPoPowrocie() {
    var s = FrameScheduler()
    #expect(!s.linkUp)
    #expect(s.next(now: 0) == .stopped)
    s.setLink(up: true)
    #expect(s.next(now: 0) == .capture)
    #expect(s.captured(SchedulerSim.digest(7), now: 5) == .first)
    #expect(s.next(now: 40) == .capture)
    s.setLink(up: false)  // odłączenie w trakcie migawki
    #expect(s.captured(SchedulerSim.digest(7), now: 45) == .dropped)
    #expect(s.next(now: 100) == .stopped)
    s.setLink(up: true)
    #expect(s.next(now: 100) == .capture)  // od razu, bez czekania na rytm
    #expect(s.captured(SchedulerSim.digest(7), now: 105) == .first)  // ta sama treść — panel po nowej sesji pusty
  }

  @Test func wejscieWAuthenticatedWymuszaKlatke() {
    var s = FrameScheduler()
    s.setLink(up: true)
    _ = s.next(now: 0)
    #expect(s.captured(SchedulerSim.digest(1), now: 5) == .first)
    _ = s.next(now: 40)
    #expect(s.captured(SchedulerSim.digest(1), now: 45) == .skip)
    s.linkReady()  // odzysk albo ponowne `open`
    #expect(s.next(now: 46) == .capture)
    #expect(s.captured(SchedulerSim.digest(1), now: 50) == .first)
  }

  // MARK: blokada ekranu (D3 §3.7)

  @Test func blokadaJednaKlatkaAmbientIWstrzymanie() {
    var s = FrameScheduler()
    s.setLink(up: true)
    _ = s.next(now: 0)
    #expect(s.captured(SchedulerSim.digest(1), now: 5) == .first)
    #expect(s.next(now: 40) == .capture)
    s.setLocked(true, now: 42)
    #expect(s.captured(SchedulerSim.digest(2), now: 45) == .dropped)  // migawka sprzed blokady nie idzie
    #expect(s.next(now: 50) == .ambient)
    for t in stride(from: 50.0, through: 60_000, by: 1000) { #expect(s.next(now: t) == .stopped) }
    s.touch(at: 30_000)  // dotyk pod blokadą nie budzi klatek
    #expect(s.next(now: 30_001) == .stopped)
    s.setLocked(false, now: 60_000)
    #expect(s.next(now: 60_000) == .capture)
    #expect(s.captured(SchedulerSim.digest(1), now: 60_005) == .first)  // na panelu była klatka ambient
    #expect(s.rate(now: 61_000) == .active)
  }

  @Test func blokadaPrzyLaczuBezWysylkiAmbientPoPowrocieLacza() {
    var s = FrameScheduler()
    s.setLocked(true, now: 0)
    #expect(s.next(now: 0) == .stopped)
    s.setLink(up: true)  // moduł podłączony pod blokadą
    #expect(s.next(now: 10) == .ambient)
    #expect(s.next(now: 20) == .stopped)
    s.linkReady()  // odzysk pod blokadą: znów tylko ambient
    #expect(s.next(now: 30) == .ambient)
    #expect(s.next(now: 40) == .stopped)
  }

  @Test func blokadaBezLaczaNicNieWysylaPoOdblokowaniu() {
    var s = FrameScheduler()
    s.setLocked(true, now: 0)
    s.setLocked(false, now: 10)
    #expect(s.next(now: 10) == .stopped)  // łącze bez wysyłki: nadal nic
    s.setLocked(true, now: 20)
    s.setLocked(true, now: 30)  // powtórzone wejście bez drugiej klatki ambient
    s.setLink(up: true)
    #expect(s.next(now: 40) == .ambient)
    #expect(s.next(now: 50) == .stopped)
  }

  // MARK: losowe przebiegi

  @Test func losowePrzebiegiNiezmienniki() {
    for seed in UInt64(1)...6 {
      var rng = SplitMix(seed)
      var s = FrameScheduler()
      var now = 0.0
      var inFlight = false
      for _ in 0..<4000 {
        now += Double(rng.next() % 40)
        switch rng.next() % 10 {
        case 0: s.setLink(up: rng.next() % 4 != 0)
        case 1: s.setLocked(rng.next() % 5 == 0, now: now)
        case 2: s.touch(at: now)
        case 3: s.linkReady()
        default: break
        }
        if inFlight, rng.next() % 3 == 0 {
          inFlight = false
          let d = s.captured(SchedulerSim.digest(Int(rng.next() % 3)), now: now)
          if d.send { #expect(s.linkUp && !s.locked) }
          if d == .probe { #expect(s.rate(now: now) == .idle) }
          continue
        }
        switch s.next(now: now) {
        case .capture:
          #expect(!inFlight)  // nigdy dwie migawki naraz
          #expect(s.linkUp && !s.locked)
          inFlight = true
        case .ambient:
          #expect(s.locked && s.linkUp)
        case let .wait(ms):
          #expect(ms >= 1 && ms <= 1000)
          #expect(!inFlight)
        case .stopped:
          #expect(inFlight || !s.linkUp || s.locked)
        }
        if !s.linkUp || s.locked, inFlight {
          // Wynik migawki po utracie łącza albo blokadzie odpada.
          #expect(s.captured(SchedulerSim.digest(0), now: now) == .dropped)
          inFlight = false
        }
      }
    }
  }

  // MARK: rytm → transport (WP2-19): bez klatek identycznych na USB, bez przeplotu

  @Test func rytmDoTransportuNaAtrapie() throws {
    let h = DriverHarness()
    h.open()
    #expect(h.driver.report.state == .authenticated)
    let frames = [DUSB.jpeg(size: 30_000), DUSB.jpeg(size: 31_000)]
    var s = FrameScheduler()
    s.setLink(up: true)
    var now = 0.0
    var submitted = 0
    // 3 s: treść A do 1 s, potem B; migawka 5 ms; transport wykonuje kolejkę po każdym kroku.
    while now < 3000 {
      switch s.next(now: now) {
      case .capture:
        let f = now < 1000 ? frames[0] : frames[1]
        now += 5
        if s.captured(FrameDigest(of: f), now: now).send {
          try h.driver.submit(f, pixels: PixelSize(width: 720, height: 720))
          submitted += 1
        }
        h.ex.run()
      case let .wait(ms): now += ms
      case .ambient, .stopped: now = 3000
      }
    }
    #expect(submitted == 2)  // pierwsza + zmiana; 1 FPS jeszcze nie (cisza < 2 s od zmiany w 1 s)
    #expect(h.fake.frames.map(\.length) == [30_000, 31_000])
    #expect(h.driver.report.state == .streaming)
    // Zapisy: nagłówek 20 B + kawałki 16 KB jednej klatki, potem następna — bez przeplotu.
    #expect(Array(h.fake.outWrites.suffix(6)) == [20, 16_384, 13_616, 20, 16_384, 14_616])
  }

  // MARK: skrót i pomiar

  @Test func skrotToSHA256() {
    #expect(FrameDigest(of: Data("abc".utf8)).description == "ba7816bf")
    #expect(FrameDigest(of: Data("abc".utf8)).bytes.count == 32)
    #expect(FrameDigest(of: Data([1])) != FrameDigest(of: Data([2])))
    #expect(FrameDigest(of: Data([1, 2])) == FrameDigest(of: Data([1, 2])))
  }

  @Test func statystykiPercentyleILiczniki() {
    #expect(RenderStats.percentile([], 50) == nil)
    #expect(RenderStats.percentile([7], 95) == 7)
    let xs = (1...100).map(Double.init)
    #expect(RenderStats.percentile(xs, 50) == 50)
    #expect(RenderStats.percentile(xs, 95) == 95)
    #expect(RenderStats.percentile(xs.reversed(), 95) == 95)
    var st = RenderStats(capacity: 10)
    for i in 1...15 { st.record(snapshotMs: Double(i), encodeMs: 1) }
    #expect(st.captures == 15)
    #expect(st.snapshotMs == (6...15).map(Double.init))  // okno ostatnich `capacity`
    #expect(st.totalMs.first == 7)
    st.record(.first)
    st.record(.skip)
    st.record(.skip)
    st.record(.probe)
    st.recordFailure()
    let line = st.summary(wallMs: 1000, cpuMs: 120)
    #expect(line.contains("migawki 15 (15.0/s)"))
    #expect(line.contains("wysłane 2"))
    #expect(line.contains("skip 2"))
    #expect(line.contains("błędy 1"))
    #expect(line.contains("CPU procesu 12.0 %"))
    #expect(line.contains("migawka p50/p95 10.0/15.0 ms"))  // najbliższa ranga: p50 z 10 próbek = 5. wartość
    #expect(!st.summary(wallMs: 1000, cpuMs: nil).contains("CPU"))
    st.reset()
    #expect(st.captures == 0 && st.snapshotMs.isEmpty && st.sent.isEmpty && st.capacity == 10)
  }
}

/// Deterministyczny generator dla przebiegów losowych.
struct SplitMix {
  private var x: UInt64
  init(_ seed: UInt64) { x = seed }
  mutating func next() -> UInt64 {
    x &+= 0x9E37_79B9_7F4A_7C15
    var z = x
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
