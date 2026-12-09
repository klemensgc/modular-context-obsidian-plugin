// Klucze API w aplikacji (GLOS, 14.11): jeden `KeyVault` na pęku kluczy (`KeychainSecretStore`) dla Ustawień,
// onboardingu, czytania na głos i `keys.use`. Na zewnątrz wychodzi tylko `KeyStatus` (maska `sk_…••••`).
//   · `AppKeys.shared` — `AppKeyState` (MOCore) + opublikowany stan klucza ElevenLabs (odświeżany po każdej zmianie
//     w sejfie). Start, Ustawienia i onboarding nie czytają wartości (`shownStatus`); wartość czyta pierwsze użycie
//     głosu (`accessOnce`, najwyżej raz na sesję, odmowa bez ponawiania);
//   · `KeysUseBridge` — wykonawca ramki `keys.use` z `host.sock` (`HostLinkClient.keysHandler`): decyzja
//     `KeysUse.check` (domyślnie odmowa `not-allowed`, bo przełącznik „Allow superagent to use this key” jest
//     wyłączony), a przy zgodzie aplikacja sama mówi tekst kluczem — superagent dostaje tylko „mówię” albo odmowę.
//     Wartość klucza dla ramki czyta `KeysUseWarmup` poza wątkiem głównym (jedno pytanie naraz, raz na przebieg,
//     odmowa bez ponawiania); sejf na wątku głównym bierze potem wynik z pamięci procesu (`WarmKeyStore`), więc
//     systemowe okno pęku nie zatrzymuje wcięcia. Ta sama decyzja co dotąd: wartość tylko przy przełączniku
//     „Allow superagent to use this key” zapisanym w atrybucie wpisu.
// Log tylko klasami (dostawca, wynik, powód odmowy). Wątek główny poza odczytem z wyprzedzeniem.
import Foundation
import MOCore

final class AppKeys: ObservableObject {
  static let shared = AppKeys()

  /// Jedyna droga do sejfu: stan bez odczytu wartości, `accessOnce` przy użyciu, gesty.
  let keys: AppKeyState
  /// Odczyt wartości dla `keys.use` poza wątkiem głównym.
  let warmup: KeysUseWarmup
  @Published private(set) var elevenlabs: KeyStatus = .none

  private init() {
    let raw = KeychainSecretStore()
    raw.log = { log($0) }
    let store = WarmKeyStore(raw)
    warmup = KeysUseWarmup(store: store)
    let vault = KeyVault(store: store)
    vault.log = { log($0) }
    keys = AppKeyState(vault: vault, provider: .elevenlabs)
    elevenlabs = keys.shown
    keys.onChange = { [weak self] s in self?.elevenlabs = s }
  }

  func refresh() { keys.refresh() }

  /// Wklejka z pola (Ustawienia, onboarding). Wartość nie zostaje nigdzie poza pękiem kluczy.
  @discardableResult
  func save(_ raw: String) -> KeySaveResult { keys.save(raw) }

  func remove() { keys.remove() }

  func setSuperagent(_ on: Bool) { keys.setSuperagent(on) }

  /// Klucz do wypowiedzi aplikacji (nil = brak, nieczytelny albo wybrany głos Maca).
  func appKey(cloudVoice: Bool) -> String? { keys.appKey(cloudVoice: cloudVoice) }
}

/// Pęk kluczy API z pamięcią wyniku odczytu wartości w procesie (nigdy na dysku). Każdy zapis, usunięcie i zmiana
/// atrybutu konta zapominają wynik. Bezpieczny wątkowo: odczyt z wyprzedzeniem biegnie na własnej kolejce.
final class WarmKeyStore: KeyAttributeStore, @unchecked Sendable {
  private let inner: KeyAttributeStore
  private let lock = NSLock()
  private var cache: [String: SecretRead] = [:]

  init(_ inner: KeyAttributeStore) { self.inner = inner }

  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

  /// Wynik odczytu wartości tego konta jest już w pamięci (pęk nie będzie pytany).
  func known(_ account: String) -> Bool { locked { cache[account] != nil } }

  func read(account: String) -> SecretRead {
    if let c = locked({ cache[account] }) { return c }
    let r = inner.read(account: account)
    locked { cache[account] = r }
    return r
  }

  func presence(account: String) -> SecretPresence { inner.presence(account: account) }

  func replace(account: String, label: String, data: Data) -> Bool {
    defer { forget(account) }
    return inner.replace(account: account, label: label, data: data)
  }

  func update(account: String, data: Data) -> Bool {
    defer { forget(account) }
    return inner.update(account: account, data: data)
  }

  func delete(account: String) -> Bool {
    defer { forget(account) }
    return inner.delete(account: account)
  }

