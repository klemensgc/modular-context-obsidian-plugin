// Cykl życia telemetrii (`TelemetryLifecycle`) na atrapach: pęk kluczy w pamięci, transport bez sieci, rura do tablicy
// linii, katalog raportów awarii w katalogu tymczasowym, zegar podawany ręcznie. Sprawdza dwie reguły spięcia:
//   · katalog raportów awarii jest czytany wyłącznie po odpowiedzi usługi, że budowa zbiera, i przy włączonych
//     raportach; przy każdym innym stanie (budowa bez tokenu, raporty wyłączone, plik blokady, zmienna, martwa
//     usługa, pierwszy start) nie jest otwierany wcale, a `app_launched` wychodzi albo czeka bez awarii;
//   · odczyt stanu usługi w tle rusza przy spięciu, bez Ustawień: wyłączenie widziane tylko przez usługę trafia do
//     pęku kluczy, ramka mówi „wyłączone”, nic nie wychodzi, także po restarcie aplikacji.
import Foundation
import Testing
@testable import MOCore

private final class LifeRig {
  let store = FakeSecretStore()
  let transport = FakeTelemetryTransport()
  let sink = LinesSink()
  let files: TelemetryFiles
  let reports: String
  let defaults: UserDefaults
  var env: [String: String] = [:]
  private(set) var client: TelemetryClient!
  private(set) var life: TelemetryLifecycle!
  /// Ile razy cykl życia sięgnął do katalogu raportów awarii.
  var crashReads = 0
  /// Zegary założone przez cykl życia: odstęp i krok.
  var timers: [(interval: TimeInterval, tick: () -> Void)] = []
  static let launchAt = Date(timeIntervalSince1970: 1_800_000_000)

  init(previousLaunch: Date? = Date(timeIntervalSince1970: 1_700_000_000)) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel-life-\(UUID().uuidString)")
    files = TelemetryFiles(dir: base.appendingPathComponent("telemetry").path)
    reports = base.appendingPathComponent("DiagnosticReports").path
    defaults = UserDefaults(suiteName: "mo-tel-life-\(UUID().uuidString)")!
    if let previousLaunch { defaults.set(previousLaunch, forKey: TelemetryLifecycle.lastLaunchKey) }
    restart()
  }

  /// Nowe życie aplikacji: nowy klient i cykl życia na tym samym pęku kluczy, plikach i ustawieniach.
  func restart() {
    let env = self.env
    client = TelemetryClient(vault: TelemetryVault(store: store, random: { Data(repeating: 5, count: $0) }), files: files,
                             transport: transport, sink: sink, env: { env },
                             common: [.appVersion: .literal("1.0.0-beta.6"), .build: .int(42)], now: { LifeRig.launchAt })
    let crashes = TelemetryLifecycle.Crashes(directory: reports, binaryName: "moduleONE",
                                             read: { [unowned self] work in self.crashReads += 1; work() })
    life = TelemetryLifecycle(client: client, defaults: defaults, crashes: crashes, displays: { 2 }, hasNotch: { true },
                              now: { LifeRig.launchAt },
                              schedule: { [unowned self] interval, tick in self.timers.append((interval, tick)); return NSObject() })
  }

  /// Raport awarii tej aplikacji zapisany po poprzednim starcie (z kanarkami w ścieżkach i nazwach maszyny).
  func writeCrash() throws {
    try FileManager.default.createDirectory(atPath: reports, withIntermediateDirectories: true)
    let url = URL(fileURLWithPath: reports).appendingPathComponent("moduleONE-2027-01-15-080000.ips")
    try TelemetryCrashReportTests.report().write(to: url)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_750_000_000)], ofItemAtPath: url.path)
  }

  func lock() {
    try! FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: files.lock, contents: Data())
  }

  static func status(active: Bool = true, offSeen: Bool = false, offId: String? = nil) -> [String: Any] {
    ["ok": true, "active": active, "errors": ["open": !offSeen, "reason": offSeen ? "off-seen" : "open"],
     "usage": ["open": !offSeen, "reason": offSeen ? "off-seen" : "open"], "envVar": NSNull(), "appFrame": true,
     "offSeen": offSeen, "offId": offId ?? NSNull(), "installId": NSNull()]
  }

  var events: [[String: Any]] {
    transport.posts.filter { $0.path == "/api/telemetry/event" }
      .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any] }
  }
  func posted(_ name: String) -> [[String: Any]] {
    events.filter { $0["event"] as? String == name }.compactMap { $0["properties"] as? [String: Any] }
  }
  var outbox: String { (try? String(contentsOfFile: files.outbox, encoding: .utf8)) ?? "" }
  var stateFrames: [[String: Any]] { sink.lines.filter { ($0["t"] as? String) == "telemetry.state" } }
  var statusReads: Int { transport.gets.filter { $0 == "/api/telemetry/status" }.count }
}

