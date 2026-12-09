// Most strona ↔ host (D3 v2 §3.5, D1 v2 §7.7, D1-25, D1-42, D2 v2 §8.8, K0-29a, K0-29c; kolejka pliku: WP2-08 → WP2-23).
// Jeden `WKScriptMessageHandler` o nazwie `ekranik` na obu powierzchniach (`moduleONE/Board/NativeBridge.swift`);
// tu bez WebKit: treść wiadomości → `BridgeMessage` po kluczu (`BridgeMessage.parse`), warunki przyjęcia
// (`BridgeRules.decide`) i kodowanie wywołań strony (`HostScript`):
//   · wszystkie: główna ramka i pochodzenie tablicy (`OriginRule`) — inaczej odrzucenie bez odpowiedzi;
//   · `{kb: Bool}` (klawiatura Maca dla pól na module, `keyboardJS`): tylko z `module`; `kb:true` tylko tuż po dotyku
//     modułu i tylko przy transporcie z klawiaturą — Compat (przy DirectUSB moduł nie ma klawiatury, K0-29a);
//   · `{task:"handoff", rid, …}` („Popraw na Macu”, K0-29a) w obu wariantach — szkic `{text, projectId, mode,
//     shotName?}` (D1-36) albo `routine:{kind, id}` (D2 §8.8): tylko z `module`, po geście modułu;
//   · `{voice:"start", rid, which, lang, context}`: gest w tym samym widoku + zaufany demon (D1-25);
//     `{voice:"stop"|"cancel", rid}`: bez gestu (właściciela nagrania sprawdza `VoiceSession`);
//   · `{shot:"capture", rid}`: gest + zaufany demon (limit 1 na 2 s — `CaptureThrottle`);
//     `{shot:"discard"|"used", name}`: tylko od widoku-autora zrzutu (D1-42, `ShotLedger`);
//   · `{project:"pick", rid}`: gest + zaufany demon; `{perm:"open", what}`: bez gestu (D1 §7.7).
// Zaufany demon (D1-25/R7, K0-31b) jest wymagany dla wszystkich czterech akcji wykonujących coś w imieniu
// użytkownika: `voice:start`, `shot:capture`, `project:pick`, `task:handoff` (tabela D1 §7.7/D3 §3.5 była węższa).
// Gest = `GESTURE_WINDOW_MS` (2500 ms) w tym samym widoku: na module raport dotyku HID (`Touch.lastAt`), w oknie Maca
// lokalny monitor `NSEvent` albo pozycja „Nowe zadanie…” menu paska stanu — zegar wstrzyknięty (`BridgeGestures`).
// Granica okna: `0 ≤ ms < 2500` (jak sprawdzony na sprzęcie strażnik `{kb}`, `main.swift:448`, i D3 §3.5).
// Odrzucenie → klasa do logu (`bridge.reject:<klucz> <powód>`), bez treści. Typy ścisłe: wartości logiczne wyłącznie
// JSON `true`/`false`, napisy wyłącznie napisy; dodatkowe pola w znanej wiadomości są pomijane (także `name`
// w `{shot:"capture"}` — nazwę zrzutu nadaje host, nigdy strona).
//
// `BridgeContext.trustedDaemon` (WP2-24): `DaemonTrust` + `DaemonTrustProbe` niżej — pid słuchacza portu tablicy
// (`lsof`, `ProcessInspector.listener`) równy pid dziecka `DaemonSupervisor`, sprawdzany raz na 30 s i tuż przed
// każdym `{shot:"capture"}`, albo flaga „Ufaj demonowi na porcie” (instalacja deweloperska). „Moduł odłączony”
// dla mostu głosu (K0-29c) = `BridgeRules.moduleDisconnected` na migawkach koordynatora transportu.
//
// WP-GLAUKA-ROZMOWA §7.3 (moduł mówi głosem aplikacji): `{say:{rid, text, lang}}` / `{say:"stop"}` — tylko z `module`
// i przy zaufanym demonie, bez wymogu gestu (odpowiedź przychodzi kilka sekund po dotyku); odpowiedź
// `__moSay({rid, state: speaking|done|error, engine: cloud|mac|off})`. `{voice:"start", …, auto:true}` = nasłuch po
// odpowiedzi (FOLLOW) bez dotyku: przyjmowany bez gestu wyłącznie wtedy, gdy host sam otworzył okno nasłuchu
// (`BridgeContext.autoListen`: mowa modułu właśnie się skończyła, ustawienie i bezpieczniki pętli pozwalają).
import CoreFoundation
import Foundation

/// Okno gestu użytkownika w tym samym widoku (D1-25), ms — jedna stała dla wszystkich wiadomości wymagających gestu,
/// także dla `{kb}`.
public let GESTURE_WINDOW_MS: Double = 2500

/// Klucz rozpoznający wiadomość (do logu: stały zbiór nazw, nigdy klucz podany przez stronę).
public enum BridgeKey: String, Sendable, CaseIterable {
  case kb, task, voice, shot, project, perm, say
  /// Brak znanego klucza albo treść nie jest obiektem.
  case unknown
}

/// Tryb uprawnień zadania (K0-17: `default` | `acceptEdits` | `plan`).
public enum TaskMode: String, Sendable, CaseIterable {
  case `default`, acceptEdits, plan
}

