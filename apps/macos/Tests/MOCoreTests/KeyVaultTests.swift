// Sejf kluczy (GLOS): atrapa pęku kluczy w pamięci — zapis zastępuje wpis (nowy ACL), przełącznik superagenta
// w treści wpisu i domyślnie wyłączony (także po ponownym zapisie), superagent bez przełącznika = odmowa, maska
// najwyżej 3 znaki, nieczytelny wpis bez monitu = „key-unavailable”, log bez wartości i maski. Do tego strażnik
// źródeł: żadna linia `log(…)` nie interpoluje klucza, a `xi-api-key` pojawia się tylko w budowniczym żądania.
import Foundation
import Testing
@testable import MOCore

final class FakeSecretStore: KeyAttributeStore {
  var items: [String: Data] = [:]
  var replaced: [String] = []
  var updated: [String] = []
  /// Konta, których odczyt wymagałby monitu (inna tożsamość podpisu).
  var locked: Set<String> = []
  var failWrites = false
  /// Odczyty WARTOŚCI (każdy mógłby pokazać monit pęku kluczy) i zapytania o same atrybuty.
  var reads = 0
  var presences = 0
  /// Jawne atrybuty wpisów (`KeyMeta`); `failMeta` = zapis atrybutu się nie udaje.
  var metas: [String: Data] = [:]
  var failMeta = false
  /// Usunięcie się nie udaje (wtedy sejf nie zna stanu i czyta wartość przy następnym użyciu).
  var failDeletes = false

  func read(account: String) -> SecretRead {
    reads += 1
    if locked.contains(account) { return .unavailable(-25308) }
    return items[account].map { .found($0) } ?? .missing
  }

  func presence(account: String) -> SecretPresence {
    presences += 1
    return items[account] == nil ? .missing : .present(meta: metas[account])
  }

  /// Wywołania zapisu atrybutu (udane i nie).
  var metaWrites = 0

  func writeMeta(account: String, meta: Data) -> Bool {
    metaWrites += 1
    guard !failMeta, items[account] != nil else { return false }
    metas[account] = meta
    return true
  }

  func replace(account: String, label: String, data: Data) -> Bool {
    guard !failWrites else { return false }
    replaced.append(account)
    items[account] = data
    metas[account] = nil                                               // nowy wpis = bez starego atrybutu
    return true
  }

  func update(account: String, data: Data) -> Bool {
    guard !failWrites, items[account] != nil else { return false }
    updated.append(account)
    items[account] = data
    return true
  }

  func delete(account: String) -> Bool {
    guard !failDeletes else { return false }
    items[account] = nil
    metas[account] = nil
    return true
  }
}

private let sample = "sk_" + String(repeating: "a1b2", count: 12)    // 51 znaków jak klucz ElevenLabs

struct KeyVaultTests {
  @Test func zapisMaskaIDomyslnieBezSuperagenta() {
    let s = FakeSecretStore()
    let v = KeyVault(store: s)
    var lines: [String] = []
    v.log = { lines.append($0) }
    #expect(v.status(.elevenlabs) == .none)
    #expect(v.save(.elevenlabs, key: "  \(sample)\n") == .saved(masked: "sk_…••••"))   // brzegi przycięte
    #expect(v.status(.elevenlabs) == .stored(masked: "sk_…••••", superagent: false))
    #expect(s.replaced == ["elevenlabs"])                                               // zapis = nowy wpis
    #expect(v.access(.elevenlabs, for: .app) == .allowed(sample))
    #expect(v.access(.elevenlabs, for: .superagent) == .denied(.notAllowed))           // domyślnie wyłączone
    #expect(v.access(.openai, for: .app) == .denied(.noKey))
    #expect(!lines.joined().contains(sample) && !lines.joined().contains("a1b2") && !lines.joined().contains("sk_"))
  }

  @Test func przelacznikSuperagentaZyjeWPekuKluczy() throws {
    let s = FakeSecretStore()
    let v = KeyVault(store: s)
    v.save(.elevenlabs, key: sample)
    #expect(v.setSuperagent(.elevenlabs, true))
    #expect(s.updated == ["elevenlabs"])                                               // treść wpisu, ten sam ACL
    #expect(v.status(.elevenlabs).superagent)
    #expect(v.access(.elevenlabs, for: .superagent) == .allowed(sample))
    let o = try #require(JSONSerialization.jsonObject(with: s.items["elevenlabs"]!) as? [String: Any])
    #expect(o["superagent"] as? Bool == true && o["v"] as? Int == 1)
    // ponowny zapis (wklejka albo --import-key) zawsze zeruje przełącznik
    v.save(.elevenlabs, key: sample)
    #expect(v.access(.elevenlabs, for: .superagent) == .denied(.notAllowed))
    #expect(!v.setSuperagent(.openai, true))                                           // bez klucza nic do włączenia
  }

