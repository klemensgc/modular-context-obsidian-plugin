// Instalacja Obsidiana (.dmg) i Tailscale (.pkg) bez Homebrew, z postępem i weryfikacją podpisu.
//
// Automat stanów: idle → downloading(procent) → verifying → installing → done / failed(klasa); „Cancel” przechodzi
// przez cancelling (sprzątanie i odmontowanie poza wątkiem wołającego) do idle.
// `AppInstallJob` przechodzi go po kolei:
//   1. adres paczki: tylko https i tylko host producenta (także po przekierowaniu); Obsidian bierze adres .dmg z API
//      wydań GitHub, Tailscale ma stały adres na serwerze pobrań producenta;
//   2. pobranie do pliku `.part` w katalogu roboczym, z procentem;
//   3. .dmg: `hdiutil attach -nobrowse -readonly` do własnego punktu montowania, odczyt Team ID (`codesign -dv`),
//      `codesign --verify --deep --strict` z wymaganiem Team ID producenta (aplikacja w obrazie podstawiona jako
//      dowiązanie symboliczne odpada przed podpisem i kopią), `ditto` do /Applications (albo do
//      ~/Applications, gdy /Applications nie jest zapisywalny) przez nazwę tymczasową, `hdiutil detach`;
//      .pkg: `pkgutil --check-signature` z Team ID producenta, potem systemowy Instalator (hasło wpisuje człowiek).
// Paczka niepodpisana, z innym Team ID albo spoza adresów producenta nie dochodzi do kroku instalacji.
// Anulowanie przerywa pobieranie, odmontowuje obraz i usuwa plik częściowy oraz pobraną paczkę.
// Bez podnoszenia uprawnień i bez skryptów AppleScript. Polecenia idą przez `AppInstallRunner`, sieć przez
// `AppInstallDownloader` (oba w testach atrapy). Ten plik sam nie łączy się z siecią i nie zna adresów: pobieranie
// i adresy producentów są w aplikacji (Hub/AppInstaller.swift). Do logu trafia najwyżej klasa błędu.
import Foundation

// MARK: - stany

/// Klasa błędu instalacji (jedyna informacja o błędzie, jaka wychodzi poza automat).
public enum AppInstallFailure: String, Error, Equatable, Sendable, CaseIterable {
  /// Adres spoza https producenta (także przekierowanie poza listę hostów).
  case badSource
  /// API wydań bez pasującej paczki albo z nieczytelną odpowiedzią.
  case noRelease
  case network
  /// Odpowiedź HTTP inna niż 200 albo paczka ponad limit rozmiaru.
  case badResponse
  case mountFailed
  /// W obrazie nie ma oczekiwanej aplikacji.
  case appMissing
  case unsigned
  case wrongTeam
  /// Podpis jest, ale nie przechodzi pełnej weryfikacji.
  case badSignature
  case copyFailed
  case installerFailed
}

/// Co znaczy „done”: aplikacja skopiowana pod ścieżkę albo paczka oddana systemowemu Instalatorowi.
public enum AppInstallOutcome: Equatable, Sendable {
  case installed(String)
  case handedToInstaller
}

public enum AppInstallState: Equatable, Sendable {
  case idle
  case downloading(percent: Int)
  case verifying
  case installing
  case done(AppInstallOutcome)
  case failed(AppInstallFailure)
  /// „Cancel” przyjęte: trwa sprzątanie (odmontowanie obrazu, usunięcie plików), potem idle.
  case cancelling

  /// Trwa praca (pokazujemy pasek i „Cancel”).
  public var isActive: Bool {
    switch self {
    case .downloading, .verifying, .installing, .cancelling: return true
    default: return false
    }
  }
}

public enum AppInstallEvent: Equatable, Sendable {
  case start
  case progress(Int)
  case downloaded
  case verified
  case installed(AppInstallOutcome)
  case fail(AppInstallFailure)
  case cancel
  /// Sprzątanie po anulowaniu skończone.
  case cancelled
  case reset
}

