// Raporty domyślnie włączone (atrapy: pęk kluczy w pamięci, atrapa usługi bez sieci, rura do tablicy linii, katalog
// tymczasowy zamiast ~/.modular-context). Sprawdza:
//   · świeża instalacja zbierającej budowy: nic nie wychodzi przed pokazaniem informacji, po zapisie „pokazana”
//     wychodzi bez kliknięcia, a ramka do usługi niesie ten sam stan;
//   · macierz: każde źródło „wyłączone” × pęk czytelny / pusty / nieczytelny × informacja pokazana (pęk, plik) albo
//     nie × świeża instalacja albo stan z budowy 19 → zawsze wyłączone, na każdej drodze i po każdym kroku, który
//     mógłby włączyć (nowe dziecko usługi, odpowiedź usługi, pokazanie informacji);
//   · migracja z budowy 19: `enabled:false` zostaje (i trafia do pliku stanu), „not yet” przechodzi na włączone
//     dopiero po pokazaniu informacji;
//   · nieczytelny albo pusty pęk bez wyłączenia nie blokuje raportów po pokazaniu informacji, a nieczytelny pęk nie
//     gubi wyłączenia zapisanego w pliku;
//   · zapisy w pliku stanu: bez podążania za dowiązaniem, zachowują wyłączenie i jego identyfikator;
//   · linia informacji na pierwszym ekranie „Get started” (model listy).
import Foundation
import Testing
@testable import MOCore

private final class FrameSink: RemoteFrameSink {
  var lines: [[String: Any]] = []
  func send(_ line: Data) { lines.append((try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]) }
  var states: [[String: Any]] { lines.filter { ($0["t"] as? String) == "telemetry.state" } }
}

/// Jedna instalacja: pęk, pliki i usługa przeżywają kolejne życia aplikacji (`relaunch`).
private final class Mac {
  let store = FakeSecretStore()
  let transport = FakeTelemetryTransport()
  let files: TelemetryFiles
  var env: [String: String] = [:]
  private(set) var sink = FrameSink()
  private(set) var client: TelemetryClient!

  init(env: [String: String] = [:]) {
    files = TelemetryFiles(dir: FileManager.default.temporaryDirectory.appendingPathComponent("mo-telr2b-\(UUID().uuidString)/telemetry").path)
    self.env = env
    transport.status = Mac.status()
    relaunch()
  }

  static func status(active: Bool = true, offSeen: Bool = false, offId: String? = nil) -> [String: Any] {
    ["ok": true, "active": active, "errors": ["open": false, "reason": "x"], "usage": ["open": false, "reason": "x"],
     "envVar": NSNull(), "appFrame": true, "offSeen": offSeen, "offId": offId ?? NSNull(), "installId": NSNull()]
  }

  /// Nowe życie aplikacji na tym samym Macu (pęk, pliki, usługa zostają).
  func relaunch() {
    sink = FrameSink()
    let env = self.env
    client = TelemetryClient(vault: TelemetryVault(store: store, random: { Data(repeating: 9, count: $0) }), files: files,
                             transport: transport, sink: sink, env: { env },
                             common: [.appVersion: .literal("1.1.0-beta.7"), .build: .int(19)],
                             now: { Date(timeIntervalSince1970: 1_800_000_000) })
  }

  var eventPosts: Int { transport.posts.filter { $0.path == "/api/telemetry/event" }.count }
  var outboxExists: Bool { FileManager.default.fileExists(atPath: files.outbox) }
  var reason: TelemetrySwitchReason { TelemetryAbout.reason(client.aboutInput()) }

