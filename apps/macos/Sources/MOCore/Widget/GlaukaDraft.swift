// Autopilot Glauki, etap 1, pakiet F3-APP (projekt autopilota §2 stany
// 3–9, §13 „Draft”): model szkicu z usługi (dekoder pobłażliwy) i automat karty pod wcięciem.
// Karta: lewa strona = zdanie Glauki i prompt tylko do czytania; prawa = wiersze agentów; niebieska linia od
// propozycji do adresata. Stan „Send zapalony” liczony z migawki agentów (`canPrompt`, `group`), `rows[].reach` daje
// zdania dla powodów stałych. Wysyłka WYŁĄCZNIE po geście właściciela (Enter albo klik Send). Czyste typy, bez AppKit;
// automat oddaje efekty (trasy, schowek), wykonuje je sterownik Glauki. Logi tylko klasami (nigdy prompt ani nazwa).
import CryptoKit
import Foundation

// MARK: - szkic (§13)

/// Zakres w prompcie w jednostkach UTF-16 (długość napisu JS w usłudze), `[start, end)`.
public struct GlaukaTextRange: Equatable, Sendable {
  public var start: Int
  public var end: Int
  public init(_ start: Int, _ end: Int) { self.start = start; self.end = end }
}

public struct GlaukaSimilar: Equatable, Sendable {
  public var agent: String?, project: String, at: Double
  public init(agent: String?, project: String, at: Double) { self.agent = agent; self.project = project; self.at = at }
}

public struct GlaukaDraft: Equatable, Sendable {
  public struct Target: Equatable, Sendable {
    public var agentId: String
    public var name: String
    /// `named` | `front` | `followed` | `finished` | `picked`.
    public var reason: String
    public var reasonText: String
    public init(agentId: String, name: String, reason: String = "picked", reasonText: String = "") {
      self.agentId = agentId; self.name = name; self.reason = reason; self.reasonText = reasonText
    }
  }

  public struct Row: Equatable, Sendable {
    public var agentId: String
    public var name: String
    public var group: String
    /// `ok` | `working` | `pending` | `has-draft` | `terminal-app` | `other-terminal` | `codex` | `background`;
    /// nieznany powód z nowszej usługi = `unknown` (wiersz bez Send, z `reachText`).
    public var reach: String
    public var reachText: String
    public init(agentId: String, name: String, group: String = "done", reach: String = "ok", reachText: String = "") {
      self.agentId = agentId; self.name = name; self.group = group; self.reach = reach; self.reachText = reachText
    }
  }

  public static let maxSay = 160
  public static let maxPrompt = 4000
  public static let maxRev = 8

  /// Odcisk pokazanej wersji dla adresata, ten sam co `draftSig` usługi: identyfikator, numer wersji, adresat i cała
  /// treść (SHA-256, pierwsze 32 znaki szesnastkowe). Wysyłka z odciskiem trafia tylko do adresata z karty: gdy usługa ma
  /// innego adresata albo inną treść pod tym numerem, odmawia (409) zamiast wysłać.
  public static func sig(id: String, rev: Int, agentId: String?, prompt: String) -> String {
    let digest = SHA256.hash(data: Data("\(id)\n\(rev)\n\(agentId ?? "")\n\(prompt)".utf8))
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
  }
  public static let knownReach: Set<String> = ["ok", "working", "pending", "has-draft", "terminal-app", "other-terminal",
                                               "codex", "background"]

  public var id: String
  public var rev: Int
  public var lang: String
  /// `look` | `talk`.
  public var origin: String
  /// `image` | `text` | nil.
  public var look: String?
  public var say: String
  public var prompt: String
  public var changed: [GlaukaTextRange]
  public var to: Target?
  public var rows: [Row]
  public var flags: [String]
  public var marks: [GlaukaTextRange]
  /// ms epoch zegara usługi.
  public var expiresAt: Double
  /// Z7: znaki z usługi (`layer-changed` = warstwa promptu zmieniona poza biurkiem); nieznane pomijane.
  public var notices: [String] = []
  /// 2B / szlif #5: podobny prompt wysłany niedawno innemu agentowi (bez jego treści — tylko kto i kiedy).
  public var similar: GlaukaSimilar?
  /// Galeria 2A: szkic z opinii doradcy (`origin: "advice"`) — nazwa doradcy do żetonu „via …” w karcie.
  public var via: String?
  /// Szkic z odpowiedzi rozmowy: karta nie bierze klawiatury i Enter jej nie wysyła, dopóki ktoś jej nie kliknie.
  public var fromReply = false
  /// Ile szkiców czeka w kolejce usługi za tym (widocznym) szkicem; 0 = nic nie czeka.
  public var waiting = 0
  /// Górna granica liczby czekających przyjmowanej z usługi (usługa trzyma najwyżej 5).
  public static let maxWaiting = 99

  public init(id: String, rev: Int = 1, lang: String = "en", origin: String = "talk", look: String? = nil,
              say: String = "", prompt: String, changed: [GlaukaTextRange] = [], to: Target? = nil, rows: [Row] = [],
              flags: [String] = [], marks: [GlaukaTextRange] = [], expiresAt: Double = 0) {
    self.id = id; self.rev = rev; self.lang = lang; self.origin = origin; self.look = look; self.say = say
    self.prompt = prompt; self.changed = changed; self.to = to; self.rows = rows; self.flags = flags; self.marks = marks
    self.expiresAt = expiresAt
  }

