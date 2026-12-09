// Stan aktualizatora w paczce zgłoszenia (`TelemetryUpdateState`): źródło, wynik ostatniego sprawdzenia i klasa błędu
// wyłącznie ze słów list schematu; ciało podglądu niesie pole `update`, a podgląd pokazuje je w wierszu „updates”.
import Foundation
import Testing
@testable import MOCore

@Suite("Stan aktualizatora w zgłoszeniu")
struct TelemetryUpdateStateTests {
  /// Wartości schematu (`diagnostics.update` w core/packages/shared/telemetry/schema.json).
  static let schema: [String: [String]] = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("core/packages/shared/telemetry/schema.json")
    let o = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    let d = ((o["structs"] as? [String: Any])?["diagnostics"] as? [String: Any])?["fields"] as? [String: Any]
    let u = d?["update"] as? [String: [String: Any]] ?? [:]
    return u.mapValues { $0["values"] as? [String] ?? [] }
  }()

  @Test func slowaZListySchematu() {
    let s = Self.schema
    #expect(Set(s["source"] ?? []) == Set(["sparkle", "source-build", "none"]))
    #expect(Set(s["last_check"] ?? []) == Set(["ok", "up-to-date", "error", "never"]))
    let classes: [TelemetryUpdateState.ErrorClass] = [.feedNotFound, .network, .signature, .install, .other]
    #expect(Set(s["error_class"] ?? []) == Set(classes.map(\.rawValue)))
    let sources: [TelemetryUpdateState.Source] = [.sparkle, .sourceBuild, .none]
    #expect(Set(s["source"] ?? []) == Set(sources.map(\.rawValue)))
  }

  /// Klasy błędów Sparkle z `<domena>:<kod>`; nic poza listą.
  @Test func klasyBledowSparkle() {
    let d = UpdateErrorClass.sparkleDomain
    #expect(TelemetryUpdateState.sparkleClass("\(d):1002") == .feedNotFound)
    #expect(TelemetryUpdateState.sparkleClass("\(d):1000") == .feedNotFound)
    #expect(TelemetryUpdateState.sparkleClass("\(NSURLErrorDomain):-1009") == .network)
    #expect(TelemetryUpdateState.sparkleClass("\(d):2001") == .network)
    #expect(TelemetryUpdateState.sparkleClass("\(d):3001") == .signature)
    #expect(TelemetryUpdateState.sparkleClass("\(d):4005") == .install)
    #expect(TelemetryUpdateState.sparkleClass("\(d):5000") == .other)
    #expect(TelemetryUpdateState.sparkleClass("NSCocoaErrorDomain:4") == .other)
    #expect(TelemetryUpdateState.sparkleClass("bez kodu") == .other)
  }

  /// Sparkle: nigdy → brak sprawdzenia, potem bez nowej wersji, błąd z klasą, znaleziona wersja.
  @Test func stanSparkle() {
    var t = UpdateTracker()
    #expect(TelemetryUpdateState.sparkle(t).body == ["source": "sparkle", "last_check": "never"])
    t.apply(.started(lastCheck: nil))
    t.apply(.notFound(at: Date(timeIntervalSince1970: 1_800_000_000)))
    #expect(TelemetryUpdateState.sparkle(t).body == ["source": "sparkle", "last_check": "up-to-date"])
    t.apply(.failed(at: Date(), errorClass: "\(UpdateErrorClass.sparkleDomain):1002"))
    #expect(TelemetryUpdateState.sparkle(t).body == ["source": "sparkle", "last_check": "error", "error_class": "feed-not-found"])
    t.apply(.found(version: "1.1.0-beta.7"))
    #expect(TelemetryUpdateState.sparkle(t).body == ["source": "sparkle", "last_check": "ok"])
  }

  @Test func stanZeZrodel() {
    #expect(TelemetryUpdateState.sourceBuild(nil).body == ["source": "source-build", "last_check": "never"])
    #expect(TelemetryUpdateState.sourceBuild(GitUpdateCheck(state: .upToDate)).lastCheck == .upToDate)
    #expect(TelemetryUpdateState.sourceBuild(GitUpdateCheck(state: .available)).lastCheck == .ok)
    #expect(TelemetryUpdateState.sourceBuild(GitUpdateCheck(state: .offline)).body["error_class"] == "network")
    let failed = TelemetryUpdateState.sourceBuild(GitUpdateCheck(state: .failed, errorClass: "repo", sentence: "x"))
    #expect(failed.body == ["source": "source-build", "last_check": "error", "error_class": "other"], "klasa skryptu nie wychodzi")
    #expect(TelemetryUpdateState.none.body == ["source": "none", "last_check": "never"])
    // Klasa tylko przy błędzie; błąd bez klasy dostaje `other`.
    #expect(TelemetryUpdateState(source: .sparkle, lastCheck: .ok, errorClass: .network).body["error_class"] == nil)
    #expect(TelemetryUpdateState(source: .sparkle, lastCheck: .error).body["error_class"] == "other")
  }

  /// Ciało podglądu z formularza niesie pole `update`; bez stanu pola nie ma.
  @Test func cialoPodgladuNiesieStan() throws {
    func body(_ u: [String: String]?) throws -> [String: Any] {
      let c = TelemetryReportClient(transport: FakeReportService(), vault: TelemetryVault(store: FakeSecretStore()),
                                    files: TelemetryFiles(dir: NSTemporaryDirectory() + "mo-upd-\(UUID().uuidString)"),
                                    ledger: ReportLedger(store: MemLedger()), lastKnownActive: { true }, update: { u })
      var s = ReportFormState(code: "MO-7F3K9Q")
      s.text = "x"
      let d = try #require(c.previewBody(s, entry: .settings))
      return try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    }
    let u = TelemetryUpdateState(source: .sparkle, lastCheck: .error, errorClass: .feedNotFound).body
    #expect(try body(u)["update"] as? [String: String] == u)
    #expect(try body(nil)["update"] == nil)
  }

  /// Podgląd pokazuje stan aktualizatora, który wyjdzie.
  @Test func podgladPokazujeStan() {
    let diag: [String: TelemetryJSON] = ["update": .object(["source": .string("sparkle"), "last_check": .string("error"),
                                                             "error_class": .string("feed-not-found")])]
    let p = ReportPreview(active: true, gateOpen: true, properties: ["diagnostics": .object(diag)], digest: "", message: "", masked: 0)
    let line = ReportPreviewLines.make(p).first { $0.label == "updates" }
    #expect(line?.value == "sparkle · last check error · feed-not-found")
  }
}