  func writeState(_ o: [String: Any]) {
    try! FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: o).write(to: URL(fileURLWithPath: files.state))
  }

  func record(_ r: TelemetrySwitchRecord) { store.items[TelemetryVault.switchAccount] = try! JSONEncoder().encode(r) }

  /// Każda droga, którą coś mogłoby wyjść albo stan mógłby przejść na „włączone”.
  func drive() {
    client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    client.helloSent()
    client.emit(.settingsSectionOpened, [.section: .literal("about")])
    client.noteError(site: .voice, class: .other)
    _ = client.acknowledgeNotice()
    client.refreshStatus()
    client.backgroundRefresh()
    client.emit(.settingsSectionOpened, [.section: .literal("about")])
    transport.postStatus = nil
    client.emit(.settingsSectionOpened, [.section: .literal("about")])
    client.serviceUnavailable(lastKnownActive: true)
    transport.postStatus = 202
  }
}

private let cur = TelemetrySchema.noticeVersion
private let offA = String(repeating: "a1", count: 16)

@Suite(.serialized) struct TelemetryDefaultOnTests {
  /// Kryterium 1 i 2 (aplikacja): świeża kopia zbierającej budowy. Przed pokazaniem informacji nic nie wychodzi (ani
  /// żądanie, ani wiersz kolejki), a ramka do usługi mówi „informacja niepokazana”. W chwili zapisu „pokazana” raporty
  /// są włączone bez kliknięcia: zdarzenie wychodzi, ramka mówi „włączone, pokazana” w wersji ze schematu.
  @Test func freshInstallIsOnRightAfterTheNoticeIsShown() throws {
    let m = Mac()
    m.client.helloSent()
    #expect(m.client.serviceActive == true)
    #expect(m.client.noticeNeeded)
    #expect(m.reason == .noticePending)
    m.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    m.transport.postStatus = nil
    m.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    m.client.serviceUnavailable(lastKnownActive: true)
    m.transport.postStatus = 202
    #expect(m.eventPosts == 0)
    #expect(!m.outboxExists)
    #expect(!m.sink.states.contains { $0["noticeShown"] as? Bool == true })
    #expect(!m.client.switchAllows)

    #expect(m.client.acknowledgeNotice())
    let frame = try #require(m.sink.states.last)
    #expect(frame["enabled"] as? Bool == true)
    #expect(frame["noticeShown"] as? Bool == true)
    #expect(frame["noticeVersion"] as? Int == cur)
    #expect(frame["offId"] == nil)
    #expect(m.reason == .on)
    #expect(!m.client.noticeNeeded)
    #expect(m.files.readState().noticeSeen(), "zapis „pokazana” leży też w pliku stanu")
    m.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    #expect(m.eventPosts == 1)
    // Następne życie aplikacji: bez ponownej informacji.
    m.relaunch()
    m.client.helloSent()
    #expect(!m.client.noticeNeeded)
    #expect(m.sink.states.last?["noticeShown"] as? Bool == true)
  }

