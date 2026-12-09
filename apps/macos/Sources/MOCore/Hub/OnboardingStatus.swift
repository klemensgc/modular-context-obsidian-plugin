// Onboarding 2, pakiet A (plan.md §1): dekoder odpowiedzi `POST /api/onboarding` i klient tej trasy.
// Usługa liczy fazę Learn z faktów; aplikacja niczego tu nie zgaduje. Odpowiedź nigdy nie niesie tekstu promptów
// (`recent` = projekt, agent, źródło, liczba, czas). Transport i błędy jak `GalleryClient` (X-MC-Dock: 1, JSON).
import Foundation

/// Czas z usługi: milisekundy od epoki (złote pliki pakietu B) albo tekst ISO 8601 → ISO 8601 (UTC).
func onbDate(_ v: Any?) -> String? {
  if let s = v as? String, !s.isEmpty { return s }
  guard let ms = jsonDouble(v) else { return nil }
  let f = ISO8601DateFormatter()
  f.formatOptions = [.withInternetDateTime]
  f.timeZone = TimeZone(identifier: "UTC")
  return f.string(from: Date(timeIntervalSince1970: ms / 1000))
}

public enum LearnPhase: String, Equatable, Sendable, CaseIterable {
  case idle, reading, read, building, paused, learned, stopped, failed
}

public enum LearnErrorCode: String, Equatable, Sendable {
  case noClaude = "no-claude", notSignedIn = "not-signed-in", noAnswer = "no-answer", limit, readFailed = "read-failed"
  case internalError = "internal"
}

public struct LearnPlanItem: Equatable, Sendable {
  public var prompts: Int, calls: Int, minutes: Int
  public init(prompts: Int, calls: Int, minutes: Int) { self.prompts = prompts; self.calls = calls; self.minutes = minutes }
  static func decode(_ o: Any?) -> LearnPlanItem? {
    guard let o = o as? [String: Any] else { return nil }
    return LearnPlanItem(prompts: jsonInt(o["prompts"]) ?? 0, calls: jsonInt(o["calls"]) ?? 0, minutes: jsonInt(o["minutes"]) ?? 0)
  }
}

public enum LearnScope: String, Equatable, Sendable { case days30 = "30d", all }

public struct LearnRecentGroup: Equatable, Sendable {
  public var project: String, agent: String, src: String, count: Int, lastAt: String?
  public init(project: String, agent: String, src: String, count: Int, lastAt: String? = nil) {
    self.project = project; self.agent = agent; self.src = src; self.count = count; self.lastAt = lastAt
  }
}

public struct LearnNote: Equatable, Sendable {
  public enum Kind: String, Sendable { case preference, decision, topic }
  public var title: String, type: Kind, confidence: String?, date: String?
  public init(title: String, type: Kind, confidence: String? = nil, date: String? = nil) {
    self.title = title; self.type = type; self.confidence = confidence; self.date = date
  }
}

public struct LearnStatus: Equatable, Sendable {
  public struct Collection: Equatable, Sendable {
    public var prompts, projects: Int; public var from, to: String?; public var skippedFiles: Int
    public init(prompts: Int, projects: Int, from: String?, to: String?, skippedFiles: Int) {
      self.prompts = prompts; self.projects = projects; self.from = from; self.to = to; self.skippedFiles = skippedFiles
    }
  }
  public struct Building: Equatable, Sendable {
    public var scope: LearnScope; public var done, total, callsUsed, callsPlanned: Int; public var resumeAt: String?
    public init(scope: LearnScope, done: Int, total: Int, callsUsed: Int, callsPlanned: Int, resumeAt: String?) {
      self.scope = scope; self.done = done; self.total = total; self.callsUsed = callsUsed
      self.callsPlanned = callsPlanned; self.resumeAt = resumeAt
    }
  }
  public struct Vault: Equatable, Sendable {
    public var exists: Bool; public var topics, preferences, decisions: Int; public var builtAt: String?; public var pending: Bool
    /// Wpisy historii pracy (`work/`); 0 przy starszej usłudze.
    public var work: Int
    public init(exists: Bool, topics: Int, preferences: Int, decisions: Int, builtAt: String?, pending: Bool, work: Int = 0) {
      self.exists = exists; self.topics = topics; self.preferences = preferences; self.decisions = decisions
      self.builtAt = builtAt; self.pending = pending; self.work = work
    }
  }
  public struct Learned: Equatable, Sendable {
    public var prompts, projects: Int; public var from, to: String?; public var topProjects: [String]; public var seen: Bool
    public var notes: [LearnNote]
    public init(prompts: Int, projects: Int, from: String?, to: String?, topProjects: [String], seen: Bool, notes: [LearnNote]) {
      self.prompts = prompts; self.projects = projects; self.from = from; self.to = to; self.topProjects = topProjects
      self.seen = seen; self.notes = notes
    }
  }

