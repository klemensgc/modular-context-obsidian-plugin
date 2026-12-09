// Agent Gallery, integracja (projekt §6–§8, kontrakt §3–§4; korekta bramki 2): zakładki „Your prompts” i „Vault”.
// Your prompts: ekran zgody z liczbami z usługi (`op:"status"`, przed zgodą tylko rozmiary plików i liczba linii) →
// postęp zbierania → przeglądanie (szukaj, filtr źródła, „Copy path”). Obok: okno „Recent” Off / 10 / 50 / 100 —
// N ostatnich promptów ze WSZYSTKICH sesji Claude Code i Codex, pogrupowanych projekt · agent, z licznikiem „N of M fit”
// (ile weszło do bloku NOW szkicu Glauki). Vault: stan, plan z liczbą wywołań modelu, Build / Refresh / Apply,
// lista plików z „Copy path”. Treści nie trzymamy na dysku po stronie aplikacji — tylko w pamięci okna.
import Foundation

public struct PromptSourceInfo: Equatable, Sendable {
  public var id: String, path: String, files: Int, bytes: Int, lines: Int

  /// Zero plików sesji tego źródła na Macu.
  public var absent: Bool { files == 0 && bytes == 0 }
  public var title: String { id == "codex" ? "Codex" : "Claude Code" }

  /// Wiersz źródła mówi „no sessions on this Mac” zamiast ścieżki i zer tylko bez Claude Code; z Claude Code wiersz
  /// zostaje ze ścieżką, liczbami i „Copy path”, także gdy źródło jest puste.
  public func showsAbsent(needsClaude: Bool) -> Bool { needsClaude && absent }
}

public struct PromptCollectionInfo: Equatable, Sendable {
  public var prompts: Int, commands: Int, projects: Int, from: Double, to: Double, dir: String, bytes: Int
}

public struct PromptJob: Equatable, Sendable {
  public var state: String, phase: String?, done: Int, total: Int, error: String?
  public var running: Bool { state == "running" }
  static func decode(_ v: Any?) -> PromptJob {
    let o = v as? [String: Any] ?? [:]
    return PromptJob(state: (o["state"] as? String) ?? "idle", phase: o["phase"] as? String,
                     done: jsonInt(o["done"]) ?? 0, total: jsonInt(o["total"]) ?? 0, error: o["error"] as? String)
  }
}

/// Projekt z historii Claude (ścieżka, liczba promptów, „wygląda na prywatny”) — wiersz „Projects” na ekranie zgody.
public struct PromptProjectInfo: Equatable, Sendable, Identifiable {
  public var name: String, path: String, count: Int, privateHint: Bool
  public var id: String { path }
}

public struct PromptsStatus: Equatable, Sendable {
  public var consented: Bool
  public var sources: [PromptSourceInfo]
  public var projects: Int
  public var projectList: [PromptProjectInfo] = []
  /// Domyślnie wyłączone przy zgodzie: projekty z `privateHint` (szlif galerii #1).
  public var defaultExcluded: Set<String> { Set(projectList.filter(\.privateHint).map(\.path)) }
  public var collection: PromptCollectionInfo?
  public var job: PromptJob

  public static func decode(_ o: [String: Any]) -> PromptsStatus? {
    guard let src = o["sources"] as? [[String: Any]] else { return nil }
    let sources = src.map { s in
      PromptSourceInfo(id: (s["id"] as? String) ?? "", path: (s["path"] as? String) ?? "", files: jsonInt(s["files"]) ?? 0,
                       bytes: jsonInt(s["bytes"]) ?? 0, lines: jsonInt(s["lines"]) ?? 0)
    }
    var coll: PromptCollectionInfo?
    if let c = o["collection"] as? [String: Any] {
      coll = PromptCollectionInfo(prompts: jsonInt(c["prompts"]) ?? 0, commands: jsonInt(c["commands"]) ?? 0,
                                  projects: jsonInt(c["projects"]) ?? 0, from: (c["from"] as? NSNumber)?.doubleValue ?? 0,
                                  to: (c["to"] as? NSNumber)?.doubleValue ?? 0, dir: (c["dir"] as? String) ?? "",
                                  bytes: jsonInt(c["bytes"]) ?? 0)
    }
    let list: [PromptProjectInfo] = (o["projects"] as? [[String: Any]] ?? []).compactMap { p in
      guard let path = p["path"] as? String, !path.isEmpty else { return nil }
      return PromptProjectInfo(name: (p["project"] as? String) ?? (path as NSString).lastPathComponent, path: path,
                               count: jsonInt(p["count"]) ?? 0, privateHint: (p["privateHint"] as? Bool) ?? false)
    }
    return PromptsStatus(consented: o["consent"] is [String: Any], sources: sources,
                         projects: (o["projects"] as? [Any])?.count ?? 0, projectList: list, collection: coll, job: PromptJob.decode(o["job"]))
  }

