// Szlif A4 i A6 sejfu: odporność importu na spreparowane pliki (bomba zip, mnóstwo wpisów, „../”, ścieżki
// bezwzględne, dowiązania, ogromne JSON/CSV, złe kodowanie, formuły CSV, znaki sterujące, nie-pliki) oraz próba
// 50 zmyślonych pozycji z każdego formatu na atrapie magazynu. WSZYSTKIE dane są zmyślone; nic nie trafia do pęku kluczy.
import Foundation
import MOCore
import Testing

private func preview(_ text: String, existing: Set<String> = []) throws -> ImportPreview {
  try VaultImporter.preview(data: Data(text.utf8), existingNames: existing)
}

/// Katalog roboczy testu (usuwany po teście) i budowanie archiwów przez Pythona `zipfile` — tak da się zrobić wpisy,
/// których `zip` z wiersza poleceń nie zrobi („../”, ścieżki bezwzględne, dowiązania, ZIP z 60 000 wpisów).
private final class Box {
  let dir: URL
  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-sejf-a4-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: dir) }
  func path(_ n: String) -> String { dir.appendingPathComponent(n).path }

  /// `script` dostaje ścieżkę archiwum jako sys.argv[1]; `-I` — bez plików z katalogu bieżącego.
  func zip(_ name: String, _ script: String) throws -> URL {
    let out = dir.appendingPathComponent(name)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = ["-I", "-c", "import zipfile, sys, stat\n" + script, out.path]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0, "python zip fixture \(name)")
    return out
  }

  func load(_ url: URL) throws -> ImportPreview {
    try VaultImporter.preview(data: try ImportGuard.load(url: url), existingNames: [], unzip: OnePux.reader(path: url.path))
  }
}

/// Napis jako literał JSON (z ucieczkami \uXXXX dla znaków sterujących).
private func json(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }

private let goodExport = #"{"accounts":[{"vaults":[{"attrs":{"name":"Agents"},"items":[{"categoryUuid":"005","state":"active","overview":{"title":"Fake"},"details":{"password":"fake-\#("a4")-0001"}}]}]}]}"#

@Suite struct VaultImportHardeningTests {

  // MARK: - A4: archiwum

