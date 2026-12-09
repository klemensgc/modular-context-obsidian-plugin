// Klient telemetrii aplikacji na atrapach (pęk kluczy w pamięci, transport bez sieci, rura do tablicy linii, katalog
// tymczasowy zamiast ~/.modular-context). Sprawdza:
//   · bez pokazanej informacji i przy budowie, która nie zbiera (pusty token), klient nie wysyła, nie zapisuje niczego
//     do kolejki i nie tworzy identyfikatora instalacji;
//   · błąd Swift z kanarkiem w `localizedDescription` i w wartości powiązanej → sama klasa (w żądaniu i w kolejce);
//   · z raportu awarii z kanarkami w ścieżce binarki, nazwie maszyny i użytkownika wychodzą wyłącznie dozwolone pola;
//   · wyłączniki (plik blokady, zmienne, plik stanu, `offSeen`) zamykają i trafiają do pęku na stałe;
//   · ramki `telemetry.state` i `telemetry.key`: kształt, kolejność, klucz tylko dla budowy, która zbiera;
//   · odczyt plików niezaufanych: potok nazwany pod nazwą pliku stanu albo raportu nie wiesza, plik ponad limit
//     nie jest czytany (rozmiar przed odczytem i limit w pętli), czytany jest wyłącznie zwykły plik;
//   · każdy warunek zgody osobno (przełącznik, informacja, wersja informacji ze schematu) zamyka wszystkie drogi;
//   · kolejka: wiersz tylko do zwykłego pliku, potok nazwany pod tą nazwą nie wiesza i nic z niego nie wychodzi.
import Foundation
import Testing
@testable import MOCore

final class FakeTelemetryTransport: TelemetryTransport {
  /// Odpowiedź `GET /api/telemetry/status` (nil = brak odpowiedzi).
  var status: [String: Any]? = ["ok": true, "active": true, "offSeen": false]
  /// Kod odpowiedzi na `GET` (z ciałem `status`).
  var statusCode = 200
  /// Wynik `POST` (nil = usługa nie odpowiada).
  var postStatus: Int? = 202
  /// true = odpowiedzi na `POST` czekają w `held`, aż test je zwolni (`release`).
  var holdPosts = false
  var held: [(Int?) -> Void] = []
  var posts: [(path: String, body: String)] = []
  var gets: [String] = []

  func get(path: String, completion: @escaping (Int?, Data) -> Void) {
    gets.append(path)
    guard let status else { completion(nil, Data()); return }
    completion(statusCode, try! JSONSerialization.data(withJSONObject: status))
  }

  func postJSON(path: String, body: Data, completion: @escaping (Int?) -> Void) {
    posts.append((path, String(decoding: body, as: UTF8.self)))
    if holdPosts { held.append(completion) } else { completion(postStatus) }
  }

  /// Zwolnienie wstrzymanych odpowiedzi z wynikiem `status`.
  func release(_ status: Int?) {
    let h = held
    held.removeAll()
    for c in h { c(status) }
  }
}

private struct Rig {
  let store = FakeSecretStore()
  let transport = FakeTelemetryTransport()
  let sink = LinesSink()
  let files: TelemetryFiles
  var env: [String: String] = [:]
  let client: TelemetryClient
  var logs: [String] { logBox.lines }
  let logBox = LogBox()

  final class LogBox { var lines: [String] = [] }

  static let defaultCommon: [TelemetryProperty: TelemetryValue] = [.appVersion: .literal("1.0.0-beta.6"), .build: .int(42)]

  init(env: [String: String] = [:], common: [TelemetryProperty: TelemetryValue] = Rig.defaultCommon,
       random: ((Int) -> Data)? = nil) {
    files = TelemetryFiles(dir: FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel6-\(UUID().uuidString)/telemetry").path)
    self.env = env
    let box = logBox
    let rnd = random ?? { Data((0..<$0).map { UInt8($0 &+ 7) }) }
    client = TelemetryClient(vault: TelemetryVault(store: store, random: rnd), files: files,
                             transport: transport, sink: sink, env: { env }, common: common,
                             now: { Date(timeIntervalSince1970: 1_800_000_000.5) }, log: { box.lines.append($0) })
  }

  var outbox: String { (try? String(contentsOfFile: files.outbox, encoding: .utf8)) ?? "" }
  var outboxRows: [[String: Any]] {
    outbox.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
  }
  /// Właściwości z każdego żądania do usługi.
  var postedProperties: [[String: Any]] {
    transport.posts.compactMap { p in
      ((try? JSONSerialization.jsonObject(with: Data(p.body.utf8))) as? [String: Any])?["properties"] as? [String: Any]
    }
  }
  var installIdExists: Bool { FileManager.default.fileExists(atPath: files.installId) }

  func writeState(_ o: [String: Any]) {
    try! FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: o).write(to: URL(fileURLWithPath: files.state))
  }

  func switchOn() { _ = client.vault.markNoticeShown() }
}

/// Błędy z treścią w opisie i w wartości powiązanej.
private enum CanaryError: Error, LocalizedError {
  case failed(path: String)
  var errorDescription: String? { "KANAREK-N12 description /Users/x/KANAREK-N4/x" }
}

private struct CanaryStructError: Error, CustomStringConvertible {
  let detail = "KANAREK-N12 associated"
  var description: String { detail }
}

@Suite struct TelemetryErrorClassTests {
  @Test func canaryInDescriptionAndAssociatedValueGivesOnlyTheClass() throws {
    let errors: [Error] = [
      CanaryError.failed(path: "/Users/x/KANAREK-N4/projekt-KANAREK-N3"),
      CanaryStructError(),
      DockPathsError.badPort("KANAREK-N14"),
      NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [NSFilePathErrorKey: "/Users/x/KANAREK-N4/x",
                                                               NSLocalizedDescriptionKey: "KANAREK-N12 file"]),
      NSError(domain: "com.example.KANAREK-N7", code: 3, userInfo: [NSLocalizedDescriptionKey: "KANAREK-N12"]),
      URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "http://KANAREK-N6.ts.net/x"]),
    ]
    // Kontrola: kanarek naprawdę siedzi w opisie i w wartości powiązanej.
    #expect(errors[0].localizedDescription.contains("KANAREK"))
    #expect("\(errors[0])".contains("KANAREK"))
    #expect("\(errors[2])".contains("KANAREK"))
    let classes = errors.map(Telemetry.errorClass)
    #expect(classes.map(\.name) == ["other", "other", "DockPathsError", "NSCocoaErrorDomain", "other", "NSURLErrorDomain"])
    #expect(classes[3].code == 260)
    #expect(classes[5].code == URLError.timedOut.rawValue)
    for c in classes { #expect(!c.name.contains("KANAREK")) }

    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    for (i, e) in errors.enumerated() { r.client.noteError(site: TelemetrySite.allCases[i % TelemetrySite.allCases.count], class: Telemetry.errorClass(e)) }
    #expect(r.transport.posts.count == errors.count)
    for p in r.transport.posts { #expect(!p.body.contains("KANAREK")) }
    // Usługa nie odpowiada: te same błędy do kolejki, także bez kanarka.
    r.transport.postStatus = nil
    for e in errors { r.client.noteError(site: .voice, class: Telemetry.errorClass(e)) }
    #expect(!r.outbox.isEmpty)
    #expect(!r.outbox.contains("KANAREK"))
    #expect(!r.installIdExists)
  }

  @Test func sameErrorAtMostFiveTimesPerLaunch() {
    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    for _ in 0..<9 { r.client.noteError(site: .displaySend, class: .named("DisplayTransportError")) }
    #expect(r.transport.posts.count == TelemetryClient.perErrorMax)
  }
}

