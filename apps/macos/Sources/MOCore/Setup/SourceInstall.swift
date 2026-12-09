// Wykrycie instalacji ze źródeł na tym Macu, zanim gotowa aplikacja z obrazu .dmg cokolwiek założy. Czysta funkcja
// `SourceInstallCollision.detect` na migawce dysku (`SourceInstallProbe`); migawkę zbiera `SourceInstallProbe.gather`
// (tylko odczyt, każdy plik jako zwykły plik z limitem: dowiązanie, potok nazwany i plik ponad limit nie są czytane).
//
// Ślady czynne (każdy z nich = kolizja, bo przepięcie zmieniłoby coś, co należy do instalacji ze źródeł):
//   - usługa tablicy działa z innego `dockd.cjs` niż ten bundel (posiadacz `<dir>/dockd.lock` żyje);
//   - wpis launchd dawnej instalacji (`~/Library/LaunchAgents/com.modular-context.dock.plist`);
//   - launcher hooków `<dir>/dock-hook.sh` wskazuje node albo shim spoza tego bundla;
//   - launcher hooków zmieniony ręcznie (nie da się powiedzieć, dokąd prowadzi).
// Ślady bierne (wypisane przy kolizji, same kolizji nie robią): klon źródeł `~/modularos/.git`, inna kopia
// `moduleONE.app`, katalog danych `~/.modular-context/dock` (dane są wspólne i żadna droga ich nie usuwa).
import Foundation

/// Wybór wobec instalacji ze źródeł (klucz w ustawieniach aplikacji; brak = jeszcze nie wybrano).
public enum SourceInstallChoice: String, Equatable, Sendable {
  case useThisApp
  case keepSource

  public static let key = "readyApp.sourceChoice"

  public static func load(storage: FlagStorage) -> SourceInstallChoice? {
    (storage.object(forKey: key) as? String).flatMap(SourceInstallChoice.init(rawValue:))
  }

  public static func save(_ c: SourceInstallChoice?, storage: FlagStorage) {
    if let c { storage.set(c.rawValue, forKey: key) } else { storage.removeObject(forKey: key) }
  }
}

// MARK: - launcher hooków

/// Odczyt `<dir>/dock-hook.sh`.
public enum HookLauncherRead: Equatable, Sendable {
  case absent
  /// Launcher zapisany przez `dockd hooks install` (bajt w bajt), z jego ścieżkami.
  case points(node: String, shim: String)
  /// Plik jest, ale nie jest launcherem w znanej postaci (zmieniony ręcznie, inny format).
  case edited
  /// Dowiązanie, potok nazwany, katalog albo plik ponad limit: nieczytany.
  case unreadable
}

/// Tekst launchera jak `launcherScript` w `core/packages/daemon/src/hooks/launcher.ts` (porównanie bajt w bajt).
public enum HookLauncher {
  public static let fileName = "dock-hook.sh"
  public static let maxBytes = 16 * 1024
  static let header = "#!/bin/sh\n# moduleONE: launcher hooków tablicy. Zapisany przez `dockd hooks install` — nie edytuj.\n"
  static let tail = """
    [ -x "$N" ] && [ -r "$S" ] || exit 0
    unset NODE_OPTIONS NODE_PATH NODE_USE_ENV_PROXY HTTP_PROXY HTTPS_PROXY http_proxy https_proxy
    { MC_HOOK_PPID=$PPID "$N" "$S" "$@"; } >/dev/null 2>&1
    exit 0

    """