  @Test func bombaZipZatrzymanaNaLimicieBezZapisuNaDysk() throws {
    let box = try Box()
    // 200 MB zer w export.data (stopień kompresji ~1000:1, archiwum ~200 KB).
    let bomb = try box.zip("bomb.1pux", """
    with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        with z.open("export.data", "w", force_zip64=True) as f:
            chunk = b"0" * (1 << 20)
            for _ in range(200): f.write(chunk)
    """)
    #expect(try Data(contentsOf: bomb).count < 2 * 1024 * 1024)
    let before = try FileManager.default.contentsOfDirectory(atPath: box.dir.path)
    let t0 = Date()
    #expect(throws: ImportError.tooLarge) { _ = try box.load(bomb) }
    #expect(Date().timeIntervalSince(t0) < 20)
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.dir.path) == before)
  }

  @Test func archiwumZMnostwemWpisowOdrzucanePrzedUnzip() throws {
    let box = try Box()
    let many = try box.zip("many.1pux", """
    with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_STORED) as z:
        z.writestr("export.data", b'{"accounts":[]}')
        for i in range(60000): z.writestr("files/%d" % i, b"")
    """)
    var calls = 0
    let data = try ImportGuard.load(url: many)
    #expect(ImportGuard.zipEntryCount(data) == 60_001)
    #expect(throws: ImportError.archiveTooBig) {
      _ = try VaultImporter.preview(data: data, existingNames: []) { calls += 1; return Data() }
    }
    #expect(calls == 0)  // `unzip` w ogóle nie startuje
  }

  @Test func wpisyZPrzejsciemWGoreSciezkamiBezwzglednymiIDowiazaniamiNicNieTworza() throws {
    let box = try Box()
    let tag = UUID().uuidString
    let evilAbs = "/tmp/mo-sejf-a4-abs-\(tag)"
    let evilUp = box.dir.deletingLastPathComponent().appendingPathComponent("mo-sejf-a4-up-\(tag)").path
    let arch = try box.zip("paths.1pux", """
    with zipfile.ZipFile(sys.argv[1], "w") as z:
        z.writestr("../mo-sejf-a4-up-\(tag)", b"evil")
        z.writestr("\(evilAbs)", b"evil")
        link = zipfile.ZipInfo("link-out"); link.external_attr = (stat.S_IFLNK | 0o777) << 16
        z.writestr(link, "/etc")
        z.writestr("export.data", \(goodExport.debugDescription).encode())
    """)
    let p = try box.load(arch)
    #expect(p.items.count == 1 && p.items[0].proposedName == "FAKE")
    #expect(!FileManager.default.fileExists(atPath: evilAbs))
    #expect(!FileManager.default.fileExists(atPath: evilUp))
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.dir.path) == ["paths.1pux"])
  }

  @Test func exportDataJakoDowiazanieAlboPodwojneDajeBladNieOdczytCelu() throws {
    let box = try Box()
    let link = try box.zip("link.1pux", """
    with zipfile.ZipFile(sys.argv[1], "w") as z:
        info = zipfile.ZipInfo("export.data"); info.external_attr = (stat.S_IFLNK | 0o777) << 16
        z.writestr(info, "/etc/passwd")
    """)
    // `unzip -p` oddaje treść dowiązania (napis „/etc/passwd”), nie plik, na który wskazuje → to nie jest JSON.
    #expect(throws: ImportError.self) { _ = try box.load(link) }
    let twice = try box.zip("twice.1pux", """
    import warnings; warnings.simplefilter("ignore")
    with zipfile.ZipFile(sys.argv[1], "w") as z:
        z.writestr("export.data", \(goodExport.debugDescription).encode())
        z.writestr("export.data", \(goodExport.debugDescription).encode())
    """)
    #expect(throws: ImportError.self) { _ = try box.load(twice) }
  }

  @Test func plikiKtoreNieSaZwyklymiPlikamiIOgromnePlikiOdrzucanePrzedCzytaniem() throws {
    let box = try Box()
    #expect(throws: ImportError.unreadable) { _ = try ImportGuard.load(url: URL(fileURLWithPath: "/dev/zero")) }
    #expect(throws: ImportError.unreadable) { _ = try ImportGuard.load(url: box.dir) }
    #expect(throws: ImportError.unreadable) { _ = try ImportGuard.load(url: URL(fileURLWithPath: box.path("missing"))) }
    let fifo = box.path("fifo")
    #expect(mkfifo(fifo, 0o600) == 0)
    #expect(throws: ImportError.unreadable) { _ = try ImportGuard.load(url: URL(fileURLWithPath: fifo)) }
    // Plik rzadki 65 MB: rozmiar sprawdzany z metadanych, bez czytania treści.
    let big = box.path("big.csv")
    #expect(FileManager.default.createFile(atPath: big, contents: nil))
    #expect(truncate(big, off_t(ImportLimits.maxBytes + 1)) == 0)
    #expect(throws: ImportError.tooLarge) { _ = try ImportGuard.load(url: URL(fileURLWithPath: big)) }
    // Dowiązanie do /dev/zero też odpada (sprawdzany jest cel).
    let ln = box.path("zero-link.csv")
    try FileManager.default.createSymbolicLink(atPath: ln, withDestinationPath: "/dev/zero")
    #expect(throws: ImportError.unreadable) { _ = try ImportGuard.load(url: URL(fileURLWithPath: ln)) }
  }

  @Test func zipBezKataloguCentralnego() {
    #expect(ImportGuard.zipEntryCount(Data([0x50, 0x4B, 0x03, 0x04, 1, 2, 3])) == nil)
    #expect(throws: ImportError.unzipFailed) {
      _ = try VaultImporter.preview(data: Data([0x50, 0x4B, 0x03, 0x04, 1, 2, 3]), existingNames: []) { Data() }
    }
  }

  // MARK: - A4: JSON i CSV

  @Test func polaUkryteLiczaSieDoLimituPozycji() throws {
    // Jedna pozycja z 20 001 polami ukrytymi — dawniej omijała limit 20 000 pozycji.
    let fields = (0...ImportLimits.maxItems).map { #"{"name":"f\#($0)","value":"v\#($0)","type":1}"# }.joined(separator: ",")
    let bw = #"{"encrypted":false,"items":[{"type":2,"name":"N","notes":"x","fields":[\#(fields)]}]}"#
    #expect(throws: ImportError.tooManyItems) { _ = try preview(bw) }
    let lines = (0...ImportLimits.maxItems).map { "f\($0): v\($0)" }.joined(separator: "\n")
    let csv = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,note,N,x,\"\(lines)\",,,,,\n"
    #expect(throws: ImportError.tooManyItems) { _ = try preview(csv) }
  }

  @Test func dwadziesciaTysiecyTychSamychTytulowWCzasieLiniowym() throws {
    var csv = "Title,Password\n"
    for i in 0..<ImportLimits.maxItems { csv += "Same,fake-same-\(i)\n" }
    let t0 = Date()
    let p = try preview(csv, existing: ["SAME", "SAME_3"])
    #expect(Date().timeIntervalSince(t0) < 10)
    #expect(p.items.count == ImportLimits.maxItems)
    #expect(Set(p.items.map { $0.proposedName.lowercased() }).count == ImportLimits.maxItems)
    #expect(p.items[0].proposedName == "SAME_2" && p.items[1].proposedName == "SAME_4")
    #expect(!p.items.map(\.proposedName).contains("SAME") && !p.items.map(\.proposedName).contains("SAME_3"))
  }

  @Test func glebokoZagniezdzonyJSONToBladNieAwaria() {
    let deep = "{\"items\":" + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}"
    #expect(throws: ImportError.self) { _ = try preview(deep) }
  }

  @Test func zepsuteKodowanie() {
    // Urwany znak UTF-8, samotny surogat w UTF-16, bajt zerowy.
    #expect(throws: ImportError.notText) { _ = try VaultImporter.preview(data: Data("Title,Password\nA,".utf8) + Data([0xC5]), existingNames: []) }
    #expect(throws: ImportError.self) { _ = try VaultImporter.preview(data: Data([0xFF, 0xFE, 0x00, 0xD8, 0x41, 0x00]), existingNames: []) }
    #expect(throws: ImportError.notText) { _ = try VaultImporter.preview(data: Data("Title,Password\nA\u{0}B,x\n".utf8), existingNames: []) }
  }

  @Test func formulyCSVZostajaZwyklymTekstem() throws {
    let csv = "Title,Url,Username,Password,Notes\n\"=HYPERLINK(\"\"http://x.invalid\"\",\"\"x\"\")\",,=cmd|' /C calc'!A0,=1+1,\n+SUM(A1),,@me,-2+3,\n"
    let p = try preview(csv)
    #expect(p.items.count == 2)
    #expect(p.items[0].title == #"=HYPERLINK("http://x.invalid","x")"#)
    #expect(p.items[0].username == "=cmd|' /C calc'!A0")
    #expect(p.items.allSatisfy { ImportNames.isValid($0.proposedName) })
    var sel = ImportSelection(); sel.set(0, true); sel.set(1, true)
    let (recs, _) = VaultImporter.records(p, selection: sel, existingNames: [])
    // Wartość zapisana dosłownie — nikt jej nie liczy; sejf nie eksportuje CSV, więc formuła nie ma gdzie zadziałać.
    #expect(recs[0].values["password"] == "=1+1" && recs[1].values["password"] == "-2+3")
  }

  @Test func znakiSterujaceINoweLinieWTytulachNieDochodzaDoPodgladu() throws {
    let nasty = "Bank\u{202E}gpj.exe\nSecond line\u{0007}\u{2028}x\u{200B}y\t\t z"
    let bw = """
    {"encrypted":false,"folders":[{"id":"f","name":"Fold\\u0000er\\nX"}],"items":[
      {"type":1,"name":\(json(nasty)),"folderId":"f",
       "login":{"username":"me\\u0000\\u202e@x","password":"fake-\("ctl")-0001","uris":[{"uri":"https://x.invalid/\\npath"}]},
       "fields":[{"name":"to\\nken\\u202e","value":"fake-ctl-0002","type":1}]}]}
    """
    let p = try preview(bw)
    #expect(p.items.count == 2)
    let bad: (Unicode.Scalar) -> Bool = {
      [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
    }
    for it in p.items {
      for s in [it.title, it.group ?? "", it.username ?? "", it.url ?? "", it.proposedName] {
        #expect(!s.unicodeScalars.contains(where: bad), "\(s.debugDescription)")
      }
      #expect(ImportNames.isValid(it.proposedName))
    }
    #expect(p.items[0].title == "Bank gpj.exe Second line x y z")
    #expect(p.items[0].group == "Fold er X")
    #expect(p.items[0].username == "me@x")
    #expect(p.items[1].title == "Bank gpj.exe Second line x y z · to ken")
    // Bardzo długi tytuł jest przycinany w podglądzie (nazwa i tak ma ≤ 64 znaki).
    let long = try preview("Title,Password\n\(String(repeating: "A", count: 100_000)),fake-long-0001\n")
    #expect(long.items[0].title.count == ImportGuard.maxLabelChars + 1 && long.items[0].title.hasSuffix("…"))
    #expect(long.items[0].proposedName.count == 64)
  }

  @Test func odwolaniaOpZeSpacjaPrzechodzaZeZnakamiSterujacymiNie() {
    #expect(ImportNames.opRef(vault: "Private", item: "Anthropic API", field: "credential") == "op://Private/Anthropic API/credential")
    #expect(ImportNames.opRef(vault: "V", item: "a;rm -rf ~", field: "f") == "op://V/a;rm -rf ~/f")  // dosłowny napis, bez powłoki
    for bad in ["a\nb", "a\tb", " a", "a ", "a\u{202E}b", "a\u{00A0}b", "a/b", "a\u{7F}"] {
      #expect(ImportNames.opRef(vault: "V", item: bad, field: "f") == nil, "\(bad.debugDescription)")
    }
    #expect(ImportNames.opRef(vault: "V", item: String(repeating: "x", count: 600), field: "f") == nil)
  }

  // MARK: - A6: 50 zmyślonych pozycji z każdego formatu

  /// 50 pozycji: i % 10 → 0–3 login, 4 hasło bez loginu, 5 klucz API / notatka z polem, 6 notatka, 7 karta,
  /// 8 tożsamość, 9 login z kodem jednorazowym. Karty i tożsamości mają być pominięte i policzone.
  private static func expected(_ p: ImportPreview, cards: Int = 5, identities: Int = 5) {
    #expect(p.skipped[.card] == cards)
    #expect(p.skipped[.identity] == identities)
    #expect(p.items.allSatisfy { ImportNames.isValid($0.proposedName) })
    #expect(Set(p.items.map { $0.proposedName.lowercased() }).count == p.items.count)
  }

  /// Wspólne sprawdzenie: nic zaznaczone z góry; zapis wszystkich na atrapie; wartości tylko w rekordach,
  /// nigdzie w opisach; brak nowych plików eksportu w katalogu tymczasowym.
  private static func commitAll(_ p: ImportPreview, marker: String) -> [VaultNewRecord] {
    let sel0 = ImportSelection()
    #expect(sel0.ids.isEmpty)
    var saved: [VaultNewRecord] = []
    #expect(VaultImporter.commit(p, selection: sel0, existingNames: []) { saved += $0; return VaultImportResult() }.imported == 0)
    #expect(saved.isEmpty)
    var sel = ImportSelection(); sel.selectAllShown(p, filter: .all)
    let res = VaultImporter.commit(p, selection: sel, existingNames: []) { recs in
      saved += recs; var r = VaultImportResult(); r.imported = recs.count; return r
    }
    #expect(res.imported == p.items.count)
    #expect(!res.summary.contains(marker) && !res.journalLine(p.format).contains(marker))
    #expect(!"\(p.items)".contains(marker) && !String(reflecting: p.items).contains(marker))
    #expect(!(p.skippedSummary ?? "").contains(marker))
    for r in saved {
      for (k, v) in r.values where ["password", "value", "text"].contains(k) { #expect(v.hasPrefix(marker)) }
    }
    return saved
  }

  @Test func piecdziesiatPozycjiOnePux() throws {
    let box = try Box()
    var items: [String] = []
    for i in 0..<50 {
      let t = "Fake item \(i)"
      switch i % 10 {
      case 0...3: items.append(#"{"categoryUuid":"001","state":"active","overview":{"title":"\#(t)","url":"https://s\#(i).invalid"},"details":{"loginFields":[{"designation":"username","value":"user\#(i)"},{"designation":"password","value":"fake50-pux-\#(i)"}]}}"#)
      case 4: items.append(#"{"categoryUuid":"005","state":"active","overview":{"title":"\#(t)"},"details":{"password":"fake50-pux-\#(i)"}}"#)
      case 5: items.append(#"{"categoryUuid":"112","state":"active","overview":{"title":"\#(t)"},"details":{"sections":[{"fields":[{"id":"credential","title":"credential","value":{"concealed":"fake50-pux-\#(i)"}},{"id":"x","title":"extra","value":{"concealed":"fake50-pux-\#(i)-x"}}]}]}}"#)
      case 6: items.append(#"{"categoryUuid":"003","state":"active","overview":{"title":"\#(t)"},"details":{"notesPlain":"fake50-pux-\#(i)"}}"#)
      case 7: items.append(#"{"categoryUuid":"002","state":"active","overview":{"title":"\#(t)"},"details":{}}"#)
      case 8: items.append(#"{"categoryUuid":"004","state":"active","overview":{"title":"\#(t)"},"details":{}}"#)
      default: items.append(#"{"categoryUuid":"001","state":"active","overview":{"title":"\#(t)"},"details":{"loginFields":[{"designation":"username","value":"u"},{"designation":"password","value":"fake50-pux-\#(i)"}],"sections":[{"fields":[{"title":"otp","value":{"totp":"otpauth://fake"}}]}]}}"#)
      }
    }
    let json = #"{"accounts":[{"vaults":[{"attrs":{"name":"Agents"},"items":[\#(items.joined(separator: ","))]}]}]}"#
    let arch = try box.zip("fake50.1pux", "with zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED) as z: z.writestr('export.data', \(json.debugDescription).encode())")
    let p = try box.load(arch)
    #expect(p.format == .onePux)
    Self.expected(p)
    #expect(p.skipped[.oneTimeCode] == 5)
    #expect(p.count(of: .login) == 25 && p.count(of: .password) == 5 && p.count(of: .apiKey) == 5)
    #expect(p.count(of: .token) == 5 && p.count(of: .note) == 5)
    #expect(p.items.first { $0.title == "Fake item 5" }?.opRef == "op://Agents/Fake item 5/credential")
    #expect(p.items.first { $0.title == "Fake item 0" }?.url == "https://s0.invalid")
    let saved = Self.commitAll(p, marker: "fake50-pux-")
    let login = saved.first { $0.name == "FAKE_ITEM_0" }
    #expect(login?.kind == .login && login?.values["username"] == "user0" && login?.values["password"] == "fake50-pux-0")
    #expect(saved.allSatisfy { $0.source == .onePassword })
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.dir.path) == ["fake50.1pux"])
  }

  @Test func piecdziesiatPozycjiOnePasswordCSV() throws {
    var csv = "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes,Type\n"
    for i in 0..<50 {
      switch i % 10 {
      case 0...3: csv += "Fake item \(i),https://s\(i).invalid,user\(i),fake50-1pc-\(i),,false,false,,,Login\n"
      case 4: csv += "Fake item \(i),,,fake50-1pc-\(i),,false,false,,,Password\n"
      case 5: csv += "Fake item \(i),,,fake50-1pc-\(i),,false,false,,,API Credential\n"
      case 6: csv += "Fake item \(i),,,,,false,false,,\"fake50-1pc-\(i)\nline 2\",Secure Note\n"
      case 7: csv += "Fake item \(i),,,,,false,false,,,Credit Card\n"
      case 8: csv += "Fake item \(i),,,,,false,false,,,Identity\n"
      default: csv += "Fake item \(i),,u,fake50-1pc-\(i),otpauth://fake,false,true,,,Login\n"  // zarchiwizowana
      }
    }
    let p = try preview(csv)
    #expect(p.format == .onePasswordCSV)
    Self.expected(p)
    #expect(p.skipped[.archived] == 5)
    #expect(p.count(of: .login) == 20 && p.count(of: .password) == 5 && p.count(of: .apiKey) == 5 && p.count(of: .note) == 5)
    #expect(p.items.allSatisfy { $0.opRef == nil })
    let saved = Self.commitAll(p, marker: "fake50-1pc-")
    #expect(saved.first { $0.name == "FAKE_ITEM_6" }?.values["text"] == "fake50-1pc-6\nline 2")
  }

  @Test func piecdziesiatPozycjiBitwardenJSON() throws {
    var items: [String] = []
    for i in 0..<50 {
      let t = "Fake item \(i)"
      switch i % 10 {
      case 0...3: items.append(#"{"type":1,"name":"\#(t)","folderId":"f","login":{"username":"user\#(i)","password":"fake50-bwj-\#(i)","uris":[{"uri":"https://s\#(i).invalid"}]}}"#)
      case 4: items.append(#"{"type":1,"name":"\#(t)","login":{"password":"fake50-bwj-\#(i)"}}"#)
      case 5: items.append(#"{"type":2,"name":"\#(t)","notes":"fake50-bwj-\#(i)","fields":[{"name":"api key","value":"fake50-bwj-\#(i)-f","type":1},{"name":"shown","value":"not secret","type":0}]}"#)
      case 6: items.append(#"{"type":2,"name":"\#(t)","notes":"fake50-bwj-\#(i)","deletedDate":"2026-01-01T00:00:00Z"}"#)
      case 7: items.append(#"{"type":3,"name":"\#(t)","card":{}}"#)
      case 8: items.append(#"{"type":4,"name":"\#(t)","identity":{}}"#)
      default: items.append(#"{"type":5,"name":"\#(t)","sshKey":{}}"#)
      }
    }
    let json = #"{"encrypted":false,"folders":[{"id":"f","name":"Agents"}],"items":[\#(items.joined(separator: ","))]}"#
    let p = try preview(json)
    #expect(p.format == .bitwardenJSON)
    Self.expected(p)
    #expect(p.skipped[.archived] == 5 && p.skipped[.sshKey] == 5)
    #expect(p.count(of: .login) == 20 && p.count(of: .password) == 5 && p.count(of: .note) == 5 && p.count(of: .token) == 5)
    #expect(p.items.first { $0.title == "Fake item 0" }?.group == "Agents")
    #expect(!p.items.contains { $0.title.contains("shown") })  // pole jawne (type 0) nie jest sekretem
    let saved = Self.commitAll(p, marker: "fake50-bwj-")
    #expect(saved.first { $0.name == "FAKE_ITEM_5_API_KEY" }?.values["value"] == "fake50-bwj-5-f")
    #expect(saved.allSatisfy { $0.source == .bitwarden })
  }

  @Test func piecdziesiatPozycjiBitwardenCSV() throws {
    var csv = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
    for i in 0..<50 {
      switch i % 10 {
      case 0...3: csv += "Agents,,login,Fake item \(i),,,0,https://s\(i).invalid,user\(i),fake50-bwc-\(i),\n"
      case 4: csv += ",,login,Fake item \(i),,,0,,,fake50-bwc-\(i),\n"
      case 5: csv += ",,note,Fake item \(i),fake50-bwc-\(i),\"api key: fake50-bwc-\(i)-f\",0,,,,\n"
      case 6: csv += ",,note,Fake item \(i),\"fake50-bwc-\(i)\nline 2\",,0,,,,\n"
      case 7: csv += ",,card,Fake item \(i),,,0,,,,\n"
      case 8: csv += ",,identity,Fake item \(i),,,0,,,,\n"
      default: csv += ",,login,Fake item \(i),,,0,,u,fake50-bwc-\(i),otpauth://fake\n"
      }
    }
    let p = try preview(csv)
    #expect(p.format == .bitwardenCSV)
    Self.expected(p)
    #expect(p.skipped[.oneTimeCode] == 5)
    #expect(p.count(of: .login) == 25 && p.count(of: .password) == 5 && p.count(of: .note) == 10 && p.count(of: .token) == 5)
    let saved = Self.commitAll(p, marker: "fake50-bwc-")
    #expect(saved.first { $0.name == "FAKE_ITEM_0" }?.values["url"] == "https://s0.invalid")
    #expect(saved.first { $0.name == "FAKE_ITEM_6" }?.values["text"] == "fake50-bwc-6\nline 2")
  }
}