@Suite struct TelemetryCrashReportTests {
  static func report(binary: String = "moduleONE") -> Data {
    let header: [String: Any] = ["app_name": binary, "name": binary, "timestamp": "2026-11-20 10:00:00.00 +0100", "bug_type": "309",
                                 "os_version": "macOS 15.5 (24F74)", "incident_id": "KANAREK-N5-incident", "bundleID": "com.receptionos.moduleone"]
    let body: [String: Any] = [
      "procPath": "/Users/x/KANAREK-N7-user/Applications/KANAREK-N4/moduleONE.app/Contents/MacOS/moduleONE",
      "procName": binary, "userName": "KANAREK-N7-user", "computerName": "KANAREK-N5-MacBook", "hostName": "KANAREK-N5-host.local",
      "crashReporterKey": "KANAREK-N5-key", "modelCode": "Mac14,2", "sleepWakeUUID": "KANAREK-N5-uuid",
      "exception": ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x0 KANAREK-N12",
                    "codes": "0x1, 0x0"],
      "termination": ["code": 11, "namespace": "SIGNAL", "indicator": "Segmentation fault: 11 KANAREK-N12",
                      "byProc": "exc handler KANAREK-N2"],
      "faultingThread": 1,
      "usedImages": [
        ["name": "libsystem_kernel.dylib", "path": "/usr/lib/system/libsystem_kernel.dylib"],
        ["name": binary, "path": "/Users/x/KANAREK-N7-user/Applications/KANAREK-N4/moduleONE.app/Contents/MacOS/moduleONE"],
      ],
      "threads": [
        ["queue": "KANAREK-N3-queue", "frames": [["imageIndex": 1, "symbol": "KANAREK-N3.otherThread()"]]],
        ["triggered": true, "queue": "com.apple.main-thread", "frames": [
          ["imageIndex": 0, "symbol": "__pthread_kill KANAREK-N12", "imageOffset": 1234],
          ["imageIndex": 1, "symbol": "closure #1 in TelemetryClient.noteError(site:class:)", "imageOffset": 99],
          ["imageIndex": 1, "symbol": "KANAREKN3Project.open(_:)", "imageOffset": 98],
          ["imageIndex": 1, "symbol": "DaemonSupervisor.start() -> ()", "imageOffset": 97],
        ]],
      ],
      "asi": ["libsystem_c.dylib": ["KANAREK-N12 abort() called"]],
      "vmSummary": "KANAREK-N4 /Users/x/KANAREK-N7-user",
    ]
    var d = try! JSONSerialization.data(withJSONObject: header)
    d.append(0x0A)
    d.append(try! JSONSerialization.data(withJSONObject: body))
    return d
  }

  @Test func onlyAllowedFieldsLeaveTheReport() throws {
    let s = try #require(TelemetryCrashReport.parse(Self.report(), binaryName: "moduleONE"))
    #expect(s.exceptionType.name == "EXC_BAD_ACCESS")
    #expect(s.signal == .named("SIGSEGV", code: 11))
    #expect(s.frames.map(\.function) == ["TelemetryClient.noteError", "<fn>", "DaemonSupervisor.start"])
    let props = try #require(s.properties)
    let text = TelemetryJSON.object(props).canonical
    #expect(!text.contains("KANAREK"))
    #expect(!text.contains("/Users"))
    #expect(Set(props.keys) == ["$exception_list", "$exception_fingerprint", "origin", "error_class", "handled", "error_code"])
    #expect(props["origin"] == .string("app_crash"))
    guard case let .array(list)? = props["$exception_list"], case let .object(item)? = list.first else { Issue.record("list"); return }
    #expect(Set(item.keys) == ["type", "value", "mechanism", "stacktrace"])
    #expect(item["value"] == .string("app_crash"))
    // Cała droga: klient → żądanie do usługi i (przy martwej usłudze) kolejka, bez kanarka.
    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    r.client.noteCrash(s)
    r.transport.postStatus = nil
    r.client.noteCrash(s)
    #expect(r.transport.posts.count == 2)
    #expect(!r.transport.posts[0].body.contains("KANAREK"))
    #expect(r.outbox.contains("app_crash"))
    #expect(!r.outbox.contains("KANAREK"))
  }

  @Test func otherAppsAndOtherFormatsAreIgnored() {
    #expect(TelemetryCrashReport.parse(Self.report(binary: "Safari"), binaryName: "moduleONE") == nil)
    #expect(TelemetryCrashReport.parse(Data("Process: moduleONE [1]\nPath: /Users/x\n".utf8), binaryName: "moduleONE") == nil)
    let unknown = String(decoding: Self.report(), as: UTF8.self)
      .replacingOccurrences(of: "EXC_BAD_ACCESS", with: "EXC_KANAREK").replacingOccurrences(of: "SIGSEGV", with: "SIGKANAREK")
    let s = TelemetryCrashReport.parse(Data(unknown.utf8), binaryName: "moduleONE")
    #expect(s?.exceptionType.name == "other")
    #expect(s?.signal.name == "other")
  }

  @Test func newestReportAfterLastLaunchOnly() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel6-dr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let old = dir.appendingPathComponent("moduleONE-2026-01-01-000000.ips")
    try Self.report().write(to: old)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: old.path)
    try Self.report(binary: "Safari").write(to: dir.appendingPathComponent("Safari-2026-01-02-000000.ips"))
    #expect(TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: Date(timeIntervalSince1970: 2_000)) == nil)
    try Self.report().write(to: dir.appendingPathComponent("moduleONE-2026-11-20-100000.ips"))
    let found = TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: Date(timeIntervalSince1970: 2_000))
    #expect(found?.name == "moduleONE-2026-11-20-100000.ips")
    // Dowiązanie pod nazwą raportu nie jest czytane.
    let link = dir.appendingPathComponent("moduleONE-2026-11-21-100000.ips")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
    #expect(TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: Date(timeIntervalSince1970: 2_000))?.name
            == "moduleONE-2026-11-20-100000.ips")
  }
}

@Suite struct TelemetryClientTests {
  @Test func withoutNoticeNothingIsSentOrQueuedAndNoIdIsCreated() {
    let r = Rig()
    r.client.refreshStatus()                                    // budowa zbiera, ale informacji nie pokazano
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    r.client.noteError(site: .voice, class: .other)
    r.transport.postStatus = nil
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    r.client.serviceUnavailable(lastKnownActive: true)
    #expect(r.transport.posts.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
    #expect(!r.installIdExists)
    #expect(r.store.items[TelemetryVault.sealAccount] != nil, "klucz pieczęci powstaje dla budowy, która zbiera")
  }

  @Test func emptyTokenBuildSendsAndQueuesNothing() {
    let r = Rig()
    r.switchOn()
    r.transport.status = ["ok": true, "active": false, "offSeen": false]   // pusty token: usługa bez kolejki
    r.client.emit(.appLaunched, [.firstLaunch: .bool(true)])                // przed odpowiedzią: czeka w pamięci
    r.client.helloSent()
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    r.client.noteError(site: .voice, class: .other)
    r.transport.postStatus = nil
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    r.client.serviceUnavailable(lastKnownActive: false)
    #expect(r.client.serviceActive == false)
    #expect(r.transport.posts.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: r.files.dir), "katalog telemetrii nie powstaje")
    #expect(r.store.items[TelemetryVault.sealAccount] == nil, "bez klucza pieczęci")
    #expect(!r.sink.types.contains("telemetry.key"))
  }

