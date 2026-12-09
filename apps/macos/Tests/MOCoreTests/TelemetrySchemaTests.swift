// Telemetria aplikacji: stałe ze schematu i wspólne wektory z usługą.
//   · nazwy zdarzeń, właściwości, miejsc błędów i typy właściwości w `TelemetrySchema.generated.swift` są dokładnie tymi
//     ze schematu (`core/packages/shared/telemetry/schema.json`, czytanego tu z repo przez `#filePath`);
//   · kanoniczny JSON i pieczęć dają bajt w bajt tekst z `seal-vector.json` (ten sam plik sprawdza usługa);
//   · `$exception` aplikacji z `app-exception-vector.json` (usługa przepuszcza te właściwości bez zmian).
// Klucz HMAC nie leży w żadnym pliku: test składa go z bajtów 0…31.
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()

private func sharedJSON(_ name: String) throws -> [String: Any] {
  let d = try Data(contentsOf: repo.appendingPathComponent("core/packages/shared/telemetry/\(name)"))
  return try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
}

private func specFromSchema(_ s: [String: Any], _ schema: [String: Any]) -> TelemetrySpec? {
  switch s["type"] as? String {
  case "bool": return .bool
  case "int": return .int((s["min"] as! NSNumber).intValue, (s["max"] as! NSNumber).intValue)
  case "enum": return .oneOf(s["values"] as! [String])
  case "enum_set": return .setOf(s["values"] as! [String])
  case "count_bucket": return .countBucket
  case "duration_bucket": return .durationBucket
  case "version": return .version
  case "error_class": return .errorClass
  case "status_row_set":
    let t = (schema["types"] as! [String: Any])["status_row_set"] as! [String: Any]
    return .setOf(t["values"] as! [String])
  default: return nil
  }
}

