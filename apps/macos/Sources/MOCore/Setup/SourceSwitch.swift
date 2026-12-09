// „use this app”: przepięcie hooków i usługi z instalacji ze źródeł na ten bundel, z kopią zapasową poprzednich wpisów
// i drogą powrotu bajt w bajt; „keep the source build”: zapamiętany wybór, ta kopia nie startuje usługi.
//
// Kolejność przepięcia (`SourceSwitchExecutor.perform`), każdy krok dopiero po trwałym zapisie poprzedniego:
//   1. kopia zapasowa w `<kopie>/<znacznik>.part/`: bajty i tryb każdego pliku z planu (launcher hooków, pliki
//      ustawień Claude Code i Codexa z podglądu `dockd hooks install --dry-run`) i wpisów launchd, `manifest.tsv`
//      z sumą „przed”; potem zmiana nazwy na `<kopie>/<znacznik>/` (kopia albo jest cała, albo jej nie ma);
//   2. wpisy launchd: `launchctl bootout` i przeniesienie pliku do kopii;
//   3. hooki: `dockd hooks install` z tego bundla (z sumą z podglądu);
//   4. `manifest.tsv` dostaje sumy „po” (zapis przez plik tymczasowy i zmianę nazwy).
// Błąd w krokach 2–4 = powrót z kopii od razu (pliki do stanu „przed”), wybór się nie zmienia.
//
// Powrót (`revert`): każdy plik musi mieć dziś dokładnie sumę „po”; inaczej nic się nie zmienia, a odmowa wymienia
// zmienione pliki (ktoś je od tego czasu edytował: nadpisanie zgubiłoby jego zmiany). Potem bajty i tryb „przed”
// (plik, którego przed nie było, znika), wpisy launchd wracają (`launchctl bootstrap`), a katalog kopii dostaje
// przyrostek `.reverted`. Dane (`~/.modular-context/dock`, vault, `~/.claude` poza plikami z planu) nie są ruszane.
import CryptoKit
import Foundation

// MARK: - plan

public enum SourceSwitchBlock: Equatable, Sendable {
  /// Usługa działa z innej kopii, a nie ma wpisu launchd, który ta kopia mogłaby zatrzymać.
  case serviceRunningElsewhere
  /// Plik z planu jest dowiązaniem albo nie zwykłym plikiem: nie przepinamy go automatycznie.
  case notAFile(String)
  /// Podgląd hooków nie dał listy plików (odmowa demona).
  case previewFailed(String)
}

public struct SourceSwitchPlan: Equatable, Sendable {
  /// Pliki do kopii i możliwej zmiany (launcher, ustawienia Claude Code i Codexa), bez powtórzeń, w kolejności.
  public var files: [String]
  /// Wpisy launchd do zatrzymania i przeniesienia do kopii.
  public var launchAgents: [String]
  public var blocked: SourceSwitchBlock?

  public init(files: [String], launchAgents: [String], blocked: SourceSwitchBlock? = nil) {
    self.files = files
    self.launchAgents = launchAgents
    self.blocked = blocked
  }

  /// Plan z migawki i z listy plików z podglądu `dockd hooks install --dry-run`.
  public static func make(probe: SourceInstallProbe, launcherPath: String, previewFiles: [String]) -> SourceSwitchPlan {
    var files: [String] = []
    for f in [launcherPath] + previewFiles where !files.contains(f) { files.append(f) }
    var plan = SourceSwitchPlan(files: files, launchAgents: probe.launchAgents)
    if probe.service == .other, probe.launchAgents.isEmpty { plan.blocked = .serviceRunningElsewhere }
    return plan
  }

  /// Ścieżki do pokazania przed gestem (pliki, potem wpisy launchd).
  public var shownPaths: [String] { files + launchAgents }
}

// MARK: - kopia zapasowa

/// Jeden wiersz `manifest.tsv`: `rodzaj  ścieżka  było(1|0)  tryb(ósemkowo)  suma-przed  suma-po  nazwa-kopii`.
/// Suma „-” = pliku nie było; suma-po „?” = przepięcie nie skończyło zapisu.
public struct SourceSwitchEntry: Equatable, Sendable {
  public enum Kind: String, Sendable { case file, agent }
  public var kind: Kind
  public var path: String
  public var existed: Bool
  public var mode: UInt16
  public var before: String
  public var after: String
  public var copy: String