  func writeMeta(account: String, meta: Data) -> Bool {
    defer { forget(account) }
    return inner.writeMeta(account: account, meta: meta)
  }

  private func forget(_ account: String) { locked { cache[account] = nil } }
}

/// Odczyt wartości klucza dla ramki `keys.use` poza wątkiem głównym: jedno pytanie naraz na dostawcę, a po wyniku
/// (także odmowie) pęk nie jest pytany ponownie w tym przebiegu. Decyzja jak `KeyVault.accessOnce` superagenta:
/// bez przełącznika w atrybucie wpisu wartość nie jest czytana wcale. Wynik w pamięci `WarmKeyStore`; `done` na
/// wątku głównym.
final class KeysUseWarmup {
  private let store: WarmKeyStore
  private let run: (@escaping () -> Void) -> Void
  private var waiters: [KeyProvider: [() -> Void]] = [:]

  init(store: WarmKeyStore, run: ((@escaping () -> Void) -> Void)? = nil) {
    self.store = store
    if let run { self.run = run } else {
      let q = DispatchQueue(label: "com.receptionos.moduleone.keys.keychain", qos: .userInitiated)
      self.run = { q.async(execute: $0) }
    }
  }

  func warm(_ p: KeyProvider, _ done: @escaping () -> Void) {
    if store.known(p.rawValue) { done(); return }
    if waiters[p] != nil { waiters[p]?.append(done); return }
    waiters[p] = [done]
    let store = self.store
    run {
      _ = KeyVault(store: store).accessOnce(p, for: .superagent)
      DispatchQueue.main.async { [weak self] in
        let w = self?.waiters.removeValue(forKey: p) ?? []
        for f in w { f() }
      }
    }
  }
}

/// `keys.use` z demona → decyzja i wykonanie w aplikacji (wątek główny), odpowiedź do `HostLinkClient`.
/// Bez dodatku Voice odmowa `speech-off` przed jakimkolwiek odczytem klucza. Wartość klucza czyta wcześniej
/// `prepare` poza wątkiem głównym; `access` na wątku głównym bierze ją z pamięci.
final class KeysUseBridge: KeysUseHandling {
  static let shared = KeysUseBridge()

  /// Dodatek Voice włączony.
  var voiceOn: () -> Bool = { WidgetVoice.voiceOn }
  /// Jednorazowy odczyt klucza dla superagenta (pęk kluczy).
  var access: (KeyProvider) -> KeyAccess = { AppKeys.shared.keys.superagentAccess($0) }
  /// Odczyt wartości z wyprzedzeniem poza wątkiem głównym; `done` na wątku głównym.
  var prepare: (KeyProvider, @escaping () -> Void) -> Void = { p, done in AppKeys.shared.warmup.warm(p, done) }

  func handle(_ request: KeysUseRequest, reply: @escaping ([String: Any]) -> Void) {
    DispatchQueue.main.async {
      guard self.voiceOn() else {
        log("keys.use \(request.provider.rawValue) \(request.op.rawValue) denied=\(KeysUseDenial.speechOff.rawValue)")
        return reply(KeysUse.deniedValue(.speechOff))
      }
      self.prepare(request.provider) { self.decide(request, reply: reply) }
    }
  }

  private func decide(_ request: KeysUseRequest, reply: @escaping ([String: Any]) -> Void) {
    // Warunki sprzed odczytu pęku liczą się od nowa po jego wyniku: dodatek Voice wyłączony w czasie odczytu = odmowa
    // bez sięgania po klucz.
    guard voiceOn() else {
      log("keys.use \(request.provider.rawValue) \(request.op.rawValue) denied=\(KeysUseDenial.speechOff.rawValue)")
      return reply(KeysUse.deniedValue(.speechOff))
    }
    let voice = WidgetVoice.shared
    let access = self.access(request.provider)
    let ctx = KeysUseContext(access: access, cloudVoice: WidgetSettingsStore.app.value.cloudVoice,
                             speechEnabled: voice.speech.enabled, recording: voice.speech.recording)
    if let d = KeysUse.check(request, ctx) {
      log("keys.use \(request.provider.rawValue) \(request.op.rawValue) denied=\(d.rawValue)")
      return reply(KeysUse.deniedValue(d))
    }
    guard case let .allowed(key) = access else { return reply(KeysUse.deniedValue(.unreadable)) }
    switch request.op {
    case .speak:
      let n = voice.speakForSuperagent(request.text, language: request.language, key: key)
      log("keys.use \(request.provider.rawValue) speak chars=\(n)")
      reply(KeysUse.doneValue(request, chars: n))
    }
  }
}
