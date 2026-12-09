// Sejf haseł dla agentów (kontrakt sejfu v1, projekt §a–§b): model danych aplikacji. Wszystko tu jest BEZ wartości
// sekretów, z wyjątkiem `VaultNewRecord.values` (krótko żyjący nośnik z arkusza dodawania albo z importu prosto do
// pęku kluczy) — taki obiekt nigdy nie jest kodowany do JSON-a poza `VaultStore` i nigdy nie trafia do logu.
// Słowa: rekord (record), prośba (request), dzierżawa (grant), użycie (use).
import Foundation

/// Rodzaj rekordu (projekt §a).
public enum VaultKind: String, Codable, CaseIterable, Sendable, Identifiable {
  case password
  case apiKey = "api-key"
  case token
  case login
  case note

  public var id: String { rawValue }

  /// Pola obowiązkowe rodzaju (`url` w loginie jest opcjonalne).
  public var requiredFields: [String] {
    switch self {
    case .password, .apiKey, .token: return ["value"]
    case .login: return ["username", "password"]
    case .note: return ["text"]
    }
  }

  /// Pola dozwolone rodzaju.
  public var allowedFields: [String] { self == .login ? ["username", "password", "url"] : requiredFields }
}

public enum VaultReveal: String, Codable, Sendable { case ask, never }

public enum VaultSource: String, Codable, Sendable {
  case manual
  case onePassword = "1password"
  case bitwarden
}

/// Pozycja spisu (`index-v1`) — bez wartości.
public struct VaultRecord: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var kind: VaultKind
  public var fields: [String]
  public var labels: [String]
  public var agents: Bool
  public var reveal: VaultReveal
  public var maxTtl: Int
  public var opRefs: [String]
  public var source: VaultSource
  public var createdAt: Int64
  public var updatedAt: Int64
  public var lastUsedAt: Int64?
  public var printedAt: Int64?

  public init(id: String, name: String, kind: VaultKind, fields: [String], labels: [String] = [], agents: Bool = true,
              reveal: VaultReveal = .ask, maxTtl: Int = VaultLimits.maxGrantSec, opRefs: [String] = [],
              source: VaultSource = .manual, createdAt: Int64, updatedAt: Int64, lastUsedAt: Int64? = nil,
              printedAt: Int64? = nil) {
    self.id = id; self.name = name; self.kind = kind; self.fields = fields; self.labels = labels
    self.agents = agents; self.reveal = reveal; self.maxTtl = maxTtl; self.opRefs = opRefs; self.source = source
    self.createdAt = createdAt; self.updatedAt = updatedAt; self.lastUsedAt = lastUsedAt; self.printedAt = printedAt
  }
}

/// Nowy rekord (arkusz „Add a secret” albo import, pakiet 2B). `values` = pole → wartość; jedyny typ modelu z
/// wartościami. `CustomStringConvertible` celowo bez wartości (interpolacja w logu nie wypisze sekretu).
public struct VaultNewRecord: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public var name: String
  public var kind: VaultKind
  public var values: [String: String]
  public var labels: [String]
  public var agents: Bool
  public var reveal: VaultReveal
  public var maxTtl: Int
  public var opRefs: [String]
  public var source: VaultSource

  public init(name: String, kind: VaultKind, values: [String: String], labels: [String] = [], agents: Bool = true,
              reveal: VaultReveal = .ask, maxTtl: Int = VaultLimits.maxGrantSec, opRefs: [String] = [],
              source: VaultSource = .manual) {
    self.name = name; self.kind = kind; self.values = values; self.labels = labels; self.agents = agents
    self.reveal = reveal; self.maxTtl = maxTtl; self.opRefs = opRefs; self.source = source
  }

  public var description: String { "VaultNewRecord(\(kind.rawValue), fields: \(values.keys.sorted()))" }
  public var debugDescription: String { description }
}

/// Wynik importu (pakiet 2B pokazuje: „Imported 14 secrets. Skipped 2 (already there).”).
public struct VaultImportResult: Equatable, Sendable {
  public var imported: Int
  public var skippedExisting: Int
  public var failed: Int
  public init(imported: Int = 0, skippedExisting: Int = 0, failed: Int = 0) {
    self.imported = imported; self.skippedExisting = skippedExisting; self.failed = failed
  }
}

/// Zakres dzierżawy. „Każdy agent” nie istnieje (projekt §b).
public enum VaultScope: String, Codable, Sendable { case agent, project }

