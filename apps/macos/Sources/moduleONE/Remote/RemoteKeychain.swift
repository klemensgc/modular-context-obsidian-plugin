// Pęk kluczy macOS dla rekordu zdalnego dostępu (WP-REMOTE PLAN §5.1): `kSecClassGenericPassword`, usługa
// `com.receptionos.moduleone.remote` (`RemoteVault.service`), konto `authority-v1`. Ten sam sposób co
// `KeychainSecretStore` (GLOS): wpis tworzy ta aplikacja (`SecItemAdd` bez `kSecAttrAccess`), więc ACL = tylko
// modularOS; odczyt i zmiana bez interfejsu (`kSecUseAuthenticationUIFail`) — nigdy monit, wpis cudzej tożsamości =
// `.unavailable` (panel: „can't be read”, jedyna akcja Reset); synchronizacja z iCloud wyłączona; opis wpisu
// „modularOS remote access”. Agent działający jako ten sam użytkownik nie przeczyta ani nie podmieni rekordu bez
// monitu właściciela, więc nie może sam sobie dać dostępu. Log i telemetria (`site: keychain`): tylko kody `OSStatus`.
// Wywołania mogą biec poza wątkiem głównym (odczyt sejfu Multiplayera na własnej kolejce): błąd do telemetrii
// trafia wtedy na wątek główny, bo klient telemetrii żyje tylko tam.
import Foundation
import MOCore
import Security

final class RemoteKeychainStore: SecretStore {
  let service: String
  let itemDescription: String
  var log: ((String) -> Void)?

  /// `kSecUseAuthenticationUI: kSecUseAuthenticationUIFail` — błąd zamiast okna.
  private static let noUI: [String: Any] = ["u_AuthUI": "u_AuthUIF"]

  init(service: String = RemoteVault.service, itemDescription: String = "modularOS remote access") {
    self.service = service
    self.itemDescription = itemDescription
  }

  private func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: service,
     kSecAttrAccount as String: account,
     kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
  }

  func read(account: String) -> SecretRead {
    var q = query(account).merging(RemoteKeychainStore.noUI) { a, _ in a }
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
      log?("remote.keychain read status=\(st)")
      Self.noteError(st)
      return .unavailable(st)
    }
  }

  private static func noteError(_ st: OSStatus) {
    if Thread.isMainThread { Telemetry.noteError(site: .keychain, class: .osStatus(st)); return }
    DispatchQueue.main.async { Telemetry.noteError(site: .keychain, class: .osStatus(st)) }
  }

  func replace(account: String, label: String, data: Data) -> Bool {
    _ = delete(account: account)
    var q = query(account)
    q[kSecValueData as String] = data
    q[kSecAttrLabel as String] = label
    q[kSecAttrDescription as String] = itemDescription
    let st = SecItemAdd(q as CFDictionary, nil)
    if st != errSecSuccess {
      log?("remote.keychain add status=\(st)")
      Self.noteError(st)
    }
    return st == errSecSuccess
  }

  func update(account: String, data: Data) -> Bool {
    let q = query(account).merging(RemoteKeychainStore.noUI) { a, _ in a }
    let st = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if st != errSecSuccess {
      log?("remote.keychain update status=\(st)")
      Self.noteError(st)
    }
    return st == errSecSuccess
  }

  func delete(account: String) -> Bool {
    let q = query(account).merging(RemoteKeychainStore.noUI) { a, _ in a }
    let st = SecItemDelete(q as CFDictionary)
    if st != errSecSuccess && st != errSecItemNotFound {
      log?("remote.keychain delete status=\(st)")
      Self.noteError(st)
    }
    return st == errSecSuccess || st == errSecItemNotFound
  }
}

