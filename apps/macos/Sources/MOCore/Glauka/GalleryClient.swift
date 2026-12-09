// Agent Gallery, pakiet 2A (kontrakt galerii §1–§2): typy `Advisor`,
// `ContextReport`, `Opinion` i klient tras `/api/glauka/advisors`, `/advisors/context`, `/advisor/ask`.
// Nagłówki i transport jak `GlaukaDeskClient` (X-MC-Dock: 1, JSON, bez ponawiania). Model woła tylko `ask`.
import Foundation

public enum AdvisorColor: String, CaseIterable, Sendable {
  case sand, moss, plum, stone, clay, copper
  /// Stonowane kolory obwódki (projekt §4: bez błękitu, pomarańczu Glauki, bursztynu, zieleni i czerwieni).
  public var rgb: GlaukaRGB {
    switch self {
    case .sand: return GlaukaRGB(hex: 0xC9B48A)
    case .moss: return GlaukaRGB(hex: 0x8F9A6E)
    case .plum: return GlaukaRGB(hex: 0xA48299)
    case .stone: return GlaukaRGB(hex: 0x9C968D)
    case .clay: return GlaukaRGB(hex: 0xB98A72)
    case .copper: return GlaukaRGB(hex: 0xB07A52)
    }
  }
}

public enum AdvisorState: String, Sendable {
  case ready, pausedChanged = "paused-changed", pausedUnread = "paused-unread", pausedPaths = "paused-paths", broken
  public var badge: String? {
    switch self {
    case .ready: return nil
    case .pausedChanged: return "changed outside the Gallery"
    case .pausedUnread: return "Prompt not read yet"
    case .pausedPaths: return "new paths wait for you"
    case .broken: return "can't read this agent"
    }
  }
  /// Jedno wyjście z każdego stanu ochronnego (`confirm.what`).
  public var confirm: (what: String, label: String)? {
    switch self {
    case .pausedChanged: return ("prompt", "Keep it")
    case .pausedUnread: return ("read", "I read it")
    case .pausedPaths: return ("paths", "Allow these paths")
    case .ready, .broken: return nil
    }
  }
}

public struct AdvisorPath: Equatable, Sendable {
  public var path: String
  public var kind: String          // file | dir | missing | denied
  public var confirmed: Bool
  public init(path: String, kind: String, confirmed: Bool) { self.path = path; self.kind = kind; self.confirmed = confirmed }
}