/// Szkic zadania przekazywany z modułu na Maca (D1 v2 D1-36).
public struct TaskDraft: Equatable, Sendable {
  /// 1…4000 jednostek UTF-16 (jak `.length` po stronie strony).
  public let text: String
  /// `p_` + 8 hex (`PROJECT_ID_RE`).
  public let projectId: String
  public let mode: TaskMode
  /// Zrzut przypięty do szkicu (`CAPTURE_NAME_RE`, bez `.png`, K0-21a); przejdzie na okno tylko, gdy należy do modułu
  /// (`ShotLedger.handoff`).
  public let shotName: String?

  public init(text: String, projectId: String, mode: TaskMode, shotName: String?) {
    self.text = text
    self.projectId = projectId
    self.mode = mode
    self.shotName = shotName
  }
}

/// Rodzaj celu „Popraw na Macu” w edytorze rutyn (D2 v2 §8.8).
public enum RoutineKind: String, Sendable, CaseIterable {
  case proposal, routine
}

/// Cel przekazania na Maca.
public enum HandoffTarget: Equatable, Sendable {
  case draft(TaskDraft)
  /// Przez most idą tylko identyfikatory (`rp_`/`rt_` + 12 hex), nie treść szablonu.
  case routine(kind: RoutineKind, id: String)

  /// Klasa do logu (bez treści).
  public var logClass: String {
    switch self {
    case .draft: return "draft"
    case let .routine(k, _): return k.rawValue
    }
  }

  /// Wywołanie w oknie Maca po przekazaniu (D1-36, D2 §8.8): `__moOpenTask({voice:false, draft:{text, projectId, mode,
  /// shotName?}})` albo `__moOpenRoutine({kind, id})`. `shotName` = nazwa, której własność **przeszła** na okno
  /// (`ShotLedger.handoff` dało true); nil → szkic bez zrzutu.
  public func openScript(shotName: String?) -> String? {
    switch self {
    case let .draft(d):
      var draft: [String: Any] = ["text": d.text, "projectId": d.projectId, "mode": d.mode.rawValue]
      if let s = shotName, CaptureLogic.isName(s) { draft["shotName"] = s }
      return HostScript.call(.moOpenTask, ["voice": false, "draft": draft])
    case let .routine(kind, id):
      return HostScript.call(.moOpenRoutine, ["kind": kind.rawValue, "id": id])
    }
  }
}

/// `{task:"handoff", rid, …}` (K0-29a).
public struct BridgeHandoff: Equatable, Sendable {
  /// `^[a-z0-9]{8,32}$` (D1 v2 §7.7).
  public let rid: String
  public let target: HandoffTarget

  public init(rid: String, target: HandoffTarget) {
    self.rid = rid
    self.target = target
  }
}

/// `{voice:"start", rid, which, lang, context}` (D1 §7.7).
public struct VoiceStart: Equatable, Sendable {
  public let rid: String
  public let which: VoiceTarget
  public let lang: VoiceLocale
  /// Słownik kontekstowy po `VoiceLogic.context` (≤100 haseł, ≤64 jednostki UTF-16, bez powtórzeń).
  public let context: [String]
  /// Nasłuch po odpowiedzi (FOLLOW, WP-GLAUKA-ROZMOWA §7.3): start bez przytrzymania, koniec po ciszy liczy host.
  public let auto: Bool

  public init(rid: String, which: VoiceTarget, lang: VoiceLocale, context: [String], auto: Bool = false) {
    self.rid = rid
    self.which = which
    self.lang = lang
    self.context = context
    self.auto = auto
  }
}

/// `{say:{rid, text, lang}}` / `{say:"stop"}` (WP-GLAUKA-ROZMOWA §7.3).
public enum SayCommand: Equatable, Sendable {
  /// `rid` ≤ 16 znaków `[a-z0-9_-]`, tekst przycięty do 200, `lang` `pl`|`en`.
  case speak(rid: String, text: String, lang: String)
  case stop

  public static let maxText = 200
}

/// `window.__moSay({rid, state, engine})`.
public struct SayReply: Equatable, Sendable {
  public enum State: String, Sendable { case speaking, done, error }
  public var rid: String
  public var state: State
  /// `cloud` | `mac` | `off`.
  public var engine: String

  public init(rid: String, state: State, engine: String) {
    self.rid = rid
    self.state = state
    self.engine = engine
  }

  public var script: String? { HostScript.call(.moSay, ["rid": rid, "state": state.rawValue, "engine": engine]) }
}

/// `{voice:…}`.
public enum VoiceCommand: Equatable, Sendable {
  case start(VoiceStart)
  /// Puszczenie mikrofonu → tekst.
  case stop(rid: String)
  /// Nagranie wyrzucone (zmiana zakładki, zamknięta karta) → bez wyniku.
  case cancel(rid: String)

  public var rid: String {
    switch self {
    case let .start(s): return s.rid
    case let .stop(r), let .cancel(r): return r
    }
  }
}

/// `{shot:…}` (D1 §4, §7.7). Nazwa w `discard`/`used` to nazwa nadana wcześniej przez host (`__moShot.name`).
public enum ShotCommand: Equatable, Sendable {
  case capture(rid: String)
  case discard(name: String)
  case used(name: String)
}

/// `{project:"pick", rid}` → `NSOpenPanel` (katalogi) na `NSScreen.screens.first` (K0-30).
public enum ProjectCommand: Equatable, Sendable {
  case pick(rid: String)
}

/// `{perm:"open", what}` → głębokie łącze z tabeli kreatora (D3 §5.2 krok 3); panel modułu `orderOut` do powrotu.
public enum PermissionPane: String, Sendable, CaseIterable {
  case mic, speech, screen
}