  @Test func zlyFormatNicNieZapisuje() {
    let s = FakeSecretStore()
    let v = KeyVault(store: s)
    #expect(v.save(.elevenlabs, key: "   ") == .invalid(.empty))
    #expect(v.save(.elevenlabs, key: "sk_short") == .invalid(.tooShort))
    #expect(v.save(.elevenlabs, key: "sk_abc def ghi jkl mno pqr") == .invalid(.characters))
    #expect(v.save(.elevenlabs, key: "sk_ąęśćżźółńąęśćżźółń") == .invalid(.characters))
    #expect(v.save(.elevenlabs, key: String(repeating: "x", count: 300)) == .invalid(.tooLong))
    #expect(s.items.isEmpty && s.replaced.isEmpty)
    s.failWrites = true
    #expect(v.save(.elevenlabs, key: sample) == .failed)
  }

  @Test func nieczytelnyWpisToOdmowaBezMonitu() {
    let s = FakeSecretStore()
    let v = KeyVault(store: s)
    v.save(.elevenlabs, key: sample)
    s.locked = ["elevenlabs"]
    #expect(v.status(.elevenlabs) == .unreadable)
    #expect(v.access(.elevenlabs, for: .app) == .denied(.unreadable))
    s.locked = []
    s.items["elevenlabs"] = Data("{\"key\":\"x\"}".utf8)                              // uszkodzona treść
    #expect(v.status(.elevenlabs) == .unreadable)
    s.items["elevenlabs"] = Data("{\"v\":1,\"key\":\"\(sample)\",\"superagent\":\"yes\"}".utf8)   // nie-bool ≠ zgoda
    #expect(v.access(.elevenlabs, for: .superagent) == .denied(.unreadable))
  }

  @Test func usuniecieIObserwatorzy() {
    let s = FakeSecretStore()
    let v = KeyVault(store: s)
    var seen: [KeyProvider] = []
    let id = v.observe { seen.append($0) }
    v.save(.elevenlabs, key: sample)
    v.setSuperagent(.elevenlabs, true)
    #expect(v.remove(.elevenlabs))
    #expect(v.status(.elevenlabs) == .none)
    #expect(seen == [.elevenlabs, .elevenlabs, .elevenlabs])
    v.removeObserver(id)
    v.save(.elevenlabs, key: sample)
    #expect(seen.count == 3)
  }

  @Test func maskaNajwyzejTrzyZnaki() {
    #expect(KeyFormat.mask(sample) == "sk_…••••")
    #expect(KeyFormat.mask("abcdefghijklmnopqrstuvwxyz") == "abc…••••")
    #expect(KeyVault.service == "com.receptionos.modularos.keys")
    #expect(KeyVault.label(.elevenlabs) == "modularOS — ElevenLabs API key")
  }

  // MARK: strażnik źródeł

  /// Linie `log(…)`/`log?(…)` w Sources nie interpolują wartości klucza (`key`, `raw`, `secret`, `masked`, `apiKey`),
  /// a nagłówek `xi-api-key` ustawia tylko `ElevenLabsTTS.request`.
  @Test func zrodlaNieLogujaKluczaIMajaJedenNaglowek() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
    let files = try #require(FileManager.default.enumerator(atPath: root.path)).compactMap { $0 as? String }
      .filter { $0.hasSuffix(".swift") }
    var bad: [String] = []
    var headers: [String] = []
    let re = try NSRegularExpression(pattern: #"\\\((key|raw|secret|masked|apiKey|draft|u\.key)\b"#)
    for f in files {
      let text = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
      for (i, line) in text.components(separatedBy: "\n").enumerated() {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("//") { continue }
        if t.contains("log(") || t.contains("log?(") {
          if re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { bad.append("\(f):\(i + 1)") }
        }
        if t.contains("\"xi-api-key\"") { headers.append(f) }
      }
    }
    #expect(bad.isEmpty, "\(bad)")
    #expect(headers == ["MOCore/Widget/CloudSpeech.swift"])
  }
}
