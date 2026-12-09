// Import sejfu (plan.md 2B, projekt.md §f): cztery formaty rozpoznawane po zawartości, mapowanie rodzajów, liczniki
// pominiętych, nazwy i kolizje, wybór (nic z góry), zapis przez atrapę magazynu, odporność (szyfrowane, złe kodowanie,
// ogromne pliki), brak nowych plików. Wszystkie dane są ZMYŚLONE i zapisane jako napisy w teście.
import Foundation
import MOCore
import Testing

/// Atrapa magazynu: `VaultController.addImported` w miniaturze (nazwa zajęta = pominięta, `failOn` = błąd zapisu).
private final class FakeStore {
  var names: Set<String>
  var saved: [VaultNewRecord] = []
  var failOn: String? = nil
  init(_ names: Set<String> = []) { self.names = names }
  func add(_ items: [VaultNewRecord]) -> VaultImportResult {
    var r = VaultImportResult()
    for it in items {
      if names.contains(where: { $0.lowercased() == it.name.lowercased() }) { r.skippedExisting += 1; continue }
      if it.name == failOn { r.failed += 1; continue }
      saved.append(it); names.insert(it.name); r.imported += 1
    }
    return r
  }
}

private func preview(_ text: String, existing: Set<String> = []) throws -> ImportPreview {
  try VaultImporter.preview(data: Data(text.utf8), existingNames: existing)
}

private let bitwardenJSON = """
{ "encrypted": false,
  "folders": [ { "id": "f1", "name": "Agents" } ],
  "items": [
    { "id": "1", "type": 1, "name": "GitHub — personal", "folderId": "f1", "notes": null,
      "login": { "username": "jan@example.invalid", "password": "fake-\("gh")-pass-0001", "totp": "otpauth://fake",
                 "uris": [ { "uri": "https://github.example.invalid" } ] },
      "fields": [ { "name": "token", "value": "fake-gh-token-0002", "type": 1 },
                  { "name": "plain", "value": "visible", "type": 0 } ] },
    { "id": "2", "type": 2, "name": "Deploy note", "notes": "fake-note-0003", "secureNote": { "type": 0 } },
    { "id": "3", "type": 3, "name": "Card", "card": {} },
    { "id": "4", "type": 4, "name": "Me", "identity": {} },
    { "id": "5", "type": 5, "name": "Key", "sshKey": {} },
    { "id": "6", "type": 1, "name": "Old", "deletedDate": "2026-01-01T00:00:00Z", "login": { "password": "fake-\("old")-0004" } },
    { "id": "7", "type": 1, "name": "Empty login", "login": { "username": "x" } },
    { "id": "8", "type": 1, "name": "GitHub personal", "login": { "password": "fake-\("dup")-0005" } }
  ] }
"""

@Suite struct VaultImportTests {
  @Test func bitwardenJSONMapujeRodzajeILiczyPominiete() throws {
    let p = try preview(bitwardenJSON)
    #expect(p.format == .bitwardenJSON)
    #expect(p.items.map(\.kind) == [.login, .token, .note, .password])   // login bez użytkownika → hasło
    #expect(p.items.map(\.proposedName) == ["GITHUB_PERSONAL", "GITHUB_PERSONAL_TOKEN", "DEPLOY_NOTE", "GITHUB_PERSONAL_2"])
    #expect(p.items[0].group == "Agents" && p.items[0].username == "jan@example.invalid")
    #expect(p.items[0].url == "https://github.example.invalid")
    #expect(p.items[0].valueLength == "fake-gh-pass-0001".count)
    #expect(p.skipped[.card] == 1 && p.skipped[.identity] == 1 && p.skipped[.sshKey] == 1)
    #expect(p.skipped[.archived] == 1 && p.skipped[.empty] == 1 && p.skipped[.oneTimeCode] == 1)
    #expect(p.skippedSummary?.hasPrefix("Not imported: 1 cards, 1 identities") == true)
  }

  @Test func opisPozycjiNieZawieraWartosci() throws {
    let p = try preview(bitwardenJSON)
    for it in p.items {
      #expect(!"\(it)".contains("fake-"))
      #expect(!String(reflecting: it).contains("fake-"))
    }
  }