public struct Advisor: Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var perspective: String
  public var color: AdvisorColor
  public var kind: String          // host | builtin | custom
  public var enabled: Bool
  public var order: Int?
  public var lookKind: String      // builtin | pet | file | initials
  public var lookRef: String?
  public var sheetPath: String?
  public var promptText: String
  public var promptBytes: Int
  public var promptMax: Int
  public var promptPath: String?
  public var changedOutside: Bool
  public var unread: Bool
  public var vault: Bool
  public var recent: Bool
  public var paths: [AdvisorPath]
  public var unknownFields: [String]
  public var state: AdvisorState

  public init(id: String, name: String, perspective: String = "", color: AdvisorColor = .stone, kind: String = "custom",
              enabled: Bool = false, order: Int? = nil, lookKind: String = "initials", lookRef: String? = nil,
              sheetPath: String? = nil, promptText: String = "", promptBytes: Int = 0, promptMax: Int = 8192,
              promptPath: String? = nil, changedOutside: Bool = false, unread: Bool = false, vault: Bool = true,
              recent: Bool = false, paths: [AdvisorPath] = [], unknownFields: [String] = [], state: AdvisorState = .ready) {
    self.id = id; self.name = name; self.perspective = perspective; self.color = color; self.kind = kind
    self.enabled = enabled; self.order = order; self.lookKind = lookKind; self.lookRef = lookRef; self.sheetPath = sheetPath
    self.promptText = promptText; self.promptBytes = promptBytes; self.promptMax = promptMax; self.promptPath = promptPath
    self.changedOutside = changedOutside; self.unread = unread; self.vault = vault; self.recent = recent
    self.paths = paths; self.unknownFields = unknownFields; self.state = state
  }

  public var isHost: Bool { kind == "host" || id == Advisor.hostId }
  public static let hostId = "glauka"
  public static let host = Advisor(id: hostId, name: "Glauka", perspective: "Writes your prompts. You send them.", kind: "host",
                                   enabled: true, order: 0)

  /// Inicjały do medalionu zastępczego: „First principles” → „FP”.
  public var initials: String {
    let w = name.split(whereSeparator: { $0 == " " || $0 == "-" }).prefix(2)
    let s = w.compactMap { $0.first.map { String($0).uppercased() } }.joined()
    return s.isEmpty ? "?" : s
  }

  /// Folder doradcy (katalog pliku promptu) — do „Copy path”.
  public var folder: String? { promptPath.map { ($0 as NSString).deletingLastPathComponent } }

  public static func decode(_ o: [String: Any]) -> Advisor? {
    guard let id = o["id"] as? String, let name = o["name"] as? String else { return nil }
    let look = o["look"] as? [String: Any] ?? [:]
    let prompt = o["prompt"] as? [String: Any] ?? [:]
    let src = o["sources"] as? [String: Any] ?? [:]
    let paths = (src["paths"] as? [[String: Any]] ?? []).compactMap { p -> AdvisorPath? in
      guard let path = p["path"] as? String else { return nil }
      return AdvisorPath(path: path, kind: p["kind"] as? String ?? "missing", confirmed: jsonBool(p["confirmed"]) ?? false)
    }
    return Advisor(id: id, name: name, perspective: o["perspective"] as? String ?? "",
                   color: AdvisorColor(rawValue: o["color"] as? String ?? "") ?? .stone,
                   kind: o["kind"] as? String ?? "custom", enabled: jsonBool(o["enabled"]) ?? false,
                   order: (o["order"] as? NSNumber)?.intValue, lookKind: look["kind"] as? String ?? "initials",
                   lookRef: look["ref"] as? String, sheetPath: look["sheetPath"] as? String,
                   promptText: prompt["text"] as? String ?? "", promptBytes: (prompt["bytes"] as? NSNumber)?.intValue ?? 0,
                   promptMax: (prompt["max"] as? NSNumber)?.intValue ?? 8192, promptPath: prompt["path"] as? String,
                   changedOutside: jsonBool(prompt["changedOutside"]) ?? false, unread: jsonBool(prompt["unread"]) ?? false,
                   vault: jsonBool(src["vault"]) ?? true, recent: jsonBool(src["recent"]) ?? false, paths: paths,
                   unknownFields: o["unknownFields"] as? [String] ?? [],
                   state: AdvisorState(rawValue: o["state"] as? String ?? "") ?? .broken)
  }
}

public struct AdvisorList: Equatable, Sendable {
  public var advisors: [Advisor]
  public var active: String
  public var dir: String
  public var maxEnabled: Int
  public init(advisors: [Advisor], active: String = Advisor.hostId, dir: String = "", maxEnabled: Int = 5) {
    self.advisors = advisors; self.active = active; self.dir = dir; self.maxEnabled = maxEnabled
  }
  public static func decode(_ o: [String: Any]) -> AdvisorList? {
    guard let a = o["advisors"] as? [[String: Any]] else { return nil }
    let lim = o["limits"] as? [String: Any] ?? [:]
    return AdvisorList(advisors: a.compactMap(Advisor.decode), active: o["active"] as? String ?? Advisor.hostId,
                       dir: o["dir"] as? String ?? "", maxEnabled: (lim["enabled"] as? NSNumber)?.intValue ?? 5)
  }
}

public struct ContextReport: Equatable, Sendable {
  public struct File: Equatable, Sendable {
    public var path: String; public var chars: Int; public var clipped: Bool
    public init(path: String, chars: Int, clipped: Bool) { self.path = path; self.chars = chars; self.clipped = clipped }
  }
  public struct Skip: Equatable, Sendable {
    public var path: String; public var why: String
    public init(path: String, why: String) { self.path = path; self.why = why }
  }
  public var files: [File]
  public var skipped: [Skip]
  public var chars: Int
  public var max: Int
  public init(files: [File] = [], skipped: [Skip] = [], chars: Int = 0, max: Int = 24_000) {
    self.files = files; self.skipped = skipped; self.chars = chars; self.max = max
  }
  public var clipped: Bool { files.contains(where: \.clipped) || skipped.contains { $0.why == "limit" } }
  /// „7 files · 18,240 of 24,000 characters · 2 skipped” (projekt §4.1).
  public var summary: String {
    var s = "\(files.count) file\(files.count == 1 ? "" : "s") · \(GlaukaDeskText.grouped(chars)) of \(GlaukaDeskText.grouped(max)) characters"
    if !skipped.isEmpty {
      let whys = Array(Set(skipped.map(\.why))).sorted().map(ContextReport.why).joined(separator: ", ")
      s += " · \(skipped.count) skipped (\(whys))"
    }
    return s
  }
  public static func why(_ w: String) -> String {
    switch w {
    case "too-large": return "too large"
    case "not-text": return "not text"
    case "denied": return "not allowed"
    case "outside-home": return "outside your home folder"
    case "symlink": return "link"
    case "unconfirmed": return "waiting for you"
    case "limit": return "over the limit"
    default: return w
    }
  }
  /// Szlif 9: pliki raportu pod ścieżką (sama ścieżka albo jej podkatalogi); nil = nic nie przeczytane.
  public func under(_ path: String) -> (files: Int, chars: Int)? {
    let hit = files.filter { $0.path == path || $0.path.hasPrefix(path.hasSuffix("/") ? path : path + "/") }
    return hit.isEmpty ? nil : (hit.count, hit.reduce(0) { $0 + $1.chars })
  }
  /// „1 file · 840” albo „12 files · 18,400” (znaki z separatorem tysięcy).
  public static func filesLine(files: Int, chars: Int) -> String {
    "\(files) file\(files == 1 ? "" : "s") · \(GlaukaDeskText.grouped(chars))"
  }

