// Szkic do agenta na innym Twoim Macu (`OwnDraft`, `OwnDesk`, `OwnDraftDriver`): maszyna stanów na atrapie klienta.
// Wolny, zajęty i uśpiony adresat, silny sekret, maska, wygasły podgląd, rola zdjęta, nieudana wysyłka, `esc` przed
// numerem zadania, dwa szkice naraz i Multiplayer wyłączony. Odpowiedzi usługi w kształcie wzorców z `core/`.
import Foundation
import Testing
@testable import MOCore

/// Atrapa transportu: odpowiedzi po metodzie i ścieżce; `held` wstrzymuje odpowiedź na wskazaną ścieżkę.
private final class OwnTransport: MultiplayerTransport {
  var replies: [String: [MultiplayerCallResult]] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  var held: Set<String> = []
  var waiting: [(String, (MultiplayerCallResult) -> Void)] = []

  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    let key = "\(method) \(path)"
    if held.contains(key) { waiting.append((key, done)); return }
    done(next(key))
  }

  func next(_ key: String) -> MultiplayerCallResult {
    guard var list = replies[key], !list.isEmpty else { return .refused(status: 404, code: "not found") }
    let r = list.removeFirst()
    replies[key] = list.isEmpty ? [r] : list
    return r
  }

  /// Puszcza wstrzymaną odpowiedź.
  func release(_ key: String, _ r: MultiplayerCallResult) {
    guard let i = waiting.firstIndex(where: { $0.0 == key }) else { return }
    let w = waiting.remove(at: i)
    w.1(r)
  }

  func count(_ key: String) -> Int { calls.filter { "\($0.method) \($0.path)" == key }.count }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
}

private let peer = "peer_0000000000000001"
private let sid = "00000000-0000-4000-8000-000000000001"
private let token = "mpw_" + String(repeating: "0", count: 36)
private let confirmSign = "EcgNXUFJd5tvYm2g" + "wVw3m6XUwEuA5JXLDlJft0KayEI"
private let mini = OwnAddressee(peerId: peer, mac: "mini", sid: sid, agent: "Deploy")
private let sid2 = "00000000-0000-4000-8000-000000000002"
/// Drugi agent na tym samym Macu (drugi szkic po pierwszym).
private let build = OwnAddressee(peerId: peer, mac: "mini", sid: sid2, agent: "Build")
private let utc = TimeZone(identifier: "UTC")!
/// 14:02 UTC.
private let at1402: Double = 1_800_000_000_000 - 1_800_000_000_000.truncatingRemainder(dividingBy: 86_400_000) + (14 * 60 + 2) * 60_000

private func agents(state: String = "idle", pending: Bool = false, canTake: Bool = true) -> [String: Any] {
  ["ok": true, "agents": [["sid": sid, "name": "Deploy", "project": "infra", "agent": "claude", "state": state,
                           "pending": pending, "canTake": canTake]]]
}

/// Lista agentów mini z oboma agentami (Deploy i Build), oba wolne.
private func agentsBoth() -> [String: Any] {
  ["ok": true, "agents": [sid, sid2].map { s -> [String: Any] in
    ["sid": s, "name": s == sid ? "Deploy" : "Build", "project": "infra", "agent": "claude", "state": "idle",
     "pending": false, "canTake": true]
  }]
}

private func preview(text: String, hits: Int = 0, strong: Int = 0) -> [String: Any] {
  var p: [String: Any] = ["exact": ["to": peer, "sid": sid, "text": text], "masked": ["hits": hits, "strong": strong]]
  if strong > 0 {
    p["previewToken"] = NSNull(); p["confirm"] = NSNull(); p["blocked"] = "strong-secret"
    p["explanation"] = "The prompt contains what looks like a secret (a key, token or password). Remove it and preview again; nothing was sent."
  } else {
    p["previewToken"] = token
    p["confirm"] = hits > 0 ? confirmSign : NSNull()
  }
  return ["ok": true, "preview": p]
}

private func task(_ state: String, id: String = "mpo_000000000000000000000001", stop: String? = nil,
                  reason: String? = nil, endedAt: Double? = nil) -> [String: Any] {
  ["ok": true, "task": [
    "id": id, "to": ["peerId": peer, "displayName": "mini", "login": NSNull()], "kind": "own-prompt", "state": state,
    "label": "Sent", "ladder": [["label": "Sent", "at": at1402]],
    "side": reason.map { ["label": "x", "reason": $0] as Any } ?? NSNull(),
    "stop": stop.map { $0 as Any } ?? NSNull(), "createdAt": at1402,
    "endedAt": endedAt.map { $0 as Any } ?? NSNull(), "live": NSNull(), "quote": "Pull main.",
    "answer": NSNull(),
  ] as [String: Any]]
}

/// Wiersz listy `GET outbox` (bez całego pytania, z jego początkiem `quoteHead`).
private func row(_ state: String = "queued", id: String = "mpo_000000000000000000000001", kind: String = "own-prompt",
                 to: String = peer, quote: String = "Pull main.", createdAt: Double = at1402) -> [String: Any] {
  ["id": id, "to": ["peerId": to, "displayName": "mini", "login": NSNull()], "kind": kind, "state": state, "label": "Sent",
   "ladder": [["label": "Sent", "at": createdAt]], "side": NSNull(), "stop": NSNull(), "createdAt": createdAt,
   "endedAt": NSNull(), "live": NSNull(), "quoteHead": String(quote.prefix(160)), "answerHead": NSNull()]
}

private func outbox(_ rows: [[String: Any]]) -> [String: Any] { ["ok": true, "outbox": rows] }

private final class Rig {
  let t = OwnTransport()
  var now: Double = 1_000
  var on = true
  var copied: [String] = []
  lazy var driver = OwnDraftDriver(client: MultiplayerClient(transport: t), isOn: { [unowned self] in self.on },
                                   clock: { [unowned self] in self.now }, zone: utc, copy: { [unowned self] in self.copied.append($0) })
  init(agents a: MultiplayerCallResult? = nil) {
    t.replies["GET own/\(peer)/agents"] = [a ?? t.json(agents())]
  }
  var desk: OwnDesk { driver.desk }
  var draft: OwnDraft? { driver.desk.draft }
  var previews: Int { t.count("POST own/preview") }
  var sends: Int { t.count("POST own/send") }
}

@Suite struct OwnDraftTests {
  // MARK: kontrakt

