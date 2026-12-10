// Parowanie linkiem z terminala na prawdziwym `AppOpsSettingsBackend` (gałęzie `invite` i `join`, które w przebiegu
// testów bez atrap kończą się od razu): strona Multiplayera na prawdziwym `MultiplayerPanel` i kontrolerze, pudełko
// linku na prawdziwym `MultiplayerInviteModel`, atrapy usługi, pęku kluczy, schowka i Tailscale. Linie zaufania: bez
// kliknięcia karty nic nie idzie do usługi i schowek nie jest ani czytany, ani zapisywany; po kliknięciu link trafia
// tylko do atrapy schowka (zapraszający) albo tylko do `peers/join` (przyjmujący), nigdy do wyniku polecenia, śladu ani
// dziennika. Żadne okno się nie otwiera, nic nie idzie na port usługi.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemSecrets: SecretStore {
  var items: [String: Data] = [:]
  func read(account: String) -> SecretRead { items[account].map { .found($0) } ?? .missing }
  func replace(account: String, label: String, data: Data) -> Bool { items[account] = data; return true }
  func update(account: String, data: Data) -> Bool { items[account] = data; return true }
  func delete(account: String) -> Bool { items[account] = nil; return true }
}

private final class Frames: RemoteFrameSink {
  func send(_ line: Data) {}
  func send(_ line: Data, completion: @escaping (Bool) -> Void) { completion(true) }
}

private final class Service: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  /// Wołane raz, zanim trasa odpowie (np. drugie wywołanie w chwili, gdy pierwsze dołączenie jeszcze trwa).
  var before: [String: () -> Void] = [:]
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    before.removeValue(forKey: "\(method) \(path)")?()
    done(replies["\(method) \(path)"] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var posts: [String] { calls.filter { $0.method == "POST" }.map(\.path) }
}

private struct NoTailscale: TailscaleRunner {
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? { nil }
}

private final class Flags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Log: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

/// Karty pytania: kolejne odpowiedzi człowieka (pusta lista = brak kliknięcia, `timeout`).
private final class Cards: AppAskPresenting {
  var answers: [AppAskAnswer] = []
  var asked: [AppAsk] = []
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) {
    asked.append(ask)
    done(answers.isEmpty ? .timeout : answers.removeFirst())
  }
  func showTrail(_ line: AppAskTrailLine) {}
}

private final class Opener: AppScreenOpening {
  func open(_ screen: AppScreen, request: AgentShowRequest) {}
}

private let keyA = String(repeating: "A", count: 43)
private let keyB = String(repeating: "B", count: 43)
private let secretPart = "s3cr" + String(repeating: "q", count: 39)

