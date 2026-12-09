// Settings › About i informacja o raportach na atrapach (pęk kluczy w pamięci, atrapa usługi bez sieci, rura do
// tablicy linii, katalog tymczasowy zamiast ~/.modular-context). Sprawdza:
//   · model stanu dla każdego powodu wyłączenia (przełącznik, plik blokady, DO_NOT_TRACK i pozostałe zmienne,
//     informacja niepokazana, budowa bez tokenu, flaga zdalna, usługa, która nie odpowiada);
//   · przy budowie, która nie zbiera (pusty token), sekcja mówi „This build sends nothing.” i nic nie da się włączyć;
//   · wysyłka nie rusza przed zapisem „informacja pokazana”; zapis niesie wersję informacji ze schematu;
//   · wyłączenie widziane przez aplikację zostaje po usunięciu pliku blokady albo pliku stanu;
//   · `enabled:false` w pliku stanu (polecenie, trasa): zwykłe „off”, a gest „turn on” zdejmuje je z pliku przed
//     ramką „włączone” (zapis bez podążania za dowiązaniem, przez świeży plik tymczasowy);
//   · linia klawiszy jest jedynym źródłem akcji (klawisz spoza linii nic nie robi);
//   · wiersz informacji w „What's new”: wariant aktualizacji i wariant instalacji przez agenta.
import Foundation
import Testing
@testable import MOCore

private final class Mem: FlagStorage {
  var v: [String: Any] = [:]
  func object(forKey k: String) -> Any? { v[k] }
  func set(_ value: Any?, forKey k: String) { v[k] = value }
  func removeObject(forKey k: String) { v[k] = nil }
}

/// Rura do usługi, która przy każdej ramce zapisuje też, czy plik stanu w tej chwili mówił `enabled:false`.
private final class ProbeSink: RemoteFrameSink {
  var lines: [[String: Any]] = []
  var fileOffAtSend: [Bool] = []
  var files: TelemetryFiles?
  func send(_ line: Data) {
    lines.append((try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:])
    fileOffAtSend.append(files?.readState().off ?? false)
  }
}

private struct AboutRig {
  let store = FakeSecretStore()
  let transport = FakeTelemetryTransport()
  let sink = ProbeSink()
  let files: TelemetryFiles
  let client: TelemetryClient

  init(env: [String: String] = [:], status: [String: Any]? = AboutRig.status()) {
    files = TelemetryFiles(dir: FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel7-\(UUID().uuidString)/telemetry").path)
    transport.status = status
    client = TelemetryClient(vault: TelemetryVault(store: store, random: { Data(repeating: 9, count: $0) }), files: files,
                             transport: transport, sink: sink, env: { env },
                             common: [.appVersion: .literal("1.0.0-beta.6"), .build: .int(42)],
                             now: { Date(timeIntervalSince1970: 1_800_000_000) })
    sink.files = files
  }

  static let id = "3f9a61d2-7b4e-4c19-a0d5-88e2f6b1c21e"

  static func status(active: Bool = true, reason: String = "open", envVar: String? = nil, installId: String? = AboutRig.id,
                     offSeen: Bool = false, offId: String? = nil) -> [String: Any] {
    ["ok": true, "active": active, "errors": ["open": reason == "open", "reason": reason],
     "usage": ["open": reason == "open", "reason": reason], "envVar": envVar ?? NSNull(), "appFrame": true,
     "offSeen": offSeen, "offId": offId ?? NSNull(), "installId": installId ?? NSNull()]
  }

  /// Identyfikatory wyłączeń, jak je składa usługa (32 znaki szesnastkowe).
  static let offA = String(repeating: "a1", count: 16)
  static let offB = String(repeating: "b2", count: 16)

  var reason: TelemetrySwitchReason { TelemetryAbout.reason(client.aboutInput()) }

  func model(_ focus: AboutRow = .reports, armed: Bool = false) -> AboutPaneModel {
    AboutPane.make(AboutPaneInput(version: "1.0.0-beta.6", update: nil, telemetry: client.aboutInput(), focus: focus, resetArmed: armed))
  }

  var eventPosts: [String] { transport.posts.filter { $0.path == "/api/telemetry/event" }.map(\.body) }
  var stateFrames: [[String: Any]] { sink.lines.filter { ($0["t"] as? String) == "telemetry.state" } }

  func lock() {
    try! FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: files.lock, contents: Data())
  }

  func unlock() { try? FileManager.default.removeItem(atPath: files.lock) }

  /// Plik stanu tak, jak go zostawia `dockd telemetry off` albo trasa wyłączenia (informacja z instalatora zostaje).
  func fileOff(noticeVersion: Int = TelemetrySchema.noticeVersion) {
    writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": noticeVersion])
  }

  func writeState(_ o: [String: Any]) {
    try! FileManager.default.createDirectory(atPath: files.dir, withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: o).write(to: URL(fileURLWithPath: files.state))
  }

  var stateText: String { (try? String(contentsOfFile: files.state, encoding: .utf8)) ?? "" }

  func noticeAndOn() { _ = client.vault.markNoticeShown() }
}

private func words(_ m: AboutPaneModel) -> [String] { m.keys.map { $0.label.isEmpty ? $0.word : "\($0.label) \($0.word)".trimmingCharacters(in: .whitespaces) } }
private func help(_ m: AboutPaneModel) -> [String] { m.help.map(\.text) }

@Suite struct TelemetryAboutReasonTests {
  @Test func emptyTokenSaysThisBuildSendsNothing() {
    let r = AboutRig(status: AboutRig.status(active: false, reason: "token-empty", installId: nil))
    r.client.refreshStatus()
    #expect(r.reason == .buildSendsNothing)
    let m = r.model()
    #expect(m.line(.reports)?.value == "off")
    #expect(m.line(.reports)?.dimmed == true)
    #expect(help(m) == [TelemetryCopy.build])
    #expect(!words(m).contains { $0.hasPrefix("space") || $0.hasPrefix("↵") })
    #expect(m.line(.installId)?.value == "none")
    #expect(m.line(.installId)?.dimmed == true)
    #expect(help(r.model(.installId)) == [TelemetryCopy.build])
    // Nic nie da się włączyć ani zapisać jako pokazane; nic nie wychodzi i nic nie leży w pęku.
    #expect(!r.client.setByGesture(true))
    #expect(!r.client.acknowledgeNotice())
    #expect(!r.client.noticeNeeded)
    #expect(r.client.vault.load() == .none)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(true)])
    #expect(r.eventPosts.isEmpty)
    // Raporty są domyślnie „włączone”, ale informacji nikt nie pokazał: ramka nie otwiera bramki usługi.
    #expect(!r.stateFrames.contains { $0["noticeShown"] as? Bool == true })
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
    // Plik blokady w takiej budowie: nadal prawda o budowie (pierwszy powód wygrywa), wyłączenie zapisane.
    r.lock()
    #expect(r.reason == .buildSendsNothing)
    #expect(r.client.vault.load().record?.enabled == false)
  }

