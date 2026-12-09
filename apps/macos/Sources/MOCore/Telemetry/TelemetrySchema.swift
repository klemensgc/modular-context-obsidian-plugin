// Zdarzenia aplikacji ze schematu telemetrii: nazwy i właściwości wyłącznie z enumów wygenerowanych ze schematu
// (`TelemetrySchema.generated.swift`), wartości sprawdzane tymi samymi regułami co w usłudze, zanim cokolwiek trafi
// do żądania albo do kolejki. Zdarzenie z właściwością spoza schematu albo z wartością, której typ nie przyjmuje,
// nie powstaje wcale (bez naprawiania i bez obcinania).
//
// Klasa błędu (`errorClass`): nazwa typu błędu, domena `NSError` i kod. Nazwa i domena przechodzą przez zamkniętą listę
// wygenerowaną ze źródeł, wszystko inne staje się `other`; kod to liczba w zakresie schematu. Opis błędu nie jest
// czytany nigdzie w tym katalogu: niesie ścieżki, nazwy i treść.
import CryptoKit
import Foundation

/// Typ właściwości (podzbiór typów schematu używany przez aplikację).
public enum TelemetrySpec: Equatable, Sendable {
  case bool
  case int(Int, Int)
  case oneOf([String])
  case setOf([String])
  case countBucket
  case durationBucket
  case version
  case errorClass
}

/// Wartość właściwości przed sprawdzeniem.
public enum TelemetryValue: Equatable, Sendable {
  case bool(Bool)
  case int(Int)
  /// Literał z zamkniętej listy (enum, przedział, wersja, klasa błędu) — sprawdzany względem typu właściwości.
  case literal(String)
  case set([String])

  /// Czas → przedział z `buckets.duration`.
  public static func duration(ms: Double) -> TelemetryValue {
    let b: String
    switch ms {
    case ..<100: b = "lt_100ms"
    case ..<1000: b = "lt_1s"
    case ..<5000: b = "lt_5s"
    case ..<30_000: b = "lt_30s"
    case ..<120_000: b = "lt_2m"
    case ..<600_000: b = "lt_10m"
    default: b = ms.isNaN ? "lt_100ms" : "gte_10m"
    }
    return .literal(b)
  }

  /// Liczba → przedział z `buckets.count`.
  public static func count(_ n: Int) -> TelemetryValue {
    switch n {
    case ...0: return .literal("0")
    case 1: return .literal("1")
    case 2...5: return .literal("2_5")
    case 6...20: return .literal("6_20")
    case 21...100: return .literal("21_100")
    default: return .literal("gt_100")
    }
  }

  public static func errorClass(_ c: TelemetryErrorClass) -> TelemetryValue { .literal(c.name) }
}

public enum TelemetrySchema {
  public static var schemaVersion: Int { TelemetryGenerated.schemaVersion }
  public static var noticeVersion: Int { TelemetryGenerated.noticeVersion }

  static let errorClassSet = Set(TelemetryGenerated.errorClasses)
  static let functionNameSet = Set(TelemetryGenerated.functionNames)
  static let versionRegex = try! NSRegularExpression(pattern: TelemetryGenerated.versionPattern)

  /// Specyfikacja właściwości zdarzenia (albo wspólnej, którą podaje aplikacja); nil = spoza schematu.
  public static func spec(_ event: TelemetryEvent, _ p: TelemetryProperty) -> TelemetrySpec? {
    TelemetryGenerated.events[event]?[p] ?? TelemetryGenerated.common[p]
  }

  public static func isVersion(_ s: String) -> Bool {
    s.utf16.count <= TelemetryGenerated.versionMaxLength
      && versionRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
  }

