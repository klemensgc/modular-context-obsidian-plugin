// Stan telemetrii w pęku kluczy aplikacji, przez `SecretStore` (w aplikacji pęk kluczy, w testach wyłącznie atrapa).
// Usługa `com.receptionos.moduleone.telemetry`, dwa konta:
//   · `telemetry-switch-v1` = `{v:1, enabled, noticeShown, noticeVersion}`: wybór człowieka i zapis „informacja
//     pokazana”. Raporty są domyślnie włączone: brak wpisu albo wpis nieczytelny niczego nie wyłącza, a o stanie
//     decyduje wtedy plik stanu (wyłączenie i informacja zapisane także tam, `TelemetryFiles`). Do usługi idzie tylko
//     w pamięci, ramką `telemetry.state`;
//   · `telemetry-seal-v1` = `{v:1, key}`: 32 losowe bajty klucza pieczęci (base64url). Do usługi idą tylko w pamięci,
//     ramką `telemetry.key`; nigdy na dysk poza pękiem i nigdy do logu.
// Zasady:
//   · `load()` tylko czyta;
//   · plik stanu instalatora liczy się raz: gdy w pęku nie ma jeszcze przełącznika (`adoptInstallerChoice`);
//   · każde wyłączenie, które aplikacja zobaczy, zapisuje `enabled:false` na stałe (`recordOff`, kierunek bezpieczny,
//     bez gestu); po wyłączeniu „włączone” wraca wyłącznie gestem człowieka (`setEnabledByGesture`);
//   · klucz pieczęci powstaje dopiero, gdy jest potrzebny (`sealKey(create:)`), nigdy przy samym odczycie.
// Log tylko klasami.
import Foundation

public struct TelemetrySwitchRecord: Codable, Equatable, Sendable {
  public var v = 1
  public var enabled: Bool
  public var noticeShown: Bool
  public var noticeVersion: Int

  public init(enabled: Bool, noticeShown: Bool, noticeVersion: Int) {
    self.enabled = enabled
    self.noticeShown = noticeShown
    self.noticeVersion = noticeVersion
  }
}

struct TelemetrySealRecord: Codable, Equatable {
  var v = 1
  var key: String
}

/// Stan przełącznika widziany przez aplikację.
public enum TelemetrySwitchState: Equatable, Sendable {
  /// Brak wpisu: nikt nie wyłączył; informacji pęk nie zna (liczy się wtedy zapis w pliku stanu).
  case none
  case record(TelemetrySwitchRecord)
  /// Wpis jest, ale nie da się go odczytać: sam niczego nie wyłącza ani nie włącza; decydują pliki (wyłączenie,
  /// informacja pokazana), a bez zapisu o informacji aplikacja pokazuje ją jeszcze raz.
  case unreadable

  public var record: TelemetrySwitchRecord? { if case let .record(r) = self { return r }; return nil }
  /// Sam wpis pozwala zbierać: włączony i z informacją pokazaną w wersji wymaganej przez schemat. Pełna decyzja
  /// (także brak wpisu, wpis nieczytelny i zapisy w pliku stanu) to `TelemetryDefault.collecting`.
  public var collecting: Bool {
    guard let r = record else { return false }
    return r.enabled && r.noticeShown && r.noticeVersion >= TelemetrySchema.noticeVersion
  }
}

public final class TelemetryVault {
  public static let service = "com.receptionos.moduleone.telemetry"
  public static let switchAccount = "telemetry-switch-v1"
  public static let sealAccount = "telemetry-seal-v1"
  public static let switchLabel = "modularOS — usage and error reports switch"
  public static let sealLabel = "modularOS — report seal key"

  private let store: SecretStore
  private let random: (Int) -> Data
  private let log: (String) -> Void
  /// Pęk przełącznika już odczytany (w aplikacji: odczyt w tle zakończony). Do tego czasu stan to „nieczytelny”,
  /// więc żaden zapis przełącznika nie idzie: rekord domyślny nadpisałby prawdziwy wpis (np. informację pokazaną).
  private let ready: () -> Bool

  public init(store: SecretStore, random: ((Int) -> Data)? = nil, ready: @escaping () -> Bool = { true },
              log: @escaping (String) -> Void = { _ in }) {
    self.store = store
    self.random = random ?? { remoteRandomBytes($0) }
    self.ready = ready
    self.log = log
  }

  /// Zapis przełącznika przed odczytem pęku: odmowa (wynik jak nieudany zapis, wołający ponawia albo gest wraca).
  private func notRead() -> Bool {
    guard !ready() else { return false }
    log("tel.vault not-read")
    return true
  }