  @Test func serviceAnswersEventGoesToTheRouteWithAppProperties() throws {
    let r = Rig()
    r.switchOn()
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false), .displays: .int(2)])   // czeka na odpowiedź usługi
    #expect(r.transport.posts.isEmpty)
    r.client.helloSent()
    #expect(r.transport.posts.count == 1)
    let body = try #require(try JSONSerialization.jsonObject(with: Data(r.transport.posts[0].body.utf8)) as? [String: Any])
    #expect(r.transport.posts[0].path == "/api/telemetry/event")
    #expect(Set(body.keys) == ["event", "properties"])
    #expect(body["event"] as? String == "app_launched")
    let props = body["properties"] as! [String: Any]
    #expect(Set(props.keys) == ["first_launch", "displays", "app_version", "build"])
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
  }

  @Test func deadServiceWritesOneValidRowToTheQueue() throws {
    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    r.transport.postStatus = nil
    r.client.emit(.updateChecked, [.state: .literal("offline"), .background: .bool(true)])
    let lines = r.outbox.split(separator: "\n")
    #expect(lines.count == 1)
    let row = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
    #expect(Set(row.keys) == ["v", "src", "event", "timestamp", "properties"])
    #expect(row["src"] as? String == "app")
    #expect(row["event"] as? String == "update_checked")
    #expect(row["timestamp"] as? String == "2027-01-15T08:00:00.500Z")
    let attrs = try FileManager.default.attributesOfItem(atPath: r.files.outbox)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(!r.installIdExists)
  }

  @Test func eventsWaitingForTheServiceGoToTheQueueOnlyForABuildThatCollected() {
    let r = Rig()
    r.switchOn()
    r.transport.status = nil                                     // usługa nie wstaje
    r.client.helloSent()
    r.client.emit(.settingsSectionOpened, [.section: .literal("voice")])
    r.client.serviceUnavailable(lastKnownActive: false)
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
    r.client.emit(.settingsSectionOpened, [.section: .literal("voice")])
    r.client.serviceUnavailable(lastKnownActive: true)
    #expect(r.outbox.split(separator: "\n").count == 1)
  }

  @Test func switchesCloseAndAreRecordedForGood() {
    // Plik blokady.
    var r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    try! FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: r.files.lock, contents: Data())
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.isEmpty)
    #expect(r.client.vault.load().record?.enabled == false)
    try? FileManager.default.removeItem(atPath: r.files.lock)
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.isEmpty, "usunięcie pliku blokady niczego nie włącza")
    #expect(r.sink.lines.last?["enabled"] as? Bool == false)

    // Zmienne środowiskowe (bez zapisu w pęku).
    for env in [["DO_NOT_TRACK": "1"], ["MO_TELEMETRY": "off"], ["MODULAROS_TELEMETRY_DISABLED": "yes"]] {
      r = Rig(env: env)
      r.switchOn()
      r.client.refreshStatus()
      r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
      #expect(r.transport.posts.isEmpty, "\(env)")
      #expect(r.client.vault.load().record?.enabled == true)
    }
    #expect(TelemetryEnv.off(["DO_NOT_TRACK": "0", "MO_TELEMETRY": "1"]) == nil)

    // `enabled:false` w pliku stanu i `offSeen` usługi.
    r = Rig()
    r.switchOn()
    r.writeState(["enabled": false, "noticeShown": "installer"])
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false)
    r = Rig()
    r.switchOn()
    r.transport.status = ["ok": true, "active": true, "offSeen": true]
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false)
    // `enabled:true` w pliku niczego nie włącza, gdy przełącznik już jest w pęku.
    r.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": 1])
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false)
  }

  @Test func installerChoiceIsAdoptedOnceAndOnlyWithItsNotice() {
    var r = Rig()
    r.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": 1])
    r.client.helloSent()
    #expect(r.client.vault.load().record == TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: 1))
    #expect(r.sink.lines.last { $0["t"] as? String == "telemetry.state" }?["enabled"] as? Bool == true)

    r = Rig()
    r.writeState(["enabled": true])                                   // bez informacji: nic
    r.client.refreshStatus()
    #expect(r.client.vault.load() == .none)

    r = Rig()
    r.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": 1])
    r.transport.status = ["ok": true, "active": false]                // budowa nie zbiera: pęk nietknięty
    r.client.refreshStatus()
    #expect(r.store.items.isEmpty)
  }

  /// Każdy warunek zgody osobno, przy budowie, która zbiera: przełącznik włączony, informacja pokazana, informacja
  /// w wersji wymaganej przez schemat (po poszerzeniu zakresu wysyłka czeka na ponowne pokazanie). Brak jednego =
  /// zero żądań i zero wierszy kolejki na każdej drodze. Pokazanie informacji otwiera wysyłkę, ale nie włącza
  /// przełącznika wyłączonego.
  @Test func eachConsentConditionAloneKeepsEverythingClosed() throws {
    let cur = TelemetrySchema.noticeVersion
    #expect(cur >= 1, "kontrola: wersja 0 jest poniżej wymaganej")
    let cases: [(String, TelemetrySwitchRecord, Bool)] = [
      ("wyłączony", TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: cur), false),
      ("informacja niepokazana", TelemetrySwitchRecord(enabled: true, noticeShown: false, noticeVersion: cur), true),
      ("informacja w starszej wersji", TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: cur - 1), true),
    ]
    for (what, rec, opensAfterNotice) in cases {
      let r = Rig()
      r.store.items[TelemetryVault.switchAccount] = try JSONEncoder().encode(rec)
      #expect(r.client.vault.load() == .record(rec), "\(what)")
      driveEveryPath(r)
      #expect(r.client.serviceActive == true, "\(what)")
      #expect(r.transport.posts.isEmpty, "\(what)")
      #expect(!FileManager.default.fileExists(atPath: r.files.outbox), "\(what)")
      #expect(!r.installIdExists, "\(what)")
      // Usługa dostaje ten sam stan, więc jej bramka też zostaje zamknięta.
      let frame = r.sink.lines.last { $0["t"] as? String == "telemetry.state" }
      #expect(frame?["enabled"] as? Bool == rec.enabled, "\(what)")
      #expect(frame?["noticeShown"] as? Bool == rec.noticeShown, "\(what)")
      #expect(frame?["noticeVersion"] as? Int == rec.noticeVersion, "\(what)")
      expectOpensAfterNotice(r, opensAfterNotice, what)
    }
  }

  /// Wybór z instalatora bez wersji informacji (albo ze starszą) jest przyjmowany jako informacja w wersji niższej
  /// niż wymagana: nic nie wychodzi, dopóki aplikacja nie pokaże informacji w bieżącej wersji.
  @Test func installerChoiceWithoutTheCurrentNoticeVersionSendsNothing() throws {
    let cur = TelemetrySchema.noticeVersion
    let states: [[String: Any]] = [
      ["enabled": true, "noticeShown": "installer"],
      ["enabled": true, "noticeShown": "installer", "noticeVersion": cur - 1],
    ]
    for state in states {
      let r = Rig()
      r.writeState(state)
      driveEveryPath(r)
      #expect(r.client.vault.load() == .record(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: cur - 1)),
              "\(state)")
      #expect(r.transport.posts.isEmpty, "\(state)")
      #expect(!FileManager.default.fileExists(atPath: r.files.outbox), "\(state)")
      #expect(!r.installIdExists, "\(state)")
      expectOpensAfterNotice(r, true, "\(state)")
    }
  }

  @Test func framesAfterHelloShapeOrderAndKeyOnce() throws {
    let r = Rig()
    r.switchOn()
    r.client.helloSent()
    #expect(r.sink.types == ["telemetry.state", "telemetry.key"])
    let st = r.sink.lines[0]
    #expect(Set(st.keys) == ["t", "v", "n", "enabled", "noticeShown", "noticeVersion"])
    #expect(st["n"] as? Int == 1)
    #expect(st["enabled"] as? Bool == true)
    let keyText = try #require(r.sink.lines[1]["key"] as? String)
    let key = try #require(B64URL.decode(keyText))
    #expect(key.count == 32)
    #expect(Set(r.sink.lines[1].keys) == ["t", "v", "key"])
    #expect(!r.logs.joined().contains(r.sink.lines[1]["key"] as! String), "klucz nie trafia do logu")
    // Ten sam stan drugi raz nie wychodzi; zmiana stanu tak, z rosnącym `n`.
    r.client.sendState()
    #expect(r.sink.types.count == 2)
    r.client.vault.setEnabledByGesture(false)
    r.client.sendState()
    #expect(r.sink.lines.last?["n"] as? Int == 2)
    // Nowe dziecko: znowu stan i klucz (ten sam klucz z pęku).
    r.client.helloSent()
    #expect(Array(r.sink.types.suffix(2)) == ["telemetry.state", "telemetry.key"])
    #expect(r.sink.lines.last?["key"] as? String == r.sink.lines[1]["key"] as? String)
  }

  @Test func filesAreReadWithoutFollowingLinks() throws {
    let r = Rig()
    try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
    let target = (r.files.dir as NSString).appendingPathComponent("elsewhere.json")
    try Data(#"{"enabled":false}"#.utf8).write(to: URL(fileURLWithPath: target))
    try FileManager.default.createSymbolicLink(atPath: r.files.state, withDestinationPath: target)
    #expect(r.files.readState() == .empty)
    try FileManager.default.createSymbolicLink(atPath: r.files.outbox, withDestinationPath: target)
    #expect(!r.files.appendOutbox(Data(#"{"v":1}"#.utf8)))
    #expect(try String(contentsOfFile: target, encoding: .utf8) == #"{"enabled":false}"#)
    #expect(!r.files.appendOutbox(Data("a\nb".utf8)))
  }
}

/// Każda droga zdarzenia: przed odpowiedzią usługi (czeka w pamięci), po odpowiedzi (żądanie), przy martwej usłudze
/// (kolejka) i po zgaśnięciu usługi z oczekującymi zdarzeniami.
private func driveEveryPath(_ r: Rig) {
  r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
  r.client.helloSent()
  r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
  r.client.noteError(site: .voice, class: .other)
  r.transport.postStatus = nil
  r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
  r.client.noteError(site: .voice, class: .other)
  r.client.serviceUnavailable(lastKnownActive: true)
  r.transport.postStatus = 202
}