  /// Wartość po sprawdzeniu albo nil (wartość nie pasuje do typu).
  public static func check(_ v: TelemetryValue, _ s: TelemetrySpec) -> TelemetryJSON? {
    switch (s, v) {
    case (.bool, .bool(let b)): return .bool(b)
    case let (.int(lo, hi), .int(n)): return (lo...hi).contains(n) ? .number(Double(n)) : nil
    case let (.oneOf(values), .literal(x)): return values.contains(x) ? .string(x) : nil
    case let (.setOf(values), .set(xs)):
      guard xs.allSatisfy(values.contains), Set(xs).count == xs.count else { return nil }
      return .array(xs.sorted().map { .string($0) })
    case (.countBucket, .literal(let x)): return TelemetryGenerated.countBuckets.contains(x) ? .string(x) : nil
    case (.durationBucket, .literal(let x)): return TelemetryGenerated.durationBuckets.contains(x) ? .string(x) : nil
    case (.version, .literal(let x)): return isVersion(x) ? .string(x) : nil
    case (.errorClass, .literal(let x)): return x == "other" || errorClassSet.contains(x) ? .string(x) : nil
    default: return nil
    }
  }

  /// Właściwości zdarzenia po sprawdzeniu; nil = zdarzenie nie powstaje (`$exception` ma osobną drogę).
  public static func properties(_ event: TelemetryEvent, _ props: [TelemetryProperty: TelemetryValue]) -> [String: TelemetryJSON]? {
    guard event != .exception else { return nil }
    var out: [String: TelemetryJSON] = [:]
    for (p, v) in props {
      guard let s = spec(event, p), let j = check(v, s) else { return nil }
      out[p.rawValue] = j
    }
    return out
  }
}

// MARK: - klasa błędu

/// Klasa błędu do wysłania: nazwa z zamkniętej listy (albo `other`) i kod w zakresie schematu.
public struct TelemetryErrorClass: Equatable, Sendable {
  public let name: String
  public let code: Int?

  public static let other = TelemetryErrorClass(checkedName: "other", code: nil)

  init(checkedName: String, code: Int?) {
    self.name = checkedName
    self.code = code
  }

  /// Nazwa z listy albo `other` (np. typ wyjątku z raportu awarii).
  public static func named(_ name: String, code: Int? = nil) -> TelemetryErrorClass {
    TelemetryErrorClass(checkedName: TelemetrySchema.errorClassSet.contains(name) ? name : "other",
                        code: code.flatMap { TelemetryGenerated.errorCodeRange.contains($0) ? $0 : nil })
  }

  /// Porażka pęku kluczy albo innej funkcji Security: domena `OSStatus` i sam kod (nigdy konto ani treść wpisu).
  public static func osStatus(_ status: Int32) -> TelemetryErrorClass { named("NSOSStatusErrorDomain", code: Int(status)) }

  /// Błąd rozpoznawania mowy, który kończy nagranie awarią silnika (`input` nil albo `engine-failed`): domena i kod.
  /// Cisza, anulowanie i słowa oddane po „stop” to nie awaria, więc nil.
  public static func speech(domain: String, code: Int, input: VoiceInput?) -> TelemetryErrorClass? {
    guard input == nil || input == .failed(.engineFailed) else { return nil }
    return named(domain, code: code)
  }
}

public enum TelemetryErrors {
  /// Typ błędu, potem domena `NSError`, potem `other`. Typy `NS…` i prywatne `__…` to opakowania `NSError`:
  /// o klasie decyduje wtedy domena, nawet gdy nazwa opakowania trafi kiedyś na listę. `known` = lista klas (testy
  /// podstawiają własną).
  public static func errorClass(_ error: Error) -> TelemetryErrorClass { errorClass(error, known: TelemetrySchema.errorClassSet) }

  static func errorClass(_ error: Error, known: Set<String>) -> TelemetryErrorClass {
    let typeName = String(describing: type(of: error))
    let ns = error as NSError
    let code = TelemetryGenerated.errorCodeRange.contains(ns.code) ? ns.code : nil
    if !typeName.hasPrefix("NS"), !typeName.hasPrefix("__"), known.contains(typeName) {
      return TelemetryErrorClass(checkedName: typeName, code: code)
    }
    if known.contains(ns.domain) { return TelemetryErrorClass(checkedName: ns.domain, code: code) }
    return TelemetryErrorClass(checkedName: "other", code: code)
  }
}