  @Test func agentsAndTaskDecodeFromServicePatterns() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("core/packages/daemon/src/multiplayer/testing/contract")
    func sample(_ n: String) throws -> Data {
      let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("\(n).json"))) as? [String: Any])
      return try JSONSerialization.data(withJSONObject: try #require(o["sample"]))
    }
    let a = try MultiplayerDecode.ownAgents(try sample("own-agents"))
    #expect(a.count == 1 && a[0].canTake && a[0].state == "idle")
    let t = try #require(MultiplayerDecode.ownTask(try sample("outbox-task")))
    #expect(t.kind == "own-prompt" && t.stop == "interrupt-confirmed")
  }

  // MARK: wolny, zajęty, śpi

  /// Wolny agent: pisanie nie woła usługi; `↵` = jeden podgląd, potem wysyłka bez `confirm`; szkic znika, w rozmowie
  /// zostaje linia `✓ mini › Deploy typed · 14:02`.
  @Test func idleAgentPreviewOnceThenSend() {
    let r = Rig()
    r.driver.open(mini)
    #expect(r.draft?.reach == .idle)
    #expect(r.draft?.keys().text == "↵ run on mini · no one is asked|⇥ Glauka|⌘C copy|esc|⌘D speak")
    let before = r.t.calls.count
    r.driver.type("Pull main")
    r.driver.type("Pull main and restart the queue worker.")
    #expect(r.t.calls.count == before, "pisanie nie woła usługi")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main and restart the queue worker."))]
    r.t.replies["POST own/send"] = [r.t.json(task("working"))]
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 1 && r.sends == 1)
    let send = r.t.calls.last { $0.path == "own/send" }
    #expect(send?.body["previewToken"] as? String == token && send?.body["confirm"] == nil)
    let pv = r.t.calls.last { $0.path == "own/preview" }
    #expect(pv?.body["to"] as? String == peer && pv?.body["sid"] as? String == sid)
    #expect(r.draft == nil)
    #expect(r.desk.lines.map(\.text) == ["✓ mini › Deploy typed · 14:02"])
  }

  /// Po `↵`, zanim usługa odpowie: zdanie `checking what leaves…` bez klawiszy; drugi `↵` nic nie dodaje.
  @Test func checkingLineWhileInFlight() {
    let r = Rig()
    r.t.held = ["POST own/preview"]
    r.driver.open(mini, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 1)
    #expect(r.draft?.keys().text == "checking what leaves…")
    #expect(r.draft?.keys().left.first?.tone == .muted)
  }

  /// Zajęty agent: `working · after its turn`; `↵` działa tak samo (prompt czeka tam na wolny terminal).
  @Test func busyAgent() {
    let r = Rig(agents: OwnTransport().json(agents(state: "working", canTake: false)))
    r.driver.open(mini, text: "Pull main.")
    #expect(r.draft?.reach == .working && r.draft?.reach.word == "working · after its turn" && r.draft?.reach.dot == .working)
    let p = Rig(agents: OwnTransport().json(agents(pending: true)))
    p.driver.open(mini)
    #expect(p.draft?.reach.word == "needs approval" && p.draft?.reach.dot == .needs)
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [r.t.json(task("delivered"))]
    r.driver.enter(isRepeat: false)
    #expect(r.sends == 1 && r.desk.lines.first?.word == "sent · 14:02")
  }

  /// Mac śpi (502 `unreachable` z listy): `asleep` bez godziny, `↵ queue for studio · no one is asked`; zadanie czeka.
  @Test func asleepMacQueues() {
    let studio = OwnAddressee(peerId: peer, mac: "studio", sid: sid, agent: "Render")
    let r = Rig(agents: .refused(status: 502, code: "unreachable"))
    r.driver.open(studio, text: "Render the 60 s cut again at 4K.")
    #expect(r.draft?.reach == .asleep && r.draft?.reach.word == "asleep" && r.draft?.reach.dot == nil)
    #expect(r.draft?.keys().text == "↵ queue for studio · no one is asked|esc")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Render the 60 s cut again at 4K."))]
    r.t.replies["POST own/send"] = [r.t.json(task("held"))]
    r.driver.enter(isRepeat: false)
    #expect(r.sends == 1 && r.desk.lines.first?.text == "✓ studio › Render queued")
  }

  /// Brak odpowiedzi usługi przy odczycie listy nie zmienia znanego stanu.
  @Test func serviceSilenceKeepsReach() {
    #expect(OwnReach.from(.failure(.unreachable), sid: sid, previous: .working) == .working)
    #expect(OwnReach.from(.success([]), sid: sid, previous: .idle) == .closed)
    #expect(OwnReach.from(.failure(.refused(status: 403, code: "own-off")), sid: sid, previous: .idle) == .ownOff)
  }

  // MARK: sekret

  /// Silny sekret: podgląd bez tokenu; sam Enter i `⌘↵` nic nie wysyłają, dopóki tekst się nie zmieni.
  @Test func strongSecretBlocksUntilTextChanges() {
    let r = Rig()
    let text = "Restart the worker with QUEUE_TOKEN=qk_" + "test_8f2c41d07a"
    r.driver.open(mini, text: text)
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Restart the worker with QUEUE_TOKEN=[redacted:token]", hits: 1, strong: 1))]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.phase == .blocked && r.sends == 0)
    #expect(r.draft?.keys().text == "secret in text · remove it to send|esc")
    #expect(r.draft?.keys().left.first?.tone == .failed)
    let span = r.draft?.spans.first
    #expect(span.map { String(Array(text)[$0.start..<($0.start + $0.length)]) } == "qk_" + "test_8f2c41d07a")
    r.now += 5_000
    r.driver.enter(isRepeat: false)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.previews == 1 && r.sends == 0, "Enter przy sekrecie nic nie wysyła")
    r.driver.type("Restart the worker.")
    #expect(r.draft?.phase == .editing && r.draft?.spans.isEmpty == true)
  }

  /// Zamaskowana wartość: Enter nic nie wysyła; `⌘↵` dopiero po 1 s od pokazania maski i z `confirm` podglądu.
  @Test func maskedValueNeedsSecondGestureAfterPause() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8 and tell me what it changed.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex] and tell me what it changed.", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.phase == .masked && r.sends == 0)
    #expect(r.draft?.leavesLine == "leaves as [redacted:hex]")
    #expect(r.draft?.keys().text == "⌘↵ send as shown|esc edit")
    r.driver.enter(isRepeat: false)
    #expect(r.sends == 0 && r.previews == 1, "sam Enter przy masce nic nie wysyła")
    r.now += 500
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "przed upływem 1 s nic")
    r.now += 600
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
    #expect(r.t.calls.last { $0.path == "own/send" }?.body["confirm"] as? String == confirmSign)
    #expect(r.draft == nil && r.desk.lines.first?.word == "sent · 14:02")
  }

  /// Prompt po `↵` w kawałkach: podkreślona jest dokładnie wartość, którą usługa zamaskowała (przy masce i przy silnym
  /// sekrecie); w pisaniu nic.
  @Test func promptPiecesMarkMaskedValue() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8 and tell me what it changed.")
    #expect(r.draft?.promptPieces == [OwnPromptPiece(text: "Check commit 4f2a9c1e07b3d5a8 and tell me what it changed.", marked: false)])
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex] and tell me what it changed.", hits: 1))]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.promptPieces == [
      OwnPromptPiece(text: "Check commit ", marked: false), OwnPromptPiece(text: "4f2a9c1e07b3d5a8", marked: true),
      OwnPromptPiece(text: " and tell me what it changed.", marked: false),
    ])
    let s = Rig()
    let typed = "QUEUE_" + "TOKEN=qk_" + "test_8f2c41d07a"
    s.driver.open(mini, text: typed)
    s.t.replies["POST own/preview"] = [s.t.json(preview(text: "QUEUE_TOKEN=[redacted:token]", hits: 1, strong: 1))]
    s.driver.enter(isRepeat: false)
    #expect(s.draft?.promptPieces == [OwnPromptPiece(text: "QUEUE_TOKEN=", marked: false),
                                      OwnPromptPiece(text: "qk_" + "test_8f2c41d07a", marked: true)])
  }

  /// `esc edit` przy masce wraca do pisania; token przepada (następny `↵` = nowy podgląd).
  @Test func maskEscapeEdits() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    #expect(r.draft?.phase == .editing && r.draft?.text == "Check commit 4f2a9c1e07b3d5a8.")
    r.now += 2_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0)
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 2)
  }

  /// Przytrzymany `⌘↵`: człowiek wcisnął `↵` i od razu z nawyku trzyma `⌘↵`, zanim przyszła maska. Powtórzenia klawisza,
  /// także te po 1 s od pokazania maski, nic nie wysyłają; wysyła dopiero nowe naciśnięcie.
  @Test func heldCmdEnterRepeatSendsNothing() {
    let r = Rig()
    r.t.held = ["POST own/preview"]
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.driver.sendAsShown(isRepeat: false)
    r.driver.sendAsShown(isRepeat: true)
    r.t.release("POST own/preview", r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1)))
    #expect(r.draft?.phase == .masked)
    for _ in 0..<40 {
      r.now += 50
      r.driver.sendAsShown(isRepeat: true)
    }
    #expect(r.now - (r.draft?.maskShownAt ?? 0) >= 1_500)
    #expect(r.sends == 0, "powtórzenia przytrzymanego ⌘↵ nie są drugą zgodą")
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
  }

  /// Przytrzymany `↵` i `esc`: działają raz. `↵ try again` z powtórzenia nie ponawia wysyłki, a drugi takt `esc` nie
  /// zamyka szkicu, z którego pierwszy zdjął maskę.
  @Test func heldEnterAndEscapeActOnce() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [.refused(status: 503, code: "not-saved")]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.phase == .couldNotSend && r.previews == 1)
    r.driver.enter(isRepeat: true)
    #expect(r.previews == 1 && r.sends == 1, "powtórzenie ↵ nie jest ↵ try again")
    let m = Rig()
    m.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    m.t.replies["POST own/preview"] = [m.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    m.driver.enter(isRepeat: false)
    m.driver.escape(isRepeat: true)
    #expect(m.draft?.phase == .masked, "powtórzenie esc nic nie robi")
    m.driver.escape(isRepeat: false)
    m.driver.escape(isRepeat: true)
    #expect(m.draft?.phase == .editing && m.draft?.text == "Check commit 4f2a9c1e07b3d5a8.", "szkic zostaje")
  }

  // MARK: `↵ pick` z listy po prawej

  /// Inny adresat przy masce: ten sam tekst w pisaniu, bez maski i tokenu. `⌘↵` nic nie wysyła, `↵` to nowy podgląd
  /// dla nowego adresata.
  @Test func pickAtMaskStartsOverForNewAddressee() {
    let r = Rig(agents: OwnTransport().json(agentsBoth()))
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.phase == .masked)
    r.driver.pick(build)
    #expect(r.draft?.addressee == build && r.draft?.text == "Check commit 4f2a9c1e07b3d5a8.")
    #expect(r.draft?.phase == .editing && r.draft?.leavesLine == nil && r.draft?.spans.isEmpty == true)
    r.now += 10_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0 && r.previews == 1, "druga zgoda poprzedniego adresata nie przechodzi na nowego")
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 2 && r.t.calls.last { $0.path == "own/preview" }?.body["sid"] as? String == sid2)
  }

  /// Ten sam adresat: szkic się nie zmienia (maska i jej chwila zostają), nic nie idzie do usługi.
  @Test func pickSameAddresseeChangesNothing() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.driver.enter(isRepeat: false)
    let before = r.draft
    let calls = r.t.calls.count
    r.driver.pick(mini)
    #expect(r.draft == before && r.t.calls.count == calls)
  }

  /// Wysyłka w drodze: wybór innego agenta nie zmienia adresata (wynik wraca do swojego szkicu).
  @Test func pickWhileSendingDoesNotChangeAddressee() {
    let r = Rig(agents: OwnTransport().json(agentsBoth()))
    r.t.held = ["POST own/send"]
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.open(mini, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.sending == true)
    r.driver.pick(build)
    #expect(r.draft?.addressee == mini && r.draft?.sending == true && r.sends == 1)
  }

  /// Podgląd w drodze, potem wybór innego agenta: spóźniona maska starego podglądu nie trafia do nowego szkicu.
  @Test func pickDuringPreviewIgnoresStaleMask() {
    let r = Rig(agents: OwnTransport().json(agentsBoth()))
    r.t.held = ["POST own/preview"]
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.driver.enter(isRepeat: false)
    r.driver.pick(build)
    r.t.release("POST own/preview", r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1)))
    #expect(r.draft?.addressee == build && r.draft?.phase == .editing)
    r.now += 10_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0)
  }

  // MARK: fokus listy po prawej

  /// Fokus w wierszu pytania (widok zgłasza brak fokusu szkicu), potem lista po prawej bierze i oddaje klawiaturę:
  /// szkic nie staje się widoczny i druga zgoda nic nie wysyła. Dopiero widok oddaje mu fokus (maska na nowo).
  @Test func listLosingKeyRestoresViewFocusNotTrue() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.driver.focus(false)
    r.driver.listFocus(true)
    r.driver.listFocus(false)
    #expect(r.draft?.inView == false)
    r.now += 5_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "bez fokusu druga zgoda nic nie wysyła")
    r.driver.focus(true)
    #expect(r.draft?.inView == true && r.draft?.maskShownAt == r.now)
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
  }

  /// Lista z klawiaturą: szkic nie ma fokusu, choć widok go zgłasza; nowy szkic to dziedziczy. Po utracie klawiatury
  /// przez listę maska jest pokazana na nowo i przerwa liczy się od tej chwili.
  @Test func listFocusOverridesViewFocus() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.driver.listFocus(true)
    r.driver.focus(true)
    #expect(r.draft?.inView == false)
    r.now += 5_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0)
    r.driver.listFocus(false)
    #expect(r.draft?.inView == true && r.draft?.maskShownAt == r.now)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "przerwa od powrotu klawiatury")
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
    r.driver.listFocus(true)
    r.driver.open(mini)
    #expect(r.draft?.inView == false, "nowy szkic przy klawiaturze na liście bez fokusu")
  }

  /// Bez Multiplayera wybór nic nie otwiera.
  @Test func pickWithMultiplayerOffDoesNothing() {
    let r = Rig()
    r.on = false
    r.driver.pick(mini)
    #expect(r.draft == nil && r.t.calls.isEmpty)
  }

  /// Dwa szkice: maska szkicu do mini, `↑` na szkic Glauki (maski nie widać), `↓` z powrotem. Przerwa przed drugą
  /// zgodą liczy się od powrotu, a bez fokusu `⌘↵` nic nie wysyła.
  @Test func maskShownAgainAfterFocusReturns() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.now += 300
    r.driver.focus(false)
    r.now += 5_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "bez fokusu maski nie widać")
    r.driver.focus(true)
    #expect(r.draft?.maskShownAt == r.now)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "maska pokazana na nowo: przerwa od powrotu")
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
  }

  /// Powierzchnia szkicu znika (zasłania ją rozmowa z Glauką) i pojawia się znowu: widok zgłasza fokus przy pojawieniu
  /// się, a maska liczy przerwę od tej chwili, choć fokus nie zmienił się po drodze.
  @Test func maskShownAgainWhenSurfaceReappears() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.now += 10_000
    r.driver.focus(true)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0)
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
  }

  /// Maska, która przychodzi, gdy fokus stoi gdzie indziej (`↵`, potem od razu `↑`), liczy przerwę od chwili, gdy
  /// szkic wraca do fokusu; nowy szkic dziedziczy fokus zgłoszony przez widok.
  @Test func maskArrivingWithoutFocusCountsFromReturn() {
    let r = Rig()
    r.t.held = ["POST own/preview"]
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.driver.focus(false)
    r.t.release("POST own/preview", r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1)))
    r.now += 4_000
    r.driver.focus(true)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0)
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
    r.driver.focus(false)
    r.driver.open(mini)
    #expect(r.draft?.inView == false)
  }

  /// Schowana postać zostaje w oknie przezroczysta, więc fokus się nie zmienia: maska, która przyszła przy schowanej
  /// postaci, nic nie wysyła, a po pokazaniu przerwa przed drugą zgodą liczy się od pokazania. Wyłączenie Multiplayera
  /// nie zapomina, że postać jest schowana.
  @Test func maskWhileHiddenCountsFromShow() {
    let r = Rig()
    r.t.held = ["POST own/preview"]
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.driver.screen(false)
    r.t.release("POST own/preview", r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1)))
    r.now += 5_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "schowanej maski nie widać")
    r.driver.screen(true)
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 0, "przerwa od pokazania")
    r.now += 1_000
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.sends == 1)
    r.driver.screen(false)
    r.on = false
    r.driver.tick()
    r.on = true
    r.driver.open(mini)
    #expect(r.draft?.onScreen == false)
  }

  // MARK: wygasły podgląd

  /// 409 `preview-expired`: aplikacja pobiera podgląd jeszcze raz i wysyła; człowiek tego nie widzi.
  @Test func expiredPreviewIsFetchedAgainSilently() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [.refused(status: 409, code: "preview-expired"), r.t.json(task("working"))]
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 2 && r.sends == 2)
    #expect(r.draft == nil && r.desk.lines.count == 1)
  }

  /// Po zatwierdzonej masce ponowiony podgląd wychodzi sam tylko przy tym samym tekście, z nowym `confirm`.
  @Test func expiredMaskedPreviewResendsOnlySameText() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1))]
    r.t.replies["POST own/send"] = [.refused(status: 409, code: "preview-expired"), r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.now += 1_500
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.previews == 2 && r.sends == 2 && r.draft == nil)
    #expect(r.t.calls.last { $0.path == "own/send" }?.body["confirm"] as? String == confirmSign)
  }

  /// Zatwierdzona maska, wygasły podgląd, a ponowny podgląd wraca bez maski: to nie jest tekst, który człowiek
  /// zatwierdził, więc nic nie wychodzi bez nowej zgody (`could not send`). Tak samo, gdy po czystym `↵` ponowny
  /// podgląd daje inny tekst.
  @Test func expiredRetryWithOtherTextSendsNothing() {
    let r = Rig()
    r.driver.open(mini, text: "Check commit 4f2a9c1e07b3d5a8.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Check commit [redacted:hex].", hits: 1)),
                                       r.t.json(preview(text: "Check commit 4f2a9c1e07b3d5a8."))]
    r.t.replies["POST own/send"] = [.refused(status: 409, code: "preview-expired"), r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    r.now += 1_500
    r.driver.sendAsShown(isRepeat: false)
    #expect(r.previews == 2 && r.sends == 1, "wartość niezamaskowana nie wychodzi bez zgody")
    #expect(r.draft?.phase == .couldNotSend && r.desk.lines.isEmpty)
    let c = Rig()
    c.driver.open(mini, text: "Pull main.")
    c.t.replies["POST own/preview"] = [c.t.json(preview(text: "Pull main.")), c.t.json(preview(text: "Pull main, then stop."))]
    c.t.replies["POST own/send"] = [.refused(status: 409, code: "preview-expired"), c.t.json(task("queued"))]
    c.driver.enter(isRepeat: false)
    #expect(c.previews == 2 && c.sends == 1 && c.draft?.phase == .couldNotSend)
  }

  /// Drugie wygaśnięcie z rzędu nie kręci się w kółko: `could not send` i `↵ try again`.
  @Test func secondExpiryStops() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [.refused(status: 409, code: "preview-expired")]
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 2 && r.sends == 2)
    #expect(r.draft?.phase == .couldNotSend)
    #expect(r.draft?.keys().text == "could not send|↵ try again|esc")
    r.t.replies["POST own/send"] = [r.t.json(task("working"))]
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 3 && r.draft == nil)
  }

  // MARK: rola zdjęta, wysyłka nieudana

  /// Rola zdjęta (403 `own-off` z listy): `isn’t taking prompts`, zdanie w linii klawiszy; `↵` nic nie robi.
  @Test func roleTakenAway() {
    let r = Rig(agents: .refused(status: 403, code: "own-off"))
    r.driver.open(mini, text: "Pull main.")
    #expect(r.draft?.reach == .ownOff && r.draft?.reach.word == "isn’t taking prompts")
    #expect(r.draft?.keys().text == "mini takes no prompts from this Mac|esc")
    r.driver.enter(isRepeat: false)
    #expect(r.previews == 0 && r.sends == 0)
  }

  /// Odmowa `own-off` dopiero przy wysyłce: ten sam stan szkicu, nic nie wyszło.
  @Test func roleTakenAwayAtSend() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [.refused(status: 403, code: "own-off")]
    r.driver.enter(isRepeat: false)
    #expect(r.draft?.reach == .ownOff && r.desk.lines.isEmpty)
  }

  /// Jednoznaczna odmowa usługi (nic nie wyszło): `could not send`; `↵ try again` = nowy podgląd i wysyłka.
  @Test func sendRefusedTryAgain() {
    for refusal in [MultiplayerCallResult.refused(status: 503, code: "not-saved"), .refused(status: 409, code: "not-active"),
                    .refused(status: 400, code: "bad-request")] {
      let r = Rig()
      r.driver.open(mini, text: "Pull main.")
      r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
      r.t.replies["POST own/send"] = [refusal, r.t.json(task("working"))]
      r.driver.enter(isRepeat: false)
      #expect(r.draft?.phase == .couldNotSend && r.desk.lines.isEmpty, "\(refusal)")
      #expect(r.draft?.keys().text == "could not send|↵ try again|esc")
      r.driver.enter(isRepeat: false)
      #expect(r.previews == 2 && r.sends == 2 && r.draft == nil)
    }
  }

  /// Wynik nieznany (brak odpowiedzi albo limit czasu, 409 `in-progress`, błąd usługi inny niż 503 `not-saved`, 200 bez
  /// czytelnego zadania): prompt mógł dojść, więc szkic nie proponuje `↵ try again` i nic nie wychodzi drugi raz.
  /// W rozmowie zostaje `may have reached mini` i idzie jeden odczyt `outbox`; bez zadania linia zostaje i nie pyta dalej.
  @Test func unknownOutcomeIsNotRetried() {
    for outcome in [MultiplayerCallResult.failed, .refused(status: 409, code: "in-progress"),
                    .refused(status: 500, code: nil), OwnTransport().json(["ok": true])] {
      let r = Rig()
      r.driver.open(mini, text: "Pull main.")
      r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
      r.t.replies["POST own/send"] = [outcome]
      r.t.replies["GET outbox"] = [r.t.json(outbox([]))]
      r.driver.enter(isRepeat: false)
      #expect(r.draft == nil && r.sends == 1, "\(outcome): szkic zamknięty, bez try again")
      #expect(r.desk.lines.map(\.text) == ["● mini › Deploy may have reached mini"])
      #expect(r.desk.lines.first?.tone == .muted && r.desk.lines.first?.final == true)
      #expect(r.t.count("GET outbox") == 1)
      r.driver.enter(isRepeat: false)
      r.driver.sendAsShown(isRepeat: false)
      for _ in 0..<5 { r.now += 10_000; r.driver.tick() }
      #expect(r.sends == 1 && r.previews == 1, "\(outcome): nic nie wychodzi drugi raz")
      #expect(r.t.count("GET outbox") == 1, "jeden odczyt")
      #expect(!r.t.calls.contains { $0.method == "GET" && $0.path.hasPrefix("outbox/") })
    }
  }

  /// Wynik nieznany, a zadanie jest w `outbox`: linia przechodzi w zwykły stan zadania i dalej czyta `outbox/{id}`.
  /// Zadanie do innego Maca, z innym tekstem, sprzed wysyłki albo już z inną linią nie pasuje.
  @Test func unknownOutcomeFindsTask() {
    let r = Rig()
    r.now = at1402
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [.failed]
    r.t.replies["GET outbox"] = [r.t.json(outbox([
      row(id: "mpo_000000000000000000000009", to: "peer_0000000000000002"),
      row(id: "mpo_000000000000000000000008", quote: "Pull main, then stop."),
      row(id: "mpo_000000000000000000000007", createdAt: at1402 - 60_000),
      row(id: "mpo_000000000000000000000006", kind: "ask-person"),
      row("held", id: "mpo_000000000000000000000001", createdAt: at1402 + 200),
    ]))]
    r.driver.enter(isRepeat: false)
    #expect(r.desk.lines.map(\.taskId) == ["mpo_000000000000000000000001"])
    #expect(r.desk.lines.first?.text == "✓ mini › Deploy queued" && r.desk.lines.first?.final == false)
    r.t.replies["GET outbox/mpo_000000000000000000000001"] = [r.t.json(task("working"))]
    r.now += 3_500
    r.driver.tick()
    #expect(r.desk.lines.first?.text == "✓ mini › Deploy typed · 14:02")
    #expect(r.sends == 1 && r.t.count("GET outbox") == 1)
  }

  /// Dopasowanie po początku tekstu: lista niesie najwyżej 160 znaków (`quoteHead`).
  @Test func unknownOutcomeMatchesQuoteHead() {
    let long = String(repeating: "Pull main and restart the queue worker. ", count: 6)
    let l = OwnDesk.Lookup(peerId: peer, exact: long, since: at1402)
    let rows = try! MultiplayerDecode.outbox(try! JSONSerialization.data(withJSONObject: outbox([row(quote: long)])))
    #expect(OwnDesk.match(rows, l, known: [])?.id == "mpo_000000000000000000000001")
    #expect(OwnDesk.match(rows, l, known: ["mpo_000000000000000000000001"]) == nil)
    let short = OwnDesk.Lookup(peerId: peer, exact: String(long.prefix(100)), since: at1402)
    #expect(OwnDesk.match(rows, short, known: []) == nil, "inny tekst o tym samym początku")
  }

  /// `esc` przed numerem i wynik nieznany: szkic nie wraca (drugi `↵` = drugi prompt), linia `may have reached mini`,
  /// jeden odczyt `outbox`; znalezione zadanie dostaje jedno wycofanie. Bez zadania linia zostaje bez wycofania.
  @Test func escapeThenUnknownOutcomeCancelsFoundTask() {
    let id = "mpo_000000000000000000000001"
    for outcome in [MultiplayerCallResult.failed, OwnTransport().json(["ok": true])] {
      let r = Rig()
      r.t.held = ["POST own/send"]
      r.driver.open(mini, text: "Pull main.")
      r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
      r.driver.enter(isRepeat: false)
      r.driver.escape(isRepeat: false)
      r.t.replies["GET outbox"] = [r.t.json(outbox([row()]))]
      r.t.replies["POST outbox/\(id)/cancel"] = [r.t.json(["ok": true])]
      r.t.release("POST own/send", outcome)
      #expect(r.draft == nil, "\(outcome): szkic nie wraca")
      #expect(r.t.count("GET outbox") == 1 && r.t.count("POST outbox/\(id)/cancel") == 1)
      #expect(r.desk.lines.first?.taskId == id && r.desk.lines.first?.word == "stop requested…")
    }
    let n = Rig()
    n.t.held = ["POST own/send"]
    n.driver.open(mini, text: "Pull main.")
    n.t.replies["POST own/preview"] = [n.t.json(preview(text: "Pull main."))]
    n.driver.enter(isRepeat: false)
    n.driver.escape(isRepeat: false)
    n.t.replies["GET outbox"] = [.refused(status: 503, code: nil)]
    n.t.release("POST own/send", .refused(status: 409, code: "in-progress"))
    #expect(n.draft == nil && n.desk.lines.map(\.text) == ["● mini › Deploy may have reached mini"])
    #expect(n.desk.lines.first?.final == true && n.desk.lines.first?.cancelWanted == false)
    #expect(!n.t.calls.contains { $0.path.hasSuffix("/cancel") })
  }

  // MARK: esc tuż po ↵

  /// `esc` po `↵`, zanim `own/send` odda numer: linia `stop requested…` zostaje, a z numerem idzie jedno wycofanie.
  @Test func escapeBeforeTaskIdCancelsOnce() {
    let r = Rig()
    r.t.held = ["POST own/send"]
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    #expect(r.draft == nil)
    #expect(r.desk.lines.map(\.text) == ["● mini › Deploy stop requested…"])
    r.driver.escape(isRepeat: false)
    #expect(r.desk.lines.count == 1)
    r.t.replies["POST outbox/mpo_000000000000000000000001/cancel"] = [r.t.json(["ok": true])]
    r.t.release("POST own/send", r.t.json(task("queued")))
    #expect(r.t.count("POST outbox/mpo_000000000000000000000001/cancel") == 1)
    #expect(r.desk.lines.first?.word == "stop requested…")
    // Stan z usługi: wycofane z kolejki → `canceled`, nigdy „stopped” bez potwierdzenia.
    r.t.replies["GET outbox/mpo_000000000000000000000001"] = [r.t.json(task("canceled", stop: "queue-canceled", endedAt: at1402 + 60_000))]
    r.now += 3_500
    r.driver.tick()
    #expect(r.desk.lines.first?.text == "■ mini › Deploy canceled · 14:03")
    #expect(r.t.count("POST outbox/mpo_000000000000000000000001/cancel") == 1)
  }

  /// `esc` po `↵`, a usługa jednoznacznie odmówiła: linia `not sent`, szkic wraca z tym samym tekstem; wycofania nie ma.
  @Test func escapeThenSendRefusedBringsDraftBack() {
    let r = Rig()
    r.t.held = ["POST own/send"]
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    r.t.release("POST own/send", .refused(status: 503, code: "not-saved"))
    #expect(r.desk.lines.map(\.text) == ["✗ mini › Deploy not sent"])
    #expect(r.draft?.text == "Pull main." && r.draft?.phase == .editing)
    #expect(!r.t.calls.contains { $0.path.hasSuffix("/cancel") })
  }

  /// Wycofanie, którego usługa nie zapisała (503), idzie jeszcze raz przy następnym odczycie.
  @Test func cancelNotSavedRetriesOnNextRead() {
    let r = Rig()
    r.t.held = ["POST own/send"]
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    let cancel = "POST outbox/mpo_000000000000000000000001/cancel"
    r.t.replies[cancel] = [.refused(status: 503, code: "not-saved"), r.t.json(["ok": true])]
    r.t.release("POST own/send", r.t.json(task("queued")))
    r.t.replies["GET outbox/mpo_000000000000000000000001"] = [r.t.json(task("queued"))]
    r.now += 3_500
    r.driver.tick()
    #expect(r.t.count(cancel) == 2)
  }

  /// Wycofanie bez odpowiedzi usługi idzie jeszcze raz; każda inna odmowa (404, 409 inny niż `finished`) kończy prośbę:
  /// jedno wywołanie, linia wraca do stanu zadania bez `stop requested…`, a kolejne odczyty nie ponawiają wycofania.
  @Test func cancelRefusedIsNotRepeated() {
    let id = "mpo_000000000000000000000001"
    let cancel = "POST outbox/\(id)/cancel"
    for refusal in [MultiplayerCallResult.refused(status: 404, code: "not-found"), .refused(status: 409, code: "bad-state")] {
      let r = Rig()
      r.t.held = ["POST own/send"]
      r.driver.open(mini, text: "Pull main.")
      r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
      r.driver.enter(isRepeat: false)
      r.driver.escape(isRepeat: false)
      r.t.replies[cancel] = [refusal]
      r.t.replies["GET outbox/\(id)"] = [r.t.json(task("working"))]
      r.t.release("POST own/send", r.t.json(task("queued")))
      #expect(r.t.count(cancel) == 1)
      #expect(r.desk.lines.first?.text == "✓ mini › Deploy sent · 14:02", "bez obietnicy wycofania")
      for _ in 0..<10 { r.now += 3_500; r.driver.tick() }
      #expect(r.t.count(cancel) == 1, "odmowa \(refusal): wycofanie nie wraca przy odczytach")
      #expect(r.desk.lines.first?.text == "✓ mini › Deploy typed · 14:02")
    }
    let f = Rig()
    f.t.held = ["POST own/send"]
    f.driver.open(mini, text: "Pull main.")
    f.t.replies["POST own/preview"] = [f.t.json(preview(text: "Pull main."))]
    f.driver.enter(isRepeat: false)
    f.driver.escape(isRepeat: false)
    f.t.replies[cancel] = [.failed, f.t.json(["ok": true])]
    f.t.replies["GET outbox/\(id)"] = [f.t.json(task("queued"))]
    f.t.release("POST own/send", f.t.json(task("queued")))
    f.now += 3_500
    f.driver.tick()
    #expect(f.t.count(cancel) == 2, "bez odpowiedzi: ponowienie")
    #expect(f.desk.lines.first?.word == "stop requested…")
  }

  /// Dwa `esc` przed numerem zadania na dwóch kolejnych szkicach: każda wysyłka czeka na swój numer. Po zwolnieniu
  /// obu idą dokładnie dwa wycofania, a obie linie dostają numer zadania (żadna nie wisi bez końca).
  @Test func twoEscapesBeforeTaskIdCancelBoth() {
    let r = Rig(agents: OwnTransport().json(agentsBoth()))
    r.t.held = ["POST own/send"]
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.open(mini, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    r.driver.open(build, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    r.driver.escape(isRepeat: false)
    #expect(r.draft == nil && r.sends == 2)
    #expect(r.desk.lines.map(\.text) == ["● mini › Deploy stop requested…", "● mini › Build stop requested…"])
    r.driver.dismissFinished()
    #expect(r.desk.lines.count == 2, "linie czekające na numer zostają")
    let id1 = "mpo_000000000000000000000001", id2 = "mpo_000000000000000000000002"
    r.t.replies["POST outbox/\(id1)/cancel"] = [r.t.json(["ok": true])]
    r.t.replies["POST outbox/\(id2)/cancel"] = [r.t.json(["ok": true])]
    r.t.release("POST own/send", r.t.json(task("queued", id: id1)))
    r.t.release("POST own/send", r.t.json(task("queued", id: id2)))
    #expect(r.t.calls.filter { $0.path.hasSuffix("/cancel") }.map(\.path) == ["outbox/\(id1)/cancel", "outbox/\(id2)/cancel"])
    #expect(r.desk.lines.map(\.taskId) == [id1, id2])
  }

  /// Nowy szkic w czasie wysyłki (bez `esc`) nie zastępuje szkicu, którego wynik jeszcze nie przyszedł: wynik ma gdzie
  /// wrócić i w rozmowie zostaje linia; dopiero potem można otworzyć następny.
  @Test func openWhileSendingKeepsDraftUntilResult() {
    let r = Rig(agents: OwnTransport().json(agentsBoth()))
    r.t.held = ["POST own/send"]
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.driver.open(mini, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    r.driver.open(build, text: "Run the build.")
    #expect(r.draft?.addressee == mini && r.draft?.sending == true)
    r.t.release("POST own/send", r.t.json(task("working")))
    #expect(r.draft == nil && r.desk.lines.map(\.text) == ["✓ mini › Deploy typed · 14:02"])
    r.driver.open(build, text: "Run the build.")
    #expect(r.draft?.addressee == build)
  }

  // MARK: linia w rozmowie

  /// Słowo linii ze stanu zadania; `stopped` wyłącznie przy `interrupt-confirmed`.
  @Test func lineWords() throws {
    func word(_ state: String, stop: String? = nil, reason: String? = nil) throws -> String {
      let d = try JSONSerialization.data(withJSONObject: task(state, stop: stop, reason: reason, endedAt: at1402 + 3 * 60_000))
      let t = try #require(MultiplayerDecode.ownTask(d))
      let x = OwnLine.describe(t, cancelWanted: false, zone: utc)
      return "\(x.mark.rawValue) \(x.word)"
    }
    #expect(try word("queued") == "✓ sent · 14:02")
    #expect(try word("held") == "✓ queued")
    #expect(try word("working") == "✓ typed · 14:02")
    #expect(try word("answered") == "✓ answer · 14:05")
    #expect(try word("canceled", stop: "interrupt-confirmed") == "■ stopped · 14:05")
    #expect(try word("canceled", stop: "interrupt-unconfirmed") == "■ canceled · 14:05")
    #expect(try word("canceled", stop: "queue-canceled") == "■ canceled · 14:05")
    #expect(try word("working", stop: "interrupt-requested") == "● stop requested…")
    // Usługa trzyma `canceled` ze stopem w toku, dopóki tamten Mac nie potwierdzi przerwania: to jeszcze nie koniec.
    #expect(try word("canceled", stop: "interrupt-requested") == "● stop requested…")
    #expect(try word("canceled", stop: "cancel-requested") == "● stop requested…")
    #expect(try word("failed", reason: "own-off") == "✗ refused · nothing was typed")
    #expect(try word("failed", reason: "unreachable") == "✗ expired · 14:05")
    #expect(try word("expired") == "✗ expired · 14:05")
    for s in ["queued", "held", "working", "answered", "failed", "expired"] {
      for st in [nil, "cancel-requested", "interrupt-requested", "interrupt-unconfirmed", "queue-canceled"] {
        #expect(!(try word(s, stop: st)).contains("stopped"), "\(s) \(st ?? "-")")
      }
    }
  }

  /// Linia zmienia słowo w miejscu z odczytów `outbox/{id}` i przestaje pytać po końcu.
  @Test func lineUpdatesInPlaceUntilEnd() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [r.t.json(task("queued"))]
    r.driver.enter(isRepeat: false)
    let get = "GET outbox/mpo_000000000000000000000001"
    r.t.replies[get] = [r.t.json(task("answered", endedAt: at1402 + 4 * 60_000))]
    r.now += 1_000
    r.driver.tick()
    #expect(r.t.count(get) == 0, "co 3 s")
    r.now += 2_500
    r.driver.tick()
    #expect(r.desk.lines.first?.text == "✓ mini › Deploy answer · 14:06")
    r.now += 10_000
    r.driver.tick()
    #expect(r.t.count(get) == 1, "po końcu nic")
    r.driver.dismissFinished()
    #expect(r.desk.lines.isEmpty)
  }

  /// Przerwanie tury czeka na potwierdzenie: `canceled` + `interrupt-requested` to jeszcze `stop requested…` bez końca,
  /// linia czyta dalej, a po potwierdzeniu mówi `stopped`.
  @Test func interruptAwaitingConfirmationKeepsReading() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.t.replies["POST own/preview"] = [r.t.json(preview(text: "Pull main."))]
    r.t.replies["POST own/send"] = [r.t.json(task("working"))]
    r.driver.enter(isRepeat: false)
    let get = "GET outbox/mpo_000000000000000000000001"
    r.t.replies[get] = [r.t.json(task("canceled", stop: "interrupt-requested", endedAt: at1402 + 2 * 60_000)),
                        r.t.json(task("canceled", stop: "interrupt-confirmed", endedAt: at1402 + 3 * 60_000))]
    r.now += 3_500
    r.driver.tick()
    #expect(r.desk.lines.first?.text == "● mini › Deploy stop requested…")
    #expect(r.desk.lines.first?.final == false, "przed potwierdzeniem linia nie jest końcem")
    r.now += 3_500
    r.driver.tick()
    #expect(r.t.count(get) == 2)
    #expect(r.desk.lines.first?.text == "■ mini › Deploy stopped · 14:05" && r.desk.lines.first?.final == true)
  }

  /// Lista agentów co 10 s, dopóki szkic stoi.
  @Test func agentsPolledEveryTenSeconds() {
    let r = Rig()
    r.driver.open(mini)
    let key = "GET own/\(peer)/agents"
    #expect(r.t.count(key) == 1)
    r.now += 5_000; r.driver.tick()
    #expect(r.t.count(key) == 1)
    r.now += 5_000; r.driver.tick()
    #expect(r.t.count(key) == 2)
    r.t.replies[key] = [.refused(status: 403, code: "own-off")]
    r.now += 10_000; r.driver.tick()
    #expect(r.draft?.reach == .ownOff)
    r.driver.escape(isRepeat: false)
    r.now += 20_000; r.driver.tick()
    #expect(r.t.count(key) == 3)
  }

  // MARK: dwa szkice, flaga, ⌘C

  /// Dwa szkice naraz (lokalny Glauki i do mini) są niezależne: lista ma oba, wysyłka lokalnego nie rusza szkicu do
  /// mini, a `OwnDesk` nie zna planu Glauki. Bez szkicu do mini lista jest taka jak dotąd.
  @Test func twoDraftsIndependent() {
    let card = ConfirmCard.send(planId: "p", deliveries: [CommanderDelivery(agentId: "a1", agentName: "Landing", prompt: "x")],
                                phase: .ready)
    let plain = GlaukaDraftList.from(card)
    #expect(plain.adding(own: nil) == plain)
    var both = plain.adding(own: OwnDraft(addressee: mini, text: "Pull main.", reach: .idle))
    #expect(both.items.map(\.id) == ["a1", GlaukaDraftList.ownId] && both.counter == "1/2")
    both.sent(now: 0)
    #expect(both.items[1].sentAt == nil && both.ownSelected)
    let s = BubbleState(text: "", card: card)
    let o = OwnDraft(addressee: mini, text: "Pull main.", reach: .idle)
    var l = plain.adding(own: o)
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l, own: o).text == "↵ send|↑↓ 1/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
    l.move(1)
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l, own: o).text
            == "↵ run on mini · no one is asked|↑↓ 2/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: plain) == GlaukaReplyRows.keys(state: s, now: 0, list: plain, own: nil))
    // Szkic do mini sam, bez planu Glauki.
    #expect(GlaukaReplyRows.keys(state: BubbleState(text: "Done."), now: 0, own: o).text
            == "↵ run on mini · no one is asked|⇥ Glauka|⌘C copy|esc|⌘D speak")
  }

  /// Multiplayer wyłączony: szkic się nie otwiera, nic nie wychodzi, takt nic nie czyta.
  @Test func offMeansNothing() {
    let r = Rig()
    r.on = false
    r.driver.open(mini, text: "Pull main.")
    r.driver.enter(isRepeat: false)
    r.driver.tick()
    #expect(r.draft == nil && r.t.calls.isEmpty)
    // Wyłączenie w trakcie: szkic i linie znikają przy następnym takcie.
    r.on = true
    r.driver.open(mini, text: "Pull main.")
    #expect(r.draft != nil)
    r.on = false
    r.driver.tick()
    #expect(r.draft == nil && r.desk.lines.isEmpty)
  }

  @Test func copyTakesPrompt() {
    let r = Rig()
    r.driver.open(mini, text: "Pull main.")
    r.driver.copyText()
    #expect(r.copied == ["Pull main."])
  }

  /// Nazwy z sieci bez znaków sterujących i zmiany kierunku pisma.
  @Test func namesAreCleaned() {
    let a = OwnAddressee(peerId: peer, mac: "mi\u{202E}ni\u{0007}", sid: sid, agent: "De\u{2066}ploy")
    #expect(a.mac == "mini" && a.agent == "Deploy")
    // Znak kierunku pisma (ALM), separatory linii i akapitu, znaki zerowej szerokości, BOM i znaczniki.
    for bad in ["\u{061C}", "\u{2028}", "\u{2029}", "\u{200B}", "\u{200D}", "\u{2060}", "\u{2065}", "\u{FEFF}", "\u{E0041}"] {
      let b = OwnAddressee(peerId: peer, mac: "mi" + bad + "ni", sid: sid, agent: "De" + bad + "ploy")
      #expect(b.mac == "mini" && b.agent == "Deploy", "U+\(String(bad.unicodeScalars.first!.value, radix: 16, uppercase: true))")
    }
    // Nowa linia z drugiego Maca nie łamie wiersza adresata ani linii w rozmowie.
    #expect(OwnAddressee(peerId: peer, mac: "mi\nni", sid: sid, agent: "Deploy").mac == "mi ni")
    // Przycięcie po czyszczeniu: znaki, których nie widać, nie zabierają miejsca nazwie.
    let long = OwnAddressee(peerId: peer, mac: String(repeating: "\u{200B}", count: 50) + "mini", sid: sid, agent: "Deploy")
    #expect(long.mac == "mini")
    // Przypisanie po utworzeniu (adresat składany z listy) przechodzi przez ten sam filtr.
    var later = mini
    later.mac = "mi\u{202E}ni\u{0007}"
    later.agent = "De\u{2066}ploy\nnow"
    #expect(later.mac == "mini" && later.agent == "Deploy now")
    later.mac = String(repeating: "m", count: 60)
    #expect(later.mac.count == 40 && later.mac.hasSuffix("…"))
  }

  /// Ścieżka trasy przyjmuje tylko bezpieczny identyfikator.
  @Test func unsafeIdNotCalled() {
    let t = OwnTransport()
    let c = MultiplayerClient(transport: t)
    var got: MultiplayerCallResult?
    c.cancelOwn(id: "../settings") { got = $0 }
    #expect(got == .failed && t.calls.isEmpty)
  }

  /// Strażnik źródeł: w aplikacji szkic do innego Maca istnieje tylko przy fladze `experimental.multiplayer`
  /// i włączonym Multiplayerze; postać dostaje go wyłącznie przez `shown` (bez flagi nil, karta Glauki bez zmian).
  @Test func appShowsOwnDraftOnlyWithMultiplayer() throws {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    let store = try String(contentsOf: app.appendingPathComponent("Multiplayer/OwnDraftStore.swift"), encoding: .utf8)
    #expect(store.contains("guard Flags.standard.multiplayer else { return false }"))
    #expect(store.contains("guard OwnDraftStore.multiplayerOn() else { return }"))
    #expect(store.contains("OwnDraftStore.left(desk, multiplayer: OwnDraftStore.multiplayerOn(), glauka: OwnDraftStore.drawsLeft)"))
    #expect(store.contains("guard glauka, multiplayer, desk.draft != nil || !desk.lines.isEmpty else { return nil }"))
    #expect(store.contains("if OwnDraftStore.drawsLeft { onFocus() }"), "bez postaci klawiatura nie idzie do niewidocznego pola")
    let pet = try String(contentsOf: app.appendingPathComponent("Widget/GlaukaPetView.swift"), encoding: .utf8)
    #expect(pet.contains("own.shown"))
    #expect(!pet.contains("own.desk"), "widok nie sięga do szkicu z pominięciem bramki")
  }

  // MARK: linia klawiszy przy 360 i 300 pt (jedna reguła)

  @Test func keyLineYieldsLikeSpec() {
    let o = OwnDraft(addressee: mini, text: "x", reach: .idle)
    #expect(SurfaceYield.keyLine(o.keys(), width: 360).text == "↵ run on mini · no one is asked|⇥ Glauka|esc")
    #expect(SurfaceYield.keyLine(o.keys(), width: 300).text == "↵ run on mini · no one is asked|esc")
    let long = OwnDraft(addressee: OwnAddressee(peerId: peer, mac: "studio-render-farm", sid: sid, agent: "Render"), text: "x", reach: .idle)
    #expect(SurfaceYield.keyLine(long.keys(), width: 360).left.first?.word == "run on studio-render-fa… · no one is asked")
    #expect(SurfaceYield.keyLine(long.keys(), width: 300).left.first?.word == "run on studio-… · no one is asked")
    var masked = o
    masked.phase = .masked
    #expect(SurfaceYield.keyLine(masked.keys(), width: 300).text == "⌘↵ send as shown|esc edit")
    let off = OwnDraft(addressee: mini, text: "x", reach: .ownOff)
    #expect(SurfaceYield.keyLine(off.keys(), width: 300).text == "mini takes no prompts from this Mac|esc")
    let sleep = OwnDraft(addressee: OwnAddressee(peerId: peer, mac: "studio", sid: sid, agent: "Render"), text: "x", reach: .asleep)
    #expect(SurfaceYield.keyLine(sleep.keys(), width: 360).text == "↵ queue for studio · no one is asked|esc")
  }
}