/// Po `markNoticeShown()`: `opens` = jedno żądanie, a przy martwej usłudze jeden wiersz kolejki; inaczej nadal nic.
private func expectOpensAfterNotice(_ r: Rig, _ opens: Bool, _ what: String) {
  #expect(r.client.vault.markNoticeShown(), "\(what)")
  r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
  #expect(r.transport.posts.count == (opens ? 1 : 0), "\(what)")
  r.transport.postStatus = nil
  r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
  #expect(r.outbox.split(separator: "\n").count == (opens ? 1 : 0), "\(what)")
  #expect(!r.installIdExists, "\(what)")
}

/// Wynik `body` albo nil, gdy nie wrócił w `seconds`. Ciało biegnie na własnym wątku, a limit liczy się od chwili,
/// w której ciało naprawdę ruszyło: wspólna pula kolejek pod obciążeniem całego zestawu rusza z opóźnieniem, które
/// nie mówi nic o badanym kodzie. Zawieszone otwarcie potoku nazwanego z `fifos` jest po limicie zwalniane (drugi
/// koniec otwarty i zamknięty), żeby wątek testu skończył się zamiast wisieć do końca procesu.
private func within<T>(_ seconds: Int = 10, releasing fifos: [String], _ body: @escaping () -> T) -> T? {
  let started = DispatchSemaphore(value: 0)
  let done = DispatchSemaphore(value: 0)
  let box = LockedBox<T>()
  Thread {
    started.signal()
    box.set(body())
    done.signal()
  }.start()
  // Start wątku nie zależy od badanego kodu; ten limit chroni tylko przed systemem, który wątku nie da.
  guard started.wait(timeout: .now() + .seconds(120)) == .success else {
    Issue.record("wątek testu nie wystartował")
    return nil
  }
  if done.wait(timeout: .now() + .seconds(seconds)) == .success { return box.value }
  for f in fifos {
    let w = open(f, O_RDWR | O_NONBLOCK)
    if w >= 0 { usleep(200_000); close(w) }
  }
  _ = done.wait(timeout: .now() + .seconds(10))
  return nil
}

private func makeFifo(_ path: String) throws {
  try #require(mkfifo(path, 0o600) == 0, "mkfifo \(errno)")
}

/// Reguły ochronne odczytu plików niezaufanych (plik stanu i raporty awarii), każda osobno i razem:
/// potok nazwany nie wiesza, rozmiar sprawdzany przed odczytem, limit w pętli odczytu, tylko zwykły plik.
@Suite struct TelemetryFileGuardTests {
  static let reportMax = TelemetryCrashReport.maxBytes

  /// Treść ponad `max` bajtów, która po wczytaniu byłaby poprawnym JSON-em z `fields`.
  static func padded(_ fields: [String: Any], over max: Int) -> Data {
    var o = fields
    o["pad"] = String(repeating: "x", count: max)
    return try! JSONSerialization.data(withJSONObject: o)
  }

  @Test func fifoUnderTheStateNameDoesNotHang() throws {
    let r = Rig()
    try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
    try makeFifo(r.files.state)
    let files = r.files
    let state = within(releasing: [files.state]) { files.readState() }
    #expect(state == .empty, "odczyt pliku stanu nie wrócił albo dał coś innego niż pusty stan")
    let opened = within(releasing: [files.state]) { () -> Bool in
      guard let fd = TelemetryFiles.openRegular(files.state, max: TelemetryFiles.stateMaxBytes) else { return false }
      close(fd)
      return true
    }
    #expect(opened == false)
  }

  @Test func stateLargerThanTheLimitIsIgnored() throws {
    for fields: [String: Any] in [["enabled": false], ["enabled": true, "noticeShown": "installer", "noticeVersion": 1]] {
      let r = Rig()
      let big = Self.padded(fields, over: TelemetryFiles.stateMaxBytes)
      // Kontrola: po wczytaniu ta treść coś by znaczyła.
      let parsed = try #require(try JSONSerialization.jsonObject(with: big) as? [String: Any])
      #expect(parsed["enabled"] as? Bool == fields["enabled"] as? Bool)
      #expect(big.count > TelemetryFiles.stateMaxBytes)
      try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
      try big.write(to: URL(fileURLWithPath: r.files.state))
      #expect(r.files.readState() == .empty, "\(fields)")
      // Rozmiar odrzuca już otwarcie, zanim cokolwiek zostanie przeczytane.
      #expect(TelemetryFiles.openRegular(r.files.state, max: TelemetryFiles.stateMaxBytes) == nil)
      // Wyłącznik w pliku stanu z dużym plikiem niczego też nie włącza.
      r.client.refreshStatus()
      #expect(r.client.vault.load() == .none)
    }
    // Kontrola: ta sama treść w granicy limitu jest czytana.
    let r = Rig()
    r.writeState(["enabled": false])
    #expect(r.files.readState().off)
    let fd = try #require(TelemetryFiles.openRegular(r.files.state, max: TelemetryFiles.stateMaxBytes))
    close(fd)
  }

  @Test func readLoopStopsPastTheLimit() throws {
    let max = TelemetryFiles.stateMaxBytes
    for (count, accepted) in [(max + 1, false), (max, true)] {
      var p: [Int32] = [0, 0]
      try #require(pipe(&p) == 0)
      let bytes = [UInt8](repeating: 0x20, count: count)
      #expect(write(p[1], bytes, bytes.count) == bytes.count)
      close(p[1])
      let got = TelemetryFiles.readAll(p[0], max: max)
      close(p[0])
      #expect((got != nil) == accepted, "\(count) B")
      if accepted { #expect(got?.count == max) }
    }
  }

  @Test func onlyRegularFilesAreOpened() {
    #expect(TelemetryFiles.openRegular("/dev/null", max: 4096) == nil)
    #expect(TelemetryFiles.readRegular("/dev/null", max: 4096) == nil)
    #expect(TelemetryFiles.readRegular(FileManager.default.temporaryDirectory.path, max: 4096) == nil)
  }

  /// Kolejka: wiersz trafia wyłącznie do zwykłego pliku pod nazwą `outbox.jsonl`. Potok nazwany z czytelnikiem daje
  /// się otworzyć do zapisu, więc odrzuca go dopiero sprawdzenie typu; potok bez czytelnika nie wiesza otwarcia.
  @Test func queueIsAppendedOnlyToARegularFile() throws {
    let line = Data(#"{"v":1}"#.utf8)
    var buf = [UInt8](repeating: 0, count: 256)

    let r = Rig()
    let files = r.files
    try FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    try makeFifo(files.outbox)
    let reader = open(files.outbox, O_RDONLY | O_NONBLOCK)
    try #require(reader >= 0)
    defer { close(reader) }
    // Kontrola: ten potok przyjmuje zapis od piszącego, który go otworzy tak jak kolejka.
    let probe = open(files.outbox, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK)
    try #require(probe >= 0)
    #expect(write(probe, "x", 1) == 1)
    close(probe)
    #expect(read(reader, &buf, buf.count) == 1)
    #expect(within(releasing: [files.outbox]) { files.appendOutbox(line) } == false, "potok z czytelnikiem")
    #expect(read(reader, &buf, buf.count) <= 0, "z potoku nic nie da się przeczytać")

    // Potok bez czytelnika.
    let r2 = Rig()
    let files2 = r2.files
    try FileManager.default.createDirectory(atPath: files2.dir, withIntermediateDirectories: true)
    try makeFifo(files2.outbox)
    #expect(within(releasing: [files2.outbox]) { files2.appendOutbox(line) } == false, "potok bez czytelnika")

    // Katalog pod nazwą kolejki.
    let r3 = Rig()
    try FileManager.default.createDirectory(atPath: r3.files.outbox, withIntermediateDirectories: true)
    #expect(!r3.files.appendOutbox(line))
    #expect(try FileManager.default.contentsOfDirectory(atPath: r3.files.outbox).isEmpty)
  }

  /// Kolejka: jeden niepusty wiersz w granicy rozmiaru, bez końca linii w środku; katalog 0700, plik 0600.
  @Test func queueLineRulesAndPermissions() throws {
    let r = Rig()
    let bad: [(String, Data)] = [
      ("pusty", Data()),
      ("ponad limit", Data(repeating: 0x20, count: TelemetryFiles.lineMaxBytes + 1)),
      ("\\n", Data("a\nb".utf8)),
      ("\\r", Data("a\rb".utf8)),
    ]
    for (what, d) in bad {
      #expect(!r.files.appendOutbox(d), "\(what)")
      #expect(!FileManager.default.fileExists(atPath: r.files.outbox), "\(what)")
    }
    // Kontrola: wiersz dokładnie w limicie przechodzi, a luźne prawa katalogu są zaciskane.
    try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    #expect(r.files.appendOutbox(Data(repeating: 0x20, count: TelemetryFiles.lineMaxBytes)))
    #expect(r.outbox.utf8.count == TelemetryFiles.lineMaxBytes + 1)
    let dirMode = try FileManager.default.attributesOfItem(atPath: r.files.dir)[.posixPermissions] as? NSNumber
    #expect(dirMode?.intValue == 0o700)
    let fileMode = try FileManager.default.attributesOfItem(atPath: r.files.outbox)[.posixPermissions] as? NSNumber
    #expect(fileMode?.intValue == 0o600)
  }

  /// Katalog telemetrii podmieniony na dowiązanie do cudzego katalogu: ani zmiana praw cudzego katalogu, ani wiersz
  /// w nim (wprost i przez klienta przy martwej usłudze).
  @Test func queueDirectoryBehindALinkIsNotTouched() throws {
    let r = Rig()
    let parent = (r.files.dir as NSString).deletingLastPathComponent
    let other = (parent as NSString).appendingPathComponent("someone-else")
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try FileManager.default.createSymbolicLink(atPath: r.files.dir, withDestinationPath: other)
    #expect(!r.files.appendOutbox(Data(#"{"v":1}"#.utf8)))
    r.switchOn()
    r.client.refreshStatus()
    r.transport.postStatus = nil
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.count == 1, "kontrola: zdarzenie poszło do usługi")
    let mode = try FileManager.default.attributesOfItem(atPath: other)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o755)
    #expect(try FileManager.default.contentsOfDirectory(atPath: other).isEmpty)
  }

