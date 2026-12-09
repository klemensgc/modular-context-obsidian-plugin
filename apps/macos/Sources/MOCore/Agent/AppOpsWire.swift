// `app.read`, `app.do`, `app.show`, `app.log` — usługa prosi aplikację o odczyt, zmianę, ekran i dziennik w imieniu
// polecenia `modularos` (kontrakt N17 §7; typy TS w core/packages/shared/src/dock/host-protocol.ts). Ten plik tylko
// czyta argumenty ramki i składa wartości wyniku; klasę zmiany aplikacja liczy sama z `AgentOperations` (`ask` może
// ją tylko podnieść), `origin` inny niż `local` odrzuca, a paczkę stosuje w całości albo wcale.
//
// Ramki (host.sock, NDJSON; pozostałe pola jak `osa` w `HostWire.swift`):
//   demon → host  {t:"cmd", reqId, op:"app.read", args:{keys:["notch.sound", …]}}
//   host → demon  {t:"result", reqId, ok:true, value:{values:{"notch.sound":"on", "voice.key":"set"}}}
//   demon → host  {t:"cmd", reqId, op:"app.read", args:{keys:["session.place"], from:{sid8, agent, folder, sid}}}
//   demon → host  {t:"cmd", reqId, op:"app.do", args:{id, changes:[{key, value}], ask, from:{sid8, agent, folder}, origin:"local"}}
//   host → demon  {t:"result", reqId, ok:true, value:{result:"applied", results:[{key, result, undo?}], reason?, cause?}}
//   demon → host  {t:"cmd", reqId, op:"app.show", args:{screen, from}} → value:{result:"shown"|"declined"|"failed", reason?}
//   demon → host  {t:"cmd", reqId, op:"app.log", args:{}} → value:{entries:[{at, agent, key, value, result, cause?}]}
//                 {t:"result", reqId, ok:false, error:"bad-args:<pole>"} — złe argumenty
// Wartość `secret` nigdy nie stoi w ramce: odczyt daje `set` albo `not set`.
// `cause` stoi przy każdym wyniku `failed` po kliknięciu albo w czasie wykonania: zamknięta lista `AppOpsCause`, bez
// nazw, ścieżek i wartości (usługa przepuszcza tylko id z tej listy).
// `from.sid` (pełna sesja wołającego z werdyktu usługi) przychodzi tylko w ramkach z kluczami `session.*`; te klucze
// działają wyłącznie na tej sesji. Ramka bez `sid` (usługa sprzed `session.*`) ma kształt jak dotąd.
import Foundation

public enum AppOpsWire {
  public static let readOp = "app.read"
  public static let doOp = "app.do"
  public static let showOp = "app.show"
  public static let logOp = "app.log"
  public static let ops = [readOp, doOp, showOp, logOp]
  /// Najwięcej par w jednej paczce.
  public static let maxChanges = 5
  /// Najwięcej kluczy w jednym odczycie.
  public static let maxKeys = 200
}

/// Rodzaj wołającego polecenia.
public enum AgentCaller: String, Equatable, Sendable, CaseIterable {
  case claude, codex, terminal
}

/// Wołający: skrót sesji, rodzaj agenta, nazwa folderu (do pokazania najwyżej `AgentCopy.folderMax` znaków) i pełna
/// sesja (tylko w ramkach z kluczami `session.*`; nil = brak albo zły kształt).
public struct AppOpsCaller: Equatable, Sendable {
  public var sid8: String
  public var agent: AgentCaller
  public var folder: String
  public var sid: String?
  public init(sid8: String, agent: AgentCaller, folder: String, sid: String? = nil) {
    self.sid8 = sid8; self.agent = agent; self.folder = folder; self.sid = sid
  }

  /// Sesja, na której działają klucze `session.*`: wyłącznie sesja agenta (człowiek w Terminalu sesji nie ma).
  public var session: String? { agent == .terminal ? nil : sid }
}

public struct AppOpsChange: Equatable, Sendable {
  public var key: AgentOpKey
  public var value: String
  /// Sesja wołającego dla klucza `session.*` (wykonawca bierze ją z ramki, nigdy z pary); nil dla pozostałych.
  public var session: String?
  public init(key: AgentOpKey, value: String, session: String? = nil) { self.key = key; self.value = value; self.session = session }
}

public extension AgentOpKey {
  /// Klucz działa wyłącznie na sesji wołającego (strona `session`).
  var actsOnCallerSession: Bool { rawValue.hasPrefix("session.") }
  /// Klucz stanu listy przy wcięciu (sesja wołającego i akcje zbiorcze `list.*`): wykonuje go lista, nie ustawienia.
  var isListState: Bool { actsOnCallerSession || rawValue.hasPrefix("list.") }
}

