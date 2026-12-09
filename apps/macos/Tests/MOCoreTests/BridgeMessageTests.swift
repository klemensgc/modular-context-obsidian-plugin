// Most strona ↔ host (D1 v2 §7.7, §9.2, D1-25, D1-42; D3 v2 §3.5, §14.2; K0-29a, K0-29c, K0-31b; WP2-08 + WP2-23 +
// WP2-24): `{kb}` tylko z modułu, tuż po dotyku i przy transporcie z klawiaturą; pochodzenie i główna ramka dla każdej
// wiadomości; `{task:"handoff"}` w obu wariantach tylko z modułu po geście; przypadki D1 (`voice`, `shot`, `project`,
// `perm`) z walidacją pól; gest `GESTURE_WINDOW_MS` = 2500 ms ze wstrzykniętym zegarem (2499 → przyjęte, 2501 →
// `no-gesture`) w tym samym widoku; zaufany demon dla czterech akcji K0-31b (`voice:start`, `shot:capture`,
// `project:pick`, `task:handoff`); `{shot:"discard"|"used"}` tylko od widoku-autora (po `handoff` autorem jest okno
// Maca); odpowiedzi odmów i wywołania strony jako literał JS (JavaScriptCore); `decide` jako jedyna reguła hosta (nakładka
// `evaluate` usunięta w WP2-24); „moduł odłączony” na migawkach koordynatora (K0-29c). Ciała wiadomości jako wynik
// `JSONSerialization` — jak `WKScriptMessage.body`.
import Foundation
import JavaScriptCore
import MOCore
import Testing

private func ctx(_ s: BoardSurface = .module, touch ms: Double = 100, main: Bool = true, board: Bool = true,
                 keyboard: Bool = true, window wms: Double = 100, trusted: Bool = true) -> BridgeContext {
  BridgeContext(surface: s, isMainFrame: main, fromBoardOrigin: board, msSinceModuleTouch: ms, moduleKeyboard: keyboard,
                msSinceWindowGesture: wms, trustedDaemon: trusted)
}

/// Ciało jak z WebKit: obiekt JSON → `[String: Any]` z `NSNumber`/`NSString`/`NSNull`.
func js(_ json: String) -> Any {
  try! JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
}

/// Zegar testowy (ms) do wstrzyknięcia.
final class TestClock: @unchecked Sendable {
  var t: Double
  init(_ t: Double = 1_000_000) { self.t = t }
  var now: @Sendable () -> Double { { self.t } }
}

/// Wykonuje skrypt hosta (`HostScript.call`) w czystym JavaScriptCore z atrapą funkcji strony; zwraca argument wywołania
/// po `JSON.stringify` → `JSONSerialization` (nil = brak wywołania albo wyjątek).
func pageArgument(_ script: String?, function f: String) -> [String: Any]? {
  guard let script = script, let c = JSContext() else { return nil }
  c.evaluateScript("var window = {}; window.\(f) = function (e) { window.__got = JSON.stringify(e); };")
  c.evaluateScript(script)
  guard c.exception == nil, let s = c.evaluateScript("window.__got === undefined ? '' : window.__got")?.toString(), !s.isEmpty,
        let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return nil }
  return o
}

/// Plik z repo `core` (szukane w górę od tego pliku — działa w głównym drzewie i w worktree `ekranik/.wt/<x>`).
func coreFile(_ rel: String) -> String? {
  var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  for _ in 0..<8 {
    let f = dir.appendingPathComponent("core").appendingPathComponent(rel)
    if let s = try? String(contentsOf: f, encoding: .utf8) { return s }
    dir.deleteLastPathComponent()
  }
  return nil
}

private let draftJSON = #"{"task":"handoff","rid":"r0a1b2c3","text":"Zrób raport","projectId":"p_3f9a1c2b","mode":"plan"}"#
private let voiceStartJSON = #"{"voice":"start","rid":"abcdefgh12345678","which":"task","lang":"pl-PL","context":["Raport"]}"#
private let shotCaptureJSON = #"{"shot":"capture","rid":"abcdefgh12345678"}"#
private let shotName = "20261026-101500-a1b2c3"

private func msg(_ json: String) -> BridgeMessage {
  guard case let .message(m) = BridgeMessage.parse(js(json)) else { fatalError("nie przeszło: \(json)") }
  return m
}

@Suite struct BridgeMessageTests {
  // MARK: {kb}