/// Kto prosi / dla kogo dzierżawa. `startedAt` i `cwd` aplikacja czyta z jądra (`VaultProc`), nie z usługi.
public struct VaultSubject: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case agent, human }
  public var kind: Kind
  /// `claude` | `codex` | nil (człowiek).
  public var agent: String?
  public var pid: Int32
  public var startedAt: Int64
  /// Nazwa sesji (pomocnicza, z usługi).
  public var label: String?
  /// Katalog roboczy z jądra.
  public var cwd: String?

  public init(kind: Kind, agent: String?, pid: Int32, startedAt: Int64, label: String?, cwd: String?) {
    self.kind = kind; self.agent = agent; self.pid = pid; self.startedAt = startedAt; self.label = label; self.cwd = cwd
  }
}

/// Dzierżawa (`grants-v1`, ramka `vault.grants`).
public struct VaultGrant: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var records: [String]
  public var scope: VaultScope
  public var reveal: Bool
  public var subject: VaultSubject
  public var project: String?
  public var createdAt: Int64
  public var expiresAt: Int64
  public var maxUses: Int?
  public var uses: Int
  /// `kern.boottime` w chwili utworzenia — inny po restarcie Maca = dzierżawa nieważna.
  public var bootTime: Int64

  public var usesLeft: Int? { maxUses.map { max(0, $0 - uses) } }
  public var ttl: Int64 { expiresAt - createdAt }
}

/// Prośba z `sync` (kontrakt §3), po weryfikacji podmiotu w jądrze.
public struct VaultRequest: Equatable, Sendable, Identifiable {
  public var id: String
  public var createdAt: Int64
  public var expiresAt: Int64
  public var subject: VaultSubject
  public var records: [String]
  public var names: [String]
  public var reveal: Bool
  public var uses: Int?
  /// Od agenta — niezaufane (pokazywane jako „Agent says”).
  public var reason: String?
  public var cmd: String?
  public var burst: Int

  public init(id: String, createdAt: Int64, expiresAt: Int64, subject: VaultSubject, records: [String], names: [String],
              reveal: Bool, uses: Int?, reason: String?, cmd: String?, burst: Int) {
    self.id = id; self.createdAt = createdAt; self.expiresAt = expiresAt; self.subject = subject; self.records = records
    self.names = names; self.reveal = reveal; self.uses = uses; self.reason = reason; self.cmd = cmd; self.burst = burst
  }
}

/// Użycie z `sync` (kontrakt §3): aplikacja pieczętuje wartości dla klucza `pub`.
public struct VaultUse: Equatable, Sendable {
  public struct Item: Equatable, Sendable { public var record: String; public var field: String }
  public var useId: String
  public var at: Int64
  public var grantIds: [String]
  public var items: [Item]
  public var pub: String
  public var mode: String
  public var cmd: String?
  public var subjectPid: Int32
  public var callerPid: Int32
}

/// Limity (kontrakt §7) po stronie aplikacji.
public enum VaultLimits {
  public static let maxGrantSec = 86_400
  /// B-2 (noc 18.11): zakres „Any agent in this project” wyłączony, dopóki zmiana zakresu nie wymaga kliknięcia sprzętowego.
  public static let projectScopeEnabled = true
  public static let durations = [900, 3600, 28_800, 86_400]
  public static let revealTtl = 300
  public static let maxRecordsPerGrant = 8
  public static let maxActiveGrants = 32
  public static let maxFieldBytes = 64 * 1024
  public static let maxRecordBytes = 96 * 1024
  public static let maxRecords = 2000
  public static let catalogMax = 1000
  public static let catalogFrameMax = 240 * 1024
  public static let startSkewSec: Int64 = 3
  public static let maxLabels = 8
  public static let journalMax = 1000
}

/// Błędy operacji na sejfie (do interfejsu — `VaultCopy.error`).
public enum VaultError: String, Error, Equatable, Sendable {
  case badName = "bad-name"
  case nameTaken = "name-taken"
  case badLabel = "bad-label"
  case missingField = "missing-field"
  case tooLarge = "too-large"
  case tooMany = "too-many"
  case badTtl = "bad-ttl"
  case notFound = "not-found"
  case storeFailed = "store-failed"
  case unreadable = "unreadable"
}

/// Identyfikatory `rec_` / `req_` / `gr_` / `use_` + 16 hex.
public enum VaultID {
  public static func new(_ prefix: String) -> String {
    var g = SystemRandomNumberGenerator()
    return prefix + "_" + (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
  }

  public static func valid(_ s: String, prefix: String) -> Bool {
    let p = prefix + "_"
    guard s.hasPrefix(p) else { return false }
    let rest = s.dropFirst(p.count)
    return rest.count == 16 && rest.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
  }
}