/// Powód odrzucenia (do logu, bez treści wiadomości).
public enum BridgeReject: String, Sendable, CaseIterable {
  case notObject = "not-object"
  case unknownKey = "unknown-key"
  /// Dwa klucze rozpoznające naraz albo szkic i rutyna w jednym `handoff`.
  case ambiguous
  /// Znany klucz z nieznanym poleceniem (np. `{task:"open"}`).
  case unsupported
  case badType = "bad-type"
  case badField = "bad-field"
  /// Ramka podrzędna.
  case frame
  /// Pochodzenie inne niż strona tablicy.
  case origin
  /// Wiadomość nie z tej powierzchni (np. `{kb}` z okna Maca).
  case surface
  /// `{kb:true}` bez dotyku modułu w oknie gestu (strażnik klawiatury, `main.swift:448`).
  case noTouch = "no-touch"
  /// Transport modułu bez klawiatury Maca (DirectUSB, K0-29a).
  case noKeyboard = "no-keyboard"
  /// Brak gestu użytkownika w tym widoku w oknie `GESTURE_WINDOW_MS` (D1-25; kod strony `no-gesture`).
  case noGesture = "no-gesture"
  /// Port tablicy nie należy do demona nadzorowanego przez aplikację (D1-25; kod strony `untrusted-server`).
  case untrustedServer = "untrusted-server"
  /// `{shot:"discard"|"used"}` nie od widoku-autora zrzutu albo o zrzut nieznany hostowi (D1-42; kod `not-author`).
  case notAuthor = "not-author"

  /// Kod `error` dla odpowiedzi strony (D1 §7.7) — tylko odmowy, które strona zna; strona przyjmuje je bez komunikatu
  /// (`VOICE_SILENT`), ale kończy nimi oczekiwanie.
  public var pageCode: String? {
    switch self {
    case .noGesture, .untrustedServer, .notAuthor: return rawValue
    default: return nil
    }
  }
}

/// Wiadomość strony do hosta.
public enum BridgeMessage: Equatable, Sendable {
  case keyboard(Bool)
  case handoff(BridgeHandoff)
  case voice(VoiceCommand)
  case shot(ShotCommand)
  case project(ProjectCommand)
  case perm(PermissionPane)
  case say(SayCommand)

  public var key: BridgeKey {
    switch self {
    case .keyboard: return .kb
    case .handoff: return .task
    case .voice: return .voice
    case .shot: return .shot
    case .project: return .project
    case .perm: return .perm
    case .say: return .say
    }
  }

  /// `rid` wiadomości, na którą strona czeka z odpowiedzią (nil: `{kb}`, `{perm}`, `{shot:"discard"|"used"}`).
  public var rid: String? {
    switch self {
    case .keyboard, .perm, .say: return nil
    case let .handoff(h): return h.rid
    case let .voice(v): return v.rid
    case let .shot(.capture(r)): return r
    case .shot: return nil
    case let .project(.pick(r)): return r
    }
  }

  /// Wynik `parse`.
  public enum Parsed: Equatable, Sendable {
    case message(BridgeMessage)
    case invalid(BridgeKey, BridgeReject)
  }

  /// Klucze rozpoznające (jedna wiadomość = dokładnie jeden z nich).
  static let discriminators: [BridgeKey] = [.kb, .task, .voice, .shot, .project, .perm, .say]

  /// Górna granica tekstu szkicu (D1 v2 §7.7), w jednostkach UTF-16.
  public static let maxDraftText = 4000

  /// Treść `WKScriptMessage.body` (obiekt JS → `[String: Any]`).
  public static func parse(_ body: Any) -> Parsed {
    guard let o = body as? [String: Any] else { return .invalid(.unknown, .notObject) }
    let present = discriminators.filter { o[$0.rawValue] != nil }
    guard let key = present.first else { return .invalid(.unknown, .unknownKey) }
    guard present.count == 1 else { return .invalid(key, .ambiguous) }
    switch key {
    case .kb:
      guard let on = strictBool(o["kb"]) else { return .invalid(.kb, .badType) }
      return .message(.keyboard(on))
    case .task: return parseTask(o)
    case .voice: return parseVoice(o)
    case .shot: return parseShot(o)
    case .project: return parseProject(o)
    case .perm: return parsePerm(o)
    case .say: return parseSay(o)
    case .unknown: return .invalid(.unknown, .unknownKey)
    }
  }

  private static func parseTask(_ o: [String: Any]) -> Parsed {
    guard let task = o["task"] as? String else { return .invalid(.task, .badType) }
    guard task == "handoff" else { return .invalid(.task, .unsupported) }
    guard let rid = o["rid"] as? String, isRid(rid) else { return .invalid(.task, .badField) }
    if let r = o["routine"], !(r is NSNull) {
      if o["text"] != nil { return .invalid(.task, .ambiguous) }
      guard let ro = r as? [String: Any] else { return .invalid(.task, .badType) }
      guard let ks = ro["kind"] as? String, let kind = RoutineKind(rawValue: ks),
            let id = ro["id"] as? String,
            kind == .routine ? isRoutineId(id) : isProposalId(id) else { return .invalid(.task, .badField) }
      return .message(.handoff(BridgeHandoff(rid: rid, target: .routine(kind: kind, id: id))))
    }
    guard let text = o["text"] as? String, (1...maxDraftText).contains(text.utf16.count),
          let projectId = o["projectId"] as? String, isProjectId(projectId),
          let ms = o["mode"] as? String, let mode = TaskMode(rawValue: ms) else { return .invalid(.task, .badField) }
    var shot: String?
    if let s = o["shotName"], !(s is NSNull) {
      guard let name = s as? String, isCaptureName(name) else { return .invalid(.task, .badField) }
      shot = name
    }
    return .message(.handoff(BridgeHandoff(rid: rid, target: .draft(
      TaskDraft(text: text, projectId: projectId, mode: mode, shotName: shot)))))
  }

