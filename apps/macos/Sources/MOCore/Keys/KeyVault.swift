// Sejf kluczy API (GLOS): klucze domyślnie niedostępne dla agentów; na życzenie użytkownika może ich użyć superagent.
// Logika bez Security.framework: pęk kluczy siedzi za
// protokołem `SecretStore` (w aplikacji `KeychainSecretStore`: `kSecClassGenericPassword`, usługa `KeyVault.service`,
// konto = dostawca; w testach atrapa w pamięci).
//
// Zasady (inwarianty, przypięte testami `KeyVaultTests`):
//   · wpis tworzy WYŁĄCZNIE aplikacja (zapis = usuń + dodaj), więc lista zaufanych aplikacji wpisu to tylko modularOS
//     (stała tożsamość „Ekranik Local Signing”, DR przeżywa przebudowy); inne procesy tego samego użytkownika —
//     agenci, terminal, `security` — dostają monit właściciela albo odmowę, nigdy cichy odczyt;
//   · w treści wpisu leży JSON `{v, key, superagent}` — przełącznik „Allow superagent to use this key” jest W pęku
//     kluczy, nie w `UserDefaults` ani w pliku, bo plik/`defaults write` może zmienić każdy proces tego użytkownika
//     (agent mógłby sam sobie dać dostęp); zmiana przełącznika = zmiana treści wpisu chronionej tym samym ACL;
//   · nowy klucz (wklejony albo z importu) ma zawsze `superagent = false`; superagent (komendant w demonie) i tak
//     nigdy nie dostaje surowego klucza — `access(_:for: .superagent)` służy tylko decyzji, czy aplikacja wykona
//     wywołanie w jego imieniu (`keys.use`, `KeysUse.swift`);
//   · poza aplikację wychodzi tylko `KeyStatus` (maska `sk_…••••`: najwyżej 3 pierwsze znaki), nigdy wartość: zero
//     kluczy w `UserDefaults`, plikach, logach, BUILDINFO i zrzutach. Log tylko klasami (dostawca, wynik);
//   · wartość czyta aplikacja najwyżej raz na sesję i dopiero przy pierwszym użyciu (`accessOnce`): start, Ustawienia
//     i onboarding pokazują stan z `shownStatus`, czyli z zapytania o atrybuty wpisu bez wartości (żadnego monitu pęku
//     kluczy). Obok wartości wpis niesie jawny atrybut `KeyMeta` (maska i stan przełącznika) wyłącznie do pokazania;
//     decyzja o użyciu klucza zawsze z wartości. Wyjątek w stronę odmowy: zanim aplikacja przeczyta wartość w tej
//     sesji, superagent dostaje odmowę bez odczytu, gdy atrybut ma wyłączony przełącznik, jest nieobecny albo uszkodzony
//     (pokazany stan „off” = decyzja; prośba superagenta nigdy nie wywołuje monitu). Odmowa albo błąd odczytu zostaje
//     do końca sesji (bez ponawiania monitu); nowy zapis albo usunięcie klucza zaczyna od nowa. Brakujący albo
//     nieaktualny atrybut aplikacja dopisuje po pierwszym odczycie najwyżej raz na sesję, bez ponawiania po błędzie;
//   · aplikacja sięga do sejfu tylko przez `AppKeyState` (`shownStatus`, `accessOnce`, gesty); `status` i `access`
//     czytają wartość za każdym razem i są widoczne tylko w MOCore i testach.
import Foundation

/// Dostawca klucza = konto wpisu w pęku kluczy.
public enum KeyProvider: String, CaseIterable, Sendable, Identifiable {
  case elevenlabs
  case openai

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .elevenlabs: return "ElevenLabs"
    case .openai: return "OpenAI"
    }
  }
}

/// Wynik odczytu z pęku kluczy.
public enum SecretRead: Equatable, Sendable {
  case found(Data)
  case missing
  /// Wpis jest, ale nie da się go przeczytać bez monitu (inna tożsamość podpisu, zablokowany pęk) albo błąd
  /// (`OSStatus`). Aplikacja nigdy nie pokazuje monitu — traktuje to jak „klucz niedostępny”.
  case unavailable(Int32)
}

/// Obecność wpisu bez czytania wartości (zapytanie o atrybuty, bez `kSecReturnData`).
public enum SecretPresence: Equatable, Sendable {
  /// Wpis jest; `meta` = jawny atrybut wpisu (`KeyMeta`), nil = wpis bez niego (zapisany przez starszą wersję).
  case present(meta: Data?)
  case missing
  case unavailable(Int32)
}