@Suite struct TelemetryLifecycleTests {
  /// Budowa zbiera, raporty włączone: raport awarii jest czytany raz, po odpowiedzi usługi, i wychodzi bez kanarków.
  @Test func crashReportIsReadAfterTheAnswerOfACollectingBuildWithReportsOn() throws {
    let r = LifeRig()
    try r.writeCrash()
    _ = r.client.vault.markNoticeShown()
    r.life.attach()
    #expect(r.crashReads == 0, "przed odpowiedzią usługi katalog raportów nie jest otwierany")
    #expect(r.events.isEmpty)
    r.life.helloSent()
    #expect(r.crashReads == 1)
    let crash = try #require(r.posted("$exception").first)
    #expect(crash["origin"] as? String == "app_crash")
    let launched = try #require(r.posted("app_launched").first)
    #expect(launched["after_crash"] as? Bool == true)
    #expect(launched["first_launch"] as? Bool == false)
    #expect(launched["displays"] as? Int == 2)
    #expect(!r.transport.posts.contains { $0.body.contains("KANAREK") })
    #expect(r.defaults.object(forKey: TelemetryLifecycle.lastLaunchKey) as? Date == LifeRig.launchAt)
    // Kolejne dziecko usługi (restart usługi) nie zgłasza startu ani awarii drugi raz.
    r.life.helloSent()
    #expect(r.crashReads == 1)
    #expect(r.posted("app_launched").count == 1)
  }

  /// Każdy stan, w którym raporty nie wychodzą, zostawia katalog raportów nietknięty.
  @Test func crashReportsAreNotOpenedWhenReportsCannotLeave() throws {
    // Budowa bez tokenu: usługa mówi `active:false`.
    let inactive = LifeRig()
    try inactive.writeCrash()
    _ = inactive.client.vault.markNoticeShown()
    inactive.transport.status = LifeRig.status(active: false)
    inactive.life.attach()
    inactive.life.helloSent()
    #expect(inactive.crashReads == 0)
    #expect(inactive.transport.posts.isEmpty)

    // Raporty wyłączone gestem.
    let off = LifeRig()
    try off.writeCrash()
    _ = off.client.vault.markNoticeShown()
    _ = off.client.vault.setEnabledByGesture(false)
    off.life.attach()
    off.life.helloSent()
    #expect(off.crashReads == 0)
    #expect(off.events.isEmpty)

    // Informacja niepokazana (przełącznik nigdy nie stanął).
    let noNotice = LifeRig()
    try noNotice.writeCrash()
    noNotice.life.attach()
    noNotice.life.helloSent()
    #expect(noNotice.crashReads == 0)
    #expect(noNotice.events.isEmpty)

    // Plik blokady.
    let locked = LifeRig()
    try locked.writeCrash()
    _ = locked.client.vault.markNoticeShown()
    locked.lock()
    locked.life.attach()
    locked.life.helloSent()
    #expect(locked.crashReads == 0)
    #expect(locked.events.isEmpty)

    // Zmienna wyłączająca.
    let envOff = LifeRig()
    try envOff.writeCrash()
    envOff.env = ["DO_NOT_TRACK": "1"]
    envOff.restart()
    _ = envOff.client.vault.markNoticeShown()
    envOff.life.attach()
    envOff.life.helloSent()
    #expect(envOff.crashReads == 0)
    #expect(envOff.events.isEmpty)

    // Wyłączenie widziane przez usługę w pierwszej odpowiedzi.
    let seen = LifeRig()
    try seen.writeCrash()
    _ = seen.client.vault.markNoticeShown()
    seen.transport.status = LifeRig.status(offSeen: true, offId: String(repeating: "c3", count: 16))
    seen.life.attach()
    seen.life.helloSent()
    #expect(seen.crashReads == 0)
    #expect(seen.events.isEmpty)
    #expect(seen.client.vault.load().record?.enabled == false)
  }