/// Czyste przejścia automatu. `nil` = zdarzenie nie pasuje do stanu (ignorowane).
public enum AppInstallMachine {
  public static func next(_ s: AppInstallState, _ e: AppInstallEvent) -> AppInstallState? {
    switch (s, e) {
    case (.idle, .start), (.failed, .start): return .downloading(percent: 0)
    case (.downloading(let p), .progress(let n)): return .downloading(percent: max(p, min(100, max(0, n))))
    case (.downloading, .downloaded): return .verifying
    case (.verifying, .verified): return .installing
    case (.installing, .installed(let o)): return .done(o)
    case (.idle, .fail(let c)), (.downloading, .fail(let c)), (.verifying, .fail(let c)), (.installing, .fail(let c)):
      return .failed(c)
    case (.downloading, .cancel), (.verifying, .cancel), (.installing, .cancel): return .cancelling
    case (.cancelling, .cancelled): return .idle
    case (.done, .reset), (.failed, .reset): return .idle
    default: return nil
    }
  }
}

// MARK: - producenci

public enum AppInstallKind: Equatable, Sendable {
  case dmg
  case pkg
}

public struct AppInstallProduct: Equatable, Sendable {
  public var kind: AppInstallKind
  /// Nazwa paczki w katalogu roboczym i nazwa aplikacji (`<appName>.app`).
  public var appName: String
  /// Team ID producenta: podpis aplikacji (.dmg) albo podpis instalatora (.pkg) musi go mieć.
  public var teamID: String
  /// Hosty, z których wolno pobrać (adres początkowy i każde przekierowanie).
  public var hosts: Set<String>
  /// Początek ścieżki adresu początkowego.
  public var pathPrefix: String
  /// Stały adres paczki albo nil, gdy adres bierzemy z `releaseAPI`.
  public var fixedURL: URL?
  public var releaseAPI: URL?

  public init(kind: AppInstallKind, appName: String, teamID: String, hosts: Set<String>, pathPrefix: String,
              fixedURL: URL?, releaseAPI: URL?) {
    self.kind = kind
    self.appName = appName
    self.teamID = teamID
    self.hosts = hosts
    self.pathPrefix = pathPrefix
    self.fixedURL = fixedURL
    self.releaseAPI = releaseAPI
  }

  /// Team ID odczytany z podpisu zainstalowanej aplikacji: `codesign -dv --verbose=4 /Applications/Obsidian.app`
  /// → „Authority=Developer ID Application: Dynalist Inc. (6JSW4SJWN9)”, „TeamIdentifier=6JSW4SJWN9”.
  public static let obsidianTeamID = "6JSW4SJWN9"
  /// Team ID odczytany z podpisu zainstalowanej aplikacji (wariant samodzielny, io.tailscale.ipn.macsys):
  /// `codesign -dv --verbose=4 /Applications/Tailscale.app` → „Authority=Developer ID Application: Tailscale Inc.
  /// (W5364U7YZB)”, „TeamIdentifier=W5364U7YZB”. Paczka .pkg jest podpisana certyfikatem Developer ID Installer
  /// tego samego zespołu.
  public static let tailscaleTeamID = "W5364U7YZB"

  /// Obraz .dmg z wydań obsidianmd/obsidian-releases; GitHub przekierowuje plik na swój serwer plików.
  /// Adres API wydań dokłada aplikacja (`releaseAPI`).
  public static let obsidian = AppInstallProduct(
    kind: .dmg, appName: "Obsidian", teamID: obsidianTeamID,
    hosts: ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"],
    pathPrefix: "/obsidianmd/obsidian-releases/releases/download/",
    fixedURL: nil, releaseAPI: nil)

  /// Samodzielny .pkg z serwera pobrań Tailscale (katalog stable). Stały adres dokłada aplikacja (`fixedURL`).
  public static let tailscale = AppInstallProduct(
    kind: .pkg, appName: "Tailscale", teamID: tailscaleTeamID,
    hosts: ["pkgs.tailscale.com"],
    pathPrefix: "/stable/",
    fixedURL: nil, releaseAPI: nil)

  public var packageFileName: String { appName + (kind == .dmg ? ".dmg" : ".pkg") }
}

// MARK: - adresy

