// Prawa powierzchnia (`RightSurface`, `RightSurfacePlacement`, `RightSurfaceDriver`): położenie przy 1280 i 1440 pt
// i przy skorupie blisko prawej krawędzi ekranu, lista agentów Twojego Maca przy 200, 403 `own-off`, 502 `unreachable`
// i pustej liście, linia klawiszy tylko przy fokusie, ←→ między Makami, ↑↓ z pominięciem Codexa, `↵ pick` bez
// żadnej trasy wysyłki, co otwiera klik w znak Maca i strażnik flagi. Trasa klawiszy okna (`RightSurfaceRoute`: kody,
// modyfikatory, powtórzenie), klik w wiersz agenta, spięcie ze szkicem po lewej (`RightSurfaceLink`) i pozycje menu pasa.
// Odpowiedzi usługi w kształcie wzorców z `core/`.
#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

/// Atrapa transportu: odpowiedzi po metodzie i ścieżce, zapis wywołań.
private final class RightTransport: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [String] = []
  /// Ścieżki, których odpowiedź czeka na `release`.
  var held: Set<String> = []
  var waiting: [(String, (MultiplayerCallResult) -> Void)] = []

  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append(key)
    if held.contains(key) { waiting.append((key, done)); return }
    done(replies[key] ?? .refused(status: 404, code: "not found"))
  }

  func release(_ key: String, _ r: MultiplayerCallResult) {
    guard let i = waiting.firstIndex(where: { $0.0 == key }) else { return }
    waiting.remove(at: i).1(r)
  }

  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
}

private let mini = "peer_0000000000000001"
private let studio = "peer_0000000000000002"
private func sid(_ n: Int) -> String { "00000000-0000-4000-8000-00000000000\(n)" }

private func agent(_ n: Int, _ name: String, _ project: String, agent: String = "claude", state: String = "idle",
                   pending: Bool = false, canTake: Bool = true) -> [String: Any] {
  ["sid": sid(n), "name": name, "project": project, "agent": agent, "state": state, "pending": pending, "canTake": canTake]
}

/// Cztery agenci mini z kadru: wolny, zajęty, czeka na zgodę, Codex.
private let fourAgents: [String: Any] = ["ok": true, "agents": [
  agent(1, "Deploy", "infra"),
  agent(2, "Scraper", "crawl-jobs", state: "working", canTake: false),
  agent(3, "Backup", "nas-sync", pending: true),
  agent(4, "Mailer", "newsletter", agent: "codex"),
]]

