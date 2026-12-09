// Dziennik zmian wprowadzonych przez agenta (kontrakt N17 §8), jedyny: plik aplikacji `agent-changes.json` w katalogu
// wsparcia aplikacji, prawa 0600 (katalog 0700). Dopisuje go wykonawca `app.do` (także odpowiedzi `declined`
// i `timeout`; `failed` z przyczyną z zamkniętej listy, pole opcjonalne, więc starszy plik czyta się dalej), czyta
// `app.log` (polecenie `modularos log`) i Settings › Agents › „Changes by agents”.
// Najwyżej `maxEntries` wpisów i `maxAgeDays` dni; starsze wypadają przy zapisie i odczycie. Wartość `personal`
// stoi jako `(changed)`, wartość `secret` i wartość akcji nie stoi wcale. Dziennik nie jest obroną: niczego nie blokuje.
// Wątek główny.
import Foundation
import MOCore

final class AgentChangeStore: AgentChangeLogging {
  static let maxEntries = 200
  static let maxAgeDays = 90
  /// Wartość `personal` w dzienniku i w Settings › Agents.
  static let personalShown = "(changed)"

  /// Dziennik aplikacji (w przebiegu testów: plik w katalogu tymczasowym procesu).
  static let app = AgentChangeStore(path: AgentChangeStore.defaultPath)

  static var defaultPath: String {
    if TestRun.isActive {
      return (NSTemporaryDirectory() as NSString).appendingPathComponent("modularos-agent-changes-\(getpid()).json")
    }
    return (AppConfig.paths.appSupportDir as NSString).appendingPathComponent("agent-changes.json")
  }

  let path: String
  private let now: () -> Date
  private var cache: [AgentChangeEntry]?
  /// Po każdym dopisanym wpisie (Settings › Agents odświeża listę).
  var onChange: (() -> Void)?

  init(path: String, now: @escaping () -> Date = Date.init) {
    self.path = path
    self.now = now
  }

  /// Wpis gotowy do zapisu: `personal` jako `(changed)`, `secret` bez wartości (wartość robi `AgentChangeEntry`).
  /// Przyczyna (`cause`) tylko przy `failed`, z zamkniętej listy.
  static func entry(at: Date, agent: AgentCaller, key: AgentOpKey, value: String, result: AppOpsResult,
                    cause: AppOpsCause? = nil) -> AgentChangeEntry {
    var e = AgentChangeEntry(at: at, agent: agent, key: key, value: value, result: result, cause: cause)
    let spec = AgentOperations.spec(key)
    if spec.kind == .do { e.value = "" }
    if spec.value == .personal { e.value = personalShown }
    if spec.value == .secret || spec.opClass == .secret { e.value = "" }
    return e
  }

  func append(_ e: AgentChangeEntry) {
    var list = load()
    list.append(e)
    list = Self.trimmed(list, now: now())
    cache = list
    save(list)
    onChange?()
  }

  func recent(limit: Int) -> [AgentChangeEntry] {
    let list = Self.trimmed(load(), now: now())
    return Array(list.suffix(max(0, limit)))
  }

  /// Najwyżej `maxEntries` najnowszych, nie starszych niż `maxAgeDays`.
  static func trimmed(_ list: [AgentChangeEntry], now: Date) -> [AgentChangeEntry] {
    let oldest = now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
    return Array(list.filter { $0.at >= oldest }.suffix(maxEntries))
  }

  private func load() -> [AgentChangeEntry] {
    if let cache { return cache }
    let d = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
    let list = (try? Self.decoder.decode([AgentChangeEntry].self, from: d)) ?? []
    cache = list
    return list
  }

  private func save(_ list: [AgentChangeEntry]) {
    let url = URL(fileURLWithPath: path)
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
      let d = try Self.encoder.encode(list)
      // Plik powstaje od razu z prawami 0600 (bez chwili z prawami domyślnymi).
      if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) }
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      let h = try FileHandle(forWritingTo: url)
      defer { try? h.close() }
      try h.truncate(atOffset: 0)
      try h.write(contentsOf: d)
    } catch {
      log("agent.changes save-failed")
    }
  }

  private static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    return e
  }()

  private static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()
}
