// 1Password CSV (zwiad-bitwarden.md §2; ubogi zapas za .1pux): kolumny po nazwach — Title, Url/Website, Username,
// Password, OTPAuth, Notes, opcjonalnie Type i Archived. Bez sekcji i pól ukrytych, bez odwołań op:// (CSV nie niesie
// nazwy sejfu). Napisane z opisu formatu.
import Foundation

enum OnePasswordCSV {
  static func parse(rows: [[String]], cols: [String: Int]) throws -> RawResult {
    var r = RawResult()
    for cells in rows.dropFirst() {
      let row = CSVRow(cells: cells, cols: cols)
      let archived = row.trimmed("archived").lowercased()
      if archived == "true" || archived == "1" { r.skip(.archived); continue }
      let type = row.trimmed("type").lowercased()
      switch type {
      case "", "login", "password", "secure note", "securenote", "api credential", "api_credential": break
      case "credit card", "creditcard", "bank account": r.skip(.card); continue
      case "identity", "passport", "driver license", "social security number", "membership": r.skip(.identity); continue
      case "document": r.skip(.document); continue
      case "ssh key": r.skip(.sshKey); continue
      default: r.skip(.other); continue
      }
      let title = row.trimmed("title").isEmpty ? "Untitled" : row.trimmed("title")
      let url = (row.trimmed("url").nilIfEmpty ?? row.trimmed("website").nilIfEmpty)
      let user = row.trimmed("username").nilIfEmpty
      if !row.trimmed("otpauth").isEmpty || !row.trimmed("one-time password").isEmpty { r.skip(.oneTimeCode) }
      let pw = row["password"]
      if !pw.isEmpty {
        let kind: VaultKind = type == "api credential" || type == "api_credential" ? .apiKey
          : (type == "password" || (user == nil && url == nil && type.isEmpty) ? .password : .login)
        r.add(RawEntry(title: title, kind: kind, group: nil, username: user, url: url, value: pw))
      } else if !row["notes"].isEmpty {
        r.add(RawEntry(title: title, kind: .note, group: nil, value: row["notes"]))
      } else { r.skip(.empty) }
    }
    return r
  }
}