  @Test func fifoAndOversizedCrashReportAreNotRead() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel6-dr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let since = Date(timeIntervalSince1970: 2_000)
    let fifo = dir.appendingPathComponent("moduleONE-2026-11-23-100000.ips").path
    try makeFifo(fifo)
    #expect(within(releasing: [fifo]) { TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: since)?.name ?? "" }
            == "", "potok nazwany pod nazwą raportu")

    // Raport ponad limit, który po wczytaniu byłby poprawny i z tej aplikacji.
    var big = TelemetryCrashReportTests.report()
    big.append(contentsOf: [UInt8](repeating: 0x20, count: Self.reportMax))
    #expect(big.count > Self.reportMax)
    #expect(TelemetryCrashReport.parse(big, binaryName: "moduleONE") != nil, "kontrola: treść jest poprawnym raportem")
    let bigPath = dir.appendingPathComponent("moduleONE-2026-11-22-100000.ips").path
    try big.write(to: URL(fileURLWithPath: bigPath))
    #expect(within(releasing: [fifo]) { TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: since)?.name ?? "" }
            == "", "raport ponad limit")
    #expect(TelemetryFiles.openRegular(bigPath, max: Self.reportMax) == nil)

    // Kontrola: ten sam raport w granicy limitu jest czytany.
    try TelemetryCrashReportTests.report().write(to: URL(fileURLWithPath: bigPath))
    #expect(TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: since)?.name == "moduleONE-2026-11-22-100000.ips")
    // Potok nazwany podstawiony pod nazwę już po wyborze pliku też nie wiesza odczytu.
    #expect(within(releasing: [fifo]) { TelemetryFiles.readRegular(fifo, max: Self.reportMax) == nil } == true)
  }
}

/// Reguły ochronne klienta, pęku i plików, każda z przypadkiem, który pada po jej wyłączeniu.
@Suite struct TelemetryGuardRuleTests {
  /// Właściwości wspólne podaje aplikacja (wersja, numer budowy, wersja systemu): każda przez typ ze schematu. Wartość
  /// spoza typu albo właściwość spoza schematu wypada, na każdej drodze (żądanie i kolejka).
  @Test func commonValuesOutsideTheirTypeNeverReachTheRequestOrTheQueue() throws {
    let bad: [TelemetryProperty: TelemetryValue] = [
      .appVersion: .literal("1.0.0 /Users/x/KANAREK-N4"), .osVersion: .literal("KANAREK-N5-host"), .build: .int(-1),
      .section: .literal("about"),
    ]
    let r = Rig(common: bad)
    r.switchOn()
    r.client.refreshStatus()
    r.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    r.client.noteError(site: .voice, class: .other)
    r.transport.postStatus = nil
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    r.client.noteError(site: .keychain, class: .other)
    #expect(r.transport.posts.count == 4)
    let rows = r.outboxRows
    #expect(rows.count == 2)
    #expect(!r.outbox.contains("KANAREK"))
    let all = r.postedProperties + rows.compactMap { $0["properties"] as? [String: Any] }
    #expect(all.count == 6)
    for (i, p) in all.enumerated() {
      for k in ["app_version", "os_version", "build", "section"] { #expect(p[k] == nil, "\(i): \(k)") }
    }
    for p in r.transport.posts { #expect(!p.body.contains("KANAREK")) }

    // Kontrola: te same właściwości w swoim typie przechodzą.
    let ok = Rig(common: [.appVersion: .literal("1.0.0-beta.6"), .osVersion: .literal("15.5"), .build: .int(42)])
    ok.switchOn()
    ok.client.refreshStatus()
    ok.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    let p = try #require(ok.postedProperties.first)
    #expect(p["app_version"] as? String == "1.0.0-beta.6")
    #expect(p["os_version"] as? String == "15.5")
    #expect(p["build"] as? Int == 42)
  }

  /// Plik blokady: błąd odczytu też wyłącza (katalog bez prawa przeszukania = EACCES, plik w miejscu katalogu =
  /// ENOTDIR). Tylko brak pliku (ENOENT) zostawia zbieranie otwarte.
  @Test func lockReadErrorAlsoCloses() throws {
    try #require(getuid() != 0, "prawa katalogu nie działają dla roota")
    var st = stat()

    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
    #expect(!r.files.lockPresent(), "kontrola: brak pliku blokady")
    try #require(chmod(r.files.dir, 0) == 0)
    defer { _ = chmod(r.files.dir, 0o700) }
    #expect(lstat(r.files.lock, &st) != 0 && errno == EACCES, "kontrola: odczyt pliku blokady kończy się EACCES")
    #expect(r.files.lockPresent())
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.transport.posts.isEmpty)
    #expect(r.client.vault.load().record?.enabled == false)

    let r2 = Rig()
    r2.switchOn()
    r2.client.refreshStatus()
    try FileManager.default.createDirectory(atPath: (r2.files.dir as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: URL(fileURLWithPath: r2.files.dir))
    #expect(lstat(r2.files.lock, &st) != 0 && errno == ENOTDIR, "kontrola: odczyt pliku blokady kończy się ENOTDIR")
    #expect(r2.files.lockPresent())
    r2.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r2.transport.posts.isEmpty)
    #expect(r2.client.vault.load().record?.enabled == false)

    // Kontrola: brak katalogu telemetrii (ENOENT) = otwarte.
    let r3 = Rig()
    r3.switchOn()
    r3.client.refreshStatus()
    #expect(!r3.files.lockPresent())
    r3.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r3.transport.posts.count == 1)
  }