  private static func parseVoice(_ o: [String: Any]) -> Parsed {
    guard let verb = o["voice"] as? String else { return .invalid(.voice, .badType) }
    guard ["start", "stop", "cancel"].contains(verb) else { return .invalid(.voice, .unsupported) }
    guard let rid = o["rid"] as? String, isRid(rid) else { return .invalid(.voice, .badField) }
    switch verb {
    case "stop": return .message(.voice(.stop(rid: rid)))
    case "cancel": return .message(.voice(.cancel(rid: rid)))
    default:
      guard let ws = o["which"] as? String, let which = VoiceTarget(rawValue: ws),
            let ls = o["lang"] as? String, let lang = VoiceLocale(rawValue: ls) else { return .invalid(.voice, .badField) }
      guard let context = VoiceLogic.context(o["context"]) else { return .invalid(.voice, .badType) }
      var auto = false
      if let a = o["auto"], !(a is NSNull) {
        guard let b = strictBool(a) else { return .invalid(.voice, .badType) }
        auto = b
      }
      return .message(.voice(.start(VoiceStart(rid: rid, which: which, lang: lang, context: context, auto: auto))))
    }
  }

  private static func parseSay(_ o: [String: Any]) -> Parsed {
    if let v = o["say"] as? String {
      return v == "stop" ? .message(.say(.stop)) : .invalid(.say, .unsupported)
    }
    guard let d = o["say"] as? [String: Any] else { return .invalid(.say, .badType) }
    guard let rid = d["rid"] as? String, isSayRid(rid), let text = d["text"] as? String,
          let lang = d["lang"] as? String, lang == "pl" || lang == "en" else { return .invalid(.say, .badField) }
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return .invalid(.say, .badField) }
    return .message(.say(.speak(rid: rid, text: String(t.prefix(SayCommand.maxText)), lang: lang)))
  }

  /// `rid` mowy: 1–16 znaków `[a-z0-9_-]`.
  public static func isSayRid(_ s: String) -> Bool {
    ascii(s, 1...16) { isLowerAlnum($0) || $0 == 0x5F || $0 == 0x2D }
  }

  private static func parseShot(_ o: [String: Any]) -> Parsed {
    guard let verb = o["shot"] as? String else { return .invalid(.shot, .badType) }
    switch verb {
    case "capture":
      guard let rid = o["rid"] as? String, isRid(rid) else { return .invalid(.shot, .badField) }
      return .message(.shot(.capture(rid: rid)))
    case "discard", "used":
      guard let name = o["name"] as? String, isCaptureName(name) else { return .invalid(.shot, .badField) }
      return .message(.shot(verb == "discard" ? .discard(name: name) : .used(name: name)))
    default:
      return .invalid(.shot, .unsupported)
    }
  }

  private static func parseProject(_ o: [String: Any]) -> Parsed {
    guard let verb = o["project"] as? String else { return .invalid(.project, .badType) }
    guard verb == "pick" else { return .invalid(.project, .unsupported) }
    guard let rid = o["rid"] as? String, isRid(rid) else { return .invalid(.project, .badField) }
    return .message(.project(.pick(rid: rid)))
  }

  private static func parsePerm(_ o: [String: Any]) -> Parsed {
    guard let verb = o["perm"] as? String else { return .invalid(.perm, .badType) }
    guard verb == "open" else { return .invalid(.perm, .unsupported) }
    guard let w = o["what"] as? String, let pane = PermissionPane(rawValue: w) else { return .invalid(.perm, .badField) }
    return .message(.perm(pane))
  }

  /// JSON `true`/`false` (WebKit podaje `NSNumber` typu `CFBoolean`); liczba 0/1 to nie wartość logiczna.
  static func strictBool(_ v: Any?) -> Bool? {
    guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }

  // Identyfikatory sprawdzane bajt po bajcie (ASCII), nie wyrażeniem regularnym: `$` w ICU dopuszcza końcowy `\n`.

  /// `rid`: `^[a-z0-9]{8,32}$` (D1 v2 §7.7).
  public static func isRid(_ s: String) -> Bool { ascii(s, 8...32, isLowerAlnum) }
  /// `PROJECT_ID_RE` = `^p_[0-9a-f]{8}$` (`core/packages/shared/src/dock/text-rules.ts`).
  public static func isProjectId(_ s: String) -> Bool { prefixed(s, "p_", 8, isLowerHex) }
  /// `ROUTINE_ID_RE` = `^rt_[0-9a-f]{12}$` (`routine-store.ts`).
  public static func isRoutineId(_ s: String) -> Bool { prefixed(s, "rt_", 12, isLowerHex) }
  /// `PROPOSAL_ID_RE` = `^rp_[0-9a-f]{12}$` (`routine-store.ts`).
  public static func isProposalId(_ s: String) -> Bool { prefixed(s, "rp_", 12, isLowerHex) }
  /// `CAPTURE_NAME_RE` = `^\d{8}-\d{6}-[a-z0-9]{6}$` (K0-21a, bez `.png`).
  public static func isCaptureName(_ s: String) -> Bool {
    let b = Array(s.utf8)
    guard b.count == 22, b[8] == 0x2D, b[15] == 0x2D else { return false }
    return b[0..<8].allSatisfy(isDigit) && b[9..<15].allSatisfy(isDigit) && b[16..<22].allSatisfy(isLowerAlnum)
  }

  private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
  private static func isLowerHex(_ c: UInt8) -> Bool { isDigit(c) || (c >= 0x61 && c <= 0x66) }
  private static func isLowerAlnum(_ c: UInt8) -> Bool { isDigit(c) || (c >= 0x61 && c <= 0x7A) }
  private static func ascii(_ s: String, _ len: ClosedRange<Int>, _ ok: (UInt8) -> Bool) -> Bool {
    len.contains(s.utf8.count) && s.utf8.allSatisfy(ok)
  }
  private static func prefixed(_ s: String, _ prefix: String, _ n: Int, _ ok: (UInt8) -> Bool) -> Bool {
    let b = Array(s.utf8), p = Array(prefix.utf8)
    return b.count == p.count + n && Array(b[0..<p.count]) == p && b[p.count...].allSatisfy(ok)
  }
}

