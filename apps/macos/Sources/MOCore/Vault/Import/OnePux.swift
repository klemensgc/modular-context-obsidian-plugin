// 1Password .1pux: archiwum ZIP z plikiem export.data (JSON). Parser napisany z opisu formatu (zwiad-bitwarden.md §2),
// bez kodu Bitwardena. Struktura: accounts[].vaults[].{attrs.name, items[]}; pozycja: categoryUuid, state,
// overview{title, url, urls[]}, details{loginFields[], password, notesPlain, sections[].fields[], documentAttributes}.
import Foundation

public enum OnePux {
  /// Kategorie 1Password (categoryUuid).
  enum Category: String {
    case login = "001", creditCard = "002", secureNote = "003", identity = "004", password = "005", document = "006"
    case softwareLicense = "100", bankAccount = "101", database = "102", driversLicense = "103", outdoorLicense = "104"
    case membership = "105", passport = "106", rewards = "107", ssn = "108", router = "109", server = "110"
    case email = "111", apiCredential = "112", medical = "113", sshKey = "114"
  }

  /// Czytnik `export.data` dla pliku wybranego przez właściciela: `unzip -p` czyta archiwum z jego miejsca i oddaje
  /// `export.data` na rurę — nic nie jest kopiowane ani rozpakowywane na dysk.
  public static func reader(path: String) -> () throws -> Data { { try runUnzip(path) } }

  /// Uruchamia `/usr/bin/unzip -p <archiwum> export.data`, czyta stdout do limitu 64 MB. `-p` pisze wyłącznie na
  /// stdout: wpisy „../…”, ścieżki bezwzględne i dowiązania w archiwum nie tworzą żadnych plików (szlif A4).
  /// stderr idzie do /dev/null (pełna rura stderr zatrzymałaby `unzip` przy tysiącach ostrzeżeń), a po
  /// `ImportGuard.unzipTimeoutSec` proces jest zabijany.
  public static func runUnzip(_ path: String, timeout: Double = ImportGuard.unzipTimeoutSec) throws -> Data {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    // „--” — ścieżka zaczynająca się od „-” nie staje się opcją.
    p.arguments = ["-p", "-qq", "--", path, "export.data"]
    let out = Pipe()
    p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { throw ImportError.unzipFailed }
    let timedOut = Flag()
    let killer = DispatchWorkItem { [weak p] in
      guard let p, p.isRunning else { return }
      timedOut.set(); p.terminate()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    defer { killer.cancel() }
    var data = Data()
    while true {
      let chunk = out.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      data.append(chunk)
      if data.count > ImportLimits.maxBytes { p.terminate(); p.waitUntilExit(); throw ImportError.tooLarge }
    }
    p.waitUntilExit()
    if timedOut.value { throw ImportError.archiveTooBig }
    guard p.terminationStatus == 0, !data.isEmpty else { throw ImportError.unzipFailed }
    return data
  }

  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.lock(); on = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
  }

  static func parse(json: [String: Any]) throws -> RawResult {
    guard let accounts = json["accounts"] as? [Any] else { throw ImportError.malformed("accounts are missing") }
    var r = RawResult()
    var count = 0
    for case let account as [String: Any] in accounts {
      for vault in account.arr("vaults") {
        let vaultName = vault.dict("attrs")?.str("name")
        for item in vault.arr("items") {
          count += 1
          if count > ImportLimits.maxItems { throw ImportError.tooManyItems }
          take(item, vault: vaultName, into: &r)
        }
      }
    }
    return r
  }

  static func take(_ item: [String: Any], vault: String?, into r: inout RawResult) {
    if let state = item.str("state"), state != "active" { r.skip(.archived); return }
    let overview = item.dict("overview") ?? [:]
    let details = item.dict("details") ?? [:]
    let title = overview.str("title") ?? "Untitled"
    let url = overview.str("url") ?? overview.arr("urls").first?.str("url")
    if details["documentAttributes"] != nil {
      r.skip(.attachment)
    }
    let cat = Category(rawValue: item.str("categoryUuid") ?? "")
    // Pola sekcji: TOTP pomijane (liczone), ukryte pola → osobne rekordy POZYCJA_POLE (token).
    var hidden: [(name: String, value: String)] = []
    var usedHidden: String? = nil
    for section in details.arr("sections") {
      for field in section.arr("fields") {
        guard let value = field.dict("value") else { continue }
        if value["totp"] != nil { r.skip(.oneTimeCode); continue }
        if let v = value["concealed"] as? String, !v.isEmpty {
          hidden.append((field.str("title") ?? field.str("id") ?? "field", v))
        }
      }
    }
    func loginField(_ designation: String) -> String? {
      details.arr("loginFields").first { $0.str("designation") == designation }?.rawStr("value")
    }
    func ref(_ field: String) -> String? { ImportNames.opRef(vault: vault, item: title, field: field) }

    switch cat {
    case .login?:
      let pw = loginField("password") ?? ""
      if !pw.isEmpty {
        r.add(RawEntry(title: title, kind: .login, group: vault, username: loginField("username"), url: url,
                       value: pw, opRef: ref("password")))
      } else if hidden.isEmpty { r.skip(.empty) }
    case .password?:
      let pw = details.rawStr("password") ?? ""
      if !pw.isEmpty || hidden.isEmpty {
        r.add(RawEntry(title: title, kind: .password, group: vault, username: nil, url: url, value: pw, opRef: ref("password")))
      }
    case .apiCredential?:
      // Główna wartość: pole „credential” (id albo tytuł), inaczej pierwsze ukryte.
      var cred: (name: String, value: String)? = nil
      for section in details.arr("sections") {
        for field in section.arr("fields") where field.str("id") == "credential" || field.str("title")?.lowercased() == "credential" {
          if let v = field.dict("value")?.rawStr("concealed") ?? field.dict("value")?.rawStr("string"), !v.isEmpty {
            cred = (field.str("title") ?? "credential", v)
          }
        }
      }
      if cred == nil, let first = hidden.first { cred = first }
      if let cred {
        usedHidden = cred.name
        r.add(RawEntry(title: title, kind: .apiKey, group: vault, username: nil, url: url, value: cred.value,
                       opRef: ref(cred.name)))
      } else { r.skip(.empty) }
    case .secureNote?:
      let note = details.rawStr("notesPlain") ?? ""
      if !note.isEmpty || hidden.isEmpty {
        r.add(RawEntry(title: title, kind: .note, group: vault, username: nil, url: url, value: note, opRef: ref("notesPlain")))
      }
    case .creditCard?, .bankAccount?: r.skip(.card); return
    case .identity?, .driversLicense?, .passport?, .ssn?, .outdoorLicense?, .membership?, .rewards?, .medical?:
      r.skip(.identity); return
    case .document?: r.skip(.document); return
    case .sshKey?: r.skip(.sshKey); return
    default: r.skip(.other); return
    }
    var seen = Set<String>()
    for h in hidden where h.name != usedHidden {
      let key = h.name.lowercased()
      if seen.contains(key) { continue }
      seen.insert(key)
      r.add(RawEntry(title: title, kind: .token, group: vault, username: nil, url: url, value: h.value,
                     opRef: ImportNames.opRef(vault: vault, item: title, field: h.name), field: h.name))
    }
  }
}
