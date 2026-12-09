// Pęk kluczy macOS dla sejfu `KeyVault` (GLOS, 14.11): `kSecClassGenericPassword`, usługa `KeyVault.service`, konto =
// dostawca. Wpis tworzy ta aplikacja (`SecItemAdd` bez `kSecAttrAccess`), więc domyślna lista zaufanych aplikacji
// w ACL to tylko modularOS — po wymaganiu wyznaczonym (DR: identyfikator `com.receptionos.moduleone` + liść
// certyfikatu „Ekranik Local Signing”), dlatego wpis przeżywa przebudowy. Każdy inny proces tego użytkownika (agent,
// terminal, `security find-generic-password -w`) dostaje monit właściciela albo odmowę, nigdy cichy odczyt.
//
// Pęk plikowy (login), nie „data protection keychain”: ten wymaga uprawnienia `keychain-access-groups` z Team ID,
// którego podpis lokalny nie ma. Synchronizacja z iCloud wyłączona (`kSecAttrSynchronizable` = false).
//
// Odczyt i zmiana proszą o „bez interfejsu” (`kSecUseAuthenticationUI` = `kSecUseAuthenticationUIFail`; stałe podane
// wartościami „u_AuthUI”/„u_AuthUIF”, bo ich nazwy są przestarzałe od macOS 11 bez następcy dla pęku plikowego). Pęk
// plikowy nie zawsze tego słucha: gdy wpis zapisała inna budowa (podpis ad hoc zmienia się przy każdej przebudowie,
// a podpis bez Team ID wiąże wpis z konkretną binarką), macOS może pokazać monit z hasłem mimo tej flagi. Dlatego
// WARTOŚĆ czyta tylko `read` i sejf woła go najwyżej raz na sesję, przy pierwszym użyciu głosu; stan do pokazania daje
// `presence` — zapytanie o atrybuty bez `kSecReturnData`, które nie odszyfrowuje wpisu i nie wymaga zgody z ACL.
// Odmowa = `.unavailable` — Ustawienia pokazują „unreadable”, czytanie na głos idzie głosem Maca do końca sesji.
//
// Jawny atrybut `kSecAttrGeneric` niesie `KeyMeta` (maska `sk_…••••` i stan przełącznika) wyłącznie do pokazania
// stanu przed pierwszym użyciem; może go przeczytać każdy proces tego użytkownika, więc nie ma w nim nic poza tym,
// co i tak widać w Ustawieniach.
//
// Log: tylko kody `OSStatus` i klasy (nigdy treść).
import Foundation
import MOCore
import Security

final class KeychainSecretStore: KeyAttributeStore {
  let service: String
  var log: ((String) -> Void)?

  /// `kSecUseAuthenticationUI: kSecUseAuthenticationUIFail` — błąd zamiast okna.
  private static let noUI: [String: Any] = ["u_AuthUI": "u_AuthUIF"]

  init(service: String = KeyVault.service) {
    self.service = service
  }

  private func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: service,
     kSecAttrAccount as String: account,
     kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
  }

  func read(account: String) -> SecretRead {
    var q = query(account).merging(KeychainSecretStore.noUI) { a, _ in a }
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    let st = SecItemCopyMatching(q as CFDictionary, &out)
    switch st {
    case errSecSuccess:
      guard let d = out as? Data else { return .unavailable(st) }
      return .found(d)
    case errSecItemNotFound:
      return .missing
    default:
      log?("keys.keychain read status=\(st)")
      return .unavailable(st)
    }
  }

  func presence(account: String) -> SecretPresence {
    var q = query(account).merging(KeychainSecretStore.noUI) { a, _ in a }
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    let st = SecItemCopyMatching(q as CFDictionary, &out)
    switch st {
    case errSecSuccess:
      return .present(meta: (out as? [String: Any])?[kSecAttrGeneric as String] as? Data)
    case errSecItemNotFound:
      return .missing
    default:
      log?("keys.keychain presence status=\(st)")
      return .unavailable(st)
    }
  }

  func writeMeta(account: String, meta: Data) -> Bool {
    let q = query(account).merging(KeychainSecretStore.noUI) { a, _ in a }
    let st = SecItemUpdate(q as CFDictionary, [kSecAttrGeneric as String: meta] as CFDictionary)
    if st != errSecSuccess { log?("keys.keychain meta status=\(st)") }
    return st == errSecSuccess
  }

  func replace(account: String, label: String, data: Data) -> Bool {
    _ = delete(account: account)
    var q = query(account)
    q[kSecValueData as String] = data
    q[kSecAttrLabel as String] = label
    q[kSecAttrDescription as String] = "modularOS API key"
    let st = SecItemAdd(q as CFDictionary, nil)
    if st != errSecSuccess { log?("keys.keychain add status=\(st)") }
    return st == errSecSuccess
  }

  func update(account: String, data: Data) -> Bool {
    let q = query(account).merging(KeychainSecretStore.noUI) { a, _ in a }
    let st = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if st != errSecSuccess { log?("keys.keychain update status=\(st)") }
    return st == errSecSuccess
  }

  func delete(account: String) -> Bool {
    let q = query(account).merging(KeychainSecretStore.noUI) { a, _ in a }
    let st = SecItemDelete(q as CFDictionary)
    if st != errSecSuccess && st != errSecItemNotFound { log?("keys.keychain delete status=\(st)") }
    return st == errSecSuccess || st == errSecItemNotFound
  }
}