// MARK: - gest (D1-25)

/// Ostatni gest użytkownika w każdym widoku na wstrzykniętym zegarze (ms, monotoniczny — w aplikacji ten sam co
/// `Touch.now()`). Moduł: raport dotyku HID; okno Maca: `NSEvent` `leftMouseDown`/`keyDown` tego okna albo „Nowe
/// zadanie…” w menu paska stanu (WP2-24).
public struct BridgeGestures: Sendable {
  private let clock: @Sendable () -> Double
  private var last: [BoardSurface: Double] = [:]

  public init(clock: @escaping @Sendable () -> Double) {
    self.clock = clock
  }

  /// Gest teraz.
  public mutating func record(_ surface: BoardSurface) { last[surface] = clock() }
  /// Gest w chwili `t` (np. `Touch.lastAt` z wątku HID).
  public mutating func record(_ surface: BoardSurface, at t: Double) { last[surface] = t }

  /// Ms od ostatniego gestu w widoku; bez gestu — nieskończoność.
  public func msSince(_ surface: BoardSurface) -> Double {
    guard let t = last[surface] else { return .infinity }
    return clock() - t
  }

  /// Gest w oknie `GESTURE_WINDOW_MS`.
  public func isFresh(_ surface: BoardSurface) -> Bool { BridgeRules.withinGesture(msSince(surface)) }
}

/// Okoliczności odbioru wiadomości (wypełnia `NativeBridge` z `WKScriptMessage` i stanu aplikacji).
public struct BridgeContext: Equatable, Sendable {
  public var surface: BoardSurface
  /// `message.frameInfo.isMainFrame`.
  public var isMainFrame: Bool
  /// `OriginRule.matches` dla `message.frameInfo.securityOrigin`.
  public var fromBoardOrigin: Bool
  /// Ile ms minęło od ostatniego raportu dotyku modułu (HID, `Touch.lastAt`); bez dotyku — bardzo dużo.
  public var msSinceModuleTouch: Double
  /// Transport modułu daje klawiaturę Maca polom na module (Compat); DirectUSB — nie (K0-29a).
  public var moduleKeyboard: Bool
  /// Ile ms minęło od gestu w oknie Maca (monitor `NSEvent`, menu paska stanu); bez gestu — nieskończoność.
  public var msSinceWindowGesture: Double
  /// Port tablicy słucha proces potomny `DaemonSupervisor` (`lsof` raz na 30 s i przy `{shot:"capture"}`) albo
  /// instalacja deweloperska z flagą „Ufaj demonowi na porcie” (D1-25, D1 §7.7) — wartość z `DaemonTrustProbe.trusted`.
  /// Wymagany dla `voice:start`, `shot:capture`, `project:pick` i `task:handoff` (K0-31b); bez wartości — nie (odmowa).
  public var trustedDaemon: Bool
  /// Host sam otworzył nasłuch po odpowiedzi (FOLLOW, WP-GLAUKA-ROZMOWA §7.3): `{voice:"start", auto:true}` z modułu
  /// przechodzi bez gestu. Ustawia `NativeBridge` z `ModuleSayHost`.
  public var autoListen = false

  public init(surface: BoardSurface, isMainFrame: Bool, fromBoardOrigin: Bool, msSinceModuleTouch: Double,
              moduleKeyboard: Bool, msSinceWindowGesture: Double = .infinity, trustedDaemon: Bool = false,
              autoListen: Bool = false) {
    self.autoListen = autoListen
    self.surface = surface
    self.isMainFrame = isMainFrame
    self.fromBoardOrigin = fromBoardOrigin
    self.msSinceModuleTouch = msSinceModuleTouch
    self.moduleKeyboard = moduleKeyboard
    self.msSinceWindowGesture = msSinceWindowGesture
    self.trustedDaemon = trustedDaemon
  }

  /// Gesty z `BridgeGestures` (zegar wstrzyknięty).
  public init(surface: BoardSurface, isMainFrame: Bool, fromBoardOrigin: Bool, gestures: BridgeGestures,
              moduleKeyboard: Bool, trustedDaemon: Bool) {
    self.init(surface: surface, isMainFrame: isMainFrame, fromBoardOrigin: fromBoardOrigin,
              msSinceModuleTouch: gestures.msSince(.module), moduleKeyboard: moduleKeyboard,
              msSinceWindowGesture: gestures.msSince(.window), trustedDaemon: trustedDaemon)
  }

