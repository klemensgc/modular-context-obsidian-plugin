// Instalator Obsidiana (.dmg) i Tailscale (.pkg): automat stanów, wybór celu, kontrola adresu i podpisu przed instalacją,
// anulowanie. Sieć wyłącznie przez atrapę pobierania (prawdziwe pobieranie przez URLProtocol: AppTests/AppInstallerTests),
// polecenia wyłącznie przez atrapę runnera: test niczego nie pobiera, nie montuje i nie instaluje, a katalogi aplikacji
// to katalogi tymczasowe.
import Foundation
import Testing
@testable import MOCore

// MARK: - atrapy

/// Atrapa sieci: odpowiedzi według adresu, przekierowania sprawdzane przez `allowHop` jak w prawdziwym pobieraniu.
final class FakeInstallNet: AppInstallDownloader, @unchecked Sendable {
  struct Reply {
    var body = Data()
    var hops: [URL] = []
    var failure: AppInstallFailure?
    /// Wyślij ćwierć i czekaj na anulowanie (pobieranie w toku).
    var stall = false
  }
  private let lock = NSLock()
  private var replies: [String: Reply] = [:]
  private var dataReplies: [String: Data] = [:]
  private var requested: [String] = []
  private var cancelled = false
  private var waiting: CheckedContinuation<AppInstallFailure?, Never>?

  func set(_ url: URL, _ r: Reply) { lock.withLock { replies[url.absoluteString] = r } }
  func setData(_ url: URL, _ d: Data) { lock.withLock { dataReplies[url.absoluteString] = d } }
  /// Adresy, z których coś pobrano (po kontroli `allowHop`).
  var fetched: [String] { lock.withLock { requested } }

  func data(_ url: URL, maxBytes: Int64) async -> Result<Data, AppInstallFailure> {
    lock.withLock { dataReplies[url.absoluteString] }.map { .success($0) } ?? .failure(.network)
  }

  func download(_ url: URL, to file: URL, maxBytes: Int64, allowHop: @escaping @Sendable (URL) -> Bool,
                progress: @escaping @Sendable (Int) -> Void) async -> AppInstallFailure? {
    guard allowHop(url) else { return .badSource }
    guard let r = lock.withLock({ replies[url.absoluteString] }) else { return .network }
    for h in r.hops where !allowHop(h) { return .badSource }
    lock.withLock { requested.append((r.hops.last ?? url).absoluteString) }
    if let f = r.failure { return f }
    guard FileManager.default.createFile(atPath: file.path, contents: nil),
          let h = try? FileHandle(forWritingTo: file) else { return .copyFailed }
    defer { try? h.close() }
    let q = max(1, r.body.count / 4)
    if r.stall {
      try? h.write(contentsOf: r.body.prefix(q))
      progress(25)
      return await withCheckedContinuation { c in
        let now: Bool = lock.withLock {
          if cancelled { return true }
          waiting = c
          return false
        }
        if now { c.resume(returning: .network) }
      }
    }
    var i = 0
    while i < r.body.count {
      try? h.write(contentsOf: r.body[i..<min(r.body.count, i + q)])
      i += q
      progress(Int(Int64(min(i, r.body.count)) * 99 / Int64(max(1, r.body.count))))
    }
    return nil
  }

  func cancel() {
    let c: CheckedContinuation<AppInstallFailure?, Never>? = lock.withLock {
      cancelled = true
      defer { waiting = nil }
      return waiting
    }
    c?.resume(returning: .network)
  }
}

/// Atrapa narzędzi systemu: zapisuje wywołania, odpowiada według reguły testu.
final class FakeInstallRunner: AppInstallRunner, @unchecked Sendable {
  let lock = NSLock()
  var calls: [(path: String, args: [String])] = []
  let reply: @Sendable (String, [String]) -> (status: Int32, out: String)?
  init(_ reply: @escaping @Sendable (String, [String]) -> (status: Int32, out: String)?) { self.reply = reply }
  func run(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, out: String)? {
    lock.withLock { calls.append((path, args)) }
    return reply(path, args)
  }
  var tools: [String] { lock.withLock { calls.map { ($0.path as NSString).lastPathComponent + " " + ($0.args.first ?? "") } } }
  func called(_ tool: String, _ first: String) -> Bool { tools.contains("\(tool) \(first)") }
}