// MARK: - `$exception` aplikacji

/// Ramka stosu po oczyszczeniu: nazwa funkcji z listy (albo `<fn>`), plik z zamkniętej listy.
public struct TelemetryFrame: Equatable, Sendable {
  public let function: String
  public let inApp: Bool

  public init(symbol: String, inApp: Bool) {
    self.inApp = inApp
    self.function = inApp ? TelemetryFrame.cleanFunction(symbol) : "<fn>"
  }

  /// Symbol z raportu awarii → `Typ.metoda` z listy nazw aplikacji albo `<fn>`. Odpadają: „closure #N in”, argumenty,
  /// parametry generyczne, przyrostki akcesorów i typ wyniku. Wynik musi pasować do wzoru bez spacji (do 80 znaków),
  /// a każda część po kropce musi być na liście (`known`; testy podstawiają własną).
  static func cleanFunction(_ symbol: String, known: Set<String> = TelemetrySchema.functionNameSet) -> String {
    var s = symbol
    while let r = s.range(of: #"^(?:(?:implicit )?closure #\d+ in |partial apply for |thunk for |merged |specialized |@objc )"#,
                          options: .regularExpression) {
      s.removeSubrange(r)
    }
    if let r = s.range(of: " : ") { s = String(s[..<r.lowerBound]) }
    if let i = s.firstIndex(of: "(") { s = String(s[..<i]) }
    s = s.replacingOccurrences(of: #"<[^<>]*>"#, with: "", options: .regularExpression)
    for suffix in [".getter", ".setter", ".modify", ".didset", ".willset"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
    guard !s.isEmpty, s.utf16.count <= 80, s.range(of: #"^[A-Za-z_][\w.]*$"#, options: .regularExpression) != nil else { return "<fn>" }
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && known.contains(String($0)) }) else { return "<fn>" }
    return s
  }
}

public enum TelemetryException {
  /// Właściwości `$exception` z aplikacji: `type` = klasa (z listy), `value` = stała pochodzenia, nigdy komunikat.
  /// Odcisk jak w usłudze: sha256(pochodzenie | typ | klasa | trzy górne nazwy funkcji aplikacji | miejsce)[0..16].
  public static func properties(origin: String, type: TelemetryErrorClass, errorClass: TelemetryErrorClass,
                                site: TelemetrySite?, handled: Bool, frames: [TelemetryFrame] = []) -> [String: TelemetryJSON]? {
    guard origin == "app_handled" || origin == "app_crash" else { return nil }
    let kept = Array(frames.prefix(30))
    var item: [String: TelemetryJSON] = [
      "type": .string(type.name),
      "value": .string(origin),
      "mechanism": .object(["handled": .bool(handled), "synthetic": .bool(kept.isEmpty)]),
    ]
    if !kept.isEmpty {
      item["stacktrace"] = .object([
        "type": .string("raw"),
        "frames": .array(kept.map { f in
          .object([
            "platform": .string("custom"), "lang": .string("swift"), "function": .string(f.function),
            "filename": .string(f.inApp ? "moduleONE" : "other"), "in_app": .bool(f.inApp),
          ])
        }),
      ])
    }
    let fns = kept.filter { $0.inApp && $0.function != "<fn>" }.prefix(3).map(\.function).joined(separator: ",")
    let place = site?.rawValue ?? ""
    let digest = SHA256.hash(data: Data("\(origin)|\(type.name)|\(errorClass.name)|\(fns)|\(place)".utf8))
    let fingerprint = String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    var props: [String: TelemetryJSON] = [
      "$exception_list": .array([.object(item)]),
      "$exception_fingerprint": .string(fingerprint),
      "origin": .string(origin),
      "error_class": .string(errorClass.name),
      "handled": .bool(handled),
    ]
    if let site { props["site"] = .string(site.rawValue) }
    if let code = errorClass.code ?? type.code { props["error_code"] = .number(Double(code)) }
    return props
  }
}