public struct AppOpsDoRequest: Equatable, Sendable {
  public var id: String
  public var changes: [AppOpsChange]
  /// Usługa prosi o pytanie aplikacji; aplikacja pyta także wtedy, gdy sama tak policzy.
  public var ask: Bool
  public var from: AppOpsCaller
}

public struct AppOpsShowRequest: Equatable, Sendable {
  public var screen: String
  public var from: AppOpsCaller
}

/// Pole, które nie przeszło (`bad-args:<pole>`).
public enum AppOpsArgsProblem: String, Error, Equatable, Sendable, CaseIterable {
  case shape, keys, id, changes, key, value, ask, from, origin, screen
}

/// Wynik zmiany.
public enum AppOpsResult: String, Equatable, Sendable, CaseIterable {
  case applied, declined, timeout, busy, noNotch = "no-notch", failed
}

/// Zamknięta lista powodów (ta sama co `HOST_APP_REASONS` w host-protocol.ts).
public enum AppOpsReason: String, Equatable, Sendable, CaseIterable {
  case switchOff = "switch-off"
  case badKey = "bad-key"
  case badValue = "bad-value"
  case agentValue = "agent-value"
  case oneExposes = "one-exposes"
  case coolingDown = "cooling-down"
  case queueFull = "queue-full"
  case notLocal = "not-local"
  case noScreen = "no-screen"
  case applyFailed = "apply-failed"
  case noSession = "no-session"
  case pinLimit = "pin-limit"
}

/// Zamknięta lista przyczyn porażki zmiany (ta sama co `AGENT_CAUSES` w agent-ops/wire.ts). Przyczyna niesie
/// wyłącznie id: zdanie dla agenta składa polecenie, zdanie dla człowieka `AgentCopy.causeText`.
public enum AppOpsCause: String, Equatable, Sendable, CaseIterable, Codable {
  /// Zmiana weszła, ale odczyt po niej pokazał inny stan: wróciła do stanu sprzed wywołania.
  case notConfirmed = "not-confirmed"
  /// Warstwa pod spodem zgłosiła błąd; zastosowane pozycje paczki wróciły.
  case applyError = "apply-error"
  /// Pęk kluczy macOS czeka na odpowiedź człowieka; zmiana dokończy się po niej (nic nie zostało cofnięte).
  case keychainWaiting = "keychain-waiting"
  /// Pęk kluczy macOS nie dał zapisać albo przeczytać wpisu.
  case keychainDenied = "keychain-denied"
  /// Usługa modularOS nie przyjęła zmiany albo nie odpowiedziała.
  case serviceRefused = "service-refused"
  /// Dodatek, do którego należy ustawienie, jest wyłączony.
  case pluginOff = "plugin-off"
  /// Teraz nie ma czego zrobić (np. nic nie czeka na restart, brak gotowej aktualizacji, ta kopia tego nie ma).
  case notAvailable = "not-available"
  /// Bez odczytu stanu sprzed zmiany paczka nie ma dokąd wrócić: nic się nie zmieniło.
  case noReading = "no-reading"
  /// Minął termin wywołania; zastosowane pozycje wróciły.
  case deadline = "deadline"
  /// `multiplayer.join`: w schowku nie było linku, którego da się użyć (pusty, zły, wygasły, zużyty); nic nie wyszło.
  case noLink = "no-link"
  /// Multiplayer nie jest gotowy na tym Macu (Tailscale, usługa nie słucha, przełącznik nie wszedł); nic nie wyszło.
  case notReady = "not-ready"
}

extension AppOpsWire {
  static func caller(_ v: Any?) -> AppOpsCaller? {
    guard let f = v as? [String: Any], let sid = f["sid8"] as? String, sid.count <= 8,
          let a = f["agent"] as? String, let agent = AgentCaller(rawValue: a), let folder = f["folder"] as? String,
          !folder.utf8.contains(0) else { return nil }
    return AppOpsCaller(sid8: sid, agent: agent, folder: folder, sid: session(f["sid"]))
  }

  /// Pełna sesja z ramki: ten sam wzór co klucz `agent:<sesja>` usługi; inna postać = brak sesji.
  public static func session(_ v: Any?) -> String? {
    guard let s = v as? String, (8...128).contains(s.utf8.count), let first = s.unicodeScalars.first,
          CharacterSet.alphanumerics.contains(first), first.isASCII,
          s.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") })
    else { return nil }
    return s
  }

  /// Wołający odczytu `app.read {keys, from?}`; nil = ramka bez `from` (odczyt bez kluczy sesji).
  public static func readCaller(args: Any?) -> AppOpsCaller? {
    caller((args as? [String: Any])?["from"])
  }

  /// `app.read {keys}` → znane klucze (nieznany klucz = odrzucenie całej ramki).
  public static func parseRead(args: Any?) -> Result<[AgentOpKey], AppOpsArgsProblem> {
    guard let a = args as? [String: Any] else { return .failure(.shape) }
    guard let ks = a["keys"] as? [String], ks.count <= maxKeys else { return .failure(.keys) }
    var out: [AgentOpKey] = []
    for k in ks {
      guard let key = AgentOpKey(rawValue: k) else { return .failure(.keys) }
      if !out.contains(key) { out.append(key) }
    }
    return .success(out)
  }