  /// Gest w widoku, z którego przyszła wiadomość („w tym samym widoku”, D1-25).
  public var msSinceGesture: Double { surface == .module ? msSinceModuleTouch : msSinceWindowGesture }
}

/// Decyzja mostu.
public enum BridgeDecision: Equatable, Sendable {
  case accept(BridgeMessage)
  /// Poprawna wiadomość z tablicy, której host nie wykona (powierzchnia, gest, zaufanie, autor zrzutu, klawiatura);
  /// gdy strona czeka na odpowiedź, `refusalScript` ją daje.
  case refuse(BridgeMessage, BridgeReject)
  /// Treść nierozpoznana albo zła, ramka podrzędna, obce pochodzenie — bez odpowiedzi.
  case reject(BridgeKey, BridgeReject)

  /// `bridge.reject:<klucz> <powód>` — linia logu bez treści wiadomości.
  public var logLine: String? {
    switch self {
    case .accept: return nil
    case let .refuse(m, r): return "bridge.reject:\(m.key.rawValue) \(r.rawValue)"
    case let .reject(k, r): return "bridge.reject:\(k.rawValue) \(r.rawValue)"
    }
  }

  /// Odpowiedź do widoku, który wysłał odrzuconą wiadomość z `rid`, gdy odmowa ma kod strony (`no-gesture`,
  /// `untrusted-server`): `__moVoice` (`state:"error"`), `__moShot` (`ok:false`), `__moProject` (`ok:false`).
  public var refusalScript: String? {
    guard case let .refuse(m, r) = self, let code = r.pageCode else { return nil }
    switch m {
    case let .voice(.start(s)):
      guard let c = VoiceErrorCode(rawValue: code) else { return nil }
      return VoiceHostEvent(rid: s.rid, which: s.which, event: .error(c)).script
    case let .shot(.capture(rid)):
      guard let c = ShotErrorCode(rawValue: code) else { return nil }
      return ShotReply(rid: rid, result: .failed(c)).script
    case let .project(.pick(rid)):
      return HostScript.call(.moProject, ["rid": rid, "ok": false, "error": code])
    case let .say(.speak(rid, _, _)):
      return SayReply(rid: rid, state: .error, engine: "off").script
    default:
      return nil
    }
  }
}

public enum BridgeRules {
  /// `GESTURE_WINDOW_MS` (D1-25).
  public static let gestureWindowMs: Double = GESTURE_WINDOW_MS
  /// Gest na module = raport dotyku HID nie starszy niż okno gestu (dawny strażnik `{kb}`, `main.swift:448`) —
  /// ta sama stała co `GESTURE_WINDOW_MS`.
  public static let moduleTouchWindowMs: Double = GESTURE_WINDOW_MS

  /// `0 ≤ ms < GESTURE_WINDOW_MS` (zegar cofnięty, NaN i brak gestu → poza oknem).
  public static func withinGesture(_ ms: Double) -> Bool { ms >= 0 && ms < GESTURE_WINDOW_MS }

  /// Ramka → pochodzenie → treść → warunki klucza (`admit`). `shotAuthor` = autor zrzutu o danej nazwie
  /// (`ShotLedger.author(of:)`); domyślnie żaden — wtedy `discard`/`used` są odrzucane.
  public static func decide(_ body: Any, context c: BridgeContext,
                            shotAuthor: (String) -> BoardSurface? = { _ in nil }) -> BridgeDecision {
    let parsed = BridgeMessage.parse(body)
    let key: BridgeKey
    switch parsed {
    case let .message(m): key = m.key
    case let .invalid(k, _): key = k
    }
    guard c.isMainFrame else { return .reject(key, .frame) }
    guard c.fromBoardOrigin else { return .reject(key, .origin) }
    switch parsed {
    case let .invalid(k, r): return .reject(k, r)
    case let .message(m): return admit(m, context: c, shotAuthor: shotAuthor)
    }
  }

  /// Warunki przyjęcia poprawnie rozpoznanej wiadomości (ramka i pochodzenie już sprawdzone).
  public static func admit(_ m: BridgeMessage, context c: BridgeContext,
                           shotAuthor: (String) -> BoardSurface? = { _ in nil }) -> BridgeDecision {
    let gesture = withinGesture(c.msSinceGesture)
    switch m {
    case let .keyboard(on):
      guard c.surface == .module else { return .refuse(m, .surface) }
      if !on { return .accept(m) }                          // oddanie klawiatury zawsze wolno
      guard c.moduleKeyboard else { return .refuse(m, .noKeyboard) }
      guard withinGesture(c.msSinceModuleTouch) else { return .refuse(m, .noTouch) }
      return .accept(m)
    case .handoff:
      guard c.surface == .module else { return .refuse(m, .surface) }
      guard gesture else { return .refuse(m, .noGesture) }
      guard c.trustedDaemon else { return .refuse(m, .untrustedServer) }
      return .accept(m)
    case let .voice(.start(s)) where s.auto && !gesture:
      // FOLLOW: bez gestu tylko z modułu i tylko w oknie nasłuchu otwartym przez host.
      guard c.surface == .module, c.autoListen else { return .refuse(m, .noGesture) }
      guard c.trustedDaemon else { return .refuse(m, .untrustedServer) }
      return .accept(m)
    case .say:
      guard c.surface == .module else { return .refuse(m, .surface) }
      guard c.trustedDaemon else { return .refuse(m, .untrustedServer) }
      return .accept(m)
    case .voice(.start), .shot(.capture), .project(.pick):
      // Gest przed zaufaniem: bez gestu host nie sprawdza portu ponownie (`untrusted-server` → świeża kontrola).
      guard gesture else { return .refuse(m, .noGesture) }
      guard c.trustedDaemon else { return .refuse(m, .untrustedServer) }
      return .accept(m)
    case .voice(.stop), .voice(.cancel), .perm:
      return .accept(m)                                     // stop/cancel muszą zawsze działać (K0-31b)
    case let .shot(.discard(name)), let .shot(.used(name)):
      guard shotAuthor(name) == c.surface else { return .refuse(m, .notAuthor) }
      return .accept(m)
    }
  }

