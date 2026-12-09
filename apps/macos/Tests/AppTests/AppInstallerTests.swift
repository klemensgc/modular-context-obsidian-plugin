// Pobieranie instalatora prawdziwą drogą URLSession, ale z siecią podmienioną na URLProtocol: kontrola przekierowań,
// kod 200, limit rozmiaru, procent, anulowanie z usunięciem pliku częściowego. Adresy producentów przechodzą kontrolę
// z MOCore. Nic nie wychodzi do sieci, narzędzia systemu są atrapą, katalogi to katalogi tymczasowe.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

final class InstallerNet: URLProtocol, @unchecked Sendable {
  struct Reply {
    var status = 200
    var body = Data()
    var length: Int?
    var redirect: URL?
    var stall = false
  }
  static let lock = NSLock()
  nonisolated(unsafe) static var replies: [String: Reply] = [:]
  nonisolated(unsafe) static var hits: [String] = []

  static func set(_ url: URL, _ r: Reply) { lock.withLock { replies[url.absoluteString] = r } }
  static func hit(_ url: URL) -> Bool { lock.withLock { hits.contains(url.absoluteString) } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let url = request.url!
    let r: Reply? = Self.lock.withLock {
      Self.hits.append(url.absoluteString)
      return Self.replies[url.absoluteString]
    }
    guard let r else { return client!.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)) }
    if let to = r.redirect {
      let resp = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": to.absoluteString])!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: resp)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    let resp = HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1",
                               headerFields: ["Content-Length": String(r.length ?? r.body.count)])!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    if r.stall {
      client?.urlProtocol(self, didLoad: r.body.prefix(r.body.count / 4))
      return
    }
    var i = 0
    while i < r.body.count {
      client?.urlProtocol(self, didLoad: r.body[i..<min(r.body.count, i + 100)])
      i += 100
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  static func downloader() -> URLSessionInstallDownloader {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [InstallerNet.self]
    return URLSessionInstallDownloader(configuration: c)
  }
}

private final class Percents: @unchecked Sendable {
  let lock = NSLock()
  var values: [Int] = []
  func add(_ p: Int) { lock.withLock { values.append(p) } }
  var all: [Int] { lock.withLock { values } }
}