  public static func decode(_ o: [String: Any]) -> ContextReport? {
    guard let r = o["report"] as? [String: Any] else { return nil }
    let files = (r["files"] as? [[String: Any]] ?? []).compactMap { f -> File? in
      guard let p = f["path"] as? String else { return nil }
      return File(path: p, chars: (f["chars"] as? NSNumber)?.intValue ?? 0, clipped: jsonBool(f["clipped"]) ?? false)
    }
    let sk = (r["skipped"] as? [[String: Any]] ?? []).compactMap { f -> Skip? in
      guard let p = f["path"] as? String else { return nil }
      return Skip(path: p, why: f["why"] as? String ?? "")
    }
    return ContextReport(files: files, skipped: sk, chars: (r["chars"] as? NSNumber)?.intValue ?? 0,
                         max: (r["max"] as? NSNumber)?.intValue ?? 24_000)
  }
}

public struct AdvisorOpinion: Equatable, Sendable {
  public var id: String
  public var advisorId: String
  public var name: String
  public var color: AdvisorColor
  public var say: String
  public var opinion: String
  public var questions: [String]
  public var cut: String
  public var files: Int
  public var vault: Int
  public var recent: Int
  public var notices: [String]
  public init(id: String, advisorId: String, name: String, color: AdvisorColor = .stone, say: String = "", opinion: String,
              questions: [String] = [], cut: String = "", files: Int = 0, vault: Int = 0, recent: Int = 0, notices: [String] = []) {
    self.id = id; self.advisorId = advisorId; self.name = name; self.color = color; self.say = say; self.opinion = opinion
    self.questions = questions; self.cut = cut; self.files = files; self.vault = vault; self.recent = recent; self.notices = notices
  }

  /// Linia źródeł pod opinią: „7 files · vault · 50 recent prompts” (projekt §5).
  public var sources: String {
    var p: [String] = []
    if files > 0 { p.append("\(files) file\(files == 1 ? "" : "s")") }
    if vault > 0 { p.append("vault") }
    if recent > 0 { p.append("\(recent) recent prompts") }
    if notices.contains("no-subject") { p.append("no open work found") }
    if notices.contains("context-clipped") { p.append("context clipped") }
    return p.isEmpty ? "no extra context" : p.joined(separator: " · ")
  }

  /// Tekst do schowka: opinia, pytania, cięcie.
  public var plain: String {
    var s = "\(name) · advisor\n\n\(opinion)"
    if !questions.isEmpty { s += "\n\n" + questions.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") }
    if !cut.isEmpty { s += "\n\nCut or change: \(cut)" }
    return s
  }

  public static func decode(_ o: [String: Any]) -> AdvisorOpinion? {
    guard let op = o["opinion"] as? [String: Any], let id = op["id"] as? String, let a = op["advisorId"] as? String,
          let text = op["opinion"] as? String else { return nil }
    let used = op["used"] as? [String: Any] ?? [:]
    return AdvisorOpinion(id: id, advisorId: a, name: op["name"] as? String ?? a,
                          color: AdvisorColor(rawValue: op["color"] as? String ?? "") ?? .stone, say: op["say"] as? String ?? "",
                          opinion: String(text.prefix(700)), questions: Array((op["questions"] as? [String] ?? []).prefix(3)),
                          cut: op["cut"] as? String ?? "", files: (used["files"] as? NSNumber)?.intValue ?? 0,
                          vault: (used["vault"] as? [Any])?.count ?? 0, recent: (used["recent"] as? NSNumber)?.intValue ?? 0,
                          notices: op["notices"] as? [String] ?? [])
  }
}

public enum GalleryFailure: Error, Equatable, Sendable {
  case unreachable, oldService, forbidden, enabledLimit, paused, off, busy, gone, callsLimit(String?), modelFailed, refusedApp
  /// 503 `no-claude`: doradcy myślą przez Claude Code, którego nie ma na tym Macu.
  case needsClaude
  case bad(String?)

