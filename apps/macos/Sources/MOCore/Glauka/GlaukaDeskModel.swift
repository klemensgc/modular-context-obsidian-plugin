// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §7, §13; makieta 06, lewy kadr): model okna „Glauka's desk”.
// Zakładka Prompt: trzy warstwy z `POST /api/glauka/prompt` (Rules tylko do wglądu, Character i Your style z edycją
// w miejscu, licznik bajtów do limitu, znak „fallback”), lista wersji z Restore. Zakładka Sent: `POST /api/glauka/sent`.
// Zdanie licznika „Model calls · N of 60 this hour · D of 800 today” (`footer`) zostaje w modelu; okno go nie rysuje, bo licznik
// wywołań z kategoriami stoi w Settings › Models (`ModelsPane`). Usługa nie zna wersji bazowej edycji, więc konflikt z dyskiem
// liczy aplikacja: przed zapisem świeży `get`; gdy treść na dysku ≠ ta, od której zaczęła się edycja → wybór „moja
// wersja / z dysku”. Walidacja lokalna jak w usłudze (limit bajtów, znaki sterujące) — zapis za duży nie wychodzi.
// Bez AppKit; czyste typy (testy: GlaukaDeskModelTests).
import Foundation

// MARK: - dane z usługi

public struct GlaukaPromptLayer: Equatable, Sendable {
  public var id: String
  public var editable: Bool
  public var text: String
  public var path: String?
  public var bytes: Int
  public var max: Int
  public var fallback: Bool
  /// Z7: plik różni się od pieczęci biurka (edycja w innym edytorze). Warstwa działa, ale zmiana nie jest cicha.
  public var changedOutside: Bool

  public init(id: String, editable: Bool, text: String, path: String? = nil, bytes: Int, max: Int, fallback: Bool,
              changedOutside: Bool = false) {
    self.id = id; self.editable = editable; self.text = text; self.path = path; self.bytes = bytes; self.max = max
    self.fallback = fallback; self.changedOutside = changedOutside
  }

  /// „1 · Rules”, „2 · Character — Glauka”, „3 · Your style” (makieta 06).
  public var title: String {
    switch id {
    case "rules": return "1 · Rules"
    case "character": return "2 · Character — Glauka"
    case "style": return "3 · Your style"
    default: return id
    }
  }

  /// Podpis obok tytułu: plik albo „from code · read only”.
  public var note: String {
    if !editable { return "from code · read only" }
    return path.map { ($0 as NSString).lastPathComponent } ?? (id == "character" ? "persona.md" : "style.md")
  }

  static func decode(_ v: Any?) -> GlaukaPromptLayer? {
    guard let o = v as? [String: Any], let id = o["id"] as? String, let text = o["text"] as? String else { return nil }
    return GlaukaPromptLayer(id: id, editable: jsonBool(o["editable"]) ?? false, text: text, path: o["path"] as? String,
                             bytes: jsonInt(o["bytes"]) ?? GlaukaDeskText.bytes(text), max: jsonInt(o["max"]) ?? 0,
                             fallback: jsonBool(o["fallback"]) ?? false,
                             changedOutside: (jsonBool(o["editable"]) ?? false) && (jsonBool(o["changedOutside"]) ?? false))
  }
}

public struct GlaukaPromptVersion: Equatable, Sendable, Identifiable {
  public var id: String
  public var layer: String
  /// ms od epoki.
  public var at: Double
  public var bytes: Int

  public init(id: String, layer: String, at: Double, bytes: Int) { self.id = id; self.layer = layer; self.at = at; self.bytes = bytes }

  public var layerTitle: String { layer == "character" ? "Character" : layer == "style" ? "Your style" : layer }

  static func decode(_ v: Any?) -> GlaukaPromptVersion? {
    guard let o = v as? [String: Any], let id = o["id"] as? String, let layer = o["layer"] as? String else { return nil }
    let at = (o["at"] as? NSNumber)?.doubleValue ?? 0
    return GlaukaPromptVersion(id: id, layer: layer, at: at, bytes: jsonInt(o["bytes"]) ?? 0)
  }
}