  @Test func eksportSzyfrowanyDajeCzytelnyBlad() {
    for text in [#"{"encrypted": true, "encKeyValidation_DO_NOT_EDIT": "2.x|y|z", "items": []}"#,
                 #"{"encrypted": true, "passwordProtected": true, "salt": "c2FsdA==", "kdfType": 0, "data": "2.a|b|c"}"#] {
      #expect(throws: ImportError.encrypted) { try preview(text) }
    }
  }

  @Test func bitwardenCSVZPolamiWieloliniowymi() throws {
    let csv = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\r\n"
      + "Agents,,login,Stripe test,\"line1\nline2, with comma\",\"api: fake-stripe-0006\nother: fake-other-0007\",0,https://stripe.example.invalid,me,\"fake-\"\"quoted\"\"-0008\",\r\n"
      + ",,note,Server notes,\"fake-note-0009\",,0,,,,\r\n"
      + ",,card,Visa,,,0,,,,\r\n"
    let p = try preview(csv)
    #expect(p.format == .bitwardenCSV)
    #expect(p.items.map(\.proposedName) == ["STRIPE_TEST", "STRIPE_TEST_API", "STRIPE_TEST_OTHER", "SERVER_NOTES"])
    #expect(p.items[0].valueLength == "fake-\"quoted\"-0008".count)
    #expect(p.skipped[.card] == 1)
  }

  @Test func onePasswordCSV() throws {
    let csv = "\u{FEFF}Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\n"
      + "OpenAI,https://openai.example.invalid,me,fake-openai-0010,,false,false,,\n"
      + "Lone password,,,fake-lone-0011,,false,false,,\n"
      + "Archived one,,me,fake-arch-0012,,false,true,,\n"
      + "With otp,https://x.invalid,me,fake-otp-0013,otpauth://fake,false,false,,\n"
      + "Just notes,,,,,false,false,,fake-notes-0014\n"
    let p = try preview(csv)
    #expect(p.format == .onePasswordCSV)
    #expect(p.items.map(\.kind) == [.login, .password, .login, .note])
    #expect(p.items.allSatisfy { $0.opRef == nil })
    #expect(p.skipped[.archived] == 1 && p.skipped[.oneTimeCode] == 1)
  }