/// Zachowanie narzędzi przy prawidłowym obrazie: attach tworzy aplikację w punkcie montowania, ditto kopiuje.
private func goodDMGRunner(team: String = AppInstallProduct.obsidianTeamID, signed: Bool = true, verifyOK: Bool = true,
                   onSign: (@Sendable () -> Void)? = nil) -> FakeInstallRunner {
  FakeInstallRunner { path, args in
    let fm = FileManager.default
    switch (path, args.first) {
    case (AppInstallPlan.hdiutil, "attach"):
      let mount = args[args.firstIndex(of: "-mountpoint")! + 1]
      try? fm.createDirectory(atPath: mount + "/Obsidian.app/Contents", withIntermediateDirectories: true)
      return (0, "")
    case (AppInstallPlan.hdiutil, "detach"):
      return (0, "")
    case (AppInstallPlan.codesign, "-dv"):
      onSign?()
      return signed ? (0, "Identifier=md.obsidian\nTeamIdentifier=\(team)\n") : (1, "code object is not signed at all\n")
    case (AppInstallPlan.codesign, "--verify"):
      return verifyOK ? (0, "") : (1, "a sealed resource is missing or invalid\n")
    case (AppInstallPlan.ditto, _):
      try? fm.createDirectory(atPath: args[2] + "/Contents", withIntermediateDirectories: true)
      return (0, "")
    default:
      return (127, "")
    }
  }
}

private final class InstallStateLog: @unchecked Sendable {
  let lock = NSLock()
  var states: [AppInstallState] = []
  func add(_ s: AppInstallState) { lock.withLock { states.append(s) } }
  var all: [AppInstallState] { lock.withLock { states } }
}

private final class InstallBox<T>: @unchecked Sendable {
  var value: T
  init(_ v: T) { value = v }
}