  public var phase: LearnPhase
  public var consented: Bool
  public var reading: (done: Int, total: Int)?
  public var collection: Collection?
  public var recent: [LearnRecentGroup]
  public var plan30: LearnPlanItem?
  public var planAll: LearnPlanItem?
  public var building: Building?
  public var vault: Vault?
  /// Ścieżki dla skilla „modularos-notes” (katalog notatek, zbiór zamaskowanych promptów); usługa podaje po zgodzie.
  public var notes: NotesPaths?
  public var learned: Learned?
  public var error: LearnErrorCode?

  public init(phase: LearnPhase = .idle, consented: Bool = false) {
    self.phase = phase; self.consented = consented; recent = []
  }

  public static func == (a: LearnStatus, b: LearnStatus) -> Bool {
    a.phase == b.phase && a.consented == b.consented && a.reading?.done == b.reading?.done
      && a.reading?.total == b.reading?.total && a.collection == b.collection && a.recent == b.recent
      && a.plan30 == b.plan30 && a.planAll == b.planAll && a.building == b.building && a.vault == b.vault
      && a.learned == b.learned && a.error == b.error && a.notes == b.notes
  }

  public static func decode(_ o: [String: Any]) -> LearnStatus? {
    guard let p = (o["phase"] as? String).flatMap(LearnPhase.init(rawValue:)) else { return nil }
    var s = LearnStatus(phase: p, consented: jsonBool(o["consented"]) ?? false)
    if let r = o["reading"] as? [String: Any] { s.reading = (jsonInt(r["done"]) ?? 0, jsonInt(r["total"]) ?? 0) }
    if let c = o["collection"] as? [String: Any] {
      s.collection = Collection(prompts: jsonInt(c["prompts"]) ?? 0, projects: jsonInt(c["projects"]) ?? 0,
                                from: onbDate(c["from"]), to: onbDate(c["to"]), skippedFiles: jsonInt(c["skippedFiles"]) ?? 0)
    }
    s.recent = (o["recent"] as? [[String: Any]] ?? []).prefix(3).compactMap { g in
      guard let pr = g["project"] as? String else { return nil }
      return LearnRecentGroup(project: pr, agent: g["agent"] as? String ?? "", src: g["src"] as? String ?? "claude",
                              count: jsonInt(g["count"]) ?? 0, lastAt: onbDate(g["lastAt"]))
    }
    if let pl = o["plan"] as? [String: Any] { s.plan30 = .decode(pl["30d"]); s.planAll = .decode(pl["all"]) }
    if let b = o["building"] as? [String: Any] {
      s.building = Building(scope: LearnScope(rawValue: b["scope"] as? String ?? "") ?? .days30, done: jsonInt(b["done"]) ?? 0,
                            total: jsonInt(b["total"]) ?? 0, callsUsed: jsonInt(b["callsUsed"]) ?? 0,
                            callsPlanned: jsonInt(b["callsPlanned"]) ?? 0, resumeAt: onbDate(b["resumeAt"]))
    }
    if let v = o["vault"] as? [String: Any] {
      s.vault = Vault(exists: jsonBool(v["exists"]) ?? false, topics: jsonInt(v["topics"]) ?? 0,
                      preferences: jsonInt(v["preferences"]) ?? 0, decisions: jsonInt(v["decisions"]) ?? 0,
                      builtAt: onbDate(v["builtAt"]), pending: (jsonBool(v["pending"]) ?? false) || (jsonInt(v["pending"]) ?? 0) > 0,
                      work: max(0, jsonInt(v["work"]) ?? 0))
    }
    if let l = o["learned"] as? [String: Any] {
      let notes = (l["notes"] as? [[String: Any]] ?? []).prefix(4).compactMap { n -> LearnNote? in
        guard let t = n["title"] as? String, let k = (n["type"] as? String).flatMap(LearnNote.Kind.init(rawValue:)) else { return nil }
        return LearnNote(title: t, type: k, confidence: n["confidence"] as? String, date: n["date"] as? String)
      }
      s.learned = Learned(prompts: jsonInt(l["prompts"]) ?? 0, projects: jsonInt(l["projects"]) ?? 0, from: onbDate(l["from"]),
                          to: onbDate(l["to"]), topProjects: l["topProjects"] as? [String] ?? [],
                          seen: jsonBool(l["seen"]) ?? false, notes: Array(notes))
    }
    if let n = o["notes"] as? [String: Any], let v = n["vault"] as? String, let p = n["prompts"] as? String,
       v.hasPrefix("/"), p.hasPrefix("/") {
      s.notes = NotesPaths(vault: v, prompts: p)
    }
    if let e = o["error"] as? [String: Any] {
      s.error = LearnErrorCode(rawValue: e["code"] as? String ?? "") ?? .internalError
    }
    return s
  }
}