  public init(kind: Kind, path: String, existed: Bool, mode: UInt16, before: String, after: String, copy: String) {
    self.kind = kind
    self.path = path
    self.existed = existed
    self.mode = mode
    self.before = before
    self.after = after
    self.copy = copy
  }

  public var line: String {
    [kind.rawValue, path, existed ? "1" : "0", String(mode, radix: 8), before, after, copy].joined(separator: "\t")
  }

  public static func parse(_ line: Substring) -> SourceSwitchEntry? {
    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard f.count == 7, let k = Kind(rawValue: f[0]), f[1].hasPrefix("/"), f[2] == "1" || f[2] == "0",
          let m = UInt16(f[3], radix: 8), !f[6].contains("/") else { return nil }
    return SourceSwitchEntry(kind: k, path: f[1], existed: f[2] == "1", mode: m, before: f[4], after: f[5], copy: f[6])
  }
}

public struct SourceSwitchRecord: Equatable, Sendable {
  /// Katalog kopii (`<kopie>/<znacznik>`).
  public var dir: String
  public var entries: [SourceSwitchEntry]

  public static let manifest = "manifest.tsv"
  public static let header = "# modularOS: kopia wpisów sprzed przepięcia na gotową aplikację"
  public static let maxBytes = 64 * 1024

  public var text: String { ([SourceSwitchRecord.header] + entries.map(\.line)).joined(separator: "\n") + "\n" }

  public static func load(dir: String) -> SourceSwitchRecord? {
    guard case let .data(d) = SafeRead.regularFile((dir as NSString).appendingPathComponent(manifest), maxBytes: maxBytes),
          let t = String(data: d, encoding: .utf8) else { return nil }
    var out: [SourceSwitchEntry] = []
    for l in t.split(separator: "\n") where !l.hasPrefix("#") {
      guard let e = SourceSwitchEntry.parse(l) else { return nil }
      out.append(e)
    }
    return out.isEmpty ? nil : SourceSwitchRecord(dir: dir, entries: out)
  }

  /// Najnowsze nieodwołane przepięcie w `root` (katalogi bez przyrostka, z czytelnym manifestem).
  public static func latest(root: String) -> SourceSwitchRecord? {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
    for n in names.sorted(by: >) where !n.contains(".") {
      let d = (root as NSString).appendingPathComponent(n)
      if SafeRead.isDirectory(d), let r = load(dir: d) { return r }
    }
    return nil
  }
}

public enum SourceSwitchError: Error, Equatable, Sendable {
  case blocked(SourceSwitchBlock)
  /// Kopii zapasowej nie udało się zapisać: nic nie zmieniono.
  case backupFailed
  /// `launchctl` albo hooki zawiodły; pliki wróciły do stanu sprzed (`restored` false = także powrót zawiódł).
  case switchFailed(step: String, restored: Bool)
  /// Powrót odmówił: te pliki zmieniły się od przepięcia (nic nie ruszono).
  case changedSince([String])
  /// Powrót zaczął się, ale któryś zapis zawiódł (wymienione pliki: przywróć je ręcznie z kopii).
  case restoreFailed([String])
}

/// Suma SHA-256 pliku albo „-”, gdy go nie ma; nil, gdy jest, ale nie jest zwykłym plikiem albo przekracza limit.
func sourceSwitchDigest(_ path: String, maxBytes: Int) -> String? {
  switch SafeRead.regularFile(path, maxBytes: maxBytes) {
  case .absent: return "-"
  case .refused: return nil
  case let .data(d): return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
  }
}

// MARK: - wykonawca

public struct SourceSwitchExecutor {
  /// Katalog kopii (`~/Library/Application Support/moduleONE/source-switch`).
  public let root: String
  /// `launchctl <argumenty>` → kod wyjścia (produkcja: `/bin/launchctl`; testy: atrapa).
  public let launchctl: ([String]) -> Int32
  /// `dockd hooks install` z tego bundla → nil albo klasa błędu.
  public let installHooks: () -> String?
  public let uid: uid_t
  public let stamp: () -> String
  /// Największy plik w kopii (ustawienia Claude Code mają kilka KB).
  public static let maxFileBytes = 4 * 1024 * 1024