/// Pęk kluczy (w aplikacji `KeychainSecretStore`, w testach atrapa).
public protocol SecretStore: AnyObject {
  /// Odczyt WARTOŚCI — jedyne wywołanie, które może skończyć się monitem pęku kluczy.
  func read(account: String) -> SecretRead
  /// Nowy wpis zamiast starego (usuń, potem dodaj) — ACL nowego wpisu = ta aplikacja. true = zapisano.
  func replace(account: String, label: String, data: Data) -> Bool
  /// Nowa treść istniejącego wpisu (ACL zostaje). false = brak wpisu albo błąd.
  func update(account: String, data: Data) -> Bool
  /// Usunięcie (brak wpisu = true).
  func delete(account: String) -> Bool
}

/// Pęk kluczy sejfu kluczy API: do tego obecność wpisu bez wartości i jawny atrybut (w aplikacji `KeychainSecretStore`).
public protocol KeyAttributeStore: SecretStore {
  /// Czy wpis jest, bez odczytu wartości (nigdy monit). `meta` = jawny atrybut wpisu.
  func presence(account: String) -> SecretPresence
  /// Nowy jawny atrybut istniejącego wpisu (maska i przełącznik do pokazania). false = brak wpisu albo błąd.
  func writeMeta(account: String, meta: Data) -> Bool
}

/// Co wolno pokazać o kluczu (bez wartości).
public enum KeyStatus: Equatable, Sendable {
  case none
  /// `masked` = najwyżej 3 pierwsze znaki + „…••••”.
  case stored(masked: String, superagent: Bool)
  /// Wpis jest, ale aplikacja nie może go przeczytać bez monitu albo treść jest uszkodzona — „Remove” i wklej ponownie.
  case unreadable

  public var present: Bool { self != .none }
  public var superagent: Bool { if case let .stored(_, s) = self { return s }; return false }
  public var masked: String? { if case let .stored(m, _) = self { return m }; return nil }
}

/// Kto prosi o użycie klucza.
public enum KeyCaller: Equatable, Sendable {
  /// Sama aplikacja (czytanie odpowiedzi Glauki, „Test voice”).
  case app
  /// Superagent (komendant w demonie) przez `keys.use` — tylko gdy przełącznik włączony.
  case superagent
}

public enum KeyDenial: String, Equatable, Sendable {
  case noKey = "no-key"
  case notAllowed = "not-allowed"
  case unreadable = "key-unavailable"
}

public enum KeyAccess: Equatable, Sendable {
  /// Wartość tylko do wywołania w tym procesie (nagłówek żądania), nigdy dalej.
  case allowed(String)
  case denied(KeyDenial)

  public var isAllowed: Bool { if case .allowed = self { return true }; return false }
}

public enum KeyFormatProblem: String, Error, Equatable, Sendable {
  case empty
  case tooShort = "too-short"
  case tooLong = "too-long"
  /// Spacje w środku, znaki sterujące albo spoza ASCII (np. wklejone dwa klucze, cudzysłów drukarski).
  case characters
}

public enum KeySaveResult: Equatable, Sendable {
  case saved(masked: String)
  case invalid(KeyFormatProblem)
  case failed
}

public enum KeyFormat {
  public static let minLength = 16
  public static let maxLength = 256
  public static let maskPrefix = 3
  public static let maskTail = "…••••"

  /// Klucz z wklejki albo stdin: bez białych znaków na brzegach (nowa linia z `pbpaste`/`op read`), potem 16…256
  /// znaków ASCII 0x21…0x7E.
  public static func normalize(_ raw: String) -> Result<String, KeyFormatProblem> {
    let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if k.isEmpty { return .failure(.empty) }
    guard k.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else { return .failure(.characters) }
    if k.count < minLength { return .failure(.tooShort) }
    if k.count > maxLength { return .failure(.tooLong) }
    return .success(k)
  }

  /// „sk_…••••” — najwyżej 3 pierwsze znaki.
  public static func mask(_ key: String) -> String { String(key.prefix(maskPrefix)) + maskTail }
}

/// Treść wpisu w pęku kluczy.
struct StoredKey: Equatable {
  static let version = 1
  var key: String
  var superagent: Bool

  func encoded() -> Data {
    let o: [String: Any] = ["v": StoredKey.version, "key": key, "superagent": superagent]
    return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
  }

  static func decode(_ d: Data) -> StoredKey? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          (o["v"] as? NSNumber)?.intValue == version,
          let k = o["key"] as? String, case let .success(key) = KeyFormat.normalize(k), key == k else { return nil }
    var superagent = false
    if let v = o["superagent"] {                                       // tylko prawdziwa wartość logiczna
      guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
      superagent = n.boolValue
    }
    return StoredKey(key: key, superagent: superagent)
  }
}