  /// Wiadomości, które host wykonuje tylko przy zaufanym demonie (K0-31b) — po odmowie `untrusted-server` host może
  /// sprawdzić port od razu (`DaemonTrustProbe.refresh(force:)`) i rozstrzygnąć jeszcze raz z tym samym gestem.
  public static func needsTrustedDaemon(_ m: BridgeMessage) -> Bool {
    switch m {
    case .handoff, .voice(.start), .shot(.capture), .project(.pick), .say: return true
    default: return false
    }
  }

  /// „Moduł odłączony” dla mostu (K0-29c, D1-43; WP2-19): właściciel transportu (faza `active`) przeszedł do `absent`
  /// z innego stanu. Nie: `recovering` (chwilowa utrata uchwytu przy obecnym urządzeniu), zamykanie i przełączanie
  /// backendu (`closing` — status bez właściciela to `absent`, a nowy właściciel startuje od `absent`), pierwsza
  /// migawka (start aplikacji). Skutek w aplikacji: `viewGone(.module, disconnected: true)` → do okna Maca
  /// `{voice:"error", error:"disconnected"}`, niewykorzystane zrzuty modułu — sieroty (60 s).
  public static func moduleDisconnected(previous p: CoordinatorSnapshot?, current c: CoordinatorSnapshot) -> Bool {
    guard let p else { return false }
    return moduleDisconnected(previousPhase: p.phase, previousState: p.status.state, currentPhase: c.phase,
                              currentState: c.status.state)
  }

  public static func moduleDisconnected(previousPhase pp: CoordinatorPolicy.Phase, previousState ps: DisplayLinkState,
                                        currentPhase cp: CoordinatorPolicy.Phase, currentState cs: DisplayLinkState) -> Bool {
    guard case let .active(before) = pp, case let .active(now) = cp, before == now else { return false }
    return cs == .absent && ps != .absent
  }
}

// MARK: - zaufany demon (D1-25, K0-31b) — źródło `BridgeContext.trustedDaemon`

/// Reguła zaufania do demona na porcie tablicy (D1-25, D1 §7.7, K0-03): port słucha proces potomny `DaemonSupervisor`
/// (pid pierwszego słuchacza z `lsof` = pid dziecka). Wynik kontroli jest ważny najwyżej `maxAgeMs` i tylko dla tego
/// samego dziecka (restart demona = nowy pid = nowa kontrola). Instalacja deweloperska bez nadzorcy (demon spoza
/// aplikacji: LaunchAgent, wtyczka) — wyłącznie z flagą „Ufaj demonowi na porcie” (domyślnie wyłączona; flaga należy
/// do WP2-21b, `Flags`); flaga ufa portowi bez `lsof`. Czysta logika, zegar w ms (monotoniczny).
public struct DaemonTrust: Equatable, Sendable {
  /// Kontrola okresowa: raz na 30 s (D1 §7.7, D3 §3.5).
  public static let refreshMs: Double = 30_000
  /// Wynik starszy niż dwa okresy (zatrzymany zegar, uśpienie Maca) już nie wystarcza.
  public static let maxAgeMs: Double = 2 * refreshMs

  /// Ostatnia kontrola portu.
  public struct Check: Equatable, Sendable {
    public let at: Double
    /// Pierwszy proces słuchający na porcie (`lsof`); nil = nikt albo `lsof` zawiódł (limit czasu, błąd).
    public let listenerPID: Int32?
    /// pid dziecka `DaemonSupervisor` w chwili kontroli.
    public let childPID: Int32

    public init(at: Double, listenerPID: Int32?, childPID: Int32) {
      self.at = at
      self.listenerPID = listenerPID
      self.childPID = childPID
    }
  }

  public private(set) var last: Check?

  public init() {}

  /// Kontrola okresowa należy się teraz: pierwsza, po `refreshMs`, po cofnięciu zegara albo dla innego dziecka.
  public func checkDue(childPID: Int32, now: Double) -> Bool {
    guard let l = last, l.childPID == childPID else { return true }
    let age = now - l.at
    return !(age >= 0) || age >= DaemonTrust.refreshMs
  }

  /// Wynik dla tego dziecka młodszy niż `ms` (wymuszona kontrola tuż po poprzedniej używa jej wyniku).
  public func fresh(childPID: Int32, within ms: Double, now: Double) -> Bool {
    guard let l = last, l.childPID == childPID else { return false }
    let age = now - l.at
    return age >= 0 && age < ms
  }

  public mutating func record(listenerPID: Int32?, childPID: Int32, at t: Double) {
    last = Check(at: t, listenerPID: listenerPID, childPID: childPID)
  }