  /// Plik stanu czytany ściśle: `enabled` tylko jako wartość logiczna JSON-a (liczba i napis = brak), `noticeShown`
  /// tylko `installer` albo `app`, `noticeVersion` tylko liczba całkowita 0…999999 (nie wartość logiczna).
  @Test func stateFileValuesAreReadStrictly() {
    let none = TelemetryFileState.empty
    func st(_ off: Bool, _ on: Bool, _ n: String?, _ v: Int?) -> TelemetryFileState {
      TelemetryFileState(off: off, enabledTrue: on, noticeShown: n, noticeVersion: v)
    }
    let cases: [([String: Any], TelemetryFileState)] = [
      (["enabled": true, "noticeShown": "installer", "noticeVersion": 1], st(false, true, "installer", 1)),
      (["enabled": false], st(true, false, nil, nil)),
      (["enabled": 1, "noticeShown": "installer", "noticeVersion": 1], st(false, false, "installer", 1)),
      (["enabled": 0], none),
      (["enabled": "true"], none),
      (["enabled": "false"], none),
      (["noticeShown": "app"], st(false, false, "app", nil)),
      (["noticeShown": "Installer"], none),
      (["noticeShown": "agent"], none),
      (["noticeShown": 1], none),
      (["noticeVersion": 999_999], st(false, false, nil, 999_999)),
      (["noticeVersion": true], none),
      (["noticeVersion": 1.5], none),
      (["noticeVersion": -1], none),
      (["noticeVersion": 1_000_000], none),
      (["noticeVersion": "1"], none),
    ]
    for (o, want) in cases {
      let r = Rig()
      r.writeState(o)
      #expect(r.files.readState() == want, "\(o)")
    }
    // Liczba w miejscu wartości logicznej nie jest wyborem instalatora (pęk zostaje pusty) ani wyłączeniem: raporty
    // są domyślnie włączone, a informacja z instalatora jest zapisem „pokazana”.
    let r = Rig()
    r.writeState(["enabled": 1, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion])
    r.client.helloSent()
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(r.client.vault.load() == .none)
    #expect(r.transport.posts.count == 1)
    // `enabled: false` napisane jako liczba też nie wyłącza, ale napisane poprawnie wyłącza zawsze.
    let o = Rig()
    o.writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion])
    o.client.helloSent()
    o.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(o.transport.posts.isEmpty)
    // Wybór pokazany przez aplikację (`noticeShown: app`) nie jest wyborem instalatora.
    let a = Rig()
    a.writeState(["enabled": true, "noticeShown": "app", "noticeVersion": TelemetrySchema.noticeVersion])
    a.client.helloSent()
    #expect(a.client.vault.load() == .none)
  }

  /// Odpowiedź usługi: `active` liczy się tylko jako `true` (nie `1`, nie napis) i tylko przy kodzie 200.
  @Test func serviceAnswerCountsOnlyAsStrictTrueWithStatus200() {
    for (answer, code) in [(["ok": true, "active": 1] as [String: Any], 200), (["ok": true, "active": "true"], 200),
                           (["ok": true, "active": true], 500)] {
      let r = Rig()
      r.switchOn()
      r.transport.status = answer
      r.transport.statusCode = code
      r.client.helloSent()
      r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
      #expect(r.client.serviceActive != true, "\(answer) \(code)")
      #expect(r.transport.posts.isEmpty, "\(answer) \(code)")
      #expect(!r.sink.types.contains("telemetry.key"), "\(answer) \(code)")
    }
  }

  /// Do pierwszej odpowiedzi usługi czeka najwyżej `pendingMax` zdarzeń; po odpowiedzi wychodzą tylko te, które
  /// bramka nadal przepuszcza (wyłączenie zobaczone w międzyczasie zamyka także czekające).
  @Test func pendingIsCappedAndRecheckedAtDelivery() throws {
    let r = Rig()
    r.switchOn()
    for _ in 0..<(TelemetryClient.pendingMax + 5) { r.client.emit(.settingsSectionOpened, [.section: .literal("about")]) }
    r.client.helloSent()
    #expect(r.transport.posts.count == TelemetryClient.pendingMax)

    let l = Rig()
    l.switchOn()
    l.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    try FileManager.default.createDirectory(atPath: l.files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: l.files.lock, contents: Data())
    l.client.helloSent()
    #expect(l.transport.posts.isEmpty)
  }

  /// Kolejka po nieudanej wysyłce: tylko gdy usługa nie odpowiedziała (odmowa usługi to nie brak odpowiedzi) i gdy
  /// w chwili porażki ta budowa nadal zbiera, a bramka jest otwarta.
  @Test func queueAfterAFailedSendIsRecheckedAtFailure() throws {
    for code in [400, 413, 429] {
      let r = Rig()
      r.switchOn()
      r.client.refreshStatus()
      r.transport.postStatus = code
      r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
      #expect(!FileManager.default.fileExists(atPath: r.files.outbox), "\(code)")
    }
    // Usługa zmieniła zdanie (nowe dziecko: `active:false`) między wysyłką a porażką.
    let a = Rig()
    a.switchOn()
    a.client.refreshStatus()
    a.transport.holdPosts = true
    a.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    a.transport.status = ["ok": true, "active": false, "offSeen": false]
    a.client.refreshStatus()
    a.transport.release(nil)
    #expect(!FileManager.default.fileExists(atPath: a.files.outbox))
    // Plik blokady pojawił się między wysyłką a porażką.
    let b = Rig()
    b.switchOn()
    b.client.refreshStatus()
    b.transport.holdPosts = true
    b.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    try FileManager.default.createDirectory(atPath: b.files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: b.files.lock, contents: Data())
    b.transport.release(nil)
    #expect(!FileManager.default.fileExists(atPath: b.files.outbox))
    // Kontrola: bez zmian po drodze porażka daje jeden wiersz.
    let c = Rig()
    c.switchOn()
    c.client.refreshStatus()
    c.transport.holdPosts = true
    c.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    c.transport.release(nil)
    #expect(c.outboxRows.count == 1)
  }

  /// Budowa, która nie zbiera, zapisuje w pęku i w pliku stanu najwyżej wyłączenie (bez klucza pieczęci, bez wiersza,
  /// bez identyfikatora instalacji, bez zapisu „informacja pokazana”, bez żądania).
  @Test func buildThatDoesNotCollectMayOnlyRecordOff() throws {
    let r = Rig()
    r.transport.status = ["ok": true, "active": false, "offSeen": true]
    r.client.helloSent()
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    #expect(!r.client.acknowledgeNotice())
    #expect(Set(r.store.items.keys) == [TelemetryVault.switchAccount])
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.transport.posts.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: r.files.dir) == ["state.json"])
    let file = r.files.readState()
    #expect(file.off && file.noticeShown == nil)
  }

  /// Ramka klucza: raz na dziecko i tylko 32 bajty.
  @Test func keyFrameOncePerChildAndOnlyThirtyTwoBytes() throws {
    let r = Rig()
    r.switchOn()
    r.client.helloSent()
    r.client.refreshStatus()
    r.client.refreshStatus()
    #expect(r.sink.types.filter { $0 == "telemetry.key" }.count == 1)
    for n in [0, 31, 33] { #expect(throws: (any Error).self, "\(n)") { _ = try TelemetryFrames.key(Data(count: n)) } }
    #expect(try TelemetryFrames.key(Data(count: 32)).count > 0)
    // Generator losowy, który da zły rozmiar: klucz nie powstaje i nic nie wychodzi.
    let s = Rig(random: { Data(count: $0 - 1) })
    s.switchOn()
    s.client.helloSent()
    #expect(s.store.items[TelemetryVault.sealAccount] == nil)
    #expect(!s.sink.types.contains("telemetry.key"))
  }
}

