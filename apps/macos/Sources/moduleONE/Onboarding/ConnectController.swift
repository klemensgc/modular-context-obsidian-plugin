// Krok „Connect your agents” okna Set Up: wykonawca efektów automatu `ConnectFlow` (MOCore):
//   · podgląd / zapis / cofnięcie hooków przez CLI usługi (`HooksMonitor.shared.cli`), z flagą `--codex` z wiersza
//     Codexa — ta sama w podglądzie i zapisie; po zapisie `HooksMonitor.recheck()`, a `DesktopWiring` włącza widget
//     na werdykt,
//   · co 2 s `GET /api/health` (Claude Code, usługa, licznik zdarzeń hooków → „That dot is your agent.”) i
//     `GET /api/agents?monitor=1` (żywe sesje widoku usługi → „N sessions are showing at the notch”),
//   · „Start a session” / „Install Claude Code”: plik `.command` w katalogu aplikacji + `open -a Terminal` (jak
//     `SetupController`: bez zgody Automatyzacji); nieudane otwarcie = polecenie do skopiowania,
//   · „Take the tour · 1 min” → `GuideBridge.showGuide`,
//   · polecenie `modularos` i notka dla Claude: `dockd agent-link` tym samym CLI usługi (podgląd razem z podglądem
//     hooków, zapis po hookach, Undo przed hookami); po udanym zapisie z kliknięcia znacznik gestu
//     `AgentSwitch.installedByGesture`, Undo zdejmuje go od razu. `showAgentLink()` otwiera sam podgląd polecenia
//     i notki z Undo (wiersz „Set up…”, `modularos show connect`); okno pokazuje wołający. Wynik zapisu, który wraca
//     po zwolnieniu kontrolera (okno zamknięte w trakcie), nie przepada: znacznik gestu stawia `finishOrphanedLink`.
// Źródła spoza okna (`Sources`) są wstrzykiwane: uprząż podmienia CLI hooków, odczyty usługi, wykrycie Codexa
// i Terminal na atrapy w katalogu tymczasowym. Log tylko klasami.
import AppKit
import MOCore
import SwiftUI

/// Codex na Macu: `~/.codex` od razu, `codex` w PATH powłoki logowania w tle (raz na proces).
enum CodexPresence {
  private static var pathHit: Bool?

  static var codexDir: Bool {
    var dir: ObjCBool = false
    let p = (NSHomeDirectory() as NSString).appendingPathComponent(".codex")
    return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
  }

  /// Wynik na wątku głównym.
  static func detect(_ done: @escaping (Bool) -> Void) {
    if codexDir { done(true); return }
    if let hit = pathHit { done(hit); return }
    DispatchQueue.global(qos: .utility).async {
      let path = LoginShellEnv.current().env["PATH"]
      let hit = CodexChoice.onPath(path) { FileManager.default.isExecutableFile(atPath: $0) }
      DispatchQueue.main.async {
        pathHit = hit
        done(hit)
      }
    }
  }
}

final class ConnectController: ObservableObject {
  @Published private(set) var screen: ConnectScreen
  private(set) var flow: ConnectFlow
  var closeWindow: (() -> Void)?
  /// „Continue” po podłączeniu — okno Set Up przechodzi do następnego kroku.
  var goNext: (() -> Void)?
  /// „Next: set up with Claude” — krok 3 okna „Get started” (jedyna droga startu pierwszego agenta z onboardingu).
  var meetGuide: (() -> Void)?
  /// „Back to Start modularOS” (Connect otwarty przed krokiem 1): lista „Get started” w tym samym oknie.
  var showList: (() -> Void)?
  var port: () -> Int = { AppConfig.paths.port }
  private let storage: FlagStorage
  private var timer: Timer?
  private var started = false