/// Jawny opis wpisu w atrybucie pęku kluczy (czytelny bez monitu dla każdego procesu): maska i stan przełącznika.
/// Tylko do pokazania stanu przed pierwszym użyciem; nigdy podstawa zgody na użycie klucza.
struct KeyMeta: Equatable {
  static let version = 1
  var masked: String
  var superagent: Bool

  init(masked: String, superagent: Bool) {
    self.masked = masked
    self.superagent = superagent
  }

  init(_ s: StoredKey) {
    self.init(masked: KeyFormat.mask(s.key), superagent: s.superagent)
  }

  func encoded() -> Data {
    let o: [String: Any] = ["v": KeyMeta.version, "masked": masked, "superagent": superagent]
    return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
  }

  /// Uszkodzony, obcy albo za długi atrybut = nil (wtedy sama maska bez znaków i przełącznik wyłączony).
  static func decode(_ d: Data?) -> KeyMeta? {
    guard let d, d.count <= 256, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          (o["v"] as? NSNumber)?.intValue == version, let m = o["masked"] as? String, m.hasSuffix(KeyFormat.maskTail),
          m.count <= KeyFormat.maskPrefix + KeyFormat.maskTail.count,
          m.dropLast(KeyFormat.maskTail.count).unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }),
          let n = o["superagent"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return KeyMeta(masked: m, superagent: n.boolValue)
  }
}

/// Sejf: zapis, maska, przełącznik superagenta, decyzja o użyciu. Wątek główny (w aplikacji) albo jeden wątek.
public final class KeyVault {
  /// Usługa wpisów w pęku kluczy (`kSecAttrService`); konto = `KeyProvider.rawValue`.
  public static let service = "com.receptionos.modularos.keys"

  private let store: KeyAttributeStore
  private var observers: [UUID: (KeyProvider) -> Void] = [:]
  /// Wynik jedynego odczytu wartości w tej sesji (na dostawcę); nil = jeszcze nie czytano.
  private enum Loaded { case key(StoredKey), missing, blocked }
  private var loaded: [KeyProvider: Loaded] = [:]
  /// Linie logu (klasy: dostawca, wynik — nigdy wartość ani maska).
  public var log: ((String) -> Void)?

  public init(store: KeyAttributeStore) {
    self.store = store
  }

  /// Etykieta wpisu widoczna w Dostępie do pęku kluczy.
  public static func label(_ p: KeyProvider) -> String { "modularOS — \(p.title) API key" }

  /// Stan klucza czytany za każdym razem z wartości wpisu (testy). Aplikacja pokazuje `shownStatus`.
  func status(_ p: KeyProvider) -> KeyStatus {
    switch store.read(account: p.rawValue) {
    case .missing: return .none
    case .unavailable: return .unreadable
    case let .found(d):
      guard let s = StoredKey.decode(d) else { return .unreadable }
      return .stored(masked: KeyFormat.mask(s.key), superagent: s.superagent)
    }
  }

  /// Nowy klucz (wklejony w oknie albo z `--import-key`): zastępuje poprzedni, przełącznik superagenta wyłączony.
  @discardableResult
  public func save(_ p: KeyProvider, key raw: String) -> KeySaveResult {
    switch KeyFormat.normalize(raw) {
    case let .failure(problem):
      log?("keys.save \(p.rawValue) invalid=\(problem.rawValue)")
      return .invalid(problem)
    case let .success(key):
      let s = StoredKey(key: key, superagent: false)
      let ok = store.replace(account: p.rawValue, label: KeyVault.label(p), data: s.encoded())
      log?("keys.save \(p.rawValue) \(ok ? "ok" : "failed")")
      if ok {
        writeMeta(p, s)
        loaded[p] = .key(s)                                              // wartość znana bez odczytu
        changed(p)
      }
      return ok ? .saved(masked: KeyFormat.mask(key)) : .failed
    }
  }

  @discardableResult
  public func remove(_ p: KeyProvider) -> Bool {
    let ok = store.delete(account: p.rawValue)
    log?("keys.remove \(p.rawValue) \(ok ? "ok" : "failed")")
    loaded[p] = ok ? .missing : nil
    changed(p)
    return ok
  }

  /// „Allow superagent to use this key”. Bez czytelnego klucza = false (nic do włączenia). Wartość z odczytu tej sesji
  /// (gest użytkownika może być pierwszym odczytem), po odmowie pęku kluczy — false bez kolejnego monitu.
  @discardableResult
  public func setSuperagent(_ p: KeyProvider, _ on: Bool) -> Bool {
    guard case var .key(s) = load(p) else {
      log?("keys.superagent \(p.rawValue) no-key")
      return false
    }
    guard s.superagent != on else { return true }
    s.superagent = on
    let ok = store.update(account: p.rawValue, data: s.encoded())
    log?("keys.superagent \(p.rawValue) \(on ? 1 : 0) \(ok ? "ok" : "failed")")
    if ok {
      writeMeta(p, s)
      loaded[p] = .key(s)
      changed(p)
    }
    return ok
  }

