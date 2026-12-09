// Bitwarden JSON nieszyfrowany (zwiad-bitwarden.md §2): { encrypted: false, folders:[{id,name}], items:[{type, name,
// notes, folderId, login{username,password,totp,uris[{uri}]}, fields[{name,value,type}], deletedDate, …}] }.
// Typy: 1 login, 2 notatka, 3 karta, 4 tożsamość, 5 klucz SSH. Pola własne typu 1 (ukryte) → rekordy POZYCJA_POLE.
// Eksport szyfrowany (kontem albo hasłem) → czytelny błąd. Napisane z opisu formatu, bez kodu Bitwardena.
import Foundation

enum BitwardenJSON {
  static func parse(json: [String: Any]) throws -> RawResult {
    if (json["encrypted"] as? Bool) == true || json["encKeyValidation_DO_NOT_EDIT"] != nil || json["passwordProtected"] != nil {
      throw ImportError.encrypted
    }
    guard let items = json["items"] as? [Any] else { throw ImportError.malformed("items are missing") }
    if items.count > ImportLimits.maxItems { throw ImportError.tooManyItems }
    var folders: [String: String] = [:]
    for f in json.arr("folders") { if let id = f.str("id"), let n = f.str("name") { folders[id] = n } }
    var r = RawResult()
    for case let item as [String: Any] in items {
      if item["deletedDate"] is String { r.skip(.archived); continue }
      let title = item.str("name") ?? "Untitled"
      let group = item.str("folderId").flatMap { folders[$0] }
      if item["attachments"] is [Any] { r.skip(.attachment) }
      let type = (item["type"] as? NSNumber)?.intValue ?? 0
      let login = item.dict("login") ?? [:]
      let url = login.arr("uris").first?.str("uri")
      var hidden: [(String, String)] = []
      for f in item.arr("fields") where (f["type"] as? NSNumber)?.intValue == 1 {
        if let v = f.rawStr("value"), !v.isEmpty { hidden.append((f.str("name") ?? "field", v)) }
      }
      switch type {
      case 1:
        if login.str("totp") != nil { r.skip(.oneTimeCode) }
        let pw = login.rawStr("password") ?? ""
        if !pw.isEmpty {
          r.add(RawEntry(title: title, kind: .login, group: group, username: login.str("username"), url: url, value: pw))
        } else if hidden.isEmpty { r.skip(.empty) }
      case 2:
        let n = item.rawStr("notes") ?? ""
        if !n.isEmpty || hidden.isEmpty { r.add(RawEntry(title: title, kind: .note, group: group, value: n)) }
      case 3: r.skip(.card); continue
      case 4: r.skip(.identity); continue
      case 5: r.skip(.sshKey); continue
      default: r.skip(.other); continue
      }
      var seen = Set<String>()
      for (name, v) in hidden where !seen.contains(name.lowercased()) {
        seen.insert(name.lowercased())
        r.add(RawEntry(title: title, kind: .token, group: group, url: url, value: v, field: name))
      }
    }
    return r
  }
}