  /// Pięć wierszy ekranu zgody (projekt §6): skąd, ile, co na dysku, co do modelu, jak cofnąć.
  public var consentRows: [(String, String)] { consentRows(needsClaude: false) }

  /// Bez Claude Code (`needsClaude`): „Reads from” bez źródeł, których nie ma na Macu, a „How much” bez linii historii
  /// Claude Code, gdy jej nie ma. Z Claude Code wiersze są zawsze pełne: obie ścieżki i liczba linii, także zero.
  public func consentRows(needsClaude: Bool) -> [(String, String)] {
    let files = sources.reduce(0) { $0 + $1.files }, bytes = sources.reduce(0) { $0 + $1.bytes }
    let lines = sources.first { $0.id == "claude" }?.lines ?? 0
    let present = sources.filter { !$0.showsAbsent(needsClaude: needsClaude) }
    return [
      ("Reads from", (present.isEmpty ? sources : present).map { GlaukaCopyPath.tilde($0.path) }.joined(separator: " and ")),
      ("How much", needsClaude && lines == 0
        ? "\(GalleryPromptsModel.count(files)) session files, \(GalleryPromptsModel.size(bytes)); \(GalleryPromptsModel.count(projects)) projects"
        : "\(GalleryPromptsModel.count(files)) session files, \(GalleryPromptsModel.size(bytes)); \(GalleryPromptsModel.count(lines)) lines of Claude Code history, \(GalleryPromptsModel.count(projects)) projects"),
      ("Kept on disk", "Only your own typed prompts, secrets and personal data masked first, in Glauka's folder (private, not indexed)"),
      ("Sent to a model", "Nothing while collecting. Building the vault sends prompts in batches, and only when you press Build"),
      ("Undo", "Delete removes the whole collection and switches Recent off"),
    ]
  }
}

public struct PromptItem: Equatable, Sendable, Identifiable {
  public var id: String
  public var at: Double, src: String, project: String, agent: String?, text: String, count: Int
  static func decode(_ v: Any?, n: Int) -> PromptItem? {
    guard let o = v as? [String: Any], let text = o["text"] as? String else { return nil }
    return PromptItem(id: "\((o["h"] as? String) ?? "x")-\(n)", at: (o["at"] as? NSNumber)?.doubleValue ?? 0,
                      src: (o["src"] as? String) ?? "claude", project: (o["project"] as? String) ?? "",
                      agent: o["agent"] as? String, text: text, count: jsonInt(o["count"]) ?? 1)
  }
  public var srcLabel: String { src == "codex" ? "Codex" : "Claude Code" }
}

public struct RecentGroupItem: Equatable, Sendable, Identifiable {
  public var project: String, agent: String?, src: String, count: Int, lastAt: Double, last: String
  public var id: String { "\(src)|\(project)|\(agent ?? "")" }
  public var title: String { [project, agent, src == "codex" ? "Codex" : "Claude Code"].compactMap { $0 }.joined(separator: " · ") }
}