public enum AppInstallSource {
  /// Adres początkowy: https, host producenta, ścieżka producenta, bez danych logowania i bez nietypowego portu.
  public static func isAllowed(_ url: URL, for p: AppInstallProduct) -> Bool {
    guard isAllowedHop(url, for: p) else { return false }
    return url.path.hasPrefix(p.pathPrefix) && !url.path.contains("/../")
  }

  /// Przekierowanie: https i host z listy producenta.
  public static func isAllowedHop(_ url: URL, for p: AppInstallProduct) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), p.hosts.contains(host) else { return false }
    return url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
  }

  /// Adres .dmg z odpowiedzi `releases/latest`: plik `<appName>-<wersja>.dmg`, a gdy go nie ma, pierwszy .dmg.
  /// Wynik musi przejść `isAllowed`.
  public static func dmgURL(releaseJSON: Data, for p: AppInstallProduct) -> URL? {
    struct Asset: Decodable {
      let name: String
      let browser_download_url: String
    }
    struct Release: Decodable { let assets: [Asset] }
    guard let r = try? JSONDecoder().decode(Release.self, from: releaseJSON) else { return nil }
    let dmgs = r.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
    let plain = dmgs.first { a in
      guard a.name.hasPrefix(p.appName + "-") else { return false }
      let ver = a.name.dropFirst(p.appName.count + 1).dropLast(4)
      return !ver.isEmpty && ver.allSatisfy { $0.isNumber || $0 == "." }
    }
    guard let pick = plain ?? dmgs.first, let url = URL(string: pick.browser_download_url), isAllowed(url, for: p) else {
      return nil
    }
    return url
  }
}

// MARK: - plan poleceń

/// Uruchamia polecenie; `out` = stdout i stderr razem. `nil` = nie dało się uruchomić albo minął limit.
public protocol AppInstallRunner: Sendable {
  func run(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, out: String)?
}

/// Dokładne polecenia instalacji (stałe ścieżki narzędzi systemu).
public enum AppInstallPlan {
  public static let hdiutil = "/usr/bin/hdiutil"
  public static let codesign = "/usr/bin/codesign"
  public static let ditto = "/usr/bin/ditto"
  public static let pkgutil = "/usr/sbin/pkgutil"

  public static func attach(image: String, mount: String) -> [String] {
    ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, image]
  }
  /// Zwykły katalog (bez podążania za dowiązaniem symbolicznym na końcu ścieżki).
  public static func isPlainDirectory(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory
  }

  public static func detach(mount: String, force: Bool) -> [String] {
    force ? ["detach", mount, "-force"] : ["detach", mount]
  }
  public static func readSignature(app: String) -> [String] { ["-dv", "--verbose=4", app] }
  public static func verify(app: String, teamID: String) -> [String] {
    ["--verify", "--deep", "--strict", "-R", "=anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\"", app]
  }
  public static func copy(app: String, to dest: String) -> [String] { ["--noqtn", app, dest] }
  public static func checkPackage(_ pkg: String) -> [String] { ["--check-signature", pkg] }

  /// Cel kopiowania: /Applications, gdy da się tam pisać, w przeciwnym razie ~/Applications.
  public static func targetDirectory(system: URL, user: URL, isWritable: (URL) -> Bool) -> URL {
    isWritable(system) ? system : user
  }

  /// Team ID z wyjścia `codesign -dv --verbose=4`; nil = brak podpisu albo podpis bez zespołu.
  public static func teamID(codesignOutput out: String) -> String? {
    for line in out.split(whereSeparator: \.isNewline) where line.hasPrefix("TeamIdentifier=") {
      let v = line.dropFirst("TeamIdentifier=".count).trimmingCharacters(in: .whitespaces)
      return isTeamID(v) ? v : nil
    }
    return nil
  }

  /// Team ID z wyjścia `pkgutil --check-signature`: pierwszy certyfikat łańcucha musi być „Developer ID Installer”
  /// podpisany przez Apple; nil = brak podpisu albo inny rodzaj certyfikatu.
  public static func packageTeamID(pkgutilOutput out: String) -> String? {
    let lines = out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard lines.contains(where: { $0.hasPrefix("Status: signed by a developer certificate issued by Apple") }),
          let leaf = lines.first(where: { $0.hasPrefix("1. ") }) else { return nil }
    let name = leaf.dropFirst(3)
    guard name.hasPrefix("Developer ID Installer: "), name.hasSuffix(")"), let open = name.lastIndex(of: "(") else {
      return nil
    }
    let v = String(name[name.index(after: open)..<name.index(before: name.endIndex)])
    return isTeamID(v) ? v : nil
  }

  static func isTeamID(_ s: String) -> Bool {
    s.count == 10 && s.allSatisfy { ($0.isUppercase || $0.isNumber) && $0.isASCII }
  }
}

