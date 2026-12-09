// Klucz API po stronie aplikacji: jedyna droga, którą aplikacja (`AppKeys`) sięga do sejfu `KeyVault`.
//   · `shown` — stan do pokazania (start, Ustawienia, onboarding, notka przy mowie) wyłącznie z `shownStatus`, czyli
//     bez czytania wartości i bez monitu pęku kluczy; odświeżany po każdej zmianie w sejfie;
//   · `appKey` — wartość do wypowiedzi aplikacji przez `accessOnce(.app)` (najwyżej jeden odczyt na sesję);
//   · `superagentAccess` — decyzja dla `keys.use` przez `accessOnce(.superagent)` (bez monitu z powodu jego prośby);
//   · gesty użytkownika: zapis, usunięcie, przełącznik superagenta.
// `KeyVault.status` i `KeyVault.access` (odczyt wartości za każdym razem) są poza zasięgiem celu aplikacji.
import Foundation

public final class AppKeyState {
  public let provider: KeyProvider
  private let vault: KeyVault
  private var observer: UUID?
  public private(set) var shown: KeyStatus = .none
  /// Nowy stan do pokazania (tylko przy zmianie).
  public var onChange: ((KeyStatus) -> Void)?

  public init(vault: KeyVault, provider: KeyProvider = .elevenlabs) {
    self.vault = vault
    self.provider = provider
    observer = vault.observe { [weak self] _ in self?.refresh() }
    refresh()
  }

  deinit {
    if let observer { vault.removeObserver(observer) }
  }

  @discardableResult
  public func refresh() -> KeyStatus {
    let s = vault.shownStatus(provider)
    if s != shown {
      shown = s
      onChange?(s)
    }
    return s
  }

  /// Wklejka z pola (Ustawienia, onboarding).
  @discardableResult
  public func save(_ raw: String) -> KeySaveResult { vault.save(provider, key: raw) }

  public func remove() { vault.remove(provider) }

  public func setSuperagent(_ on: Bool) { vault.setSuperagent(provider, on) }

  /// Klucz do wypowiedzi aplikacji (nil = brak, nieczytelny albo wybrany głos Maca).
  public func appKey(cloudVoice: Bool) -> String? {
    guard cloudVoice, case let .allowed(k) = vault.accessOnce(provider, for: .app) else { return nil }
    return k
  }

  /// Decyzja o prośbie superagenta (`keys.use`) dla dowolnego dostawcy.
  public func superagentAccess(_ p: KeyProvider) -> KeyAccess { vault.accessOnce(p, for: .superagent) }
}