public struct OnboardingStatus: Equatable, Sendable {
  public var claudeAvailable: Bool
  /// Silnik modelu Glauki z usługi (`claude.engine`): "claude", "codex" albo nil = żaden.
  public var engine: String?
  /// Usługa podaje silnik (nowsza niż sam `claude.available`).
  public var engineReported: Bool
  public var glaukaUsed: Bool
  public var advisorsEnabled: Int
  public var advisorsTotal: Int
  public var learn: LearnStatus

  public init(claudeAvailable: Bool = true, glaukaUsed: Bool = false, advisorsEnabled: Int = 0, advisorsTotal: Int = 4,
              learn: LearnStatus = LearnStatus(), engine: String? = nil, engineReported: Bool = false) {
    self.claudeAvailable = claudeAvailable; self.engine = engine; self.engineReported = engineReported; self.glaukaUsed = glaukaUsed
    self.advisorsEnabled = advisorsEnabled; self.advisorsTotal = advisorsTotal; self.learn = learn
  }

  public static func decode(_ o: [String: Any]) -> OnboardingStatus? {
    guard let l = (o["learn"] as? [String: Any]).flatMap(LearnStatus.decode) else { return nil }
    let a = o["advisors"] as? [String: Any] ?? [:]
    let c = o["claude"] as? [String: Any] ?? [:]
    let engine = (c["engine"] as? String).flatMap { ["claude", "codex"].contains($0) ? $0 : nil }
    return OnboardingStatus(claudeAvailable: jsonBool(c["available"]) ?? false,
                            glaukaUsed: jsonBool((o["glauka"] as? [String: Any])?["used"]) ?? false,
                            advisorsEnabled: jsonInt(a["enabled"]) ?? 0, advisorsTotal: jsonInt(a["total"]) ?? 0, learn: l,
                            engine: engine, engineReported: c.keys.contains("engine"))
  }

  public static func decode(data: Data) -> OnboardingStatus? {
    ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap(decode)
  }
}

/// Wynik `learn-preview`: same liczby z `stat` i nazwy folderów projektów (bez treści).
public struct LearnPreview: Equatable, Sendable {
  public struct Source: Equatable, Sendable {
    public var id, path: String; public var files: Int; public var bytes: Int64
    public init(id: String, path: String, files: Int, bytes: Int64) { self.id = id; self.path = path; self.files = files; self.bytes = bytes }
  }
  public struct Project: Equatable, Sendable, Identifiable {
    public var name, path: String; public var count: Int; public var privateHint: Bool
    public var id: String { path }
    public init(name: String, path: String, count: Int, privateHint: Bool) {
      self.name = name; self.path = path; self.count = count; self.privateHint = privateHint
    }
  }
  public var empty: Bool
  public var sources: [Source]
  public var oldest: String?
  public var newest: String?
  public var historyLines: Int
  public var projects: [Project]

  public init(empty: Bool = false, sources: [Source] = [], oldest: String? = nil, newest: String? = nil, historyLines: Int = 0,
              projects: [Project] = []) {
    self.empty = empty; self.sources = sources; self.oldest = oldest; self.newest = newest
    self.historyLines = historyLines; self.projects = projects
  }

  public var files: Int { sources.reduce(0) { $0 + $1.files } }
  public var bytes: Int64 { sources.reduce(0) { $0 + $1.bytes } }
  /// Domyślnie wyłączone: projekty z `privateHint` (projekt §6, „Leaves out”).
  public var defaultExcluded: Set<String> { Set(projects.filter(\.privateHint).map(\.path)) }