  @Test func lockFileGreysTheSwitchAndNamesThePath() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.lock()
    #expect(r.reason == .lockFile)
    let m = AboutPane.make(AboutPaneInput(version: "1", update: nil, telemetry: r.client.aboutInput(),
                                          lockPath: "~/.modular-context/telemetry/disabled", focus: .reports))
    #expect(m.line(.reports)?.value == "off")
    #expect(m.line(.reports)?.dimmed == true)
    #expect(help(m) == [TelemetryCopy.lockFile, "~/.modular-context/telemetry/disabled"])
    #expect(m.help.last?.tone == .dim)
    #expect(words(m) == ["↑↓ row", "esc", "what we collect"])
    #expect(AboutPane.action(MPKeyEvent(.space), m) == nil)
    // Gest spoza linii klawiszy też nic nie zmienia.
    #expect(!r.client.setByGesture(true))
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
  }

  @Test func lockSeenByTheAppStaysAfterTheFileIsRemoved() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.reason == .on)
    r.lock()
    #expect(r.reason == .lockFile)
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    r.unlock()
    // Zwykłe „off”, nie „on”: wyłączenie siedzi w pęku, a włącza je tylko gest.
    #expect(r.reason == .off)
    let m = r.model()
    #expect(m.line(.reports)?.value == "off")
    #expect(m.line(.reports)?.dimmed == false)
    #expect(help(m) == [TelemetryCopy.cost])
    #expect(words(m).contains("space turn on"))
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
    #expect(!r.client.noticeNeeded)
    // Kolejne starty i odpowiedzi usługi niczego nie zmieniają.
    r.client.helloSent()
    #expect(r.reason == .off)
    // Gest wraca do „on”.
    #expect(r.client.setByGesture(true))
    #expect(r.reason == .on)
  }

  @Test func offSeenByTheServiceIsRecordedAndAGestureIsNotUndoneByAStaleAnswer() {
    let r = AboutRig(status: AboutRig.status(offSeen: true, offId: AboutRig.offA))
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.reason == .off)
    // Gest „włącz”; usługa odpowiada jeszcze starym `offSeen` (ramka idzie inną drogą): gest zostaje.
    #expect(r.client.setByGesture(true))
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == true)
    #expect(r.reason == .on)
    // Usługa przyjęła ramkę: `offSeen` znika; nowe wyłączenie z pliku znowu się liczy.
    r.transport.status = AboutRig.status(offSeen: false)
    r.client.refreshStatus()
    r.transport.status = AboutRig.status(offSeen: true, offId: AboutRig.offB)
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false)
  }

  @Test func eachEnvironmentVariableIsNamed() {
    for (name, value) in [("DO_NOT_TRACK", "1"), ("MO_TELEMETRY", "0"), ("MO_TELEMETRY", "off"), ("MODULAROS_TELEMETRY_DISABLED", "1")] {
      let r = AboutRig(env: [name: value])
      r.noticeAndOn()
      r.client.refreshStatus()
      #expect(r.reason == .env(name))
      let m = r.model()
      #expect(m.line(.reports)?.dimmed == true)
      #expect(help(m) == ["Turned off by \(name) in your shell."])
      #expect(!words(m).contains { $0.hasPrefix("space") })
      #expect(!r.client.setByGesture(true))
      r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
      #expect(r.eventPosts.isEmpty)
    }
    // Wartość, która nie wyłącza, nie jest powodem.
    let ok = AboutRig(env: ["DO_NOT_TRACK": "0", "MO_TELEMETRY": "1"])
    ok.noticeAndOn()
    ok.client.refreshStatus()
    #expect(ok.reason == .on)
    // Zmienna widziana tylko przez usługę też jest nazwana (z zamkniętej listy).
    let svc = AboutRig(status: AboutRig.status(reason: "env", envVar: "DO_NOT_TRACK"))
    svc.noticeAndOn()
    svc.client.refreshStatus()
    #expect(svc.reason == .env("DO_NOT_TRACK"))
  }

  @Test func switchOffByGesture() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    var m = r.model()
    #expect(m.line(.reports)?.value == "on")
    #expect(help(m) == [TelemetryCopy.never])
    #expect(AboutPane.action(MPKeyEvent(.space), m) == .reports(false))
    #expect(r.client.setByGesture(false))
    #expect(r.reason == .off)
    m = r.model()
    #expect(m.line(.reports)?.value == "off")
    #expect(m.line(.reports)?.valueTone == .dim)
    #expect(help(m) == [TelemetryCopy.cost])
    #expect(AboutPane.action(MPKeyEvent(.space), m) == .reports(true))
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    // Identyfikator zostaje widoczny przy wyłączonych raportach.
    #expect(m.line(.installId)?.value == "3f9a61d2…c21e")
  }

  @Test func noticeNotShownMeansNotYetAndTheTwoSentences() {
    let r = AboutRig()
    r.client.refreshStatus()
    #expect(r.reason == .noticePending)
    #expect(r.client.noticeNeeded)
    let m = r.model()
    #expect(m.line(.reports)?.value == "not yet")
    #expect(help(m) == [TelemetryCopy.s1, TelemetryCopy.s2])
    #expect(words(m) == ["↑↓ row", "↵ ok", "space turn off", "what we collect"])
    #expect(AboutPane.action(MPKeyEvent(.escape), m) == .close)
    #expect(AboutPane.action(MPKeyEvent(.enter), m) == .acknowledgeNotice)
    // Informacja w starszej wersji niż wymaga schemat: znowu „not yet”.
    let old = AboutRig()
    _ = old.client.vault.setEnabledByGesture(true)
    old.store.items[TelemetryVault.switchAccount] = try! JSONEncoder().encode(
      TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: TelemetrySchema.noticeVersion - 1))
    old.client.refreshStatus()
    #expect(old.reason == .noticePending)
    #expect(old.client.noticeNeeded)
  }

  @Test func pausedByTheAuthorsAndServiceDown() {
    let p = AboutRig(status: AboutRig.status(reason: "remote-off"))
    p.noticeAndOn()
    p.client.refreshStatus()
    #expect(p.reason == .paused)
    let m = p.model()
    #expect(m.line(.reports)?.value == "paused")
    #expect(help(m) == [TelemetryCopy.paused])
    #expect(words(m).contains("space turn off"))

    let d = AboutRig(status: nil)
    d.noticeAndOn()
    d.client.refreshStatus()
    #expect(d.reason == .serviceDown)
    #expect(help(d.model()) == [TelemetryCopy.serviceDown])
    #expect(d.model().line(.installId)?.value == "none")
    #expect(!d.client.noticeNeeded)
  }

  @Test func statusParsingKeepsOnlyClosedValues() {
    let s = TelemetryServiceStatus(json: ["active": true, "envVar": "HOME", "installId": "/Users/x/KANAREK",
                                          "errors": ["reason": "Remote Off; rm"], "usage": ["reason": "remote-off"]])
    #expect(s?.envVar == nil)
    #expect(s?.installId == nil)
    #expect(s?.errorsReason == nil)
    #expect(s?.remotePaused == false)
    #expect(TelemetryServiceStatus(json: ["active": 1]) == nil)
    #expect(TelemetryServiceStatus(json: ["active": "true"]) == nil)
    // Z prawdziwego JSON-a liczba przychodzi jako NSNumber, który rzutowanie na Bool przepuściłoby.
    for raw in [#"{"active":1}"#, #"{"active":0}"#, #"{"active":"true"}"#, #"{}"#] {
      let o = try! JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
      #expect(TelemetryServiceStatus(json: o) == nil, "\(raw)")
    }
    let real = try! JSONSerialization.jsonObject(with: Data(#"{"active":true,"offSeen":1}"#.utf8)) as! [String: Any]
    #expect(TelemetryServiceStatus(json: real)?.active == true)
    // Identyfikator wyłączenia: tylko ścisły kształt i tylko przy `offSeen`.
    #expect(TelemetryServiceStatus(json: ["active": true, "offSeen": true, "offId": AboutRig.offA])?.offId == AboutRig.offA)
    for bad: Any in [String(repeating: "A1", count: 16), "a1", "/Users/x/KANAREK", 7] {
      #expect(TelemetryServiceStatus(json: ["active": true, "offSeen": true, "offId": bad])?.offId == nil)
    }
    #expect(TelemetryServiceStatus(json: ["active": true, "offSeen": false, "offId": AboutRig.offA])?.offId == nil)
    #expect(TelemetryServiceStatus.validInstallId("3F9A61D2-7B4E-4C19-A0D5-88E2F6B1C21E") == nil)
    #expect(TelemetryServiceStatus.validInstallId(AboutRig.id) == AboutRig.id)
  }
}

/// Wyłączenie zobaczone przez którąkolwiek stronę po tym, co człowiek widział w Ustawieniach, nie ginie: trafia do pęku,
/// wygrywa z gestem „turn on” i przeżywa restart usługi, aż człowiek włączy ponownie po jego zobaczeniu.
@Suite struct TelemetryOffNotLostTests {
  /// Plik blokady założony i usunięty po geście, zanim aplikacja go przeczytała: widziała go tylko usługa. Ustawienia
  /// są zamknięte; stan usługi czyta odczyt w tle. Po restarcie usługi ramka nie mówi „włączone” i nic nie wychodzi.
  @Test func anOffSeenOnlyByTheServiceAfterTheGestureIsKeptAcrossARestart() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    // Wyłączenie, które człowiek widzi w Settings › About.
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offA)
    r.client.refreshStatus()
    #expect(r.reason == .off)
    #expect(r.client.setByGesture(true))
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    // Odpowiedź sprzed ramki (to samo wyłączenie): gest zostaje.
    r.client.refreshStatus()
    #expect(r.reason == .on)
    #expect(r.client.vault.load().record?.enabled == true)
    // Nowe wyłączenie, zobaczone tylko przez usługę, zanim przyszła odpowiedź bez `offSeen`.
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offB)
    r.client.refreshStatus()
    #expect(r.client.vault.load().record?.enabled == false, "wyłączenie trafia do pęku na stałe")
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    // Restart usługi: nowe dziecko dostaje stan z pęku.
    let before = r.stateFrames.count
    r.transport.status = AboutRig.status(reason: "file-off", offSeen: true, offId: AboutRig.offB)
    r.client.helloSent()
    #expect(!r.stateFrames.dropFirst(before).contains { $0["enabled"] as? Bool == true }, "po restarcie nic nie mówi „włączone”")
    #expect(r.reason == .off)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
  }

  /// Usługa zapisała nowe wyłączenie w pliku stanu po ostatnim rysowaniu Ustawień: gest go nie zdejmuje.
  @Test func aStateFileOffWrittenAfterTheLastViewWinsOverTheGesture() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion, "offId": AboutRig.offA])
    #expect(r.reason == .off)
    // Usługa widzi plik blokady i zapisuje nowe wyłączenie, zanim Ustawienia się odświeżyły.
    r.writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion, "offId": AboutRig.offB])
    #expect(!r.client.setByGesture(true))
    #expect(r.files.readState().off, "plik stanu nietknięty")
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    // Człowiek widzi to wyłączenie i włącza ponownie: dopiero teraz.
    #expect(r.reason == .off)
    #expect(r.client.setByGesture(true))
    #expect(!r.files.readState().off)
    #expect(r.reason == .on)
  }

  /// Wyłączenie bez identyfikatora (zapis instalatora albo starszego polecenia) założone po ostatnim rysowaniu
  /// Ustawień, które pokazywały wyłączenie tylko z pęku: gest go nie zdejmuje.
  @Test func anOffWithoutIdAppearingAfterTheLastViewWinsOverTheGesture() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.client.setByGesture(false))
    #expect(r.reason == .off)
    #expect(r.files.readState().off, "wyłączenie z gestu leży też w pliku stanu")
    r.writeState(["enabled": false, "noticeShown": "installer"])
    #expect(!r.client.setByGesture(true))
    #expect(r.files.readState().off, "plik stanu nietknięty")
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.reason == .off)
    #expect(r.client.setByGesture(true))
    #expect(r.reason == .on)
  }

  /// Zapis wyłączenia w pęku się nie udał: pamięć trzyma „wyłączone” (ramka, zdarzenia, Ustawienia).
  @Test func anOffThatCannotBeSavedStaysOffInMemory() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.store.failWrites = true
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offA)
    r.client.refreshStatus()
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
    #expect(r.reason == .off)
    // Gest „wyłącz”, którego nie da się zapisać: też „wyłączone”.
    let s = AboutRig()
    s.noticeAndOn()
    s.client.refreshStatus()
    s.store.failWrites = true
    #expect(!s.client.setByGesture(false))
    #expect(s.stateFrames.last?["enabled"] as? Bool == false)
    s.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(s.eventPosts.isEmpty)
  }

  /// Ramka „włączone” po geście potwierdza usłudze dokładnie to wyłączenie, które człowiek widział; nowe dziecko
  /// usługi zaczyna bez potwierdzenia.
  @Test func theGestureFrameAcknowledgesTheSeenOffOnly() {
    let r = AboutRig()
    r.noticeAndOn()
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offA)
    r.client.refreshStatus()
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    #expect(r.stateFrames.last?["offAck"] == nil)
    #expect(r.reason == .off)
    #expect(r.client.setByGesture(true))
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    #expect(r.stateFrames.last?["offAck"] as? String == AboutRig.offA)
    #expect(Set(r.stateFrames.last!.keys) == ["t", "v", "n", "enabled", "noticeShown", "noticeVersion", "offAck"])
    // Nowe dziecko (gest zdjął wyłączenie z pliku, więc nowa usługa go nie widzi): ramka z pęku bez potwierdzenia.
    r.transport.status = AboutRig.status()
    r.client.helloSent()
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    #expect(r.stateFrames.last?["offAck"] == nil)
    // Usługa niezobaczona przy rysowaniu (inne wyłączenie w odpowiedzi): gest nic nie zmienia.
    let q = AboutRig()
    q.noticeAndOn()
    q.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offA)
    q.client.refreshStatus()
    #expect(q.reason == .off)
    q.store.failWrites = true                    // wyłączenie B tylko w pamięci, pęk nadal mówi „wyłączone” po A
    q.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offB)
    q.client.refreshStatus()
    q.store.failWrites = false
    #expect(!q.client.setByGesture(true), "B nie było widoczne przy ostatnim rysowaniu")
    #expect(q.client.vault.load().record?.enabled == false)
  }

  /// Ramka „wyłączone” niesie identyfikator tylko wtedy, gdy wyraża decyzję zapisaną w aplikacji. Pusty pęk (świeża
  /// instalacja: raporty domyślnie włączone, informacja jeszcze niepokazana) i sama zmienna środowiska idą bez niego:
  /// usługa nie zapisze ich w pliku stanu i nie nadpisze zgody z instalatora.
  @Test func onlyAnOffDecidedInTheAppCarriesAnId() {
    let fresh = AboutRig(status: nil)
    fresh.client.helloSent()
    #expect(fresh.stateFrames.last?["enabled"] as? Bool == true)
    #expect(fresh.stateFrames.last?["noticeShown"] as? Bool == false)
    #expect(fresh.stateFrames.last?["offId"] == nil, "pusty pęk to nie decyzja")
    let env = AboutRig(env: ["DO_NOT_TRACK": "1"])
    env.noticeAndOn()
    env.client.helloSent()
    #expect(env.stateFrames.last?["enabled"] as? Bool == false)
    #expect(env.stateFrames.last?["offId"] == nil, "zmienna to nie zapisany wybór")
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    _ = r.model()
    #expect(r.client.setByGesture(false))
    let id = r.stateFrames.last?["offId"] as? String
    #expect(id?.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil)
    // Nowe dziecko usługi dostaje to samo wyłączenie z tym samym identyfikatorem.
    r.client.helloSent()
    #expect(r.stateFrames.last?["offId"] as? String == id)
  }

  /// „Wyłącz”, a od razu potem „włącz”, zanim Ustawienia przerysowały się po zapisie usługi: jeden gest wystarcza,
  /// a ramka potwierdza wyłączenie, które zrobił człowiek. Cudze wyłączenie zapisane w tym czasie nadal wygrywa.
  @Test func turningBackOnRightAfterTurningOffNeedsOneGesture() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    _ = r.model()
    #expect(r.client.setByGesture(false))
    let id = r.stateFrames.last?["offId"] as! String
    // Usługa przyjęła ramkę: plik stanu i status mówią o tym wyłączeniu; Ustawienia jeszcze go nie narysowały.
    r.writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion, "offId": id])
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: id)
    r.client.refreshStatus()
    #expect(r.client.setByGesture(true), "jeden gest")
    #expect(!r.files.readState().off)
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    #expect(r.stateFrames.last?["offAck"] as? String == id)
    #expect(r.reason == .on)
    // Usługa jeszcze nie zapisała wyłączenia (ramki idą po kolei): potwierdzenie i tak niesie jego identyfikator.
    let q = AboutRig()
    q.noticeAndOn()
    q.client.refreshStatus()
    _ = q.model()
    #expect(q.client.setByGesture(false))
    let qid = q.stateFrames.last?["offId"] as! String
    #expect(q.client.setByGesture(true))
    #expect(q.stateFrames.last?["offAck"] as? String == qid)
    // Cudze wyłączenie zapisane między gestami: gest go nie zdejmuje.
    let w = AboutRig()
    w.noticeAndOn()
    w.client.refreshStatus()
    _ = w.model()
    #expect(w.client.setByGesture(false))
    w.writeState(["enabled": false, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion, "offId": AboutRig.offB])
    #expect(!w.client.setByGesture(true))
    #expect(w.files.readState().offId == AboutRig.offB)
    #expect(w.client.vault.load().record?.enabled == false)
  }

  /// Stan usługi czytany w tle, bez otwartych Ustawień; budowa, która nie zbiera, nie jest pytana.
  @Test func theBackgroundReadDoesNotNeedSettingsAndSkipsBuildsThatSendNothing() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.backgroundRefresh()
    #expect(r.transport.gets.isEmpty, "przed pierwszą odpowiedzią usługi nic")
    r.client.refreshStatus()
    r.transport.status = AboutRig.status(reason: "off-seen", offSeen: true, offId: AboutRig.offA)
    r.client.backgroundRefresh()
    #expect(r.transport.gets.count == 2)
    #expect(r.client.vault.load().record?.enabled == false)
    let n = AboutRig(status: AboutRig.status(active: false, reason: "token-empty", installId: nil))
    n.client.refreshStatus()
    n.client.backgroundRefresh()
    #expect(n.transport.gets.count == 1)
  }

  /// Raport awarii systemu wolno otworzyć tylko w budowie, która zbiera, przy włączonych raportach.
  @Test func crashReportsAreReadOnlyWhileReportsAreOnInABuildThatCollects() {
    let r = AboutRig()
    #expect(!r.client.mayReadCrashReports, "przed odpowiedzią usługi")
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.client.mayReadCrashReports)
    #expect(r.client.setByGesture(false))
    #expect(!r.client.mayReadCrashReports)
    let n = AboutRig(status: AboutRig.status(active: false, reason: "token-empty", installId: nil))
    n.noticeAndOn()
    n.client.refreshStatus()
    #expect(!n.client.mayReadCrashReports)
    let l = AboutRig()
    l.noticeAndOn()
    l.client.refreshStatus()
    l.lock()
    #expect(!l.client.mayReadCrashReports)
    let e = AboutRig(env: ["DO_NOT_TRACK": "1"])
    e.noticeAndOn()
    e.client.refreshStatus()
    #expect(!e.client.mayReadCrashReports)
  }
}