  /// Źródła spoza okna. Domyślnie te same wywołania co w aplikacji.
  struct Sources {
    /// CLI hooków usługi (nil = brak nadzorcy). Wywołanie blokuje — tylko poza wątkiem głównym.
    var cli: () -> ((HooksCall) -> Result<HooksDocument, DaemonCLIFailure>)? = {
      HooksMonitor.shared.cli.map { c in { call in c.hooks(call).map(\.document) } }
    }
    var recheck: () -> Void = { HooksMonitor.shared.recheck() }
    /// CLI `dockd agent-link` tej samej usługi (nil = brak nadzorcy). Blokuje — tylko poza wątkiem głównym.
    var linkCli: () -> ((AgentLinkCall) -> Result<HooksDocument, DaemonCLIFailure>)? = {
      HooksMonitor.shared.cli.map { c in { call in c.agentLink(call) } }
    }
    var get: (Int, String, @escaping (LocalHTTPResult) -> Void) -> Void = { port, path, done in
      LocalHTTP.shared.get(port: port, path: path, timeoutMs: 2000, completion: done)
    }
    var codexDir: () -> Bool = { CodexPresence.codexDir }
    var detectCodex: (@escaping (Bool) -> Void) -> Void = { CodexPresence.detect($0) }
    /// Plik `.command` (treść) otwarty w Terminalu; wynik: czy Terminal się otworzył (na wątku głównym).
    var terminal: (String, String, @escaping (Bool) -> Void) -> Void = ConnectController.openTerminal
    var showTour: () -> Void = { GuideBridge.showGuide?() }
    var copy: (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
  }
  static var sources = Sources()

  init(hasNotch: Bool, storage: FlagStorage = UserDefaults.standard) {
    self.storage = storage
    let dir = Self.sources.codexDir()
    flow = ConnectFlow(hasNotch: hasNotch, codexFound: dir,
                       codexChoice: storage.object(forKey: ConnectKeys.codexSelected) as? Bool)
    screen = ConnectScreen.make(flow)
  }

  func start() {
    guard !started else { return }
    started = true
    log("connect.start codex=\(flow.codexFound ? 1 : 0)")
    send(.start)
    Self.sources.detectCodex { [weak self] found in self?.send(.codexDetected(found)) }
    poll()
    let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func stop() {
    guard started else { return }
    started = false
    timer?.invalidate()
    timer = nil
  }

  func perform(_ e: ConnectEvent) { send(e) }

  /// Sam podgląd polecenia i notki z Undo (wiersz „Set up…” w Settings › Agents, `modularos show connect`). Niczego
  /// nie zapisuje: zapis dopiero po kliknięciu „Set up”. Okno z krokiem Connect otwiera wołający.
  func showAgentLink() {
    sendLink(.show(gesture: AgentSwitch(storage: storage).installedByGesture))
    if !started { start() }
  }

  func copy(_ text: String) { Self.sources.copy(text) }

  private func send(_ e: ConnectEvent) {
    let fx = flow.handle(e)
    let s = ConnectScreen.make(flow)
    if s != screen { screen = s }
    run(fx)
  }

  private func sendLink(_ e: AgentLinkEvent) {
    let fx = flow.handle(link: e)
    let s = ConnectScreen.make(flow)
    if s != screen { screen = s }
    run(fx)
  }

  // MARK: odczyty

  private func poll() {
    Self.sources.get(port(), "/api/health") { [weak self] r in
      var health: APIHealth?
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody { health = try? APIHealth.decode(body) }
      DispatchQueue.main.async {
        guard let self, self.started else { return }
        self.send(.daemon(running: health != nil))
        let c = OnboardingClaude.from(health: health)
        if c != .unknown || health == nil { self.send(.claude(c)) }
        if let n = health?.hooks?.observed { self.send(.hookEvents(n)) }
        // Usługa z `sessions.cliOnly` mówi wprost, ile sesji działa sprzed hooków; starsza → widok agentów.
        if let cli = health?.sessionsCliOnly { self.send(.sessions(cli)) } else if health != nil { self.pollAgents() }
      }
    }
  }

  private func pollAgents() {
    Self.sources.get(port(), OnboardingSessions.path) { [weak self] r in
      var n: Int?
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody {
        n = OnboardingSessions.sessions(fromAgents: body).count
      }
      DispatchQueue.main.async {
        guard let self, self.started, let n else { return }
        self.send(.sessions(n))
      }
    }
  }

  // MARK: efekty

  private func run(_ fx: [ConnectEffect]) {
    for f in fx {
      switch f {
      case let .preview(codex):
        hooks(.install(dryRun: true, expect: nil, codex: codex)) { .previewOutput($0) }
        link(.install(dryRun: true, expect: nil)) { .previewOutput($0) }
      case .linkPreview: link(.install(dryRun: true, expect: nil)) { .previewOutput($0) }
      case let .linkInstall(expect): link(.install(dryRun: false, expect: expect)) { .installOutput($0) }
      case .linkUninstallPreview: link(.uninstall(dryRun: true, expect: nil)) { .undoPreviewOutput($0) }
      case let .linkUninstall(expect): link(.uninstall(dryRun: false, expect: expect)) { .undoOutput($0) }
      case let .setLinkedByGesture(on):
        log("connect.gesture \(on ? 1 : 0)")
        AgentSwitch(storage: storage).installedByGesture = on
      case let .install(expect, codex):
        hooks(.install(dryRun: false, expect: expect, codex: codex)) { .installOutput($0) }
      case .uninstallPreview: hooks(.uninstall(dryRun: true, expect: nil)) { .undoPreviewOutput($0) }
      case let .uninstall(expect): hooks(.uninstall(dryRun: false, expect: expect)) { .undoOutput($0) }
      case let .setHooksSkipped(b): Flags(storage: storage).hooksSkipped = b
      case let .saveCodex(b): CodexChoice.save(b, storage: storage)
      case let .openTerminal(file, line):
        log("connect.terminal")
        Self.sources.terminal(file, line) { [weak self] ok in
          log("connect.terminal \(ok ? "ok" : "błąd")")
          self?.send(.terminal(opened: ok, line: line))
        }
      case .markConnectDone: FirstRun.markConnectDone(storage: storage)
      case .recheckHooks: Self.sources.recheck()
      case .close: closeWindow?()
      case .showTour: DispatchQueue.main.async { Self.sources.showTour() }
      case .openSetup: AppActions.shared.openSetup?(.permissions)
      case .showList: showList?()
      case .next: goNext?()
      case .meetGuide: meetGuide?()
      }
    }
  }

  private func hooks(_ call: HooksCall, _ wrap: @escaping (Result<HooksDocument, DaemonCLIFailure>) -> ConnectEvent) {
    log("connect.hooks \(OnboardingController.callClass(call))")
    guard let cli = Self.sources.cli() else {
      send(wrap(.failure(.launchFailed("no-supervisor"))))
      return
    }
    // Zapis Codexa (`install --codex`) zapamiętuje wybór, żeby `hooks status` przy starcie szło z tą samą flagą.
    if case let .install(false, _, codex) = call { CodexChoice.save(codex, storage: storage) }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let r = cli(call)
      DispatchQueue.main.async {
        guard let self else { return }
        if case let .success(d) = r { log("connect.hooks result=\(d.result.rawValue)") }
        self.send(wrap(r))
        if OnboardingController.writes(call) { Self.sources.recheck() }
      }
    }
  }