public struct GlaukaModelCalls: Equatable, Sendable {
  public var hour: Int
  public var limit: Int
  public var week: Int
  /// Wywołania od lokalnej północy i twardy limit dobowy (`calls.day`, `calls.dayLimit` z usługi; Odbiór 2 #14).
  public var day: Int
  public var dayLimit: Int
  public init(hour: Int, limit: Int, week: Int, day: Int = 0, dayLimit: Int = 400) {
    self.hour = hour; self.limit = limit; self.week = week; self.day = day; self.dayLimit = dayLimit
  }

  public var footer: String { "Model calls · \(hour) of \(limit) this hour · \(day) of \(dayLimit) today" }
  /// Stan limitu: godzinowy albo dobowy (wtedy usługa i tak odpowie 429 `calls-limit`).
  public var atLimit: Bool { (limit > 0 && hour >= limit) || (dayLimit > 0 && day >= dayLimit) }
}

public struct GlaukaPromptSnapshot: Equatable, Sendable {
  public var layers: [GlaukaPromptLayer]
  public var versions: [GlaukaPromptVersion]
  public var calls: GlaukaModelCalls
  public var dir: String

  public init(layers: [GlaukaPromptLayer], versions: [GlaukaPromptVersion], calls: GlaukaModelCalls, dir: String) {
    self.layers = layers; self.versions = versions; self.calls = calls; self.dir = dir
  }

  public func layer(_ id: String) -> GlaukaPromptLayer? { layers.first { $0.id == id } }

  /// `~/.modular-context/autopilot` zamiast pełnej ścieżki domowej w stopce (Z18c: długa skracana od środka).
  public var dirDisplay: String { GlaukaDeskText.shortPath(dir, home: NSHomeDirectory(), max: 60) }

  public static func decode(_ o: [String: Any]) -> GlaukaPromptSnapshot? {
    guard let ls = o["layers"] as? [Any] else { return nil }
    let layers = ls.compactMap(GlaukaPromptLayer.decode)
    guard !layers.isEmpty else { return nil }
    let versions = ((o["versions"] as? [Any]) ?? []).compactMap(GlaukaPromptVersion.decode)
    let c = o["calls"] as? [String: Any] ?? [:]
    let calls = GlaukaModelCalls(hour: jsonInt(c["hour"]) ?? 0, limit: jsonInt(c["limit"]) ?? 60, week: jsonInt(c["week"]) ?? 0,
                                 day: jsonInt(c["day"]) ?? 0, dayLimit: jsonInt(c["dayLimit"]) ?? 400)
    return GlaukaPromptSnapshot(layers: layers, versions: versions, calls: calls, dir: (o["dir"] as? String) ?? "")
  }
}

public struct GlaukaSentItem: Equatable, Sendable, Identifiable {
  public var at: Double
  public var to: String
  public var origin: String
  public var outcome: String
  public var reason: String?
  public var edits: Int
  public var text: String
  /// Szlif 11: nazwa doradcy, z którego opinii powstał szkic (`origin: "advice"`); kolumna „via …”.
  public var via: String?
  /// Pozycja na liście (unikalna w odpowiedzi).
  public var id: Int

  public init(at: Double, to: String, origin: String, outcome: String, reason: String? = nil, edits: Int, text: String, via: String? = nil, id: Int) {
    self.at = at; self.to = to; self.origin = origin; self.outcome = outcome; self.reason = reason; self.edits = edits
    self.text = text; self.via = via; self.id = id
  }

