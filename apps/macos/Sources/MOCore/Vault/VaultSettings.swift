// Sejf: ustawienia mające znaczenie dla bezpieczeństwa (`settings-v1` w pęku kluczy, nie `UserDefaults` — plik
// ustawień może zmienić każdy proces użytkownika, więc agent mógłby sam sobie wydłużyć dostęp).
import Foundation

public enum VaultLockPolicy: String, Codable, CaseIterable, Sendable {
  case keep
  case pause
  case revokeAll = "revoke-all"
}

public struct VaultSettings: Codable, Equatable, Sendable {
  public var v = 1
  /// Domyślny czas (przycisk z obwódką na karcie): 900 / 3600 / 28800 / 86400.
  public var defaultTtl: Int = 3600
  public var onLock: VaultLockPolicy = .keep
  public var touchIDToAllow = false

  /// Czy zgoda wymaga Touch ID / hasła konta: ustawienie, 8 h i 24 h (B-1) oraz ZAWSZE podmiot „człowiek”
  /// (szlif 5: agent, który sam otworzył okno Terminala, wygląda jak właściciel — strażnik tego nie odróżni).
  /// Zakres projektu też zawsze (szlif 8: obejmuje każdego agenta w katalogu, nie jeden proces).
  public func ownerCheckRequired(ttl: Int, subject: VaultSubject, scope: VaultScope = .agent) -> Bool {
    touchIDToAllow || ttl >= 28_800 || subject.kind == .human || scope == .project
  }
  /// Główny przełącznik funkcji (Settings › Secrets). DOMYŚLNIE WYŁĄCZONY — włącza właściciel.
  public var enabled = false

  public init() {}

  // Brak klucza w starszym zapisie = wartość domyślna (nie odrzucamy całych ustawień).
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
    defaultTtl = try c.decodeIfPresent(Int.self, forKey: .defaultTtl) ?? 3600
    onLock = try c.decodeIfPresent(VaultLockPolicy.self, forKey: .onLock) ?? .keep
    touchIDToAllow = try c.decodeIfPresent(Bool.self, forKey: .touchIDToAllow) ?? false
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
  }

  static let account = "settings-v1"

  public static func load(_ store: SecretStore) -> VaultSettings {
    guard case let .found(d) = store.read(account: account), var s = try? JSONDecoder().decode(VaultSettings.self, from: d)
    else { return VaultSettings() }
    if !VaultLimits.durations.contains(s.defaultTtl) { s.defaultTtl = 3600 }
    return s
  }

  @discardableResult
  public func save(_ store: SecretStore) -> Bool {
    guard let d = try? JSONEncoder().encode(self) else { return false }
    return store.update(account: Self.account, data: d)
      || store.replace(account: Self.account, label: VaultStore.entryLabel, data: d)
  }
}