  public static func from(status: Int, code: String?, text: String? = nil) -> GalleryFailure {
    switch (status, code) {
    case (_, "enabled-limit"): return .enabledLimit
    case (_, "advisor-paused"): return .paused
    case (_, "advisor-off"): return .off
    case (_, "busy"): return .busy
    case (410, _): return .gone
    case (429, _): return .callsLimit(text)
    case (422, "refused-app"): return .refusedApp
    case (503, NeedsClaude.errorCode?): return .needsClaude
    case (503, _): return .modelFailed
    case (403, _): return .forbidden
    case (404, "no-advisor"): return .bad("no-advisor")
    case (404, _), (501, _): return .oldService
    default: return .bad(code)
    }
  }

  public var sentence: String {
    switch self {
    case .unreachable: return "The background service is not answering. Try again in a moment."
    case .oldService: return GlaukaDeskText.oldService
    case .forbidden: return "Only you can change your agents."
    case .enabledLimit: return "Five agents are on. Turn one off first."
    case .paused: return "This agent waits for you in Agent Gallery."
    case .off: return "This agent is off. Turn it on in Agent Gallery."
    case .busy: return "Still thinking about the last question."
    case .gone: return "That opinion expired. Ask again."
    case let .callsLimit(t): return t ?? "Glauka used her model calls for now. Try again later."
    case .modelFailed: return "The model didn't answer. Try again."
    case .needsClaude: return NeedsClaude.advisorsShort
    case .refusedApp: return "Glauka never looks at password managers."
    case let .bad(c): return c == "too-large" ? "Too long to save. Make it shorter." : "Couldn't do that. Try again."
    }
  }
}

public final class GalleryClient: @unchecked Sendable {
  public static let advisorsPath = "/api/glauka/advisors"
  public static let contextPath = "/api/glauka/advisors/context"
  public static let askPath = "/api/glauka/advisor/ask"
  let poster: DaemonPoster
  public init(poster: DaemonPoster) { self.poster = poster }

  public typealias Done<T> = @Sendable (Result<T, GalleryFailure>) -> Void

  public func list(_ c: @escaping Done<AdvisorList>) { call(Self.advisorsPath, ["op": "list"], AdvisorList.decode, c) }
  public func enable(id: String, on: Bool, _ c: @escaping Done<AdvisorList>) {
    call(Self.advisorsPath, ["op": "enable", "id": id, "on": on], AdvisorList.decode, c)
  }
  public func select(id: String, _ c: @escaping Done<String>) {
    call(Self.advisorsPath, ["op": "select", "id": id], { $0["active"] as? String }, c)
  }
  public func confirm(id: String, what: String, _ c: @escaping Done<Advisor>) {
    call(Self.advisorsPath, ["op": "confirm", "id": id, "what": what], Self.one, c)
  }
  public func duplicate(id: String, _ c: @escaping Done<Advisor>) {
    call(Self.advisorsPath, ["op": "duplicate", "id": id], Self.one, c)
  }
  public func delete(id: String, _ c: @escaping Done<AdvisorList>) {
    call(Self.advisorsPath, ["op": "delete", "id": id], AdvisorList.decode, c)
  }
  public func save(_ e: AdvisorEdit, _ c: @escaping Done<Advisor>) { call(Self.advisorsPath, e.body, Self.one, c) }
  /// Jedna ścieżka dopisana i przyjęta; reszta doradcy (prompt, inne ścieżki, ich zgody) bez zmian.
  public func addPath(id: String, path: String, _ c: @escaping Done<Advisor>) {
    call(Self.advisorsPath, ["op": "add-path", "id": id, "path": path], Self.one, c)
  }
  public func context(id: String, _ c: @escaping Done<ContextReport>) {
    call(Self.contextPath, ["id": id], ContextReport.decode, c)
  }
  public func ask(_ body: [String: Any], _ c: @escaping Done<AdvisorOpinion>) {
    call(Self.askPath, body, AdvisorOpinion.decode, c, timeoutMs: 110_000)
  }