  /// `app.do {id, changes, ask, from, origin}`. `origin` inny niż `local` → `.origin` (aplikacja odmawia).
  public static func parseDo(args: Any?) -> Result<AppOpsDoRequest, AppOpsArgsProblem> {
    guard let a = args as? [String: Any] else { return .failure(.shape) }
    guard let id = a["id"] as? String, !id.isEmpty, id.count <= 64 else { return .failure(.id) }
    guard let raw = a["changes"] as? [Any], !raw.isEmpty, raw.count <= maxChanges else { return .failure(.changes) }
    var changes: [AppOpsChange] = []
    for c in raw {
      guard let d = c as? [String: Any] else { return .failure(.changes) }
      guard let k = d["key"] as? String, let key = AgentOpKey(rawValue: k) else { return .failure(.key) }
      guard let v = d["value"] as? String, !v.utf8.contains(0), v.count <= 200 else { return .failure(.value) }
      changes.append(AppOpsChange(key: key, value: v))
    }
    guard let ask = a["ask"] as? Bool else { return .failure(.ask) }
    guard let from = caller(a["from"]) else { return .failure(.from) }
    guard (a["origin"] as? String) == "local" else { return .failure(.origin) }
    return .success(AppOpsDoRequest(id: id, changes: changes, ask: ask, from: from))
  }

  /// `app.show {screen, from}`; ekran spoza listy operacji → `.screen`.
  public static func parseShow(args: Any?) -> Result<AppOpsShowRequest, AppOpsArgsProblem> {
    guard let a = args as? [String: Any] else { return .failure(.shape) }
    guard let s = a["screen"] as? String, AgentOperations.screens.contains(s) else { return .failure(.screen) }
    guard let from = caller(a["from"]) else { return .failure(.from) }
    return .success(AppOpsShowRequest(screen: s, from: from))
  }

  /// Wartość do ramki: `secret` (także `person-only` z wartością `secret`) jako `set` / `not set`.
  public static func wireValue(_ key: AgentOpKey, _ raw: String?) -> String {
    let spec = AgentOperations.spec(key)
    if spec.value == .secret {
      guard let raw, !raw.isEmpty, raw != "not set" else { return "not set" }
      return "set"
    }
    return raw ?? "unknown"
  }

  /// `value` wyniku `app.read`.
  public static func readValue(_ values: [AgentOpKey: String?]) -> [String: Any] {
    var out: [String: String] = [:]
    for (k, v) in values { out[k.rawValue] = wireValue(k, v) }
    return ["values": out]
  }

  /// `value` wyniku `app.do`; `undo` tylko dla zmian, które nie są `personal` ani `secret`; `cause` tylko przy `failed`.
  public static func doValue(_ result: AppOpsResult, results: [(key: AgentOpKey, result: AppOpsResult, undo: String?)],
                             reason: AppOpsReason? = nil, cause: AppOpsCause? = nil) -> [String: Any] {
    var v: [String: Any] = ["result": result.rawValue, "results": results.map { r -> [String: Any] in
      var d: [String: Any] = ["key": r.key.rawValue, "result": r.result.rawValue]
      if let u = r.undo, AgentOperations.spec(r.key).value == .plain { d["undo"] = u }
      return d
    }]
    if let reason { v["reason"] = reason.rawValue }
    if let cause, result == .failed { v["cause"] = cause.rawValue }
    return v
  }

  /// Odpowiedź karty pytania jako wynik `app.do` (nil = kliknięto przycisk, zmiana idzie dalej). Odmowa w oknie po
  /// „Not now” niesie powód `cooling-down`, który usługa oddaje jako odmowę `cooling-down` (nikt wtedy nie kliknął);
  /// pełna kolejka niesie `queue-full` (odmowa `busy`).
  public static func askOutcome(_ a: AppAskAnswer) -> (result: AppOpsResult, reason: AppOpsReason?)? {
    switch a {
    case .clicked: return nil
    case .notNow: return (.declined, nil)
    case .coolingDown: return (.declined, .coolingDown)
    case .timeout: return (.timeout, nil)
    case .busy: return (.busy, .queueFull)
    case .noNotch: return (.noNotch, nil)
    }
  }

  /// `value` wyniku `app.show`.
  public static func showValue(_ result: String, reason: AppOpsReason? = nil) -> [String: Any] {
    var v: [String: Any] = ["result": result]
    if let reason { v["reason"] = reason.rawValue }
    return v
  }

  /// Wynik złych argumentów.
  public static func badArgs(_ p: AppOpsArgsProblem) -> String { "bad-args:\(p.rawValue)" }
}
