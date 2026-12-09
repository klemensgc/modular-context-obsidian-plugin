// Sejf: dziennik (`journal-v1`, kontrakt §9) — pierścień 1000 wpisów, zapis najpóźniej 2 s po zdarzeniu i przy
// wyjściu. Zapisywane: identyfikatory rekordów, podmiot, tryb, PIERWSZE słowo polecenia, czas, zakres. Nigdy:
// wartości, pełne polecenie, `reason`, ścieżka pliku importu, klucze, szyfrogramy (typ wpisu nie ma na nie pól).
import Foundation

public struct VaultJournalEntry: Codable, Equatable, Sendable {
  public enum Event: String, Codable, Sendable {
    case asked, allowed, denied, expired, revoked, use, refused, added, edited, deleted, imported, paused, resumed
  }
  public struct Who: Codable, Equatable, Sendable {
    public var kind: String
    public var agent: String?
    public var label: String?
    public var folder: String?
    public var pid: Int32?
  }
  public var at: Int64
  public var event: Event
  public var records: [String]
  public var grant: String?
  public var subject: Who?
  public var mode: String?
  public var cmd: String?
  public var ttl: Int?
  public var scope: String?
  /// Krótka klasa (np. `start-mismatch`, `peer-unknown`, `1password`) albo liczba (import).
  public var note: String?

  public init(at: Int64, event: Event, records: [String] = [], grant: String? = nil, subject: VaultSubject? = nil,
              mode: String? = nil, cmd: String? = nil, ttl: Int? = nil, scope: String? = nil, note: String? = nil) {
    self.at = at; self.event = event; self.records = records; self.grant = grant
    self.subject = subject.map { Who(kind: $0.kind.rawValue, agent: $0.agent, label: $0.label.flatMap { VaultNames.untrusted($0, max: 64) },
                                     folder: VaultNames.folder($0.cwd), pid: $0.pid) }
    self.mode = mode
    self.cmd = VaultJournal.firstWord(cmd)
    self.ttl = ttl; self.scope = scope; self.note = note
  }
}

public final class VaultJournal {
  static let account = "journal-v1"
  public static let flushDelay: Int64 = 2
  public private(set) var entries: [VaultJournalEntry] = []
  private var dirtySince: Int64?

  public init() {}

  struct File: Codable { var v = 1; var entries: [VaultJournalEntry] }

  /// Pierwsze słowo polecenia, bez ścieżki, ≤ 32 znaki, tylko bezpieczne znaki.
  public static func firstWord(_ cmd: String?) -> String? {
    guard let c = cmd, let w = c.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
    let base = (String(w) as NSString).lastPathComponent
    let safe = String(base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || "._-+".unicodeScalars.contains($0) }.prefix(32).map(Character.init))
    return safe.isEmpty ? nil : safe
  }

  public func load(_ store: SecretStore) {
    guard case let .found(d) = store.read(account: Self.account), let f = try? JSONDecoder().decode(File.self, from: d) else { return }
    entries = Array(f.entries.suffix(VaultLimits.journalMax))
  }

  public func add(_ e: VaultJournalEntry) {
    entries.append(e)
    if entries.count > VaultLimits.journalMax { entries.removeFirst(entries.count - VaultLimits.journalMax) }
    if dirtySince == nil { dirtySince = e.at }
  }

  public var dirty: Bool { dirtySince != nil }

  /// Zapis, gdy minęły 2 s od pierwszego niezapisanego wpisu (albo `force` — wyjście aplikacji).
  @discardableResult
  public func flushIfDue(_ store: SecretStore, now: Int64, force: Bool = false) -> Bool {
    guard let s = dirtySince, force || now - s >= Self.flushDelay else { return false }
    guard let d = try? JSONEncoder().encode(File(entries: entries)) else { return false }
    let ok = store.update(account: Self.account, data: d) || store.replace(account: Self.account, label: VaultStore.entryLabel, data: d)
    if ok { dirtySince = nil }
    return ok
  }
}
