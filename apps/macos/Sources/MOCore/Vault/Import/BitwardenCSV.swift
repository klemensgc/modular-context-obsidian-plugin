// Bitwarden CSV (zwiad-bitwarden.md §2): folder, favorite, type, name, notes, fields, reprompt, login_uri,
// login_username, login_password, login_totp. Tylko login i notatka; `fields` to wiersze „nazwa: wartość” — CSV nie
// mówi, które są ukryte, więc każde pole własne staje się osobną pozycją `token` (nic nie jest zaznaczone z góry).
import Foundation

enum BitwardenCSV {
  static func parse(rows: [[String]], cols: [String: Int]) throws -> RawResult {
    var r = RawResult()
    for cells in rows.dropFirst() {
      let row = CSVRow(cells: cells, cols: cols)
      let title = row.trimmed("name").isEmpty ? "Untitled" : row.trimmed("name")
      let group = row.trimmed("folder").isEmpty ? nil : row.trimmed("folder")
      let type = row.trimmed("type").lowercased()
      let url = row.trimmed("login_uri").split(separator: ",").first.map { String($0) }
      var custom: [(String, String)] = []
      for line in row["fields"].split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let n = line[..<colon].trimmingCharacters(in: .whitespaces)
        let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, !v.isEmpty { custom.append((n, v)) }
      }
      switch type {
      case "login", "":
        if !row.trimmed("login_totp").isEmpty { r.skip(.oneTimeCode) }
        let pw = row["login_password"]
        if !pw.isEmpty {
          r.add(RawEntry(title: title, kind: .login, group: group, username: row.trimmed("login_username").nilIfEmpty,
                         url: url, value: pw))
        } else if custom.isEmpty { r.skip(.empty) }
      case "note":
        let n = row["notes"]
        if !n.isEmpty || custom.isEmpty { r.add(RawEntry(title: title, kind: .note, group: group, value: n)) }
      case "card": r.skip(.card); continue
      case "identity": r.skip(.identity); continue
      default: r.skip(.other); continue
      }
      var seen = Set<String>()
      for (n, v) in custom where !seen.contains(n.lowercased()) {
        seen.insert(n.lowercased())
        r.add(RawEntry(title: title, kind: .token, group: group, url: url, value: v, field: n))
      }
    }
    return r
  }
}

extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}
