// Model importu sejfu (projekt.md §f, plan.md 2B). Czysta logika bez AppKit: rozpoznanie formatu po zawartości,
// pozycje do podglądu (nazwa, rodzaj, długość wartości — nigdy wartość w opisie), liczniki pominiętych według rodzaju,
// wybór (nic z góry) i zapis przez `VaultImportSink` (implementuje magazyn z pakietu 2A albo atrapa w testach).
// Parsery niczego nie logują i nie zapisują na dysk; plik źródłowy nie jest kopiowany.
import Foundation

public enum ImportLimits {
  /// Najwięcej bajtów pliku eksportu (projekt.md §f pkt 2).
  public static let maxBytes = 64 * 1024 * 1024
  /// Najwięcej pozycji w jednym pliku (ochrona interfejsu i pamięci).
  public static let maxItems = 20_000
  /// Najdłuższa wartość jednego pola (dłuższe pozycje są pomijane jako „too long”).
  public static let maxValueBytes = 64 * 1024
}

public enum ImportFormat: String, Sendable, CaseIterable {
  case onePux = "1pux"
  case onePasswordCSV = "1password-csv"
  case bitwardenJSON = "bitwarden-json"
  case bitwardenCSV = "bitwarden-csv"

  /// Nazwa źródła do dziennika i wyniku („Imported 14 secrets from a 1Password export”).
  public var source: VaultSource {
    switch self {
    case .onePux, .onePasswordCSV: return .onePassword
    case .bitwardenJSON, .bitwardenCSV: return .bitwarden
    }
  }

  public var sourceName: String {
    switch self {
    case .onePux, .onePasswordCSV: return "1Password"
    case .bitwardenJSON, .bitwardenCSV: return "Bitwarden"
    }
  }
}

/// Powód pominięcia — liczony, nie wymieniany z nazwy (dziennik bez nazw pominiętych pozycji).
public enum ImportSkipReason: String, Sendable, CaseIterable {
  case card = "cards"
  case identity = "identities"
  case document = "documents"
  case sshKey = "SSH keys"
  case oneTimeCode = "one-time codes"
  case attachment = "attachments"
  case archived = "archived or deleted items"
  case empty = "items without a secret"
  case tooLong = "values that are too long"
  case other = "other item types"
}

public struct ImportError: Error, Equatable, Sendable, CustomStringConvertible {
  public let code: String
  public let message: String
  public var description: String { message }
  public static let unknownFormat = ImportError(code: "unknown-format",
    message: "This file is not a 1Password (.1pux or CSV) or Bitwarden (JSON or CSV) export.")
  public static let tooLarge = ImportError(code: "too-large", message: "The file is larger than 64 MB.")
  public static let tooManyItems = ImportError(code: "too-many", message: "The file has more than 20,000 items.")
  public static let notText = ImportError(code: "encoding",
    message: "The file is not readable text. Export it again as UTF-8.")
  public static let encrypted = ImportError(code: "encrypted",
    message: "This export is encrypted. Export again and choose the unencrypted format (.json or .csv), then delete the file after import.")
  public static let unreadable = ImportError(code: "unreadable",
    message: "This is not a file that can be imported. Choose the export file itself.")
  public static let archiveTooBig = ImportError(code: "archive-too-big",
    message: "The .1pux archive has too many files inside or takes too long to open. Export it again from 1Password.")
  public static let unzipFailed = ImportError(code: "unzip",
    message: "Could not open the .1pux archive. Export it again from 1Password.")
  public static func malformed(_ what: String) -> ImportError {
    ImportError(code: "malformed", message: "The file looks damaged: \(what).")
  }
}

/// Jedna pozycja do podglądu. `value` żyje tylko w pamięci; `description` go nie zawiera.
public struct ImportItem: Identifiable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public let id: Int
  /// Tytuł z menedżera (dla pola z pozycji: „Tytuł · pole”).
  public let title: String
  public let kind: VaultKind
  /// Sejf / folder w źródle (tylko do podglądu).
  public let group: String?
  public let username: String?
  public let url: String?
  /// Odwołanie `op://Sejf/Pozycja/pole` (tylko z `.1pux`), do `opRefs`.
  public let opRef: String?
  /// Proponowana nazwa rekordu (edytowalna w widoku; po kolizji z sufiksem `_2`).
  public var proposedName: String
  /// Nazwa bazowa już jest w sejfie.
  public var alreadyInSecrets: Bool
  let value: String

  public var valueLength: Int { value.count }
  public var description: String { "ImportItem(\(id), \(proposedName), \(kind.rawValue), \(valueLength) chars)" }
  public var debugDescription: String { description }
}

public struct ImportPreview: Sendable {
  public let format: ImportFormat
  public internal(set) var items: [ImportItem]
  public let skipped: [ImportSkipReason: Int]

  public func count(of kind: VaultKind) -> Int { items.filter { $0.kind == kind }.count }

  /// „Not imported: 12 cards, 3 identities” albo nil.
  public var skippedSummary: String? {
    let parts = ImportSkipReason.allCases.compactMap { r -> String? in
      guard let n = skipped[r], n > 0 else { return nil }
      return "\(n) \(r.rawValue)"
    }
    return parts.isEmpty ? nil : "Not imported: " + parts.joined(separator: ", ")
  }
}

/// Filtry podglądu (makiety.html §4).
public enum ImportFilter: Sendable {
  case all, apiKeysAndTokens, logins, notes
  public func matches(_ item: ImportItem) -> Bool {
    switch self {
    case .all: return true
    case .apiKeysAndTokens: return item.kind == .apiKey || item.kind == .token
    case .logins: return item.kind == .login || item.kind == .password
    case .notes: return item.kind == .note
    }
  }
}

extension VaultImportResult {
  /// „Imported 14 secrets. Skipped 2 (already there).”
  public var summary: String {
    var s = "Imported \(imported) \(imported == 1 ? "secret" : "secrets")."
    if skippedExisting > 0 { s += " Skipped \(skippedExisting) (already there)." }
    if failed > 0 { s += " \(failed) could not be saved." }
    return s
  }

  /// Zdanie do dziennika: bez ścieżki i bez nazw (projekt.md §f pkt 7).
  public func journalLine(_ format: ImportFormat) -> String {
    "Imported \(imported) \(imported == 1 ? "secret" : "secrets") from a \(format.sourceName) export"
  }
}

/// Wybór pozycji: nic nie jest zaznaczone z góry.
public struct ImportSelection: Sendable {
  public private(set) var ids: Set<Int> = []
  public init() {}
  public mutating func toggle(_ id: Int) { if ids.contains(id) { ids.remove(id) } else { ids.insert(id) } }
  public mutating func set(_ id: Int, _ on: Bool) { if on { ids.insert(id) } else { ids.remove(id) } }
  /// „Select all shown” — tylko pozycje widoczne pod filtrem i nieobecne w sejfie.
  public mutating func selectAllShown(_ preview: ImportPreview, filter: ImportFilter) {
    for it in preview.items where filter.matches(it) && !it.alreadyInSecrets { ids.insert(it.id) }
  }
  public mutating func clear() { ids = [] }
}
