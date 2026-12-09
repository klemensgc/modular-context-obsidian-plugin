// Pomocniki testów `DirectUSBDriver` (WP2-19): wykonawca ręczny (kolejka sesji i wątek właściciela bez wątków,
// zegar w milisekundach przesuwany przez test — zero sleep) i przelotka `HookedLink` nad `FakeUSBLink` (wstrzyknięcie
// zdarzeń w trakcie zapisu: druga klatka w locie, błąd „urządzenie zniknęło” bez odłączenia atrapy). Bez USB.
import Foundation
@testable import MOCore

/// Kolejka sesji = lista zadań z terminem; wątek właściciela = lista dostaw. `run()` wykonuje gotowe zadania
/// (termin ≤ teraz) w kolejności (termin, numer), po każdym dostarcza wszystko właścicielowi.
final class ManualExecutor: DirectUSBExecutor {
  private struct Task {
    let due: Int
    let seq: Int
    let work: () -> Void
  }

  private(set) var now = 0
  private var tasks: [Task] = []
  private var deliveries: [() -> Void] = []
  private var seq = 0
  private(set) var syncCalls = 0

  var pendingTasks: Int { tasks.count }
  var nextDue: Int? { tasks.map(\.due).min() }

  func async(_ work: @escaping () -> Void) { add(now, work) }
  func asyncAfter(ms: Int, _ work: @escaping () -> Void) { add(now + max(0, ms), work) }
  func sync(_ work: () -> Void) {
    syncCalls += 1
    work()
  }
  func deliver(_ work: @escaping () -> Void) { deliveries.append(work) }

  private func add(_ due: Int, _ work: @escaping () -> Void) {
    seq += 1
    tasks.append(Task(due: due, seq: seq, work: work))
  }

  /// Wszystkie dostawy dla właściciela (bez zadań kolejki).
  func flush() {
    while !deliveries.isEmpty { deliveries.removeFirst()() }
  }

  /// Gotowe zadania (także dodane w trakcie, jeśli gotowe), potem dostawy. Zwraca liczbę wykonanych zadań.
  @discardableResult
  func run(deliver: Bool = true) -> Int {
    var n = 0
    while let i = readyIndex() {
      let t = tasks.remove(at: i)
      t.work()
      n += 1
      if deliver { flush() }
    }
    if deliver { flush() }
    return n
  }

  /// Przesunięcie zegara o `ms` z wykonaniem zadań, których termin mija po drodze (w kolejności terminów).
  func advance(ms: Int) {
    let target = now + ms
    while let due = nextDue, due <= target {
      now = max(now, due)
      run()
    }
    now = target
    run()
  }

  private func readyIndex() -> Int? {
    var best: Int?
    for (i, t) in tasks.enumerated() where t.due <= now {
      if let b = best, (tasks[b].due, tasks[b].seq) < (t.due, t.seq) { continue }
      best = i
    }
    return best
  }
}

/// Przelotka nad `FakeUSBLink`: każde wywołanie idzie do atrapy, a `beforeBulkWrite` (numer zapisu od 1) może
/// wstrzyknąć zdarzenie albo rzucić błąd zamiast zapisu.
final class HookedLink: USBLink {
  let inner: FakeUSBLink
  private(set) var bulkWrites = 0
  var beforeBulkWrite: ((Int, Data) throws -> Void)?

  init(_ inner: FakeUSBLink) { self.inner = inner }

  func enumerate(vid: UInt16, pid: UInt16) -> [USBDeviceInfo] { inner.enumerate(vid: vid, pid: pid) }
  func open(_ device: USBDeviceInfo) throws { try inner.open(device) }
  func setConfiguration(_ value: UInt8) throws { try inner.setConfiguration(value) }
  func claim(interface: UInt8) throws { try inner.claim(interface: interface) }
  func controlIn(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int, timeoutMs: Int) throws
    -> Data
  {
    try inner.controlIn(
      requestType: requestType, request: request, value: value, index: index, length: length, timeoutMs: timeoutMs)
  }
  func bulkWrite(endpoint: UInt8, _ data: Data, timeoutMs: Int) throws -> Int {
    bulkWrites += 1
    try beforeBulkWrite?(bulkWrites, data)
    return try inner.bulkWrite(endpoint: endpoint, data, timeoutMs: timeoutMs)
  }
  func bulkRead(endpoint: UInt8, length: Int, timeoutMs: Int) throws -> Data {
    try inner.bulkRead(endpoint: endpoint, length: length, timeoutMs: timeoutMs)
  }
  func close() { inner.close() }
}

/// Wykonawca + atrapa + zapis wszystkiego, co dostał właściciel.
final class DriverHarness {
  let fake: FakeUSBLink
  let hooked: HookedLink
  let ex = ManualExecutor()
  let driver: DirectUSBDriver
  var states: [DirectUSBState] = []
  var reports: [DirectUSBReport] = []
  var fallbacks: [DisplayFault] = []
  var logs: [String] = []
  var exclusiveCalls = 0
  var ownership: DirectUSBOwnership = .free
  var tokens: [DirectUSBCancelToken] = []
  /// Rejestr widzi urządzenie także wtedy, gdy atrapa jest „odłączona” (utrata uchwytu przy obecnym urządzeniu).
  var registryOverride: Bool?

  init(fake: FakeUSBLink = DUSB.fake(), auth: AuthConfig = DUSB.testAuth()) {
    self.fake = fake
    let hooked = HookedLink(fake)
    self.hooked = hooked
    let box = HarnessBox()
    driver = DirectUSBDriver(
      link: hooked, executor: ex, profile: .moduleONE, auth: auth,
      ensureExclusive: { t in box.exclusive?(t) ?? .free },
      devices: { box.devices?() ?? [] })
    box.exclusive = { [unowned self] t in
      self.exclusiveCalls += 1
      self.tokens.append(t)
      return self.ownership
    }
    box.devices = { [unowned self] in
      (self.registryOverride ?? self.fake.plugged) ? [self.fake.info] : []
    }
    driver.onStatus = { [unowned self] r in
      self.reports.append(r)
      self.states.append(r.state)
    }
    driver.onFallback = { [unowned self] f in self.fallbacks.append(f) }
    driver.onLog = { [unowned self] s in self.logs.append(s) }
  }

  var device: USBDeviceInfo { fake.info }

  /// `open` + wykonanie gotowych zadań (bez przesuwania zegara).
  func open() {
    driver.open(device)
    ex.run()
  }

  func submit(_ jpeg: Data) throws {
    try driver.submit(jpeg, pixels: PixelSize(width: 720, height: 720))
    ex.run()
  }
}

private final class HarnessBox {
  var exclusive: ((DirectUSBCancelToken) -> DirectUSBOwnership)?
  var devices: (() -> [USBDeviceInfo])?
}