  public var sent: Bool { outcome == "sent" }
  public var originLabel: String { origin == "look" ? "Look" : origin == "advice" ? "Advice" : "Talk" }
  /// Szlif 11: „via First principles” albo pusto.
  public var viaLabel: String {
    guard let v = via?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return "" }
    return "via \(v)"
  }
  public var outcomeLabel: String {
    if sent { return edits > 0 ? "Sent · \(edits) edit\(edits == 1 ? "" : "s")" : "Sent" }
    return reason.map { "Refused · \($0)" } ?? "Refused"
  }

  /// Pierwsza niepusta linia, najwyżej `max` znaków (bardzo długi wpis nie rozpycha listy).
  public func firstLine(max: Int = 120) -> String {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    return line.count <= max ? line : String(line.prefix(max - 1)) + "…"
  }

  public var multiline: Bool { text.contains("\n") || text.count > 120 }

  static func decode(_ v: Any?, id: Int) -> GlaukaSentItem? {
    guard let o = v as? [String: Any], let to = o["to"] as? String, let text = o["text"] as? String else { return nil }
    return GlaukaSentItem(at: (o["at"] as? NSNumber)?.doubleValue ?? 0, to: to, origin: (o["origin"] as? String) ?? "talk",
                          outcome: (o["outcome"] as? String) ?? "sent", reason: o["reason"] as? String,
                          edits: jsonInt(o["edits"]) ?? 0, text: text, via: o["via"] as? String, id: id)
  }

  public static func decodeList(_ o: [String: Any]) -> [GlaukaSentItem]? {
    guard let es = o["entries"] as? [Any] else { return nil }
    return es.enumerated().compactMap { decode($0.element, id: $0.offset) }
  }
}

// MARK: - błędy

public enum GlaukaDeskFailure: Error, Equatable, Sendable {
  case unreachable
  /// 404/501: usługa bez `/api/glauka/prompt`.
  case oldService
  case forbidden
  case tooLarge
  case controlChars
  case noVersion
  case other(String?)

  public static func from(status: Int, code: String?) -> GlaukaDeskFailure {
    switch (status, code) {
    case (_, "too-large"), (413, _): return .tooLarge
    case (_, "control-chars"): return .controlChars
    case (_, "no-version"), (_, "bad-version"), (_, "bad-version-file"): return .noVersion
    case (403, _): return .forbidden
    case (404, _), (501, _): return .oldService
    default: return .other(code)
    }
  }

  public var sentence: String {
    switch self {
    case .unreachable: return "The background service is not answering. Try again in a moment."
    case .oldService: return GlaukaDeskText.oldService
    case .forbidden: return "Only you can change Glauka's prompt."
    case .tooLarge: return "Too long to save. Make it shorter."
    case .controlChars: return "It has invisible control characters. Remove them to save."
    case .noVersion: return "That version is gone."
    case .other: return "Couldn't save. Try again."
    }
  }
}

// MARK: - teksty i walidacja

public enum GlaukaDeskText {
  public static let title = "Agent Gallery"
  public static let nextService = "Coming with the next update of the background service."
  public static let oldService = "Needs a newer modularOS background service."
  /// Z7: plakietka warstwy zmienionej poza biurkiem i jej dwa wyjścia.
  public static let changedOutside = "changed outside the desk"
  public static let changedOutsideHelp = "This file was edited outside Agent Gallery. Glauka already uses it."
  public static let keepIt = "Keep it"
  public static let restorePrevious = "Restore previous"

  /// Z18c: `~` zamiast katalogu domowego; dłuższa niż `max` znaków — skrót od środka („~/.modular…/autopilot”),
  /// ostatni składnik zawsze cały.
  public static func shortPath(_ path: String, home: String, max: Int = 40) -> String {
    var p = path
    if !home.isEmpty, p == home { p = "~" } else if !home.isEmpty, p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
    guard p.count > max else { return p }
    let last = (p as NSString).lastPathComponent
    let tail = "/" + last
    let room = max - tail.count - 1
    guard room >= 2 else { return "…" + tail }
    return String(p.prefix(room)) + "…" + tail
  }
  public static let emptySent = "Nothing sent yet. What Glauka sends to your agents shows up here."
  public static let fallback = "fallback"
  public static let fallbackHelp = "The file is missing or unreadable. Glauka uses the built-in text."

