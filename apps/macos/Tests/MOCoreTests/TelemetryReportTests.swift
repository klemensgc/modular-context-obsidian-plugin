// Formularz „report a problem” na atrapach (usługa w pamięci, pęk kluczy w pamięci, katalog tymczasowy zamiast
// ~/.modular-context). Sprawdza:
//   · podgląd = wysyłka: aplikacja pieczętuje dokładnie pokazane właściwości i wysyła skrót podglądu; podgląd ze
//     skrótem, który się nie zgadza, nie jest pokazywany ani wysyłany;
//   · wysyła wyłącznie świadomy gest: `⌘↵` (bez powtórzenia klawisza), drugi gest po akceptacji dopiero po 1 s, sam
//     Enter w polu pisze nowy wiersz;
//   · budowa, która nic nie wysyła: brak `send`, `copy`, zero żądań wysyłki i zero wierszy w kolejce;
//   · usługa nie odpowiada: wiersz w kolejce tylko przy budowie, która wysyłała, z pieczęcią i tekstem po czyścicielu
//     aplikacji; w kolejce nie ma ścieżki z loginem, nazwy komputera, e-maila, hosta tailnetu, adresu 100.x ani tokenu,
//     a tekst w wierszu jest dokładnie tym, który formularz pokazał do akceptacji;
//   · numer do pamięci własnych numerów dopiero po potwierdzonym zapisie; linia „fixed” raz.
import Foundation
import Testing
@testable import MOCore

final class FakeReportService: TelemetryTransport {
  var down = false
  var active = true
  var gateOpen = true
  var masked = 0
  var cleaned: ((String) -> String)? = nil
  /// Podmiana jednego pola po policzeniu skrótu (usługa „kłamie”).
  var tamper = false
  var sendStatus = 202
  var sendBody: [String: Any] = ["ok": true, "outcome": "sent"]
  var resolved: [String: Any] = ["ok": true, "reports": [:] as [String: Any]]
  var posts: [(path: String, body: [String: Any])] = []
  var lastProps: [String: TelemetryJSON] = [:]

  func get(path: String, completion: @escaping (Int?, Data) -> Void) {
    guard !down else { completion(nil, Data()); return }
    completion(200, try! JSONSerialization.data(withJSONObject: resolved))
  }

  func postJSON(path: String, body: Data, completion: @escaping (Int?) -> Void) { completion(down ? nil : 202) }

  func postJSONBody(path: String, body: Data, completion: @escaping (Int?, Data) -> Void) {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    posts.append((path, o))
    guard !down else { completion(nil, Data()); return }
    if path == "/api/feedback/preview" {
      let msg = (o["message"] as? String) ?? ""
      var props: [String: TelemetryJSON] = [
        "kind": .string(o["kind"] as? String ?? ""), "message": .string(cleaned?(msg) ?? msg), "has_diagnostics": .bool(o["attach"] as? Bool ?? false),
        "feedback_code": .string(o["code"] as? String ?? ""), "entry": .string(o["entry"] as? String ?? ""),
        "linked_install": .bool((o["linked"] as? Bool ?? false) && gateOpen),
      ]
      if o["attach"] as? Bool == true {
        props["diagnostics"] = .object([
          "versions": .object(["app_version": .string("1.0.0-beta.5"), "build": .number(412)]),
          "errors": .array([.object(["fingerprint": .string("a41f09c2a41f09c2"), "error_class": .string("TimeoutError"),
                                      "origin": .string("route"), "at": .string(gateOpen ? "2026-11-19T13:00:00.000Z" : "2026-11-19T00:00:00.000Z")])]),
          "log": .array([.object(["at": .string("2026-11-19T13:01:58.019Z"), "name": .string("remote.gate"),
                                   "fields": .object(["reason": .string("<hidden>"), "status": .number(401)])])]),
        ])
      }
      lastProps = props
      let digest = TelemetrySealer.propsDigest(props)
      if tamper { props["message"] = .string("other") }
      let r: [String: Any] = ["ok": true, "active": active, "gateOpen": gateOpen, "properties": TelemetryJSON.object(props).foundation,
                              "digest": digest, "message": cleaned?(msg) ?? msg, "masked": masked]
      completion(200, try! JSONSerialization.data(withJSONObject: r))
      return
    }
    completion(sendStatus, try! JSONSerialization.data(withJSONObject: sendBody))
  }

