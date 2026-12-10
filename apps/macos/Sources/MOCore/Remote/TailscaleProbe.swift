// „Detect” w Settings › Remote access (WP-REMOTE PLAN §11 wiersz 3): proponuje adres strony z prywatnej sieci.
// Woła WYŁĄCZNIE `tailscale status --json` (tylko odczyt; nigdy `serve`, `funnel`, `up`, `set`, `cert`) z binarki
// aplikacji Tailscale albo `tailscale` z PATH powłoki logowania, z limitem 3 s, i zwraca
// `https://<Self.DNSName bez końcowej kropki>`. Uruchamianie procesu za protokołem `TailscaleRunner` — w testach atrapa.
// Binarka aplikacji przechodzi w tryb wiersza poleceń dopiero z `TAILSCALE_BE_CLI=1` w środowisku (bez tego, uruchomiona
// z aplikacji ze stdin = /dev/null, kończy się od razu bez JSON-a) — probe dokłada tę zmienną, resztę zostawia.
// Wynik nigdy nie trafia do logu w treści (tylko klasa).
// Odczyt wejścia Multiplayera (`serve status --json`, też tylko odczyt) woła wyłącznie strażnik wejścia
// (`MultiplayerServeGuard`); tutaj stoją czyste parsery jego wyniku (`entrance(fromServeStatusJSON:)`).
import Foundation

public protocol TailscaleRunner: Sendable {
  /// Uruchamia `path` z `args` w środowisku `env`; nil = nie dało się uruchomić albo minął limit. `out` = stdout.
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)?
}

/// Jak Tailscale jest na tym Macu: `tailscale` w PATH powłoki logowania, sama aplikacja albo wcale.
public enum TailscaleInstall: Equatable, Sendable {
  case cli
  case app
  case none
}

/// Stan Tailscale dla listy „Get started”: programu nie ma, jest zainstalowany (nie działa albo czeka na zgodę w System
/// Settings), czeka na logowanie w przeglądarce, połączony. Liczony z tego samego `status --json` co `detect()`.
public enum TailscaleState: String, Equatable, Sendable {
  case none, installed, needsLogin, connected
}

public enum TailscaleProbeResult: Equatable, Sendable {
  case found(String)
  case noBinary
  case failed
  case badOutput
}

public struct TailscaleProbe: Sendable {
  public static let appBinary = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  /// Aplikacja przeniesiona do katalogu domowego (konto bez praw administratora).
  public static func userAppBinary(home: String) -> String { home + "/Applications/Tailscale.app/Contents/MacOS/Tailscale" }
  /// Jedyne argumenty, z jakimi probe kiedykolwiek woła tailscale.
  public static let args = ["status", "--json"]
  public static let timeout: TimeInterval = 3

  let runner: TailscaleRunner
  let isExecutable: @Sendable (String) -> Bool
  let pathEnv: String?
  let baseEnv: [String: String]
  let home: String

  public init(runner: TailscaleRunner, pathEnv: String?,
              baseEnv: [String: String] = ProcessInfo.processInfo.environment,
              home: String = NSHomeDirectory(),
              isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) {
    self.runner = runner
    self.pathEnv = pathEnv
    self.baseEnv = baseEnv
    self.home = home
    self.isExecutable = isExecutable
  }

  /// Środowisko procesu: `base` + `TAILSCALE_BE_CLI=1` (binarka aplikacji działa wtedy jak `tailscale`).
  public static func environment(base: [String: String]) -> [String: String] {
    var e = base
    e["TAILSCALE_BE_CLI"] = "1"
    return e
  }