@Suite struct TelemetrySchemaTests {
  @Test func eventsArePreciselyTheAppEventsOfTheSchema() throws {
    let schema = try sharedJSON("schema.json")
    let events = schema["events"] as! [[String: Any]]
    let app = events.filter { ($0["class"] as? String) == "A" && ($0["deprecated"] as? Bool) != true
      && (($0["senders"] as? [String]) ?? []).contains("app") }
    #expect(Set(app.map { $0["name"] as! String }) == Set(TelemetryEvent.allCases.map(\.rawValue)))
    #expect(TelemetryEvent.exception.rawValue == "$exception")
    #expect(TelemetrySchema.schemaVersion == schema["schema_version"] as? Int)
    #expect(TelemetrySchema.noticeVersion == schema["notice_version"] as? Int)
    for e in app where (e["name"] as? String) != "$exception" {
      let ev = try #require(TelemetryEvent(rawValue: e["name"] as! String))
      let props = e["properties"] as! [String: [String: Any]]
      #expect(Set(props.keys) == Set((TelemetryGenerated.events[ev] ?? [:]).keys.map(\.rawValue)), "\(ev)")
      for (k, s) in props {
        let p = try #require(TelemetryProperty(rawValue: k))
        #expect(TelemetryGenerated.events[ev]?[p] == specFromSchema(s, schema), "\(ev).\(k)")
      }
    }
    let common = schema["common"] as! [String: [String: Any]]
    for (p, s) in TelemetryGenerated.common { #expect(specFromSchema(common[p.rawValue]!, schema) == s, "\(p)") }
    // Każda właściwość aplikacji pochodzi ze schematu (zdarzenia albo części wspólnej).
    let known = Set(app.flatMap { ($0["properties"] as! [String: Any]).keys }).union(common.keys)
    for p in TelemetryProperty.allCases { #expect(known.contains(p.rawValue), "\(p)") }
  }

  @Test func sitesAndOriginsComeFromTheSchema() throws {
    let schema = try sharedJSON("schema.json")
    let exc = (schema["events"] as! [[String: Any]]).first { ($0["name"] as? String) == "$exception" }!
    let props = exc["properties"] as! [String: [String: Any]]
    #expect(TelemetrySite.allCases.map(\.rawValue) == props["site"]?["values"] as? [String])
    #expect(TelemetryGenerated.exceptionOrigins == props["origin"]?["values"] as? [String])
    let code = props["error_code"]!
    #expect(TelemetryGenerated.errorCodeRange == (code["min"] as! Int)...(code["max"] as! Int))
  }

  @Test func valuesOutsideTheirTypeNeverMakeAnEvent() {
    #expect(TelemetrySchema.properties(.settingsSectionOpened, [.section: .literal("about")]) == ["section": .string("about")])
    #expect(TelemetrySchema.properties(.settingsSectionOpened, [.section: .literal("KANAREK-N3")]) == nil)
    #expect(TelemetrySchema.properties(.settingsSectionOpened, [.section: .bool(true)]) == nil)
    // Właściwość innego zdarzenia: nie powstaje nic.
    #expect(TelemetrySchema.properties(.settingsSectionOpened, [.feature: .literal("voice")]) == nil)
    #expect(TelemetrySchema.properties(.appLaunched, [.displays: .int(7)]) == nil)
    #expect(TelemetrySchema.properties(.appLaunched, [.displays: .int(2), .appVersion: .literal("1.0.0-beta.5")]) != nil)
    #expect(TelemetrySchema.properties(.appLaunched, [.appVersion: .literal("1.0 /Users/x/KANAREK")]) == nil)
    #expect(TelemetrySchema.properties(.voiceUsed, [.errorClass: .literal("KANAREK-N12")]) == nil)
    #expect(TelemetrySchema.properties(.healthCheckFinished, [.failedRows: .set(["voice", "KANAREK"])]) == nil)
    #expect(TelemetrySchema.properties(.healthCheckFinished, [.failedRows: .set(["voice", "hooks"])])?["failed_rows"] == .array([.string("hooks"), .string("voice")]))
    #expect(TelemetrySchema.properties(.exception, [:]) == nil, "`$exception` tylko osobną drogą")
    #expect(TelemetryValue.duration(ms: 1500) == .literal("lt_5s"))
    #expect(TelemetryValue.count(7) == .literal("6_20"))
  }
}

@Suite struct TelemetryMappingTests {
  @Test func everyAppStateMapsToAValueTheSchemaAccepts() {
    let states: [GitUpdateCheck.State] = [.upToDate, .available, .offline, .busy, .failed, .devBuild]
    for s in states {
      #expect(TelemetrySchema.properties(.updateChecked, [.state: .literal(TelemetryMapping.updateState(s)), .background: .bool(true)]) != nil, "\(s)")
    }
    for s in SettingsSection.allCases {
      #expect(TelemetrySchema.properties(.settingsSectionOpened, [.section: .literal(TelemetryMapping.settingsSection(s))]) != nil, "\(s)")
    }
    for n in [0, 1, 6, 40] { #expect(TelemetrySchema.properties(.appLaunched, [.displays: .int(TelemetryMapping.displays(n))]) != nil) }
  }
}

@Suite struct TelemetrySealVectorTests {
  private var key: Data { Data((0..<32).map { UInt8($0) }) }

  @Test func canonicalJSONMatchesTheServiceByteForByte() throws {
    let v = try sharedJSON("seal-vector.json")
    let cases = v["canonical"] as! [[String: Any]]
    #expect(cases.count >= 6)
    for c in cases {
      let j = try #require(TelemetryJSON(any: c["input"]!))
      #expect(j.canonical == c["canonical"] as? String)
    }
  }

  @Test func sealMatchesTheService() throws {
    let v = try sharedJSON("seal-vector.json")
    let seals = v["seals"] as! [[String: Any]]
    #expect(seals.count >= 3)
    for s in seals {
      guard case let .object(props)? = TelemetryJSON(any: s["props"]!) else { Issue.record("props"); continue }
      let event = s["event"] as! String, id = s["id"] as! String
      #expect(TelemetrySealer.propsDigest(props) == s["propsDigest"] as? String)
      #expect(TelemetrySealer.message(event: event, id: id, props: props) == s["message"] as? String)
      #expect(TelemetrySealer.seal(key: key, event: event, id: id, props: props) == s["seal"] as? String)
    }
    #expect(TelemetrySealer.seal(key: Data(count: 31), event: "x", id: "y", props: [:]) == nil)
  }

  @Test func numbersFollowJavaScript() {
    let cases: [(Double, String)] = [(0, "0"), (-0.0, "0"), (1, "1"), (-1.5, "-1.5"), (1e21, "1e+21"), (1e20, "100000000000000000000"),
                                     (1e-7, "1e-7"), (0.000001, "0.000001"), (2.5e-5, "0.000025"), (123.456, "123.456"), (5e-324, "5e-324")]
    for (d, s) in cases { #expect(TelemetryJSON.jsNumber(d) == s, "\(d)") }
  }
}

@Suite struct TelemetryExceptionVectorTests {
  @Test func appExceptionMatchesTheContract() throws {
    let v = try sharedJSON("app-exception-vector.json")
    let cases = v["cases"] as! [[String: Any]]
    #expect(cases.count >= 3)
    for c in cases {
      let i = c["input"] as! [String: Any]
      let t = i["type"] as! [String: Any], k = i["errorClass"] as! [String: Any]
      let frames = (i["frames"] as! [[String: Any]]).map { TelemetryFrame(symbol: $0["symbol"] as! String, inApp: $0["inApp"] as! Bool) }
      let props = TelemetryException.properties(
        origin: i["origin"] as! String,
        type: .named(t["name"] as! String, code: t["code"] as? Int), errorClass: .named(k["name"] as! String, code: k["code"] as? Int),
        site: (i["site"] as? String).flatMap(TelemetrySite.init(rawValue:)), handled: i["handled"] as! Bool, frames: frames)
      let want = try #require(TelemetryJSON(any: c["properties"]!))
      #expect(TelemetryJSON.object(try #require(props)).canonical == want.canonical)
    }
  }

  @Test func onlyAppOriginsAreAccepted() {
    #expect(TelemetryException.properties(origin: "route", type: .other, errorClass: .other, site: nil, handled: true) == nil)
    #expect(TelemetryException.properties(origin: "KANAREK", type: .other, errorClass: .other, site: nil, handled: true) == nil)
  }
}

@Suite struct TelemetryCheckRuleTests {
  @Test func everyTypeRejectsWhatItDoesNotAccept() {
    let set = TelemetrySpec.setOf(["hooks", "voice"])
    #expect(TelemetrySchema.check(.set(["voice", "voice"]), set) == nil, "powtórzenie")
    #expect(TelemetrySchema.check(.set(["voice", "KANAREK"]), set) == nil, "spoza listy")
    #expect(TelemetrySchema.check(.set(["voice", "hooks"]), set) == .array([.string("hooks"), .string("voice")]), "kontrola")
    #expect(TelemetrySchema.check(.int(0), .int(1, 6)) == nil)
    #expect(TelemetrySchema.check(.int(7), .int(1, 6)) == nil)
    #expect(TelemetrySchema.check(.int(1), .int(1, 6)) == .number(1), "kontrola")
    #expect(TelemetrySchema.check(.literal("lt_7s"), .durationBucket) == nil)
    #expect(TelemetrySchema.check(.literal("lt_5s"), .durationBucket) == .string("lt_5s"), "kontrola")
    #expect(TelemetrySchema.check(.literal("3"), .countBucket) == nil)
    #expect(TelemetrySchema.check(.literal("2_5"), .countBucket) == .string("2_5"), "kontrola")
    #expect(TelemetrySchema.check(.literal("KANAREK"), .errorClass) == nil)
    #expect(TelemetrySchema.check(.literal("other"), .errorClass) == .string("other"), "kontrola")
    #expect(TelemetrySchema.check(.literal("x"), .oneOf(["y"])) == nil)
    #expect(TelemetrySchema.check(.int(1), .bool) == nil)
  }

  /// Wersja: tylko liczby i przedrostek wydania z zamkniętej listy (alpha, beta, rc); dowolne słowo w wersji = brak
  /// wartości. Do 24 znaków.
  @Test func versionsAreNarrow() {
    for v in ["1.0.0", "1.0", "1.0.0-beta.5", "1.0.0-rc.2", "0.46.0-alpha.3", "15.5"] { #expect(TelemetrySchema.isVersion(v), "\(v)") }
    for v in ["1.0.0-user.1", "1.0.0-kanarek.1", "1.0.0-beta", "1.0.0 beta.1", "v1.0.0", "1.0.0-Beta.1"] {
      #expect(!TelemetrySchema.isVersion(v), "\(v)")
    }
    let long = "1.2.3-beta." + String(repeating: "1", count: 14)
    #expect(long.count == 25)
    #expect(!TelemetrySchema.isVersion(long), "ponad 24 znaki")
    #expect(TelemetrySchema.isVersion(String(long.dropLast())), "kontrola: 24 znaki")
  }
}