  /// „16,384” niezależnie od języka systemu (interfejs po angielsku).
  public static func grouped(_ n: Int) -> String {
    let f = NumberFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.numberStyle = .decimal
    f.groupingSeparator = ","
    f.usesGroupingSeparator = true
    return f.string(from: NSNumber(value: n)) ?? String(n)
  }

  /// Bajty jak w usłudze (CRLF → LF przed liczeniem).
  public static func bytes(_ s: String) -> Int { normalized(s).utf8.count }
  public static func normalized(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }

  /// Te same znaki co `hasControlChars` w usłudze (glauka-files.ts): C0 bez TAB/LF, DEL, C1, U+2028/2029.
  public static func hasControlChars(_ s: String) -> Bool {
    normalized(s).unicodeScalars.contains { c in
      let v = c.value
      return (v <= 0x08) || (0x0B...0x1F).contains(v) || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029
    }
  }

  /// „Nov 16, 14:05” — czas wpisu albo wersji (ms od epoki); dzisiaj sama godzina.
  public static func time(_ ms: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
    let d = Date(timeIntervalSince1970: ms / 1000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = calendar.timeZone
    f.dateFormat = calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : "MMM d, HH:mm"
    return f.string(from: d)
  }
}

// MARK: - edycja warstwy

public enum GlaukaLayerSaveState: Equatable, Sendable {
  case clean
  case dirty
  case saving
  case saved
  case rejected(String)
  /// Plik zmienił się na dysku w trakcie edycji: `disk` = treść z dysku.
  case conflict(disk: String)
}

public struct GlaukaLayerEditor: Equatable, Sendable {
  public var id: String
  /// Treść, od której zaczęła się edycja (ostatnio widziana na dysku).
  public var base: String
  public var text: String
  public var max: Int
  public var state: GlaukaLayerSaveState = .clean

  public init(id: String, base: String, max: Int) { self.id = id; self.base = base; self.text = base; self.max = max }

  public var bytes: Int { GlaukaDeskText.bytes(text) }
  public var over: Bool { max > 0 && bytes > max }
  public var hasControl: Bool { GlaukaDeskText.hasControlChars(text) }
  public var changed: Bool { GlaukaDeskText.normalized(text) != GlaukaDeskText.normalized(base) }
  /// „412 of 8,192 bytes”.
  public var counter: String { "\(GlaukaDeskText.grouped(bytes)) of \(GlaukaDeskText.grouped(max)) bytes" }
  public var canSave: Bool {
    guard changed, !over, !hasControl else { return false }
    switch state { case .saving, .conflict: return false; default: return true }
  }
}

// MARK: - model okna

/// Galeria 1A (projekt §2): okno „Agent Gallery”, zakładki rozłączne według tego, co trzymają —
/// kto mówi (Agents), co napisałeś (Your prompts), co z tego wynika (Vault), co zrobili agenci (Work), co wyszło (Sent).
public enum GlaukaDeskTab: String, CaseIterable, Sendable { case agents, prompts, vault, work, sent
  public var title: String {
    switch self {
    case .agents: return "Agents"
    case .prompts: return "Your prompts"
    case .vault: return "Vault"
    case .work: return "Work"
    case .sent: return "Sent"
    }
  }
  /// Stan pusty zakładek przy usłudze bez tras 2B (nil = zakładka ma treść).
  public var emptyNote: String? {
    switch self {
    case .prompts: return "Your prompts to Claude Code and Codex, collected only after you allow it. "
      + GlaukaDeskText.oldService
    case .vault: return "A small vault built from your prompts: topics, preferences and decisions. "
      + GlaukaDeskText.oldService
    case .work: return "What your finished agents did, by project. " + GlaukaDeskText.oldService
    case .agents, .sent: return nil
    }
  }
}

/// Galeria 1A: „Copy path” zamiast „Reveal in Finder” — pełna ścieżka do schowka, napis „Copied” przez 1,2 s.
public enum GlaukaCopyPath {
  public static let label = "Copy path"
  public static let copied = "Copied"
  public static let flashMs: Double = 1_200
  /// Pełna ścieżka bez skrótu `~`.
  public static func full(_ path: String, home: String = NSHomeDirectory()) -> String {
    if path == "~" { return home }
    if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
    return path
  }
  /// Do wyświetlenia: katalog domowy jako `~` (do schowka idzie pełna ścieżka, `full`).
  public static func tilde(_ path: String, home: String = NSHomeDirectory()) -> String {
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + String(path.dropFirst(home.count)) }
    return path
  }
  public static func label(copiedAt: Double?, now: Double) -> String {
    guard let t = copiedAt, now - t < flashMs, now >= t else { return label }
    return copied
  }
}