/// `enabled:false` w pliku stanu: zapisuje je `dockd telemetry off`, trasa wyłączenia (od każdego procesu) i instalator.
@Suite struct TelemetryAboutStateFileTests {
  @Test func stateFileOffIsAPlainOffAndTheGestureTurnsItBackOn() throws {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.reason == .on)
    r.fileOff()
    #expect(r.reason == .off)
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    let m = r.model()
    #expect(m.line(.reports)?.value == "off")
    #expect(m.line(.reports)?.dimmed == false)
    #expect(help(m) == [TelemetryCopy.cost])
    #expect(words(m).contains("space turn on"))
    #expect(AboutPane.action(MPKeyEvent(.space), m) == .reports(true))
    #expect(!r.client.noticeNeeded)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
    // Usługa też widziała plik (zatrzask): bez zmian.
    r.transport.status = AboutRig.status(offSeen: true, offId: AboutRig.offA)
    r.client.refreshStatus()
    #expect(r.reason == .off)

    // Gest „turn on”: `enabled:false` znika z pliku, zanim wyjdzie ramka „włączone”; informacja z pliku zostaje.
    let framesBefore = r.stateFrames.count
    #expect(r.client.setByGesture(true))
    #expect(!r.files.readState().off)
    #expect(!r.stateText.contains("enabled"))
    #expect(r.files.readState().noticeShown == "installer")
    #expect(r.files.readState().noticeVersion == TelemetrySchema.noticeVersion)
    let attrs = try FileManager.default.attributesOfItem(atPath: r.files.state)
    #expect((attrs[.posixPermissions] as? Int) == 0o600)
    #expect(r.stateFrames.count == framesBefore + 1)
    #expect(r.stateFrames.last?["enabled"] as? Bool == true)
    let i = try #require(r.sink.lines.lastIndex { $0["t"] as? String == "telemetry.state" })
    #expect(r.sink.fileOffAtSend[i] == false, "ramka „włączone” wychodzi dopiero po poprawieniu pliku")
    // Następne odczyty nie cofają gestu, także stara odpowiedź usługi z `offSeen`.
    #expect(r.reason == .on)
    r.client.refreshStatus()
    #expect(r.reason == .on)
    r.transport.status = AboutRig.status(offSeen: false)
    r.client.refreshStatus()
    #expect(r.reason == .on)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.count == 1)
    // Ponowne wyłączenie z pliku znowu się liczy.
    r.fileOff()
    #expect(r.reason == .off)
  }

  @Test func stateFileOffSeenOnceStaysAfterTheFileChanges() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.fileOff()
    #expect(r.reason == .off)
    try? FileManager.default.removeItem(atPath: r.files.state)
    #expect(r.reason == .off)
    r.writeState(["enabled": true, "noticeShown": "installer", "noticeVersion": TelemetrySchema.noticeVersion])
    r.client.refreshStatus()
    #expect(r.reason == .off)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
  }

  /// Budowa bez tokenu, plik blokady, zmienna: gest odmawia i pliku stanu nie rusza.
  @Test func theGestureLeavesTheFileAloneWhenSomethingElseTurnsReportsOff() {
    let cases: [(String, AboutRig, () -> Void)] = {
      let build = AboutRig(status: AboutRig.status(active: false, reason: "token-empty", installId: nil))
      let lock = AboutRig()
      let env = AboutRig(env: ["DO_NOT_TRACK": "1"])
      return [("build", build, {}), ("lock", lock, { lock.lock() }), ("env", env, {})]
    }()
    for (what, r, prepare) in cases {
      r.noticeAndOn()
      r.client.refreshStatus()
      r.fileOff()
      prepare()
      #expect(!r.client.setByGesture(true), "\(what)")
      #expect(r.files.readState().off, "\(what)")
      #expect(r.client.vault.load().record?.enabled == false, "\(what)")
    }
  }

  /// Pliku nie da się poprawić (katalog tylko do odczytu, katalog podmieniony na dowiązanie): raporty zostają
  /// wyłączone, gest zgłasza porażkę, ramka „włączone” nie wychodzi.
  @Test func aFileThatCannotBeFixedLeavesReportsOff() throws {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.fileOff()
    #expect(r.reason == .off)
    #expect(chmod(r.files.dir, 0o500) == 0)
    defer { _ = chmod(r.files.dir, 0o700) }
    #expect(!r.client.setByGesture(true))
    #expect(r.files.readState().off)
    #expect(r.client.vault.load().record?.enabled == false)
    #expect(r.stateFrames.last?["enabled"] as? Bool == false)
    #expect(r.reason == .off)
    #expect(chmod(r.files.dir, 0o700) == 0)
    #expect(r.client.setByGesture(true))
    #expect(r.reason == .on)

    // Katalog telemetrii jako dowiązanie do cudzego katalogu: nic tam nie jest zapisane.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel7-\(UUID().uuidString)").path
    let other = base + "/other"
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    let otherState = other + "/state.json"
    try Data(#"{"enabled":false}"#.utf8).write(to: URL(fileURLWithPath: otherState))
    try FileManager.default.createSymbolicLink(atPath: base + "/telemetry", withDestinationPath: other)
    let linked = TelemetryFiles(dir: base + "/telemetry")
    #expect(linked.readState().off)
    #expect(!linked.clearOff(expectedOffId: nil))
    #expect(try String(contentsOfFile: otherState, encoding: .utf8) == #"{"enabled":false}"#)
  }

  /// Plik tymczasowy powstaje od nowa: dowiązanie podstawione pod jego nazwą nie dostaje treści, a plik stanu zostaje.
  @Test func theTemporaryFileIsAlwaysFresh() throws {
    let r = AboutRig()
    r.fileOff()
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel7-out-\(UUID().uuidString)").path
    try Data("KANAREK".utf8).write(to: URL(fileURLWithPath: outside))
    try FileManager.default.createSymbolicLink(atPath: r.files.dir + "/planted.tmp", withDestinationPath: outside)
    #expect(!r.files.clearOff(expectedOffId: nil, tmpName: "planted.tmp"))
    #expect(try String(contentsOfFile: outside, encoding: .utf8) == "KANAREK")
    #expect(r.files.readState().off)
    var st = stat()
    #expect(lstat(r.files.state, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG)
    // Nazwa ze ścieżką nie jest przyjmowana.
    #expect(!r.files.clearOff(expectedOffId: nil, tmpName: "../escape.tmp"))
    // Kontrola: zwykła nazwa działa i nie zostawia pliku tymczasowego.
    #expect(r.files.clearOff(expectedOffId: nil))
    #expect(!r.files.readState().off)
    let left = try FileManager.default.contentsOfDirectory(atPath: r.files.dir).filter { $0.hasSuffix(".tmp") }
    #expect(left == ["planted.tmp"])
    // Brak wyłączenia w pliku: nic do zrobienia, nic nie powstaje.
    let empty = TelemetryFiles(dir: FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel7-\(UUID().uuidString)/telemetry").path)
    #expect(empty.clearOff(expectedOffId: nil))
    #expect(!FileManager.default.fileExists(atPath: empty.dir))
  }

  /// Gest zdejmuje wyłącznie wyłączenie o identyfikatorze, który człowiek widział.
  @Test func onlyTheSeenOffIsCleared() {
    let r = AboutRig()
    r.writeState(["enabled": false, "noticeShown": "installer", "offId": AboutRig.offA])
    #expect(r.files.readState().offId == AboutRig.offA)
    #expect(!r.files.clearOff(expectedOffId: AboutRig.offB))
    #expect(!r.files.clearOff(expectedOffId: nil))
    #expect(r.files.readState().off)
    #expect(r.files.clearOff(expectedOffId: AboutRig.offA))
    #expect(!r.files.readState().off)
    #expect(r.files.readState().noticeShown == "installer")
    // Identyfikator tylko w ścisłym kształcie i tylko przy `enabled:false`.
    for bad: Any in [String(repeating: "A1", count: 16), "a1", 7, ["x"]] {
      r.writeState(["enabled": false, "offId": bad])
      #expect(r.files.readState().offId == nil)
    }
    r.writeState(["enabled": true, "offId": AboutRig.offA])
    #expect(r.files.readState().offId == nil)
  }
}

/// Kolejność powodów i warunki wiersza informacji na czystych danych (każdy warunek osobno, bez pomocy pęku kluczy).
@Suite struct TelemetryAboutPureTests {
  static let open = TelemetryServiceStatus(active: true, errorsReason: "open", usageReason: "open", installId: AboutRig.id)
  static let seen = TelemetrySwitchState.record(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: TelemetrySchema.noticeVersion))
  static let off = TelemetrySwitchState.record(TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: TelemetrySchema.noticeVersion))
  static let fresh = TelemetrySwitchState.record(TelemetrySwitchRecord(enabled: true, noticeShown: false, noticeVersion: 0))

  @Test func reasonOrder() {
    func r(_ i: TelemetryAboutInput) -> TelemetrySwitchReason { TelemetryAbout.reason(i) }
    var offSeen = Self.open
    offSeen.offSeen = true
    var paused = Self.open
    paused.errorsReason = "remote-off"; paused.usageReason = "remote-off"
    var svcEnv = Self.open
    svcEnv.envVar = "MO_TELEMETRY"
    let inactive = TelemetryServiceStatus(active: false)
    #expect(r(.init(status: Self.open, vault: Self.seen)) == .on)
    #expect(r(.init(status: inactive, vault: Self.seen, lockFile: true, fileOff: true, envVar: "DO_NOT_TRACK")) == .buildSendsNothing)
    #expect(r(.init(status: Self.open, vault: Self.seen, lockFile: true, fileOff: true, envVar: "DO_NOT_TRACK")) == .lockFile)
    #expect(r(.init(status: Self.open, vault: Self.off, fileOff: true, envVar: "DO_NOT_TRACK")) == .env("DO_NOT_TRACK"))
    #expect(r(.init(status: svcEnv, vault: Self.off)) == .env("MO_TELEMETRY"))
    #expect(r(.init(status: Self.open, vault: Self.off)) == .off)
    // Pusty albo nieczytelny pęk sam niczego nie wyłącza: bez zapisu o informacji „not yet”, z zapisem w pliku „on”.
    #expect(r(.init(status: Self.open, vault: .unreadable)) == .noticePending)
    #expect(r(.init(status: Self.open, vault: .unreadable, fileNotice: true)) == .on)
    #expect(r(.init(status: Self.open, vault: .none, fileNotice: true)) == .on)
    #expect(r(.init(status: Self.open, vault: Self.off, fileNotice: true)) == .off)
    #expect(r(.init(status: Self.open, vault: .unreadable, fileOff: true, fileNotice: true)) == .off)
    #expect(r(.init(status: Self.open, vault: Self.seen, vaultReady: false)) == .noticePending)
    #expect(r(.init(status: Self.open, vault: Self.seen, fileOff: true)) == .off)
    #expect(r(.init(status: nil, vault: Self.seen, fileOff: true)) == .off)
    #expect(r(.init(status: nil, vault: Self.seen)) == .serviceDown)
    #expect(r(.init(status: offSeen, vault: Self.seen)) == .off)
    #expect(r(.init(status: paused, vault: Self.seen)) == .paused)
    #expect(r(.init(status: Self.open, vault: Self.fresh)) == .noticePending)
    #expect(r(.init(status: Self.open, vault: .none)) == .noticePending)
    #expect(r(.init(status: Self.open, vault: Self.seen, noticeVersionRequired: TelemetrySchema.noticeVersion + 1)) == .noticePending)
  }

  @Test func noticeIsNeededOnlyWhenNothingTurnsReportsOff() {
    func n(_ i: TelemetryAboutInput) -> Bool { TelemetryNotice.needed(i) }
    var offSeen = Self.open
    offSeen.offSeen = true
    var svcEnv = Self.open
    svcEnv.envVar = "DO_NOT_TRACK"
    #expect(n(.init(status: Self.open, vault: .none)))
    #expect(n(.init(status: Self.open, vault: Self.fresh)))
    #expect(!n(.init(status: nil, vault: .none)))
    #expect(!n(.init(status: TelemetryServiceStatus(active: false), vault: .none)))
    #expect(!n(.init(status: Self.open, vault: .none, lockFile: true)))
    #expect(!n(.init(status: Self.open, vault: .none, fileOff: true)))
    #expect(!n(.init(status: Self.open, vault: .none, envVar: "DO_NOT_TRACK")))
    #expect(!n(.init(status: svcEnv, vault: .none)))
    #expect(!n(.init(status: offSeen, vault: .none)))
    #expect(n(.init(status: Self.open, vault: .unreadable)), "nieczytelny pęk bez zapisu o informacji: pokaż ją jeszcze raz")
    #expect(!n(.init(status: Self.open, vault: .unreadable, fileNotice: true)))
    #expect(!n(.init(status: Self.open, vault: .none, fileNotice: true)))
    #expect(!n(.init(status: Self.open, vault: .none, vaultReady: false)), "przed odczytem pęku nic")
    #expect(!n(.init(status: Self.open, vault: Self.off)))
    #expect(!n(.init(status: Self.open, vault: Self.seen)))
  }

  /// Nieczytelny wpis w pęku nie wyłącza: informacja staje jeszcze raz, zapis „pokazana” trafia do pliku stanu i od
  /// tej chwili raporty są włączone. Wyłączenie zapisane w pliku wygrywa.
  @Test func unreadableSwitchRecordShowsTheNoticeAgainThenOn() {
    let r = AboutRig()
    r.store.items[TelemetryVault.switchAccount] = Data("x".utf8)
    r.client.refreshStatus()
    #expect(r.reason == .noticePending)
    #expect(r.model().line(.reports)?.value == TelemetryCopy.notYet)
    #expect(r.client.noticeNeeded)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
    #expect(r.client.acknowledgeNotice())
    #expect(r.store.items[TelemetryVault.switchAccount] == Data("x".utf8), "nieczytelny wpis nietknięty")
    #expect(r.files.readState().noticeSeen())
    #expect(r.reason == .on)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.count == 1)
    let off = AboutRig()
    off.store.items[TelemetryVault.switchAccount] = Data("x".utf8)
    off.writeState(["enabled": false, "noticeShown": "app", "noticeVersion": TelemetrySchema.noticeVersion,
                    "offId": AboutRig.offA])
    off.client.refreshStatus()
    #expect(off.reason == .off)
    #expect(!off.client.noticeNeeded)
  }

  /// Budowa, która nie zbiera, też zapisuje wyłączenie z pliku stanu (Ustawienia czytają je same, bez usługi).
  @Test func stateFileOffIsRecordedAlsoInABuildThatSendsNothing() {
    let r = AboutRig(status: AboutRig.status(active: false, reason: "token-empty", installId: nil))
    r.client.refreshStatus()
    r.fileOff()
    #expect(r.reason == .buildSendsNothing)
    #expect(r.client.vault.load().record?.enabled == false)
  }

  /// Usługa, która przestała odpowiadać: „not running”, a informacji nie da się zapisać.
  @Test func serviceThatStopsAnsweringIsServiceDown() {
    let r = AboutRig()
    r.client.refreshStatus()
    #expect(r.reason == .noticePending)
    r.transport.status = nil
    r.client.refreshStatus()
    #expect(r.reason == .serviceDown)
    #expect(!r.client.acknowledgeNotice())
    #expect(r.client.vault.load() == .none)
    #expect(!r.client.noticeNeeded)
  }

  /// „informacja pokazana” tylko po wyjściu z ekranu, na którym wiersz stał, i tylko raz na pokazanie.
  @Test func noticeScreenAcknowledgesOnlyWhatWasShown() {
    var s = TelemetryNoticeScreen()
    var got: [Bool] = []
    got.append(s.leave())
    s.shown(nil)
    got.append(s.leave())
    s.shown(.update)
    got.append(s.leave())
    got.append(s.leave())
    s.shown(.agentInstall)
    s.shown(nil)
    got.append(s.leave())
    #expect(got == [false, false, true, false, true])
  }
}