  /// `shellQuote` z `shell.ts`.
  public static func quote(_ s: String) -> String {
    if s.isEmpty { return "''" }
    let safe = s.unicodeScalars.allSatisfy { c in
      CharacterSet.alphanumerics.contains(c) && c.isASCII || "_@%+=:,./-".unicodeScalars.contains(c)
    }
    return safe ? s : "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }

  public static func script(node: String, shim: String) -> String {
    header + "N=" + quote(node) + "\nS=" + quote(shim) + "\n" + tail
  }

  /// Słowo w postaci `quote` → wartość; nil, gdy to nie ta postać.
  static func unquote(_ w: Substring) -> String? {
    var out = ""
    var i = w.startIndex
    while i < w.endIndex {
      if w[i] == "'" {
        guard let end = w[w.index(after: i)...].firstIndex(of: "'") else { return nil }
        out += w[w.index(after: i)..<end]
        i = w.index(after: end)
      } else if w[i...].hasPrefix("\"'\"") {
        out += "'"
        i = w.index(i, offsetBy: 3)
      } else {
        out.append(w[i])
        i = w.index(after: i)
      }
    }
    return out
  }

  /// Tekst → ścieżki; nil, gdy tekst nie jest bajt w bajt launcherem dla odczytanych ścieżek.
  public static func parse(_ text: String) -> (node: String, shim: String)? {
    guard text.hasPrefix(header) else { return nil }
    let lines = text.dropFirst(header.count).split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
    guard lines.count == 3, lines[0].hasPrefix("N="), lines[1].hasPrefix("S="),
          let n = unquote(lines[0].dropFirst(2)), let s = unquote(lines[1].dropFirst(2)),
          n.hasPrefix("/"), s.hasPrefix("/"), script(node: n, shim: s) == text else { return nil }
    return (n, s)
  }

  public static func read(path: String) -> HookLauncherRead {
    switch SafeRead.regularFile(path, maxBytes: maxBytes) {
    case .absent: return .absent
    case .refused: return .unreadable
    case let .data(d):
      guard let t = String(data: d, encoding: .utf8), let p = parse(t) else { return .edited }
      return .points(node: p.node, shim: p.shim)
    }
  }
}

/// Odczyt pliku z dysku osoby: tylko zwykły plik (bez podążania za dowiązaniem, bez blokowania na potoku), z limitem.
public enum SafeRead {
  public enum Outcome: Equatable, Sendable {
    case absent
    /// Dowiązanie, potok, katalog, plik ponad limit albo błąd odczytu.
    case refused
    case data(Data)
  }

  public static func regularFile(_ path: String, maxBytes: Int) -> Outcome {
    var st = stat()
    guard lstat(path, &st) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .absent : .refused }
    guard (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= off_t(maxBytes) else { return .refused }
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return .refused }
    defer { close(fd) }
    var fst = stat()
    guard fstat(fd, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG else { return .refused }
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let n = read(fd, &buf, buf.count)
      if n < 0 { return .refused }
      if n == 0 { break }
      out.append(contentsOf: buf[0..<n])
      if out.count > maxBytes { return .refused }
    }
    return .data(out)
  }

  /// Czy ścieżka istnieje jako katalog (bez podążania za dowiązaniem ostatniego członu).
  public static func isDirectory(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
  }

  /// Czy coś leży pod ścieżką (także dowiązanie).
  public static func exists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
  }
}

// MARK: - migawka i wykrycie

/// Kto trzyma usługę tablicy na tym Macu.
public enum ServiceSeen: Equatable, Sendable {
  case none
  /// `dockd.cjs` z tego bundla.
  case thisBundle
  /// Inny proces (inna kopia aplikacji, dawny agent launchd, wtyczka Obsidiana).
  case other

  /// Z oględzin `<dir>/dockd.lock` (`HolderInspection`): martwy albo brak posiadacza = brak usługi.
  public static func from(lockPresent: Bool, alive: Bool, args: String?, thisBundle: String) -> ServiceSeen {
    guard lockPresent, alive else { return .none }
    let own = (thisBundle as NSString).appendingPathComponent("Contents/Resources/daemon/dockd.cjs")
    return args?.contains(own) == true ? .thisBundle : .other
  }
}

public struct SourceInstallProbe: Equatable, Sendable {
  /// Ścieżka tego bundla (`…/moduleONE.app`).
  public var thisBundle: String
  public var launcher: HookLauncherRead
  /// Istniejące wpisy launchd dawnej instalacji (pełne ścieżki).
  public var launchAgents: [String]
  /// Inne kopie `moduleONE.app` niż ten bundel.
  public var otherBundles: [String]
  /// Katalog klonu źródeł (z `.git`), gdy jest.
  public var sourceCode: String?
  /// Katalog danych tablicy, gdy jest.
  public var dataFolder: String?
  public var service: ServiceSeen