// MARK: - przebieg

/// Sieć instalatora. `allowHop` sprawdza adres początkowy, każde przekierowanie i adres odpowiedzi; adres odrzucony
/// = `.badSource` bez pobierania z niego. Pobranie tylko z kodem 200 i do `maxBytes`.
public protocol AppInstallDownloader: AnyObject, Sendable {
  /// Pobiera `url` do pliku `file` (tworzy go), procent 0–99 w trakcie. nil = komplet w pliku.
  func download(_ url: URL, to file: URL, maxBytes: Int64, allowHop: @escaping @Sendable (URL) -> Bool,
                progress: @escaping @Sendable (Int) -> Void) async -> AppInstallFailure?
  /// Mała odpowiedź w pamięci (API wydań).
  func data(_ url: URL, maxBytes: Int64) async -> Result<Data, AppInstallFailure>
  /// Przerywa trwające pobieranie (wynik: błąd, plik częściowy sprząta `AppInstallJob`).
  func cancel()
}

/// Jedna instalacja jednego produktu. `run` wołać raz; `cancel` z dowolnego wątku.
public final class AppInstallJob: @unchecked Sendable {
  /// Górna granica rozmiaru paczki.
  public static let maxBytes: Int64 = 1 << 30
  public static let maxReleaseBytes: Int64 = 4 << 20
  static let timeouts: (attach: TimeInterval, sign: TimeInterval, copy: TimeInterval, detach: TimeInterval) = (300, 300, 600, 60)

  public let product: AppInstallProduct
  let runner: AppInstallRunner
  let downloader: AppInstallDownloader
  let workDir: URL
  let systemApps: URL
  let userApps: URL
  let isWritable: @Sendable (URL) -> Bool
  let openPackage: @Sendable (URL) -> Bool
  let onState: @Sendable (AppInstallState) -> Void

  private let lock = NSLock()
  private var _state: AppInstallState = .idle
  private var cancelled = false
  private var mounted: String?

