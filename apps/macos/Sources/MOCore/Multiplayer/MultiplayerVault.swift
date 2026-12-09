// Sejf Multiplayera: klucz instalacji (P-256) i przełącznik w pęku kluczy aplikacji, przez `SecretStore` (w aplikacji
// pęk kluczy, w testach atrapa). Usługa `com.receptionos.moduleone.multiplayer`, dwa konta:
//   · `identity-v1` = `{v:1, jwk:{kty,crv,x,y,d}, createdAt}` — pisany raz (nowy tylko przy pierwszym włączeniu bez
//     żadnego wpisu albo po `Reset key…`);
//   · `switch-v1` = `{v:1, enabled, keyId}` — przełącznik i zarazem znacznik „klucz istniał”: `keyId` klucza zapisanego
//     razem z nim. Osobne konto, żeby zmiana przełącznika nigdy nie przepisywała klucza.
// Zasady twarde:
//   · `load()` tylko czyta — nigdy nie generuje, nie naprawia i nie usuwa;
//   · klucz powstaje wyłącznie w `enable()` (gdy nie ma żadnego wpisu) i w `resetKey()`; obie metody woła tylko gest
//     człowieka w panelu, nigdy start aplikacji ani restart usługi;
//   · `switch-v1` bez `identity-v1` albo z innym `keyId` = stan „missing”: bez generowania, bez ramki klucza;
//   · nigdy powrót do pliku. Log tylko klasami, bez wartości klucza.
import Foundation

public struct MultiplayerIdentityRecord: Codable, Equatable, Sendable {
  public var v = 1
  public var jwk: MultiplayerPrivateJWK
  public var createdAt: Int64
}

public struct MultiplayerSwitchRecord: Codable, Equatable, Sendable {
  public var v = 1
  public var enabled: Bool
  public var keyId: String
}

/// Co sejf wie o kluczu tego Maca (bez wartości poza `.ready`).
public enum MultiplayerVaultState: Equatable, Sendable {
  /// Nie ma żadnego wpisu (pierwsze uruchomienie): wyłączone, nic nie powstaje samo.
  case empty
  /// `identity-v1` jest, `switch-v1` nie ma (przerwane pierwsze włączenie): wyłączone.
  case keyOnly(keyId: String)
  /// Oba wpisy zgodne.
  case ready(MultiplayerIdentityRecord, MultiplayerSwitchRecord)
  /// `switch-v1` jest, a klucza nie ma albo ma inny `keyId`: wyłączone, bez generowania („missing”).
  case missing
  /// Wpis jest, ale nie da się go odczytać (inny podpis aplikacji, pęk zablokowany, zły kształt, przyszła wersja).
  case unreadable

  /// Klucz, który wolno wysłać usłudze (tylko przy zgodnych wpisach i włączonym przełączniku).
  public var keyToSend: MultiplayerPrivateJWK? {
    if case let .ready(i, s) = self, s.enabled { return i.jwk }
    return nil
  }

  public var switchedOn: Bool { keyToSend != nil }

  /// Klasa do logu i panelu.
  public var className: String {
    switch self {
    case .empty: return "empty"
    case .keyOnly: return "key-only"
    case .ready(_, let s): return s.enabled ? "on" : "off"
    case .missing: return "missing"
    case .unreadable: return "unreadable"
    }
  }
}

public enum MultiplayerVaultError: String, Error, Equatable, Sendable {
  /// Zapis nowego wpisu się nie udał.
  case saveFailed = "save-failed"
  /// Stan „missing” albo „unreadable”: włączenie wymaga `Try again` albo `Reset key…`.
  case needsReset = "needs-reset"
  /// Pęk kluczy niedostępny (zablokowany, inny podpis): nic nie zapisano, można ponowić.
  case unavailable = "keychain-unavailable"
}

public final class MultiplayerVault {
  public static let service = "com.receptionos.moduleone.multiplayer"
  public static let identityAccount = "identity-v1"
  public static let switchAccount = "switch-v1"
  public static let identityLabel = "modularOS — Multiplayer key"
  public static let switchLabel = "modularOS — Multiplayer switch"

  private let store: SecretStore
  private let now: () -> Int64
  private let generate: () -> MultiplayerPrivateJWK
  private let log: (String) -> Void

  public init(store: SecretStore, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
              generate: @escaping () -> MultiplayerPrivateJWK = { MultiplayerPrivateJWK.generate() },
              log: @escaping (String) -> Void = { _ in }) {
    self.store = store
    self.now = now
    self.generate = generate
    self.log = log
  }

  // MARK: odczyt (bez skutków ubocznych)

  private enum Read<T> { case missing, bad, ok(T) }

  private func read<T: Decodable>(_ account: String, _ type: T.Type, valid: (T) -> Bool) -> Read<T> {
    switch store.read(account: account) {
    case .missing: return .missing
    case let .unavailable(st):
      log("mp.vault unreadable account=\(account) os=\(st)")
      return .bad
    case let .found(d):
      guard let v = try? JSONDecoder().decode(T.self, from: d), valid(v) else {
        log("mp.vault bad-record account=\(account)")
        return .bad
      }
      return .ok(v)
    }
  }