  /// Dekoder pobłażliwy: wymaga tylko `id` (niepusty napis) i `prompt` (napis). Reszta z wartościami domyślnymi,
  /// przycięta do limitów §13; złe wiersze i zakresy pomijane, nieznane pola pomijane. nil = nie da się pokazać.
  public static func decode(_ any: Any?) -> GlaukaDraft? {
    guard let o = any as? [String: Any], let id = o["id"] as? String, !id.isEmpty, id.count <= 64,
          let rawPrompt = o["prompt"] as? String else { return nil }
    let prompt = clip(rawPrompt, maxPrompt)
    guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let len = prompt.utf16.count
    var d = GlaukaDraft(id: id, prompt: prompt)
    d.rev = min(max(jsonInt(o["rev"]) ?? 1, 1), maxRev)
    if let l = o["lang"] as? String, l == "pl" || l == "en" { d.lang = l }
    if let g = o["origin"] as? String, g == "look" || g == "talk" || g == "advice" { d.origin = g }
    if let v = o["via"] as? String, !v.isEmpty { d.via = clip(v, 32) }
    d.fromReply = (o["fromReply"] as? Bool) == true
    d.waiting = min(max(jsonInt(o["waiting"]) ?? 0, 0), maxWaiting)
    if let lk = o["look"] as? String, lk == "image" || lk == "text" { d.look = lk }
    d.say = clip((o["say"] as? String) ?? "", maxSay)
    d.changed = ranges(o["changed"], length: len)
    d.marks = ranges(o["marks"], length: len)
    d.flags = ((o["flags"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty && $0.count <= 40 }
    var seen = Set<String>()
    d.rows = ((o["rows"] as? [Any]) ?? []).compactMap { raw -> Row? in
      guard let r = raw as? [String: Any], let aid = r["agentId"] as? String, !aid.isEmpty, !seen.contains(aid) else { return nil }
      seen.insert(aid)
      let reach = (r["reach"] as? String).map { knownReach.contains($0) ? $0 : "unknown" } ?? "ok"
      return Row(agentId: aid, name: (r["name"] as? String) ?? aid, group: (r["group"] as? String) ?? "done",
                 reach: reach, reachText: (r["reachText"] as? String) ?? "")
    }
    if let t = o["to"] as? [String: Any], let aid = t["agentId"] as? String, !aid.isEmpty {
      let name = (t["name"] as? String) ?? d.rows.first { $0.agentId == aid }?.name ?? aid
      d.to = Target(agentId: aid, name: name, reason: (t["reason"] as? String) ?? "picked",
                    reasonText: (t["reasonText"] as? String) ?? "")
    }
    d.expiresAt = jsonDouble(o["expiresAt"]) ?? 0
    d.notices = ((o["notices"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { GlaukaDraft.knownNotices.contains($0) }
    if d.notices.contains("recent-similar"), let sm = o["similar"] as? [String: Any], let at = jsonDouble(sm["at"]) {
      let agent = (sm["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      let project = (sm["project"] as? String) ?? ""
      if agent != nil || !project.isEmpty { d.similar = GlaukaSimilar(agent: agent, project: project, at: at) }
    }
    return d
  }

  static func clip(_ s: String, _ max: Int) -> String {
    s.count <= max ? s : String(s.prefix(max - 1)) + "…"
  }

  static func ranges(_ any: Any?, length: Int) -> [GlaukaTextRange] {
    ((any as? [Any]) ?? []).compactMap { raw -> GlaukaTextRange? in
      guard let p = raw as? [Any], p.count == 2, let a = jsonInt(p[0]), let b = jsonInt(p[1]) else { return nil }
      let s = max(0, min(a, length)), e = max(0, min(b, length))
      return e > s ? GlaukaTextRange(s, e) : nil
    }
  }

  public static let knownNotices: Set<String> = ["layer-changed", "recent-similar"]

  /// Linia synchronizacji pod promptem: „Close to what you sent Landing 52 min ago”. Bez cytatu cudzego promptu.
  public func similarSentence(now: Double) -> String? {
    guard let s = similar else { return nil }
    let who = GlaukaDraft.clip(s.agent ?? s.project, 40)
    let min = max(0, Int(((now - s.at) / 60_000).rounded(.down)))
    let ago: String
    if min < 1 { ago = "just now" } else if min < 60 { ago = "\(min) min ago" } else if min < 48 * 60 { ago = "\(min / 60) h ago" } else { ago = "\(min / 1440) days ago" }
    return "Close to what you sent \(who) \(ago)"
  }
  public static let layerChangedSentence = "Your style file changed outside the desk. Review it in Agent Gallery."

  /// Z7: bursztynowa linia pod promptem, gdy warstwa użyta w tej wersji zmieniła się poza biurkiem.
  public var noticeSentence: String? {
    notices.contains("layer-changed") ? GlaukaDraft.layerChangedSentence : nil
  }

  /// Zdanie pod promptem dla grup „nigdy sam” (projekt §10: w etapie 1 znak, nie blokada).
  public var flagSentence: String? {
    guard let f = flags.first else { return nil }
    let what: String
    switch f {
    case "push": what = "push"
    case "history": what = "rewrite history"
    case "deploy": what = "deploy"
    case "external": what = "send something outside this Mac"
    case "delete": what = "delete things"
    case "payment": what = "pay"
    case "permission": what = "change permissions"
    default: what = f
    }
    return "This asks to \(what). You are sending it yourself."
  }
}

// MARK: - migawka agentów (stan Send)

/// Pola wiersza z `GET /api/agents?monitor=1`, które liczą się do Send (projekt §13: aplikacja liczy sama).
public struct GlaukaReachSnapshot: Equatable, Sendable {
  public struct Row: Equatable, Sendable {
    public var group: String
    public var canPrompt: Bool?
    public var sessionId: String?
    public init(group: String, canPrompt: Bool? = nil, sessionId: String? = nil) {
      self.group = group; self.canPrompt = canPrompt; self.sessionId = sessionId
    }
  }
  public var rows: [String: Row]
  public init(rows: [String: Row] = [:]) { self.rows = rows }

  public static func decode(_ data: Data) -> GlaukaReachSnapshot? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    var out: [String: Row] = [:]
    for raw in (o["agents"] as? [Any]) ?? [] {
      guard let a = raw as? [String: Any], let id = a["id"] as? String, let g = a["group"] as? String else { continue }
      if jsonBool(a["closed"]) == true || jsonBool(a["empty"]) == true { continue }
      out[id] = Row(group: g, canPrompt: jsonBool(a["canPrompt"]), sessionId: a["sessionId"] as? String)
    }
    return GlaukaReachSnapshot(rows: out)
  }
}

/// Widoczny szkic usługi z `GET /api/agents` (pole `glaukaDraft`): identyfikator i numer wersji albo brak szkicu.
/// Zmienia się także bez tej karty (Send albo Discard na telefonie, szkic z rozmowy na telefonie).
public enum GlaukaDraftMark: Equatable, Sendable {
  case none
  case draft(id: String, rev: Int)

  /// nil = usługa bez tego pola (stara wersja): karta niczego nie zmienia.
  public static func decode(_ data: Data) -> GlaukaDraftMark? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], o.keys.contains("glaukaDraft") else { return nil }
    guard let d = o["glaukaDraft"] as? [String: Any] else { return GlaukaDraftMark.none }
    guard let id = d["id"] as? String, let rev = jsonInt(d["rev"]) else { return nil }
    return .draft(id: id, rev: rev)
  }
}

/// Co wiersz adresata pozwala zrobić teraz.
public enum GlaukaSendLight: Equatable, Sendable {
  /// Send zapalony.
  case ready
  /// Agent pracuje albo czeka na odpowiedź: „Send when it stops”.
  case waiting
  /// Nie da się wysłać (powód stały): Copy i „Open terminal”.
  case unreachable
  /// Agenta nie ma już w migawce.
  case gone
}

public enum GlaukaWireStyle: Equatable, Sendable {
  /// Ciągła, nieruchoma — gotowe.
  case solid
  /// Kropkowana — adresat pracuje.
  case dotted
  /// Ruchoma z jasnym punktem — wysyłka.
  case moving
  /// Szara, przerywana — adresat nieosiągalny albo zniknął.
  case ghost
}

public enum GlaukaDraftReach {
  static let fixedUnreachable: Set<String> = ["terminal-app", "other-terminal", "codex", "background", "unknown"]

  /// Stan Send wiersza: powód stały z usługi wygrywa; reszta z bieżącej migawki (`canPrompt`, `group`).
  public static func light(row: GlaukaDraft.Row, snapshot: GlaukaReachSnapshot?) -> GlaukaSendLight {
    if fixedUnreachable.contains(row.reach) { return .unreachable }
    guard let snap = snapshot, !snap.rows.isEmpty else {
      return row.reach == "ok" ? .ready : .waiting
    }
    guard let live = snap.rows[row.agentId] else { return .gone }
    if live.canPrompt == true { return .ready }
    if live.canPrompt == nil && row.reach == "ok" && live.group != "working" { return .ready }
    return .waiting
  }
}

// MARK: - automat karty

public enum GlaukaCardPhase: Equatable, Sendable {
  case closed
  /// Czeka na pierwszy szkic („Looking…”).
  case thinking
  case ready
  /// Poprawka w toku (model).
  case revising
  /// Send w toku (punkt biegnie po linii).
  case sending
  /// Zwinięta do wiersza „Sent” (1,5 s), potem zamknięta.
  case sent(text: String)
  /// Odłożona Esc: linia „Glauka · Draft for X · 2m · Open” i bursztynowa kropka.
  case parked
}

public enum GlaukaCardEffect: Equatable, Sendable {
  case target(draftId: String, agentId: String)
  case revise(draftId: String, message: String)
  case undo(draftId: String)
  /// `sig` = odcisk wersji i adresata pokazanych na karcie (`GlaukaDraft.sig`).
  case send(draftId: String, rev: Int, sig: String)
  case close(draftId: String, why: String)
  case copy(String)
  case openTerminal(agentId: String)
  /// Plik zrzutu do skasowania (po odpowiedzi modelu albo porzuceniu, projekt §10).
  case dropShot
}

/// Błąd trasy szkicu w języku karty (bez treści usługi).
public enum GlaukaDraftFailure: Error, Equatable, Sendable {
  case busy
  /// 409 `busy` ze zdaniem usługi w polu `text` (dopisek §13 z fali 3, addytywny).
  case busySaying(String)
  case gone
  case staleRev
  case maxVersions
  case badShot
  case noAgent
  case unavailable
  /// 503 `no-claude`: na tym Macu nie ma Claude Code; szkic nie wyszedł.
  case needsClaude
  case unreachable
  /// Z5: 403 `peer-unknown` — usługa nie ustaliła, że to właściciel; szkic zostaje otwarty.
  case notVerified
  case other

  /// 409 `busy`: usługa jeszcze pracuje nad poprzednią prośbą.
  public var isBusy: Bool {
    switch self {
    case .busy, .busySaying: return true
    default: return false
    }
  }

  public var sentence: String {
    switch self {
    case .busy: return "Glauka is still on the last one. Try again in a moment."
    case let .busySaying(t): return t
    case .gone: return "This draft is gone. Press the shortcut again."
    case .staleRev: return "The draft changed. Check it and send again."
    case .maxVersions: return "That's 8 versions. Undo or start again."
    case .badShot: return "I couldn't read that shot. Try again."
    case .noAgent: return "That agent is gone. Pick another one."
    case .unavailable: return "Glauka can't draft right now."
    case .needsClaude: return NeedsClaude.glaukaNothingSent
    case .unreachable: return "modularOS isn't answering."
    case .notVerified: return "modularOS couldn't confirm that was you. Try again."
    case .other: return "That didn't work."
    }
  }
}

/// Klawiatura w pętli Look (szlif Z2): panel karty jest kluczowy przez całą pętlę — „patrzy i słucha”, „Looking…”
/// i otwarta karta — żeby Enter i Esc nie trafiały do terminala właściciela. Sama linia odłożonego szkicu albo zdanie
/// pod wcięciem klawiatury nie biorą.
public enum GlaukaLoopKeyPolicy {
  public static func wantsKey(lookActive: Bool, cardOpen: Bool) -> Bool { lookActive || cardOpen }
  /// Karta z odpowiedzi rozmowy (`quiet`) przychodzi, gdy klawiatura jest już gdzie indziej: nie zabiera jej, dopóki
  /// użytkownik karty nie kliknie (inaczej Enter wpisany w terminalu trafiłby do karty).
  public static func wantsKey(lookActive: Bool, cardOpen: Bool, quiet: Bool) -> Bool {
    lookActive || (cardOpen && !quiet)
  }

  /// Zdarzenie wejścia w oknie modularOS, które monitor budzenia karty widzi (z `NSEvent.EventType` w aplikacji).
  public enum WakeEvent: Equatable, Sendable, CaseIterable { case leftMouseDown, rightMouseDown, otherMouseDown, keyDown }

  /// Czy zdarzenie budzi kartę z rozmowy (bierze klawiaturę i uzbraja Enter): wyłącznie lewy przycisk myszy w oknie karty.
  /// Klawisz nie budzi, bo panel karty dostaje klawiaturę także programowo (Look, oddanie klawiatury przez rozmowę),
  /// a Enter wpisany wtedy „w terminal” nie może wysłać. Prawy i środkowy przycisk to nie gest na karcie.
  public static func wakes(_ event: WakeEvent, inCard: Bool) -> Bool {
    inCard && event == .leftMouseDown
  }

  /// Okno modularOS, z którego przyszedł klawisz: karta pod wcięciem, okno postaci (lewa powierzchnia) albo inne
  /// (lista po prawej, Ustawienia, każde inne pole).
  public enum Source: Equatable, Sendable { case card, owl, other }

  /// Czy klawisz idzie do pętli Look i szkicu. Karta: każdy. Okno postaci: przy pętli na lewej powierzchni. Inne okno:
  /// wyłącznie Esc bez modyfikatorów przy trwającym Look, bo linia obiecuje `esc cancel`, a fokus mógł zostać w innym
  /// polu; Esc tylko anuluje i niczego nie wysyła. Enter (wysyłka) nigdy nie przechodzi z innego okna.
  public static func routes(keyCode: UInt16, modifiers: Bool, source: Source, loopShown: Bool, lookActive: Bool) -> Bool {
    switch source {
    case .card: return true
    case .owl where loopShown: return true
    default: return lookActive && keyCode == 53 && !modifiers
    }
  }

  /// Esc także z innego programu (skrót globalny) tylko przy pytaniu o sekret na zrzucie: pytanie stoi, dopóki ktoś
  /// nie odpowie, a fokus zostaje zwykle w programie, z którego zrobiono zrzut. Skrót zdejmowany z końcem pytania.
  public static func escapeEverywhere(_ phase: GlaukaLookPhase) -> Bool {
    if case .askingSecret = phase { return true }
    return false
  }
}

/// Podpowiedź linii „patrzy i słucha” (Z2d), ze skrótem z ustawień.
public enum GlaukaLookHint {
  public static func line(lookKey: String) -> String { "\(lookKey) again or ↵ sends · esc cancels" }
  /// Szlif 16: w „Transcribing…” nic już nie wysyła — zostaje tylko „esc”, bez fali.
  public static func line(lookKey: String, phase: GlaukaLookPhase) -> String {
    phase == .transcribing ? "Transcribing… esc" : line(lookKey: lookKey)
  }
  public static func showsWave(_ phase: GlaukaLookPhase) -> Bool { phase != .transcribing }
  /// Szlif 11: linia w czasie czekania na odpowiedź — z wybranym doradcą „Looking… · First principles”.
  public static func waiting(advisor: String?) -> String {
    guard let a = advisor?.trimmingCharacters(in: .whitespaces), !a.isEmpty else { return "Looking…" }
    return "Looking… · \(a)"
  }
}

/// Szlif 11: dokąd idzie Look. Wybrana komora inna niż Glauka = opinia doradcy (temat „look”), nie szkic.
public enum GlaukaLookRoute: Equatable, Sendable {
  case draft
  case opinion(advisorId: String)
  public static func pick(perspectiveId: String?) -> GlaukaLookRoute {
    guard let id = perspectiveId, !id.isEmpty, id != Advisor.hostId else { return .draft }
    return .opinion(advisorId: id)
  }
}

/// Klawisz wciśnięty na karcie szkicu, odczytany z `NSEvent` w aplikacji (`GlaukaLoopKeyRoute.cardKey`).
public struct GlaukaCardKey: Equatable, Sendable {
  public var keyCode: UInt16
  public var isRepeat: Bool
  public var command: Bool
  /// Pole poprawki jest puste (Enter wysyła, a nie zamawia poprawkę).
  public var editEmpty: Bool
  public init(keyCode: UInt16, isRepeat: Bool = false, command: Bool = false, editEmpty: Bool = true) {
    self.keyCode = keyCode; self.isRepeat = isRepeat; self.command = command; self.editEmpty = editEmpty
  }

  /// Pole poprawki bez treści (same spacje i nowe linie też): Enter należy wtedy do karty i przechodzi przez jej
  /// bezpieczniki, a nie przez pole, które wysłałoby z pominięciem `enterKey`.
  public static func noteEmpty(_ edit: String) -> Bool {
    edit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// `editEmpty` dla klawisza: Enter liczy pole bez spacji (`noteEmpty`), ⌘C i ⌘Z — pole dosłownie puste, więc przy
  /// samych spacjach kopiują i cofają tekst w polu, a nie szkic.
  public static func editEmpty(keyCode: UInt16, edit: String) -> Bool {
    keyCode == 36 || keyCode == 76 ? noteEmpty(edit) : edit.isEmpty
  }
}

public struct GlaukaDraftCard: Equatable, Sendable {
  public static let sentMs: Double = 1_500
  /// Bezpiecznik Entera (Z2c): przez tyle ms od przyjścia szkicu albo poprawki Enter z klawiatury nie wysyła.
  public static let enterGuardMs: Double = 600
  /// Galeria 1A (projekt §1.2): 6 s (było 3 s), żeby odpowiedź na uwagę dało się zauważyć.
  public static let highlightMs: Double = GlaukaReplyStyle.highlightMs
  public static let parkMs: Double = 5 * 60_000
  public static let parkWaitingMs: Double = 30 * 60_000
  public static let jumpMs: Double = 200
  /// Z15: tyle ms po przepięciu widać szarą linię do poprzedniego adresata (makieta 03·3).
  public static let ghostMs: Double = 1_200

  public private(set) var phase: GlaukaCardPhase = .closed
  public private(set) var draft: GlaukaDraft? {
    didSet { if let id = draft?.id, !shownIds.contains(id) { shownIds.append(id); if shownIds.count > 16 { shownIds.removeFirst() } } }
  }
  /// Szkice, które ta karta już pokazała: zamknięty na Macu (Send, Copy, Esc, wygaśnięcie) nie wraca z migawki usługi.
  public private(set) var shownIds: [String] = []
  /// Adresat w karcie (optymistycznie przy przepięciu, zanim usługa odpowie).
  public private(set) var selected: String?
  /// Przepięcie wysłane do usługi i jeszcze niepotwierdzone: Send czeka, a odmowa przepięcia wraca do adresata usługi.
  public private(set) var targetPending: String?
  public private(set) var snapshot: GlaukaReachSnapshot?
  /// Zdanie pod kartą (odmowa, błąd trasy), do następnej akcji.
  public private(set) var note: String?
  public private(set) var highlightUntil: Double = 0
  public private(set) var parkedAt: Double?
  public private(set) var phaseAt: Double = 0
  /// Ostatnie przepięcie (linia przeskakuje w 0,2 s).
  public private(set) var jumpedAt: Double = 0
  /// Adresat sprzed ostatniego przepięcia (Z15: szara kropkowana linia zostaje do niego przez `ghostMs`).
  public private(set) var previous: String?
  /// Ostatnia poprawka od właściciela (pole „Tell Glauka what to change” po wysłaniu pokazuje ją szarym).
  public private(set) var lastEdit: String?
  /// Chwila przyjścia szkicu albo poprawki (bezpiecznik Entera).
  public private(set) var readyAt: Double = 0
  /// Szkic z odpowiedzi rozmowy: karta stoi, ale nie bierze klawiatury i Enter jej nie wysyła, dopóki użytkownik jej nie
  /// kliknie (`wake`). Klik w Send działa od razu.
  public private(set) var quiet = false
  /// Enter z klawiatury może wysłać. Fałsz na cichej karcie i po nowej wersji z rozmowy na karcie, która już ma
  /// klawiaturę: klawiatura i notatka w polu poprawki zostają, ale wysyłka Enterem czeka na ponowne kliknięcie karty.
  /// „Enter nie wysyła” i „karta nie bierze klawiatury” to dwie osobne rzeczy (`quiet` ⇒ `!enterArmed`).
  public private(set) var enterArmed = true
  /// Następny szkic z kolejki usługi po wysłaniu: staje jako nowa karta, gdy zwinie się wiersz „Sent”.
  public private(set) var pendingNext: GlaukaDraft?
  /// Numer ostatniej prośby o szkic (`begin`); odpowiedź na wcześniejszą prośbę jest spóźniona.
  public private(set) var request = 0
  /// Prośba zamknięta Esc w „Looking…”: jej odpowiedź nie otwiera karty.
  public private(set) var cancelledRequest: Int?
  /// Prośba, którą usługa odbiła jako zajętą (409), bo trwała jeszcze poprzednia.
  public private(set) var busyRequest: Int?

  public init() {}

  /// Dyskretny znak w linii klawiszy, że w kolejce czekają kolejne szkice: „+1 waiting”, „+3 waiting”.
  public var waitingLabel: String? {
    guard let n = draft?.waiting, n > 0, notchDraftId != nil else { return nil }
    return "+\(n) waiting"
  }

  public var isOpen: Bool {
    switch phase { case .closed, .parked: return false; default: return true }
  }

  public var target: GlaukaDraft.Row? {
    guard let d = draft, let s = selected else { return nil }
    return d.rows.first { $0.agentId == s }
  }

  public func light(_ row: GlaukaDraft.Row) -> GlaukaSendLight {
    GlaukaDraftReach.light(row: row, snapshot: snapshot)
  }

  public var sendLight: GlaukaSendLight? { target.map(light) }

  public var wire: GlaukaWireStyle? {
    guard let t = target else { return nil }
    if phase == .sending { return .moving }
    switch light(t) {
    case .ready: return .solid
    case .waiting: return .dotted
    case .unreachable, .gone: return .ghost
    }
  }

  /// Z15: poprzedni adresat, do którego jeszcze wisi szara linia (nil po `ghostMs` albo bez przepięcia).
  public func ghostTarget(now: Double) -> String? {
    guard let p = previous, p != selected, now >= jumpedAt, now - jumpedAt < GlaukaDraftCard.ghostMs,
          draft?.rows.contains(where: { $0.agentId == p }) == true else { return nil }
    return p
  }

  /// Szkic, który karta teraz pokazuje albo trzyma odłożony pod wcięciem (nil po wysłaniu, Copy i zamknięciu).
  public var notchDraftId: String? {
    switch phase {
    case .closed, .sent: return nil
    default: return draft?.id
    }
  }

  public var canUndo: Bool { (draft?.rev ?? 1) > 1 && phase == .ready }
  public var versionLabel: String? {
    guard let d = draft, d.rev > 1 else { return nil }
    return "v\(d.rev) · Undo ⌘Z"
  }

  public func highlighted(now: Double) -> [GlaukaTextRange] {
    now < highlightUntil ? (draft?.changed ?? []) : []
  }

  /// Runda 3 (ruch): podświetlenie zmian gaśnie przez ostatnie `highlightFadeMs` (1 → 0), zamiast zniknąć skokiem.
  public static let highlightFadeMs: Double = GlaukaReplyStyle.highlightFadeMs

  public func highlightAlpha(now: Double) -> Double {
    guard now < highlightUntil else { return 0 }
    return min(1, max(0, (highlightUntil - now) / GlaukaDraftCard.highlightFadeMs))
  }

  /// Linia odłożonego szkicu: „Glauka · Draft for Docs · 2m · Open”; adresat pracuje → „… · waits for it to stop · Open”.
  public func parkedLine(now: Double) -> String? {
    guard phase == .parked, let d = draft, let at = parkedAt else { return nil }
    let name = target?.name ?? d.to?.name
    let m = max(0, Int((now - at) / 60_000))
    // Z17c: przy pracującym adresacie zamiast wieku szkicu — na co czeka.
    let when = sendLight == .waiting ? "waits for it to stop" : (m == 0 ? "now" : "\(m)m")
    return "Glauka · " + (name.map { "Draft for \($0)" } ?? "Draft") + " · \(when) · Open"
  }

  // MARK: zdarzenia

  /// Pętla ruszyła (⌥V albo prośba „tell Docs to…”): „Looking…”. Zwraca numer prośby, który kontroler podaje
  /// z odpowiedzią (`received(_:now:request:)`, `failed(_:now:request:)`).
  @discardableResult
  public mutating func begin(now: Double) -> Int {
    request += 1
    phase = .thinking
    phaseAt = now
    note = nil
    return request
  }

  /// Odpowiedź na prośbę, której karta już nie czeka: zamknięta Esc w „Looking…” albo zastąpiona nowszą.
  /// nil = odpowiedź na bieżącą prośbę.
  public func stale(_ r: Int?) -> Bool {
    let r = r ?? request
    return r != request || r == cancelledRequest
  }

  /// Szkic z usługi w odpowiedzi na prośbę `request` (nil = bieżąca). Spóźniona odpowiedź karty nie otwiera: szkic,
  /// który usługa dla niej założyła, nikomu by się nie pokazał, więc zostaje zamknięty jak przy `skipped`. Wyjątek:
  /// nowsza prośba odbiła się jako zajęta właśnie przez tę, więc jej szkic jest tym, na który użytkownik czeka; staje
  /// jako odłożony (linia z Open), jak szkic znaleziony w usłudze.
  @discardableResult
  public mutating func received(_ d: GlaukaDraft, now: Double, request r: Int?) -> [GlaukaCardEffect] {
    guard stale(r) else { return received(d, now: now) }
    if let mine = draft, mine.id == d.id, notchDraftId != nil { return d.rev > mine.rev ? [.undo(draftId: d.id)] : [] }
    if let r, r != cancelledRequest, r < request, busyRequest == request, parkFound(d, now: now) {
      busyRequest = nil
      return []
    }
    return [.close(draftId: d.id, why: "discard")]
  }

  /// Błąd w odpowiedzi na prośbę `request` (nil = bieżąca); spóźniony błąd nie zmienia karty.
  public mutating func failed(_ f: GlaukaDraftFailure, now: Double, request r: Int?) -> [GlaukaCardEffect] {
    if stale(r) { return [] }
    if phase == .thinking, f.isBusy { busyRequest = request }
    return failed(f, now: now)
  }

  /// Szkic z usługi (nowy, poprawka, przepięcie, undo).
  @discardableResult
  public mutating func received(_ d: GlaukaDraft, now: Double) -> [GlaukaCardEffect] {
    let revised = draft.map { $0.id == d.id && d.rev > $0.rev } ?? false
    let first = draft?.id != d.id
    // Szkic z odpowiedzi rozmowy przychodzi, gdy użytkownik pisze gdzie indziej: pierwszy szkic, karta jeszcze nie
    // kliknięta albo odłożona czeka na klik (`quiet`). Nowa wersja na otwartej karcie, która ma już klawiaturę (człowiek
    // mógł zacząć notatkę poprawki), klawiatury nie zabiera: rozbraja tylko Enter do ponownego kliknięcia, bo zmiany
    // nikt jeszcze nie widział. Poprawka zamówiona na samej karcie (`revising`), przepięcie i Undo stanu nie zmieniają;
    // szkic spoza rozmowy przychodzi zwykły.
    if d.fromReply && phase != .revising && (first || revised) {
      let holdsKeyboard = !first && !quiet && isOpen
      if !holdsKeyboard { quiet = true }
      enterArmed = false
    } else if first {
      quiet = false
      enterArmed = true
    }
    draft = d
    selected = d.to?.agentId ?? (first ? nil : selected)
    if let s = selected, !d.rows.contains(where: { $0.agentId == s }) { selected = nil }
    // Każdy widok szkicu z usługi niesie jej adresata (`to`): karta pokazuje jego, przepięcie przestaje czekać.
    targetPending = nil
    if revised, !d.changed.isEmpty { highlightUntil = now + GlaukaDraftCard.highlightMs }
    if phase != .parked { phase = .ready }
    phaseAt = now
    readyAt = now
    note = nil
    // Odpowiedź modelu przyszła: plik zrzutu nie jest już potrzebny (§10).
    return first && d.origin == "look" ? [.dropShot] : []
  }

  /// Odpowiedź rozmowy pominięta, bo pytanie przerwano (esc stop, ×, New chat). Szkic, który usługa zdążyła dla niej
  /// założyć, nikomu by się nie pokazał, a każda następna prośba słyszałaby „a draft is already under the notch”: zamknij
  /// go. Gdy to szkic tej karty (nowa wersja z „do it”), karta zostaje, a usługa cofa wersję, której nikt nie zobaczył.
  public func skipped(_ reply: GlaukaPlanReply) -> [GlaukaCardEffect] {
    // Szkic, który usługa ustawiła dla tej odpowiedzi w kolejce, też nikomu by się nie pokazał: wypada z kolejki.
    // Nowa wersja szkicu, który już czekał (rev > 1), zostaje: czekał przed tym pytaniem.
    if let h = reply.glauka?.heldPrompt, let id = h.draftId, h.rev == 1 { return [.close(draftId: id, why: "discard")] }
    guard let d = reply.glauka?.draft else { return [] }
    if let mine = draft, mine.id == d.id, notchDraftId != nil {
      return d.rev > mine.rev ? [.undo(draftId: d.id)] : []
    }
    return [.close(draftId: d.id, why: "discard")]
  }

  /// Usługa trzyma szkic, którego karta nie pokazuje (np. odpowiedź pominięta po przerwaniu): karta pokazuje go jako
  /// odłożony (linia z Open), cichy i z rozbrojonym Enterem, bo nikt go jeszcze nie widział. Karta w trakcie pracy
  /// (Looking…, poprawka, wysyłka) albo otwarta z innym szkicem zostaje nietknięta. true = pokazany.
  @discardableResult
  public mutating func parkFound(_ d: GlaukaDraft, now: Double) -> Bool {
    if notchDraftId == d.id { return false }
    guard phase == .closed || phase == .parked || { if case .sent = phase { return true } else { return false } }() else {
      return false
    }
    draft = d
    selected = d.to?.agentId
    targetPending = nil
    phase = .parked
    parkedAt = now
    phaseAt = now
    readyAt = now
    quiet = true
    enterArmed = false
    note = nil
    return true
  }

  /// Następny szkic z kolejki usługi (po wysłaniu, odrzuceniu albo wygaśnięciu widocznego) staje jako NOWA karta: cicha,
  /// z rozbrojonym Enterem jak karta, która przyszła sama (wysyła klik w Send albo Enter po kliknięciu karty), bez notatki,
  /// zdania, podświetlenia i poprzedniego adresata. Przyjmuje go tylko karta pusta albo odłożona z tym szkicem, który
  /// właśnie odszedł (`after`); karta w trakcie pracy albo z innym szkicem zostaje nietknięta. true = pokazany.
  @discardableResult
  public mutating func arrive(_ d: GlaukaDraft, after closedId: String?, now: Double) -> Bool {
    switch phase {
    case .closed: break
    case .parked where closedId != nil && draft?.id == closedId: break
    default: return false
    }
    if d.id == closedId { return false }
    draft = d
    selected = d.to?.agentId
    if let s = selected, !d.rows.contains(where: { $0.agentId == s }) { selected = nil }
    targetPending = nil
    phase = .ready
    phaseAt = now
    readyAt = now
    parkedAt = nil
    quiet = true
    enterArmed = false
    note = nil
    lastEdit = nil
    highlightUntil = 0
    previous = nil
    jumpedAt = 0
    pendingNext = nil
    return true
  }

  /// `draft/get` po odpowiedzi z promptem w kolejce: ta sama karta dostaje tylko nową liczbę czekających (klawiatura,
  /// notatka i stan zostają); szkicu, którego karta nie pokazuje, dotyczy `parkFound`. true = zmiana.
  @discardableResult
  public mutating func queueSeen(_ d: GlaukaDraft, now: Double) -> Bool {
    if var mine = draft, mine.id == d.id, notchDraftId != nil {
      guard mine.waiting != d.waiting else { return false }
      mine.waiting = d.waiting
      draft = mine
      return true
    }
    return parkFound(d, now: now)
  }

  public mutating func failed(_ f: GlaukaDraftFailure, now: Double) -> [GlaukaCardEffect] {
    note = f.sentence
    phaseAt = now
    // Usługa nie potwierdziła przepięcia: karta wraca do adresata, którego usługa ma u siebie.
    if targetPending != nil {
      targetPending = nil
      previous = nil
      selected = draft?.to?.agentId
      if let s = selected, draft?.rows.contains(where: { $0.agentId == s }) != true { selected = nil }
    }
    switch phase {
    case .thinking:
      phase = .closed
      return [.dropShot]
    case .revising, .sending:
      phase = .ready
    default: break
    }
    if f == .gone {
      phase = .closed
      draft = nil
    }
    return []
  }

  public mutating func snapshot(_ s: GlaukaReachSnapshot) { snapshot = s }

  /// Co zrobić po zmianie widocznego szkicu w usłudze, której ta karta nie zamawiała.
  public enum RemoteStep: Equatable, Sendable { case none, fetch }

  /// Szkic zmienił się poza tą kartą (telefon). Szkic, którego usługa już nie trzyma, znika z karty bez zdania; inny szkic
  /// albo nowa wersja tego samego = pobierz widoczny (`draft/get`); szkic, którego karta nigdy nie pokazała, staje jako cichy.
  /// Karta w trakcie pracy (Looking…, poprawka, wysyłka, wiersz „Sent”) zostaje nietknięta: odpowie jej własna trasa.
  public mutating func remote(_ mark: GlaukaDraftMark, now: Double) -> RemoteStep {
    switch phase {
    case .ready, .parked, .closed: break
    default: return .none
    }
    let gone = { (c: inout GlaukaDraftCard) in
      c.phase = .closed; c.draft = nil; c.note = nil; c.parkedAt = nil; c.pendingNext = nil; c.phaseAt = now
    }
    switch mark {
    case .none:
      if notchDraftId != nil { gone(&self) }
      return .none
    case let .draft(id, rev):
      if let mine = notchDraftId {
        if mine != id { gone(&self); return .fetch }
        return draft?.rev == rev ? .none : .fetch
      }
      return shownIds.contains(id) ? .none : .fetch
    }
  }

  /// Klik w wiersz albo ↑↓: przepięcie (bez modelu). Ten sam wiersz = nic.
  public mutating func pick(_ agentId: String, now: Double) -> [GlaukaCardEffect] {
    guard phase == .ready, let d = draft, agentId != selected, d.rows.contains(where: { $0.agentId == agentId }) else { return [] }
    previous = selected
    selected = agentId
    targetPending = agentId
    jumpedAt = now
    note = nil
    return [.target(draftId: d.id, agentId: agentId)]
  }

  /// ↑ (-1) / ↓ (+1): następny wiersz, także nieosiągalny (pokazuje powód).
  public mutating func move(_ delta: Int, now: Double) -> [GlaukaCardEffect] {
    guard let d = draft, !d.rows.isEmpty else { return [] }
    let idx = d.rows.firstIndex { $0.agentId == selected } ?? (delta > 0 ? -1 : d.rows.count)
    let next = min(max(idx + delta, 0), d.rows.count - 1)
    return pick(d.rows[next].agentId, now: now)
  }

  public mutating func revise(_ message: String, now: Double) -> [GlaukaCardEffect] {
    let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard phase == .ready, let d = draft, !m.isEmpty else { return [] }
    if d.rev >= GlaukaDraft.maxRev { note = GlaukaDraftFailure.maxVersions.sentence; return [] }
    phase = .revising
    phaseAt = now
    lastEdit = m
    note = nil
    return [.revise(draftId: d.id, message: m)]
  }

  public mutating func undo(now: Double) -> [GlaukaCardEffect] {
    guard canUndo, let d = draft else { return [] }
    note = nil
    return [.undo(draftId: d.id)]
  }

  /// Enter z klawiatury: nigdy przy powtórzeniu klawisza, nigdy przed kliknięciem karty z rozmowy (cichej albo z nową
  /// wersją z rozmowy, `enterArmed`), i nie przez pierwsze 600 ms od przyjścia szkicu albo poprawki (Enter wciśnięty
  /// „na zapas” w terminalu nie wysyła). Przycisk Send idzie prosto do `send`.
  public mutating func enterKey(isRepeat: Bool, now: Double) -> [GlaukaCardEffect] {
    guard !isRepeat, enterArmed, now - readyAt >= GlaukaDraftCard.enterGuardMs else { return [] }
    return send(now: now)
  }

  /// Użytkownik kliknął kartę (lewy przycisk w oknie karty): od tej chwili karta bierze klawiaturę, a Enter wysyła.
  public mutating func wake() {
    quiet = false
    enterArmed = true
  }

  /// Czy klawisz należy do karty (Esc obsługuje pętla osobno). Pozostałe idą do pola poprawki.
  public static func owns(_ k: GlaukaCardKey) -> Bool {
    switch k.keyCode {
    case 36, 76: return k.editEmpty
    case 126, 125: return true
    case 8, 6: return k.command && k.editEmpty
    default: return false
    }
  }

  /// Klawisz na karcie: Enter (`enterKey`, z jego bezpiecznikami), ↑↓ przepięcie, ⌘C kopia, ⌘Z cofnięcie.
  public mutating func key(_ k: GlaukaCardKey, now: Double) -> [GlaukaCardEffect] {
    guard GlaukaDraftCard.owns(k) else { return [] }
    switch k.keyCode {
    case 36, 76: return enterKey(isRepeat: k.isRepeat, now: now)
    case 126: return move(-1, now: now)
    case 125: return move(1, now: now)
    case 8: return copy(now: now)
    default: return undo(now: now)
    }
  }

  /// Enter albo Send: tylko przy zapalonym Send.
  public mutating func send(now: Double) -> [GlaukaCardEffect] {
    guard phase == .ready, let d = draft, let t = target else { return [] }
    switch light(t) {
    case .ready where targetPending != nil:
      // Usługa jeszcze nie potwierdziła przepięcia: wysyłka czeka, żeby nie poszła do poprzedniego adresata.
      note = "Switching to \(t.name)… Send again in a moment."
    case .ready:
      phase = .sending
      phaseAt = now
      note = nil
      return [.send(draftId: d.id, rev: d.rev, sig: GlaukaDraft.sig(id: d.id, rev: d.rev, agentId: t.agentId, prompt: d.prompt))]
    case .waiting:
      note = "\(t.name) is working. Send lights up when it stops."
    case .unreachable:
      note = t.reachText.isEmpty ? "Glauka can't type there. Copy it." : t.reachText
    case .gone:
      note = GlaukaDraftFailure.noAgent.sentence
    }
    return []
  }

  public mutating func sendResult(sent: Bool, text: String, next: GlaukaDraft? = nil, now: Double) -> [GlaukaCardEffect] {
    guard phase == .sending, let d = draft else { return [] }
    phaseAt = now
    if sent {
      phase = .sent(text: text.isEmpty ? "Sent" : text)
      pendingNext = next.flatMap { $0.id == d.id ? nil : $0 }
      return []
    }
    phase = .ready
    note = text.isEmpty ? "\(target?.name ?? "The agent") didn't take it." : text
    _ = d
    return []
  }

  /// ⌘C: cały prompt do schowka, karta się zamyka.
  public mutating func copy(now: Double) -> [GlaukaCardEffect] {
    guard isOpen || phase == .parked, let d = draft, phase != .sending else { return [] }
    phase = .closed
    phaseAt = now
    draft = nil
    return [.copy(d.prompt), .close(draftId: d.id, why: "copied")]
  }

  /// Esc: karta znika, szkic odłożony (linia i bursztynowa kropka). Esc w „Looking…” anuluje wszystko. Usługa przy
  /// czekającej kolejce traktuje esc jako odrzucenie i oddaje następny szkic (`arrive`). `park` = odłożenie bez
  /// odrzucenia (⌥V przy otwartej karcie): usługa trzyma szkic także przy czekającej kolejce.
  public mutating func escape(now: Double, park: Bool = false) -> [GlaukaCardEffect] {
    switch phase {
    case .thinking:
      phase = .closed
      cancelledRequest = request
      return [.dropShot]
    case .ready, .revising:
      guard let d = draft else { phase = .closed; return [] }
      phase = .parked
      parkedAt = now
      phaseAt = now
      return [.close(draftId: d.id, why: park ? "park" : "esc")]
    default:
      return []
    }
  }

  /// „Open” na linii odłożonego szkicu.
  public mutating func reopen(now: Double) {
    guard phase == .parked, draft != nil else { return }
    phase = .ready
    phaseAt = now
    parkedAt = nil
  }

  public mutating func discard(now: Double) -> [GlaukaCardEffect] {
    guard let d = draft else { phase = .closed; return [] }
    phase = .closed
    draft = nil
    return [.close(draftId: d.id, why: "discard"), .dropShot]
  }

  public func openTerminal() -> [GlaukaCardEffect] {
    guard let t = target else { return [] }
    return [.openTerminal(agentId: t.agentId)]
  }

  /// Takt: zwinięcie „Sent” po 1,5 s, wygaśnięcie odłożonego szkicu (5 min, 30 min przy pracującym adresacie).
  public mutating func tick(now: Double) -> [GlaukaCardEffect] {
    if case .sent = phase, now - phaseAt >= GlaukaDraftCard.sentMs {
      phase = .closed
      draft = nil
      if let n = pendingNext { arrive(n, after: nil, now: now) }
      pendingNext = nil
      return []
    }
    if phase == .parked, let at = parkedAt {
      let limit = sendLight == .waiting ? GlaukaDraftCard.parkWaitingMs : GlaukaDraftCard.parkMs
      if now - at >= limit {
        phase = .closed
        draft = nil
        parkedAt = nil
        return [.dropShot]
      }
    }
    return []
  }
}

// MARK: - prośba ze słów (projekt §2: „tell Docs to…” w rozmowie przy sowie trafia do tej samej karty)

public enum GlaukaDraftIntent {
  private static let re = try? NSRegularExpression(
    pattern: #"^\s*(tell|ask|have|get)\s+\S+(\s+\S+){0,2}\s+to\s+\S|^\s*(powiedz|każ|kaz|poproś|popros|napisz do)\s+\S+"#,
    options: [.caseInsensitive])

  /// Wiadomość jest poleceniem dla agenta („Tell Docs to fix…”, „Powiedz Docs, żeby…”).
  public static func matches(_ message: String) -> Bool {
    guard let re else { return false }
    return re.firstMatch(in: message, range: NSRange(location: 0, length: (message as NSString).length)) != nil
  }
}