  /// Usługa nie wstaje: start aplikacji idzie bez zaglądania do raportów (do kolejki, gdy budowa zbierała wcześniej);
  /// pierwszy start w ogóle nie ma czego szukać.
  @Test func deadServiceAndFirstLaunchDoNotOpenCrashReports() throws {
    let r = LifeRig()
    try r.writeCrash()
    _ = r.client.vault.markNoticeShown()
    r.defaults.set(true, forKey: TelemetryLifecycle.buildActiveKey)
    r.transport.status = nil
    r.life.attach()
    r.life.helloSent()
    r.life.serviceDown()
    #expect(r.crashReads == 0)
    #expect(r.transport.posts.isEmpty)
    #expect(r.outbox.contains("\"app_launched\""))
    #expect(r.outbox.contains("\"after_crash\":false"))
    #expect(!r.outbox.contains("app_crash"))
    // Usługa wstaje później: start nie jest zgłaszany drugi raz, raport dalej nieczytany.
    r.transport.status = LifeRig.status()
    r.life.helloSent()
    #expect(r.crashReads == 0)
    #expect(r.posted("app_launched").isEmpty)

    // Odpowiedź usługi przed spięciem, potem awaria usługi: start idzie bez raportu awarii, choć budowa zbiera.
    let early = LifeRig()
    try early.writeCrash()
    _ = early.client.vault.markNoticeShown()
    early.life.helloSent()
    early.life.attach()
    early.life.serviceDown()
    #expect(early.crashReads == 0)
    #expect(early.posted("$exception").isEmpty)
    #expect(early.posted("app_launched").first?["after_crash"] as? Bool == false)

    let first = LifeRig(previousLaunch: nil)
    try first.writeCrash()
    _ = first.client.vault.markNoticeShown()
    first.life.attach()
    first.life.helloSent()
    #expect(first.crashReads == 0)
    #expect(first.posted("app_launched").first?["first_launch"] as? Bool == true)
    #expect(first.posted("$exception").isEmpty)
  }

  /// Wyłączenie widziane tylko przez usługę, Ustawienia nigdy nieotwarte: odczyt w tle zapisuje je w pęku, zanim
  /// cokolwiek wyjdzie, a po restarcie aplikacji nowa usługa dostaje „wyłączone”.
  @Test func backgroundReadRecordsAnOffSeenOnlyByTheServiceWithoutSettings() throws {
    let r = LifeRig()
    _ = r.client.vault.markNoticeShown()
    r.life.attach()
    r.life.attach()
    #expect(r.timers.count == 1, "jeden zegar na życie aplikacji")
    #expect(r.timers.first?.interval == TelemetryClient.statusInterval)
    r.life.helloSent()
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    // Usługa widzi plik blokady założony i usunięty, zanim aplikacja go przeczytała.
    r.transport.status = LifeRig.status(offSeen: true, offId: String(repeating: "d4", count: 16))
    let tick = try #require(r.timers.first?.tick, "zegar założony przy spięciu")
    let reads = r.statusReads
    tick()
    #expect(r.statusReads == reads + 1)
    #expect(r.client.vault.load().record?.enabled == false, "wyłączenie w pęku na stałe")
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    let before = r.transport.posts.count
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.count == before)
    // Restart aplikacji: usługa po restarcie nie widzi już wyłączenia, pęk mówi „wyłączone”.
    r.transport.status = LifeRig.status()
    r.restart()
    let frames = r.stateFrames.count
    r.life.attach()
    r.life.helloSent()
    #expect(!r.stateFrames.dropFirst(frames).contains { $0["enabled"] as? Bool == true })
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.count == before)
  }

  /// Zapis w pęku się nie udaje: odczyt w tle i tak trzyma „wyłączone” (ramka, zdarzenia), a następny krok zegara
  /// ponawia zapis.
  @Test func backgroundReadKeepsTheOffWhenTheKeychainWriteFails() throws {
    let r = LifeRig()
    _ = r.client.vault.markNoticeShown()
    r.life.attach()
    r.life.helloSent()
    let tick = try #require(r.timers.first?.tick)
    r.store.failWrites = true
    r.transport.status = LifeRig.status(offSeen: true, offId: String(repeating: "e5", count: 16))
    tick()
    #expect(r.client.offUnsaved)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    let before = r.transport.posts.count
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.count == before)
    r.store.failWrites = false
    tick()
    #expect(!r.client.offUnsaved)
    #expect(r.client.vault.load().record?.enabled == false)
  }

  /// Budowa, która nie zbiera, nie jest pytana w tle.
  @Test func backgroundReadSkipsABuildThatDoesNotCollect() throws {
    let r = LifeRig()
    r.transport.status = LifeRig.status(active: false)
    r.life.attach()
    r.life.helloSent()
    let tick = try #require(r.timers.first?.tick)
    let reads = r.statusReads
    tick()
    #expect(r.statusReads == reads)
  }
}