  private func link(_ call: AgentLinkCall, _ wrap: @escaping (Result<HooksDocument, DaemonCLIFailure>) -> AgentLinkEvent) {
    log("connect.\(call.logClass)")
    guard let cli = Self.sources.linkCli() else {
      sendLink(wrap(.failure(.launchFailed("no-supervisor"))))
      return
    }
    let storage = self.storage
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let r = cli(call)
      DispatchQueue.main.async {
        if case let .success(d) = r { log("connect.\(call.logClass) result=\(d.result.rawValue)") }
        guard let self else { Self.finishOrphanedLink(call, r, storage: storage); return }
        self.sendLink(wrap(r))
      }
    }
  }

  /// Wynik zapisu agent-link po zwolnieniu kontrolera (okno zamknięte przed końcem drugiego zapisu). Zapis zlecił
  /// wyłącznie automat po kliknięciu (Connect, Try again, Set up), więc udany zapis stawia znacznik gestu tak jak
  /// `ConnectFlow.handle(link: .installOutput)`; podgląd, porażka i Undo niczego nie zmieniają.
  static func finishOrphanedLink(_ call: AgentLinkCall, _ r: Result<HooksDocument, DaemonCLIFailure>, storage: FlagStorage) {
    guard case .install(dryRun: false, _) = call, case let .success(d) = r, d.result == .installed || d.result == .unchanged else { return }
    log("connect.gesture 1 orphan")
    AgentSwitch(storage: storage).installedByGesture = true
  }

  /// Plik `.command` w katalogu aplikacji i `open -a Terminal` (bez zgody Automatyzacji).
  static func openTerminal(file content: String, line: String, done: @escaping (Bool) -> Void) {
    let fm = FileManager.default
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    let dir = base.appendingPathComponent("com.receptionos.moduleone/connect", isDirectory: true)
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let name = line == FirstSession.installLine ? "install-claude.command" : "first-session.command"
      let url = dir.appendingPathComponent(name)
      try Data(content.utf8).write(to: url, options: .atomic)
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = ["-a", "Terminal", url.path]
      p.terminationHandler = { proc in
        let ok = proc.terminationStatus == 0
        DispatchQueue.main.async { done(ok) }
      }
      try p.run()
    } catch {
      done(false)
    }
  }
}