@Suite struct TelemetryNoticeTests {
  /// Kryterium: wysyłka nie rusza przed zapisem „informacja pokazana” (atrapa usługi zbierającej).
  @Test func nothingIsSentBeforeTheNoticeIsRecorded() throws {
    let r = AboutRig()
    r.client.helloSent()
    #expect(r.client.serviceActive == true)
    #expect(r.stateFrames.last?["noticeShown"] as? Bool == false)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    r.client.noteError(site: .voice, class: TelemetryErrorClass.other)
    #expect(r.eventPosts.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
    // Usługa nie odpowiada: także kolejka na dysku zostaje pusta.
    r.transport.postStatus = nil
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    r.client.serviceUnavailable(lastKnownActive: true)
    #expect(!FileManager.default.fileExists(atPath: r.files.outbox))
    r.transport.postStatus = 202

    #expect(r.client.acknowledgeNotice())
    let rec = try #require(r.client.vault.load().record)
    #expect(rec.noticeShown && rec.enabled)
    #expect(rec.noticeVersion == TelemetrySchema.noticeVersion)
    let frame = try #require(r.stateFrames.last)
    #expect(frame["noticeShown"] as? Bool == true)
    #expect(frame["enabled"] as? Bool == true)
    #expect((frame["noticeVersion"] as? Int) == TelemetrySchema.noticeVersion)
    #expect(!r.client.noticeNeeded)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.count == 1)
  }