  public static func decode(_ o: [String: Any]) -> LearnPreview? {
    guard o["sources"] != nil || o["empty"] != nil else { return nil }
    let src = (o["sources"] as? [[String: Any]] ?? []).compactMap { s -> Source? in
      guard let id = s["id"] as? String else { return nil }
      return Source(id: id, path: s["path"] as? String ?? "", files: jsonInt(s["files"]) ?? 0,
                    bytes: Int64(jsonInt(s["bytes"]) ?? 0))
    }
    let pr = (o["projects"] as? [[String: Any]] ?? []).compactMap { p -> Project? in
      guard let path = p["path"] as? String else { return nil }
      return Project(name: p["name"] as? String ?? (path as NSString).lastPathComponent, path: path,
                     count: jsonInt(p["count"]) ?? 0, privateHint: jsonBool(p["privateHint"]) ?? false)
    }
    return LearnPreview(empty: jsonBool(o["empty"]) ?? src.allSatisfy { $0.files == 0 }, sources: src,
                        oldest: onbDate(o["oldest"]), newest: onbDate(o["newest"]),
                        historyLines: jsonInt(o["historyLines"]) ?? 0, projects: pr)
  }
}

public enum HubServiceFailure: Error, Equatable, Sendable {
  case unreachable, oldService, forbidden, noConsent, bad(String?)
  public static func from(status: Int, code: String?) -> HubServiceFailure {
    switch (status, code) {
    case (_, "no-consent"): return .noConsent
    case (403, _): return .forbidden
    case (404, _), (501, _): return .oldService
    default: return .bad(code)
    }
  }
}

/// `capabilities.onboarding == 1` (plan §1). Brak = „This app and its agents service do not match…”.
public enum OnboardingCapability {
  public static func available(fromCapabilities data: Data) -> Bool {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
    return jsonInt(o["onboarding"]) == 1
  }
}

public final class OnboardingClient: @unchecked Sendable {
  public static let path = "/api/onboarding"
  public typealias Done<T> = @Sendable (Result<T, HubServiceFailure>) -> Void
  let poster: DaemonPoster
  public init(poster: DaemonPoster) { self.poster = poster }

  public func status(_ c: @escaping Done<OnboardingStatus>) { call(["op": "status"], OnboardingStatus.decode, c) }
  public func preview(_ c: @escaping Done<LearnPreview>) { call(["op": "learn-preview"], LearnPreview.decode, c) }
  public func read(excluded: [String], _ c: @escaping Done<LearnStatus>) {
    call(["op": "learn-read", "excluded": excluded], Self.learn, c)
  }
  public func stop(_ c: @escaping Done<LearnStatus>) { call(["op": "learn-stop"], Self.learn, c) }
  public func seen(_ c: @escaping Done<LearnStatus>) { call(["op": "learn-seen"], Self.learn, c) }
  public func delete(_ c: @escaping Done<LearnStatus>) { call(["op": "learn-delete"], Self.learn, c) }
  /// „Delete everything…” z wyborem: notatki i historia pracy osobno.
  public func delete(notes: Bool, work: Bool, _ c: @escaping Done<LearnStatus>) {
    call(["op": "learn-delete", "notes": notes, "work": work], Self.learn, c)
  }

  static func learn(_ o: [String: Any]) -> LearnStatus? { (o["learn"] as? [String: Any]).flatMap(LearnStatus.decode) }

  /// Treść żądania (testy przypinają kształt).
  public static func body(_ o: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) }

  private func call<T>(_ body: [String: Any], _ decode: @escaping ([String: Any]) -> T?, _ c: @escaping Done<T>) {
    guard let data = Self.body(body) else { c(.failure(.bad("encode"))); return }
    poster.postJSON(path: Self.path, body: data, timeoutMs: 10_000) { r in c(OnboardingClient.interpret(r, decode: decode)) }
  }

  public static func interpret<T>(_ r: LocalHTTPResult, decode: ([String: Any]) -> T?) -> Result<T, HubServiceFailure> {
    switch r {
    case .failed: return .failure(.unreachable)
    case let .response(status, body):
      let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200 {
        guard let o = json, jsonBool(o["ok"]) != false, let v = decode(o) else {
          return .failure(.from(status: status, code: json?["error"] as? String))
        }
        return .success(v)
      }
      return .failure(.from(status: status, code: json?["error"] as? String))
    }
  }
}
