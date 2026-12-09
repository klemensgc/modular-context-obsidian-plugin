// Flagi aplikacji w UserDefaults (D3 v2 §9.1, WP2-03): klucze, wartości domyślne i odczyt odporny na wartości
// wpisane ręcznie (`defaults write com.receptionos.moduleone <klucz> …`). Ustawienia głosu, imienia, języka i rutyn
// NIE są flagami aplikacji — żyją w settings.json demona i zmieniają się przez POST /api/config (K0-13, K0-14).
// Kolejka pisarzy tego pliku: WP2-03 → WP2-21b (flaga „Ufaj demonowi na porcie”, K0-29a) → WP2-22 (`defaultBackend`).
import Foundation

/// Magazyn flag: `UserDefaults` w aplikacji, atrapa w pamięci w testach (testy nie piszą do ~/Library/Preferences).
public protocol FlagStorage: AnyObject {
  func object(forKey defaultName: String) -> Any?
  func set(_ value: Any?, forKey defaultName: String)
  func removeObject(forKey defaultName: String)
}

extension UserDefaults: FlagStorage {}

/// Backend obrazu na module (D3 v2 §8, K0-35): `compat` = sterownik producenta + dodatkowy ekran, `direct` = DirectUSB.
public enum DisplayBackend: String, CaseIterable, Sendable {
  case compat, direct
}

public struct Flags {
  /// Klucze UserDefaults (tabela D3 v2 §9.1).
  public enum Key: String, CaseIterable, Sendable {
    /// Ustawienia → Eksperymentalne: uchwyt Pulpitu, wejście w tryb, SIGUSR2.
    case pulpit = "experimental.pulpit"
    /// Ustawienia → Eksperymentalne, tylko przy `pulpit`: dyktowanie do pól innych aplikacji.
    case pulpitDictation = "experimental.pulpitDictation"
    /// Ustawienia → Moduł: backend obrazu (`compat` | `direct`).
    case displayBackend = "display.backend"
    /// Ustawienia → Moduł: przenoszenie cudzych okien z modułu na ekran główny (K0-30).
    case evictWindows = "settings.evictWindows"
    /// Ustawienia → Aktualizacje: kanał `beta` Sparkle.
    case betaChannel = "updates.betaChannel"
    /// Kreator krok 2 i Stan: hooki pominięte świadomie (≠ awaria, K0-16).
    case hooksSkipped = "hooks.skipped"
    /// Ustawienia → sekcja „Remote access” widoczna (WP-REMOTE, Z3). Sama flaga NICZEGO nie włącza: zdalny dostęp
    /// włącza się wyłącznie w rekordzie w pęku kluczy (`RemoteVault`), nigdy z `defaults write`.
    case remote = "experimental.remote"
    /// Multiplayer (eksperymentalny): sama flaga NICZEGO nie włącza. Włączenie żyje wyłącznie w pęku kluczy
    /// (`MultiplayerVault`, konto `switch-v1`), zapisywane gestem człowieka w panelu; bez niego usługa dostaje
    /// najwyżej `enabled:false`, a bez flagi żadnej ramki `multiplayer.*`.
    case multiplayer = "experimental.multiplayer"
  }

  /// Domyślny backend w wydaniu: `compat` do PASS E10-lite (HW-14), potem `direct` — zmiana tej jednej stałej
  /// z wpisem w WP2.md (K0-35, WP2-22).
  public static let defaultBackend: DisplayBackend = .compat

  public let storage: FlagStorage

  public init(storage: FlagStorage) { self.storage = storage }

  /// Flagi z `UserDefaults.standard` (w aplikacji: domena `com.receptionos.moduleone`).
  public static var standard: Flags { Flags(storage: UserDefaults.standard) }

  public var pulpit: Bool {
    get { bool(.pulpit) }
    nonmutating set { storage.set(newValue, forKey: Key.pulpit.rawValue) }
  }
  public var pulpitDictation: Bool {
    get { bool(.pulpitDictation) }
    nonmutating set { storage.set(newValue, forKey: Key.pulpitDictation.rawValue) }
  }
  /// Dyktowanie w Pulpicie działa tylko przy obu flagach (D3 v2 §9.2 pkt 4).
  public var dictationActive: Bool { pulpit && pulpitDictation }

  /// Zapisana nazwa spoza `compat`/`direct` → `defaultBackend`.
  public var displayBackend: DisplayBackend {
    get { (storage.object(forKey: Key.displayBackend.rawValue) as? String).flatMap(DisplayBackend.init(rawValue:)) ?? Flags.defaultBackend }
    nonmutating set { storage.set(newValue.rawValue, forKey: Key.displayBackend.rawValue) }
  }
  public var evictWindows: Bool {
    get { bool(.evictWindows) }
    nonmutating set { storage.set(newValue, forKey: Key.evictWindows.rawValue) }
  }
  public var betaChannel: Bool {
    get { bool(.betaChannel) }
    nonmutating set { storage.set(newValue, forKey: Key.betaChannel.rawValue) }
  }
  public var hooksSkipped: Bool {
    get { bool(.hooksSkipped) }
    nonmutating set { storage.set(newValue, forKey: Key.hooksSkipped.rawValue) }
  }

  /// Sekcja zdalnego dostępu w Ustawieniach (domyślnie ukryta).
  public var remote: Bool {
    get { bool(.remote) }
    nonmutating set { storage.set(newValue, forKey: Key.remote.rawValue) }
  }

  /// Multiplayer (domyślnie włączony jako dodatek): bez flagi aplikacja nie wysyła żadnej ramki `multiplayer.*`. Sama
  /// flaga niczego nie otwiera: nasłuch i klucz wymagają przełącznika `switch-v1` zapisanego gestem w panelu.
  public var multiplayer: Bool {
    get { bool(.multiplayer) }
    nonmutating set { storage.set(newValue, forKey: Key.multiplayer.rawValue) }
  }

  /// Powrót do wartości domyślnej (usunięcie klucza).
  public func reset(_ key: Key) { storage.removeObject(forKey: key.rawValue) }

  /// Wartość domyślna flagi logicznej (tabela D3 v2 §9.1); `displayBackend` → `defaultBackend`.
  public static func defaultBool(_ key: Key) -> Bool {
    switch key {
    case .evictWindows, .multiplayer: return true
    case .pulpit, .pulpitDictation, .displayBackend, .betaChannel, .hooksSkipped, .remote: return false
    }
  }

  /// Bool, liczba (0 = fałsz) albo tekst `true`/`yes`/`1` i `false`/`no`/`0` (jak `defaults write … -string`);
  /// brak klucza albo inna wartość → wartość domyślna.
  func bool(_ key: Key) -> Bool {
    let v = storage.object(forKey: key.rawValue)
    if let s = v as? String {
      switch s.trimmingCharacters(in: .whitespaces).lowercased() {
      case "true", "yes", "1": return true
      case "false", "no", "0": return false
      default: return Flags.defaultBool(key)
      }
    }
    if let n = v as? NSNumber { return n.boolValue }
    return Flags.defaultBool(key)
  }
}
