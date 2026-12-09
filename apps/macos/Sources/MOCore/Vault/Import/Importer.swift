// Wejście importu: dane pliku (już w pamięci) → rozpoznanie formatu po zawartości → parser → podgląd z nazwami
// i znacznikiem „Already in Secrets” → zapis wybranych przez `VaultImportSink`. Nic nie jest zapisywane ani logowane.
import Foundation

/// Wynik parsera przed nadaniem nazw.
struct RawEntry {
  var title: String
  var kind: VaultKind
  var group: String? = nil
  var username: String? = nil
  var url: String? = nil
  var value: String
  var opRef: String? = nil
  /// Dla pola wyjętego z pozycji (ukryte pole własne) — nazwa pola, dokładana do nazwy rekordu.
  var field: String? = nil
}

struct RawResult {
  var entries: [RawEntry] = []
  var skipped: [ImportSkipReason: Int] = [:]
  mutating func skip(_ r: ImportSkipReason, _ n: Int = 1) { skipped[r, default: 0] += n }
  mutating func add(_ e: RawEntry) {
    if e.value.isEmpty { skip(.empty); return }
    if e.value.utf8.count > VaultLimits.maxFieldBytes { skip(.tooLong); return }
    entries.append(e)
  }
}

public enum VaultImporter {
  /// Rozpoznaje format i buduje podgląd. Dla archiwum `.1pux` woła `unzip` (widok podaje `OnePux.reader(path:)`
  /// dla wybranego pliku; bez niego archiwum daje `unzipFailed`).
  public static func preview(data: Data, existingNames: Set<String>,
                             unzip: (() throws -> Data)? = nil) throws -> ImportPreview {
    guard data.count <= ImportLimits.maxBytes else { throw ImportError.tooLarge }
    if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
      guard let unzip else { throw ImportError.unzipFailed }
      guard let entries = ImportGuard.zipEntryCount(data) else { throw ImportError.unzipFailed }
      guard entries <= ImportGuard.maxZipEntries else { throw ImportError.archiveTooBig }
      let inner = try unzip()
      guard inner.count <= ImportLimits.maxBytes else { throw ImportError.tooLarge }
      let raw = try OnePux.parse(json: try jsonObject(try text(inner)))
      return try finish(.onePux, raw, existingNames)
    }
    let t = try text(data)
    let lead = t.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
    if lead.first == "{" {
      let obj = try jsonObject(t)
      if obj["accounts"] != nil { return try finish(.onePux, try OnePux.parse(json: obj), existingNames) }
      if obj["encrypted"] != nil || obj["items"] != nil { return try finish(.bitwardenJSON, try BitwardenJSON.parse(json: obj), existingNames) }
      throw ImportError.unknownFormat
    }
    if lead.hasPrefix("-----BEGIN") || lead.hasPrefix("2.") { throw ImportError.encrypted }
    let rows = try ImportCSV.parse(t)
    guard let head = rows.first else { throw ImportError.unknownFormat }
    let cols = ImportCSV.header(head)
    if cols["login_password"] != nil && cols["name"] != nil {
      return try finish(.bitwardenCSV, try BitwardenCSV.parse(rows: rows, cols: cols), existingNames)
    }
    if cols["title"] != nil && cols["password"] != nil {
      return try finish(.onePasswordCSV, try OnePasswordCSV.parse(rows: rows, cols: cols), existingNames)
    }
    throw ImportError.unknownFormat
  }

  /// Rekordy do zapisu z zaznaczonych pozycji (nazwa edytowana w widoku ma pierwszeństwo). Pozycje
  /// „Already in Secrets” bez zmienionej nazwy, nazwy zajęte i niepoprawne są liczone w `skipped` i nie trafiają
  /// do magazynu. Zapis robi `VaultController.addImported` (2A), który jeszcze raz sprawdza nazwy w magazynie.
  public static func records(_ preview: ImportPreview, selection: ImportSelection, names: [Int: String] = [:],
                             existingNames: Set<String>) -> (records: [VaultNewRecord], skipped: VaultImportResult) {
    var skipped = VaultImportResult()
    var taken = Set(existingNames.map { $0.lowercased() })
    var out: [VaultNewRecord] = []
    for item in preview.items where selection.ids.contains(item.id) {
      let edited = names[item.id].map { $0.trimmingCharacters(in: .whitespaces) }
      let name = edited ?? item.proposedName
      if (item.alreadyInSecrets && edited == nil) || taken.contains(name.lowercased()) { skipped.skippedExisting += 1; continue }
      guard ImportNames.isValid(name) else { skipped.failed += 1; continue }
      taken.insert(name.lowercased())
      out.append(record(item, name: name, source: preview.format.source))
    }
    return (out, skipped)
  }

  /// Pełny zapis: rekordy → `add` (w aplikacji `VaultController.addImported`) → wynik zsumowany z pominiętymi.
  public static func commit(_ preview: ImportPreview, selection: ImportSelection, names: [Int: String] = [:],
                            existingNames: Set<String>,
                            add: ([VaultNewRecord]) -> VaultImportResult) -> VaultImportResult {
    let (recs, skipped) = records(preview, selection: selection, names: names, existingNames: existingNames)
    var res = recs.isEmpty ? VaultImportResult() : add(recs)
    res.skippedExisting += skipped.skippedExisting
    res.failed += skipped.failed
    return res
  }

  /// Pola rekordu według rodzaju (VaultKind.requiredFields / allowedFields).
  static func record(_ item: ImportItem, name: String, source: VaultSource) -> VaultNewRecord {
    var values: [String: String]
    switch item.kind {
    case .login:
      values = ["username": item.username ?? "", "password": item.value]
      if let u = item.url { values["url"] = u }
    case .note: values = ["text": item.value]
    case .password, .apiKey, .token: values = ["value": item.value]
    }
    return VaultNewRecord(name: name, kind: item.kind, values: values, opRefs: item.opRef.map { [$0] } ?? [], source: source)
  }

  // MARK: - wewnętrzne

  static func finish(_ format: ImportFormat, _ raw: RawResult, _ existing: Set<String>) throws -> ImportPreview {
    // Łączny limit pozycji — także pól ukrytych, których jedna pozycja eksportu może mieć dowolnie wiele.
    guard raw.entries.count <= ImportLimits.maxItems else { throw ImportError.tooManyItems }
    let existingLower = Set(existing.map { $0.lowercased() })
    var namer = ImportNames.Namer(taken: existing)
    var items: [ImportItem] = []
    items.reserveCapacity(raw.entries.count)
    for (i, var e) in raw.entries.enumerated() {
      // Tekst z eksportu do podglądu: bez znaków sterujących, nowych linii i odwracania kierunku (szlif A4).
      e.title = ImportGuard.clean(e.title).nilIfEmpty ?? "Untitled"
      e.group = e.group.map { ImportGuard.clean($0) }.flatMap { $0.nilIfEmpty }
      e.field = e.field.map { ImportGuard.clean($0) }.flatMap { $0.nilIfEmpty }
      e.url = e.url.map { ImportGuard.clean($0, max: ImportGuard.maxURLChars) }.flatMap { $0.nilIfEmpty }
      e.username = e.username.map { ImportGuard.cleanUsername($0) }.flatMap { $0.nilIfEmpty }
      // Login w sejfie wymaga nazwy użytkownika (VaultKind.login.requiredFields); bez niej to samo hasło.
      if e.kind == .login && (e.username ?? "").isEmpty { e.kind = .password; e.username = nil }
      let base = ImportNames.base(title: e.title, field: e.field)
      let name = namer.next(base)
      let title = e.field.map { "\(e.title) · \($0)" } ?? e.title
      items.append(ImportItem(id: i, title: title, kind: e.kind, group: e.group, username: e.username, url: e.url,
                              opRef: e.opRef, proposedName: name,
                              alreadyInSecrets: existingLower.contains(base.lowercased()), value: e.value))
    }
    return ImportPreview(format: format, items: items, skipped: raw.skipped)
  }

  /// UTF-8 (z BOM albo bez), UTF-16 z BOM; inne kodowania → czytelny błąd.
  static func text(_ data: Data) throws -> String {
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      guard let s = String(data: data, encoding: .utf16) else { throw ImportError.notText }
      return s
    }
    guard let s = String(data: data, encoding: .utf8) else { throw ImportError.notText }
    if s.unicodeScalars.contains(where: { $0.value == 0 }) { throw ImportError.notText }
    return s
  }

  static func jsonObject(_ text: String) throws -> [String: Any] {
    guard let d = text.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else {
      throw ImportError.malformed("the JSON cannot be read")
    }
    guard let obj = o as? [String: Any] else { throw ImportError.unknownFormat }
    return obj
  }
}

// Drobne pomocniki do JSON bez typów.
extension Dictionary where Key == String, Value == Any {
  func str(_ k: String) -> String? {
    guard let s = self[k] as? String else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }
  func rawStr(_ k: String) -> String? { self[k] as? String }
  func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
  func arr(_ k: String) -> [[String: Any]] { (self[k] as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
}
