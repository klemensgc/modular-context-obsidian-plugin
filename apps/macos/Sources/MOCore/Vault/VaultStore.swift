// Sejf: spis i rekordy nad `SecretStore` (usługa pęku kluczy `com.receptionos.moduleone.secrets`, projekt §a).
// Konta: `index-v1` (spis bez wartości), `rec_<hex>` (`{v:1, fields:{…}}`). Etykieta każdego wpisu to stałe
// „modularOS Secrets” — nazwy sekretów nie trafiają do atrybutów pęku. Wartości czytane wyłącznie przez
// `values(of:)` (pieczęć, Show/Copy po Touch ID). Log tylko klasami.
import Foundation

public final class VaultStore {
  public static let service = "com.receptionos.moduleone.secrets"
  public static let entryLabel = "modularOS Secrets"
  static let indexAccount = "index-v1"

  private let store: SecretStore
  private let now: () -> Int64
  private let log: (String) -> Void
  public private(set) var records: [VaultRecord] = []
  /// Spis był nieczytelny (inna tożsamość podpisu) — interfejs pokazuje błąd, zapis spisu wstrzymany.
  public private(set) var unreadable = false

  public init(store: SecretStore, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) },
              log: @escaping (String) -> Void = { _ in }) {
    self.store = store; self.now = now; self.log = log
    load()
  }

  struct Index: Codable { var v = 1; var records: [VaultRecord] }
  struct Values: Codable { var v = 1; var fields: [String: String] }

  func load() {
    switch store.read(account: Self.indexAccount) {
    case let .found(d):
      if let i = try? JSONDecoder().decode(Index.self, from: d) { records = i.records; unreadable = false }
      else { log("secrets.store index-bad"); unreadable = true }
    case .missing: records = []; unreadable = false
    case .unavailable: log("secrets.store index-unavailable"); unreadable = true
    }
  }

  @discardableResult
  func saveIndex() -> Bool {
    guard !unreadable, let d = try? JSONEncoder().encode(Index(records: records)) else { return false }
    if store.update(account: Self.indexAccount, data: d) { return true }
    let ok = store.replace(account: Self.indexAccount, label: Self.entryLabel, data: d)
    if !ok { log("secrets.store index-write-failed") }
    return ok
  }

  public func record(_ id: String) -> VaultRecord? { records.first { $0.id == id } }
  public func record(named n: String) -> VaultRecord? { records.first { VaultNames.same($0.name, n) } }

  // MARK: walidacja

  static func validate(_ r: VaultNewRecord, requireValues: Bool) -> VaultError? {
    guard VaultNames.validName(r.name) else { return .badName }
    guard r.labels.count <= VaultLimits.maxLabels, r.labels.allSatisfy(VaultNames.validLabel) else { return .badLabel }
    guard VaultLimits.durations.contains(r.maxTtl) else { return .badTtl }
    if r.values.keys.contains(where: { !r.kind.allowedFields.contains($0) }) { return .missingField }
    if requireValues, r.kind.requiredFields.contains(where: { (r.values[$0] ?? "").isEmpty }) { return .missingField }
    var total = 0
    for v in r.values.values {
      let n = v.utf8.count
      if n > VaultLimits.maxFieldBytes { return .tooLarge }
      total += n
    }
    return total > VaultLimits.maxRecordBytes ? .tooLarge : nil
  }

  // MARK: operacje

  public func add(_ r: VaultNewRecord) -> Result<VaultRecord, VaultError> {
    guard !unreadable else { return .failure(.unreadable) }
    if let e = Self.validate(r, requireValues: true) { return .failure(e) }
    guard record(named: r.name) == nil else { return .failure(.nameTaken) }
    guard records.count < VaultLimits.maxRecords else { return .failure(.tooMany) }
    let t = now()
    let id = VaultID.new("rec")
    let fields = r.kind.allowedFields.filter { !(r.values[$0] ?? "").isEmpty }
    guard let d = try? JSONEncoder().encode(Values(fields: r.values.filter { !$0.value.isEmpty })),
          store.replace(account: id, label: Self.entryLabel, data: d)
    else { log("secrets.store add-failed"); return .failure(.storeFailed) }
    let rec = VaultRecord(id: id, name: r.name, kind: r.kind, fields: fields, labels: r.labels, agents: r.agents,
                          reveal: r.reveal, maxTtl: r.maxTtl, opRefs: r.opRefs, source: r.source, createdAt: t, updatedAt: t)
    records.append(rec)
    guard saveIndex() else {
      records.removeLast(); _ = store.delete(account: id)
      return .failure(.storeFailed)
    }
    return .success(rec)
  }

  /// Edycja. `values` puste pole = zostaw bieżącą wartość; nil = wartości bez zmian.
  public func edit(_ id: String, _ r: VaultNewRecord, values: [String: String]?) -> Result<VaultRecord, VaultError> {
    guard !unreadable else { return .failure(.unreadable) }
    guard let i = records.firstIndex(where: { $0.id == id }) else { return .failure(.notFound) }
    var probe = r; probe.values = values ?? [:]
    if let e = Self.validate(probe, requireValues: false) { return .failure(e) }
    if let other = record(named: r.name), other.id != id { return .failure(.nameTaken) }
    var rec = records[i]
    if let values, values.values.contains(where: { !$0.isEmpty }) || rec.kind != r.kind {
      var merged: [String: String] = [:]
      if rec.kind == r.kind, case let .found(old) = store.read(account: id),
         let o = try? JSONDecoder().decode(Values.self, from: old) { merged = o.fields }
      for (k, v) in values where !v.isEmpty { merged[k] = v }
      merged = merged.filter { r.kind.allowedFields.contains($0.key) }
      if r.kind.requiredFields.contains(where: { (merged[$0] ?? "").isEmpty }) { return .failure(.missingField) }
      guard let d = try? JSONEncoder().encode(Values(fields: merged)), store.replace(account: id, label: Self.entryLabel, data: d)
      else { return .failure(.storeFailed) }
      rec.fields = r.kind.allowedFields.filter { !(merged[$0] ?? "").isEmpty }
    }
    rec.name = r.name; rec.kind = r.kind; rec.labels = r.labels; rec.agents = r.agents; rec.reveal = r.reveal
    rec.maxTtl = r.maxTtl; rec.opRefs = r.opRefs; rec.updatedAt = now()
    let old = records[i]
    records[i] = rec
    guard saveIndex() else { records[i] = old; return .failure(.storeFailed) }
    return .success(rec)
  }

  public func delete(_ id: String) -> Bool {
    guard !unreadable, let i = records.firstIndex(where: { $0.id == id }) else { return false }
    let old = records.remove(at: i)
    guard saveIndex() else { records.insert(old, at: i); return false }
    _ = store.delete(account: id)
    return true
  }

  /// Znaczniki użycia (zapisywane razem ze spisem — wołający decyduje kiedy, `flush`).
  public func markUsed(_ ids: [String], printed: Bool, at t: Int64) {
    for i in records.indices where ids.contains(records[i].id) {
      records[i].lastUsedAt = t
      if printed { records[i].printedAt = t }
    }
  }

  @discardableResult public func flush() -> Bool { saveIndex() }

  /// Wartości jednego rekordu. Jedyne miejsce odczytu wartości z pęku kluczy.
  public func values(of id: String) -> [String: String]? {
    guard record(id) != nil, case let .found(d) = store.read(account: id),
          let v = try? JSONDecoder().decode(Values.self, from: d) else { return nil }
    return v.fields
  }

  /// Lustro dla usługi: tylko `agents:true`, ≤ 1000 pozycji i ≤ 240 KB (nadmiar ucięty, `truncated`).
  public func catalog() -> (items: [VaultRecord], truncated: Bool) {
    let all = records.filter(\.agents).sorted { $0.createdAt < $1.createdAt }
    var out: [VaultRecord] = []
    var bytes = 0
    for r in all {
      let est = 120 + r.name.utf8.count + r.labels.joined().utf8.count + r.opRefs.joined().utf8.count + r.fields.joined().utf8.count
      if out.count >= VaultLimits.catalogMax || bytes + est > VaultLimits.catalogFrameMax { return (out, true) }
      bytes += est
      out.append(r)
    }
    return (out, false)
  }

  /// Rekordy etykiety (`@label`) — rozwijane w chwili prośby.
  public func records(label: String) -> [VaultRecord] { records.filter { $0.labels.contains(label) } }
}
