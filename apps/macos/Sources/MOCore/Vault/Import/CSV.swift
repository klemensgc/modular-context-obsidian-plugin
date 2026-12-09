// Czytnik CSV dla importu sejfu (projekt.md §f): przecinek, pola w cudzysłowach, podwojony cudzysłów, znaki nowej
// linii wewnątrz pól, CRLF, BOM. Bez logowania i bez zapisu; wartości nie trafiają do opisów błędów.
import Foundation

public enum ImportCSV {
  /// Wiersze jako tablice pól. Puste wiersze (same końce linii) są pomijane. `maxRows` chroni przed ogromnym plikiem.
  public static func parse(_ text: String, maxRows: Int = ImportLimits.maxItems + 1) throws -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var atFieldStart = true
    var scalars = text.unicodeScalars[...]
    if scalars.first == "\u{FEFF}" { scalars = scalars.dropFirst() }
    var it = scalars.makeIterator()
    var pending: Unicode.Scalar? = nil
    func endRow() throws {
      row.append(field); field = ""; atFieldStart = true
      if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
      row = []
      if rows.count > maxRows { throw ImportError.tooManyItems }
    }
    while let c = pending ?? it.next() {
      pending = nil
      if quoted {
        if c == "\"" {
          if let n = it.next() {
            if n == "\"" { field.unicodeScalars.append("\"") } else { quoted = false; pending = n }
          } else { quoted = false }
        } else { field.unicodeScalars.append(c) }
        continue
      }
      switch c {
      case "\"" where atFieldStart: quoted = true; atFieldStart = false
      case ",": row.append(field); field = ""; atFieldStart = true
      case "\r":
        if let n = it.next(), n != "\n" { pending = n }
        try endRow()
      case "\n": try endRow()
      default: field.unicodeScalars.append(c); atFieldStart = false
      }
    }
    if quoted { throw ImportError.malformed("a quoted field is not closed") }
    if !field.isEmpty || !row.isEmpty { try endRow() }
    return rows
  }

  /// Nagłówek → indeks kolumny (małe litery, bez spacji na brzegach).
  public static func header(_ row: [String]) -> [String: Int] {
    var out: [String: Int] = [:]
    for (i, h) in row.enumerated() {
      let k = h.trimmingCharacters(in: .whitespaces).lowercased()
      if out[k] == nil { out[k] = i }
    }
    return out
  }
}

/// Wiersz CSV z dostępem po nazwie kolumny.
struct CSVRow {
  let cells: [String]
  let cols: [String: Int]
  subscript(_ name: String) -> String {
    guard let i = cols[name], i < cells.count else { return "" }
    return cells[i]
  }
  func trimmed(_ name: String) -> String { self[name].trimmingCharacters(in: .whitespacesAndNewlines) }
}