  @Test func onePuxZArchiwumZipBezNowychPlikow() throws {
    let json = """
    { "accounts": [ { "attrs": { "name": "Fake" }, "vaults": [ { "attrs": { "name": "Agents" }, "items": [
      { "categoryUuid": "001", "state": "active", "overview": { "title": "GitHub", "url": "https://github.example.invalid" },
        "details": { "loginFields": [ { "designation": "username", "value": "me" }, { "designation": "password", "value": "fake-1pux-0015" } ],
                     "sections": [ { "title": "", "fields": [ { "title": "token", "id": "t1", "value": { "concealed": "fake-1pux-0016" } },
                                                          { "title": "one-time", "id": "o1", "value": { "totp": "otpauth://fake" } } ] } ] } },
      { "categoryUuid": "112", "state": "active", "overview": { "title": "Anthropic API" },
        "details": { "sections": [ { "fields": [ { "title": "credential", "id": "credential", "value": { "concealed": "fake-1pux-0017" } },
                                                 { "title": "type", "id": "type", "value": { "string": "bearer" } } ] } ] } },
      { "categoryUuid": "005", "state": "active", "overview": { "title": "Wi-Fi/Home" }, "details": { "password": "fake-\("1pux")-0018" } },
      { "categoryUuid": "003", "state": "active", "overview": { "title": "Zażółć notatkę" }, "details": { "notesPlain": "fake-1pux-0019" } },
      { "categoryUuid": "002", "state": "active", "overview": { "title": "Card" }, "details": {} },
      { "categoryUuid": "006", "state": "active", "overview": { "title": "Scan" }, "details": { "documentAttributes": { "fileName": "a.pdf" } } },
      { "categoryUuid": "114", "state": "active", "overview": { "title": "SSH" }, "details": {} },
      { "categoryUuid": "001", "state": "archived", "overview": { "title": "Old" }, "details": {} }
    ] } ] } ] }
    """
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-sejf-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(json.utf8).write(to: dir.appendingPathComponent("export.data"))
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = dir
    zip.arguments = ["-q", "fake.1pux", "export.data"]
    try zip.run(); zip.waitUntilExit()
    #expect(zip.terminationStatus == 0)
    try FileManager.default.removeItem(at: dir.appendingPathComponent("export.data"))
    let archive = dir.appendingPathComponent("fake.1pux")

    let tmp = FileManager.default.temporaryDirectory
    let before = Set(try FileManager.default.contentsOfDirectory(atPath: tmp.path))
    let beforeDir = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    let p = try VaultImporter.preview(data: try Data(contentsOf: archive), existingNames: ["github"],
                                      unzip: OnePux.reader(path: archive.path))
    let after = Set(try FileManager.default.contentsOfDirectory(atPath: tmp.path))
    // „TemporaryDirectory.*” zakładają równoległe testy i Foundation — nie import.
    // Korekta bramki 5: równoległe testy zakładają tu własne katalogi — liczą się tylko pliki, które mógłby
    // zostawić unzip/import (export.data, *.1pux, mo-import*).
    #expect(after.subtracting(before).filter { $0.hasPrefix("export") || $0.hasSuffix(".1pux") || $0.hasPrefix("mo-import") }.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == beforeDir)

    #expect(p.format == .onePux)
    #expect(p.items.map(\.kind) == [.login, .token, .apiKey, .password, .note])
    #expect(p.items.map(\.proposedName) == ["GITHUB_2", "GITHUB_TOKEN", "ANTHROPIC_API", "WI_FI_HOME", "ZAZOLC_NOTATKE"])
    #expect(p.items[0].alreadyInSecrets && !p.items[1].alreadyInSecrets)
    #expect(p.items[0].opRef == "op://Agents/GitHub/password")
    #expect(p.items[1].opRef == "op://Agents/GitHub/token")
    #expect(p.items[2].opRef == "op://Agents/Anthropic API/credential")
    #expect(p.items[3].opRef == nil)            // ukośnik w tytule → odwołanie niejednoznaczne
    #expect(p.skipped[.card] == 1 && p.skipped[.document] == 1 && p.skipped[.sshKey] == 1)
    #expect(p.skipped[.archived] == 1 && p.skipped[.oneTimeCode] == 1 && p.skipped[.attachment] == 1)
  }

