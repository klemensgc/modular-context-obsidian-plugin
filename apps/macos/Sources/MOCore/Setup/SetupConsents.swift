// Zgody kreatora (WP-ENABLER §3): katalog i bieżący stan z `consent catalog --json` / `consent list --json`,
// polecenie zapisu (argv dla `consent set`, budowane w `SetupInvocation`) i walidacja folderów dla `d.files`.
//
// Granice produktu przypięte tutaj: dane są domyślnie wyłączone i każde źródło osobno; brak wiersza w `list`
// znaczy „wyłączone”, nigdy „domyślne”; zgoda niedostępna (`available: false`) nigdy nie jest włączona, nawet gdy
// silnik twierdzi inaczej. Silnik sprawdza zgody sam (kod 11) — ten model jest tylko dla okna.
import Foundation

/// Jedna zgoda z tekstami z silnika i stanem.
public struct SetupConsent: Equatable, Sendable {
  public var id: SetupConsentID
  public var group: SetupConsentGroup
  public var title: String
  public var body: String
  public var unlocks: [String]
  public var on: Bool
  public var defaultOn: Bool
  public var available: Bool
  public var at: String
  public var source: SetupConsentSource?
  public var folders: [String]

  /// Pole w ekranie zgód zostało dane już w instalatorze („Done in Terminal”, §3.1).
  public var doneInTerminal: Bool { on && source == .bootstrap }
}

/// Katalog zgód + stan (jeden obiekt dla ekranu S1, B1 i Ustawień).
public struct SetupConsentBook: Equatable, Sendable {
  /// Po kolejności z katalogu silnika; zgody znane kontraktowi, a nieobecne w katalogu, nie są pokazywane.
  public private(set) var consents: [SetupConsent] = []

  public init() {}

  /// Katalog (`consent catalog --json`) i opcjonalnie stan (`consent list --json`). Stan bez katalogu też działa
  /// (teksty puste), ale okno pokazuje wtedy błąd zamiast pól.
  public init(catalog: [SetupConsentEvent], list: [SetupConsentEvent] = []) {
    var seen = Set<SetupConsentID>()
    for e in catalog {
      guard let id = SetupConsentID(rawValue: e.id), !seen.contains(id) else { continue }
      seen.insert(id)
      consents.append(SetupConsent(
        id: id, group: id.group, title: e.title, body: e.body, unlocks: e.unlocks,
        on: false, defaultOn: id.defaultOn, available: e.available && id.isAvailable,
        at: "", source: nil, folders: []))
    }
    apply(list: list)
  }

  /// Nakłada stan z `consent list --json`. Brak wiersza = wyłączona (nigdy „domyślna”).
  public mutating func apply(list: [SetupConsentEvent]) {
    var byID: [SetupConsentID: SetupConsentEvent] = [:]
    for e in list { if let id = SetupConsentID(rawValue: e.id) { byID[id] = e } }
    for i in consents.indices {
      let id = consents[i].id
      guard let e = byID[id] else {
        consents[i].on = false; consents[i].at = ""; consents[i].source = nil; consents[i].folders = []
        continue
      }
      consents[i].on = e.on && consents[i].available
      consents[i].at = e.at
      consents[i].source = SetupConsentSource(rawValue: e.source)
      consents[i].folders = id.takesFolders ? e.scope : []
    }
  }

  /// Zgody z transkryptu (`consent` w dowolnej kolejności): pierwsze wywołanie — katalog, drugie — lista.
  public static func events(_ t: SetupTranscript) -> [SetupConsentEvent] {
    t.events.compactMap { if case let .consent(c) = $0 { return c } else { return nil } }
  }

  public func consent(_ id: SetupConsentID) -> SetupConsent? { consents.first { $0.id == id } }

  public func isOn(_ id: SetupConsentID) -> Bool { consent(id)?.on ?? false }

  /// Zbiór zgód włączonych (wejście `SetupChecklist.nextStep`).
  public var onSet: Set<SetupConsentID> { Set(consents.filter(\.on).map(\.id)) }

  /// Pola grupy w kolejności katalogu; `t.app` w aplikacji pomijane (§3.1: tylko w Terminalu).
  public func fields(_ group: SetupConsentGroup, inApp: Bool = true) -> [SetupConsent] {
    consents.filter { $0.group == group && (!inApp || $0.id.shownInApp) }
  }

  /// Ekran S1 „Continue →” działa zawsze (§3.2: bez pól danych budowniczy ogranicza się do startera i rozmowy).
  public var canContinue: Bool { true }

  /// Domyślne zaznaczenie dla pierwszego ekranu, zanim człowiek czegokolwiek dotknie: techniczne tak (poza `t.app`
  /// w aplikacji), dane nie. Zgody dane już w Terminalu zostają włączone.
  public func initialSelection(inApp: Bool = true) -> Set<SetupConsentID> {
    var s = Set<SetupConsentID>()
    for c in consents where c.available {
      if inApp && !c.id.shownInApp { continue }
      if c.on || (c.group == .tech && c.defaultOn && c.at.isEmpty) { s.insert(c.id) }
    }
    return s
  }