private func tempDir() -> URL {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent("AppInstallerTests-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

private func dmg(_ tag: String) -> URL {
  URL(string: "https://github.com/obsidianmd/obsidian-releases/releases/download/v\(tag)/Obsidian-\(tag).dmg")!
}

private let obsidianHop: @Sendable (URL) -> Bool = { AppInstallSource.isAllowedHop($0, for: .obsidian) }

@Suite struct AppInstallerTests {
  @Test func adresyProducentowPrzechodzaKontrole() {
    #expect(AppInstallAddresses.obsidian.releaseAPI?.scheme == "https")
    #expect(AppInstallSource.isAllowed(AppInstallAddresses.tailscale.fixedURL!, for: AppInstallAddresses.tailscale))
    #expect(AppInstallAddresses.obsidian.teamID == "6JSW4SJWN9")
    #expect(AppInstallAddresses.tailscale.teamID == "W5364U7YZB")
  }

  @Test func pobieraDoPlikuZProcentem() async throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dmg("app-ok")
    let body = Data((0..<1000).map { UInt8($0 % 251) })
    InstallerNet.set(src, .init(body: body))
    let file = dir.appendingPathComponent("Obsidian.dmg.part")
    let pct = Percents()
    let r = await InstallerNet.downloader().download(src, to: file, maxBytes: 1 << 20, allowHop: obsidianHop,
                                                     progress: { pct.add($0) })
    #expect(r == nil)
    #expect(try Data(contentsOf: file) == body)
    #expect(!pct.all.isEmpty && pct.all == pct.all.sorted() && pct.all.allSatisfy { $0 >= 0 && $0 <= 99 })
  }

  @Test func przekierowanieUProducentaPrzechodziObceNie() async {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dmg("app-hop")
    let cdn = URL(string: "https://objects.githubusercontent.com/app-hop/Obsidian.dmg")!
    InstallerNet.set(src, .init(redirect: cdn))
    InstallerNet.set(cdn, .init(body: Data(repeating: 1, count: 300)))
    let ok = await InstallerNet.downloader().download(src, to: dir.appendingPathComponent("a"), maxBytes: 1 << 20,
                                                      allowHop: obsidianHop, progress: { _ in })
    #expect(ok == nil)

    let src2 = dmg("app-evil")
    let evil = URL(string: "https://evil.example/app-evil/Obsidian.dmg")!
    InstallerNet.set(src2, .init(redirect: evil))
    InstallerNet.set(evil, .init(body: Data(repeating: 2, count: 300)))
    let bad = await InstallerNet.downloader().download(src2, to: dir.appendingPathComponent("b"), maxBytes: 1 << 20,
                                                       allowHop: obsidianHop, progress: { _ in })
    #expect(bad == .badSource)
    #expect(!InstallerNet.hit(evil))

    let plain = URL(string: "http://github.com/obsidianmd/obsidian-releases/releases/download/vapp-plain/Obsidian.dmg")!
    let none = await InstallerNet.downloader().download(plain, to: dir.appendingPathComponent("c"), maxBytes: 1 << 20,
                                                        allowHop: obsidianHop, progress: { _ in })
    #expect(none == .badSource)
    #expect(!InstallerNet.hit(plain))
  }

  @Test func kodInnyNiz200IZaDuzaPaczka() async {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = dmg("app-404")
    InstallerNet.set(missing, .init(status: 404, body: Data("not found".utf8)))
    #expect(await InstallerNet.downloader().download(missing, to: dir.appendingPathComponent("a"), maxBytes: 1 << 20,
                                                     allowHop: obsidianHop, progress: { _ in }) == .badResponse)
    let big = dmg("app-big")
    InstallerNet.set(big, .init(body: Data(repeating: 3, count: 500)))
    #expect(await InstallerNet.downloader().download(big, to: dir.appendingPathComponent("b"), maxBytes: 100,
                                                     allowHop: obsidianHop, progress: { _ in }) == .badResponse)
    let api = URL(string: "https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest?t=app-api")!
    InstallerNet.set(api, .init(status: 403, body: Data("rate limited".utf8)))
    #expect(await InstallerNet.downloader().data(api, maxBytes: 1 << 20) == .failure(.badResponse))
  }

  /// Cała droga z prawdziwym pobieraniem: „Cancel” w trakcie pobierania usuwa plik częściowy, stan wraca do idle.
  @Test func anulowanieWTrakcieUsuwaPlikCzesciowy() async {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dmg("app-cancel")
    InstallerNet.set(src, .init(body: Data(repeating: 4, count: 4000), stall: true))
    final class Ref: @unchecked Sendable { var job: AppInstallJob?; var sawPart = false }
    let ref = Ref()
    let runner = NoToolsRunner()
    let job = AppInstallJob(
      product: .obsidian, runner: runner, downloader: InstallerNet.downloader(), workDir: dir.appendingPathComponent("work"),
      systemApps: dir.appendingPathComponent("Applications"), userApps: dir.appendingPathComponent("home/Applications"),
      openPackage: { _ in false },
      onState: { s in
        if case .downloading(let p) = s, p > 0, let j = ref.job {
          ref.sawPart = FileManager.default.fileExists(atPath: j.partialFile.path)
          j.cancel()
        }
      })
    ref.job = job
    let end = await job.run(source: src)
    #expect(end == .cancelling || end == .idle)
    let deadline = Date().addingTimeInterval(5)
    while job.state != .idle, Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(job.state == .idle)
    #expect(ref.sawPart)
    #expect(!FileManager.default.fileExists(atPath: job.partialFile.path))
    #expect(!FileManager.default.fileExists(atPath: job.packageFile.path))
    #expect(runner.count == 0)
  }
}

private final class NoToolsRunner: AppInstallRunner, @unchecked Sendable {
  let lock = NSLock()
  var n = 0
  var count: Int { lock.withLock { n } }
  func run(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, out: String)? {
    lock.withLock { n += 1 }
    return (127, "")
  }
}