  static func one(_ o: [String: Any]) -> Advisor? { (o["advisor"] as? [String: Any]).flatMap(Advisor.decode) }

  private func call<T>(_ path: String, _ body: [String: Any], _ decode: @escaping ([String: Any]) -> T?,
                       _ completion: @escaping Done<T>, timeoutMs: Int = 10_000) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.bad("encode"))); return
    }
    poster.postJSON(path: path, body: data, timeoutMs: timeoutMs) { r in completion(GalleryClient.interpret(r, decode: decode)) }
  }

  public static func interpret<T>(_ r: LocalHTTPResult, decode: ([String: Any]) -> T?) -> Result<T, GalleryFailure> {
    switch r {
    case .failed: return .failure(.unreachable)
    case let .response(status, body):
      let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200 {
        guard let o = json, jsonBool(o["ok"]) != false, let v = decode(o) else { return .failure(.bad("shape")) }
        return .success(v)
      }
      return .failure(.from(status: status, code: json?["error"] as? String, text: json?["text"] as? String))
    }
  }
}

/// Formularz „New agent” i edycji doradcy (`op: "save"`).
public struct AdvisorEdit: Equatable, Sendable {
  public var id: String?
  public var name: String
  public var perspective: String
  public var color: AdvisorColor
  public var look: String
  public var prompt: String
  public var vault: Bool
  public var recent: Bool
  public var paths: [String]

  public init(id: String? = nil, name: String = "", perspective: String = "", color: AdvisorColor = .stone,
              look: String = "", prompt: String = AdvisorEdit.starterPrompt, vault: Bool = true, recent: Bool = false,
              paths: [String] = []) {
    self.id = id; self.name = name; self.perspective = perspective; self.color = color; self.look = look
    self.prompt = prompt; self.vault = vault; self.recent = recent; self.paths = paths
  }
  public init(_ a: Advisor) {
    self.init(id: a.id, name: a.name, perspective: a.perspective, color: a.color,
              look: a.lookKind == "initials" ? "" : (a.lookRef ?? ""), prompt: a.promptText, vault: a.vault, recent: a.recent,
              paths: a.paths.map(\.path))
  }

  /// Pierwszy prompt z gotowym formatem odpowiedzi (projekt §4, „New agent”).
  public static let starterPrompt = """
  You are an advisor who looks at the work through one lens: <describe it in one sentence>.
  Answer in this shape: an opinion in 2–3 sentences, three questions you would ask, and one thing to cut or change.
  """

  public static let maxName = 32, maxPerspective = 120, maxPaths = 12, maxPromptBytes = 8192

  /// Pierwszy problem formularza (nil = można zapisać).
  public var problem: String? {
    let n = name.trimmingCharacters(in: .whitespaces)
    if n.isEmpty { return "Give the agent a name." }
    if n.count > Self.maxName { return "Name: up to \(Self.maxName) characters." }
    if n.lowercased() == "glauka" { return "Glauka is taken." }
    if perspective.count > Self.maxPerspective { return "Perspective: one sentence, up to \(Self.maxPerspective) characters." }
    if GlaukaDeskText.bytes(prompt) > Self.maxPromptBytes { return GlaukaDeskFailure.tooLarge.sentence }
    if GlaukaDeskText.hasControlChars(prompt) { return GlaukaDeskFailure.controlChars.sentence }
    if paths.count > Self.maxPaths { return "Up to \(Self.maxPaths) paths." }
    return nil
  }

  var body: [String: Any] {
    var o: [String: Any] = ["op": "save", "name": name.trimmingCharacters(in: .whitespaces), "perspective": perspective,
                            "color": color.rawValue, "look": look, "prompt": GlaukaDeskText.normalized(prompt),
                            "vault": vault, "recent": recent, "paths": paths]
    if let id { o["id"] = id }
    return o
  }
  public var json: [String: Any] { body }
}

/// `capabilities.commander.glauka.gallery == 1` — bez tego aplikacja nie pokazuje doradców ani bębna (kontrakt §0).
public enum GalleryCapability {
  public static func gallery(fromCapabilities data: Data) -> Bool {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let c = o["commander"] as? [String: Any], let g = c["glauka"] as? [String: Any] else { return false }
    return jsonInt(g["gallery"]) == 1 && jsonInt(g["advisors"]) == 1
  }
}