  /// Przełącznik trzymany w pamięci przed potwierdzeniem (odczyt w zdarzeniu i w Ustawieniach) nie przeżywa zapisu
  /// „informacja pokazana”: ramka, wiersz informacji i następne zdarzenie widzą stan z pęku. Bez dostępu do
  /// `client.vault` po drodze, bo ten sam zeruje pamięć.
  @Test func acknowledgingRefreshesTheSwitchHeldInMemory() throws {
    let r = AboutRig()
    r.client.helloSent()
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.client.noticeNeeded)
    #expect(r.eventPosts.isEmpty)
    #expect(r.client.acknowledgeNotice())
    #expect(r.stateFrames.last?["noticeShown"] as? Bool == true)
    #expect(!r.client.noticeNeeded)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.count == 1)
  }

  @Test func acknowledgingKeepsAnEarlierOff() throws {
    let r = AboutRig()
    r.client.refreshStatus()
    #expect(r.client.setByGesture(false))
    #expect(!r.client.noticeNeeded)
    #expect(r.client.acknowledgeNotice())
    let rec = try #require(r.client.vault.load().record)
    #expect(!rec.enabled && rec.noticeShown)
    r.client.emit(.appLaunched, [.firstLaunch: .bool(false)])
    #expect(r.eventPosts.isEmpty)
  }

  @Test func turningOnInAboutRecordsTheNotice() throws {
    let r = AboutRig()
    r.client.refreshStatus()
    _ = r.client.setByGesture(false)
    // Przy wyłączonym przełączniku bez informacji pomoc to oba zdania, a gest je zatwierdza.
    #expect(help(r.model()) == [TelemetryCopy.s1, TelemetryCopy.s2])
    #expect(r.client.setByGesture(true))
    let rec = try #require(r.client.vault.load().record)
    #expect(rec.enabled && rec.noticeShown && rec.noticeVersion == TelemetrySchema.noticeVersion)
    #expect(r.reason == .on)
    // Gest „wyłącz” zapisał wyłączenie w pliku stanu, gest „włącz” je zdjął i zapisał informację.
    let file = r.files.readState()
    #expect(!file.off && file.noticeSeen())
  }

  @Test func noticeIsNotNeededWhenSomethingTurnsReportsOff() {
    let lock = AboutRig()
    lock.client.refreshStatus()
    lock.lock()
    #expect(!lock.client.noticeNeeded)
    let env = AboutRig(env: ["DO_NOT_TRACK": "1"])
    env.client.refreshStatus()
    #expect(!env.client.noticeNeeded)
    let unknown = AboutRig()
    #expect(!unknown.client.noticeNeeded, "przed odpowiedzią usługi nie wiadomo, czy budowa zbiera")
  }

  @Test func whatsNewRowForUpdatesAndForAgentInstalls() throws {
    let s = WhatsNewScreen.make([], telemetry: .update)
    guard case let .items(_, rows) = s.blocks[0] else { Issue.record("brak listy"); return }
    #expect(rows.count == 1)
    #expect(rows[0].title == TelemetryCopy.noticeTitle)
    #expect(rows[0].text == TelemetryCopy.s1 + " " + TelemetryCopy.s2)
    #expect(rows[0].button?.action == .telemetrySettings)
    #expect(rows[0].button?.label == "Settings › About")
    #expect(s.lead == HubCopy.whatsNewLead(1))

    let a = WhatsNewScreen.make([], telemetry: .agentInstall)
    #expect(a.lead == TelemetryCopy.agentLead)

    // Z innymi nowościami: wiersz jest pierwszy, reszta za nim.
    let more = WhatsNewScreen.make(WhatsNew.pending(seenLevel: 4), telemetry: .update)
    guard case let .items(_, all) = more.blocks[0] else { Issue.record("brak listy"); return }
    #expect(all.first?.title == TelemetryCopy.noticeTitle)
    #expect(all.count == WhatsNew.pending(seenLevel: 4).count + 1)
    // Bez wiersza: ekran jak dotąd.
    #expect(WhatsNewScreen.make([]).lead == HubCopy.whatsNewLead(WhatsNew.all.count))
  }

  @Test func freshInstallGetsTheAgentVariant() {
    let fresh = Mem()
    _ = HubStart.decide(storage: fresh, hooks: nil)
    #expect(TelemetryNotice.variant(fresh) == .agentInstall)
    let current = Mem()
    _ = HubStart.decide(storage: current, hooks: .current)
    #expect(TelemetryNotice.variant(current) == .agentInstall)
    let updater = Mem()
    updater.set(true, forKey: ConnectKeys.connectDone)
    _ = HubStart.decide(storage: updater, hooks: .current)
    #expect(TelemetryNotice.variant(updater) == .update)
  }

  /// Teksty: bez słów, których projekt zabrania (dane są pseudonimowe), i bez obietnic „nic nie wychodzi”.
  @Test func copyAvoidsForbiddenWords() {
    let all = [TelemetryCopy.s1, TelemetryCopy.s2, TelemetryCopy.never, TelemetryCopy.cost, TelemetryCopy.lockFile,
               TelemetryCopy.build, TelemetryCopy.paused, TelemetryCopy.serviceDown, TelemetryCopy.idHelp, TelemetryCopy.idNone,
               TelemetryCopy.resetText, TelemetryCopy.resetTextOff, TelemetryCopy.resetFailed, TelemetryCopy.agentLead,
               TelemetryCopy.env("DO_NOT_TRACK")]
    for t in all {
      let l = t.lowercased()
      for w in ["anonymous", "nothing is sent", "never leave", "zero telemetry", "no telemetry"] { #expect(!l.contains(w), "\(t)") }
    }
  }
}