/// Szlif 14: wiersz listy „Latest” (5 najnowszych): godzina, źródło, projekt, pierwsza linia.
public struct RecentLatestItem: Equatable, Sendable, Identifiable {
  public var at: Double, src: String, project: String, text: String
  public var id: String { "\(at)|\(src)|\(project)" }
  public var srcLabel: String { src == "codex" ? "Codex" : "Claude Code" }
  public var firstLine: String {
    let l = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    return l.count <= 100 ? l : String(l.prefix(99)) + "…"
  }
  public init(at: Double, src: String, project: String, text: String) { self.at = at; self.src = src; self.project = project; self.text = text }
}

public struct RecentWindowInfo: Equatable, Sendable {
  public var n: Int, found: Int, fit: Int, sessions: Int, groups: [RecentGroupItem]
  public var latest: [RecentLatestItem] = []
  public static func decode(_ o: [String: Any]) -> RecentWindowInfo? {
    guard let w = o["window"] as? [String: Any] else { return nil }
    let groups = (w["groups"] as? [[String: Any]] ?? []).map { g in
      RecentGroupItem(project: (g["project"] as? String) ?? "", agent: g["agent"] as? String, src: (g["src"] as? String) ?? "claude",
                      count: jsonInt(g["count"]) ?? 0, lastAt: (g["lastAt"] as? NSNumber)?.doubleValue ?? 0,
                      last: (g["last"] as? String) ?? "")
    }
    let found = (w["entries"] as? [Any])?.count ?? 0
    let latest = (w["entries"] as? [[String: Any]] ?? []).compactMap { e -> RecentLatestItem? in
      guard let t = e["text"] as? String, let at = (e["at"] as? NSNumber)?.doubleValue else { return nil }
      return RecentLatestItem(at: at, src: (e["src"] as? String) ?? "claude", project: (e["project"] as? String) ?? "", text: t)
    }.sorted { $0.at > $1.at }.prefix(5)
    var info = RecentWindowInfo(n: jsonInt(w["n"]) ?? 0, found: found, fit: jsonInt(o["fit"]) ?? found,
                                sessions: jsonInt(w["sessions"]) ?? 0, groups: groups)
    info.latest = Array(latest)
    return info
  }
  /// „42 of 50 fit” — ile promptów weszło do bloku NOW szkicu Glauki.
  public var fitLine: String { n == 0 ? "Off" : "\(fit) of \(found) fit in Glauka's draft · \(sessions) sessions" }
}

public struct VaultInfo: Equatable, Sendable {
  public var exists: Bool, dir: String, topics: Int, preferences: Int, decisions: Int, builtAt: Double?, newSince: Int?
  public var job: PromptJob, pending: Bool
  public static func decode(_ o: [String: Any]) -> VaultInfo? {
    guard let dir = o["dir"] as? String else { return nil }
    let c = o["counts"] as? [String: Any] ?? [:]
    return VaultInfo(exists: (o["exists"] as? Bool) ?? false, dir: dir, topics: jsonInt(c["topics"]) ?? 0,
                     preferences: jsonInt(c["preferences"]) ?? 0, decisions: jsonInt(c["decisions"]) ?? 0,
                     builtAt: (o["builtAt"] as? NSNumber)?.doubleValue, newSince: jsonInt(o["newSince"]),
                     job: PromptJob.decode(o["job"]), pending: o["pending"] != nil)
  }
}

public struct VaultPlan: Equatable, Sendable {
  public var prompts: Int, calls: Int, minutes: Int
  /// Szlif 15: liczba partii (czwarta liczba planu); stara usługa bez pola = wywołania.
  public var batches: Int = 0
  public static func decode(_ o: [String: Any]) -> VaultPlan? {
    guard let p = jsonInt(o["prompts"]) else { return nil }
    var v = VaultPlan(prompts: p, calls: jsonInt(o["calls"]) ?? 0, minutes: jsonInt(o["minutes"]) ?? 0)
    v.batches = jsonInt(o["batches"]) ?? v.calls
    return v
  }
  /// Cztery liczby planu (makieta 07): prompty, partie, wywołania, minuty.
  public var numbers: [(String, String)] {
    [(GalleryPromptsModel.count(prompts), "prompts"), (GalleryPromptsModel.count(batches), batches == 1 ? "batch" : "batches"),
     (GalleryPromptsModel.count(calls), "model calls"), ("~\(minutes)", "min")]
  }
  public var sentence: String { "\(prompts) prompts → about \(calls) model calls on your Claude account, about \(minutes) min." }
}