@Suite struct TelemetryVaultRuleTests {
  static func encoded(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) }

  /// Wpis przełącznika, którego nie da się odczytać (zły format, inna wersja wpisu, ujemna wersja informacji, wpis
  /// cudzej tożsamości), sam niczego nie otwiera: bez zapisu o informacji w pliku stanu nic nie wychodzi żadną drogą,
  /// a pęk nie dostaje nowego wpisu (informację zapisuje wtedy plik stanu, `TelemetryAboutTests`).
  @Test func unreadableSwitchRecordClosesEverything() throws {
    let cur = TelemetrySchema.noticeVersion
    let bad: [(String, Data)] = [
      ("nie JSON", Data("x".utf8)),
      ("v:2", Self.encoded(["v": 2, "enabled": true, "noticeShown": true, "noticeVersion": cur])),
      ("noticeVersion:-1", Self.encoded(["v": 1, "enabled": true, "noticeShown": true, "noticeVersion": -1])),
      ("brak pola", Self.encoded(["v": 1, "enabled": true, "noticeVersion": cur])),
    ]
    for (what, d) in bad {
      let r = Rig()
      r.store.items[TelemetryVault.switchAccount] = d
      #expect(r.client.vault.load() == .unreadable, "\(what)")
      #expect(!r.client.vault.load().collecting, "\(what)")
      driveEveryPath(r)
      #expect(r.transport.posts.isEmpty, "\(what)")
      #expect(!FileManager.default.fileExists(atPath: r.files.outbox), "\(what)")
      let before = r.store.items[TelemetryVault.switchAccount]
      #expect(!r.client.vault.markNoticeShown(), "\(what)")
      #expect(r.store.items[TelemetryVault.switchAccount] == before, "\(what)")
      // Plik instalatora nie zastępuje nieczytelnego wpisu.
      r.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": cur])
      r.client.refreshStatus()
      #expect(r.store.items[TelemetryVault.switchAccount] == before, "\(what)")
    }
    let l = Rig()
    l.store.items[TelemetryVault.switchAccount] = try JSONEncoder().encode(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: cur))
    l.store.locked = [TelemetryVault.switchAccount]
    #expect(l.client.vault.load() == .unreadable)
    driveEveryPath(l)
    #expect(l.transport.posts.isEmpty)
    // Kontrola: poprawny wpis jest czytany i zbiera.
    let ok = Rig()
    ok.store.items[TelemetryVault.switchAccount] = Self.encoded(["v": 1, "enabled": true, "noticeShown": true, "noticeVersion": cur])
    #expect(ok.client.vault.load().collecting)
  }

  /// Klucz pieczęci: zły wpis albo wpis nieczytelny = brak klucza, bez cichej podmiany; bez `create` nic nie powstaje.
  @Test func sealKeyIsNeverReplacedSilently() throws {
    let key32 = B64URL.encode(Data(repeating: 1, count: 32))
    let bad: [(String, Data)] = [
      ("nie JSON", Data("x".utf8)),
      ("v:2", Self.encoded(["v": 2, "key": key32])),
      ("31 bajtów", Self.encoded(["v": 1, "key": B64URL.encode(Data(repeating: 1, count: 31))])),
      ("nie base64url", Self.encoded(["v": 1, "key": "!!!" + String(key32.dropFirst(3))])),
    ]
    for (what, d) in bad {
      let r = Rig()
      r.store.items[TelemetryVault.sealAccount] = d
      #expect(r.client.vault.sealKey(create: true) == nil, "\(what)")
      #expect(r.store.items[TelemetryVault.sealAccount] == d, "\(what)")
      r.switchOn()
      r.client.helloSent()
      #expect(!r.sink.types.contains("telemetry.key"), "\(what)")
    }
    let l = Rig()
    l.store.items[TelemetryVault.sealAccount] = Self.encoded(["v": 1, "key": key32])
    l.store.locked = [TelemetryVault.sealAccount]
    #expect(l.client.vault.sealKey(create: true) == nil)
    #expect(!l.store.replaced.contains(TelemetryVault.sealAccount))
    let m = Rig()
    #expect(m.client.vault.sealKey(create: false) == nil)
    #expect(m.store.items[TelemetryVault.sealAccount] == nil)
    // Kontrola: poprawny wpis daje klucz.
    let ok = Rig()
    ok.store.items[TelemetryVault.sealAccount] = Self.encoded(["v": 1, "key": key32])
    #expect(ok.client.vault.sealKey(create: false) == Data(repeating: 1, count: 32))
  }
}

@Suite struct TelemetryEnvRuleTests {
  @Test func everyValueOfEveryVariable() {
    for v in ["0", "false", "off", "no", "disabled", " OFF ", "False"] { #expect(TelemetryEnv.off("MO_TELEMETRY", v), "\(v)") }
    for v in ["1", "on", "yes", "", "true", "maybe"] { #expect(!TelemetryEnv.off("MO_TELEMETRY", v), "\(v)") }
    #expect(!TelemetryEnv.off("MO_TELEMETRY", nil))
    for n in ["DO_NOT_TRACK", "MODULAROS_TELEMETRY_DISABLED"] {
      for v in ["1", "yes", "true", "on", " 1 "] { #expect(TelemetryEnv.off(n, v), "\(n)=\(v)") }
      for v in ["0", "false", "", " 0 ", "FALSE"] { #expect(!TelemetryEnv.off(n, v), "\(n)=\(v)") }
      #expect(!TelemetryEnv.off(n, nil))
    }
    #expect(TelemetryEnv.off(["MO_TELEMETRY": "1", "DO_NOT_TRACK": "1"]) == "DO_NOT_TRACK")
  }

  /// Wartość wyłączająca z powłoki logowania liczy się także wtedy, gdy proces ma tę zmienną bez wyłączenia.
  @Test func loginShellOffCountsWhenTheProcessDoesNotSwitchOff() {
    #expect(TelemetryEnv.off(TelemetryEnv.merged(process: [:], login: ["DO_NOT_TRACK": "1"])) == "DO_NOT_TRACK")
    #expect(TelemetryEnv.off(TelemetryEnv.merged(process: ["DO_NOT_TRACK": "0"], login: ["DO_NOT_TRACK": "1"])) == "DO_NOT_TRACK")
    #expect(TelemetryEnv.off(TelemetryEnv.merged(process: ["MO_TELEMETRY": "off"], login: ["MO_TELEMETRY": "1"])) == "MO_TELEMETRY")
    #expect(TelemetryEnv.off(TelemetryEnv.merged(process: ["DO_NOT_TRACK": "0"], login: [:])) == nil)
    #expect(TelemetryEnv.merged(process: ["HOME": "/Users/x"], login: ["PATH": "/bin"]).isEmpty, "tylko zmienne wyłączające")
  }
}

/// Reguły ochronne raportu awarii, ramek i klasy błędu (z podstawioną listą tam, gdzie lista dzisiaj sama zasłania regułę).
@Suite struct TelemetryCrashRuleTests {
  static func report(threads: [[String: Any]], faulting: Any? = nil, termination: [String: Any]? = ["code": 11]) -> Data {
    let header: [String: Any] = ["app_name": "moduleONE", "bug_type": "309"]
    var body: [String: Any] = [
      "exception": ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"],
      "usedImages": [["name": "moduleONE", "path": "/x"]],
      "threads": threads,
    ]
    if let faulting { body["faultingThread"] = faulting }
    if let termination { body["termination"] = termination }
    var d = try! JSONSerialization.data(withJSONObject: header)
    d.append(0x0A)
    d.append(try! JSONSerialization.data(withJSONObject: body))
    return d
  }

  static let frame: [String: Any] = ["imageIndex": 0, "symbol": "TelemetryClient.emit(_:_:)"]

  @Test func atMostThirtyFramesFromTheReportAndInTheEvent() throws {
    let s = try #require(TelemetryCrashReport.parse(Self.report(threads: [["triggered": true, "frames": Array(repeating: Self.frame, count: 40)]]),
                                                    binaryName: "moduleONE"))
    #expect(s.frames.count == 30)
    let many = Array(repeating: TelemetryFrame(symbol: "TelemetryClient.emit", inApp: true), count: 40)
    let p = try #require(TelemetryException.properties(origin: "app_crash", type: .other, errorClass: .other, site: nil, handled: false, frames: many))
    guard case let .array(list)? = p["$exception_list"], case let .object(item)? = list.first,
          case let .object(st)? = item["stacktrace"], case let .array(frames)? = st["frames"] else { Issue.record("kształt"); return }
    #expect(frames.count == 30)
  }

  /// Wątek, który padł: `triggered`, a bez niego `faultingThread` tylko w zakresie listy wątków.
  @Test func faultingThreadIndexIsBoundsChecked() throws {
    for idx in [99, -1, 1] as [Any] {
      let s = TelemetryCrashReport.parse(Self.report(threads: [["frames": [Self.frame]]], faulting: idx), binaryName: "moduleONE")
      #expect(s != nil && s!.frames.isEmpty, "\(idx)")
    }
    let s = TelemetryCrashReport.parse(Self.report(threads: [["frames": [Self.frame]]], faulting: 0), binaryName: "moduleONE")
    #expect(s?.frames.map(\.function) == ["TelemetryClient.emit"], "kontrola: indeks w zakresie")
  }

  /// Kod zakończenia: tylko liczba całkowita (nie wartość logiczna, nie ułamek) w zakresie schematu.
  @Test func terminationCodeIsAnIntegerInRange() {
    for code in [true, 11.5, 1e12, "11"] as [Any] {
      let s = TelemetryCrashReport.parse(Self.report(threads: [], termination: ["code": code]), binaryName: "moduleONE")
      #expect(s?.signal.code == nil, "\(code)")
    }
    #expect(TelemetryCrashReport.parse(Self.report(threads: []), binaryName: "moduleONE")?.signal.code == 11)
  }

  /// Wybór raportu: tylko `<binarka>-….ips`; plik z treścią tej aplikacji pod inną nazwą albo z innym rozszerzeniem
  /// nie jest czytany.
  @Test func onlyReportsNamedForThisBinary() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel6-names-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let since = Date(timeIntervalSince1970: 2_000)
    let good = dir.appendingPathComponent("moduleONE-2026-11-20-100000.ips")
    try TelemetryCrashReportTests.report().write(to: good)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000)], ofItemAtPath: good.path)
    for n in ["Other-2026-11-21-100000.ips", "moduleONE-2026-11-21-100000.txt", "moduleONEx.ips"] {
      try TelemetryCrashReportTests.report().write(to: dir.appendingPathComponent(n))
    }
    #expect(TelemetryCrashReport.newest(in: dir.path, binaryName: "moduleONE", since: since)?.name == "moduleONE-2026-11-20-100000.ips")
  }

  @Test func framesOutsideTheAppBinaryKeepNoName() throws {
    let f = TelemetryFrame(symbol: "TelemetryClient.emit", inApp: false)
    #expect(f.function == "<fn>")
    let p = try #require(TelemetryException.properties(origin: "app_crash", type: .other, errorClass: .other, site: nil, handled: false,
                                                       frames: [f, TelemetryFrame(symbol: "TelemetryClient.emit", inApp: true)]))
    let text = TelemetryJSON.object(p).canonical
    #expect(text.contains(#""filename":"other""#) && text.contains(#""filename":"moduleONE""#))
  }

  /// Nazwa funkcji z ramki: wzór bez spacji, do 80 znaków, bez pustych części, każda część na liście.
  @Test func functionNameRulesHoldEvenForNamesOnTheList() {
    #expect(TelemetryFrame.cleanFunction("a b", known: ["a b"]) == "<fn>", "spacja")
    #expect(TelemetryFrame.cleanFunction("A-B", known: ["A-B"]) == "<fn>", "znak spoza wzoru")
    let long = Array(repeating: "A", count: 41).joined(separator: ".")
    #expect(long.count == 81)
    #expect(TelemetryFrame.cleanFunction(long, known: ["A"]) == "<fn>", "ponad 80 znaków")
    #expect(TelemetryFrame.cleanFunction(String(long.dropLast(2)), known: ["A"]) == String(long.dropLast(2)), "kontrola: 79 znaków")
    #expect(TelemetryFrame.cleanFunction("A..A", known: ["A", ""]) == "<fn>", "pusta część")
    #expect(TelemetryFrame.cleanFunction("A.B", known: ["A"]) == "<fn>", "część spoza listy")
    #expect(TelemetryFrame.cleanFunction("closure #1 in A.B(x:)", known: ["A", "B"]) == "A.B", "kontrola")
  }
}