  public init(root: String, launchctl: @escaping ([String]) -> Int32, installHooks: @escaping () -> String?,
              uid: uid_t = getuid(), stamp: @escaping () -> String = SourceSwitchExecutor.defaultStamp) {
    self.root = root
    self.launchctl = launchctl
    self.installHooks = installHooks
    self.uid = uid
    self.stamp = stamp
  }

  public static func defaultStamp() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: Date())
  }

  private var fm: FileManager { .default }

  public func perform(_ plan: SourceSwitchPlan) -> Result<SourceSwitchRecord, SourceSwitchError> {
    if let b = plan.blocked { return .failure(.blocked(b)) }
    // 1. kopia zapasowa (cała albo żadna)
    let rec: SourceSwitchRecord
    switch backup(plan) {
    case let .failure(e): return .failure(e)
    case let .success(r): rec = r
    }
    // 2. wpisy launchd
    for e in rec.entries where e.kind == .agent && e.existed {
      // Kod różny od 0 poza „not loaded” (3, 113): dawny agent dalej trzyma port, więc jego wpisu nie usuwamy.
      let rc = launchctl(["bootout", "gui/\(uid)", e.path])
      guard rc == 0 || rc == 3 || rc == 113 else { return .failure(.switchFailed(step: "launchd", restored: rollback(rec))) }
      do { try fm.removeItem(atPath: e.path) } catch {
        return .failure(.switchFailed(step: "launchd", restored: rollback(rec)))
      }
    }
    // 3. hooki z tego bundla
    if installHooks() != nil { return .failure(.switchFailed(step: "hooks", restored: rollback(rec))) }
    // 4. sumy „po”
    var done = rec
    for i in done.entries.indices where done.entries[i].kind == .file {
      guard let a = sourceSwitchDigest(done.entries[i].path, maxBytes: SourceSwitchExecutor.maxFileBytes) else {
        return .failure(.switchFailed(step: "record", restored: rollback(rec)))
      }
      done.entries[i].after = a
    }
    for i in done.entries.indices where done.entries[i].kind == .agent { done.entries[i].after = "-" }
    guard write(done.text, to: (done.dir as NSString).appendingPathComponent(SourceSwitchRecord.manifest), mode: 0o600) else {
      return .failure(.switchFailed(step: "record", restored: rollback(rec)))
    }
    return .success(done)
  }

  /// Kopia w `<root>/<znacznik>.part`, potem zmiana nazwy na `<root>/<znacznik>`.
  func backup(_ plan: SourceSwitchPlan) -> Result<SourceSwitchRecord, SourceSwitchError> {
    let name = uniqueName()
    let part = (root as NSString).appendingPathComponent(name + ".part")
    let final = (root as NSString).appendingPathComponent(name)
    do {
      try fm.createDirectory(atPath: part, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch { return .failure(.backupFailed) }
    var entries: [SourceSwitchEntry] = []
    let all = plan.files.map { ($0, SourceSwitchEntry.Kind.file) } + plan.launchAgents.map { ($0, SourceSwitchEntry.Kind.agent) }
    for (i, (path, kind)) in all.enumerated() {
      switch SafeRead.regularFile(path, maxBytes: SourceSwitchExecutor.maxFileBytes) {
      case .absent:
        entries.append(SourceSwitchEntry(kind: kind, path: path, existed: false, mode: 0o600, before: "-", after: "?", copy: "-"))
      case .refused:
        try? fm.removeItem(atPath: part)
        return .failure(.blocked(.notAFile(path)))
      case let .data(d):
        let copy = String(format: "%02d", i) + "-" + ((path as NSString).lastPathComponent)
        let mode = ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600
        let dest = (part as NSString).appendingPathComponent(copy)
        guard fm.createFile(atPath: dest, contents: d, attributes: [.posixPermissions: 0o600]) else {
          try? fm.removeItem(atPath: part)
          return .failure(.backupFailed)
        }
        let sum = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        entries.append(SourceSwitchEntry(kind: kind, path: path, existed: true, mode: mode & 0o7777, before: sum, after: "?", copy: copy))
      }
    }
    let rec = SourceSwitchRecord(dir: final, entries: entries)
    guard write(rec.text, to: (part as NSString).appendingPathComponent(SourceSwitchRecord.manifest), mode: 0o600) else {
      try? fm.removeItem(atPath: part)
      return .failure(.backupFailed)
    }
    guard rename(part, final) == 0 else {
      try? fm.removeItem(atPath: part)
      return .failure(.backupFailed)
    }
    return .success(rec)
  }

  private func uniqueName() -> String {
    let base = stamp()
    var n = base
    var k = 2
    while SafeRead.exists((root as NSString).appendingPathComponent(n))
            || SafeRead.exists((root as NSString).appendingPathComponent(n + ".part"))
            || SafeRead.exists((root as NSString).appendingPathComponent(n + ".reverted")) {
      n = "\(base)-\(k)"
      k += 1
    }
    return n
  }

  /// Powrót bez sprawdzania sum „po” (błąd w trakcie przepięcia: pliki mogły zmienić się tylko przez nas).
  private func rollback(_ rec: SourceSwitchRecord) -> Bool {
    restore(rec).isEmpty
  }

  /// nil = przywrócono.
  public func revert(_ rec: SourceSwitchRecord) -> SourceSwitchError? {
    var changed: [String] = []
    for e in rec.entries where e.kind == .file {
      let now = sourceSwitchDigest(e.path, maxBytes: SourceSwitchExecutor.maxFileBytes)
      if e.after == "?" || now != e.after { changed.append(e.path) }
    }
    for e in rec.entries where e.kind == .agent && e.existed && SafeRead.exists(e.path) { changed.append(e.path) }
    if !changed.isEmpty { return .changedSince(changed) }
    let failed = restore(rec)
    if !failed.isEmpty { return .restoreFailed(failed) }
    _ = rename(rec.dir, rec.dir + ".reverted")
    return nil
  }

  /// Bajty i tryb „przed”; zwraca ścieżki, których nie udało się przywrócić.
  private func restore(_ rec: SourceSwitchRecord) -> [String] {
    var failed: [String] = []
    for e in rec.entries {
      if !e.existed {
        if e.kind == .file, SafeRead.exists(e.path), (try? fm.removeItem(atPath: e.path)) == nil { failed.append(e.path) }
        continue
      }
      let src = (rec.dir as NSString).appendingPathComponent(e.copy)
      guard case let .data(d) = SafeRead.regularFile(src, maxBytes: SourceSwitchExecutor.maxFileBytes) else {
        failed.append(e.path)
        continue
      }
      guard write(d, to: e.path, mode: e.mode) else { failed.append(e.path); continue }
      if e.kind == .agent { _ = launchctl(["bootstrap", "gui/\(uid)", e.path]) }
    }
    return failed
  }

  /// Zapis przez plik tymczasowy w tym samym katalogu i zmianę nazwy (pod ścieżką jest stara albo nowa treść).
  @discardableResult
  func write(_ text: String, to path: String, mode: UInt16) -> Bool { write(Data(text.utf8), to: path, mode: mode) }

  func write(_ data: Data, to path: String, mode: UInt16) -> Bool {
    let dir = (path as NSString).deletingLastPathComponent
    let tmp = (dir as NSString).appendingPathComponent(".\((path as NSString).lastPathComponent).mo-\(getpid())")
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: NSNumber(value: mode)]) else { return false }
    _ = chmod(tmp, mode_t(mode))
    guard rename(tmp, path) == 0 else { try? fm.removeItem(atPath: tmp); return false }
    return true
  }
}

