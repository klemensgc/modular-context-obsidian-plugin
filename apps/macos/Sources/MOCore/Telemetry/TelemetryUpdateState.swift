// Stan aktualizatora do paczki zgłoszenia („Report a problem…”, pole `update` w diagnostyce): skąd ta kopia bierze
// aktualizacje, wynik ostatniego sprawdzenia i klasa błędu. Wyłącznie słowa z zamkniętych list schematu
// (core/packages/shared/telemetry/schema.json, `diagnostics.update`): bez adresu kanału, ścieżek, wersji i tekstów
// błędów. Usługa odrzuca podgląd z wartością spoza listy, więc wszystko, czego tu nie ma, staje się `other`.
import Foundation

public struct TelemetryUpdateState: Equatable, Sendable {
  /// Kto aktualizuje tę kopię: Sparkle (aplikacja z .dmg), aktualizator ze źródeł (`git`) albo nikt.
  public enum Source: String, Sendable { case sparkle, sourceBuild = "source-build", none }
  /// Ostatnie sprawdzenie: `ok` = znalazło nowszą wersję (albo ją instaluje), `upToDate` = nic nowszego, `error` =
  /// nieudane, `never` = jeszcze nie sprawdzało w tym uruchomieniu i nie ma zapisu z poprzednich.
  public enum LastCheck: String, Sendable { case ok, upToDate = "up-to-date", error, never }
  /// Klasa błędu ostatniego sprawdzenia.
  public enum ErrorClass: String, Sendable {
    /// Kanał aktualizacji nie dał się pobrać ani odczytać (np. brak pliku pod adresem kanału).
    case feedNotFound = "feed-not-found"
    case network, signature, install, other
  }

  public var source: Source
  public var lastCheck: LastCheck
  public var errorClass: ErrorClass?

  public init(source: Source, lastCheck: LastCheck, errorClass: ErrorClass? = nil) {
    self.source = source
    self.lastCheck = lastCheck
    self.errorClass = lastCheck == .error ? (errorClass ?? .other) : nil
  }

  /// Pole `update` ciała podglądu (klucze jak w schemacie).
  public var body: [String: String] {
    var o = ["source": source.rawValue, "last_check": lastCheck.rawValue]
    if let errorClass { o["error_class"] = errorClass.rawValue }
    return o
  }

  public static let none = TelemetryUpdateState(source: .none, lastCheck: .never)

  /// Kopia z .dmg: stan z delegatów Sparkle (`UpdateTracker`).
  public static func sparkle(_ t: UpdateTracker) -> TelemetryUpdateState {
    if t.installing || t.waiting || t.available != nil { return TelemetryUpdateState(source: .sparkle, lastCheck: .ok) }
    if let e = t.lastError { return TelemetryUpdateState(source: .sparkle, lastCheck: .error, errorClass: sparkleClass(e)) }
    return TelemetryUpdateState(source: .sparkle, lastCheck: t.lastCheck == nil ? .never : .upToDate)
  }

  /// Kopia ze źródeł: ostatnie sprawdzenie skryptu aktualizacji (nil = jeszcze nie sprawdzało).
  public static func sourceBuild(_ c: GitUpdateCheck?) -> TelemetryUpdateState {
    guard let c else { return TelemetryUpdateState(source: .sourceBuild, lastCheck: .never) }
    switch c.state {
    case .upToDate: return TelemetryUpdateState(source: .sourceBuild, lastCheck: .upToDate)
    case .available, .busy: return TelemetryUpdateState(source: .sourceBuild, lastCheck: .ok)
    case .offline: return TelemetryUpdateState(source: .sourceBuild, lastCheck: .error, errorClass: .network)
    case .failed, .devBuild: return TelemetryUpdateState(source: .sourceBuild, lastCheck: .error, errorClass: .other)
    }
  }

  /// Klasa błędu Sparkle z `<domena>:<kod>` (`UpdateErrorClass.failure`; kody z `SUErrors.h` Sparkle 2.10.1).
  public static func sparkleClass(_ s: String) -> ErrorClass {
    guard let i = s.lastIndex(of: ":"), let code = Int(s[s.index(after: i)...]) else { return .other }
    let domain = String(s[..<i])
    if domain == NSURLErrorDomain { return .network }
    guard domain == UpdateErrorClass.sparkleDomain else { return .other }
    switch code {
    case 1, 2, 3001, 3002, 4009: return .signature               // brak klucza, za słaby podpis, podpis, walidacja
    case 3, 4, 1000, 1002, 1004: return .feedNotFound            // adres kanału, odczyt i pobranie kanału
    case 2001: return .network                                    // pobieranie aktualizacji
    case 2000, 3000, 4000...4006, 4010...4012: return .install   // rozpakowanie, kopia, instalator, restart
    default: return .other
    }
  }
}