private struct InstallSandbox {
  let root: URL
  var work: URL { root.appendingPathComponent("work") }
  var system: URL { root.appendingPathComponent("Applications") }
  var user: URL { root.appendingPathComponent("home/Applications") }
  init() {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("AppInstallTests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  func remove() { try? FileManager.default.removeItem(at: root) }
}

/// Czeka (najwyżej 5 s), aż sprzątanie po anulowaniu skończy się i stan wróci do idle.
private func settled(_ job: AppInstallJob) async -> AppInstallState {
  let deadline = Date().addingTimeInterval(5)
  while job.state != .idle, Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
  return job.state
}

private func obsidianURL(_ tag: String) -> URL {
  URL(string: "https://github.com/obsidianmd/obsidian-releases/releases/download/v\(tag)/Obsidian-\(tag).dmg")!
}

private func makeJob(_ net: FakeInstallNet, _ product: AppInstallProduct, _ runner: FakeInstallRunner, _ box: InstallSandbox, log: InstallStateLog,
             systemWritable: Bool = true, opened: InstallBox<[URL]> = InstallBox([]),
             onState: (@Sendable (AppInstallState, AppInstallJob) -> Void)? = nil) -> AppInstallJob {
  let jobRef = InstallBox<AppInstallJob?>(nil)
  let sys = box.system
  let job = AppInstallJob(
    product: product, runner: runner, downloader: net, workDir: box.work,
    systemApps: box.system, userApps: box.user,
    isWritable: { $0 == sys ? systemWritable : true },
    openPackage: { opened.value.append($0); return true },
    onState: { s in
      log.add(s)
      if let j = jobRef.value { onState?(s, j) }
    })
  jobRef.value = job
  return job
}

// MARK: - testy

@Suite struct AppInstallTests {
  // Automat

  @Test func przejsciaAutomatu() {
    var s = AppInstallState.idle
    let path: [(AppInstallEvent, AppInstallState)] = [
      (.start, .downloading(percent: 0)), (.progress(40), .downloading(percent: 40)), (.progress(30), .downloading(percent: 40)),
      (.progress(250), .downloading(percent: 100)), (.downloaded, .verifying), (.verified, .installing),
      (.installed(.installed("/Applications/Obsidian.app")), .done(.installed("/Applications/Obsidian.app"))),
      (.reset, .idle),
    ]
    for (e, want) in path {
      s = AppInstallMachine.next(s, e)!
      #expect(s == want)
    }
    // Błąd z każdego etapu pracy, anulowanie wraca do idle, ponowny start po błędzie.
    for active in [AppInstallState.downloading(percent: 5), .verifying, .installing] {
      #expect(AppInstallMachine.next(active, .fail(.wrongTeam)) == .failed(.wrongTeam))
      #expect(AppInstallMachine.next(active, .cancel) == .cancelling)
      #expect(active.isActive)
    }
    #expect(AppInstallMachine.next(.idle, .fail(.badSource)) == .failed(.badSource))
    #expect(AppInstallMachine.next(.failed(.network), .start) == .downloading(percent: 0))
    // Zdarzenia spoza kolejności są ignorowane: nie da się przeskoczyć weryfikacji.
    #expect(AppInstallMachine.next(.downloading(percent: 50), .verified) == nil)
    #expect(AppInstallMachine.next(.downloading(percent: 50), .installed(.handedToInstaller)) == nil)
    #expect(AppInstallMachine.next(.verifying, .installed(.handedToInstaller)) == nil)
    #expect(AppInstallMachine.next(.idle, .cancel) == nil)
    // Anulowanie: do idle dopiero po sprzątaniu; w trakcie nic nie startuje ani nie przechodzi dalej.
    #expect(AppInstallState.cancelling.isActive)
    #expect(AppInstallMachine.next(.cancelling, .cancelled) == .idle)
    for e in [AppInstallEvent.start, .cancel, .verified, .installed(.handedToInstaller), .fail(.network)] {
      #expect(AppInstallMachine.next(.cancelling, e) == nil)
    }
    #expect(AppInstallMachine.next(.done(.handedToInstaller), .cancel) == nil)
  }

  @Test func wyborCelu() {
    let sys = URL(fileURLWithPath: "/Applications")
    let user = URL(fileURLWithPath: "/Users/test/Applications")
    #expect(AppInstallPlan.targetDirectory(system: sys, user: user, isWritable: { _ in true }) == sys)
    #expect(AppInstallPlan.targetDirectory(system: sys, user: user, isWritable: { $0 != sys }) == user)
  }

  // Adresy

  @Test func adresTylkoHttpsProducenta() {
    let o = AppInstallProduct.obsidian
    #expect(AppInstallSource.isAllowed(obsidianURL("1.7.7"), for: o))
    let bad = [
      "http://github.com/obsidianmd/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "https://github.com.evil.example/obsidianmd/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "https://evil.example/obsidianmd/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "https://github.com/someone/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "https://sam@github.com/obsidianmd/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "https://github.com:8443/obsidianmd/obsidian-releases/releases/download/v1/Obsidian-1.dmg",
      "file:///tmp/Obsidian.dmg",
    ]
    for b in bad { #expect(!AppInstallSource.isAllowed(URL(string: b)!, for: o), "\(b)") }
    let t = AppInstallProduct.tailscale
    #expect(AppInstallSource.isAllowed(URL(string: "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg")!, for: t))
    #expect(!AppInstallSource.isAllowed(URL(string: "https://pkgs.tailscale.com.example/stable/T.pkg")!, for: t))
    #expect(!AppInstallSource.isAllowed(obsidianURL("1"), for: t))
  }

  @Test func adresDmgZApiWydan() {
    let json = """
      {"tag_name":"v1.7.7","assets":[
        {"name":"Obsidian-1.7.7.AppImage","browser_download_url":"https://github.com/obsidianmd/obsidian-releases/releases/download/v1.7.7/Obsidian-1.7.7.AppImage"},
        {"name":"Obsidian-1.7.7-arm64.dmg","browser_download_url":"https://github.com/obsidianmd/obsidian-releases/releases/download/v1.7.7/Obsidian-1.7.7-arm64.dmg"},
        {"name":"Obsidian-1.7.7.dmg","browser_download_url":"https://github.com/obsidianmd/obsidian-releases/releases/download/v1.7.7/Obsidian-1.7.7.dmg"}]}
      """
    #expect(AppInstallSource.dmgURL(releaseJSON: Data(json.utf8), for: .obsidian) == obsidianURL("1.7.7"))
    let foreign = #"{"assets":[{"name":"Obsidian-1.dmg","browser_download_url":"https://evil.example/Obsidian-1.dmg"}]}"#
    #expect(AppInstallSource.dmgURL(releaseJSON: Data(foreign.utf8), for: .obsidian) == nil)
    #expect(AppInstallSource.dmgURL(releaseJSON: Data("nie json".utf8), for: .obsidian) == nil)
  }

  // Odczyt podpisów

  @Test func teamIdZPodpisow() {
    #expect(AppInstallPlan.teamID(codesignOutput: "Identifier=md.obsidian\nTeamIdentifier=6JSW4SJWN9\n") == "6JSW4SJWN9")
    #expect(AppInstallPlan.teamID(codesignOutput: "TeamIdentifier=not set\n") == nil)
    #expect(AppInstallPlan.teamID(codesignOutput: "code object is not signed at all\n") == nil)
    let signed = """
      Package "Tailscale.pkg":
         Status: signed by a developer certificate issued by Apple for distribution
         Notarization: trusted by the Apple notary service
         Certificate Chain:
          1. Developer ID Installer: Tailscale Inc. (W5364U7YZB)
             Expires: 2030-01-01 00:00:00 +0000
          2. Developer ID Certification Authority
          3. Apple Root CA
      """
    #expect(AppInstallPlan.packageTeamID(pkgutilOutput: signed) == "W5364U7YZB")
    #expect(AppInstallPlan.packageTeamID(pkgutilOutput: "Package \"x.pkg\":\n   Status: no signature\n") == nil)
    let appCert = signed.replacingOccurrences(of: "Developer ID Installer", with: "Developer ID Application")
    #expect(AppInstallPlan.packageTeamID(pkgutilOutput: appCert) == nil)
    let selfSigned = signed.replacingOccurrences(of: "signed by a developer certificate issued by Apple for distribution",
                                                 with: "signed by untrusted certificate")
    #expect(AppInstallPlan.packageTeamID(pkgutilOutput: selfSigned) == nil)
  }

  // Cała droga .dmg

  @Test(arguments: [true, false])
  func dmgInstalujeDoWybranegoKatalogu(systemWritable: Bool) async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("ok-\(systemWritable)")
    net.set(src, .init(body: Data(repeating: 7, count: 1000)))
    let runner = goodDMGRunner()
    let log = InstallStateLog()
    let job = makeJob(net, .obsidian, runner, box, log: log, systemWritable: systemWritable)
    let end = await job.run(source: src)
    let dir = systemWritable ? box.system : box.user
    let dest = dir.appendingPathComponent("Obsidian.app").path
    #expect(end == .done(.installed(dest)))
    #expect(FileManager.default.fileExists(atPath: dest))
    let states = log.all
    #expect(states.first == .downloading(percent: 0))
    #expect(states.contains { if case .downloading(let p) = $0 { return p > 0 && p < 100 } else { return false } })
    #expect(Array(states.suffix(4)) == [.downloading(percent: 100), .verifying, .installing, .done(.installed(dest))])
    // Kolejność narzędzi: montowanie, podpis, weryfikacja z Team ID, kopia, odmontowanie.
    #expect(runner.tools == ["hdiutil attach", "codesign -dv", "codesign --verify", "ditto --noqtn", "hdiutil detach"])
    let verify = runner.calls.first { $0.args.first == "--verify" }!.args
    #expect(verify.contains("=anchor apple generic and certificate leaf[subject.OU] = \"6JSW4SJWN9\""))
    let attach = runner.calls[0].args
    #expect(attach.contains("-nobrowse") && attach.contains("-readonly"))
    // Po wszystkim w katalogu roboczym nie ma paczki ani pliku częściowego.
    #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
    #expect(!FileManager.default.fileExists(atPath: job.partialFile.path))
  }

  @Test func dmgAdresZApiWydan() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    var p = AppInstallProduct.obsidian
    p.releaseAPI = URL(string: "https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest?t=api-test")!
    let src = obsidianURL("9.9.9")
    let json = #"{"assets":[{"name":"Obsidian-9.9.9.dmg","browser_download_url":"\#(src.absoluteString)"}]}"#
    net.setData(p.releaseAPI!, Data(json.utf8))
    net.set(src, .init(body: Data(repeating: 1, count: 300)))
    let job = makeJob(net, p, goodDMGRunner(), box, log: InstallStateLog())
    #expect(await job.run() == .done(.installed(box.system.appendingPathComponent("Obsidian.app").path)))
  }

  @Test func zlyTeamIdNiepodpisanaIUszkodzonyPodpisOdrzucone() async {
    let cases: [(String, FakeInstallRunner, AppInstallFailure)] = [
      ("team", goodDMGRunner(team: AppInstallProduct.tailscaleTeamID), .wrongTeam),
      ("unsigned", goodDMGRunner(signed: false), .unsigned),
      ("broken", goodDMGRunner(verifyOK: false), .badSignature),
    ]
    for (tag, runner, want) in cases {
      let box = InstallSandbox()
      defer { box.remove() }
      let net = FakeInstallNet()
      let src = obsidianURL("reject-\(tag)")
      net.set(src, .init(body: Data(repeating: 2, count: 200)))
      let log = InstallStateLog()
      let job = makeJob(net, .obsidian, runner, box, log: log)
      #expect(await job.run(source: src) == .failed(want), "\(tag)")
      // Nic nie zostało skopiowane, stan nigdy nie doszedł do instalacji, obraz odmontowany, paczka usunięta.
      #expect(!runner.tools.contains { $0.hasPrefix("ditto") }, "\(tag)")
      #expect(!log.all.contains(.installing), "\(tag)")
      #expect(runner.called("hdiutil", "detach"), "\(tag)")
      #expect(!FileManager.default.fileExists(atPath: box.system.appendingPathComponent("Obsidian.app").path))
      #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
    }
  }

  @Test func adresInnyNizHttpsProducentaOdrzuconyPrzedPobraniem() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let runner = goodDMGRunner()
    let plain = URL(string: "http://github.com/obsidianmd/obsidian-releases/releases/download/vplain/Obsidian-1.dmg")!
    let job = makeJob(net, .obsidian, runner, box, log: InstallStateLog())
    #expect(await job.run(source: plain) == .failed(.badSource))
    #expect(net.fetched.isEmpty)
    #expect(runner.calls.isEmpty)
  }