  /// Kryterium 4: pusty albo nieczytelny pęk bez wyłączenia nie blokuje raportów po pokazaniu informacji (zapis
  /// w pliku stanu wystarcza, także w następnym życiu aplikacji).
  @Test func emptyOrUnreadableVaultDoesNotBlockReportsAfterTheNotice() throws {
    for unreadable in [false, true] {
      let m = Mac()
      m.store.failWrites = true                                   // pęk nie przyjmuje zapisu
      if unreadable { m.record(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: cur)); m.store.locked = [TelemetryVault.switchAccount] }
      m.client.helloSent()
      #expect(m.client.noticeNeeded, "unreadable=\(unreadable)")
      m.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
      #expect(m.eventPosts == 0, "unreadable=\(unreadable)")
      #expect(m.client.acknowledgeNotice(), "unreadable=\(unreadable)")
      m.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
      #expect(m.eventPosts == 1, "unreadable=\(unreadable)")
      #expect(m.sink.states.last?["enabled"] as? Bool == true)
      #expect(m.sink.states.last?["noticeShown"] as? Bool == true)
      m.relaunch()
      m.client.helloSent()
      m.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
      #expect(m.eventPosts == 2, "unreadable=\(unreadable): po restarcie bez ponownej informacji")
    }
  }

  /// Kryterium 3: każde źródło „wyłączone” wygrywa w każdej kombinacji pęku, informacji i pochodzenia instalacji.
  @Test func everyOffSourceWinsInEveryCombination() throws {
    enum Source: String, CaseIterable { case vault, file, fileNoId, lock, env, service }
    enum Vault: String, CaseIterable { case readable, empty, unreadable }
    enum Notice: String, CaseIterable { case none, vault, file }
    enum Install: String, CaseIterable { case fresh, build19 }
    var checked = 0
    for src in Source.allCases {
      for vault in Vault.allCases {
        for notice in Notice.allCases {
          for install in Install.allCases {
            // Wyłączenie w pęku i informacja w pęku istnieją tylko przy czytelnym wpisie.
            if src == .vault, vault != .readable { continue }
            if notice == .vault, vault != .readable { continue }
            let what = "\(src) \(vault) \(notice) \(install)"
            let m = Mac(env: src == .env ? ["DO_NOT_TRACK": "1"] : [:])
            // Budowa 19 zostawiła wpis w pęku po informacji z What's new i plik stanu z instalatora.
            if install == .build19 {
              if vault != .empty { m.record(TelemetrySwitchRecord(enabled: true, noticeShown: notice == .vault, noticeVersion: notice == .vault ? cur : 0)) }
            }
            if vault == .readable, install == .fresh {
              m.record(TelemetrySwitchRecord(enabled: true, noticeShown: notice == .vault, noticeVersion: notice == .vault ? cur : 0))
            }
            if vault == .unreadable {
              if m.store.items[TelemetryVault.switchAccount] == nil { m.store.items[TelemetryVault.switchAccount] = Data("x".utf8) }
              m.store.locked = [TelemetryVault.switchAccount]
            }
            if src == .vault { m.record(TelemetrySwitchRecord(enabled: false, noticeShown: notice == .vault, noticeVersion: notice == .vault ? cur : 0)) }
            // Plik stanu: z budowy 19 wybór instalatora bez bieżącej informacji; informacja zapisana przez aplikację;
            // wyłączenie z identyfikatorem (usługa, polecenie) albo bez niego (instalator, starsze polecenie).
            var state: [String: Any] = install == .build19 ? ["enabled": true, "noticeShown": "installer", "noticeVersion": 0] : [:]
            if notice == .file { state["noticeShown"] = "app"; state["noticeVersion"] = cur }
            if src == .file { state["enabled"] = false; state["offId"] = offA }
            if src == .fileNoId { state["enabled"] = false }
            if !state.isEmpty { m.writeState(state) }
            if src == .lock { try FileManager.default.createDirectory(atPath: m.files.dir, withIntermediateDirectories: true); FileManager.default.createFile(atPath: m.files.lock, contents: Data()) }
            if src == .service { m.transport.status = Mac.status(offSeen: true, offId: offA) }

            m.drive()
            #expect(!m.client.switchAllows, "\(what)")
            #expect(m.eventPosts == 0, "\(what)")
            #expect(!m.outboxExists, "\(what)")
            #expect(!m.client.noticeNeeded, "\(what): wyłączonemu nie trzeba informacji")
            #expect(![TelemetrySwitchReason.on, .noticePending].contains(m.reason), "\(what): \(m.reason)")
            // Usługa podejmuje tę samą decyzję: ramka „wyłączone” albo wyłącznik, który usługa widzi sama.
            let last = m.sink.states.last
            let serviceSeesItself = [.file, .fileNoId, .lock, .service].contains(src)
            #expect(serviceSeesItself || last?["enabled"] as? Bool == false, "\(what)")
            // Wyłączenie widziane przez aplikację leży w pliku stanu (nie zależy od pęku); zmienna nie jest zapisem.
            if src != .env { #expect(m.files.readState().off, "\(what)") }
            // Kolejne życie aplikacji (także z nieczytelnym pękiem) niczego nie włącza.
            if src == .lock { try? FileManager.default.removeItem(atPath: m.files.lock) }
            if src == .service { m.transport.status = Mac.status() }
            m.relaunch()
            m.drive()
            #expect(!m.client.switchAllows, "\(what) po restarcie")
            #expect(m.eventPosts == 0, "\(what) po restarcie")
            #expect(!m.outboxExists, "\(what) po restarcie")
            checked += 1
          }
        }
      }
    }
    // 5 źródeł poza pękiem × (3 + 2 + 2) stany pęku i informacji × 2 pochodzenia + wyłączenie w pęku × 3 × 2.
    #expect(checked == 76, "macierz przeszła wszystkie kombinacje (\(checked))")
  }

  /// Migracja z budowy 19: wyłączenie z pęku zostaje wyłączeniem i trafia do pliku stanu przy pierwszym starcie;
  /// gdy potem pęk przestanie się dawać odczytać, plik nadal wyłącza.
  @Test func build19OffStaysOffAndMovesIntoTheStateFile() {
    let m = Mac()
    m.record(TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: cur))
    m.writeState(["noticeShown": "installer", "noticeVersion": cur])
    m.client.helloSent()
    #expect(m.reason == .off)
    #expect(!m.client.noticeNeeded)
    #expect(m.files.readState().off)
    #expect(m.sink.states.last?["enabled"] as? Bool == false)
    #expect(m.sink.states.last?["offId"] as? String == m.files.readState().offId)
    m.drive()
    #expect(m.eventPosts == 0)
    // Pęk nieczytelny w następnym życiu: plik stanu trzyma wyłączenie.
    m.store.locked = [TelemetryVault.switchAccount]
    m.relaunch()
    m.drive()
    #expect(m.reason == .off)
    #expect(m.eventPosts == 0)
    #expect(!m.outboxExists)
    // Pęk pusty (wpis usunięty): to samo.
    m.store.locked = []
    m.store.items[TelemetryVault.switchAccount] = nil
    m.relaunch()
    m.drive()
    #expect(m.reason == .off)
    #expect(m.eventPosts == 0)
  }

  /// F3: wyłączenie zapisane w budowie 19 tylko w pęku, a pęk nieczytelny od pierwszego startu po aktualizacji.
  /// Usługa budowy 19 (`control.ts` w 53844860, `acceptStateFrame`) zapisywała wyłączenie z ramki aplikacji
  /// (`enabled:false` z identyfikatorem) w pliku stanu przez `writeOff`: `{enabled:false, offId}` plus informacja,
  /// która już leżała w pliku. Plik w tym kształcie wygrywa przy pęku nieczytelnym od pierwszego startu: nic nie
  /// wychodzi, informacja nie staje, Settings › About mówi „off”, także w kolejnym życiu aplikacji.
  @Test func build19VaultOnlyOffWithUnreadableVaultHoldsThroughTheBuild19StateFile() {
    // Kształty pliku z usługi budowy 19: kopia z .dmg (bez wpisu instalatora) i instalacja skryptem.
    let shapes: [[String: Any]] = [
      ["enabled": false, "offId": offA],
      ["enabled": false, "offId": offA, "noticeShown": "installer", "noticeVersion": 0],
      ["enabled": false, "offId": offA, "noticeShown": "installer", "noticeVersion": cur],
    ]
    for shape in shapes {
      let m = Mac()
      m.record(TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: cur))
      m.store.locked = [TelemetryVault.switchAccount]             // nieczytelny od pierwszego startu po aktualizacji
      m.writeState(shape)
      m.relaunch()
      m.client.helloSent()
      #expect(!m.client.noticeNeeded, "\(shape)")
      #expect(m.reason == .off, "\(shape): \(m.reason)")
      m.drive()
      #expect(!m.client.switchAllows, "\(shape)")
      #expect(m.eventPosts == 0, "\(shape)")
      #expect(!m.outboxExists, "\(shape)")
      #expect(m.files.readState().off && m.files.readState().offId == offA, "\(shape): wyłączenie z pliku zostaje")
      m.relaunch()
      m.drive()
      #expect(m.reason == .off, "\(shape) po restarcie")
      #expect(m.eventPosts == 0, "\(shape) po restarcie")
    }
  }

  /// F3, luka: wyłączenie z budowy 19, którego usługa 19 nie dostała (gest „off”, a potem aktualizacja bez ani jednego
  /// startu usługi z tą aplikacją), leży tylko w pęku. Gdy pęk jest nieczytelny od pierwszego startu, aplikacja tego
  /// wyłączenia nie widzi. Zostaje to, co daje decyzja 4: nic nie wychodzi, dopóki informacja z przełącznikiem nie
  /// stanie na ekranie jeszcze raz.
  @Test func build19OffLostWithTheVaultStillNeedsTheNoticeBeforeAnythingGoes() {
    let m = Mac()
    m.record(TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: cur))
    m.store.locked = [TelemetryVault.switchAccount]
    m.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": 0])
    m.relaunch()
    m.client.helloSent()
    m.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    m.client.refreshStatus()
    #expect(m.client.noticeNeeded, "informacja staje jeszcze raz")
    #expect(m.eventPosts == 0)
    #expect(!m.outboxExists)
    #expect(!m.client.switchAllows)
  }

  /// Wyłączenie w pęku wyłącza samo, także gdy pliku stanu nie da się zapisać (pod nazwą pliku stoi katalog):
  /// nic nie wychodzi, informacja nie staje, Settings › About mówi „off”.
  @Test func vaultOffHoldsWhenTheStateFileCannotBeWritten() throws {
    // Także wyłączenie sprzed informacji (gest „off” w budowie 19, zanim informacja stanęła).
    for notice in [true, false] {
      let m = Mac()
      m.record(TelemetrySwitchRecord(enabled: false, noticeShown: notice, noticeVersion: notice ? cur : 0))
      try FileManager.default.createDirectory(atPath: m.files.state, withIntermediateDirectories: true)
      m.client.helloSent()
      #expect(m.client.serviceActive == true)
      #expect(!m.client.noticeNeeded, "notice=\(notice): wyłączonemu nie trzeba informacji")
      m.drive()
      #expect(!m.files.readState().off, "kontrola: plik stanu nie wyłącza")
      #expect(!m.client.switchAllows, "notice=\(notice)")
      #expect(m.eventPosts == 0, "notice=\(notice)")
      #expect(!m.outboxExists, "notice=\(notice)")
      #expect(!m.client.noticeNeeded, "notice=\(notice)")
      #expect(m.reason == .off, "notice=\(notice)")
      #expect(m.sink.states.last?["enabled"] as? Bool == false, "notice=\(notice)")
    }
  }

  /// Migracja z budowy 19: stan „not yet” (brak wpisu, informacji nikt nie pokazał) zostaje zamknięty, dopóki
  /// informacja nie stanie na ekranie; potem włączone.
  @Test func build19NotYetTurnsOnOnlyAfterTheNotice() {
    let m = Mac()
    m.client.helloSent()
    m.drive()                                                    // `drive` pokazuje informację: osobno niżej bez niej
    let n = Mac()
    n.client.helloSent()
    n.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    n.client.refreshStatus()
    n.relaunch()
    n.client.helloSent()
    n.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(n.eventPosts == 0)
    #expect(n.reason == .noticePending)
    #expect(n.client.noticeNeeded)
    #expect(n.client.acknowledgeNotice())
    n.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(n.eventPosts == 1)
    #expect(m.reason == .on, "kontrola: z pokazaną informacją włączone")
  }

  /// Wyłączenie gestem trafia do pęku i do pliku stanu, zanim wyjdzie ramka; ponowne włączenie działa tylko gestem
  /// w aplikacji i zdejmuje wyłączenie z pliku.
  @Test func gestureOffIsWrittenToTheStateFileAndOnlyAGestureTurnsItBackOn() throws {
    let m = Mac()
    m.client.helloSent()
    #expect(m.client.acknowledgeNotice())
    _ = m.client.aboutInput()
    #expect(m.client.setByGesture(false))
    let file = m.files.readState()
    #expect(file.off && file.offId != nil && file.noticeSeen())
    #expect(m.sink.states.last?["offId"] as? String == file.offId)
    m.drive()
    #expect(m.reason == .off)
    #expect(m.eventPosts == 0)
    _ = m.client.aboutInput()
    #expect(m.client.setByGesture(true))
    #expect(!m.files.readState().off)
    #expect(m.reason == .on)
  }

  /// Zapisy w pliku stanu: wyłączenie zostaje przy zapisie informacji; dowiązanie pod nazwą katalogu = nic.
  @Test func stateFileWritesKeepTheOffAndDoNotFollowLinks() throws {
    let m = Mac()
    m.writeState(["enabled": false, "offId": offA])
    #expect(m.files.markNoticeShown(version: cur))
    var s = m.files.readState()
    #expect(s.off && s.offId == offA && s.noticeShown == "app" && s.noticeVersion == cur)
    #expect(m.files.writeOff(offId: String(repeating: "b2", count: 16)))
    s = m.files.readState()
    #expect(s.offId == offA, "plik, który już wyłącza, zostaje bez zmian")
    let bad = Mac()
    #expect(!bad.files.writeOff(offId: "/Users/x/KANAREK"), "zły identyfikator nie trafia do pliku")
    #expect(!FileManager.default.fileExists(atPath: bad.files.state))

    let base = FileManager.default.temporaryDirectory.appendingPathComponent("mo-telr2b-link-\(UUID().uuidString)").path
    let target = base + "/target"
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: base + "/telemetry", withDestinationPath: target)
    let linked = TelemetryFiles(dir: base + "/telemetry")
    #expect(!linked.writeOff(offId: offA))
    #expect(!linked.markNoticeShown(version: cur))
    #expect(try FileManager.default.contentsOfDirectory(atPath: target).isEmpty)
  }

  /// Linia informacji na pierwszym ekranie „Get started”: jedno zdanie i odnośnik do Settings › About, tylko gdy
  /// trzeba; podczas sprawdzania Maca jej nie ma.
  @Test func firstScreenCarriesTheReportsLineOnlyWhenNeeded() {
    let hub = HubFacts(daemonRunning: false, hooks: nil, claude: nil, onboarding: nil)
    let on = FirstLaunchList.make(FirstLaunchFacts(service: .waitsForStart, hub: hub, reportsNotice: true))
    #expect(on.reports == .standard)
    #expect(on.reports?.text == TelemetryCopy.firstLine)
    #expect(on.reports?.link.action == .hub(.telemetrySettings))
    #expect(on.steps.count == 3, "linia nie jest krokiem")
    #expect(FirstLaunchList.make(FirstLaunchFacts(service: .waitsForStart, hub: hub)).reports == nil)
    #expect(FirstLaunchList.make(FirstLaunchFacts(service: .checking, hub: hub, reportsNotice: true)).reports == nil)
    // Zdanie mówi o wysyłce i o tym, czego nie wysyła; bez słów zakazanych w tekstach o raportach.
    for w in ["anonymous", "no telemetry", "nothing is sent"] {
      #expect(!(TelemetryCopy.firstLine + TelemetryCopy.firstLineLink).lowercased().contains(w))
    }
  }

  /// Ekran z informacją: zapis „pokazana” w chwili pokazania, raz na pokazanie.
  @Test func noticeScreenRecordsAtTheMomentItIsShown() {
    var s = TelemetryNoticeScreen()
    var got: [Bool] = []
    got.append(s.shown(nil))
    got.append(s.shown(.update))
    got.append(s.shown(.update))                                  // przebudowa tego samego ekranu
    got.append(s.leave())
    got.append(s.shown(.agentInstall))                            // kolejne pokazanie
    #expect(got == [false, true, false, true, true])
  }
}