  /// Polecenia `consent set` potrzebne, żeby stan silnika odpowiadał wyborowi z ekranu (tylko różnice,
  /// w stałej kolejności katalogu). Foldery `d.files` przechodzą walidację — zły folder = błąd, nic nie zapisujemy.
  ///
  /// `inApp` (domyślnie, jak w `initialSelection` i `fields`): zgody, których okno nie pokazuje (`t.app`, §3.1:
  /// tylko w Terminalu), są poza wyborem człowieka, więc nigdy nie trafiają do zmian — brak ich w `selection` nie
  /// znaczy „wyłącz”. Inaczej okno po cichu cofałoby zgodę daną w Terminalu (granica produktu 1).
  public func changes(to selection: Set<SetupConsentID>, folders: [String], rule: SetupFolderRule,
                      source: SetupConsentSource = .app, inApp: Bool = true) throws -> [SetupInvocation] {
    var out: [SetupInvocation] = []
    let checked = try rule.validate(folders)
    for c in consents where c.available {
      if inApp && !c.id.shownInApp { continue }
      let want = selection.contains(c.id)
      if c.id.takesFolders {
        if want && checked.isEmpty { throw SetupPathError.noFolders }
        if want != c.on || (want && checked != c.folders) {
          out.append(.consentSet(c.id, on: want, paths: want ? checked : [], source: source))
        }
      } else if want != c.on {
        out.append(.consentSet(c.id, on: want, paths: [], source: source))
      }
    }
    return out
  }
}

// MARK: - ścieżki

/// Dlaczego ścieżka (folder do skanu, vault, katalog repo) jest odrzucona.
public enum SetupPathError: Error, Equatable, Sendable {
  case empty
  case notAbsolute
  /// Znak sterujący, tabulator, nowy wiersz, NUL albo znak kierunku (stan silnika jest w TSV, a podgląd w Terminalu).
  case badCharacters
  case outsideHome
  case isHome
  /// `~/Library`, `~/.ssh`, `~/.claude`, `~/.modular-context`, `~/.Trash` i podobne.
  case forbidden(String)
  case insideVault
  case containsVault
  case tooMany(Int)
  case duplicate
  case noFolders
  /// Wartość `repo` nie ma kształtu `właściciel/nazwa`.
  case badRepo
}

/// Wspólne reguły ścieżek kreatora (§3: foldery `d.files`; §5.3: vault). Porównania bez rozróżniania wielkości
/// liter (APFS domyślnie), po rozwiązaniu dowiązań (`resolve`, w testach tożsamość).
public struct SetupFolderRule: Sendable {
  public static let maxFolders = 10
  /// Katalogi domowe, do których kreator nie zagląda nigdy (względem `~`).
  public static let forbiddenUnderHome = ["Library", ".ssh", ".claude", ".modular-context", ".Trash", ".gnupg",
                                          ".config", ".aws", ".docker", ".kube"]

  public let home: String
  public let vault: String?
  private let resolve: @Sendable (String) -> String

  public init(home: String, vault: String? = nil,
              resolve: @escaping @Sendable (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) {
    self.resolve = resolve
    self.home = SetupFolderRule.clean(resolve(home))
    self.vault = vault.map { SetupFolderRule.clean(resolve($0)) }
  }

  /// Lista folderów dla `d.files`: każdy osobno, bez duplikatów, do 10 (§3.2).
  public func validate(_ folders: [String]) throws -> [String] {
    guard folders.count <= SetupFolderRule.maxFolders else { throw SetupPathError.tooMany(folders.count) }
    var out: [String] = []
    for f in folders {
      let p = try folder(f)
      if out.contains(where: { $0.lowercased() == p.lowercased() }) { throw SetupPathError.duplicate }
      out.append(p)
    }
    return out
  }

  /// Jeden folder do skanu: katalog wewnątrz `~`, różny od `~`, poza zakazanymi i poza vaultem (w obie strony).
  public func folder(_ raw: String) throws -> String {
    let p = try insideHome(raw)
    if let v = vault {
      if SetupFolderRule.isWithin(p, v) { throw SetupPathError.insideVault }
      if SetupFolderRule.isWithin(v, p) { throw SetupPathError.containsVault }
    }
    return p
  }

  /// Ścieżka wewnątrz `~` (wspólna część reguł folderów, vaulta i katalogu repo).
  public func insideHome(_ raw: String) throws -> String {
    guard !raw.isEmpty else { throw SetupPathError.empty }
    guard !SetupFolderRule.hasBadCharacters(raw) else { throw SetupPathError.badCharacters }
    var s = raw
    if s == "~" { s = home } else if s.hasPrefix("~/") { s = home + String(s.dropFirst(1)) }
    guard s.hasPrefix("/") else { throw SetupPathError.notAbsolute }
    let p = SetupFolderRule.clean(resolve(SetupFolderRule.clean(s)))
    guard p.lowercased() != home.lowercased() else { throw SetupPathError.isHome }
    guard SetupFolderRule.isWithin(p, home) else { throw SetupPathError.outsideHome }
    let rel = String(p.dropFirst(home.count + 1))
    let first = rel.split(separator: "/").first.map(String.init) ?? rel
    if let bad = SetupFolderRule.forbiddenUnderHome.first(where: { $0.lowercased() == first.lowercased() }) {
      throw SetupPathError.forbidden("~/" + bad)
    }
    return p
  }

  /// `a` leży w `b` (albo jest nim) — po komponentach, bez wielkości liter.
  public static func isWithin(_ a: String, _ b: String) -> Bool {
    let x = a.lowercased(), y = b.lowercased()
    return x == y || x.hasPrefix(y.hasSuffix("/") ? y : y + "/")
  }

  /// Leksykalnie: `.` i `..` rozwiązane, bez końcowego `/`, wielokrotne `/` scalone.
  static func clean(_ s: String) -> String {
    var parts: [Substring] = []
    for c in s.split(separator: "/", omittingEmptySubsequences: true) {
      if c == "." { continue }
      if c == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
      parts.append(c)
    }
    return "/" + parts.joined(separator: "/")
  }

  /// Znaki, których nie przepuszczamy w ścieżkach ani w napisach przekazywanych silnikowi.
  public static func hasBadCharacters(_ s: String) -> Bool {
    s.unicodeScalars.contains { u in
      let v = u.value
      return v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) || v == 0x2028 || v == 0x2029 || v == 0x061C
        || v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
    }
  }
}