  var sends: [[String: Any]] { posts.filter { $0.path == "/api/feedback" }.map(\.body) }
}

final class MemLedger: ReportLedgerStore {
  var d: [String: [String]] = [:]
  func strings(_ key: String) -> [String] { d[key] ?? [] }
  func set(_ value: [String], _ key: String) { d[key] = value }
}

private final class ReportRig {
  let service = FakeReportService()
  let store = FakeSecretStore()
  let ledgerStore = MemLedger()
  let files = TelemetryFiles(dir: FileManager.default.temporaryDirectory.appendingPathComponent("mo-tel8-\(UUID().uuidString)/telemetry").path)
  var lastKnownActive = true
  final class Clock { var t = 10_000 }
  let clockBox = Clock()
  var clock: Int { get { clockBox.t } set { clockBox.t = newValue } }
  var copied: [String] = []
  var closed = 0
  let vault: TelemetryVault
  let client: TelemetryReportClient
  let form: ReportFormController

  init(withKey: Bool = true, entry: ReportEntry = .widgetMenu) {
    vault = TelemetryVault(store: store, random: { Data(repeating: 9, count: $0) })
    if withKey { _ = vault.sealKey(create: true) }
    var active: () -> Bool = { true }
    client = TelemetryReportClient(transport: service, vault: vault, files: files, ledger: ReportLedger(store: ledgerStore),
                                   lastKnownActive: { active() }, app: { ["app_version": "1.0.0-beta.5"] }, scrub: ReportRig.scrub)
    form = ReportFormController(entry: entry, client: client, code: "MO-7F3K9Q", nowMs: { [clockBox] in clockBox.t },
                                formatTime: { _ in "15:02" })
    active = { [unowned self] in self.lastKnownActive }
    form.copyText = { [unowned self] in self.copied.append($0) }
    form.close = { [unowned self] in self.closed += 1 }
  }

  /// Katalog domowy atrapy, rozcięty jak atrapy sekretów.
  static let home = ["/Us", "ers/test"].joined()

  /// Słownik czyściciela tego „Maca” (atrapa: katalog domowy, login i nazwa komputera osoby Sam).
  static let scrub = TelemetryScrubContext(homes: [ReportRig.home], userNames: ["sam"],
                                           hostNames: TelemetryScrub.hostVariants("Sams-Studio.local"))

  var outboxText: String { (try? String(contentsOfFile: files.outbox, encoding: .utf8)) ?? "" }

  var outboxRows: [[String: Any]] {
    ((try? String(contentsOfFile: files.outbox, encoding: .utf8)) ?? "").split(separator: "\n")
      .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
  }

  func type(_ s: String) { form.setText(s) }
  @discardableResult func cmdEnter(repeat r: Bool = false) -> Bool { form.key(MPKeyEvent(.enter, command: true, isRepeat: r)) }
  var keyWords: [String] { form.model.keys.map(\.word) }
}