  /// `tailscale` w PATH ma pierwszeństwo przed aplikacją (tak zachowa się wklejone polecenie).
  public static func install(pathEnv: String?,
                             isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> TailscaleInstall {
    for dir in (pathEnv ?? "").split(separator: ":") where !dir.isEmpty {
      if isExecutable(String(dir) + "/tailscale") { return .cli }
    }
    return isExecutable(appBinary) ? .app : .none
  }

  /// Początek polecenia do wklejenia w Terminal: `tailscale` albo pełna ścieżka binarki aplikacji.
  public static func commandName(_ i: TailscaleInstall) -> String {
    i == .app ? OnboardingResume.shellQuote(appBinary) : "tailscale"
  }

  /// Binarka: aplikacja Tailscale, potem `tailscale` z PATH (powłoka logowania), na końcu aplikacja w ~/Applications.
  public func binary() -> String? {
    if isExecutable(Self.appBinary) { return Self.appBinary }
    for dir in (pathEnv ?? "").split(separator: ":") where !dir.isEmpty {
      let p = String(dir) + "/tailscale"
      if isExecutable(p) { return p }
    }
    let user = Self.userAppBinary(home: home)
    return isExecutable(user) ? user : nil
  }

  /// Stan dla listy „Get started”. Blokuje do 3 s — wołać poza wątkiem głównym. Ten sam jedyny wywołany proces co
  /// `detect()` (`status --json`). Program jest, ale nie odpowiada (nie działa, czeka na zgodę) = `.installed`.
  public func state() -> TailscaleState {
    guard let bin = binary() else { return .none }
    guard let r = runner.run(path: bin, args: Self.args, env: Self.environment(base: baseEnv), timeout: Self.timeout) else {
      return .installed
    }
    // Wylogowany `status` potrafi skończyć się kodem różnym od zera, a JSON i tak niesie `BackendState`.
    return Self.state(fromStatusJSON: r.out) ?? .installed
  }

  /// `BackendState` z `status --json`: Running = połączony, NeedsLogin i NeedsMachineAuth = czeka na logowanie, reszta
  /// (Stopped, Starting, NoState) = zainstalowany. nil = brak pola albo nie JSON.
  public static func state(fromStatusJSON d: Data) -> TailscaleState? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let s = o["BackendState"] as? String else { return nil }
    switch s {
    case "Running": return .connected
    case "NeedsLogin", "NeedsMachineAuth": return .needsLogin
    default: return .installed
    }
  }

  /// Blokuje do 3 s — wołać poza wątkiem głównym.
  public func detect() -> TailscaleProbeResult {
    guard let bin = binary() else { return .noBinary }
    guard let r = runner.run(path: bin, args: Self.args, env: Self.environment(base: baseEnv), timeout: Self.timeout), r.status == 0 else { return .failed }
    guard let origin = Self.origin(fromStatusJSON: r.out) else { return .badOutput }
    return .found(origin)
  }

  /// `Self.DNSName` („studio-mac.tail1234.ts.net.”) → „https://studio-mac.tail1234.ts.net”.
  public static func origin(fromStatusJSON d: Data) -> String? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let me = o["Self"] as? [String: Any], var name = me["DNSName"] as? String else { return nil }
    while name.hasSuffix(".") { name.removeLast() }
    guard !name.isEmpty else { return nil }
    return RemoteVault.normalizeOrigin("https://" + name)
  }
}

/// Wejście Multiplayera w konfiguracji `tailscale serve` (port 8443), odczytane bez zmieniania czegokolwiek.
public enum MPEntranceProbe: String, Equatable, Sendable {
  /// TCP 8443 podaje HTTPS, a obsługa sieciowa `<ten Mac>:8443` przekazuje `/` do `http://127.0.0.1:<port usługi>`.
  case ok
  /// Port 8443 nie jest skonfigurowany (albo tylko resztka wejścia Multiplayera pod inną nazwą Maca).
  case missing
  /// Port 8443 jest skonfigurowany, ale prowadzi gdzie indziej: strażnik go nie nadpisuje.
  case foreign
  /// Kod wyjścia inny niż 0, limit czasu albo nieczytelny JSON: strażnik niczego nie zmienia.
  case unknown
}

extension TailscaleProbe {
  /// Jedyne argumenty odczytu wejścia (tylko odczyt).
  public static let serveStatusArgs = ["serve", "status", "--json"]