  public func load() -> MultiplayerVaultState {
    let id = read(Self.identityAccount, MultiplayerIdentityRecord.self) { $0.v == 1 && $0.jwk.isValid }
    let sw = read(Self.switchAccount, MultiplayerSwitchRecord.self) { $0.v == 1 && !$0.keyId.isEmpty }
    switch (id, sw) {
    case (.bad, _), (_, .bad): return .unreadable
    case (.missing, .missing): return .empty
    case let (.ok(i), .missing): return .keyOnly(keyId: i.jwk.keyId)
    case (.missing, .ok): return .missing
    case let (.ok(i), .ok(s)): return i.jwk.keyId == s.keyId ? .ready(i, s) : .missing
    }
  }

  // MARK: gesty człowieka w panelu (nigdy przy starcie)

  /// Włączenie przełącznikiem w panelu. Bez żadnego wpisu: nowy klucz, najpierw `identity-v1`, potem `switch-v1`.
  /// Przy samym kluczu: znacznik z jego `keyId`. Przy „missing”/„unreadable”: odmowa (nic nie powstaje).
  @discardableResult public func enable() -> Result<MultiplayerVaultState, MultiplayerVaultError> {
    switch load() {
    case .empty:
      let jwk = generate()
      guard writeIdentity(jwk) else { return .failure(.saveFailed) }
      return writeSwitch(enabled: true, keyId: jwk.keyId)
    case let .keyOnly(keyId):
      return writeSwitch(enabled: true, keyId: keyId)
    case let .ready(i, s):
      return s.enabled ? .success(load()) : writeSwitch(enabled: true, keyId: i.jwk.keyId)
    case .missing, .unreadable:
      log("mp.vault enable refused")
      return .failure(.needsReset)
    }
  }

  /// Wyłączenie przełącznikiem w panelu: klucz i znacznik zostają, `enabled:false`. Sukces tylko wtedy, gdy w pęku
  /// nie zostaje żaden wpis z `enabled:true`; przy nieczytelnym wpisie `.unavailable` (nic nie zapisano, do ponowienia).
  @discardableResult public func disable() -> Result<MultiplayerVaultState, MultiplayerVaultError> {
    switch load() {
    case let .ready(i, s):
      return s.enabled ? writeSwitch(enabled: false, keyId: i.jwk.keyId) : .success(load())
    case .missing:
      // Znacznik bez pasującego klucza: gdyby został `enabled:true`, `Reset key…` przywróciłby włączenie.
      if case let .ok(s) = read(Self.switchAccount, MultiplayerSwitchRecord.self, valid: { $0.v == 1 && !$0.keyId.isEmpty }),
         s.enabled {
        return writeSwitch(enabled: false, keyId: s.keyId)
      }
      return .success(load())
    case .empty, .keyOnly:
      return .success(load())
    case .unreadable:
      log("mp.vault disable unavailable")
      return .failure(.unavailable)
    }
  }

  /// `Reset key…` (potwierdzony w panelu): usuwa oba wpisy, nowy klucz, oba wpisy od nowa. Przełącznik zachowuje
  /// poprzednią wartość, gdy dało się ją odczytać; inaczej wyłączony.
  @discardableResult public func resetKey() -> Result<MultiplayerVaultState, MultiplayerVaultError> {
    var wasOn = false
    if case let .ok(s) = read(Self.switchAccount, MultiplayerSwitchRecord.self, valid: { $0.v == 1 }) { wasOn = s.enabled }
    _ = store.delete(account: Self.switchAccount)
    _ = store.delete(account: Self.identityAccount)
    let jwk = generate()
    guard writeIdentity(jwk) else { return .failure(.saveFailed) }
    log("mp.vault reset")
    return writeSwitch(enabled: wasOn, keyId: jwk.keyId)
  }

  private func writeIdentity(_ jwk: MultiplayerPrivateJWK) -> Bool {
    guard jwk.isValid, let d = try? JSONEncoder().encode(MultiplayerIdentityRecord(jwk: jwk, createdAt: now())) else { return false }
    let ok = store.replace(account: Self.identityAccount, label: Self.identityLabel, data: d)
    if !ok { log("mp.vault save-failed account=\(Self.identityAccount)") }
    return ok
  }

  private func writeSwitch(enabled: Bool, keyId: String) -> Result<MultiplayerVaultState, MultiplayerVaultError> {
    guard let d = try? JSONEncoder().encode(MultiplayerSwitchRecord(enabled: enabled, keyId: keyId)),
          store.replace(account: Self.switchAccount, label: Self.switchLabel, data: d) else {
      log("mp.vault save-failed account=\(Self.switchAccount)")
      return .failure(.saveFailed)
    }
    return .success(load())
  }
}