  public init(thisBundle: String, launcher: HookLauncherRead = .absent, launchAgents: [String] = [],
              otherBundles: [String] = [], sourceCode: String? = nil, dataFolder: String? = nil,
              service: ServiceSeen = .none) {
    self.thisBundle = thisBundle
    self.launcher = launcher
    self.launchAgents = launchAgents
    self.otherBundles = otherBundles
    self.sourceCode = sourceCode
    self.dataFolder = dataFolder
    self.service = service
  }

  /// Ścieżka należy do tego bundla.
  public func inThisBundle(_ p: String) -> Bool {
    let b = thisBundle.hasSuffix("/") ? String(thisBundle.dropLast()) : thisBundle
    return p.hasPrefix(b + "/")
  }

  /// Migawka z dysku (tylko odczyt). `applications`: katalogi, w których szukać innych kopii (domyślnie
  /// `/Applications` i `~/Applications`); `service`: wynik oględzin locka usługi (wołający, poza wątkiem głównym).
  public static func gather(home: String, thisBundle: String, paths: DockPaths, service: ServiceSeen,
                            applications: [String]? = nil, sourceDir: String? = nil) -> SourceInstallProbe {
    var p = SourceInstallProbe(thisBundle: thisBundle, service: service)
    p.launcher = HookLauncher.read(path: paths.launcher)
    p.launchAgents = [paths.legacyDockPlist].filter(SafeRead.exists)
    let me = URL(fileURLWithPath: thisBundle).resolvingSymlinksInPath().path
    for dir in applications ?? ["/Applications", (home as NSString).appendingPathComponent("Applications")] {
      let c = (dir as NSString).appendingPathComponent("moduleONE.app")
      guard SafeRead.isDirectory(c), URL(fileURLWithPath: c).resolvingSymlinksInPath().path != me else { continue }
      p.otherBundles.append(c)
    }
    let src = sourceDir ?? (home as NSString).appendingPathComponent("modularos")
    if SafeRead.exists((src as NSString).appendingPathComponent(".git")) { p.sourceCode = src }
    if SafeRead.isDirectory(paths.dir) { p.dataFolder = paths.dir }
    return p
  }
}

/// Jeden ślad instalacji ze źródeł.
public enum SourceInstallEvidence: Equatable, Hashable, Sendable {
  case serviceRunning
  case launchAgent(String)
  case hooksPointElsewhere(String)
  case hooksEditedByHand
  case otherBundle(String)
  case sourceCode(String)
  case dataFolder(String)

  /// Ślad czynny: przepięcie zmieniłoby coś, co należy do instalacji ze źródeł.
  public var active: Bool {
    switch self {
    case .serviceRunning, .launchAgent, .hooksPointElsewhere, .hooksEditedByHand: return true
    case .otherBundle, .sourceCode, .dataFolder: return false
    }
  }
}

public enum SourceInstallCollision: Equatable, Sendable {
  case none
  /// Wszystkie ślady (czynne najpierw), co najmniej jeden czynny.
  case present([SourceInstallEvidence])

  public var isPresent: Bool { if case .present = self { return true } else { return false } }

  public var evidence: [SourceInstallEvidence] { if case let .present(e) = self { return e } else { return [] } }

  public static func detect(_ p: SourceInstallProbe) -> SourceInstallCollision {
    var active: [SourceInstallEvidence] = []
    if p.service == .other { active.append(.serviceRunning) }
    active += p.launchAgents.map(SourceInstallEvidence.launchAgent)
    switch p.launcher {
    case let .points(node, shim):
      if !p.inThisBundle(node) { active.append(.hooksPointElsewhere(node)) }
      else if !p.inThisBundle(shim) { active.append(.hooksPointElsewhere(shim)) }
    case .edited, .unreadable: active.append(.hooksEditedByHand)
    case .absent: break
    }
    guard !active.isEmpty else { return .none }
    var passive: [SourceInstallEvidence] = p.otherBundles.map(SourceInstallEvidence.otherBundle)
    if let s = p.sourceCode { passive.append(.sourceCode(s)) }
    if let d = p.dataFolder { passive.append(.dataFolder(d)) }
    return .present(active + passive)
  }
}