  /// `Self.DNSName` bez końcowej kropki („studio-mac.tail1234.ts.net”); nil = brak albo nie JSON.
  public static func selfDNSName(fromStatusJSON d: Data) -> String? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let me = o["Self"] as? [String: Any], var name = me["DNSName"] as? String else { return nil }
    while name.hasSuffix(".") { name.removeLast() }
    return name.isEmpty ? nil : name.lowercased()
  }

  /// Wejście Multiplayera z `tailscale serve status --json` (konfiguracja tła, `--bg`). Czysta funkcja:
  ///   · brak `TCP["8443"]` i brak obsługi `*:8443` w `Web` → `.missing`;
  ///   · `TCP["8443"]` bez `HTTPS: true` (np. przekazanie TCP) → `.foreign`;
  ///   · obsługa `<selfName>:8443` (bez nazwy: jedyna obsługa `*:8443`) z `/` → `Proxy` na adres usługi → `.ok`
  ///     (przy braku `TCP["8443"]` → `.missing`, bo naprawa to to samo polecenie), z innym celem → `.foreign`;
  ///   · bez obsługi dla tego Maca: wszystkie obsługi `*:8443` Multiplayera (stara nazwa Maca) → `.missing`,
  ///     cokolwiek innego → `.foreign`;
  ///   · nie obiekt JSON → `.unknown`.
  public static func entrance(fromServeStatusJSON d: Data, selfName: String?,
                              port: Int = DOCK_MP_PORT_DEFAULT, https: Int = MultiplayerAddress.servePort) -> MPEntranceProbe {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return .unknown }
    let suffix = ":\(https)"
    let tcp = (o["TCP"] as? [String: Any])?[String(https)]
    let web = (o["Web"] as? [String: Any] ?? [:]).filter { $0.key.hasSuffix(suffix) }
    if tcp == nil && web.isEmpty { return .missing }
    if let t = tcp {
      guard let h = t as? [String: Any], (h["HTTPS"] as? Bool) == true else { return .foreign }
    }
    let ours = { (v: Any) -> Bool in
      guard let w = v as? [String: Any], let handlers = w["Handlers"] as? [String: Any],
            let root = handlers["/"] as? [String: Any], let proxy = root["Proxy"] as? String else { return false }
      return Self.isServiceProxy(proxy, port: port)
    }
    let mine: Any? = selfName.map { n in web.first { $0.key.lowercased() == n.lowercased() + suffix }?.value }
      ?? (web.count == 1 ? web.first?.value : nil)
    if let m = mine {
      guard ours(m) else { return .foreign }
      return tcp == nil ? .missing : .ok
    }
    return web.values.allSatisfy(ours) ? .missing : .foreign
  }

  /// Cel przekazania to lokalne wejście usługi (`http://127.0.0.1:<port>`, z ukośnikiem na końcu lub bez).
  static func isServiceProxy(_ proxy: String, port: Int) -> Bool {
    var p = proxy
    while p.hasSuffix("/") { p.removeLast() }
    return p == "http://127.0.0.1:\(port)"
  }
}

/// Tożsamość tego Maca w prywatnej sieci dla Multiplayera: adres wejścia i login (nil = rola „mój Mac” niemożliwa).
public struct TailscaleSelfIdentity: Equatable, Sendable {
  public var address: String
  public var login: String?
}

extension TailscaleProbe {
  /// Z tego samego `status --json` co `detect()`: `selfAddress` = `https://<Self.DNSName>:8443`, `selfLogin` =
  /// `User[String(Self.UserID)].LoginName`. Login nil, gdy `Self.Tags` jest niepuste (Mac z tagiem nie należy do
  /// człowieka), gdy wpisu użytkownika brak albo napis nie przechodzi reguły usługi. Czysta funkcja.
  public static func identity(fromStatusJSON d: Data) -> TailscaleSelfIdentity? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let me = o["Self"] as? [String: Any], let name = me["DNSName"] as? String,
          let address = MultiplayerFields.address(dnsName: name) else { return nil }
    var login: String?
    let tags = me["Tags"] as? [Any] ?? []
    if tags.isEmpty, let uid = me["UserID"] as? NSNumber,
       let users = o["User"] as? [String: Any], let u = users[uid.stringValue] as? [String: Any] {
      login = MultiplayerFields.login(u["LoginName"] as? String)
    }
    return TailscaleSelfIdentity(address: address, login: login)
  }

  /// Blokuje do 3 s — wołać poza wątkiem głównym. Ten sam jedyny wywołany proces co `detect()` (`status --json`).
  public func detectIdentity() -> TailscaleSelfIdentity? {
    guard let bin = binary(),
          let r = runner.run(path: bin, args: Self.args, env: Self.environment(base: baseEnv), timeout: Self.timeout),
          r.status == 0 else { return nil }
    return Self.identity(fromStatusJSON: r.out)
  }
}

/// Prawdziwe uruchomienie (`Process`), z limitem: po czasie `terminate()` i nil.
public struct ProcessTailscaleRunner: TailscaleRunner {
  public init() {}

  public func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return nil }
    var data = Data()
    let reader = DispatchQueue(label: "tailscale.probe.read")
    let readDone = DispatchSemaphore(value: 0)
    reader.async {
      data = out.fileHandleForReading.readDataToEndOfFile()
      readDone.signal()
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
      p.terminate()
      _ = done.wait(timeout: .now() + 1)
      return nil
    }
    _ = readDone.wait(timeout: .now() + 1)
    return (p.terminationStatus, data.count <= 4 * 1024 * 1024 ? data : Data())
  }
}