private func inviteLink(_ name: String) -> String {
  let host = "\(name.lowercased())-mbp.example.ts.net"
  let o: [String: Any] = ["v": 1, "a": "https://\(host):8443", "n": name, "k": keyB, "t": secretPart,
                          "e": Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000]
  let d = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
  return MultiplayerInviteLink.prefix + d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

@MainActor
private final class Rig {
  let secrets = MemSecrets()
  let service = Service()
  let cards = Cards()
  let log = Log()
  let flags = Flags()
  var trails: [String] = []
  /// Atrapa schowka: tekst do odczytu, licznik odczytów i to, co aplikacja do niego zapisała.
  var clipboard: String?
  var clipboardReads = 0
  var copied: [String] = []
  let backend = AppOpsSettingsBackend()
  let store: WidgetSettingsStore
  lazy var controller = MultiplayerController(vault: MultiplayerVault(store: secrets, now: { 1_800_000_000_000 },
                                                                      generate: { MultiplayerPrivateJWK.generate() }),
                                              sink: Frames(), flag: { true }, displayName: { "Studio Mac" },
                                              checkBundle: { $0(.allow) }, panelShipped: true)
  lazy var panel = MultiplayerPanel(controller: controller, client: MultiplayerClient(transport: service),
                                    command: MultiplayerPane.command("tailscale"), thisMac: "Studio Mac",
                                    confirm: { _, _, _, done in done(true) })
  lazy var actions = MultiplayerSettingsActions(
    press: { [unowned self] in panel.press($0) }, perform: { [unowned self] in panel.perform($0) },
    focus: { [unowned self] in panel.focus($0) }, key: { [unowned self] in panel.key($0) },
    escape: { [unowned self] in MultiplayerSettingsActions.escape(panel, $0) })
  lazy var box = MultiplayerInviteBox(
    invite: MultiplayerInviteModel(client: MultiplayerClient(transport: service), copy: { [unowned self] in copied.append($0) }),
    entrance: MultiplayerServeGuard(runner: NoTailscale(), isExecutable: { _ in false }, isEnabled: { false }))
  /// Strona Multiplayera „otwarta” przez backend (atrapa okna: licznik zamiast okna).
  var pageOpened = 0
  lazy var ex: AppOpsExecutor = {
    let e = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { [unowned self] in cards },
                           trail: { [unowned self] in trails.append(AppOpsExecutor.trailText($0.caller, AppOpsChange(key: $0.key, value: $0.value))) },
                           changes: log, show: AppShow(opener: Opener(), storage: flags, hubFlags: Flags(), now: { Date() }),
                           now: { Date(timeIntervalSince1970: 1_800_000_000) })
    e.scheduleDeadline = { _, _ in }
    return e
  }()

  init() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-ops-parowanie-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
    let apply = SettingsApply(store: store, plugins: Plugins(storage: flags, widget: store, codexDetected: { true }))
    apply.pluginWiring = { _ in }
    apply.shareGuard = { _ in }
    backend.apply = apply
    backend.multiplayer = { [unowned self] in controller }
    backend.multiplayerGesture = {}
    backend.multiplayerPage = { [unowned self] in pageOpened += 1; return (panel.model, actions) }
    backend.inviteBox = { [unowned self] in box }
    backend.readClipboard = { [unowned self] in clipboardReads += 1; return clipboard }
    backend.reachOn = { true }
    // Multiplayer włączony i słucha: link i dołączenie idą od razu.
    service.replies["GET status"] = service.json([
      "ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://studio.example.ts.net:8443",
      "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false, "ownControl": false,
      "selfLogin": "owner@example.test", "counts": ["peers": 0, "inbox": 0, "outbox": 0]])
    service.replies["GET peers"] = service.json(["ok": true, "peers": []])
    service.replies["GET inbox"] = service.json(["ok": true, "inbox": []])
    controller.helloSent()
    panel.opened()
    panel.perform(.turnOn)
    panel.poll()
  }

  func `do`(_ key: String, id: String = "req1") async -> [String: Any]? {
    let args: [String: Any] = ["id": id, "changes": [["key": key, "value": ""]], "ask": true,
                               "from": ["sid8": "abcd1234", "agent": "claude", "folder": "proj"], "origin": "local"]
    var out: [String: Any]?
    ex.run("app.do", args: args) { r in if case let .value(v) = r { out = v } }
    let end = Date().addingTimeInterval(5)
    while out == nil, Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    return out
  }

  /// Wszystko, co wychodzi poza aplikację jako tekst: wynik polecenia, dziennik zmian, linie śladu.
  func seen(_ out: [String: Any]?) -> String {
    String(describing: out ?? [:]) + String(describing: AgentChangeLog.logValue(log.entries)) + trails.joined()
  }
}