  /// Wartość `BridgeContext.trustedDaemon`: flaga deweloperska albo świeża kontrola, w której port słuchał bieżące
  /// dziecko nadzorcy (pid > 1). Bez nadzorcy, bez kontroli, przy innym słuchaczu, pustym `lsof` — nie.
  public func trusted(childPID: Int32?, devFlag: Bool, now: Double) -> Bool {
    if devFlag { return true }
    guard let child = childPID, child > 1, let l = last, l.childPID == child, l.listenerPID == child else { return false }
    let age = now - l.at
    return age >= 0 && age < DaemonTrust.maxAgeMs
  }
}

/// Kontrola portu dla `DaemonTrust`. Aplikacja woła `tick()` co `DaemonTrust.refreshMs` (`lsof` tylko, gdy kontrola
/// należy się), a `refresh(force: true)` tuż przed każdym `{shot:"capture"}` i po odmowie `untrusted-server` (świeży
/// wynik przed ostatecznym rozstrzygnięciem; seria wiadomości po jednym geście = jeden `lsof`, `forceReuseMs`).
/// `lsof` przez `ProcessInspector.listener` (produkcja: `SystemProcessInspector` — `/usr/sbin/lsof -nP -iTCP:<port>
/// -sTCP:LISTEN -Fpc`, limit 3 s, poza wątkiem głównym; testy: atrapa). Jedna kontrola naraz — kolejne prośby czekają
/// na ten sam wynik. Bez dziecka nadzorcy i przy fladze deweloperskiej `lsof` nie rusza. Wyniki i `completion` na
/// kolejce `deliver` (aplikacja: główna); obiekt nie jest bezpieczny wątkowo — wyłącznie ta jedna kolejka.
public final class DaemonTrustProbe {
  /// Wymuszona kontrola w tym odstępie od poprzedniej używa jej wyniku.
  public static let forceReuseMs: Double = 1_000

  public let port: Int
  public private(set) var rule = DaemonTrust()
  /// Zmiana wartości `trusted` (log aplikacji; bez treści).
  public var onChange: ((Bool) -> Void)?

  private let inspector: ProcessInspector
  private let clock: () -> Double
  private let childPID: () -> Int32?
  private let devTrust: () -> Bool
  private let deliver: (@escaping () -> Void) -> Void
  private var inFlight = false
  private var waiters: [(Bool) -> Void] = []
  private var reported: Bool?

  /// `childPID` = pid dziecka `DaemonSupervisor` (nil: brak nadzorcy, tryb deweloperski, demon nie działa);
  /// `devTrust` = flaga „Ufaj demonowi na porcie”.
  public init(port: Int, inspector: ProcessInspector, clock: @escaping () -> Double, childPID: @escaping () -> Int32?,
              devTrust: @escaping () -> Bool, deliver: @escaping (@escaping () -> Void) -> Void) {
    self.port = port
    self.inspector = inspector
    self.clock = clock
    self.childPID = childPID
    self.devTrust = devTrust
    self.deliver = deliver
  }

  /// `BridgeContext.trustedDaemon` teraz, bez `lsof`.
  public var trusted: Bool { rule.trusted(childPID: childPID(), devFlag: devTrust(), now: clock()) }

  /// Czy kontrola portu jest w toku.
  public var checking: Bool { inFlight }

  /// Takt okresowy (zegar aplikacji co `DaemonTrust.refreshMs`).
  public func tick() { refresh(force: false) { _ in } }

  /// Kontrola: `force` — świeży wynik (najwyżej `forceReuseMs` stary), inaczej tylko gdy należy się okresowo.
  public func refresh(force: Bool, completion: @escaping (Bool) -> Void) {
    let now = clock()
    guard !devTrust(), let child = childPID(), child > 1 else {
      report()
      completion(trusted)
      return
    }
    let reuse = force ? rule.fresh(childPID: child, within: DaemonTrustProbe.forceReuseMs, now: now)
                      : !rule.checkDue(childPID: child, now: now)
    if reuse {
      completion(trusted)
      return
    }
    waiters.append(completion)
    guard !inFlight else { return }
    inFlight = true
    inspector.listener(port: port) { [weak self] l in
      guard let self else { return }
      let pid = l?.pid
      self.deliver { self.finish(listener: pid, child: child) }
    }
  }

  private func finish(listener: Int32?, child: Int32) {
    inFlight = false
    rule.record(listenerPID: listener, childPID: child, at: clock())
    report()
    let t = trusted
    let w = waiters
    waiters = []
    for f in w { f(t) }
  }

  private func report() {
    let t = trusted
    guard reported != t else { return }
    reported = t
    onChange?(t)
  }
}

// MARK: - host → strona

/// Funkcje strony wołane przez hosta (D1 §7.7, D2 §8.8).
public enum HostFunction: String, Sendable, CaseIterable {
  case moVoice = "__moVoice"
  case moShot = "__moShot"
  case moProject = "__moProject"
  case moCaps = "__moCaps"
  case moOpenTask = "__moOpenTask"
  case moOpenRoutine = "__moOpenRoutine"
  case moSay = "__moSay"
}

public enum HostScript {
  /// `window.__moX && window.__moX(<literał>);` do `evaluateJavaScript` — obiekt przez `JSONSerialization`
  /// (`MoHostInfo.jsonLiteral`: `/` jako `\/`, U+2028/2029 jako ucieczki), nigdy sklejanie tekstu; strona bez tej
  /// funkcji (stara wersja) nie dostaje wyjątku. nil, gdy obiekt nie jest poprawnym JSON.
  public static func call(_ f: HostFunction, _ payload: [String: Any]) -> String? {
    guard let lit = MoHostInfo.jsonLiteral(payload) else { return nil }
    return "window.\(f.rawValue) && window.\(f.rawValue)(\(lit));"
  }
}