public struct GlaukaDeskModel: Equatable, Sendable {
  public enum Availability: Equatable, Sendable { case loading, oldService, unreachable, ready }

  public var availability: Availability = .loading
  public var tab: GlaukaDeskTab = .agents
  /// Chwila ostatniego „Copy path” (ms) — napis „Copied” przez 1,2 s.
  public var copiedAt: Double?
  /// Szlif 10: która ścieżka była skopiowana ostatnio (nil = katalog w stopce); „Copied” tylko przy niej.
  public var copiedPath: String?
  /// Napis przycisku „Copy path” dla danej ścieżki (nil = stopka).
  public func copyLabel(path: String?, now: Double) -> String {
    copiedPath == path ? GlaukaCopyPath.label(copiedAt: copiedAt, now: now) : GlaukaCopyPath.label
  }
  public var snapshot: GlaukaPromptSnapshot?
  public var editors: [String: GlaukaLayerEditor] = [:]
  /// Warstwa w trybie edycji (jedna naraz).
  public var editing: String?
  public var sent: [GlaukaSentItem]?
  public var sentFailed = false
  public var expanded: Set<Int> = []
  /// Zdanie nad listą wersji po Restore albo błędzie.
  public var notice: String?
  /// Brak Claude Code: pusty dziennik wysłanych mówi, dlaczego nic nie wyszło.
  public var needsClaude = false

  public init() {}

  /// Zakładka Sent bez wpisów.
  public var emptySentText: String { needsClaude ? NeedsClaude.emptySent : GlaukaDeskText.emptySent }

  public static let editableLayers = ["character", "style"]

  // ── możliwości i odczyt

  /// `capabilities.commander.glauka.prompt`; bez niego okno mówi „Needs a newer modularOS background service.”
  public mutating func apply(promptCapability: Bool?) {
    switch promptCapability {
    case .none: availability = .unreachable
    case .some(false): availability = .oldService
    case .some(true): if availability != .ready { availability = .loading }
    }
  }

  public mutating func apply(failure: GlaukaDeskFailure) {
    switch failure {
    case .oldService: availability = .oldService
    case .unreachable: if snapshot == nil { availability = .unreachable } else { notice = failure.sentence }
    default: notice = failure.sentence
    }
  }

  /// Świeży stan z dysku. Edycja bez zmian idzie za dyskiem; edycja ze zmianami i inną treścią na dysku = konflikt.
  public mutating func apply(snapshot s: GlaukaPromptSnapshot) {
    snapshot = s
    availability = .ready
    for id in GlaukaDeskModel.editableLayers {
      guard let l = s.layer(id) else { continue }
      guard var e = editors[id] else { editors[id] = GlaukaLayerEditor(id: id, base: l.text, max: l.max); continue }
      e.max = l.max
      let disk = GlaukaDeskText.normalized(l.text)
      if disk != GlaukaDeskText.normalized(e.base) {
        if e.changed && GlaukaDeskText.normalized(e.text) != disk { e.state = .conflict(disk: l.text) }
        else { e.base = l.text; e.text = l.text; e.state = .clean }
      }
      editors[id] = e
    }
  }

  // ── edycja

  public mutating func startEditing(_ id: String) {
    guard GlaukaDeskModel.editableLayers.contains(id), editors[id] != nil else { return }
    editing = id
  }