/// Pęk kluczy czytany z wyprzedzeniem poza wątkiem głównym, dla magazynów, które czytają synchronicznie na wątku
/// głównym (telemetria). `prefetch` czyta podane konta raz na przebieg aplikacji na własnej kolejce szeregowej
/// i trzyma wynik w pamięci procesu (nigdy na dysku); `read` oddaje go bez dotykania pęku. Zanim odczyt się skończy,
/// konto z listy jest „niedostępne” (bez okna i bez czekania, czyli wyłączone). Wynik `unavailable` (odmowa w oknie
/// systemowym, inny podpis) zostaje do końca przebiegu: pęk nie jest pytany ponownie sam z siebie, tylko po nowym
/// zapisie albo po geście człowieka (`retryIfUnavailable`, jeden odczyt w tle na gest). Zapisy idą
/// do pęku od razu, na wątku wołającego, i ustawiają wartość w pamięci (tylko ta aplikacja pisze te konta).
/// Kolejne `prefetch` w czasie odczytu nie zaczynają drugiego: czekają na ten sam wynik. Wątek główny.
final class PrefetchedSecretStore: SecretStore {
  let inner: SecretStore
  let accounts: [String]
  private let run: (@escaping () -> Void) -> Void
  private var cache: [String: SecretRead] = [:]
  private var written: Set<String> = []
  private var waiters: [() -> Void] = []
  private var reading = false
  /// Odczyt z wyprzedzeniem się skończył (wynik w pamięci).
  private(set) var loaded = false

  /// `errSecInteractionNotAllowed`: konto przed odczytem w tle.
  static let notYet: Int32 = -25308

  /// - Parameter run: gdzie biegnie odczyt (domyślnie własna kolejka szeregowa); wynik zawsze wraca kolejką główną.
  init(_ inner: SecretStore, accounts: [String], label: String,
       run: ((@escaping () -> Void) -> Void)? = nil) {
    self.inner = inner
    self.accounts = accounts
    if let run { self.run = run } else {
      let q = DispatchQueue(label: label, qos: .utility)
      self.run = { q.async(execute: $0) }
    }
  }

  /// Odczyt kont z listy poza wątkiem głównym; `done` na wątku głównym po wyniku (od razu, gdy już jest).
  func prefetch(_ done: @escaping () -> Void) {
    if loaded { done(); return }
    waiters.append(done)
    guard !reading else { return }
    reading = true
    let inner = self.inner, accounts = self.accounts
    run {
      let got = accounts.map { ($0, inner.read(account: $0)) }
      DispatchQueue.main.async { [weak self] in self?.prefetched(got) }
    }
  }

  private func prefetched(_ got: [(String, SecretRead)]) {
    for (a, r) in got where !written.contains(a) { cache[a] = r }
    reading = false
    loaded = true
    let w = waiters
    waiters = []
    for f in w { f() }
  }

  /// Gest człowieka (otwarcie panelu, Turn on): konta z wynikiem „niedostępny” wracają do odczytu, który zrobi
  /// następne `prefetch` (w tle, jeden naraz). Czytelne wyniki i zapisy zostają. Przed pierwszym odczytem i w czasie
  /// odczytu nic. true = następne `prefetch` pyta pęk.
  @discardableResult func retryIfUnavailable() -> Bool {
    guard loaded, !reading else { return false }
    let again = accounts.filter { a in
      if case .unavailable? = cache[a] { return true }
      return cache[a] == nil
    }
    guard !again.isEmpty else { return false }
    for a in again {
      cache[a] = nil
      written.remove(a)
    }
    loaded = false
    return true
  }

  func read(account: String) -> SecretRead {
    if let c = cache[account] { return c }
    guard accounts.contains(account) else { return inner.read(account: account) }
    return .unavailable(Self.notYet)
  }

  func replace(account: String, label: String, data: Data) -> Bool {
    let ok = inner.replace(account: account, label: label, data: data)
    written.insert(account)
    // Nieudany zapis (usuń + dodaj): stan wpisu nieznany, więc „niedostępny” do końca przebiegu.
    cache[account] = ok ? .found(data) : .unavailable(Self.notYet)
    return ok
  }

  func update(account: String, data: Data) -> Bool {
    let ok = inner.update(account: account, data: data)
    if ok { written.insert(account); cache[account] = .found(data) }
    return ok
  }

  func delete(account: String) -> Bool {
    let ok = inner.delete(account: account)
    if ok { written.insert(account); cache[account] = .missing }
    return ok
  }
}
