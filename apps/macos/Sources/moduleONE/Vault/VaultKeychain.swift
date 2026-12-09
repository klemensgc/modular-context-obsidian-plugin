// Sejf (2A): pęk kluczy dla sejfu — ta sama klasa `KeychainSecretStore` co sejf kluczy API (zapis = usuń + dodaj,
// ACL = podpis aplikacji, bez monitów, bez iCloud), inna usługa: `com.receptionos.moduleone.secrets`. Jedyny kod
// sejfu dotykający prawdziwego pęku; nietestowany automatycznie (testy logiki idą na `FakeSecretStore`).
// Zmienna `MO_SECRETS_KEYCHAIN_SERVICE` (tylko build deweloperski spoza /Applications) pozwala uprzęży i próbom
// w piaskownicy użyć własnej, testowej usługi zamiast prawdziwej.
import Foundation
import MOCore

enum VaultKeychain {
  static func make(log: @escaping (String) -> Void) -> SecretStore {
    var service = VaultStore.service
    if let s = ProcessInfo.processInfo.environment["MO_SECRETS_KEYCHAIN_SERVICE"], s.hasPrefix(VaultStore.service + ".test-"),
       !Bundle.main.bundlePath.hasPrefix("/Applications/") {
      service = s
    }
    let k = KeychainSecretStore(service: service)
    k.log = { log("secrets." + $0) }
    return k
  }
}