@Suite struct AboutPaneTests {
  private func input(_ r: AboutRig, focus: AboutRow?, update: AboutUpdatePane? = nil) -> AboutPaneInput {
    AboutPaneInput(version: "1.0.0-beta.6", versionLabel: "2030-03-14 12:00 · 2c3b4a5", update: update,
                   telemetry: r.client.aboutInput(), focus: focus)
  }

  private var update: AboutUpdatePane {
    AboutUpdatePane.make(enabled: true, background: true, state: .idle, check: nil, checking: false, lastCheck: nil,
                         restore: nil, now: Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test func rowsAndArrows() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    let i = input(r, focus: nil, update: update)
    #expect(AboutPane.rows(i) == [.updates, .background, .previous, .reports, .installId, .report])
    #expect(AboutPane.focus(i) == .updates)
    var j = i
    j.focus = .reports
    #expect(AboutPane.move(j, by: 1) == .installId)
    j.focus = .installId
    #expect(AboutPane.move(j, by: 1) == .report)
    j.focus = .report
    #expect(AboutPane.move(j, by: 1) == .report)
    #expect(AboutPane.rows(input(r, focus: nil)) == [.reports, .installId, .report])
    // Wiersz zgłoszenia: pomoc jednym zdaniem i `↵ open`; Enter otwiera formularz, nic nie wysyła.
    let rep = AboutPane.make(j)
    #expect(rep.line(.report)?.label == "report a problem…")
    #expect(rep.help.map(\.text) == ["Sends only what its preview shows, and only when you press send."])
    #expect(AboutPane.action(MPKeyEvent(.enter), rep) == .openReport)
    #expect(AboutPane.action(MPKeyEvent(.enter, isRepeat: true), rep) == AboutAction.none)
    let m = AboutPane.make(i)
    #expect(m.titleRight == "modularOS 1.0.0-beta.6")
    #expect(m.line(.updates)?.value == "up to date")
    #expect(m.line(.background)?.label == "prepare updates in the background")
    #expect(m.line(.previous)?.value == "none")
    #expect(m.help.map(\.text).contains("Version 2030-03-14 12:00 · 2c3b4a5"))
    #expect(AboutPane.action(MPKeyEvent(.up), m) == .moveUp)
    #expect(AboutPane.action(MPKeyEvent(.down), m) == .moveDown)
    #expect(AboutPane.action(MPKeyEvent(.enter), m) == .update(.checkNow))
    #expect(AboutPane.action(MPKeyEvent(.escape), m) == .close)
    // Klawisz spoza linii nic nie robi.
    #expect(AboutPane.action(MPKeyEvent(.space), m) == nil)
    #expect(AboutPane.action(MPKeyEvent(.character, "c", command: true), m) == nil)
  }

  @Test func installIdCopyAndReset() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    var i = input(r, focus: .installId)
    var m = AboutPane.make(i)
    #expect(m.line(.installId)?.value == "3f9a61d2…c21e")
    #expect(help(m) == [AboutRig.id, TelemetryCopy.idHelp])
    #expect(words(m) == ["↑↓ row", "⌘C copy", "⌘⌫ reset…", "esc close"])
    #expect(AboutPane.action(MPKeyEvent(.character, "c", command: true), m) == .copyId)
    #expect(AboutPane.action(MPKeyEvent(.delete, command: true), m) == .armReset)
    #expect(AboutPane.action(MPKeyEvent(.delete), m) == nil)
    i.resetArmed = true
    m = AboutPane.make(i)
    #expect(m.titleRight == TelemetryCopy.resetTitle)
    #expect(help(m) == [TelemetryCopy.resetText])
    #expect(words(m) == ["⌘↵ reset ID", "esc cancel"])
    #expect(AboutPane.action(MPKeyEvent(.enter, command: true), m) == .confirmReset)
    #expect(AboutPane.action(MPKeyEvent(.escape), m) == .cancelReset)
    #expect(AboutPane.action(MPKeyEvent(.down), m) == AboutAction.none)
    // Reset idzie do usługi trasą tylko dla aplikacji.
    var done: Bool?
    r.transport.postStatus = 200
    r.client.resetInstallId { done = $0 }
    #expect(done == true)
    #expect(r.transport.posts.last?.path == "/api/telemetry/reset-id")
    // Przy wyłączonych raportach reset mówi, że nowy identyfikator nie powstanie od razu.
    _ = r.client.setByGesture(false)
    var off = input(r, focus: .installId)
    off.resetArmed = true
    #expect(help(AboutPane.make(off)) == [TelemetryCopy.resetTextOff])
  }