  @Test func kbTylkoZModulu() {
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(.module)) == .accept(.keyboard(true)))
    #expect(BridgeRules.decide(js(#"{"kb":false}"#), context: ctx(.module)) == .accept(.keyboard(false)))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(.window)) == .refuse(.keyboard(true), .surface))
    #expect(BridgeRules.decide(js(#"{"kb":false}"#), context: ctx(.window)) == .refuse(.keyboard(false), .surface))
  }

  @Test func kbTrueTylkoTuzPoDotykuModulu() {
    #expect(GESTURE_WINDOW_MS == 2500)
    #expect(BridgeRules.gestureWindowMs == GESTURE_WINDOW_MS)
    #expect(BridgeRules.moduleTouchWindowMs == GESTURE_WINDOW_MS)       // dawny strażnik main.swift:448 = ta sama stała
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: 0)) == .accept(.keyboard(true)))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: 2499)) == .accept(.keyboard(true)))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: 2500)) == .refuse(.keyboard(true), .noTouch))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: 1e12)) == .refuse(.keyboard(true), .noTouch))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: -1)) == .refuse(.keyboard(true), .noTouch))
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(touch: .nan)) == .refuse(.keyboard(true), .noTouch))
    // Oddanie klawiatury nie wymaga dotyku (pole straciło fokus po dowolnym czasie).
    #expect(BridgeRules.decide(js(#"{"kb":false}"#), context: ctx(touch: 1e12)) == .accept(.keyboard(false)))
  }

  @Test func kbPrzyDirectUSBBezKlawiatury() {
    // K0-29a: przy DirectUSB moduł nie ma klawiatury Maca; oddanie dalej wolno.
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(keyboard: false)) == .refuse(.keyboard(true), .noKeyboard))
    #expect(BridgeRules.decide(js(#"{"kb":false}"#), context: ctx(keyboard: false)) == .accept(.keyboard(false)))
  }

  @Test func kbScisleWartoscLogiczna() {
    #expect(BridgeMessage.parse(js(#"{"kb":1}"#)) == .invalid(.kb, .badType))
    #expect(BridgeMessage.parse(js(#"{"kb":0}"#)) == .invalid(.kb, .badType))
    #expect(BridgeMessage.parse(js(#"{"kb":"true"}"#)) == .invalid(.kb, .badType))
    #expect(BridgeMessage.parse(js(#"{"kb":null}"#)) == .invalid(.kb, .badType))
    #expect(BridgeMessage.parse(["kb": NSNumber(value: 1)]) == .invalid(.kb, .badType))
    #expect(BridgeMessage.parse(["kb": NSNumber(value: true)]) == .message(.keyboard(true)))
    #expect(BridgeMessage.parse(["kb": false]) == .message(.keyboard(false)))
    // Dodatkowe pola w znanej wiadomości są pomijane.
    #expect(BridgeMessage.parse(js(#"{"kb":true,"x":"y"}"#)) == .message(.keyboard(true)))
  }

  // MARK: pochodzenie i ramka

  @Test func obcePochodzenieIRamkaPodrzednaOdrzucone() {
    let bodies = [#"{"kb":true}"#, draftJSON, voiceStartJSON, #"{"voice":"stop","rid":"abcdefgh"}"#, shotCaptureJSON,
                  #"{"shot":"discard","name":"\#(shotName)"}"#, #"{"project":"pick","rid":"abcdefgh"}"#,
                  #"{"perm":"open","what":"mic"}"#, #"{"voice":"start"}"#, #"{"zzz":1}"#]
    for b in bodies {
      for d in [BridgeRules.decide(js(b), context: ctx(main: false)), BridgeRules.decide(js(b), context: ctx(.window, main: false))] {
        #expect(d.isReject(.frame), "\(b)")
        #expect(d.refusalScript == nil)                                  // obcym ramkom host nie odpowiada
      }
      let o = BridgeRules.decide(js(b), context: ctx(board: false))
      #expect(o.isReject(.origin), "\(b)")
      #expect(o.refusalScript == nil)
    }
    // Ramka przed pochodzeniem; klucz w werdykcie tylko ze stałego zbioru.
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(main: false, board: false)) == .reject(.kb, .frame))
    #expect(BridgeRules.decide(js(#"{"tajne pole":1}"#), context: ctx(board: false)) == .reject(.unknown, .origin))
  }

  // MARK: treść

  @Test func trescNieObiektNieznanaAlboDwuznaczna() {
    #expect(BridgeMessage.parse("kb") == .invalid(.unknown, .notObject))
    #expect(BridgeMessage.parse(js("[1,2]")) == .invalid(.unknown, .notObject))
    #expect(BridgeMessage.parse(js("42")) == .invalid(.unknown, .notObject))
    #expect(BridgeMessage.parse(js("{}")) == .invalid(.unknown, .unknownKey))
    #expect(BridgeMessage.parse(js(#"{"mac":"edit","id":"x"}"#)) == .invalid(.unknown, .unknownKey))
    #expect(BridgeMessage.parse(js(#"{"kb":true,"task":"handoff"}"#)) == .invalid(.kb, .ambiguous))
    #expect(BridgeMessage.parse(js(#"{"voice":"start","shot":"capture"}"#)) == .invalid(.voice, .ambiguous))
    #expect(BridgeMessage.parse(js(#"{"project":"pick","perm":"open"}"#)) == .invalid(.project, .ambiguous))
  }

  // MARK: {voice} (D1 §7.7)

  @Test func voiceStartPelny() {
    let want = VoiceStart(rid: "abcdefgh12345678", which: .task, lang: .plPL, context: ["Raport"])
    #expect(BridgeMessage.parse(js(voiceStartJSON)) == .message(.voice(.start(want))))
    for w in VoiceTarget.allCases {
      for l in VoiceLocale.allCases {
        let b = #"{"voice":"start","rid":"abcdefgh","which":"\#(w.rawValue)","lang":"\#(l.rawValue)"}"#
        #expect(BridgeMessage.parse(js(b)) == .message(.voice(.start(VoiceStart(rid: "abcdefgh", which: w, lang: l, context: [])))))
      }
    }
    #expect(VoiceTarget.allCases.map(\.rawValue) == ["task", "chat", "pet", "ask"])
    #expect(VoiceLocale.allCases.map(\.rawValue) == ["pl-PL", "en-US"])
    // Brak `context` i `null` → pusty słownik.
    #expect(BridgeMessage.parse(js(#"{"voice":"start","rid":"abcdefgh","which":"chat","lang":"en-US","context":null}"#))
      == .message(.voice(.start(VoiceStart(rid: "abcdefgh", which: .chat, lang: .enUS, context: [])))))
  }

  @Test func voiceStartZlePola() {
    func with(_ patch: [String: Any?]) -> [String: Any] {
      var o = js(voiceStartJSON) as! [String: Any]
      for (k, v) in patch { o[k] = v }
      return o
    }
    for p: [String: Any?] in [["rid": "abc"], ["rid": "ABCDEFGH"], ["rid": "abcdefgh\n"], ["rid": 12345678], ["rid": nil],
                              ["which": "launcher"], ["which": "Task"], ["which": nil], ["which": 1],
                              ["lang": "pl"], ["lang": "de-DE"], ["lang": "pl_PL"], ["lang": nil]] {
      #expect(BridgeMessage.parse(with(p)) == .invalid(.voice, .badField), "\(p)")
    }
    #expect(BridgeMessage.parse(with(["context": "Raport"])) == .invalid(.voice, .badType))
    #expect(BridgeMessage.parse(with(["context": ["a": 1]])) == .invalid(.voice, .badType))
    #expect(BridgeMessage.parse(js(#"{"voice":true,"rid":"abcdefgh"}"#)) == .invalid(.voice, .badType))
    #expect(BridgeMessage.parse(js(#"{"voice":"record","rid":"abcdefgh"}"#)) == .invalid(.voice, .unsupported))
  }

  @Test func voiceStopICancel() {
    #expect(BridgeMessage.parse(js(#"{"voice":"stop","rid":"abcdefgh"}"#)) == .message(.voice(.stop(rid: "abcdefgh"))))
    #expect(BridgeMessage.parse(js(#"{"voice":"cancel","rid":"abcdefgh"}"#)) == .message(.voice(.cancel(rid: "abcdefgh"))))
    #expect(BridgeMessage.parse(js(#"{"voice":"stop"}"#)) == .invalid(.voice, .badField))
    #expect(BridgeMessage.parse(js(#"{"voice":"cancel","rid":"zz"}"#)) == .invalid(.voice, .badField))
    #expect(msg(#"{"voice":"stop","rid":"abcdefgh"}"#).rid == "abcdefgh")
    // Stop i cancel bez gestu i bez zaufanego demona (właściciela nagrania sprawdza VoiceSession).
    for b in [#"{"voice":"stop","rid":"abcdefgh"}"#, #"{"voice":"cancel","rid":"abcdefgh"}"#] {
      for s in BoardSurface.allCases {
        #expect(BridgeRules.decide(js(b), context: ctx(s, touch: .infinity, window: .infinity, trusted: false)).isAccept)
      }
    }
  }

  @Test func contextPrzycietyJakStrona() {
    func start(_ context: Any) -> [String] {
      guard case let .message(.voice(.start(s))) = BridgeMessage.parse(
        ["voice": "start", "rid": "abcdefgh", "which": "task", "lang": "pl-PL", "context": context]) else { return ["<odrzucone>"] }
      return s.context
    }
    // Białe znaki zwinięte, brzegi obcięte, puste i powtórzenia pominięte, nie-napisy pominięte (jak voiceContext()).
    #expect(start(["  Raport \n kwartalny ", "", "   ", "Raport kwartalny", 7, NSNull(), "Zośka\tW."] as [Any]) == ["Raport kwartalny", "Zośka W."])
    // ≤64 jednostki UTF-16, bez rozcinania pary zastępczej (strona: .slice(0, 64)).
    #expect(start([String(repeating: "a", count: 80)]) == [String(repeating: "a", count: 64)])
    #expect(start([String(repeating: "a", count: 63) + "😀b"]) == [String(repeating: "a", count: 63)])
    #expect(start([String(repeating: "a", count: 62) + "😀b"]) == [String(repeating: "a", count: 62) + "😀"])
    // Obcięcie do 64 i ponowne obcięcie brzegu (spacja na granicy znika).
    #expect(start([String(repeating: "a", count: 63) + " b"]) == [String(repeating: "a", count: 63)])
    // ≤100 haseł.
    let many = (0..<150).map { "hasło \($0)" }
    #expect(start(many) == Array(many.prefix(100)))
    #expect(VoiceLogic.contextMaxItems == 100 && VoiceLogic.contextMaxUnits == 64)
  }

  // MARK: {shot} (D1 §4, D1-42)

  @Test func shotWiadomosci() {
    #expect(BridgeMessage.parse(js(shotCaptureJSON)) == .message(.shot(.capture(rid: "abcdefgh12345678"))))
    // Nazwę zrzutu nadaje host, nigdy strona: `name` w capture jest pomijane.
    #expect(BridgeMessage.parse(js(#"{"shot":"capture","rid":"abcdefgh","name":"../../etc/passwd"}"#)) == .message(.shot(.capture(rid: "abcdefgh"))))
    #expect(BridgeMessage.parse(js(#"{"shot":"discard","name":"\#(shotName)"}"#)) == .message(.shot(.discard(name: shotName))))
    #expect(BridgeMessage.parse(js(#"{"shot":"used","name":"\#(shotName)"}"#)) == .message(.shot(.used(name: shotName))))
    for bad in ["\(shotName).png", "../\(shotName)", "20261026-101500-A1B2C3", "", "x"] {
      #expect(BridgeMessage.parse(["shot": "discard", "name": bad]) == .invalid(.shot, .badField), "\(bad)")
      #expect(BridgeMessage.parse(["shot": "used", "name": bad]) == .invalid(.shot, .badField), "\(bad)")
    }
    #expect(BridgeMessage.parse(js(#"{"shot":"discard","name":7}"#)) == .invalid(.shot, .badField))
    #expect(BridgeMessage.parse(js(#"{"shot":"capture"}"#)) == .invalid(.shot, .badField))
    #expect(BridgeMessage.parse(js(#"{"shot":"delete","name":"\#(shotName)"}"#)) == .invalid(.shot, .unsupported))
    #expect(BridgeMessage.parse(js(#"{"shot":false}"#)) == .invalid(.shot, .badType))
    #expect(msg(shotCaptureJSON).rid == "abcdefgh12345678")
    #expect(msg(#"{"shot":"used","name":"\#(shotName)"}"#).rid == nil)
  }

  /// Akceptacja WP2-23: `{shot:"discard"}` od innego widoku → odrzucenie; po `handoff` autorem jest okno Maca (D3 §14.2).
  @Test func shotDiscardIUsedTylkoOdAutora() {
    var ledger = ShotLedger()
    let registered = ledger.register(shotName, author: .module, at: 0)
    #expect(registered)
    let discard = js(#"{"shot":"discard","name":"\#(shotName)"}"#), used = js(#"{"shot":"used","name":"\#(shotName)"}"#)
    let author = { (n: String) in ledger.author(of: n) }
    #expect(BridgeRules.decide(discard, context: ctx(.window), shotAuthor: author) == .refuse(.shot(.discard(name: shotName)), .notAuthor))
    #expect(BridgeRules.decide(used, context: ctx(.window), shotAuthor: author) == .refuse(.shot(.used(name: shotName)), .notAuthor))
    #expect(BridgeRules.decide(discard, context: ctx(.module), shotAuthor: author) == .accept(.shot(.discard(name: shotName))))
    #expect(BridgeRules.decide(used, context: ctx(.module), shotAuthor: author) == .accept(.shot(.used(name: shotName))))
    // Bez gestu i bez zaufanego demona — to nie są nowe uprawnienia, tylko sprzątanie własnego zrzutu.
    #expect(BridgeRules.decide(discard, context: ctx(.module, touch: .infinity, trusted: false), shotAuthor: author).isAccept)
    // Zrzut nieznany hostowi i domyślny brak autorów → odmowa.
    #expect(BridgeRules.decide(js(#"{"shot":"discard","name":"20261026-101501-zzzzzz"}"#), context: ctx(.module), shotAuthor: author).isRefuse(.notAuthor))
    #expect(BridgeRules.decide(discard, context: ctx(.module)).isRefuse(.notAuthor))
    // „Popraw na Macu” przenosi autora na okno.
    let handed = ledger.handoff(shotName)
    #expect(handed)
    let after = { (n: String) in ledger.author(of: n) }
    #expect(BridgeRules.decide(discard, context: ctx(.module), shotAuthor: after).isRefuse(.notAuthor))
    #expect(BridgeRules.decide(discard, context: ctx(.window), shotAuthor: after) == .accept(.shot(.discard(name: shotName))))
    // Odmowa autora nie ma odpowiedzi do strony (discard/used nie mają rid).
    #expect(BridgeRules.decide(discard, context: ctx(.module), shotAuthor: after).refusalScript == nil)
  }

  // MARK: {project}, {perm}

  @Test func projectIPerm() {
    #expect(BridgeMessage.parse(js(#"{"project":"pick","rid":"abcdefgh"}"#)) == .message(.project(.pick(rid: "abcdefgh"))))
    #expect(BridgeMessage.parse(js(#"{"project":"pick"}"#)) == .invalid(.project, .badField))
    #expect(BridgeMessage.parse(js(#"{"project":"add","rid":"abcdefgh"}"#)) == .invalid(.project, .unsupported))
    #expect(BridgeMessage.parse(js(#"{"project":1}"#)) == .invalid(.project, .badType))
    for p in PermissionPane.allCases {
      #expect(BridgeMessage.parse(js(#"{"perm":"open","what":"\#(p.rawValue)"}"#)) == .message(.perm(p)))
    }
    #expect(PermissionPane.allCases.map(\.rawValue) == ["mic", "speech", "screen"])
    #expect(BridgeMessage.parse(js(#"{"perm":"open","what":"accessibility"}"#)) == .invalid(.perm, .badField))
    #expect(BridgeMessage.parse(js(#"{"perm":"open"}"#)) == .invalid(.perm, .badField))
    #expect(BridgeMessage.parse(js(#"{"perm":"grant","what":"mic"}"#)) == .invalid(.perm, .unsupported))
    #expect(BridgeMessage.parse(js(#"{"perm":null}"#)) == .invalid(.perm, .badType))
    // `{perm}` bez gestu (D1 §7.7), z obu widoków.
    for s in BoardSurface.allCases {
      #expect(BridgeRules.decide(js(#"{"perm":"open","what":"screen"}"#), context: ctx(s, touch: .infinity, window: .infinity, trusted: false)) == .accept(.perm(.screen)))
    }
    #expect(msg(#"{"perm":"open","what":"mic"}"#).rid == nil)
  }

  // MARK: gest GESTURE_WINDOW_MS ze wstrzykniętym zegarem (D1-25, D1 §9.2)

  /// Akceptacja WP2-23: gest poza 2500 ms → `no-gesture`.
  @Test func gestZWstrzyknietymZegarem() throws {
    let clock = TestClock()
    var g = BridgeGestures(clock: clock.now)
    #expect(g.msSince(.window) == .infinity && !g.isFresh(.module))
    g.record(.window)
    func at(_ dt: Double, _ s: BoardSurface, _ body: String) -> BridgeDecision {
      clock.t = 1_000_000 + dt
      return BridgeRules.decide(js(body), context: BridgeContext(surface: s, isMainFrame: true, fromBoardOrigin: true,
                                                                  gestures: g, moduleKeyboard: true, trustedDaemon: true))
    }
    let pick = #"{"project":"pick","rid":"abcdefgh"}"#
    for body in [voiceStartJSON, shotCaptureJSON, pick] {
      #expect(at(0, .window, body).isAccept, "\(body)")
      #expect(at(2499, .window, body).isAccept, "\(body)")
      #expect(at(2501, .window, body).isRefuse(.noGesture), "\(body)")
      #expect(at(60_000, .window, body).isRefuse(.noGesture), "\(body)")
      // „W tym samym widoku”: gest w oknie nie otwiera wiadomości modułu.
      #expect(at(10, .module, body).isRefuse(.noGesture), "\(body)")
    }
    // Moduł: dotyk HID w chwili t (Touch.lastAt) — ta sama stała dla handoff i {kb}.
    g.record(.module, at: 1_000_000)
    #expect(at(2499, .module, draftJSON).isAccept)
    #expect(at(2501, .module, draftJSON).isRefuse(.noGesture))
    #expect(at(2499, .module, #"{"kb":true}"#) == .accept(.keyboard(true)))
    #expect(at(2501, .module, #"{"kb":true}"#).isRefuse(.noTouch))
    // Zegar cofnięty (gest „z przyszłości”) → poza oknem.
    clock.t = 999_000
    #expect(!g.isFresh(.module) && g.msSince(.module) < 0)
    #expect(!BridgeRules.withinGesture(-1) && !BridgeRules.withinGesture(.nan) && BridgeRules.withinGesture(0)
            && !BridgeRules.withinGesture(2500))
  }

  /// K0-31b: zaufany demon (D1-25/R7) wymagany dla czterech akcji — `voice:start`, `shot:capture`, `project:pick`
  /// (obie powierzchnie) i `task:handoff` (moduł, oba warianty); reszta bez niego.
  @Test func zaufanyDemonDlaCzterechAkcjiK0_31b() {
    let pick = #"{"project":"pick","rid":"abcdefgh"}"#
    let routine = #"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"routine","id":"rt_0123456789ab"}}"#
    for body in [voiceStartJSON, shotCaptureJSON, pick] {
      for s in BoardSurface.allCases {
        #expect(BridgeRules.decide(js(body), context: ctx(s, trusted: false)).isRefuse(.untrustedServer), "\(body) \(s)")
        #expect(BridgeRules.decide(js(body), context: ctx(s, trusted: true)).isAccept, "\(body) \(s)")
      }
    }
    for body in [draftJSON, routine] {
      #expect(BridgeRules.decide(js(body), context: ctx(.module, trusted: false)).isRefuse(.untrustedServer), "\(body)")
      #expect(BridgeRules.decide(js(body), context: ctx(.module, trusted: true)).isAccept, "\(body)")
      // Powierzchnia i gest przed zaufaniem: `handoff` z okna → `surface`, bez gestu → `no-gesture` (nie `no-touch`).
      #expect(BridgeRules.decide(js(body), context: ctx(.window, trusted: false)).isRefuse(.surface), "\(body)")
      #expect(BridgeRules.decide(js(body), context: ctx(.module, touch: 2500, trusted: false)).isRefuse(.noGesture), "\(body)")
    }
    // Gest sprawdzany przed zaufaniem (bez gestu host nie sprawdza portu ponownie).
    for body in [voiceStartJSON, shotCaptureJSON, pick] {
      #expect(BridgeRules.decide(js(body), context: ctx(.window, window: 9_999, trusted: false)).isRefuse(.noGesture), "\(body)")
    }
    // Bez zaufania i bez gestu: stop/cancel (muszą zawsze działać), perm, kb, sprzątanie własnego zrzutu.
    var ledger = ShotLedger()
    _ = ledger.register(shotName, author: .module, at: 0)
    let author = { (n: String) in ledger.author(of: n) }
    for body in [#"{"voice":"stop","rid":"abcdefgh"}"#, #"{"voice":"cancel","rid":"abcdefgh"}"#, #"{"perm":"open","what":"mic"}"#,
                 #"{"kb":false}"#, #"{"shot":"discard","name":"\#(shotName)"}"#, #"{"shot":"used","name":"\#(shotName)"}"#] {
      #expect(BridgeRules.decide(js(body), context: ctx(.module, touch: .infinity, trusted: false), shotAuthor: author).isAccept, "\(body)")
    }
    // Dokładnie cztery akcje potrzebują zaufanego demona (host po `untrusted-server` sprawdza port od razu).
    let all = [voiceStartJSON, #"{"voice":"stop","rid":"abcdefgh"}"#, #"{"voice":"cancel","rid":"abcdefgh"}"#, shotCaptureJSON,
               #"{"shot":"discard","name":"\#(shotName)"}"#, #"{"shot":"used","name":"\#(shotName)"}"#, pick,
               #"{"perm":"open","what":"screen"}"#, #"{"kb":true}"#, draftJSON, routine]
    #expect(all.map { BridgeRules.needsTrustedDaemon(msg($0)) }
            == [true, false, false, true, false, false, true, false, false, true, true])
  }

  /// `decide` jest jedyną regułą hosta (WP2-24 usunął nakładkę `evaluate`/`BridgeVerdict`): każda poprawna wiadomość
  /// D1 przy geście, zaufaniu i autorze jest przyjęta jako ten sam przypadek, który zwraca `parse`.
  @Test func decidePrzyjmujeWszystkiePrzypadkiD1() {
    var ledger = ShotLedger()
    _ = ledger.register(shotName, author: .window, at: 0)
    let author = { (n: String) in ledger.author(of: n) }
    let window = [voiceStartJSON, #"{"voice":"stop","rid":"abcdefgh"}"#, #"{"voice":"cancel","rid":"abcdefgh"}"#, shotCaptureJSON,
                  #"{"shot":"discard","name":"\#(shotName)"}"#, #"{"shot":"used","name":"\#(shotName)"}"#,
                  #"{"project":"pick","rid":"abcdefgh"}"#, #"{"perm":"open","what":"speech"}"#]
    for b in window {
      #expect(BridgeRules.decide(js(b), context: ctx(.window), shotAuthor: author) == .accept(msg(b)), "\(b)")
    }
    let module = [draftJSON, #"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"proposal","id":"rp_0123456789ab"}}"#,
                  #"{"kb":true}"#, #"{"kb":false}"#]
    for b in module {
      #expect(BridgeRules.decide(js(b), context: ctx(.module)) == .accept(msg(b)), "\(b)")
    }
    // Ramka, pochodzenie i zła treść — odrzucenie bez odpowiedzi, z linią logu.
    #expect(BridgeRules.decide(js(voiceStartJSON), context: ctx(main: false)) == .reject(.voice, .frame))
    #expect(BridgeRules.decide(js(voiceStartJSON), context: ctx(board: false)) == .reject(.voice, .origin))
    #expect(BridgeRules.decide(js(#"{"voice":"start"}"#), context: ctx()).logLine == "bridge.reject:voice bad-field")
    #expect(BridgeRules.decide(js(#"{"voice":"start"}"#), context: ctx()).refusalScript == nil)
  }

  // MARK: odpowiedzi odmów (D1 §11: no-gesture / untrusted-server — strona kończy oczekiwanie bez komunikatu)

  @Test func odpowiedzOdmowyDoWidoku() throws {
    let v = BridgeRules.decide(js(voiceStartJSON), context: ctx(.window, window: 5_000))
    let ve = try #require(pageArgument(v.refusalScript, function: "__moVoice"))
    #expect(ve["rid"] as? String == "abcdefgh12345678" && ve["which"] as? String == "task")
    #expect(ve["state"] as? String == "error" && ve["error"] as? String == "no-gesture")
    #expect(VoiceHostEvent.parse(ve) == VoiceHostEvent(rid: "abcdefgh12345678", which: .task, event: .error(.noGesture)))

    let s = BridgeRules.decide(js(shotCaptureJSON), context: ctx(.module, trusted: false))
    let se = try #require(pageArgument(s.refusalScript, function: "__moShot"))
    #expect(se["rid"] as? String == "abcdefgh12345678" && se["ok"] as? Bool == false && se["error"] as? String == "untrusted-server")

    let p = BridgeRules.decide(js(#"{"project":"pick","rid":"abcdefgh"}"#), context: ctx(.window, window: .infinity))
    let pe = try #require(pageArgument(p.refusalScript, function: "__moProject"))
    #expect(pe["rid"] as? String == "abcdefgh" && pe["ok"] as? Bool == false && pe["error"] as? String == "no-gesture")

    // Wybór folderu przy niezaufanym demonie (K0-31b) — strona kończy oczekiwanie kodem `untrusted-server`.
    let pu = BridgeRules.decide(js(#"{"project":"pick","rid":"abcdefgh"}"#), context: ctx(.module, trusted: false))
    let pue = try #require(pageArgument(pu.refusalScript, function: "__moProject"))
    #expect(pue["rid"] as? String == "abcdefgh" && pue["ok"] as? Bool == false && pue["error"] as? String == "untrusted-server")
    // Głos przy niezaufanym demonie.
    let vu = BridgeRules.decide(js(voiceStartJSON), context: ctx(.module, trusted: false))
    #expect(VoiceHostEvent.parse(try #require(pageArgument(vu.refusalScript, function: "__moVoice")))
            == VoiceHostEvent(rid: "abcdefgh12345678", which: .task, event: .error(.untrustedServer)))
    // `handoff` nie czeka na odpowiedź (strona modułu zamyka nakładkę sama) — także przy niezaufanym demonie.
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.module, trusted: false)).refusalScript == nil)
    // Bez kodu strony albo bez rid — bez odpowiedzi.
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx(.window)).refusalScript == nil)
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.window)).refusalScript == nil)
    #expect(BridgeRules.decide(js(#"{"voice":"start","rid":"x"}"#), context: ctx()).refusalScript == nil)
    #expect(BridgeRules.decide(js(voiceStartJSON), context: ctx()).refusalScript == nil)
    #expect(BridgeReject.allCases.compactMap(\.pageCode) == ["no-gesture", "untrusted-server", "not-author"])
  }

  // MARK: {task:"handoff"} (K0-29a)

  @Test func handoffSzkicZadania() {
    let want = BridgeHandoff(rid: "r0a1b2c3", target: .draft(TaskDraft(text: "Zrób raport", projectId: "p_3f9a1c2b", mode: .plan, shotName: nil)))
    #expect(BridgeMessage.parse(js(draftJSON)) == .message(.handoff(want)))
    let withShot = #"{"task":"handoff","rid":"r0a1b2c3","text":"x","projectId":"p_3f9a1c2b","mode":"default","shotName":"20261026-101500-a1b2c3"}"#
    #expect(BridgeMessage.parse(js(withShot)) == .message(.handoff(BridgeHandoff(rid: "r0a1b2c3",
      target: .draft(TaskDraft(text: "x", projectId: "p_3f9a1c2b", mode: .default, shotName: "20261026-101500-a1b2c3"))))))
    let nullShot = #"{"task":"handoff","rid":"r0a1b2c3","text":"x","projectId":"p_3f9a1c2b","mode":"acceptEdits","shotName":null}"#
    #expect(BridgeMessage.parse(js(nullShot)) == .message(.handoff(BridgeHandoff(rid: "r0a1b2c3",
      target: .draft(TaskDraft(text: "x", projectId: "p_3f9a1c2b", mode: .acceptEdits, shotName: nil))))))
  }

  @Test func handoffRutynaIPropozycja() {
    let r = #"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"routine","id":"rt_0123456789ab"}}"#
    #expect(BridgeMessage.parse(js(r)) == .message(.handoff(BridgeHandoff(rid: "abcdefgh12", target: .routine(kind: .routine, id: "rt_0123456789ab")))))
    let p = #"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"proposal","id":"rp_0123456789ab"}}"#
    #expect(BridgeMessage.parse(js(p)) == .message(.handoff(BridgeHandoff(rid: "abcdefgh12", target: .routine(kind: .proposal, id: "rp_0123456789ab")))))
    // Identyfikator musi pasować do rodzaju.
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"routine","id":"rp_0123456789ab"}}"#)) == .invalid(.task, .badField))
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"proposal","id":"rt_0123456789ab"}}"#)) == .invalid(.task, .badField))
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"abcdefgh12","routine":{"kind":"x","id":"rt_0123456789ab"}}"#)) == .invalid(.task, .badField))
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"abcdefgh12","routine":"rt_0123456789ab"}"#)) == .invalid(.task, .badType))
    // Szkic i rutyna naraz — dwuznaczne.
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"abcdefgh12","text":"x","routine":{"kind":"routine","id":"rt_0123456789ab"}}"#)) == .invalid(.task, .ambiguous))
    // `routine: null` = wariant szkicu.
    #expect(BridgeMessage.parse(js(#"{"task":"handoff","rid":"r0a1b2c3","text":"x","projectId":"p_3f9a1c2b","mode":"plan","routine":null}"#))
      == .message(.handoff(BridgeHandoff(rid: "r0a1b2c3", target: .draft(TaskDraft(text: "x", projectId: "p_3f9a1c2b", mode: .plan, shotName: nil))))))
  }

  @Test func handoffZlePola() {
    func with(_ patch: [String: Any?]) -> [String: Any] {
      var o = js(draftJSON) as! [String: Any]
      for (k, v) in patch { o[k] = v }
      return o
    }
    let bad: [[String: Any?]] = [
      ["rid": "abc"], ["rid": "ABCDEFGH"], ["rid": "abcdefgh\n"], ["rid": String(repeating: "a", count: 33)], ["rid": 12345678], ["rid": nil],
      ["text": ""], ["text": nil], ["text": 7],
      ["projectId": "p_3F9A1C2B"], ["projectId": "p_3f9a1c2"], ["projectId": "p_3f9a1c2b\n"], ["projectId": "x_3f9a1c2b"], ["projectId": nil],
      ["mode": "bypassPermissions"], ["mode": nil], ["mode": 1],
      ["shotName": "20261026-101500-a1b2c3.png"], ["shotName": "2026102-101500-a1b2c3"], ["shotName": "20261026-101500-A1B2C3"],
      ["shotName": "../../etc/passwd"], ["shotName": 5],
    ]
    for p in bad { #expect(BridgeMessage.parse(with(p)) == .invalid(.task, .badField) || BridgeMessage.parse(with(p)) == .invalid(.task, .badType)) }
    #expect(BridgeMessage.parse(js(#"{"task":7}"#)) == .invalid(.task, .badType))
    #expect(BridgeMessage.parse(js(#"{"task":"open","rid":"abcdefgh"}"#)) == .invalid(.task, .unsupported))
  }

  @Test func handoffTekstDo4000JednostekUTF16() {
    func draft(_ t: String) -> [String: Any] {
      ["task": "handoff", "rid": "r0a1b2c3", "text": t, "projectId": "p_3f9a1c2b", "mode": "plan"]
    }
    #expect(BridgeMessage.maxDraftText == 4000)
    #expect(BridgeMessage.parse(draft(String(repeating: "a", count: 4000))).isMessage)
    #expect(BridgeMessage.parse(draft(String(repeating: "a", count: 4001))) == .invalid(.task, .badField))
    // Jak `.length` w JS: emoji spoza BMP = 2 jednostki.
    #expect(BridgeMessage.parse(draft(String(repeating: "😀", count: 2000))).isMessage)
    #expect(BridgeMessage.parse(draft(String(repeating: "😀", count: 2000) + "a")) == .invalid(.task, .badField))
  }

  @Test func handoffTylkoZModuluPoGescie() {
    let m = msg(draftJSON)
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.module, touch: 300)) == .accept(m))
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.window, touch: 300)) == .refuse(m, .surface))
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.module, touch: 2500)) == .refuse(m, .noGesture))
    // Przekazanie na Maca nie zależy od klawiatury modułu (DirectUSB też ma „Popraw na Macu”).
    #expect(BridgeRules.decide(js(draftJSON), context: ctx(.module, touch: 300, keyboard: false)) == .accept(m))
  }

  @Test func handoffOtwieraOknoMaca() throws {
    let d = TaskDraft(text: "Zrób \"raport\"\n</script>\u{2028}", projectId: "p_3f9a1c2b", mode: .acceptEdits, shotName: shotName)
    let withShot = try #require(pageArgument(HandoffTarget.draft(d).openScript(shotName: shotName), function: "__moOpenTask"))
    #expect(withShot["voice"] as? Bool == false)
    let draft = try #require(withShot["draft"] as? [String: Any])
    #expect(draft["text"] as? String == d.text && draft["projectId"] as? String == "p_3f9a1c2b" && draft["mode"] as? String == "acceptEdits")
    #expect(draft["shotName"] as? String == shotName)
    // Zrzut, którego własność nie przeszła (nie należał do modułu) — szkic bez zrzutu.
    let noShot = try #require(pageArgument(HandoffTarget.draft(d).openScript(shotName: nil), function: "__moOpenTask"))
    #expect((noShot["draft"] as? [String: Any])?["shotName"] == nil)
    let r = try #require(pageArgument(HandoffTarget.routine(kind: .proposal, id: "rp_0123456789ab").openScript(shotName: nil), function: "__moOpenRoutine"))
    #expect(r["kind"] as? String == "proposal" && r["id"] as? String == "rp_0123456789ab" && r.count == 2)
  }

  // MARK: kodowanie wywołań strony (D1 §9.2: cudzysłowy, \n, </script>, U+2028 → poprawny literał JS)

  @Test func kodowanieZdarzenDajePoprawnyLiteralJS() throws {
    let nasty = "a\"b'c\\d\ne\r</script><script>alert(1)</script>\u{2028}\u{2029}\u{0}😀 ${x} `y`"
    for f in HostFunction.allCases {
      let script = try #require(HostScript.call(f, ["rid": "abcdefgh", "text": nasty, "n": 3, "ok": true]))
      #expect(script.hasPrefix("window.\(f.rawValue) && window.\(f.rawValue)(") && script.hasSuffix(");"))
      #expect(!script.contains("</script") && !script.contains("\u{2028}") && !script.contains("\u{2029}") && !script.contains("\n"))
      let got = try #require(pageArgument(script, function: f.rawValue))
      #expect(got["text"] as? String == nasty && got["rid"] as? String == "abcdefgh")
      #expect((got["n"] as? NSNumber)?.intValue == 3 && got["ok"] as? Bool == true)
    }
    #expect(HostFunction.allCases.map(\.rawValue) == ["__moVoice", "__moShot", "__moProject", "__moCaps", "__moOpenTask", "__moOpenRoutine", "__moSay"])
    // Strona bez tej funkcji (starsza wersja) nie dostaje wyjątku; obiekt spoza JSON → brak skryptu.
    let c = try #require(JSContext())
    c.evaluateScript("var window = {};")
    c.evaluateScript(HostScript.call(.moVoice, ["rid": "abcdefgh"])!)
    #expect(c.exception == nil)
    #expect(HostScript.call(.moVoice, ["x": Double.nan]) == nil)
  }

  // MARK: moduł odłączony (K0-29c, D1-43, WP2-19): `.absent` właściciela w migawce koordynatora, nie `recovering`

  @Test func modulOdlaczonyTylkoPrzyAbsentWlasciciela() {
    typealias P = CoordinatorPolicy.Phase
    let compat: P = .active(.usbDisplayCompat), direct: P = .active(.directUSB)
    func gone(_ pp: P, _ ps: DisplayLinkState, _ cp: P, _ cs: DisplayLinkState) -> Bool {
      BridgeRules.moduleDisconnected(previousPhase: pp, previousState: ps, currentPhase: cp, currentState: cs)
    }
    // Odłączenie: z każdego stanu obecności do `absent` u tego samego właściciela.
    for before: DisplayLinkState in [.detected, .busy(owner: "UsbDisplay"), .claimed, .authenticated, .streaming,
                                      .recovering(attempt: 2), .fault(.protocolError("auth"))] {
      #expect(gone(compat, before, compat, .absent), "\(before)")
      #expect(gone(direct, before, direct, .absent), "\(before)")
    }
    // Nie: chwilowa utrata uchwytu (`recovering`), `absent` → `absent`, inny stan niż `absent`.
    #expect(!gone(direct, .streaming, direct, .recovering(attempt: 1)))
    #expect(!gone(direct, .recovering(attempt: 3), direct, .detected))
    #expect(!gone(compat, .absent, compat, .absent))
    #expect(!gone(compat, .streaming, compat, .fault(.protocolError("auth"))))
    // Nie: zamykanie i przełączanie backendu (status bez właściciela = `absent`; nowy właściciel startuje od `absent`).
    #expect(!gone(compat, .streaming, .closing(.usbDisplayCompat, next: .directUSB), .absent))
    #expect(!gone(.closing(.usbDisplayCompat, next: .directUSB), .absent, direct, .absent))
    #expect(!gone(compat, .streaming, direct, .absent))
    #expect(!gone(compat, .streaming, .idle, .absent))
    #expect(!gone(.idle, .absent, compat, .absent))
  }

  /// Na migawkach prawdziwego automatu koordynatora: podłączenie → `streaming` → odłączenie USB (`absent`) = odłączenie;
  /// pierwsza migawka (start aplikacji) i przełączenie backendu — nie.
  @Test func modulOdlaczonyNaMigawkachKoordynatora() {
    let compat = DisplayTransportKind.usbDisplayCompat
    var p = CoordinatorPolicy(available: [compat, .directUSB])
    var snaps: [CoordinatorSnapshot] = [CoordinatorSnapshot(p)]
    func step(_ e: CoordinatorPolicy.Event) { _ = p.handle(e); snaps.append(CoordinatorSnapshot(p)) }
    step(.start(compat))
    step(.status(compat, DisplayTransportStatus(state: .detected)))
    step(.status(compat, DisplayTransportStatus(state: .streaming)))
    step(.status(compat, DisplayTransportStatus(state: .absent)))
    let flags = zip([nil] + snaps.dropLast().map { Optional($0) }, snaps).map { BridgeRules.moduleDisconnected(previous: $0, current: $1) }
    #expect(flags == [false, false, false, false, true])
    #expect(!BridgeRules.moduleDisconnected(previous: nil, current: snaps[3]))
  }

  // MARK: log bez treści

  @Test func logBezTresci() {
    let v = BridgeRules.decide(js(#"{"task":"handoff","rid":"r0a1b2c3","text":"TAJNE","projectId":"bad","mode":"plan"}"#), context: ctx())
    #expect(v.logLine == "bridge.reject:task bad-field")
    let r = BridgeRules.decide(js(#"{"task":"handoff","rid":"r0a1b2c3","text":"TAJNE","projectId":"p_3f9a1c2b","mode":"plan"}"#), context: ctx(.window))
    #expect(r.logLine == "bridge.reject:task surface")
    let c = BridgeRules.decide(js(#"{"voice":"start","rid":"abcdefgh","which":"task","lang":"pl-PL","context":["TAJNE hasło"]}"#), context: ctx(trusted: false))
    #expect(c.logLine == "bridge.reject:voice untrusted-server")
    #expect(BridgeRules.decide(js(#"{"kb":true}"#), context: ctx()).logLine == nil)
    #expect(HandoffTarget.draft(TaskDraft(text: "TAJNE", projectId: "p_3f9a1c2b", mode: .plan, shotName: nil)).logClass == "draft")
    #expect(HandoffTarget.routine(kind: .proposal, id: "rp_0123456789ab").logClass == "proposal")
    // Każdy powód i klucz ma stałą nazwę (bez spacji i danych strony).
    for r in BridgeReject.allCases { #expect(r.rawValue.allSatisfy { $0.isLetter || $0 == "-" }) }
    for k in BridgeKey.allCases { #expect(k.rawValue.allSatisfy { $0.isLetter }) }
  }

  @Test func identyfikatoryJakWCore() {
    #expect(BridgeMessage.isProjectId("p_0123abcd"))
    #expect(!BridgeMessage.isProjectId("p_0123abcde"))
    #expect(BridgeMessage.isRoutineId("rt_0123456789ab"))
    #expect(!BridgeMessage.isRoutineId("rt_0123456789aB"))
    #expect(BridgeMessage.isProposalId("rp_0123456789ab"))
    #expect(BridgeMessage.isCaptureName("20261026-101500-a1b2c3"))
    #expect(!BridgeMessage.isCaptureName("20261026-101500-a1b2c"))
    #expect(!BridgeMessage.isCaptureName("2026102６-101500-a1b2c3"))    // cyfra pełnej szerokości
    #expect(BridgeMessage.isRid("abcdefgh") && BridgeMessage.isRid(String(repeating: "9", count: 32)))
    #expect(!BridgeMessage.isRid("abcdefg") && !BridgeMessage.isRid("abcdéfgh"))
  }

  /// Wzorce z `core` (gdy jest w górę drzewa): `PROJECT_ID_RE`, `CAPTURE_NAME_RE`, `ROUTINE_ID_RE`, `PROPOSAL_ID_RE`;
  /// `rid` strony (`voiceRid()` = 16 znaków base36) mieści się w `^[a-z0-9]{8,32}$`.
  @Test func wzorceZgodneZCore() throws {
    guard let a = coreFile("packages/shared/src/dock/text-rules.ts"), let b = coreFile("packages/daemon/src/core/routine-store.ts"),
          let page = coreFile("packages/daemon/src/core/dock-page.ts") else {
      print("BridgeMessageTests.wzorceZgodneZCore: brak repo core w górę drzewa — pominięte")
      return
    }
    #expect(a.contains(#"export const PROJECT_ID_RE = /^p_[0-9a-f]{8}$/;"#))
    #expect(a.contains(#"export const CAPTURE_NAME_RE = /^\d{8}-\d{6}-[a-z0-9]{6}$/;"#))
    #expect(b.contains(#"export const ROUTINE_ID_RE = /^rt_[0-9a-f]{12}$/;"#))
    #expect(b.contains(#"export const PROPOSAL_ID_RE = /^rp_[0-9a-f]{12}$/;"#))
    #expect(page.contains(#"function voiceRid() { var s = ""; while (s.length < 16) s += Math.random().toString(36).slice(2); return s.slice(0, 16); }"#))
    // WP-GLAUKA-ROZMOWA §7.3: start nagrania strony bywa obiektem `vm` (z `auto:true` przy nasłuchu po odpowiedzi).
    #expect(page.contains(#"voice: "start", rid: me.rid, which: me.which, lang: "#))
    #expect(page.contains(#"context: voiceContext([])"#))
    #expect(page.contains(#"function voiceLang() { return LANG === "en" ? "en-US" : "pl-PL"; }"#))
    #expect(page.contains(#"s = s.replace(/\s+/g, " ").trim().slice(0, 64).trim();"#))
    #expect(page.contains(#"if (typeof s !== "string" || out.length >= 100) return;"#))
  }
}

extension BridgeDecision {
  var isAccept: Bool {
    if case .accept = self { return true }
    return false
  }
  func isRefuse(_ r: BridgeReject) -> Bool {
    if case let .refuse(_, x) = self { return x == r }
    return false
  }
  func isReject(_ r: BridgeReject) -> Bool {
    if case let .reject(_, x) = self { return x == r }
    return false
  }
}

private extension BridgeMessage.Parsed {
  var isMessage: Bool {
    if case .message = self { return true }
    return false
  }
}