@Suite struct TelemetryReportTests {
  @Test func reportCodeAlphabetAndPattern() {
    #expect(ReportCode.make(random: { Data([0, 1, 2, 31, 32, 255].prefix($0)) }) == "MO-234Z2Z")
    for _ in 0..<50 { let c = ReportCode.make()!; #expect(ReportCode.valid(c), "\(c)") }
    for bad in ["MO-ABC1EF", "MO-ABCDEI", "mo-abc234", "MO-ABC2345", "MO-ABCDO2"] { #expect(!ReportCode.valid(bad), "\(bad)") }
    #expect(ReportCode.make(random: { _ in Data([1]) }) == nil)
  }

  @Test func previewEqualsSendSealOverShownProperties() throws {
    let r = ReportRig()
    r.form.start()
    #expect(r.form.state.service == .answering(active: true))
    r.type("The widget stayed open after I answered Deploy.")
    r.form.perform(.togglePreview)
    let shown = try #require(r.form.state.preview)
    #expect(shown.verified)
    #expect(r.cmdEnter())
    #expect(r.form.state.phase == .sent(code: "MO-7F3K9Q"))
    let s = try #require(r.service.sends.last)
    #expect(s["digest"] as? String == shown.digest)
    let key = try #require(r.vault.sealKey(create: false))
    #expect(s["seal"] as? String == TelemetrySealer.seal(key: key, event: "feedback_submitted", id: "MO-7F3K9Q", props: shown.properties))
    #expect(Set(s.keys) == ["digest", "seal"], "treść nie jedzie w ciele wysyłki")
    #expect(r.ledgerStore.d[ReportLedger.ownKey] == ["MO-7F3K9Q"])
    #expect(r.form.model.rows.contains(.note(sign: "✓", text: "Sent. Report MO-7F3K9Q.", tone: .tx)))
    r.form.key(MPKeyEvent(.character, "c", command: true))
    #expect(r.copied == ["MO-7F3K9Q"])
  }

  @Test func digestMismatchIsNeitherShownNorSent() {
    let r = ReportRig()
    r.service.tamper = true
    r.form.start()
    r.type("x")
    r.form.perform(.togglePreview)
    #expect(r.form.state.preview == nil)
    r.cmdEnter()
    #expect(r.service.sends.isEmpty)
    #expect(r.form.state.phase != .sent(code: "MO-7F3K9Q"))
  }

  /// Okno w prostym stylu (`sendByKey = false`): `⌘↵`, Enter i spacja niczego nie wysyłają, także po akceptacji
  /// maski; wysyła tylko klik (`perform(.send)`). Pada, gdy klawisz wysyłki znowu działa w tym oknie.
  @Test func clickOnlyWindowSendsOnlyOnClick() {
    let r = ReportRig()
    r.form.sendByKey = false
    r.form.start()
    r.type("It broke.")
    #expect(r.cmdEnter() == true, "⌘↵ pochłonięte")
    r.cmdEnter(repeat: true)
    r.form.key(MPKeyEvent(.enter))
    r.form.key(MPKeyEvent(.space))
    #expect(r.service.sends.isEmpty, "klawisz wysłał")
    r.form.perform(.send)
    #expect(r.service.sends.count == 1)
    #expect(r.form.state.phase == .sent(code: "MO-7F3K9Q"))

    let m = ReportRig()
    m.service.masked = 1
    m.form.sendByKey = false
    m.form.start()
    m.type("It broke.")
    m.form.perform(.send)
    guard case .confirm = m.form.state.phase else { Issue.record("maska: brak akceptacji, \(m.form.state.phase)"); return }
    m.clock += 2_000
    m.cmdEnter()
    #expect(m.service.sends.isEmpty, "⌘↵ po akceptacji wysłał")
    m.form.perform(.send)
    #expect(m.service.sends.count == 1, "klik po akceptacji wysyła pokazaną treść")
  }

  @Test func onlyDeliberateGestureSends() {
    let r = ReportRig()
    r.form.start()
    #expect(r.cmdEnter() == true, "pusty tekst: `⌘↵` przygaszone i pochłonięte")
    #expect(r.service.sends.isEmpty)
    r.type("It broke.")
    #expect(r.form.key(MPKeyEvent(.enter)) == false, "Enter w polu pisze nowy wiersz")
    #expect(r.form.key(MPKeyEvent(.enter, isRepeat: true)) == false)
    r.cmdEnter(repeat: true)
    #expect(r.service.sends.isEmpty, "powtórzenie przytrzymanego `⌘↵` niczego nie wysyła")
    #expect(r.form.key(MPKeyEvent(.space)) == false)
    r.cmdEnter()
    #expect(r.service.sends.count == 1)
  }

  @Test func maskedTextNeedsSecondGestureAfterPause() {
    let r = ReportRig()
    r.service.masked = 2
    r.service.cleaned = { $0.replacingOccurrences(of: "SECRET", with: "[redacted:assignment]") }
    r.form.start()
    r.type("Key SECRET in Voice")
    r.cmdEnter()
    guard case .confirm(2, _) = r.form.state.phase else { Issue.record("faza \(r.form.state.phase)"); return }
    #expect(r.service.sends.isEmpty)
    #expect(r.form.model.rows.contains(.note(sign: "?", text: "2 things that looked like secrets were hidden. Check the text.", tone: .tx)))
    #expect(r.form.model.rows.contains { if case let .field(t, _, _, ro) = $0 { return ro && t.contains("[redacted:") }; return false })
    #expect(r.keyWords == ["send as shown", "edit", "close"])
    r.clock += 300
    r.cmdEnter()
    #expect(r.service.sends.isEmpty, "drugi gest szybciej niż po sekundzie nic nie wysyła")
    r.clock += 800
    r.cmdEnter()
    #expect(r.service.sends.count == 1)
    #expect(r.form.state.phase == .sent(code: "MO-7F3K9Q"))
  }

  /// Klik w linii klawiszy idzie tą samą drogą co `⌘↵` (`perform(.send)`): szybki podwójny klik przy zamaskowanym
  /// tekście nie przeskakuje kroku akceptacji, ani przy wysyłce, ani przy zapisie do kolejki (martwa usługa).
  @Test func doubleClickOnSendDoesNotSkipConfirm() {
    let r = ReportRig()
    r.service.masked = 1
    r.form.start()
    r.type("Key SECRET")
    r.form.perform(.send)
    guard case .confirm = r.form.state.phase else { Issue.record("faza \(r.form.state.phase)"); return }
    r.form.perform(.send)
    #expect(r.service.sends.isEmpty, "drugi klik w tej samej chwili nic nie wysyła")
    r.clock += 1_000
    r.form.perform(.send)
    #expect(r.service.sends.count == 1)

    let d = ReportRig()
    d.service.down = true
    d.form.start()
    d.type("Log in \(ReportRig.home)/x.log")
    d.form.perform(.send)
    guard case .confirm = d.form.state.phase else { Issue.record("faza \(d.form.state.phase)"); return }
    d.form.perform(.send)
    #expect(d.outboxRows.isEmpty, "drugi klik w tej samej chwili nic nie zapisuje")
    #expect(d.ledgerStore.d[ReportLedger.ownKey] == nil)
    d.clock += 1_000
    d.form.perform(.send)
    #expect(d.form.state.phase == .savedServiceDown(code: "MO-7F3K9Q"))
    #expect(d.outboxRows.count == 1)
  }

  /// Podgląd rozwinięty przed wysyłką i coś w nim zamaskowano: pierwszy `⌘↵` pokazuje tekst do akceptacji, nie wysyła.
  @Test func maskedPreviewShownFirstStillNeedsConfirm() {
    let r = ReportRig()
    r.service.masked = 1
    r.form.start()
    r.type("Key SECRET")
    r.form.perform(.togglePreview)
    #expect(r.form.state.previewCurrent)
    let previews = r.service.posts.filter { $0.path == "/api/feedback/preview" }.count
    r.cmdEnter()
    guard case .confirm(1, _) = r.form.state.phase else { Issue.record("faza \(r.form.state.phase)"); return }
    #expect(r.service.sends.isEmpty)
    #expect(r.service.posts.filter { $0.path == "/api/feedback/preview" }.count == previews, "do akceptacji idzie pokazany podgląd")
  }

  @Test func editAfterMaskGoesBackToTyping() {
    let r = ReportRig()
    r.service.masked = 1
    r.form.start()
    r.type("Key")
    r.cmdEnter()
    r.form.key(MPKeyEvent(.enter))
    #expect(r.form.state.phase == .editing)
    #expect(r.form.state.focus == .text)
    #expect(r.service.sends.isEmpty)
  }

  @Test func buildThatSendsNothingHasCopyOnlyAndWritesNothing() {
    let r = ReportRig()
    r.service.active = false
    r.form.start()
    r.type("It broke.")
    #expect(!r.keyWords.contains("send"))
    #expect(r.keyWords.contains("copy"))
    #expect(r.form.model.rows.contains(.note(sign: nil, text: ReportCopy.noToken, tone: .tx2)))
    let calls = r.service.posts.count
    r.cmdEnter()
    r.form.perform(.send)
    #expect(r.form.state.phase == .editing, "w budowie bez wysyłki `send` niczego nie zaczyna")
    #expect(r.service.posts.count == calls, "ani podglądu, ani wysyłki")
    #expect(r.service.sends.isEmpty)
    #expect(r.outboxRows.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: r.files.dir))
    r.form.key(MPKeyEvent(.character, "c", command: true))
    #expect(r.copied.first?.hasPrefix("It broke.") == true)
  }

  @Test func serviceDownSavesOnlyForBuildThatSent() throws {
    let r = ReportRig()
    r.service.down = true
    r.lastKnownActive = false
    r.form.start()
    r.type("Service won't start.")
    #expect(r.form.state.service == .down(saveAllowed: false))
    #expect(!r.keyWords.contains("save") && !r.keyWords.contains("send"))
    r.cmdEnter()
    #expect(r.outboxRows.isEmpty)

    let s = ReportRig()
    s.service.down = true
    s.form.start()
    let secret = ["gh", "p_", String(repeating: "Ab3", count: 12)].joined()
    s.type("Service won't start, token \(secret)")
    #expect(s.form.state.service == .down(saveAllowed: true))
    #expect(s.keyWords.first == "save")
    s.cmdEnter()
    guard case .confirm = s.form.state.phase else { Issue.record("maska aplikacji: \(s.form.state.phase)"); return }
    s.clock += 1_200
    s.cmdEnter()
    #expect(s.form.state.phase == .savedServiceDown(code: "MO-7F3K9Q"))
    let row = try #require(s.outboxRows.first)
    #expect(row["src"] as? String == "app")
    #expect(row["event"] as? String == "feedback_submitted")
    let props = try #require(row["properties"] as? [String: Any])
    #expect(!(props["message"] as? String ?? "").contains(secret))
    #expect(props["has_diagnostics"] as? Bool == false)
    #expect(props["linked_install"] as? Bool == false)
    let json = try #require(TelemetryJSON(any: props))
    guard case let .object(p) = json else { Issue.record("kształt"); return }
    let key = try #require(s.vault.sealKey(create: false))
    #expect(row["seal"] as? String == TelemetrySealer.seal(key: key, event: "feedback_submitted", id: "MO-7F3K9Q", props: p))
    #expect(s.ledgerStore.d[ReportLedger.ownKey] == ["MO-7F3K9Q"])
  }

  /// Usługa nie działa: do kolejki nie trafia nic z listy „czego nigdy nie zbieramy”, a tekst w wierszu jest
  /// dokładnie tym, który formularz pokazał do akceptacji.
  @Test func serviceDownQueueHoldsOnlyShownScrubbedText() throws {
    let r = ReportRig()
    r.service.down = true
    r.form.start()
    let token = ["ph", "c_", String(repeating: "Qx7", count: 8)].joined()
    let canaries = [ReportRig.home, "Library/Logs", "Sams-Studio", "sam@example.com", "tail9z8y7x", ".ts.net", "100.64.12.34",
                    "fd7a:115c", token, "login sam", "+48 600 700 800"]
    r.type("Service won't start. Log \(ReportRig.home)/Library/Logs/mo.log on Sams-Studio.local, mail sam@example.com or "
      + "+48 600 700 800, peer box.tail9z8y7x.ts.net at 100.64.12.34 and fd7a:115c:a1e0::1, token \(token), login sam")
    r.cmdEnter()
    guard case let .confirm(masked, _) = r.form.state.phase else { Issue.record("faza \(r.form.state.phase)"); return }
    #expect(masked >= 9)
    #expect(r.outboxRows.isEmpty, "przed drugim gestem nic nie jest zapisane")
    let shown = try #require(r.form.model.rows.compactMap { row -> String? in
      if case let .field(t, _, _, readOnly) = row, readOnly { return t }
      return nil
    }.first)
    for k in canaries { #expect(!shown.contains(k), "podgląd: \(k)") }
    #expect(r.keyWords == ["save as shown", "edit", "close"], "przy martwej usłudze drugi gest tylko zapisuje")
    r.clock += 1_200
    r.cmdEnter()
    #expect(r.form.state.phase == .savedServiceDown(code: "MO-7F3K9Q"))
    let raw = r.outboxText
    #expect(!raw.isEmpty)
    for k in canaries { #expect(!raw.contains(k), "kolejka: \(k)") }
    let props = try #require(r.outboxRows.first?["properties"] as? [String: Any])
    #expect(props["message"] as? String == shown, "w kolejce jest dokładnie pokazany tekst")
  }

  /// Tekst bez niczego do ukrycia: zapis od razu, bez kroku akceptacji, i w wierszu jest to, co było w polu.
  @Test func serviceDownCleanTextSavedAsTyped() throws {
    let r = ReportRig()
    r.service.down = true
    r.form.start()
    r.type("The widget stays open after Deploy.")
    r.cmdEnter()
    #expect(r.form.state.phase == .savedServiceDown(code: "MO-7F3K9Q"))
    let props = try #require(r.outboxRows.first?["properties"] as? [String: Any])
    #expect(props["message"] as? String == "The widget stays open after Deploy.")
  }

  /// Wiersz powstaje tylko z tekstu, który był pokazany: inny „pokazany” tekst niż wynik czyściciela = nic w kolejce.
  @Test func saveLocallyRefusesTextOtherThanShown() {
    let r = ReportRig()
    var s = ReportFormState(code: "MO-7F3K9Q")
    s.text = "Log in \(ReportRig.home)/x.log"
    #expect(!r.client.saveLocally(s, entry: .widgetMenu, shown: s.text))
    #expect(r.outboxRows.isEmpty)
    #expect(r.client.saveLocally(s, entry: .widgetMenu, shown: r.client.localText(s.text)))
    #expect(r.outboxRows.count == 1)
  }

  /// Numer trafia do pamięci własnych numerów dopiero po trwałym zapisie wiersza: kolejka, do której nie da się
  /// dopisać (katalog w miejscu pliku, dowiązanie), zostawia pamięć pustą i formularz w stanie „not saved”.
  @Test func serviceDownUnwritableQueueLeavesLedgerEmpty() throws {
    for blocker in ["directory", "symlink"] {
      let r = ReportRig()
      try FileManager.default.createDirectory(atPath: r.files.dir, withIntermediateDirectories: true)
      let elsewhere = r.files.dir + "-elsewhere"
      if blocker == "directory" {
        try FileManager.default.createDirectory(atPath: r.files.outbox, withIntermediateDirectories: false)
      } else {
        FileManager.default.createFile(atPath: elsewhere, contents: Data())
        try FileManager.default.createSymbolicLink(atPath: r.files.outbox, withDestinationPath: elsewhere)
      }
      r.service.down = true
      r.form.start()
      r.type("The widget stays open after Deploy.")
      r.cmdEnter()
      #expect(r.form.state.phase == .failed(ReportCopy.notSaved), "\(blocker)")
      #expect(r.ledgerStore.d[ReportLedger.ownKey] == nil, "\(blocker): numer bez zapisu nie jest „mój”")
      if blocker == "symlink" { #expect((try? Data(contentsOf: URL(fileURLWithPath: elsewhere)))?.isEmpty == true) }
    }
  }

  @Test func serviceDownWithoutSealKeyWritesNothing() {
    let r = ReportRig(withKey: false)
    r.service.down = true
    r.form.start()
    r.type("x")
    #expect(r.form.state.service == .down(saveAllowed: false))
    r.cmdEnter()
    #expect(r.outboxRows.isEmpty)
    #expect(r.vault.sealKey(create: false) == nil, "klucz pieczęci nie powstaje w formularzu")
  }

  @Test func numberGoesToLedgerOnlyAfterConfirmedSave() {
    let r = ReportRig()
    r.service.sendStatus = 503
    r.service.sendBody = ["ok": false, "error": "not-saved"]
    r.form.start()
    r.type("x")
    r.cmdEnter()
    #expect(r.form.state.phase == .failed(ReportCopy.notSaved))
    #expect(r.ledgerStore.d[ReportLedger.ownKey] == nil)
    r.service.sendStatus = 202
    r.service.sendBody = ["ok": true, "outcome": "queued"]
    r.cmdEnter()
    #expect(r.form.state.phase == .savedOffline(code: "MO-7F3K9Q"))
    #expect(r.ledgerStore.d[ReportLedger.ownKey] == ["MO-7F3K9Q"])
    #expect(r.form.model.rows.first == .note(sign: "·", text: ReportCopy.savedOffline("MO-7F3K9Q"), tone: .tx))
  }

  @Test func limitShowsTimeAndKeepsText() {
    let r = ReportRig()
    r.service.sendStatus = 429
    r.service.sendBody = ["ok": false, "error": "rate-limited", "retryAt": 1_800_000_000_000]
    r.form.start()
    r.type("x")
    r.cmdEnter()
    #expect(r.form.state.phase == .limited(until: "15:02"))
    #expect(r.form.state.text == "x")
    #expect(r.keyWords.contains("copy") && !r.keyWords.contains("send"))
  }

  @Test func reportsOffPreviewHasNoLinkRowAndDayTimes() throws {
    let r = ReportRig()
    r.service.gateOpen = false
    r.form.start()
    r.type("x")
    r.form.perform(.togglePreview)
    let p = try #require(r.form.state.preview)
    let lines = ReportPreviewLines.make(p)
    #expect(lines.first?.value == ReportCopy.offLead)
    #expect(lines.contains { $0.indent && $0.value.hasSuffix("Nov 19") })
    #expect(!r.form.model.rows.contains { if case .link = $0 { return true }; return false })
    #expect(lines.contains { $0.value.contains("reason=<hidden>") })
    // Przy włączonych raportach wiersz powiązania jest i domyślnie mówi „no”.
    let o = ReportRig()
    o.form.start()
    o.type("x")
    o.form.perform(.togglePreview)
    #expect(o.form.model.rows.contains(.link(on: false, focused: false)))
    #expect(ReportPreviewLines.make(o.form.state.preview!).contains { $0.value.hasSuffix("Nov 19 13h") })
  }

  @Test func showingPreviewThenChangingTextAsksAgain() {
    let r = ReportRig()
    r.form.start()
    r.type("first")
    r.form.perform(.togglePreview)
    r.type("first and more")
    r.cmdEnter()
    guard case .confirm(0, _) = r.form.state.phase else { Issue.record("faza \(r.form.state.phase)"); return }
    #expect(r.service.sends.isEmpty)
    #expect(r.form.model.rows.contains(.note(sign: "?", text: ReportCopy.changed, tone: .tx)))
  }

  @Test func fixedLineOnceAndMarkedBeforeShowing() {
    let r = ReportRig()
    let ledger = ReportLedger(store: r.ledgerStore)
    ledger.add("MO-7F3K9Q")
    ledger.add("MO-ABC234")
    ledger.add("bad")
    #expect(ledger.own == ["MO-7F3K9Q", "MO-ABC234"])
    r.service.resolved = ["ok": true, "reports": ["MO-7F3K9Q": "1.0.0-beta.6", "MO-ZZZ234": "1.0.0-beta.6"]]
    var got: [String] = []
    r.client.checkResolved { got = $0 }
    #expect(got == ["MO-7F3K9Q"])
    #expect(r.ledgerStore.d[ReportLedger.shownKey] == ["MO-7F3K9Q"])
    #expect(ReportLedger.line(got) == "fixed: your report MO-7F3K9Q")
    r.client.checkResolved { got = $0 }
    #expect(got.isEmpty, "raz")
    #expect(ReportLedger.line(["MO-7F3K9Q", "MO-ABC234", "MO-ZZZ234"]) == "fixed: 3 of your reports")
    #expect(ReportLedger.parseResolved(Data(#"{"reports":{"MO-7F3K9Q":"1.0","x":"1"}}"#.utf8)).isEmpty)
  }

  @Test func formShapeOneColumnKeysAndFieldGrowth() {
    let r = ReportRig()
    r.form.start()
    let m = r.form.model
    #expect(m.title == "report a problem")
    #expect(m.rows.first == .kind(.problem, focused: false))
    #expect(r.keyWords == ["send", "close", "what we collect"])
    #expect(m.keys.first?.dim == true)
    #expect(m.rows.contains(.note(sign: nil, text: ReportCopy.fixedSentence, tone: .tx2)))
    #expect(ReportForm.fieldLines("") == 1)
    #expect(ReportForm.fieldLines(String(repeating: "a", count: 45)) == 2)
    #expect(ReportForm.fieldLines(String(repeating: "a\n", count: 20)) == 9)
    r.form.key(MPKeyEvent(.character, "2", command: true))
    #expect(r.form.state.kind == .idea)
    #expect(r.form.model.rows.contains { if case let .field(_, ph, _, _) = $0 { return ph == ReportCopy.placeholderIdea }; return false })
    r.form.key(MPKeyEvent(.tab))
    #expect(r.form.state.focus == .kind)
    r.form.key(MPKeyEvent(.escape))
    #expect(r.closed == 1)
    r.type(String(repeating: "x", count: 3700))
    #expect(r.form.model.titleRight == "3,700 of 4,000")
    r.type(String(repeating: "x", count: 4100))
    #expect(r.form.state.text.count == 4000)
  }
}

/// Podgląd pokazuje każde pole migawki stanu, które wyjdzie (zmiany agentów z przyczyną, stan aplikacji, pary).
@Test func previewShowsSnapshotFields() {
  let diag: [String: TelemetryJSON] = [
    "agent_changes": .array([.object(["key": .string("multiplayer.on"), "result": .string("failed"), "cause": .string("not-confirmed"),
                                      "at": .string("2026-11-30T12:00:00.000Z")])]),
    "app_state": .object(["agents_switch": .bool(true), "terminal_control": .string("not-asked"), "tailscale": .string("connected"),
                          "multiplayer": .string("on"), "listening": .string("listening")]),
    "multiplayer": .object(["gate": .string("listening"), "own_macs": .number(1), "people": .number(0), "waiting": .number(1), "paused": .number(0)]),
  ]
  let p = ReportPreview(active: true, gateOpen: true, properties: ["diagnostics": .object(diag)], digest: "", message: "", masked: 0)
  let text = ReportPreviewLines.make(p).map { "\($0.label) \($0.value)" }.joined(separator: "\n")
  #expect(text.contains("multiplayer.on · failed · not-confirmed · Nov 30 12h"))
  #expect(text.contains("terminal not-asked") && text.contains("tailscale connected") && text.contains("1 own Macs") && text.contains("1 waiting"))
}