  @Test func noInstallIdMeansNoneAndNoReset() {
    let r = AboutRig(status: AboutRig.status(installId: nil))
    r.client.refreshStatus()
    let m = AboutPane.make(input(r, focus: .installId))
    #expect(m.line(.installId)?.value == "none")
    #expect(help(m) == [TelemetryCopy.idNone])
    #expect(words(m) == ["↑↓ row", "esc close"])
    // Uzbrojenie bez identyfikatora nie zmienia ekranu.
    var armed = input(r, focus: .installId)
    armed.resetArmed = true
    #expect(AboutPane.make(armed).titleRight == "modularOS 1.0.0-beta.6")
  }
}

/// Settings › About in the classic window: the switch and buttons of each row are the actions of that row's key line,
/// so a click gives the same consent gestures as the keys.
@Suite struct AboutClassicTests {
  private func classic(_ r: AboutRig, armed: Bool = false, update: AboutUpdatePane? = nil) -> AboutClassicModel {
    AboutPane.classic(AboutPaneInput(version: "1.0.0-beta.6", update: update, telemetry: r.client.aboutInput(),
                                     resetArmed: armed))
  }

  @Test func reportsOnIsASwitchThatTurnsThemOffByGesture() throws {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    #expect(r.reason == .on)
    let row = try #require(classic(r).row(.reports))
    #expect(row.title == "Send usage and error reports")
    #expect(row.control == .toggle(on: true, action: .reports(false)))
    #expect(row.help.map(\.text) == [TelemetryCopy.never])
    #expect(row.buttons.map(\.word) == ["What we collect"])
    // The click goes to the same gesture as the key; the gesture records the off state.
    guard case let .toggle(_, a) = row.control, case let .reports(on) = a else { Issue.record("no switch"); return }
    #expect(r.client.setByGesture(on))
    #expect(r.reason == .off)
    let off = try #require(classic(r).row(.reports))
    #expect(off.control == .toggle(on: false, action: .reports(true)))
    #expect(off.help.map(\.text) == [TelemetryCopy.cost])
  }