  /// Stan do pokazania BEZ czytania wartości: po odczycie w tej sesji — z niego, wcześniej — z zapytania o atrybuty
  /// wpisu (maska i przełącznik z `KeyMeta`; wpis bez atrybutu = sama maska bez znaków, przełącznik wyłączony).
  public func shownStatus(_ p: KeyProvider) -> KeyStatus {
    switch loaded[p] {
    case let .key(s)?: return .stored(masked: KeyFormat.mask(s.key), superagent: s.superagent)
    case .missing?: return .none
    case .blocked?: return .unreadable
    case nil:
      switch store.presence(account: p.rawValue) {
      case .missing: return .none
      case .unavailable: return .unreadable
      case let .present(meta):
        let m = KeyMeta.decode(meta)
        return .stored(masked: m?.masked ?? KeyFormat.maskTail, superagent: m?.superagent ?? false)
      }
    }
  }

  /// Klucz do wywołania w tym procesie, z najwyżej jednym odczytem wartości na sesję (pierwsze użycie głosu).
  /// Superagent tylko przy włączonym przełączniku W WARTOŚCI wpisu. Zanim aplikacja przeczyta wartość, superagent
  /// dostaje odmowę bez odczytu, chyba że czytelny atrybut ma przełącznik włączony (bez monitu z powodu cudzej prośby).
  public func accessOnce(_ p: KeyProvider, for caller: KeyCaller) -> KeyAccess {
    if caller == .superagent, loaded[p] == nil {
      switch store.presence(account: p.rawValue) {
      case .missing: return .denied(.noKey)
      case .unavailable: return .denied(.unreadable)
      case let .present(meta):
        guard let m = KeyMeta.decode(meta), m.superagent else { return .denied(.notAllowed) }
      }
    }
    switch load(p) {
    case .missing: return .denied(.noKey)
    case .blocked: return .denied(.unreadable)
    case let .key(s):
      if caller == .superagent && !s.superagent { return .denied(.notAllowed) }
      return .allowed(s.key)
    }
  }

  /// Jedyny odczyt wartości w sesji. Odmowa (monit odrzucony, inna tożsamość podpisu, zablokowany pęk) albo uszkodzona
  /// treść = `blocked` do końca sesji: czytanie na głos przechodzi na głos Maca, Ustawienia pokazują „unreadable”.
  private func load(_ p: KeyProvider) -> Loaded {
    if let l = loaded[p] { return l }
    let l: Loaded
    switch store.read(account: p.rawValue) {
    case .missing:
      l = .missing
    case let .unavailable(st):
      l = .blocked
      log?("keys.read \(p.rawValue) blocked status=\(st)")
    case let .found(d):
      // Odczyt niczego nie dopisuje do wpisu: zmiana atrybutu wpisu z innej budowy to drugi monit. Atrybut zapisują
      // wyłącznie gesty (zapis klucza, przełącznik superagenta).
      if let s = StoredKey.decode(d) {
        l = .key(s)
      } else {
        l = .blocked
        log?("keys.read \(p.rawValue) corrupt")
      }
    }
    loaded[p] = l
    changed(p)
    return l
  }

  private func writeMeta(_ p: KeyProvider, _ s: StoredKey) {
    if !store.writeMeta(account: p.rawValue, meta: KeyMeta(s).encoded()) { log?("keys.meta \(p.rawValue) failed") }
  }

  /// Klucz do wywołania w tym procesie, czytany za każdym razem (testy; aplikacja woła `accessOnce`).
  /// Superagent tylko przy włączonym przełączniku (a i tak klucz zostaje w aplikacji — wołający wykonuje wywołanie sam).
  func access(_ p: KeyProvider, for caller: KeyCaller) -> KeyAccess {
    switch store.read(account: p.rawValue) {
    case .missing: return .denied(.noKey)
    case .unavailable: return .denied(.unreadable)
    case let .found(d):
      guard let s = StoredKey.decode(d) else { return .denied(.unreadable) }
      if caller == .superagent && !s.superagent { return .denied(.notAllowed) }
      return .allowed(s.key)
    }
  }

  // MARK: obserwatorzy (Ustawienia, onboarding)

  public func observe(_ f: @escaping (KeyProvider) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  public func removeObserver(_ id: UUID) { observers[id] = nil }

  private func changed(_ p: KeyProvider) {
    for f in observers.values { f(p) }
  }
}