public struct VaultFileItem: Equatable, Sendable, Identifiable {
  public var path: String, rel: String, type: String, title: String, confidence: String?
  public var id: String { path }
  /// Szlif 15: kropka pewności — zielona high, bursztynowa medium, szara low albo brak.
  public enum Dot: Equatable, Sendable { case high, medium, low }
  public var dot: Dot { confidence == "high" ? .high : confidence == "medium" ? .medium : .low }
}

/// Szlif 15: drzewo vaultu po typach (kolejność: START, topics, preferences, decisions, reszta).
public enum VaultTree {
  public static let order = ["start", "topic", "preference", "decision"]
  public static func groups(_ files: [VaultFileItem]) -> [(type: String, files: [VaultFileItem])] {
    let byType = Dictionary(grouping: files) { $0.type }
    let keys = byType.keys.sorted { a, b in
      let ia = order.firstIndex(of: a) ?? order.count, ib = order.firstIndex(of: b) ?? order.count
      return ia == ib ? a < b : ia < ib
    }
    return keys.map { ($0, byType[$0]!.sorted { $0.rel < $1.rel }) }
  }
  /// Podgląd pliku: sekcje „State” i „Log” (nagłówki `## State` / `## Log`); brak nagłówków = cały tekst jako State.
  public static func sections(_ text: String) -> (state: String, log: String) {
    var pre: [Substring] = [], state: [Substring] = [], log: [Substring] = [], cur = 0, inFront = false
    for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let t = line.trimmingCharacters(in: .whitespaces).lowercased()
      if t == "---", i == 0 || inFront { inFront = (i == 0); continue }   // frontmatter poza podglądem
      if inFront { continue }
      if t == "## state" || t == "## stan" { cur = 1; continue }
      if t == "## log" { cur = 2; continue }
      switch cur { case 1: state.append(line); case 2: log.append(line); default: pre.append(line) }
    }
    let trim = { (x: [Substring]) in x.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
    return (cur == 0 ? trim(pre) : trim(state), trim(log))
  }
}

/// Stan obu zakładek (wątek główny).
public struct GalleryPromptsModel: Equatable, Sendable {
  public static let recentSizes = [0, 10, 50, 100]
  public var status: PromptsStatus?
  public var failure: String?
  public var query = ""
  public var source: String? = nil
  public var results: [PromptItem] = []
  public var total = 0
  public var recent: RecentWindowInfo?
  public var vault: VaultInfo?
  public var plan: VaultPlan?
  public var files: [VaultFileItem] = []
  public var copiedPath: String?
  public var copiedAt: Double = 0
  /// Szlif 14: „Preview 20” na ekranie zgody (nic nie zapisuje); „Not now” odkłada zgodę do następnego otwarcia.
  public var preview: [PromptItem]?
  public var consentDeferred = false
  /// Szlif 15: zakres planu przed budową („30d” albo „all”) i otwarty podgląd pliku vaultu.
  public var vaultScope = "30d"
  public var openFile: (rel: String, state: String, log: String)?
  /// Learn w Terminalu: zdanie po „Write notes in Terminal” / „Copy command” (nil = nic).
  public var notesNote: NotesNote?
  /// Brak Claude Code: zakładka Vault zamiast budowy notatek pokazuje jedno zdanie i „Install Claude Code”.
  public var needsClaude = false

  public init() {}

  /// Ścieżki skilla „modularos-notes”: katalog vaultu i zbiór promptów (z `status` obu tras galerii).
  public var notesPaths: NotesPaths? {
    guard let v = vault?.dir, let c = status?.collection?.dir, v.hasPrefix("/"), c.hasPrefix("/") else { return nil }
    return NotesPaths(vault: v, prompts: c)
  }