// MARK: - gest w oknie Set Up

/// Automat wiersza wyboru: wejścia to klawisze i kliknięcia okna oraz wyniki wykonawcy, wyjścia to efekty.
/// Domyślnie (zamknięcie okna, Enter bez wyboru) nic się nie zmienia: żaden efekt nie zapisuje niczego bez gestu
/// „use this app” → potwierdzenie albo „keep the source build”.
public struct SourceChoiceFlow: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case ask
    /// Podgląd hooków w toku.
    case previewing
    /// Lista ścieżek do zmiany i przycisk „Switch”.
    case confirm(SourceSwitchPlan)
    case switching
    case switched
    case kept
    case reverting
    case failed(SourceSwitchError)
  }

  public enum Input: Equatable, Sendable {
    case useThisApp
    case previewed(Result<SourceSwitchPlan, SourceSwitchError>)
    case confirm
    case cancel
    case keepSource
    case performed(Result<SourceSwitchRecord, SourceSwitchError>)
    case revert
    /// nil = powrót udany.
    case reverted(SourceSwitchError?)
  }

  public enum Effect: Equatable, Sendable {
    case preview
    case perform(SourceSwitchPlan)
    case saveChoice(SourceInstallChoice)
    /// Usługa tej kopii: tylko po udanym przepięciu.
    case startService
    case revert
  }

  public private(set) var phase: Phase

  public init(choice: SourceInstallChoice?) {
    switch choice {
    case .keepSource?: phase = .kept
    case .useThisApp?: phase = .switched
    case nil: phase = .ask
    }
  }

  public var busy: Bool { phase == .previewing || phase == .switching || phase == .reverting }

  public mutating func handle(_ i: Input) -> [Effect] {
    switch (phase, i) {
    case (.ask, .useThisApp), (.kept, .useThisApp), (.failed, .useThisApp):
      phase = .previewing
      return [.preview]
    case let (.previewing, .previewed(r)):
      switch r {
      case let .success(p):
        if let b = p.blocked { phase = .failed(.blocked(b)); return [] }
        phase = .confirm(p)
      case let .failure(e): phase = .failed(e)
      }
      return []
    case let (.confirm(p), .confirm):
      phase = .switching
      return [.perform(p)]
    case (.confirm, .cancel), (.failed, .cancel):
      phase = .ask
      return []
    case (.ask, .keepSource), (.confirm, .keepSource), (.failed, .keepSource):
      phase = .kept
      return [.saveChoice(.keepSource)]
    case let (.switching, .performed(r)):
      switch r {
      case .success: phase = .switched; return [.saveChoice(.useThisApp), .startService]
      case let .failure(e): phase = .failed(e); return []
      }
    case (.switched, .revert):
      phase = .reverting
      return [.revert]
    case let (.reverting, .reverted(e)):
      if let e { phase = .failed(e); return [] }
      phase = .kept
      return [.saveChoice(.keepSource)]
    default:
      return []
    }
  }
}