private final class __WrapperError: NSError, @unchecked Sendable {}

@Suite struct TelemetryErrorClassRuleTests {
  /// Opakowanie `NSError` (`NS…`, `__…`) nie daje klasy nawet wtedy, gdy jego nazwa jest na liście: decyduje domena.
  @Test func wrapperTypeNamesNeverBecomeTheClass() {
    let known: Set<String> = ["NSError", "__WrapperError", "NSCocoaErrorDomain"]
    #expect(TelemetryErrors.errorClass(NSError(domain: NSCocoaErrorDomain, code: 4), known: known).name == "NSCocoaErrorDomain")
    #expect(TelemetryErrors.errorClass(__WrapperError(domain: NSCocoaErrorDomain, code: 4), known: known).name == "NSCocoaErrorDomain")
    #expect(TelemetryErrors.errorClass(NSError(domain: "com.example.KANAREK-N7", code: 1), known: known).name == "other")
    #expect(TelemetryErrors.errorClass(DockPathsError.badPort("x"), known: ["DockPathsError"]).name == "DockPathsError", "kontrola")
  }

  @Test func codesOutsideTheSchemaRangeAreDropped() {
    let big = Int(Int32.max) + 1
    #expect(Telemetry.errorClass(NSError(domain: NSCocoaErrorDomain, code: big)).code == nil)
    #expect(Telemetry.errorClass(NSError(domain: NSCocoaErrorDomain, code: Int(Int32.min) - 1)).code == nil)
    #expect(TelemetryErrorClass.named("NSCocoaErrorDomain", code: big).code == nil)
    #expect(TelemetryErrorClass.named("NSCocoaErrorDomain", code: -25300).code == -25300, "kontrola")
    #expect(TelemetryErrorClass.named("KANAREK-N12").name == "other")
    #expect(TelemetryErrorClass.osStatus(-25308) == .named("NSOSStatusErrorDomain", code: -25308))
    #expect(TelemetryErrorClass.osStatus(-25308).name == "NSOSStatusErrorDomain")
  }

  /// Błąd mowy trafia do telemetrii tylko jako awaria silnika; cisza, anulowanie i słowa po „stop” nie.
  @Test func speechErrorIsReportedOnlyAsAnEngineFailure() {
    #expect(TelemetryErrorClass.speech(domain: "kAFAssistantErrorDomain", code: 1101, input: .failed(.engineFailed))
            == .named("kAFAssistantErrorDomain", code: 1101))
    #expect(TelemetryErrorClass.speech(domain: "kLSRErrorDomain", code: 7, input: nil)?.name == "kLSRErrorDomain")
    #expect(TelemetryErrorClass.speech(domain: "kAFAssistantErrorDomain", code: 1110, input: .failed(.nothingHeard)) == nil)
    #expect(TelemetryErrorClass.speech(domain: "kAFAssistantErrorDomain", code: 1110, input: .result("KANAREK-N1")) == nil)
  }

  /// Klasy miejsc wpiętych w aplikacji są na liście (inaczej każde zgłoszenie byłoby `other`).
  @Test func classesOfWiredSitesAreOnTheList() {
    #expect(Telemetry.errorClass(CommanderFailure.forbidden).name == "CommanderFailure")
    for d in ["NSOSStatusErrorDomain", "kAFAssistantErrorDomain", "kLSRErrorDomain", "SFSpeechErrorDomain"] {
      #expect(TelemetryErrorClass.named(d).name == d)
    }
  }
}

@Suite struct TelemetryInactiveBuildRuleTests {
  /// Usługa tego życia odpowiedziała `active:false`, a poprzednie życie zbierało (`lastKnownActive`): zdarzenia
  /// sprzed odpowiedzi i po niej nie trafiają do kolejki, gdy usługa potem zgaśnie.
  @Test func answerFalseWinsOverAnEarlierLifeThatCollected() {
    let r = Rig()
    r.switchOn()
    r.transport.status = ["ok": true, "active": false, "offSeen": false]
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])           // przed odpowiedzią: czeka w pamięci
    r.client.helloSent()
    r.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    r.client.noteError(site: .voice, class: .other)
    r.client.serviceUnavailable(lastKnownActive: true)
    #expect(r.transport.posts.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: r.files.dir))
    // Kontrola: bez odpowiedzi usługi to samo zdarzenie trafia do kolejki.
    let c = Rig()
    c.switchOn()
    c.transport.status = nil
    c.client.helloSent()
    c.client.emit(.settingsSectionOpened, [.section: .literal("about")])
    c.client.serviceUnavailable(lastKnownActive: true)
    #expect(c.outboxRows.count == 1)
  }
}

/// Przełącznik telemetrii z pęku kluczy czytany raz, nie przy każdym zdarzeniu (odczyt pęku na wątku głównym może
/// pokazać monit). Wyłączenie widziane po drodze nadal zamyka bramkę od razu.
@Suite struct TelemetrySwitchCacheTests {
  @Test func dziesiecZdarzenJedenOdczytPeku() {
    let r = Rig()
    r.switchOn()
    r.store.reads = 0
    // przed odpowiedzią usługi zdarzenia czekają w pamięci; bramka aplikacji sprawdzana przy każdym
    for _ in 0..<10 { r.client.emit(.settingsSectionOpened, [.section: .literal("about")]) }
    #expect(r.store.reads == 1)
    r.client.refreshStatus()
    #expect(r.transport.posts.count == 10)
  }

  @Test func wylaczenieGestemZamykaOdRazuMimoPamieci() {
    let r = Rig()
    r.switchOn()
    r.client.refreshStatus()
    r.client.noteError(site: .voice, class: .named("A"))
    #expect(r.transport.posts.count == 1)
    _ = r.client.aboutInput()
    #expect(r.client.setByGesture(false))
    r.client.noteError(site: .voice, class: .named("B"))
    #expect(r.transport.posts.count == 1)
    // plik blokady widziany po drodze też zamyka, mimo przełącznika w pamięci
    let s = Rig()
    s.switchOn()
    s.client.refreshStatus()
    try! FileManager.default.createDirectory(atPath: s.files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: s.files.lock, contents: Data())
    s.client.noteError(site: .voice, class: .named("C"))
    #expect(s.transport.posts.isEmpty)
  }
}