  public mutating func edit(_ id: String, text: String) {
    guard var e = editors[id] else { return }
    e.text = text
    if case .conflict = e.state {} else { e.state = e.changed ? .dirty : .clean }
    if e.over { e.state = .rejected(GlaukaDeskFailure.tooLarge.sentence) }
    else if e.hasControl { e.state = .rejected(GlaukaDeskFailure.controlChars.sentence) }
    editors[id] = e
  }

  /// Cancel: wraca do treści z dysku.
  public mutating func revert(_ id: String) {
    guard var e = editors[id] else { return }
    if case let .conflict(disk) = e.state { e.base = disk }
    e.text = e.base
    e.state = .clean
    editors[id] = e
    if editing == id { editing = nil }
  }

  /// Save, krok 1 (lokalnie): nil = nic nie wychodzi (bez zmian, za duży, znaki sterujące, konflikt). Inaczej stan
  /// „saving” — wołający robi świeży `get` i przekazuje go do `confirmSave`.
  public mutating func beginSave(_ id: String) -> Bool {
    guard var e = editors[id] else { return false }
    if e.over { e.state = .rejected(GlaukaDeskFailure.tooLarge.sentence); editors[id] = e; return false }
    if e.hasControl { e.state = .rejected(GlaukaDeskFailure.controlChars.sentence); editors[id] = e; return false }
    guard e.canSave else { return false }
    e.state = .saving
    editors[id] = e
    return true
  }

  /// Save, krok 2: świeży stan dysku przed zapisem. Zwraca tekst do `op:"save"` albo nil przy konflikcie.
  public mutating func confirmSave(_ id: String, disk: GlaukaPromptSnapshot) -> String? {
    guard var e = editors[id], let l = disk.layer(id) else { return nil }
    if GlaukaDeskText.normalized(l.text) != GlaukaDeskText.normalized(e.base),
       GlaukaDeskText.normalized(l.text) != GlaukaDeskText.normalized(e.text) {
      e.state = .conflict(disk: l.text)
      editors[id] = e
      return nil
    }
    return GlaukaDeskText.normalized(e.text)
  }

  /// Save, krok 3: usługa przyjęła zapis.
  public mutating func saveSucceeded(_ id: String, snapshot s: GlaukaPromptSnapshot) {
    if var e = editors[id], let l = s.layer(id) {
      e.base = l.text; e.text = l.text; e.state = .saved; e.max = l.max
      editors[id] = e
    }
    snapshot = s
    availability = .ready
    if editing == id { editing = nil }
    apply(snapshot: s)
    if var e = editors[id] { e.state = .saved; editors[id] = e }
  }

  public mutating func saveFailed(_ id: String, _ f: GlaukaDeskFailure) {
    guard var e = editors[id] else { return }
    e.state = .rejected(f.sentence)
    editors[id] = e
    if f == .oldService { availability = .oldService }
  }

  /// Wybór przy konflikcie: `keepMine` = moja treść zostaje do zapisu (bazą staje się dysk); inaczej treść z dysku.
  public mutating func resolveConflict(_ id: String, keepMine: Bool) {
    guard var e = editors[id], case let .conflict(disk) = e.state else { return }
    e.base = disk
    if keepMine { e.state = e.changed ? .dirty : .clean } else { e.text = disk; e.state = .clean }
    editors[id] = e
  }

  // ── wersje i Sent

  /// Wersje od najnowszej (usługa daje je posortowane; tu dla pewności).
  public var versions: [GlaukaPromptVersion] { (snapshot?.versions ?? []).sorted { $0.at > $1.at } }

  /// Z18b: wiersze listy wersji z numerem liczonym osobno dla warstwy (najstarsza = v1). Na górze tekst na dysku
  /// ostatnio zmienionej warstwy („Your style v4 · now”, bez Restore, jak makieta 06); zapisane wersje pod nim.
  public var versionRows: [GlaukaVersionRow] { GlaukaVersionRow.rows(versions) }