  /// Pęk już odczytany (w aplikacji: odczyt w tle zakończony). Przed odczytem nic nie jest zbierane.
  public var isReady: Bool { ready() }

  public func load() -> TelemetrySwitchState {
    switch store.read(account: Self.switchAccount) {
    case .missing: return .none
    case let .unavailable(st):
      log("tel.vault unreadable os=\(st)")
      return .unreadable
    case let .found(d):
      guard let r = try? JSONDecoder().decode(TelemetrySwitchRecord.self, from: d), r.v == 1, r.noticeVersion >= 0 else {
        log("tel.vault bad-record")
        return .unreadable
      }
      return .record(r)
    }
  }

  @discardableResult private func write(_ r: TelemetrySwitchRecord) -> Bool {
    guard let d = try? JSONEncoder().encode(r), store.replace(account: Self.switchAccount, label: Self.switchLabel, data: d) else {
      log("tel.vault save-failed")
      return false
    }
    return true
  }

  /// Wybór z instalatora, przyjmowany tylko wtedy, gdy w pęku nie ma przełącznika. `enabled:true` liczy się wyłącznie
  /// razem z informacją pokazaną przez instalator.
  @discardableResult public func adoptInstallerChoice(_ file: TelemetryFileState) -> TelemetrySwitchState {
    if notRead() { return load() }
    guard case .none = load() else { return load() }
    if file.off {
      write(TelemetrySwitchRecord(enabled: false, noticeShown: file.noticeShown == "installer", noticeVersion: file.noticeVersion ?? 0))
    } else if file.noticeShown == "installer", file.enabledTrue {
      write(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: file.noticeVersion ?? 0))
    }
    return load()
  }

  /// Wyłączenie zobaczone przez aplikację (plik blokady, `enabled:false`, polecenie): zapis na stałe. Brak wpisu
  /// albo wpis nieczytelny dostaje świeży wpis wyłączony.
  @discardableResult public func recordOff() -> Bool {
    if notRead() { return false }
    switch load() {
    case let .record(r):
      if !r.enabled { return true }
      return write(TelemetrySwitchRecord(enabled: false, noticeShown: r.noticeShown, noticeVersion: r.noticeVersion))
    case .none, .unreadable:
      return write(TelemetrySwitchRecord(enabled: false, noticeShown: false, noticeVersion: 0))
    }
  }

  /// Gest człowieka w Ustawieniach (jedyna droga do „włączone”).
  @discardableResult public func setEnabledByGesture(_ on: Bool) -> Bool {
    if notRead() { return false }
    let cur = load().record
    return write(TelemetrySwitchRecord(enabled: on, noticeShown: cur?.noticeShown ?? false, noticeVersion: cur?.noticeVersion ?? 0))
  }

  /// Informacja pokazana w aplikacji (wersja ze schematu). Nie zmienia wyboru włączone/wyłączone; bez wpisu
  /// zapisuje stan domyślny (włączone po informacji).
  @discardableResult public func markNoticeShown(version: Int = TelemetrySchema.noticeVersion) -> Bool {
    if notRead() { return false }
    switch load() {
    case let .record(r): return write(TelemetrySwitchRecord(enabled: r.enabled, noticeShown: true, noticeVersion: max(r.noticeVersion, version)))
    case .none: return write(TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: version))
    case .unreadable: return false
    }
  }

  /// Klucz pieczęci (32 bajty). `create: true` tworzy go, gdy go nie ma; wpis nieczytelny albo zły = nil (bez
  /// cichej podmiany: nowy klucz unieważniłby pieczęcie w kolejce).
  public func sealKey(create: Bool) -> Data? {
    switch store.read(account: Self.sealAccount) {
    case let .found(d):
      guard let r = try? JSONDecoder().decode(TelemetrySealRecord.self, from: d), r.v == 1,
            let k = B64URL.decode(r.key), k.count == 32 else {
        log("tel.vault seal bad-record")
        return nil
      }
      return k
    case .unavailable(let st):
      log("tel.vault seal unreadable os=\(st)")
      return nil
    case .missing:
      guard create else { return nil }
      let k = random(32)
      guard k.count == 32, let d = try? JSONEncoder().encode(TelemetrySealRecord(key: B64URL.encode(k))),
            store.replace(account: Self.sealAccount, label: Self.sealLabel, data: d) else {
        log("tel.vault seal save-failed")
        return nil
      }
      return k
    }
  }
}