private func ownBody(_ macs: [(String, String)]) -> [String: Any] {
  ["ok": true, "macs": macs.map { p, n in
    ["peerId": p, "displayName": n, "address": "https://\(n).example.ts.net:8443", "state": "active",
     "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]
  }]
}

private final class Rig {
  let t = RightTransport()
  var now: Double = 1_000
  var on = true
  var picked: [OwnAddressee] = []
  var backs = 0
  lazy var driver: RightSurfaceDriver = {
    let d = RightSurfaceDriver(client: MultiplayerClient(transport: t), isOn: { [unowned self] in self.on },
                               clock: { [unowned self] in self.now })
    d.picked = { [unowned self] in self.picked.append($0) }
    d.back = { [unowned self] in self.backs += 1 }
    return d
  }()

  /// Zdarzenie klawisza w oknie listy: ta sama trasa co `RightSurfacePanel.onKey`. Zwraca, czy okno je połknęło.
  @discardableResult
  func key(_ code: UInt16, _ flags: RightKeyFlags = [], repeat r: Bool = false) -> Bool {
    switch RightSurfaceRoute.route(keyCode: code, flags: flags, isRepeat: r) {
    case .pass: return false
    case .swallow: return true
    case let .key(k): driver.press(k); return true
    }
  }

  init(mini m: MultiplayerCallResult? = nil, studio s: MultiplayerCallResult = .refused(status: 502, code: "unreachable")) {
    t.replies["GET own"] = t.json(ownBody([(mini, "mini"), (studio, "studio")]))
    t.replies["GET own/\(mini)/agents"] = m ?? t.json(fourAgents)
    t.replies["GET own/\(studio)/agents"] = s
  }

  var s: RightSurface { driver.surface }
  var sendCalls: [String] { t.calls.filter { $0.hasPrefix("POST") } }
}

/// Lista po prawej spięta ze szkicem po lewej tak jak w aplikacji (`RightSurfaceLink.wire`), na jednej atrapie usługi.
private final class Pair {
  let rig: Rig
  var lefts = 0
  lazy var own: OwnDraftDriver = OwnDraftDriver(client: MultiplayerClient(transport: rig.t), isOn: { [unowned self] in self.rig.on },
                                                clock: { [unowned self] in self.rig.now })
  init(_ rig: Rig = Rig()) {
    self.rig = rig
    RightSurfaceLink.wire(rig.driver, to: own, left: { [unowned self] in self.lefts += 1 })
    rig.t.replies["POST own/preview"] = rig.t.json(["ok": true, "preview": [
      "exact": ["to": mini, "sid": sid(1), "text": "Check commit [redacted:hex]."], "masked": ["hits": 1, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": "EcgNXUFJd5tvYm2g" + "wVw3m6XUwEuA5JXLDlJft0KayEI",
    ] as [String: Any]])
  }
  var draft: OwnDraft? { own.desk.draft }
  var sends: Int { rig.t.calls.filter { $0 == "POST own/send" }.count }
  var previews: Int { rig.t.calls.filter { $0 == "POST own/preview" }.count }

  /// Szkic do Deploy na mini z maską po `↵` (czeka na drugą zgodę).
  func maskedDraft() {
    own.open(deployOnMini, text: "Check commit 4f2a9c1e07b3d5a8.")
    own.enter(isRepeat: false)
  }
}

private let deployOnMini = OwnAddressee(peerId: mini, mac: "mini", sid: sid(1), agent: "Deploy")
private let backupOnMini = OwnAddressee(peerId: mini, mac: "mini", sid: sid(3), agent: "Backup")

/// Geometria ekranu `w` × 900 z wcięciem `notch` pt na środku (y w górę, jak AppKit).
private func geometry(_ w: CGFloat, notch: CGFloat, notchX: CGFloat? = nil) -> NotchGeometry {
  let x = notchX ?? (w - notch) / 2
  return NotchGeometry(screen: NotchScreenInfo(displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: w, height: 900),
                                               safeAreaTop: 38,
                                               auxiliaryTopLeft: CGRect(x: 0, y: 862, width: x, height: 38),
                                               auxiliaryTopRight: CGRect(x: x + notch, y: 862, width: w - x - notch, height: 38)))!
}

@Suite struct RightSurfaceTests {
  // MARK: kontrakt

  @Test func ownDecodesFromServicePattern() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("core/packages/daemon/src/multiplayer/testing/contract")
    let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("own.json"))) as? [String: Any])
    let macs = try MultiplayerDecode.own(try JSONSerialization.data(withJSONObject: try #require(o["sample"])))
    #expect(macs.count == 1 && macs[0].displayName == "Mini")
  }

  // MARK: położenie

  /// 1280 i 1440 pt, skorupa z prawdziwej geometrii: 8 pt za skorupą, 3 pt pod pasem, 300…360 pt, najmniej 8 pt od
  /// krawędzi ekranu, nigdy na skorupie ani po jej lewej stronie.
  @Test(arguments: [(CGFloat(1280), CGFloat(218)), (CGFloat(1440), CGFloat(194))])
  func placementBesideShell(_ w: CGFloat, _ notch: CGFloat) {
    let g = geometry(w, notch: notch)
    for wings in [(CGFloat(0), CGFloat(0)), (CGFloat(70), CGFloat(80)), (CGFloat(120), CGFloat(120))] {
      let a = RightSurfaceAnchor(geometry: g, leftWing: wings.0, rightWing: wings.1)
      let shell = g.expandedShell(left: wings.0, right: wings.1)
      for h in [CGFloat(122), 184, 400] {
        let (r, below) = RightSurfacePlacement.frame(a, height: h)
        #expect(!below)
        #expect(r.minX == shell.maxX + SurfaceTokens.shellGap)
        #expect(r.maxY == g.screen.frame.maxY - g.bandHeight - SurfaceTokens.bandGap)
        #expect(r.width >= SurfaceTokens.minWidth && r.width <= SurfaceTokens.width)
        #expect(g.screen.frame.maxX - r.maxX >= NotchMetrics().screenMargin)
        #expect(!r.intersects(shell))
        #expect(r.height == min(h, SurfaceTokens.maxHeight))
      }
    }
  }

  /// Krawędź skorupy liczona jak dla rozłożonej: rozkładanie (wyższa skorupa) nie przesuwa powierzchni, a ta nie
  /// wchodzi na rozłożoną skorupę.
  @Test func placementStableWhenShellExpands() {
    let g = geometry(1440, notch: 194)
    let a = RightSurfaceAnchor(geometry: g, leftWing: 20, rightWing: 10)
    let rest = g.restingShell(left: 20, right: 10)
    let open = g.expandedShell(bodyHeight: 200, left: 20, right: 10)
    let r = RightSurfacePlacement.frame(a, height: 184).rect
    #expect(open.maxX >= rest.maxX)
    #expect(!r.intersects(open) && !r.intersects(rest))
    #expect(r.minX == open.maxX + 8)
  }

  /// Skorupa blisko prawej krawędzi ekranu: obok niej nie ma 300 pt, więc powierzchnia staje pod najniższą skorupą
  /// przy prawej krawędzi. Ta sama strona (prawa krawędź ekranu), 8 pt od niej, nigdy na skorupie ani na liście
  /// w jej najwyższej postaci (sufit listy 520 pt albo 80 % niskiego ekranu).
  @Test func placementNearRightEdgeGoesUnderOnSameSide() {
    let g = geometry(1280, notch: 218, notchX: 1280 - 218 - 120)
    let a = RightSurfaceAnchor(geometry: g, leftWing: 60, rightWing: 40)
    let (r, below) = RightSurfacePlacement.frame(a, height: 184)
    #expect(below)
    #expect(r.maxX == g.screen.frame.maxX - 8)
    #expect(r.width == SurfaceTokens.width)
    let list = g.expandedShell(bodyHeight: .greatestFiniteMagnitude, left: g.wingWidth(60), right: g.wingWidth(40))
    let tallest = CGRect(x: 0, y: list.minY, width: g.screen.frame.width, height: g.screen.frame.maxY - list.minY)
    #expect(list.height > 240, "lista wyższa niż dawna stała 240")
    #expect(!r.intersects(tallest))
    #expect(r.maxY == list.minY - SurfaceTokens.shellGap)
    #expect(r.midX > g.notch.midX)
  }

  /// Po prawej mieści się dokładnie 300 pt: powierzchnia zostaje obok skorupy w najwęższej formie.
  @Test func placementNarrowestBeside() {
    let a = RightSurfaceAnchor(screen: CGRect(x: 0, y: 0, width: 1000, height: 800), bandBottom: 770, shellRight: 684,
                               shellFloor: 560)
    let (r, below) = RightSurfacePlacement.frame(a, height: 100)
    #expect(!below && r.width == 300 && r.maxX == 992)
    let tight = RightSurfaceAnchor(screen: a.screen, bandBottom: 770, shellRight: 685, shellFloor: 560)
    #expect(RightSurfacePlacement.frame(tight, height: 100).below)
  }

  // MARK: lista przy 200, 403, 502 i pustej

  @Test func listWithFourAgentsMatchesFrame() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: false)
    #expect(r.t.calls == ["GET own", "GET own/\(mini)/agents", "GET own/\(studio)/agents"])
    let rows = r.s.rows()
    #expect(rows.main.first == .title(name: "mini", value: "4 agents"))
    let agents = rows.main.compactMap { row -> RightAgentRow? in if case let .agent(a) = row { return a }; return nil }
    #expect(agents.map(\.word) == ["idle", "working · after its turn", "needs approval", "Codex · no prompts"])
    #expect(agents.map(\.dot) == [.idle, .working, .needs, .idle])
    #expect(agents.map(\.usable) == [true, true, true, false])
    #expect(rows.others == [.mac(index: 1, label: "2", name: "studio", value: "asleep")])
    // Bez fokusu: bez linii klawiszy i bez podświetlenia; wysokości z makiety (159 / 184).
    #expect(r.s.keys == nil)
    #expect(!agents.contains { $0.cursor })
    #expect(r.s.height() == 159)
    r.driver.focus(true)
    #expect(r.s.keys?.text == "↑↓ agent|←→ Mac|↵ pick|esc back")
    #expect(r.s.height() == 184)
  }

  /// 403 `own-off`: rola nienadana, bez wierszy agentów, trzy zdania, `←→ Mac` `esc back` przy fokusie.
  @Test func listOwnOff() {
    let r = Rig(mini: .refused(status: 403, code: "own-off"))
    r.driver.show(peerId: mini, focus: true)
    let rows = r.s.rows()
    // Zdanie pomocy: co zrobić na tamtym Macu, z prawdziwą drogą w Ustawieniach, zawinięte po słowach (bez cięcia).
    let help = rows.main.dropFirst(2).map { row -> String in if case let .note(t, true) = row { return t }; return "?" }
    #expect(rows.main.prefix(2) == [.title(name: "mini", value: "isn’t taking prompts"),
                                    .note("prompts from this Mac are off there", strong: false)])
    #expect(help.joined(separator: " ") == RightSurface.ownOffHelp("mini"))
    #expect(RightSurface.ownOffHelp("mini")
            == "On mini, open modularOS › Settings › Plugins › Multiplayer, then under My Macs allow prompts from this Mac.")
    #expect(RightSurface.ownOffHelp("mini").contains(AgentCopy.settingsPath(.plugins, .multiplayer)))
    #expect(help.allSatisfy { $0.count <= SurfaceYield.bodyChars(width: SurfaceTokens.width) - 2 })
    #expect(r.s.keys?.text == "←→ Mac|esc back")
    let lines = CGFloat(rows.main.count - 1)
    #expect(r.s.height() == 8 + 10 + 22 + 3 + lines * 17 + 6 + 22 + 9 + 16)
    r.driver.focus(false)
    #expect(r.s.height() == 8 + 10 + 22 + 3 + lines * 17 + 6 + 22)
    // Długa nazwa: przycisk „Hide from the notch” zostaje cały, nazwa ustępuje do 6 znaków, potem wartość.
    r.t.replies["GET own"] = r.t.json(ownBody([(mini, "studio-render-farm"), (studio, "studio")]))
    r.now += RightSurface.refreshMs
    r.driver.tick()
    #expect(r.s.rows(width: 300).main.first == .title(name: "studi…", value: "isn’t tak…"))
    #expect(r.s.rows().main.first == .title(name: "studi…", value: "isn’t taking prom…"))
  }

  /// 502 `unreachable`: `asleep` i jedno zdanie; pusta lista: `no agents` i dwa zdania.
  @Test func listAsleepAndEmpty() {
    let r = Rig(mini: .refused(status: 502, code: "unreachable"))
    r.driver.show(peerId: mini, focus: true)
    #expect(r.s.rows().main == [.title(name: "mini", value: "asleep"), .note("its agents show up when it wakes", strong: false)])
    #expect(r.s.keys?.text == "←→ Mac|esc back")
    let e = Rig(mini: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": [Any]()])))
    e.driver.show(peerId: mini, focus: true)
    #expect(e.s.rows().main == [.title(name: "mini", value: "no agents"),
                                .note("open an agent on mini first", strong: false),
                                .note("new sessions cannot be started from here", strong: false)])
  }

  // MARK: długa lista

  /// 14 agentów i drugi Mac: powierzchnia nie rośnie ponad `maxHeight`, tytuł, wiersz drugiego Maca i linia klawiszy
  /// zostają, a wysokość z modelu liczy dokładnie wiersze, które są rysowane. Kursor po 13× `↓` (ostatni agent) i z
  /// powrotem po 13× `↑` (pierwszy) jest w widocznych wierszach.
  @Test func longListScrollsInsideAndKeepsKeysAndMacs() {
    let many = (1...14).map { agent($0, "Agent\($0)", "p\($0)") }
    let r = Rig(mini: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": many])))
    r.driver.show(peerId: mini, focus: true)
    func shown() -> [String] { r.s.rows().main.compactMap { row in if case let .agent(a) = row { return a.sid }; return nil } }
    func lit() -> [String] { r.s.rows().main.compactMap { row in if case let .agent(a) = row, a.cursor { return a.sid }; return nil } }
    func drawn() -> CGFloat {
      let rows = r.s.rows()
      var h = SurfaceTokens.titleTop + SurfaceTokens.padBottom
      for row in rows.main {
        switch row {
        case .title: h += SurfaceTokens.rowHeight + SurfaceTokens.titleGap
        case .agent, .mac: h += SurfaceTokens.rowHeight
        case .note: h += SurfaceTokens.bodyLeading
        }
      }
      if !rows.others.isEmpty { h += SurfaceTokens.partGap + CGFloat(rows.others.count) * SurfaceTokens.rowHeight }
      if r.s.keys != nil { h += SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight }
      return h
    }
    func whole() {
      #expect(drawn() <= SurfaceTokens.maxHeight, "wiersze mieszczą się w powierzchni (\(drawn()) pt)")
      #expect(r.s.height() == drawn(), "wysokość z modelu = to, co rysowane")
      #expect(r.s.rows().main.first == .title(name: "mini", value: "14 agents"))
      #expect(r.s.rows().others == [.mac(index: 1, label: "2", name: "studio", value: "asleep")])
      #expect(r.s.keys?.text == "↑↓ agent|←→ Mac|↵ pick|esc back")
    }
    whole()
    #expect(shown() == (1...10).map(sid) && lit() == [sid(1)])
    for _ in 0..<13 { r.key(125, [.function, .numericPad]) }
    #expect(r.s.cursor == sid(14) && lit() == [sid(14)], "kursor na ostatnim agencie widoczny")
    #expect(shown() == (5...14).map(sid))
    whole()
    for _ in 0..<13 { r.key(126, [.function, .numericPad]) }
    #expect(r.s.cursor == sid(1) && lit() == [sid(1)] && shown().first == sid(1))
    whole()
    // Bez fokusu (bez linii klawiszy) mieści się jeden wiersz więcej; kursor dalej w oknie.
    r.driver.focus(false)
    #expect(drawn() <= SurfaceTokens.maxHeight && r.s.height() == drawn() && shown().count == 11)
  }

  /// Kółko myszy przesuwa okno wierszy; kursor, który z niego wypada, staje na najbliższym widocznym agencie. Okno
  /// nie wychodzi poza listę.
  @Test func wheelScrollsWindowAndKeepsCursorInside() {
    let many = (1...14).map { agent($0, "Agent\($0)", "p\($0)") }
    let r = Rig(mini: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": many])))
    r.driver.show(peerId: mini, focus: true)
    func shown() -> [String] { r.s.rows().main.compactMap { row in if case let .agent(a) = row { return a.sid }; return nil } }
    r.driver.scroll(3)
    #expect(shown() == (4...13).map(sid) && r.s.cursor == sid(4))
    r.driver.scroll(50)
    #expect(shown() == (5...14).map(sid) && r.s.cursor == sid(5))
    r.driver.scroll(-50)
    #expect(shown() == (1...10).map(sid) && r.s.cursor == sid(5), "kursor w oknie zostaje na miejscu")
    r.driver.scroll(4)
    r.driver.scroll(-4)
    #expect(shown() == (1...10).map(sid) && r.s.cursor == sid(5))
    // Zdarzenia kółka: gładzik w punktach (wiersz co 22 pt), kółko w liniach; dodatnia delta = wcześniejsze wiersze.
    #expect(RightSurfaceRoute.wheel(carry: 0, delta: -30, precise: true) == (1, -8))
    #expect(RightSurfaceRoute.wheel(carry: -8, delta: -14, precise: true) == (1, 0))
    #expect(RightSurfaceRoute.wheel(carry: 0, delta: 2, precise: false) == (-2, 0))
    #expect(RightSurfaceRoute.wheel(carry: 0, delta: 10, precise: true) == (0, 10))
  }

  /// Bardzo wiele Twoich Maków: wiersze Maków też się mieszczą (najbliżsi rozwiniętego), a lista ma co najmniej
  /// jeden wiersz agenta.
  @Test func manyMacsStillFit() {
    let r = Rig()
    let peers = (1...16).map { (String(format: "peer_%016d", $0), "mac\($0)") }
    r.t.replies["GET own"] = r.t.json(ownBody(peers))
    r.t.replies["GET own/\(peers[0].0)/agents"] = r.t.json(fourAgents)
    r.driver.show(peerId: peers[0].0, focus: true)
    let rows = r.s.rows()
    #expect(r.s.height() <= SurfaceTokens.maxHeight)
    #expect(rows.main.contains { if case .agent = $0 { return true }; return false })
    #expect(rows.others.first == .mac(index: 1, label: "2", name: "mac2", value: "asleep"))
    #expect(rows.others.count < 15, "nie wszystkie Maki naraz")
  }

  /// Usługa nie odpowiada (brak połączenia z usługą tego Maca): poprzedni stan listy zostaje.
  @Test func listKeepsPreviousOnLocalFailure() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: false)
    r.t.replies["GET own/\(mini)/agents"] = .failed
    r.now += RightSurface.refreshMs
    r.driver.tick()
    #expect(r.s.rows().main.first == .title(name: "mini", value: "4 agents"))
  }

  /// Odświeżanie co 10 s, dopóki powierzchnia stoi; po zamknięciu nic nie jest odpytywane.
  @Test func refreshEveryTenSecondsOnlyWhileVisible() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: false)
    let first = r.t.calls.count
    r.now += 9_000
    r.driver.tick()
    #expect(r.t.calls.count == first)
    r.now += 1_000
    r.driver.tick()
    #expect(r.t.calls.count == 2 * first)
    r.driver.close()
    r.now += 60_000
    r.driver.tick()
    #expect(r.t.calls.count == 2 * first && !r.s.visible)
  }

  // MARK: klawisze

  /// `↑↓` chodzi po agentach i pomija Codexa; `←→` rozwija sąsiedniego Maca (zawsze jeden) i czyta jego listę.
  @Test func arrowsMoveAndSwitchMacs() {
    let r = Rig(studio: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": [agent(5, "Render", "film")]])))
    r.driver.show(peerId: mini, focus: true)
    #expect(r.s.cursor == sid(1))
    r.driver.move(1); r.driver.move(1); r.driver.move(1)
    #expect(r.s.cursor == sid(3), "Codex (Mailer) jest pomijany")
    r.driver.move(-1)
    #expect(r.s.cursor == sid(2))
    let before = r.t.calls.count
    r.driver.switchMac(1)
    #expect(r.s.current?.peerId == studio && r.s.cursor == sid(5))
    #expect(Array(r.t.calls.dropFirst(before)) == ["GET own/\(studio)/agents"])
    #expect(r.s.rows().others == [.mac(index: 0, label: "1", name: "mini", value: "4 agents")])
    r.driver.switchMac(1)
    #expect(r.s.current?.peerId == studio, "za ostatnim Makiem nic więcej")
    r.driver.expandMac(0)
    #expect(r.s.current?.peerId == mini)
  }

  /// `↵ pick` wybiera adresata i niczego nie wysyła: żadnej trasy POST, fokus odchodzi na szkic.
  @Test func pickCallsNoSendRoute() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    r.driver.move(1)
    r.driver.pick()
    #expect(r.picked == [OwnAddressee(peerId: mini, mac: "mini", sid: sid(2), agent: "Scraper")])
    #expect(r.sendCalls.isEmpty)
    #expect(!r.t.calls.contains { $0.contains("preview") || $0.contains("send") || $0.contains("cancel") })
    #expect(!r.s.focused && r.s.keys == nil)
  }

  /// Bez agentów, do których da się pisać, `↵` nic nie robi; Codex nie jest adresatem.
  @Test func pickNothingWithoutUsableAgent() {
    let r = Rig(mini: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": [agent(4, "Mailer", "newsletter", agent: "codex")]])))
    r.driver.show(peerId: mini, focus: true)
    r.driver.pick()
    r.driver.point(sid(4))
    r.driver.pick()
    #expect(r.picked.isEmpty && r.s.keys?.text == "←→ Mac|esc back")
  }

  /// `esc back` oddaje fokus szkicowi; bez szkicu zamyka powierzchnię.
  @Test func escapeBackToDraftOrClose() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    #expect(r.driver.escape() == .closed && !r.s.visible)
    r.driver.draft(OwnAddressee(peerId: mini, mac: "mini", sid: sid(1), agent: "Deploy"))
    r.driver.show(peerId: mini, focus: true)
    #expect(r.driver.escape() == .toDraft)
    #expect(r.s.visible && !r.s.focused, "przy szkicu lista zostaje, bez fokusu")
  }

  // MARK: szkic po lewej, pierścień i fokus

  /// Otwarty szkic do agenta na Macu pokazuje listę tego Maca (bez fokusu) z pierścieniem na adresacie; zamknięty
  /// szkic chowa ją, chyba że otwarto ją wprost.
  @Test func draftShowsListWithRing() {
    let r = Rig()
    let a = OwnAddressee(peerId: studio, mac: "studio", sid: sid(5), agent: "Render")
    r.t.replies["GET own/\(studio)/agents"] = r.t.json(["ok": true, "agents": [agent(5, "Render", "film"), agent(6, "Cut", "film")]])
    r.driver.draft(a)
    #expect(r.s.visible && !r.s.focused && r.s.current?.peerId == studio)
    let ringed = r.s.rows().main.compactMap { row -> String? in if case let .agent(x) = row, x.ring { return x.sid }; return nil }
    #expect(ringed == [sid(5)])
    r.driver.focus(true)
    #expect(r.s.cursor == sid(5), "kursor startuje na adresacie szkicu")
    r.driver.draft(nil)
    #expect(!r.s.visible)
  }

  /// Fokus jednej powierzchni naraz: linia klawiszy listy i podświetlenie kursora tylko przy fokusie.
  @Test func keyLineAndHighlightOnlyWithFocus() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    func lit() -> [String] { r.s.rows().main.compactMap { row in if case let .agent(x) = row, x.cursor { return x.sid }; return nil } }
    #expect(lit() == [sid(1)] && r.s.keys != nil)
    r.driver.focus(false)
    #expect(lit().isEmpty && r.s.keys == nil)
  }

  /// Zielona kropka przy agencie, którego odpowiedzi jeszcze nie otwarto; bez niej `idle` przygaszone.
  @Test func doneDotIsGreen() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: false)
    r.driver.setDone([sid(1)])
    guard case let .agent(a)? = r.s.rows().main.dropFirst().first else { Issue.record("brak wiersza"); return }
    #expect(a.dot == .done && SurfaceTokens.dot(a.dot) == WidgetTokens.green)
  }

  /// Po prawej nie ma szkicu, wiersza pytania ani linii rozmowy: każdy wiersz każdego stanu to tytuł, agent, zdanie
  /// stanu albo Mac.
  @Test func rightSideHasNoDraftOrQuestion() {
    for reply: MultiplayerCallResult in [.refused(status: 403, code: "own-off"), .refused(status: 502, code: "unreachable"),
                                         .ok(try! JSONSerialization.data(withJSONObject: fourAgents))] {
      let r = Rig(mini: reply)
      r.driver.show(peerId: mini, focus: true)
      let rows = r.s.rows()
      let texts = (rows.main + rows.others).map { row -> String in
        switch row {
        case let .title(n, v): return n + " " + v
        case let .agent(a): return a.name + " " + a.word
        case let .note(t, _): return t
        case let .mac(_, _, n, v): return n + " " + v
        }
      }
      #expect(!texts.contains { $0.contains("Tell Glauka") || $0.contains("›  ") || $0.contains("run on") || $0.contains("typed") })
      let keys = (r.s.keys?.text ?? "").components(separatedBy: "|")
      #expect(!keys.contains { $0.hasPrefix("↵ ask") || $0.hasPrefix("↵ run") || $0.hasPrefix("⌘↵") })
    }
  }

  /// Nazwy z sieci przechodzą przez filtr (bez znaków sterujących i zmiany kierunku pisma).
  @Test func networkNamesAreCleaned() {
    let r = Rig(mini: .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "agents": [agent(1, "Dep\u{202E}loy\u{0007}", "in\u{0000}fra")]])))
    r.t.replies["GET own"] = r.t.json(ownBody([(mini, "mi\u{202E}ni")]))
    r.driver.show(peerId: mini, focus: false)
    guard case let .title(n, _)? = r.s.rows().main.first, case let .agent(a)? = r.s.rows().main.dropFirst().first else {
      Issue.record("brak wierszy"); return
    }
    #expect(n == "mini" && a.name == "Deploy" && a.project == "infra")
  }

  // MARK: co otwiera klik w znak Maca

  @Test func signClickTable() {
    #expect(RightSurface.opens(.none, draftToThisMac: false) == (.list, false))
    #expect(RightSurface.opens(.working, draftToThisMac: false) == (.live, false))
    #expect(RightSurface.opens(.needsApproval, draftToThisMac: false) == (.live, false))
    #expect(RightSurface.opens(.answer, draftToThisMac: false) == (.answer, true))
    #expect(RightSurface.opens(.refused, draftToThisMac: false) == (.refused, true))
    #expect(RightSurface.opens(.answer, draftToThisMac: true) == (.list, false))
  }

  // MARK: Multiplayer wyłączony

  /// Bez włączonego Multiplayera nic się nie otwiera i nic nie jest odpytywane; wyłączenie w trakcie zamyka.
  @Test func multiplayerOffNothingOpens() {
    let r = Rig()
    r.on = false
    r.driver.show(peerId: mini, focus: true)
    r.driver.draft(OwnAddressee(peerId: mini, mac: "mini", sid: sid(1), agent: "Deploy"))
    #expect(!r.s.visible && r.t.calls.isEmpty)
    r.on = true
    r.driver.show(peerId: mini, focus: true)
    r.on = false
    r.driver.tick()
    #expect(!r.s.visible)
  }

  /// Okno stoi tylko przy widocznej powierzchni, włączonym Multiplayerze i widgecie na ekranie; wtedy w miejscu z
  /// `RightSurfacePlacement.frame` dla wysokości listy.
  @Test func windowOnlyWithMultiplayer() {
    let a = RightSurfaceAnchor(geometry: geometry(1440, notch: 194), leftWing: 20, rightWing: 10)
    let r = Rig()
    #expect(RightSurfacePlacement.window(r.s, multiplayer: true, anchor: a) == nil, "niewidoczna")
    r.driver.show(peerId: mini, focus: true)
    #expect(RightSurfacePlacement.window(r.s, multiplayer: false, anchor: a) == nil, "Multiplayer wyłączony")
    #expect(RightSurfacePlacement.window(r.s, multiplayer: true, anchor: nil) == nil, "widget schowany")
    let w = RightSurfacePlacement.window(r.s, multiplayer: true, anchor: a)
    #expect(w?.width == SurfaceTokens.width)
    #expect(w?.rect == RightSurfacePlacement.frame(a, height: r.s.height(width: SurfaceTokens.width)).rect)
  }

  /// Menu pasa: bez Multiplayera dokładnie takie jak przed nim; „Your Macs” tylko z włączonym Multiplayerem.
  @Test func bandMenuYourMacsOnlyWithMultiplayer() {
    typealias I = WidgetBandMenu.Item
    #expect(WidgetBandMenu.items(glauka: true, multiplayer: false) == [.talkToGlauka, .separator, .keepOpen, .customize])
    #expect(WidgetBandMenu.items(glauka: false, multiplayer: false) == [.keepOpen, .customize])
    #expect(WidgetBandMenu.items(glauka: true, multiplayer: true)
            == [.talkToGlauka, .separator, .yourMacs, .separator, .keepOpen, .customize])
    #expect(WidgetBandMenu.items(glauka: false, multiplayer: true) == [I.yourMacs, .separator, .keepOpen, .customize])
    #expect(WidgetBandMenu.yourMacsTitle == "Your Macs")
    // Ostatni odczyt `GET own` pusty: pozycji nie ma (lista nie miałaby czego pokazać); nieznany albo niepusty: jest.
    #expect(WidgetBandMenu.items(glauka: true, multiplayer: true, ownMacs: 0) == [.talkToGlauka, .separator, .keepOpen, .customize])
    #expect(WidgetBandMenu.items(glauka: false, multiplayer: true, ownMacs: 2) == [I.yourMacs, .separator, .keepOpen, .customize])
    #expect(WidgetBandMenu.items(glauka: false, multiplayer: false, ownMacs: 2) == [.keepOpen, .customize])
  }

  /// Żaden Mac nie jest sparowany: `Your Macs` nie otwiera pustej czerni (okno nie stoi, powierzchnia się zamyka i
  /// oddaje fokus), a liczba trafia do menu pasa. Okno nie stoi też, zanim przyjdzie lista Maków.
  @Test func noOwnMacsNoEmptySurface() {
    let a = RightSurfaceAnchor(geometry: geometry(1440, notch: 194), leftWing: 20, rightWing: 10)
    let r = Rig()
    r.t.replies["GET own"] = r.t.json(ownBody([]))
    #expect(r.s.ownCount == nil)
    r.driver.show(peerId: nil, focus: true)
    #expect(!r.s.visible && !r.s.focused && r.s.ownCount == 0)
    #expect(RightSurfacePlacement.window(r.s, multiplayer: true, anchor: a) == nil)
    #expect(r.t.calls == ["GET own"])
    #expect(WidgetBandMenu.items(glauka: false, multiplayer: true, ownMacs: r.s.ownCount) == [.keepOpen, .customize])
    // Lista Maków jeszcze w drodze: okna nie ma (bez pustej czerni), po odpowiedzi stoi.
    let w = Rig()
    w.t.held = ["GET own"]
    w.driver.show(peerId: nil, focus: true)
    #expect(w.s.visible && RightSurfacePlacement.window(w.s, multiplayer: true, anchor: a) == nil)
    w.t.release("GET own", w.t.json(ownBody([(mini, "mini")])))
    #expect(RightSurfacePlacement.window(w.s, multiplayer: true, anchor: a) != nil)
  }

  /// Sama liczba Maków dla menu: jeden odczyt `GET own`, bez list agentów; bez Multiplayera nic.
  @Test func probeCountsOwnMacsOnlyWithMultiplayer() {
    let r = Rig()
    r.on = false
    r.driver.probe()
    #expect(r.t.calls.isEmpty && r.s.ownCount == nil)
    r.on = true
    r.driver.probe()
    #expect(r.t.calls == ["GET own"] && r.s.ownCount == 2 && !r.s.visible)
  }

  /// Strażnik spięcia (bez zależności od wcięć): okno, menu i odczyty dostają flagę z `OwnDraftStore.multiplayerOn()`,
  /// klawisze idą trasą z MOCore, a lista nie ma drogi wysyłki.
  @Test func appWiresRightSurfaceThroughCore() throws {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    func flat(_ path: String) throws -> String {
      try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
        .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
    let panel = try flat("Widget/RightSurfacePanel.swift")
    // Okno stoi na bramce widoczności: ponowny odczyt pęku po geście (Enter w polu wątku) go nie zdejmuje.
    // Etap 3: także karta pierwszego startu (przed włączeniem), w rozmiarze People.
    #expect(panel.contains("RightSurfacePlacement.window(height: h, multiplayer: OwnDraftStore.multiplayerShown() || store.setup != nil, anchor: anchor, size: size)"))
    #expect(!panel.contains("multiplayer: OwnDraftStore.multiplayerOn(), anchor: anchor"))
    // People, pole wiadomości i karta pytania gasną tylko na wyłączeniu, nie w czasie odczytu pęku; sowa i znaki
    // Maków przeczekują go (`holding`).
    #expect(panel.contains("if peopleOpen, setup == nil, !OwnDraftStore.multiplayerShown() || (peopleModel.peers != nil"))
    #expect(panel.contains("if !OwnDraftStore.multiplayerShown() { closeAsk(); return }"))
    #expect(!panel.contains("if !OwnDraftStore.multiplayerOn() { closeAsk(); return }"))
    #expect(panel.contains("let on = OwnDraftStore.multiplayerShown() && MultiplayerPane.isOn(p.input)"))
    #expect(panel.contains("if questionOpen, !OwnDraftStore.multiplayerShown(), !questionOff { questionChanged(); return }"))
    #expect(panel.contains("let holding = { MultiplayerWiring.shared.controller.inboxHolds }"))
    #expect(panel.contains("band = OwnBandDriver(client: client, isOn: { OwnDraftStore.multiplayerOn() }, holding: holding, clock: clock)"))
    #expect(panel.contains("people = RightPeopleDriver(client: client, isOn: { OwnDraftStore.multiplayerOn() }, holding: holding, clock: clock"))
    let widget = try flat("Widget/WidgetController.swift")
    #expect(widget.contains("guard var o = peopleOwl, OwnDraftStore.multiplayerShown() else { return nil }"))
    let store = try flat("Multiplayer/OwnDraftStore.swift")
    #expect(store.contains("return MultiplayerWiring.shared.controller.shownOnThisMac"))
    #expect(panel.contains("liveDriver = OwnLiveDriver(client: client, own: OwnDraftStore.shared.driver, isOn: { OwnDraftStore.multiplayerOn() }"))
    #expect(panel.contains("OwnLive.route(keyCode: e.keyCode, flags: RightKeyFlags(rawValue: e.modifierFlags.rawValue), isRepeat: e.isARepeat)"))
    #expect(panel.contains("isOn: { OwnDraftStore.multiplayerOn() }"))
    #expect(panel.contains("RightSurfaceRoute.route(keyCode: e.keyCode, flags: RightKeyFlags(rawValue: e.modifierFlags.rawValue), isRepeat: e.isARepeat)"))
    #expect(panel.contains("RightSurfaceLink.wire(driver, to: OwnDraftStore.shared.driver"))
    // Okno aplikacji dostaje to samo spięcie klawiszy i akcji co okno w uprzęży U5 (prawdziwe `NSEvent` i klik myszą
    // w ikonę hamulca, kadr U5-10).
    #expect(panel.contains("p.wire(content: { [weak self] in self?.store.content ?? .none }, list: store.driver, live: store.liveDriver, own: OwnDraftStore.shared.driver, control: store.control, question: RightQuestionRoute.wired(store), people: { [weak self] in self?.store.peopleOpen == true }, peopleKey: { [weak self] e in self?.peopleKey(e) ?? false })"))
    // People: klawisze pola przez `RightPeopleKeys` i `RightPeopleAskFlow.key` (do panelu tylko przy stojącym polu),
    // wysyłka wyłącznie gestem `ask()`.
    #expect(panel.contains("return flow.key(k, pasteboard: { NSPasteboard.general.string(forType: .string) })"))
    #expect(panel.contains("case .ask: store.askFlow?.ask(); return true"))
    // Karta pytania od osoby: zdarzenie okna przez `MultiplayerPanel.questionKey` (trasa Ustawień tylko przy stojącym
    // pytaniu), z powtórzeniem; klik przez `questionRun`. Okno nigdy nie woła `key`, `press` ani `perform` panelu wprost
    // (to są klawisze i akcje sekcji Multiplayera: reset klucza, wyłączenie).
    #expect(panel.contains("MPKeyEvent.window(ignoring: e.charactersIgnoringModifiers, characters: e.characters, command: f.contains(.command), shift: f.contains(.shift), isRepeat: e.isARepeat)"))
    #expect(panel.contains("switch p.questionKey(e, pasteboard: pasteboard) {"))
    #expect(panel.contains("if p.questionRun(k) == .close { s.closeQuestion() }"))
    #expect(panel.contains("over({ [weak s] in s?.question }, close: { [weak s] in s?.closeQuestion() }"))
    for direct in [".question?.key(", "p.key(", "p.press(", "p.perform(", "question?.press(", "question?.perform("] {
      #expect(!panel.contains(direct), "prawa powierzchnia woła \(direct) panelu Multiplayera wprost")
    }
    let wiring = try flat("Multiplayer/MultiplayerWiring.swift")
    #expect(wiring.contains("guard Flags.standard.multiplayer else { return } if RightSurfaceController.shared.showQuestion(id"),
            "klik w głowę osoby i w powiadomienie: karta po prawej tylko przy fladze")
    // Karta sterowania (Mac docelowy): ta sama droga klawiszy okna, własna trasa bez samego `↵` i powtórzeń.
    #expect(panel.contains("OwnControl.route(keyCode: e.keyCode, flags: RightKeyFlags(rawValue: e.modifierFlags.rawValue), isRepeat: e.isARepeat)"))
    #expect(panel.contains("control = OwnControlDriver(client: client, isOn: { OwnDraftStore.multiplayerOn() }, clock: clock)"))
    #expect(panel.contains("var liveActions: RightSurfaceLiveActions { RightSurfaceLiveActions.wired(store.liveDriver) }"))
    #expect(!panel.contains("p.onKey ="), "klawisze okna tylko przez wire")
    #expect(!panel.contains("isARepeat,"), "powtórzenie rozstrzyga tylko trasa")
    for route in ["own/preview", "own/send", "outbox/", ".preview(", ".send("] {
      #expect(!panel.contains(route), "prawa lista nie wysyła: \(route)")
    }
    let menus = try flat("Widget/WidgetMenus.swift")
    #expect(menus.contains("WidgetBandMenu.items(glauka: glaukaOn, multiplayer: OwnDraftStore.multiplayerOn(), ownMacs: right.surface.ownCount)"))
    #expect(!menus.contains("\"Your Macs\""), "tytuł tylko z WidgetBandMenu")
    // Wymiary i krycia z `SurfaceTokens`: krycie nieczynnej kropki i odstęp nazwa ↔ strzałka w wierszu adresata ten
    // sam co w wierszu tytułu, bez literałów obok tokenów.
    #expect(panel.contains("SurfaceTokens.unusableDotAlpha") && !panel.contains("0.45"))
    let ui = try flat("Widget/Surface/SurfaceUI.swift")
    #expect(ui.contains("var spacing: CGFloat = SurfaceTokens.nameGap"))
    // Jeden odstęp przed częścią poboczną tylko w liniach przyciętych `SurfaceYield.keyLine` (Multiplayer); karta
    // Glauki bez szkicu do innego Maca rysuje linię jak dawniej (pomiar pikseli: uprząż U5, kadr U5-09).
    #expect(ui.contains("var singleGap = false"))
    #expect(try flat("Widget/GlaukaLeftRows.swift").contains("SurfaceKeyLine(line: s.line, showsRight: s.showsRight, singleGap: yields, run: run)"))
    #expect(panel.contains("singleGap: true, run: actions.run"))
    #expect(try flat("Widget/RightSurfaceLiveView.swift").contains("SurfaceKeyLine(line: screen.keys, focused: focused, singleGap: true, run: actions.run)"))
    let conversation = try flat("Widget/GlaukaConversationSurface.swift")
    #expect(conversation.contains("Button { actions.list() } label: { HStack(spacing: SurfaceTokens.nameGap) {"))
    let model = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/MOCore/Widget/RightSurface.swift"), encoding: .utf8)
    #expect(!model.contains("client.preview") && !model.contains("client.send") && !model.contains("cancelOwn"))
  }

  // MARK: trasa klawiszy okna listy

  /// Kody klawiszy: ↵ (36), ↵ z klawiatury numerycznej (76), esc (53), strzałki z bitami `function` i `numericPad`;
  /// Caps Lock nie przeszkadza; z ⌘, ⌥, ⌃ albo ⇧ żaden klawisz nie jest listy; obce klawisze idą dalej.
  @Test func keyRouteFromKeyCodes() {
    typealias R = RightSurfaceRoute
    #expect(R.route(keyCode: 36, flags: [], isRepeat: false) == .key(.pick))
    #expect(R.route(keyCode: 76, flags: .numericPad, isRepeat: false) == .key(.pick))
    #expect(R.route(keyCode: 53, flags: [], isRepeat: false) == .key(.escape))
    #expect(R.route(keyCode: 36, flags: .capsLock, isRepeat: false) == .key(.pick))
    let arrows: [(UInt16, RightKey)] = [(126, .up), (125, .down), (123, .left), (124, .right)]
    for (code, k) in arrows {
      #expect(R.route(keyCode: code, flags: [.function, .numericPad], isRepeat: false) == .key(k))
      #expect(R.route(keyCode: code, flags: [.function, .numericPad], isRepeat: true) == .key(k), "strzałki z powtórzenia")
    }
    for m: RightKeyFlags in [.command, .option, .control, .shift, [.command, .shift]] {
      for code: UInt16 in [36, 76, 53, 123, 124, 125, 126] {
        #expect(R.route(keyCode: code, flags: m.union([.function, .numericPad]), isRepeat: false) == .pass, "\(code) z \(m.rawValue)")
      }
    }
    for code: UInt16 in [0, 48, 51, 49] { #expect(R.route(keyCode: code, flags: [], isRepeat: false) == .pass) }
  }

  /// Powtórzenie przytrzymanego `↵` i `esc` jest połykane bez akcji.
  @Test func keyRouteSwallowsRepeatOfPickAndEscape() {
    for code: UInt16 in [36, 76, 53] {
      #expect(RightSurfaceRoute.route(keyCode: code, flags: [], isRepeat: true) == .swallow)
    }
  }

  /// Bity `RightKeyFlags` to bity `NSEvent.ModifierFlags` (okno podaje surową wartość).
  @Test func keyFlagsMatchAppKit() {
    #if canImport(AppKit)
    #expect(RightKeyFlags.command.rawValue == NSEvent.ModifierFlags.command.rawValue)
    #expect(RightKeyFlags.option.rawValue == NSEvent.ModifierFlags.option.rawValue)
    #expect(RightKeyFlags.control.rawValue == NSEvent.ModifierFlags.control.rawValue)
    #expect(RightKeyFlags.shift.rawValue == NSEvent.ModifierFlags.shift.rawValue)
    #expect(RightKeyFlags.capsLock.rawValue == NSEvent.ModifierFlags.capsLock.rawValue)
    #expect(RightKeyFlags.function.rawValue == NSEvent.ModifierFlags.function.rawValue)
    #expect(RightKeyFlags.numericPad.rawValue == NSEvent.ModifierFlags.numericPad.rawValue)
    #endif
  }

  /// Przytrzymany Enter na liście: jeden wybór adresata. Przytrzymany esc przy szkicu: jeden powrót na lewo.
  @Test func heldEnterPicksOnceHeldEscapeReturnsOnce() {
    let r = Rig()
    r.driver.draft(OwnAddressee(peerId: mini, mac: "mini", sid: sid(1), agent: "Deploy"))
    r.driver.show(peerId: mini, focus: true)
    r.key(125, [.function, .numericPad])
    #expect(r.key(36))
    for _ in 0..<10 { #expect(r.key(36, repeat: true), "powtórzenie połknięte") }
    #expect(r.picked == [OwnAddressee(peerId: mini, mac: "mini", sid: sid(2), agent: "Scraper")])
    r.driver.show(peerId: mini, focus: true)
    r.key(53)
    for _ in 0..<10 { r.key(53, repeat: true) }
    #expect(r.backs == 1 && r.s.visible, "przy szkicu esc wraca raz, lista stoi")
    #expect(r.sendCalls.isEmpty)
  }

  /// `⌘↵` i `⇧↵` w oknie listy nie są listy: nic nie wybierają (zdarzenie idzie dalej).
  @Test func modifiedEnterNeverPicks() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    #expect(!r.key(36, .command) && !r.key(36, .shift) && !r.key(53, .option))
    #expect(r.picked.isEmpty && r.s.focused)
  }

  /// Klik w wiersz agenta to jeden gest: wybiera dokładnie ten wiersz. Klik w wiersz, do którego nie da się pisać
  /// (Codex), nie wybiera niczego, także agenta pod kursorem.
  @Test func clickOnRowPicksThatRow() {
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    r.driver.choose(sid(4))
    #expect(r.picked.isEmpty && r.s.cursor == sid(1) && r.s.focused)
    r.driver.choose(sid(3))
    #expect(r.picked == [OwnAddressee(peerId: mini, mac: "mini", sid: sid(3), agent: "Backup")])
    #expect(!r.s.focused && r.sendCalls.isEmpty)
  }

  /// Klik w pozycje linii klawiszy listy: ta sama akcja co klawisz.
  @Test func keyLineClicksMapToKeys() {
    #expect(RightSurfaceRoute.click(.init("↑↓", "agent")) == .down)
    #expect(RightSurfaceRoute.click(.init("←→", "Mac")) == .right)
    #expect(RightSurfaceRoute.click(.init("↵", "pick")) == .pick)
    #expect(RightSurfaceRoute.click(.init("esc", "back")) == .escape)
    #expect(RightSurfaceRoute.click(.init("⌘↵", "send as shown")) == nil)
    let r = Rig()
    r.driver.show(peerId: mini, focus: true)
    for k in r.s.keys?.left ?? [] where k.key == "↵" { RightSurfaceRoute.click(k).map(r.driver.press) }
    #expect(r.picked.map(\.sid) == [sid(1)])
  }

  // MARK: spięcie ze szkicem po lewej

  /// `↵ pick` przy szkicu z maską: nowy adresat dostaje ten sam tekst w pisaniu, bez maski i tokenu; druga zgoda nic
  /// nie wysyła przed jego własnym podglądem. Lewa powierzchnia dostaje klawiaturę.
  @Test func pickAtMaskSendsNothingBeforeNewPreview() {
    let p = Pair()
    p.maskedDraft()
    #expect(p.draft?.phase == .masked && p.previews == 1)
    p.rig.driver.show(peerId: mini, focus: true)
    p.rig.driver.keyWindow(true)
    p.rig.driver.point(sid(3))
    p.rig.key(36)
    #expect(p.draft?.addressee == backupOnMini && p.draft?.text == "Check commit 4f2a9c1e07b3d5a8.")
    #expect(p.draft?.phase == .editing && p.draft?.leavesLine == nil && p.lefts == 1)
    p.rig.driver.keyWindow(false)
    p.rig.now += 10_000
    p.own.sendAsShown(isRepeat: false)
    #expect(p.sends == 0 && p.previews == 1, "żadnej wysyłki ani podglądu z samego wyboru")
  }

  /// Ten sam adresat: szkic bez zmian (maska zostaje), nic nie idzie do usługi, wraca tylko klawiatura.
  @Test func pickSameAddresseeOnlyReturnsFocus() {
    let p = Pair()
    p.maskedDraft()
    let before = p.draft
    p.rig.driver.show(peerId: mini, focus: true)
    let calls = p.rig.t.calls.filter { $0.hasPrefix("POST") }
    p.rig.driver.choose(sid(1))
    #expect(p.draft == before && p.lefts == 1)
    #expect(p.rig.t.calls.filter { $0.hasPrefix("POST") } == calls)
  }

  /// Szkic z wysyłką w drodze: wybór innego agenta nie zmienia adresata (wynik wraca do swojego szkicu).
  @Test func pickWhileSendingKeepsAddressee() {
    let p = Pair()
    p.rig.t.held = ["POST own/send"]
    p.rig.t.replies["POST own/preview"] = p.rig.t.json(["ok": true, "preview": [
      "exact": ["to": mini, "sid": sid(1), "text": "Pull main."], "masked": ["hits": 0, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": NSNull(),
    ] as [String: Any]])
    p.own.open(deployOnMini, text: "Pull main.")
    p.own.enter(isRepeat: false)
    #expect(p.draft?.sending == true && p.sends == 1)
    p.rig.driver.show(peerId: mini, focus: true)
    p.rig.driver.choose(sid(3))
    #expect(p.draft?.addressee == deployOnMini && p.draft?.sending == true && p.sends == 1)
  }

  /// Odpowiedź Glauki z fokusem w wierszu pytania i szkicem do mini z maską pod spodem: lista po prawej bierze
  /// klawiaturę, `esc back`, potem okno listy traci klawiaturę. Szkic nie staje się widoczny, `⌘↵` nic nie wysyła.
  @Test func listRoundTripWithAskFocusKeepsDraftOutOfView() {
    let p = Pair()
    p.maskedDraft()
    p.own.focus(false)
    p.rig.driver.draft(deployOnMini)
    p.rig.driver.show(peerId: mini, focus: true)
    p.rig.driver.keyWindow(true)
    #expect(p.draft?.inView == false)
    p.rig.key(53)
    #expect(p.lefts == 1 && !p.rig.s.focused)
    p.rig.driver.keyWindow(false)
    #expect(p.draft?.inView == false)
    p.rig.now += 10_000
    p.own.sendAsShown(isRepeat: false)
    #expect(p.sends == 0)
  }

  /// Gesty, które wysyłają albo podnoszą zaufanie, wokół listy (jak `MPKeyRoute`): `↵ pick` tego samego adresata
  /// przy masce pokazanej dawno temu nie skraca przerwy przed drugą zgodą, bo maska jest pokazana na nowo z powrotem
  /// klawiatury; przytrzymany `↵` na liście wybiera raz; `⌘↵` z powtórzenia nic nie wysyła, nowe naciśnięcie po
  /// przerwie wysyła raz.
  @Test func trustGesturesAroundListCountFromReturn() {
    let p = Pair()
    p.maskedDraft()
    p.rig.now += 60_000
    p.rig.driver.draft(deployOnMini)
    p.rig.driver.show(peerId: mini, focus: true)
    p.rig.driver.keyWindow(true)
    #expect(p.rig.key(36))
    for _ in 0..<5 { #expect(p.rig.key(36, repeat: true)) }
    #expect(p.lefts == 1 && p.draft?.phase == .masked)
    p.rig.driver.keyWindow(false)
    #expect(p.draft?.maskShownAt == p.rig.now, "maska pokazana na nowo z powrotem klawiatury")
    p.own.sendAsShown(isRepeat: false)
    #expect(p.sends == 0, "zaraz po powrocie z listy druga zgoda nic nie wysyła")
    p.rig.now += MultiplayerQuestionPane.reconfirmPauseMs
    p.own.sendAsShown(isRepeat: true)
    #expect(p.sends == 0, "powtórzenie przytrzymanego ⌘↵ nic nie wysyła")
    p.own.sendAsShown(isRepeat: false)
    #expect(p.sends == 1)
  }

  /// Szkic z fokusem widoku: lista zabiera mu fokus na czas klawiatury i oddaje go z jej utratą, z maską pokazaną na
  /// nowo (przerwa przed drugą zgodą od tej chwili).
  @Test func listRoundTripReturnsViewFocus() {
    let p = Pair()
    p.maskedDraft()
    p.rig.driver.draft(deployOnMini)
    p.rig.driver.show(peerId: mini, focus: true)
    p.rig.driver.keyWindow(true)
    #expect(p.draft?.inView == false)
    p.rig.now += 5_000
    p.rig.key(53)
    p.rig.driver.keyWindow(false)
    #expect(p.draft?.inView == true && p.draft?.maskShownAt == p.rig.now)
    p.own.sendAsShown(isRepeat: false)
    #expect(p.sends == 0)
  }

  // MARK: szkic po prawej (postać Glauki wyłączona)

  /// Co stoi po prawej: szkic wygrywa z podglądem i listą przy szkicu, przegrywa z listą otwartą wprost, kartą
  /// sterowania i pytaniem; bez szkicu (`draft: false`) wszystko jak dotąd.
  @Test func draftOnTheRightIsOneThingAtATime() {
    let r = Rig()
    r.driver.draft(deployOnMini)
    let live = OwnLive(source: .line(1), addressee: deployOnMini, prompt: "")
    #expect(RightContent.pick(list: r.s, live: nil, draft: true) == .draft)
    #expect(RightContent.pick(list: r.s, live: live, draft: true) == .draft, "Send another: pisze się w szkicu")
    #expect(RightContent.pick(list: r.s, live: live, draft: false) == .live, "z postacią Glauki bez zmian")
    #expect(RightContent.pick(list: r.s, live: nil, control: true, draft: true) == .control)
    #expect(RightContent.pick(list: r.s, live: nil, question: true, draft: true) == .question)
    r.driver.show(peerId: mini, focus: true)
    #expect(RightContent.pick(list: r.s, live: nil, draft: true) == .list, "lista otwarta wprost (wybór innego agenta)")
  }

  /// Przyciski i zdania szkicu w każdym stanie: każda akcja ma przycisk ze słowem, bez legendy klawiszy.
  @Test func draftScreenHasAButtonForEveryAction() {
    func titles(_ d: OwnDraft) -> [String] { RightDraft.screen(d).buttons.map(\.title) }
    var d = OwnDraft(addressee: deployOnMini, reach: .idle)
    #expect(titles(d) == ["Send", "Cancel"] && RightDraft.screen(d).buttons[0].enabled == false, "pusty szkic: Send nieczynny")
    d.type("Pull main.")
    let s = RightDraft.screen(d)
    #expect(s.editable && s.buttons[0] == RightDraftButton("Send", .send, .primary))
    #expect(s.notes.map(\.text) == ["It is typed into Deploy on mini. No one there is asked."])
    let off = RightDraft.screen(OwnDraft(addressee: deployOnMini, text: "x", reach: .ownOff))
    #expect(off.notes.map(\.text).contains(RightSurface.ownOffHelp("mini")) && off.buttons.map(\.title) == ["Other agents", "Cancel"])
    for screen in [s, off] {
      for b in screen.buttons {
        #expect(!b.title.contains("↵") && !b.title.contains("⌘") && !b.title.contains("esc"), "\(b.title)")
      }
    }
  }

  /// Send przy czystym podglądzie: dokładnie jedno `own/preview` i jedno `own/send`. Drugi klik w czasie wysyłki nic.
  @Test func draftSendIsOnePreviewAndOneSend() {
    let p = Pair()
    p.rig.t.replies["POST own/preview"] = p.rig.t.json(["ok": true, "preview": [
      "exact": ["to": mini, "sid": sid(1), "text": "Pull main."], "masked": ["hits": 0, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": NSNull()] as [String: Any]])
    p.rig.t.held = ["POST own/send"]
    p.own.open(deployOnMini, text: "Pull main.")
    RightDraft.press(.send, p.own)
    RightDraft.press(.send, p.own)
    #expect(p.previews == 1 && p.sends == 1)
    #expect(RightDraft.route(keyCode: 36, flags: [], isRepeat: false, phase: p.draft?.phase ?? .editing, composing: false) == .swallow,
            "Enter w czasie wysyłki nic")
  }

  /// Maska: Enter sam nic nie wysyła (trasa okna połyka go, a `send` przy masce nie działa), Send as shown dopiero po
  /// przerwie i nowym kliknięciem; Edit wraca do pisania; Cancel i `esc` zamykają bez wysyłki.
  @Test func draftMaskGateAndCancel() {
    let p = Pair()
    p.maskedDraft()
    #expect(p.draft?.phase == .masked && p.previews == 1 && p.sends == 0)
    let m = RightDraft.screen(p.draft!)
    #expect(m.buttons.map(\.title) == ["Send as shown", "Edit", "Cancel"] && m.leaves == "Check commit [redacted:hex].")
    #expect(!m.editable && m.pieces.contains { $0.marked })
    #expect(RightDraft.route(keyCode: 36, flags: [], isRepeat: false, phase: .masked, composing: false) == .swallow)
    RightDraft.press(.send, p.own)
    #expect(p.sends == 0 && p.previews == 1, "zmieniony przez maskę tekst nie wychodzi samym Enterem")
    RightDraft.press(.sendAsShown, p.own)
    #expect(p.sends == 0, "zaraz po pokazaniu maski nic")
    p.rig.now += MultiplayerQuestionPane.reconfirmPauseMs
    RightDraft.press(.sendAsShown, p.own, isRepeat: true)
    #expect(p.sends == 0, "powtórzenie klawisza nic")
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: false, phase: .masked, composing: false) == .act(.sendAsShown))
    RightDraft.press(.escape, p.own)
    #expect(p.draft?.phase == .editing && p.draft?.text == "Check commit 4f2a9c1e07b3d5a8.", "Edit: z powrotem do pisania")
    RightDraft.press(.cancel, p.own)
    #expect(p.draft == nil && p.sends == 0)
    // Cancel prosto z maski i `esc` dwa razy: to samo, bez wysyłki.
    let q = Pair()
    q.maskedDraft()
    RightDraft.press(.cancel, q.own)
    #expect(q.draft == nil && q.sends == 0)
    let e = Pair()
    e.own.open(deployOnMini, text: "Pull main.")
    #expect(RightDraft.route(keyCode: 53, flags: [], isRepeat: false, phase: .editing, composing: false) == .act(.escape))
    #expect(RightDraft.route(keyCode: 53, flags: [], isRepeat: true, phase: .editing, composing: false) == .swallow)
    RightDraft.press(.escape, e.own)
    #expect(e.draft == nil && e.previews == 0 && e.sends == 0)
  }

  /// Trasa klawiszy okna przy szkicu: sam Enter nie wysyła w żadnym stanie (połknięty), ⌘Enter to Send w pisaniu
  /// i druga zgoda przy masce, składanie znaków i inne klawisze idą do pola.
  @Test func draftKeyRoute() {
    for phase in [OwnDraftPhase.editing, .couldNotSend, .checking, .masked, .blocked] {
      for code: UInt16 in [36, 76] {
        #expect(RightDraft.route(keyCode: code, flags: [], isRepeat: false, phase: phase, composing: false) == .swallow,
                "sam Enter nic nie wysyła: \(phase)")
      }
    }
    #expect(RightDraft.route(keyCode: 76, flags: [.function], isRepeat: false, phase: .couldNotSend, composing: false) == .swallow)
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: false, phase: .editing, composing: false) == .act(.send))
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: false, phase: .couldNotSend, composing: false) == .act(.send))
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: true, phase: .editing, composing: false) == .swallow)
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: false, phase: .checking, composing: false) == .swallow)
    #expect(RightDraft.route(keyCode: 36, flags: [], isRepeat: true, phase: .editing, composing: false) == .swallow)
    #expect(RightDraft.route(keyCode: 36, flags: [], isRepeat: false, phase: .editing, composing: true) == .pass)
    #expect(RightDraft.route(keyCode: 36, flags: [.option], isRepeat: false, phase: .editing, composing: false) == .pass)
    #expect(RightDraft.route(keyCode: 36, flags: [.command], isRepeat: true, phase: .masked, composing: false) == .swallow)
    #expect(RightDraft.route(keyCode: 49, flags: [], isRepeat: false, phase: .masked, composing: false) == .pass, "spacja do pola")
    #expect(RightDraft.route(keyCode: 0, flags: [], isRepeat: false, phase: .editing, composing: false) == .pass)
  }
}