// MARK: - odinstalowanie

/// Co zdejmuje odinstalowanie gotowej aplikacji (ta sama reguła co w `scripts/odinstaluj.sh`).
public struct ReadyAppUninstallPlan: Equatable, Sendable {
  public enum Hooks: Equatable, Sendable {
    /// Hooki wskazują ten bundel, przepięcia nie było: `dockd hooks uninstall`.
    case remove
    /// Hooki przejęte od instalacji ze źródeł: powrót z kopii zapasowej.
    case giveBack
    /// Hooki wskazują inną kopię (albo ich nie ma): zostają.
    case leave
  }
  public var hooks: Hooks
  /// Pliki raportów (`~/.modular-context/telemetry`) i stan Sparkle są wspólne z instalacją ze źródeł: zostają, gdy ona jest.
  public var removeSharedState: Bool

  public static func make(mode: InstallMode, probe: SourceInstallProbe, switchRecord: Bool) -> ReadyAppUninstallPlan {
    let sourcePresent = probe.sourceCode != nil || !probe.otherBundles.isEmpty || !probe.launchAgents.isEmpty
      || switchRecord
    let hooks: Hooks
    switch probe.launcher {
    case let .points(node, _) where probe.inThisBundle(node): hooks = switchRecord ? .giveBack : .remove
    default: hooks = .leave
    }
    return ReadyAppUninstallPlan(hooks: hooks, removeSharedState: !(mode == .readyApp && sourcePresent))
  }
}