  public init(product: AppInstallProduct, runner: AppInstallRunner, downloader: AppInstallDownloader,
              workDir: URL, systemApps: URL = URL(fileURLWithPath: "/Applications"),
              userApps: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
              isWritable: @escaping @Sendable (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) },
              openPackage: @escaping @Sendable (URL) -> Bool,
              onState: @escaping @Sendable (AppInstallState) -> Void = { _ in }) {
    self.product = product
    self.runner = runner
    self.downloader = downloader
    self.workDir = workDir
    self.systemApps = systemApps
    self.userApps = userApps
    self.isWritable = isWritable
    self.openPackage = openPackage
    self.onState = onState
  }

  public var state: AppInstallState { lock.withLock { _state } }
  public var partialFile: URL { workDir.appendingPathComponent(product.packageFileName + ".part") }
  public var packageFile: URL { workDir.appendingPathComponent(product.packageFileName) }
  public var mountPoint: URL { workDir.appendingPathComponent("mnt") }

  @discardableResult
  private func apply(_ e: AppInstallEvent) -> Bool {
    let s: AppInstallState? = lock.withLock {
      guard let n = AppInstallMachine.next(_state, e), n != _state else { return nil }
      _state = n
      return n
    }
    if let s { onState(s) }
    return s != nil
  }

  private var isCancelled: Bool { lock.withLock { cancelled } }

  /// Przerywa pracę: od razu stan cancelling i przerwane pobieranie; odmontowanie obrazu i usunięcie plików roboczych
  /// idą na kolejce w tle (`hdiutil detach` potrafi czekać do minuty), potem stan wraca do idle, ale dopiero po
  /// końcu `run` i jego sprzątaniu (obraz zamontowany w trakcie anulowania też zostaje odmontowany). Wołający (wątek
  /// główny) nie czeka. Poza pracą (idle, done, failed) i przy trwającym anulowaniu nic nie robi: paczki oddanej
  /// Instalatorowi nie ruszamy.
  public func cancel() {
    let go: Bool = lock.withLock {
      guard _state.isActive, !cancelled else { return false }
      cancelled = true
      return true
    }
    guard go else { return }
    apply(.cancel)
    downloader.cancel()
    cleanupQueue.async { [self] in
      cleanUp()
      // Wątek pracy mógł zamontować obraz już po tym sprzątaniu: idle dopiero po jego końcu i drugim sprzątaniu.
      working.wait()
      cleanUp()
      apply(.cancelled)
    }
  }

  /// Trwa `run` (od startu do zwrotu stanu).
  private let working = DispatchGroup()

  private let cleanupQueue = DispatchQueue(label: "moduleONE.app-install.cleanup", qos: .utility)

  /// Przechodzi całą instalację i zwraca stan końcowy. `source` nadpisuje adres producenta (wtedy też musi przejść
  /// kontrolę adresu).
  @discardableResult
  public func run(source: URL? = nil) async -> AppInstallState {
    working.enter()
    defer { working.leave() }
    guard apply(.start) else { return state }
    let url: URL
    switch await resolve(source) {
    case .success(let u): url = u
    case .failure(let c): return finish(c)
    }
    if isCancelled { return state }
    if let c = await fetch(url) { return finish(c) }
    if isCancelled { cleanUp(); return state }
    apply(.downloaded)
    switch product.kind {
    case .dmg: return installImage()
    case .pkg: return installPackage()
    }
  }

  private func finish(_ c: AppInstallFailure) -> AppInstallState {
    cleanUp()
    if !isCancelled { apply(.fail(c)) }
    return state
  }

  // MARK: adres

  private func resolve(_ source: URL?) async -> Result<URL, AppInstallFailure> {
    if let source { return AppInstallSource.isAllowed(source, for: product) ? .success(source) : .failure(.badSource) }
    if let u = product.fixedURL { return AppInstallSource.isAllowed(u, for: product) ? .success(u) : .failure(.badSource) }
    guard let api = product.releaseAPI, api.scheme?.lowercased() == "https" else { return .failure(.badSource) }
    switch await downloader.data(api, maxBytes: Self.maxReleaseBytes) {
    case .failure(let c): return .failure(c)
    case .success(let data):
      guard let u = AppInstallSource.dmgURL(releaseJSON: data, for: product) else { return .failure(.noRelease) }
      return .success(u)
    }
  }

  // MARK: pobieranie

  private func fetch(_ url: URL) async -> AppInstallFailure? {
    let fm = FileManager.default
    try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
    try? fm.removeItem(at: partialFile)
    try? fm.removeItem(at: packageFile)
    let p = product
    let result = await downloader.download(
      url, to: partialFile, maxBytes: Self.maxBytes,
      allowHop: { AppInstallSource.isAllowedHop($0, for: p) },
      progress: { [weak self] n in self?.apply(.progress(min(99, n))) })
    if result != nil || isCancelled {
      try? fm.removeItem(at: partialFile)
      return result ?? .network
    }
    do {
      try fm.moveItem(at: partialFile, to: packageFile)
    } catch {
      try? fm.removeItem(at: partialFile)
      return .copyFailed
    }
    apply(.progress(100))
    return nil
  }

  // MARK: .dmg

  private func installImage() -> AppInstallState {
    let mount = mountPoint.path
    try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
    guard let a = runner.run(AppInstallPlan.hdiutil, AppInstallPlan.attach(image: packageFile.path, mount: mount),
                             timeout: Self.timeouts.attach), a.status == 0 else { return finish(.mountFailed) }
    lock.withLock { mounted = mount }
    if isCancelled { cleanUp(); return state }
    let app = mountPoint.appendingPathComponent(product.appName + ".app").path
    guard FileManager.default.fileExists(atPath: app) else { return finish(.appMissing) }
    // Aplikacja w obrazie musi być katalogiem, nie dowiązaniem (podpis i kopia szłyby za nim poza obraz).
    guard AppInstallPlan.isPlainDirectory(app) else { return finish(.appMissing) }
    let sig = runner.run(AppInstallPlan.codesign, AppInstallPlan.readSignature(app: app), timeout: Self.timeouts.sign)
    guard let sig, sig.status == 0, let team = AppInstallPlan.teamID(codesignOutput: sig.out) else {
      return finish(.unsigned)
    }
    guard team == product.teamID else { return finish(.wrongTeam) }
    guard let v = runner.run(AppInstallPlan.codesign, AppInstallPlan.verify(app: app, teamID: product.teamID),
                             timeout: Self.timeouts.sign), v.status == 0 else { return finish(.badSignature) }
    if isCancelled { cleanUp(); return state }
    apply(.verified)
    let dir = AppInstallPlan.targetDirectory(system: systemApps, user: userApps, isWritable: isWritable)
    let fm = FileManager.default
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent(product.appName + ".app")
    let staging = dir.appendingPathComponent(".\(product.appName).app.part-\(UUID().uuidString.prefix(8))")
    guard let c = runner.run(AppInstallPlan.ditto, AppInstallPlan.copy(app: app, to: staging.path), timeout: Self.timeouts.copy),
          c.status == 0, fm.fileExists(atPath: staging.path), !isCancelled else {
      try? fm.removeItem(at: staging)
      if isCancelled { cleanUp(); return state }
      return finish(.copyFailed)
    }
    do {
      if fm.fileExists(atPath: dest.path) {
        _ = try fm.replaceItemAt(dest, withItemAt: staging)
      } else {
        try fm.moveItem(at: staging, to: dest)
      }
    } catch {
      try? fm.removeItem(at: staging)
      return finish(.copyFailed)
    }
    cleanUp()
    apply(.installed(.installed(dest.path)))
    return state
  }

  // MARK: .pkg

  private func installPackage() -> AppInstallState {
    let pkg = packageFile.path
    let r = runner.run(AppInstallPlan.pkgutil, AppInstallPlan.checkPackage(pkg), timeout: Self.timeouts.sign)
    guard let r, r.status == 0, let team = AppInstallPlan.packageTeamID(pkgutilOutput: r.out) else { return finish(.unsigned) }
    guard team == product.teamID else { return finish(.wrongTeam) }
    if isCancelled { cleanUp(); return state }
    apply(.verified)
    // Paczka zostaje w katalogu roboczym: czyta ją Instalator. Katalog sprząta wywołujący po wykryciu instalacji.
    guard openPackage(packageFile) else { return finish(.installerFailed) }
    apply(.installed(.handedToInstaller))
    return state
  }

  // MARK: sprzątanie

  /// Jedno sprzątanie naraz: sprzątanie po „Cancel” (kolejka w tle) czeka, aż sprzątanie z wątku pracy skończy
  /// odmontowanie, więc idle nigdy nie wyprzedza `hdiutil detach`.
  private let cleanupLock = NSLock()

  /// Odmontowuje obraz (gdy zamontowany) i usuwa plik częściowy oraz pobraną paczkę. Nie jest wołane po oddaniu
  /// paczki .pkg Instalatorowi.
  private func cleanUp() {
    cleanupLock.withLock { cleanUpLocked() }
  }

  private func cleanUpLocked() {
    let m: String? = lock.withLock {
      let m = mounted
      mounted = nil
      return m
    }
    if let m {
      let r = runner.run(AppInstallPlan.hdiutil, AppInstallPlan.detach(mount: m, force: false), timeout: Self.timeouts.detach)
      if r?.status != 0 {
        _ = runner.run(AppInstallPlan.hdiutil, AppInstallPlan.detach(mount: m, force: true), timeout: Self.timeouts.detach)
      }
    }
    let fm = FileManager.default
    try? fm.removeItem(at: partialFile)
    try? fm.removeItem(at: packageFile)
    if m != nil { try? fm.removeItem(at: mountPoint) }
  }
}