  @Test func przekierowaniePozaProducentaOdrzucone() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("redirect")
    let evil = URL(string: "https://evil.example/Obsidian-redirect.dmg")!
    net.set(src, .init(hops: [evil]))
    net.set(evil, .init(body: Data(repeating: 3, count: 100)))
    let runner = goodDMGRunner()
    let job = makeJob(net, .obsidian, runner, box, log: InstallStateLog())
    #expect(await job.run(source: src) == .failed(.badSource))
    #expect(net.fetched.isEmpty)
    #expect(runner.calls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: job.partialFile.path))
  }

  @Test func bladSieciBezInstalacji() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("404")
    net.set(src, .init(failure: .badResponse))
    let runner = goodDMGRunner()
    let job = makeJob(net, .obsidian, runner, box, log: InstallStateLog())
    #expect(await job.run(source: src) == .failed(.badResponse))
    #expect(runner.calls.isEmpty)
  }

  // .pkg

  @Test func pkgSprawdzaPodpisPrzedInstalatorem() async {
    let signed = { (team: String) in
      "Package \"Tailscale.pkg\":\n   Status: signed by a developer certificate issued by Apple for distribution\n"
        + "   Certificate Chain:\n    1. Developer ID Installer: Tailscale Inc. (\(team))\n"
    }
    let cases: [(String, (status: Int32, out: String), AppInstallState)] = [
      ("ok", (0, signed(AppInstallProduct.tailscaleTeamID)), .done(.handedToInstaller)),
      ("team", (0, signed(AppInstallProduct.obsidianTeamID)), .failed(.wrongTeam)),
      ("unsigned", (1, "Package \"Tailscale.pkg\":\n   Status: no signature\n"), .failed(.unsigned)),
    ]
    for (tag, reply, want) in cases {
      let box = InstallSandbox()
      defer { box.remove() }
      let net = FakeInstallNet()
      var p = AppInstallProduct.tailscale
      p.fixedURL = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-\(tag)-macos.pkg")!
      net.set(p.fixedURL!, .init(body: Data(repeating: 4, count: 500)))
      let runner = FakeInstallRunner { path, args in path == AppInstallPlan.pkgutil && args.first == "--check-signature" ? reply : (127, "") }
      let opened = InstallBox<[URL]>([])
      let job = makeJob(net, p, runner, box, log: InstallStateLog(), opened: opened)
      #expect(await job.run() == want, "\(tag)")
      #expect(runner.tools == ["pkgutil --check-signature"], "\(tag)")
      if tag == "ok" {
        #expect(opened.value == [job.packageFile])
        #expect(FileManager.default.fileExists(atPath: job.packageFile.path))
      } else {
        #expect(opened.value.isEmpty, "\(tag)")
        #expect(!FileManager.default.fileExists(atPath: job.packageFile.path), "\(tag)")
      }
    }
  }

  // Anulowanie

  @Test func anulowaniePodczasPobieraniaUsuwaPlikCzesciowy() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("cancel-download")
    net.set(src, .init(body: Data(repeating: 5, count: 4000), stall: true))
    let runner = goodDMGRunner()
    let log = InstallStateLog()
    let sawPart = InstallBox(false)
    let job = makeJob(net, .obsidian, runner, box, log: log) { s, j in
      if case .downloading(let p) = s, p > 0 {
        sawPart.value = FileManager.default.fileExists(atPath: j.partialFile.path)
        j.cancel()
      }
    }
    let end = await job.run(source: src)
    #expect(end == .cancelling || end == .idle)
    #expect(await settled(job) == .idle)
    #expect(sawPart.value)
    #expect(log.all.last == .idle && log.all.contains(.cancelling))
    #expect(!FileManager.default.fileExists(atPath: job.partialFile.path))
    #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
    #expect(runner.calls.isEmpty)
  }

  @Test func anulowaniePoZamontowaniuOdmontowujeIUsuwaPaczke() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("cancel-mounted")
    net.set(src, .init(body: Data(repeating: 6, count: 800)))
    let jobRef = InstallBox<AppInstallJob?>(nil)
    let runner = goodDMGRunner(onSign: { jobRef.value?.cancel() })
    let log = InstallStateLog()
    let job = makeJob(net, .obsidian, runner, box, log: log)
    jobRef.value = job
    _ = await job.run(source: src)
    #expect(await settled(job) == .idle)
    #expect(runner.called("hdiutil", "detach"))
    let detach = runner.calls.first { $0.args.first == "detach" }!.args
    #expect(detach[1] == job.mountPoint.path)
    #expect(!runner.tools.contains { $0.hasPrefix("ditto") })
    #expect(!log.all.contains(.installing))
    #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
    #expect(!FileManager.default.fileExists(atPath: job.partialFile.path))
    #expect(!FileManager.default.fileExists(atPath: box.system.appendingPathComponent("Obsidian.app").path))
  }

  @Test func anulowaniePoOddaniuInstalatorowiNicNieRusza() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    var p = AppInstallProduct.tailscale
    p.fixedURL = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-late-cancel-macos.pkg")!
    net.set(p.fixedURL!, .init(body: Data(repeating: 8, count: 100)))
    let out = "   Status: signed by a developer certificate issued by Apple for distribution\n"
      + "    1. Developer ID Installer: Tailscale Inc. (\(AppInstallProduct.tailscaleTeamID))\n"
    let job = makeJob(net, p, FakeInstallRunner { _, _ in (0, out) }, box, log: InstallStateLog())
    #expect(await job.run() == .done(.handedToInstaller))
    job.cancel()
    #expect(job.state == .done(.handedToInstaller))
    #expect(FileManager.default.fileExists(atPath: job.packageFile.path))
  }

  /// „Cancel” w trakcie `hdiutil attach`: sprzątanie w tle nie ma jeszcze czego odmontować, a obraz montuje się
  /// później. Idle dopiero po końcu pracy i odmontowaniu, nigdy przed nim.
  @Test func anulowaniePodczasMontowaniaIdleDopieroPoOdmontowaniu() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("cancel-during-attach")
    net.set(src, .init(body: Data(repeating: 5, count: 400)))
    let attaching = DispatchSemaphore(value: 0)
    let attachGate = DispatchSemaphore(value: 0)
    let detached = InstallBox(false)
    let inner = goodDMGRunner()
    let runner = FakeInstallRunner { path, args in
      if path == AppInstallPlan.hdiutil, args.first == "attach" { attaching.signal(); _ = attachGate.wait(timeout: .now() + 3) }
      if path == AppInstallPlan.hdiutil, args.first == "detach" { detached.value = true }
      return inner.reply(path, args)
    }
    let seen = InstallBox<[Bool]>([])
    let job = makeJob(net, .obsidian, runner, box, log: InstallStateLog()) { s, _ in
      if s == .idle { seen.value.append(detached.value) }
    }
    let run = Task.detached { await job.run(source: src) }
    #expect(attaching.wait(timeout: .now() + 5) == .success, "trwa montowanie")
    job.cancel()
    #expect(job.state == .cancelling)
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(job.state == .cancelling, "praca trwa, stan dalej cancelling")
    attachGate.signal()
    _ = await run.value
    #expect(await settled(job) == .idle)
    #expect(seen.value == [true], "idle po odmontowaniu obrazu zamontowanego w trakcie anulowania")
    #expect(!runner.tools.contains { $0.hasPrefix("codesign") || $0.hasPrefix("ditto") })
  }

  /// „Cancel” nie czeka na `hdiutil detach`: wraca od razu ze stanem cancelling, odmontowanie idzie w tle, idle po nim.
  @Test func anulowanieNieCzekaNaOdmontowanie() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("cancel-slow-detach")
    net.set(src, .init(body: Data(repeating: 6, count: 800)))
    let detachGate = DispatchSemaphore(value: 0)
    let signed = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let inner = goodDMGRunner()
    let runner = FakeInstallRunner { path, args in
      if path == AppInstallPlan.codesign, args.first == "-dv" { signed.signal(); resume.wait() }
      // Limit czasu: gdyby cancel czekał na odmontowanie, test pada na pomiarze czasu zamiast wisieć.
      if path == AppInstallPlan.hdiutil, args.first == "detach" { _ = detachGate.wait(timeout: .now() + 3) }
      return inner.reply(path, args)
    }
    let job = makeJob(net, .obsidian, runner, box, log: InstallStateLog())
    let run = Task.detached { await job.run(source: src) }
    #expect(signed.wait(timeout: .now() + 5) == .success, "obraz zamontowany, trwa odczyt podpisu")
    let t0 = Date()
    job.cancel()
    #expect(Date().timeIntervalSince(t0) < 1, "cancel wraca od razu")
    #expect(job.state == .cancelling)
    #expect(job.state.isActive, "w trakcie sprzątania nie da się zacząć od nowa")
    resume.signal()
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(job.state == .cancelling, "detach trwa, stan dalej cancelling")
    detachGate.signal()
    _ = await run.value
    #expect(await settled(job) == .idle)
    #expect(runner.called("hdiutil", "detach"))
    #expect(!runner.tools.contains { $0.hasPrefix("ditto") })
    #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
  }

  /// Aplikacja w obrazie podstawiona jako dowiązanie symboliczne (np. do katalogu poza obrazem) odpada przed odczytem
  /// podpisu i kopią.
  @Test func dowiazanieZamiastAplikacjiOdrzucone() async {
    let box = InstallSandbox()
    defer { box.remove() }
    let net = FakeInstallNet()
    let src = obsidianURL("symlink-app")
    net.set(src, .init(body: Data(repeating: 9, count: 300)))
    let outside = box.root.appendingPathComponent("elsewhere/Obsidian.app")
    let inner = goodDMGRunner()
    let runner = FakeInstallRunner { path, args in
      if path == AppInstallPlan.hdiutil, args.first == "attach" {
        let mount = args[args.firstIndex(of: "-mountpoint")! + 1]
        let fm = FileManager.default
        try? fm.createDirectory(at: outside.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: mount + "/Obsidian.app", withDestinationPath: outside.path)
        return (0, "")
      }
      return inner.reply(path, args)
    }
    let log = InstallStateLog()
    let job = makeJob(net, .obsidian, runner, box, log: log)
    #expect(await job.run(source: src) == .failed(.appMissing))
    #expect(!runner.tools.contains { $0.hasPrefix("codesign") || $0.hasPrefix("ditto") })
    #expect(runner.called("hdiutil", "detach"))
    #expect(!log.all.contains(.installing))
    #expect(!FileManager.default.fileExists(atPath: box.system.appendingPathComponent("Obsidian.app").path))
  }

  // Kod bez podnoszenia uprawnień i bez AppleScript

  @Test func kodBezPodnoszeniaUprawnienIAppleScript() throws {
    let macos = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let files = ["Sources/MOCore/Setup/AppInstall.swift", "Sources/moduleONE/Hub/AppInstaller.swift"]
    let banned = ["su" + "do", "osa" + "script", "NSApple" + "Script", "Authorization" + "ExecuteWithPrivileges", "with administrator"]
    for f in files {
      let text = try String(contentsOf: macos.appendingPathComponent(f), encoding: .utf8)
      for b in banned { #expect(!text.contains(b), "\(f): \(b)") }
    }
  }
}