@Suite(.serialized) struct AppOpsParowanieBackendTests {
  /// Przyjmujący, prawdziwa gałąź `join`: bez kliknięcia „Paste link” schowek nie jest czytany i nic nie idzie do usługi;
  /// bez „Connect” link nie wychodzi; po obu kliknięciach `peers/join` niesie dokładnie link ze schowka, a wynik,
  /// dziennik i ślad nie mają ani linku, ani nazwy, ani hosta.
  @MainActor @Test func dolaczenieNaPrawdziwymBackendzie() async throws {
    let link = inviteLink("Sam")
    for answers in [[AppAskAnswer](), [.notNow], [.clicked, .notNow], [.clicked]] {
      let r = try Rig()
      r.clipboard = link
      r.cards.answers = answers
      let posts = r.service.posts
      let out = await r.do("multiplayer.join")
      let clicked = answers.first == .clicked
      #expect(r.clipboardReads == (clicked ? 1 : 0), "\(answers): schowek czytany bez kliknięcia")
      #expect(r.service.posts == posts, "\(answers): bez Connect nic nie wychodzi")
      #expect(r.pageOpened == 0 && r.box.invite.field.isEmpty, "\(answers): bez Connect strona nie dostaje linku")
      #expect(out?["result"] as? String != "applied")
      #expect(r.backend.pendingJoinCount == 0, "\(answers): link zostaje w pamięci")
    }
    let r = try Rig()
    r.clipboard = link
    r.cards.answers = [.clicked, .clicked]
    r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_0000000000000002",
                                                                               "state": "invited-out", "viaLink": true],
                                                          "delivered": true])
    let out = await r.do("multiplayer.join")
    #expect(out?["result"] as? String == "applied")
    #expect(r.cards.asked.map(\.button) == ["Paste link", "Connect"])
    #expect(r.cards.asked.last?.sentence == "Connect with Sam?")
    let joins = r.service.calls.filter { $0.path == "peers/join" }
    #expect(joins.count == 1 && joins.first?.body["link"] as? String == link)
    #expect(r.copied.isEmpty, "przyjmujący nic nie zapisuje do schowka")
    let seen = r.seen(out)
    #expect(!seen.contains(secretPart) && !seen.contains("join#") && !seen.contains("Sam") && !seen.contains("ts.net"))
  }

  /// „Connect” z linkiem, który nie daje nazwy i Maca z karty (inny link pod tym wywołaniem): `no-link`, nic nie wychodzi.
  @MainActor @Test func dolaczenieInnymLinkiemNizKartaNicNieWysyla() throws {
    let r = try Rig()
    r.clipboard = inviteLink("Sam")
    guard case .connect = r.backend.pasteJoin(call: "c1") else { Issue.record("brak karty"); return }
    var cause: AppOpsCause?? = .none
    r.backend.join(call: "c1", name: "Nora", host: "nora-mbp.example.ts.net") { cause = .some($0) }
    #expect(cause == .some(.noLink))
    #expect(!r.service.posts.contains("peers/join") && r.pageOpened == 0)
    // Link jednego wywołania nie służy drugiemu.
    r.clipboard = inviteLink("Sam")
    _ = r.backend.pasteJoin(call: "c2")
    var other: AppOpsCause?? = .none
    r.backend.join(call: "c3", name: "Sam", host: "sam-mbp.example.ts.net") { other = .some($0) }
    #expect(other == .some(.noLink) && !r.service.posts.contains("peers/join"))
    r.backend.forgetJoin(call: "c2")
    #expect(r.backend.pendingJoinCount == 0)
  }

  /// Dołączenie drugiego wywołania czeka w kolejce na wynik pierwszego; gdy jego termin minie w kolejce, kończy się
  /// wynikiem terminu i nic nie łączy (żadnego drugiego `peers/join`, link nie trafia do pola strony). Pada, gdy zadanie
  /// z kolejki rusza bez sprawdzenia, czy wywołanie żyje.
  @MainActor @Test func dolaczenieZKolejkiPoTerminieNieLaczy() async throws {
    let r = try Rig()
    r.service.replies["POST peers/join"] = r.service.json(["ok": true, "peer": ["peerId": "peer_0000000000000002",
                                                                               "state": "invited-out", "viaLink": true],
                                                          "delivered": true])
    let sam = inviteLink("Sam")
    let nora = inviteLink("Nora")
    r.clipboard = sam
    guard case .connect = r.backend.pasteJoin(call: "c1") else { Issue.record("brak karty"); return }
    r.clipboard = nora
    guard case .connect = r.backend.pasteJoin(call: "c2") else { Issue.record("brak karty"); return }
    var first: AppOpsCause?? = .none
    var second: AppOpsCause?? = .none
    var alive = true
    var queued = false
    // Drugie wywołanie przychodzi, gdy pierwsze dołączenie trwa (jego `peers/join` właśnie wyszło), więc czeka w kolejce;
    // jego termin mija, zanim pierwsze się skończy.
    r.service.before["POST peers/join"] = { [unowned r] in
      r.backend.join(call: "c2", name: "Nora", host: "nora-mbp.example.ts.net", alive: { alive }) { second = .some($0) }
      queued = second == nil
      alive = false
    }
    r.backend.join(call: "c1", name: "Sam", host: "sam-mbp.example.ts.net") { first = .some($0) }
    #expect(queued, "drugie czekało na wynik pierwszego")
    let end = Date().addingTimeInterval(30)
    while second == nil || first == nil, Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(first == .some(nil), "pierwsze dołączyło")
    #expect(second == .some(.deadline), "drugie kończy się wynikiem terminu")
    let joins = r.service.calls.filter { $0.path == "peers/join" }
    #expect(joins.count == 1 && joins.first?.body["link"] as? String == sam, "po terminie nic nie łączy")
    #expect(r.box.invite.field != nora && r.backend.pendingJoinCount == 0, "link drugiego nie trafia do pola strony")
  }

  /// Zapraszający, prawdziwa gałąź `invite`: bez kliknięcia „Allow” ani link, ani schowek; po kliknięciu link powstaje
  /// i trafia wyłącznie do atrapy schowka, a wynik, dziennik i ślad go nie mają.
  @MainActor @Test func zaproszenieNaPrawdziwymBackendzie() async throws {
    let made = inviteLink("Studio Mac")
    for answers in [[AppAskAnswer](), [.notNow]] {
      let r = try Rig()
      r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": 1])
      r.cards.answers = answers
      let out = await r.do("multiplayer.invite")
      #expect(out?["result"] as? String != "applied")
      #expect(!r.service.posts.contains("peers/link") && r.copied.isEmpty && r.clipboardReads == 0, "\(answers)")
      #expect(r.pageOpened == 0)
    }
    let r = try Rig()
    r.service.replies["POST peers/link"] = r.service.json(["ok": true, "link": made, "expiresAt": 1])
    r.cards.answers = [.clicked]
    let out = await r.do("multiplayer.invite")
    #expect(out?["result"] as? String == "applied")
    #expect(r.copied == [made], "link trafia do schowka raz, po kliknięciu")
    #expect(r.clipboardReads == 0, "zapraszający nie czyta schowka")
    let seen = r.seen(out)
    #expect(!seen.contains(secretPart) && !seen.contains("join#"))
  }
}