  @Test func archiwumBezCzytnikaAlboUszkodzone() {
    let zipMagic = Data([0x50, 0x4B, 0x03, 0x04, 0, 0, 0, 0])
    #expect(throws: ImportError.unzipFailed) { try VaultImporter.preview(data: zipMagic, existingNames: []) }
    #expect(throws: ImportError.unzipFailed) {
      try VaultImporter.preview(data: zipMagic, existingNames: [], unzip: OnePux.reader(path: "/nonexistent/fake.1pux"))
    }
  }

  @Test func formatRozpoznawanyPoZawartosci() {
    #expect(throws: ImportError.unknownFormat) { try preview("a,b,c\n1,2,3\n") }
    #expect(throws: ImportError.unknownFormat) { try preview(#"{"hello": 1}"#) }
    #expect(throws: ImportError.unknownFormat) { try preview("") }
    #expect((try? preview("{ broken")) == nil)
  }

  @Test func zleKodowanieIZbytDuzyPlik() {
    let latin1 = Data([0x54, 0x69, 0x74, 0x6C, 0x65, 0x0A, 0xE6, 0xFF, 0xFE, 0x0A])  // „Title\n” + bajty spoza UTF-8
    #expect(throws: ImportError.notText) { try VaultImporter.preview(data: latin1, existingNames: []) }
    let huge = Data(count: ImportLimits.maxBytes + 1)
    #expect(throws: ImportError.tooLarge) { try VaultImporter.preview(data: huge, existingNames: []) }
    #expect(throws: ImportError.malformed("a quoted field is not closed")) { try preview("Title,Password\n\"open,x\n") }
  }

  @Test func duzyPlikIZduplikowaneNazwy() throws {
    var csv = "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\n"
    for i in 0..<5000 { csv += "Same name,,u,fake-bulk-\(i),,false,false,,\n" }
    let p = try preview(csv)
    #expect(p.items.count == 5000)
    #expect(Set(p.items.map(\.proposedName)).count == 5000)
    #expect(p.items[1].proposedName == "SAME_NAME_2" && p.items[4999].proposedName == "SAME_NAME_5000")
    var many = "Title,Password\n"
    for i in 0...ImportLimits.maxItems { many += "t\(i),p\n" }
    #expect(throws: ImportError.tooManyItems) { try preview(many) }
  }

  @Test func nicNieJestZaznaczoneZGoryIZapisTylkoWybranych() throws {
    let p = try preview(bitwardenJSON, existing: ["DEPLOY_NOTE"])
    let store = FakeStore(["DEPLOY_NOTE"])
    var sel = ImportSelection()
    #expect(sel.ids.isEmpty)
    #expect(VaultImporter.commit(p, selection: sel, existingNames: store.names, add: store.add).imported == 0)
    #expect(store.saved.isEmpty)

    sel.selectAllShown(p, filter: .apiKeysAndTokens)
    #expect(sel.ids == [1])
    sel.set(0, true); sel.set(2, true)           // DEPLOY_NOTE już jest → pominięta
    let out = VaultImporter.commit(p, selection: sel, existingNames: store.names, add: store.add)
    #expect(out.imported == 2 && out.skippedExisting == 1 && out.failed == 0)
    #expect(store.saved.map(\.name) == ["GITHUB_PERSONAL", "GITHUB_PERSONAL_TOKEN"])
    #expect(store.saved[0].kind == .login && store.saved[0].values.keys.sorted() == ["password", "url", "username"])
    #expect(store.saved[1].kind == .token && store.saved[1].values.keys.sorted() == ["value"])
    #expect(store.saved.allSatisfy { $0.source == .bitwarden })
    #expect(!"\(store.saved[0])".contains("fake-"))
    #expect(out.summary == "Imported 2 secrets. Skipped 1 (already there).")
    #expect(out.journalLine(p.format) == "Imported 2 secrets from a Bitwarden export")
  }

  @Test func zmienionaNazwaIBledyZapisu() throws {
    let p = try preview(bitwardenJSON, existing: ["DEPLOY_NOTE"])
    let store = FakeStore(["DEPLOY_NOTE"])
    store.failOn = "GITHUB_PERSONAL_2"
    var sel = ImportSelection()
    for id in [0, 2, 3] { sel.set(id, true) }
    let out = VaultImporter.commit(p, selection: sel, names: [0: "bad name!", 2: "DEPLOY_NOTE_OLD"],
                                   existingNames: store.names, add: store.add)
    #expect(out.imported == 1 && out.failed == 2)
    #expect(store.saved.map(\.name) == ["DEPLOY_NOTE_OLD"])
    #expect(store.saved[0].values.keys.sorted() == ["text"])
  }

  @Test func odwolaniaOpTrafiajaDoRekordu() throws {
    let csv = "Title,Password\nX,fake-x-0020\n"
    let p = try preview(csv)
    var sel = ImportSelection(); sel.set(0, true)
    let (recs, _) = VaultImporter.records(p, selection: sel, existingNames: [])
    #expect(recs.count == 1 && recs[0].opRefs.isEmpty && recs[0].source == .onePassword && recs[0].kind == .password)
  }

  @Test func nazwy() {
    #expect(ImportNames.base(title: "GitHub — personal") == "GITHUB_PERSONAL")
    #expect(ImportNames.base(title: "Źdźbło API", field: "key") == "ZDZBLO_API_KEY")
    #expect(ImportNames.base(title: "———") == "SECRET")
    #expect(ImportNames.base(title: String(repeating: "a", count: 300)).count == 64)
    #expect(ImportNames.unique(String(repeating: "A", count: 64), taken: [String(repeating: "A", count: 64)]).count == 64)
    #expect(ImportNames.base(title: "1Password") == "S_1PASSWORD")
    #expect(ImportNames.unique("A", taken: ["a", "A_2"]) == "A_3")
    #expect(ImportNames.isValid("GITHUB_TOKEN") && !ImportNames.isValid("_X") && !ImportNames.isValid("a b") && !ImportNames.isValid("9X"))
    #expect(ImportNames.opRef(vault: "V", item: "I", field: "f") == "op://V/I/f")
    #expect(ImportNames.opRef(vault: nil, item: "I", field: "f") == nil)
  }
}
