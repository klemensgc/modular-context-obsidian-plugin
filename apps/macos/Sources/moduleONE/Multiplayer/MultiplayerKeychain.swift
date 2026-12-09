// Pęk kluczy macOS dla Multiplayera: usługa `com.receptionos.moduleone.multiplayer` (`MultiplayerVault.service`),
// konta `identity-v1` i `switch-v1`. Ten sam magazyn co rekord zdalnego dostępu (`RemoteKeychainStore`): wpis tworzy
// ta aplikacja (`SecItemAdd` bez `kSecAttrAccess`, więc ACL = tylko modularOS), odczyt i zmiana bez interfejsu (błąd
// zamiast okna — aplikacja nigdy nie pokazuje okna pęku), bez iCloud. Wpis nieczytelny = stan „unreadable”, nigdy
// cicha regeneracja i nigdy powrót do pliku. Log: tylko kody `OSStatus`.
import MOCore

enum MultiplayerKeychain {
  static func store(log: @escaping (String) -> Void) -> SecretStore {
    let s = RemoteKeychainStore(service: MultiplayerVault.service, itemDescription: "modularOS Multiplayer")
    s.log = { log($0.replacingOccurrences(of: "remote.keychain", with: "mp.keychain")) }
    return s
  }
}