  /// Z7: „Restore previous” = najnowsza zapisana wersja tej warstwy.
  public func latestVersion(_ layer: String) -> GlaukaPromptVersion? { versions.first { $0.layer == layer } }

  /// Z7: „Keep it” — pieczęć przyjęta, plakietka znika.
  public mutating func accepted(_ layer: String, snapshot s: GlaukaPromptSnapshot) {
    apply(snapshot: s)
    let title = s.layer(layer).map { $0.id == "character" ? "Character" : "Your style" } ?? layer
    notice = "\(title) kept as it is on disk."
  }

  public mutating func restored(_ version: GlaukaPromptVersion, snapshot s: GlaukaPromptSnapshot) {
    if var e = editors[version.layer], let l = s.layer(version.layer) {
      e.base = l.text; e.text = l.text; e.state = .clean
      editors[version.layer] = e
    }
    apply(snapshot: s)
    notice = "\(version.layerTitle) restored to the version from \(GlaukaDeskText.time(version.at))."
  }

  public mutating func apply(sent items: [GlaukaSentItem]) { sent = items; sentFailed = false; expanded = [] }

  public mutating func toggle(_ id: Int) {
    if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
  }

  public var footer: String? { snapshot?.calls.footer }
}

public struct GlaukaVersionRow: Equatable, Sendable, Identifiable {
  public var id: String
  public var label: String
  /// nil = tekst na dysku („now”).
  public var version: GlaukaPromptVersion?
  public var at: Double

  /// „now” albo sam dzień („Nov 16”); dzisiaj godzina — jak w makiecie 06.
  public func when(now: Date = Date(), calendar: Calendar = .current) -> String {
    guard version != nil else { return "now" }
    let d = Date(timeIntervalSince1970: at / 1000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    f.dateFormat = calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : "MMM d"
    return f.string(from: d)
  }

  public static func rows(_ newestFirst: [GlaukaPromptVersion]) -> [GlaukaVersionRow] {
    var total: [String: Int] = [:]
    for v in newestFirst { total[v.layer, default: 0] += 1 }
    var seen: [String: Int] = [:]
    var live: [GlaukaVersionRow] = []
    var past: [GlaukaVersionRow] = []
    for v in newestFirst {
      let n = total[v.layer] ?? 0
      let k = seen[v.layer, default: 0]
      seen[v.layer] = k + 1
      if k == 0, live.isEmpty {
        live.append(GlaukaVersionRow(id: "live:" + v.layer, label: "\(v.layerTitle) v\(n + 1)", version: nil, at: v.at))
      }
      past.append(GlaukaVersionRow(id: v.id, label: "\(v.layerTitle) v\(n - k)", version: v, at: v.at))
    }
    return live + past
  }
}

// MARK: - możliwość w usłudze

public enum GlaukaDeskCapability {
  /// `commander.glauka.prompt == 1` z `GET /api/capabilities`; nil = nieczytelne.
  public static func prompt(fromCapabilities data: Data) -> Bool? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    guard let c = o["commander"] as? [String: Any], let g = c["glauka"] as? [String: Any] else { return false }
    return jsonInt(g["prompt"]) == 1
  }
}

// MARK: - położenie okna (drugi ekran)

public enum GlaukaDeskPlacement {
  /// Okno na ekranie z kursorem, wyśrodkowane w jego widocznej ramce; zapamiętana ramka zostaje, gdy w całości mieści
  /// się na którymś z obecnych ekranów (odłączony drugi ekran → okno wraca na ekran z kursorem).
  public static func frame(size: CGSize, saved: CGRect?, screens: [CGRect], mouse: CGPoint) -> CGRect {
    if let s = saved, screens.contains(where: { $0.contains(s) }) { return s }
    let screen = screens.first { $0.contains(mouse) } ?? screens.first ?? CGRect(origin: .zero, size: size)
    let w = min(size.width, screen.width), h = min(size.height, screen.height)
    return CGRect(x: (screen.midX - w / 2).rounded(), y: (screen.midY - h / 2).rounded(), width: w, height: h)
  }
}