  public static let writeNotesInTerminal = "Write notes in Terminal", buildAutomatically = "Build automatically…"
  public static let refreshAutomatically = "Refresh automatically…"
  public static let notesInTerminalText = "Claude Code opens in your notes folder with the modularOS notes skill and writes a note only after you say yes. It runs in your own session, on your plan."
  public static func buildAutomaticallyLine(_ calls: Int) -> String { "Build automatically (\(calls) model calls)" }

  public static func == (a: GalleryPromptsModel, b: GalleryPromptsModel) -> Bool {
    a.status == b.status && a.failure == b.failure && a.query == b.query && a.source == b.source && a.results == b.results
      && a.total == b.total && a.recent == b.recent && a.vault == b.vault && a.plan == b.plan && a.files == b.files
      && a.copiedPath == b.copiedPath && a.copiedAt == b.copiedAt && a.preview == b.preview && a.consentDeferred == b.consentDeferred
      && a.vaultScope == b.vaultScope && a.openFile?.rel == b.openFile?.rel && a.openFile?.state == b.openFile?.state
      && a.openFile?.log == b.openFile?.log
  }

  public static func decodePreview(_ o: [String: Any]) -> [PromptItem]? {
    guard let es = o["sample"] as? [Any] else { return nil }
    return es.enumerated().compactMap { PromptItem.decode($0.element, n: $0.offset) }
  }

  public func copyLabel(_ path: String, now: Double) -> String {
    copiedPath == path && now - copiedAt < GlaukaCopyPath.flashMs ? GlaukaCopyPath.copied : GlaukaCopyPath.label
  }

  public static func size(_ bytes: Int) -> String {
    let mb = Double(bytes) / 1_048_576
    if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
    return mb >= 1 ? String(format: "%.1f MB", mb) : "\(max(0, bytes / 1024)) KB"
  }

  /// Liczba z separatorem tysięcy niezależnie od języka systemu: 3310 → „3,310” (szlif 14).
  public static func count(_ n: Int) -> String {
    let s = String(abs(n)); var out = ""
    for (i, c) in s.enumerated() { if i > 0 && (s.count - i) % 3 == 0 { out.append(",") }; out.append(c) }
    return n < 0 ? "-" + out : out
  }

  public static func ago(_ ms: Double, now: Double) -> String {
    let m = max(0, Int(((now - ms) / 60_000).rounded()))
    if m < 60 { return "\(m) min ago" }
    let h = Int((Double(m) / 60).rounded())
    return h < 48 ? "\(h) h ago" : "\(Int((Double(h) / 24).rounded())) d ago"
  }

  public static func decodeSearch(_ o: [String: Any]) -> ([PromptItem], Int)? {
    guard let es = o["entries"] as? [Any] else { return nil }
    return (es.enumerated().compactMap { PromptItem.decode($0.element, n: $0.offset) }, jsonInt(o["total"]) ?? es.count)
  }

  public static func decodeFiles(_ o: [String: Any]) -> [VaultFileItem]? {
    guard let fs = o["files"] as? [[String: Any]] else { return nil }
    return fs.compactMap { f in
      guard let p = f["path"] as? String else { return nil }
      return VaultFileItem(path: p, rel: (f["rel"] as? String) ?? p, type: (f["type"] as? String) ?? "",
                           title: (f["title"] as? String) ?? "", confidence: f["confidence"] as? String)
    }
  }
}

/// Klient tras 2B (`/api/glauka/prompts`, `/recent`, `/vault`). Odpowiedź surowa `[String: Any]` → dekoder wyżej.
public final class GalleryPromptsClient: @unchecked Sendable {
  public static let promptsPath = "/api/glauka/prompts"
  public static let recentPath = "/api/glauka/recent"
  public static let vaultPath = "/api/glauka/vault"
  let poster: DaemonPoster
  public init(poster: DaemonPoster) { self.poster = poster }
  public typealias Done = @Sendable (Result<[String: Any], GalleryFailure>) -> Void

  public func call(_ path: String, _ body: [String: Any], timeoutMs: Int = 15_000, _ completion: @escaping Done) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.bad("encode"))); return
    }
    poster.postJSON(path: path, body: data, timeoutMs: timeoutMs) { r in
      completion(GalleryClient.interpret(r, decode: { $0 }))
    }
  }
}