  @Test func noticeNotSeenKeepsTheTwoSentencesAndAnOKButton() throws {
    let r = AboutRig()
    r.client.refreshStatus()
    #expect(r.reason == .noticePending)
    let row = try #require(classic(r).row(.reports))
    #expect(row.help.map(\.text) == [TelemetryCopy.s1, TelemetryCopy.s2])
    #expect(row.buttons.map(\.action).contains(.acknowledgeNotice))
    #expect(row.buttons.first { $0.action == .acknowledgeNotice }?.word == "OK")
    #expect(row.control == .toggle(on: true, action: .reports(false)))
  }

  @Test func lockFileLeavesNoSwitch() throws {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    r.lock()
    #expect(r.reason == .lockFile)
    let row = try #require(classic(r).row(.reports))
    #expect(row.control == .value("Off"))
    #expect(row.dimmed)
    #expect(!row.buttons.contains { if case .reports = $0.action { return true }; return false })
  }

  @Test func everyRowCarriesExactlyTheActionsOfItsKeyLine() {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    let u = AboutUpdatePane.make(enabled: true, background: true, state: .idle, check: nil, checking: false, lastCheck: nil,
                                 restore: nil, now: Date(timeIntervalSince1970: 1_800_000_000))
    let input = AboutPaneInput(version: "1.0.0-beta.6", update: u, telemetry: r.client.aboutInput())
    let m = AboutPane.classic(input)
    #expect(m.rows.map(\.id) == ["version", "updates", "background", "previous", "reports", "installId", "report",
                                    "firstLaunch"])
    for row in m.rows {
      guard let rr = row.row else { continue }
      var f = input
      f.focus = rr
      let keys = AboutPane.make(f).keys.map(\.action).filter { ![.none, .close, .moveUp, .moveDown].contains($0) }
      var got = row.buttons.map(\.action)
      if case let .toggle(_, a) = row.control { got.append(a) }
      #expect(Set(got.map { String(describing: $0) }) == Set(keys.map { String(describing: $0) }), "\(rr)")
    }
    #expect(m.row(.updates)?.buttons.map(\.action) == [.update(.checkNow)])
    #expect(m.row(.report)?.buttons.map(\.action) == [.openReport])
  }

  @Test func resetTheIdTakesTwoClicks() throws {
    let r = AboutRig()
    r.noticeAndOn()
    r.client.refreshStatus()
    let row = try #require(classic(r).row(.installId))
    #expect(row.control == .value("3f9a61d2…c21e"))
    #expect(row.buttons.map(\.action) == [.copyId, .armReset])
    #expect(row.buttons.map(\.word) == ["Copy", "Reset…"])
    let armed = try #require(classic(r, armed: true).row(.installId))
    #expect(armed.help.map(\.text) == [TelemetryCopy.resetText])
    #expect(armed.buttons.map(\.action) == [.confirmReset, .cancelReset])
    #expect(armed.buttons.map(\.word) == ["Reset ID", "Cancel"])
    // The armed state touches no other row.
    #expect(classic(r, armed: true).row(.reports)?.control == .toggle(on: true, action: .reports(false)))
  }
}
