// Przycisk „Install” dla Obsidiana i Tailscale: prawdziwe procesy i sieć dla `AppInstallJob` (MOCore), stan do widoku.
// Adresy producentów, pobieranie przez URLSession (kontrola każdego przekierowania, kod 200, limit rozmiaru), narzędzia systemu po stałych ścieżkach (hdiutil, codesign, ditto, pkgutil), paczkę .pkg
// otwiera systemowy Instalator przez NSWorkspace (hasło administratora wpisuje człowiek). Bez podnoszenia uprawnień
// i bez skryptów AppleScript. Gdy instalacja w aplikacji nie wyjdzie, `openDownloadPage` otwiera stronę producenta.
import AppKit
import Foundation
import MOCore

/// Uruchamia narzędzie z pustym środowiskiem poza PATH systemu; stdout i stderr razem; limit czasu kończy proces.
struct ProcessInstallRunner: AppInstallRunner {
  func run(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, out: String)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
    p.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return nil }
    let timedOut = TimeoutFlag()
    let killer = DispatchWorkItem { [p] in
      guard p.isRunning else { return }
      timedOut.set()
      p.terminate()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    if timedOut.value { return nil }
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
  }
}

private final class TimeoutFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var hit = false
  func set() { lock.lock(); hit = true; lock.unlock() }
  var value: Bool { lock.lock(); defer { lock.unlock() }; return hit }
}

/// Adresy producentów (kontrolę hostów i ścieżek robi `AppInstallSource` w MOCore).
enum AppInstallAddresses {
  static let obsidianReleases = URL(string: "https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest")!
  /// Stały adres najnowszej wersji samodzielnego .pkg; serwer przekierowuje na plik z numerem wersji (ten sam host).
  static let tailscalePkg = URL(string: "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg")!
  static let obsidianPage = URL(string: "https://obsidian.md/download")!
  static let tailscalePage = URL(string: "https://tailscale.com/download/mac")!

  static var obsidian: AppInstallProduct {
    var p = AppInstallProduct.obsidian
    p.releaseAPI = obsidianReleases
    return p
  }

  static var tailscale: AppInstallProduct {
    var p = AppInstallProduct.tailscale
    p.fixedURL = tailscalePkg
    return p
  }

  /// Strona pobrań do otwarcia w przeglądarce, gdy instalacja w aplikacji nie wyjdzie.
  static func downloadPage(_ p: AppInstallProduct) -> URL { p.kind == .dmg ? obsidianPage : tailscalePage }
}

/// Pobieranie przez URLSession do pliku częściowego, z procentem z Content-Length.
final class URLSessionInstallDownloader: AppInstallDownloader, @unchecked Sendable {
  let configuration: URLSessionConfiguration
  private let lock = NSLock()
  private var task: URLSessionTask?
  private var cancelled = false

  init(configuration: URLSessionConfiguration = .ephemeral) {
    self.configuration = configuration
  }

  func cancel() {
    let t: URLSessionTask? = lock.withLock {
      cancelled = true
      return task
    }
    t?.cancel()
  }

  func data(_ url: URL, maxBytes: Int64) async -> Result<Data, AppInstallFailure> {
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    guard let (data, resp) = try? await session.data(for: req) else { return .failure(.network) }
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return .failure(.badResponse) }
    guard Int64(data.count) <= maxBytes else { return .failure(.badResponse) }
    return .success(data)
  }

  func download(_ url: URL, to file: URL, maxBytes: Int64, allowHop: @escaping @Sendable (URL) -> Bool,
                progress: @escaping @Sendable (Int) -> Void) async -> AppInstallFailure? {
    guard allowHop(url) else { return .badSource }
    guard FileManager.default.createFile(atPath: file.path, contents: nil),
          let handle = try? FileHandle(forWritingTo: file) else { return .copyFailed }
    defer { try? handle.close() }
    return await withCheckedContinuation { cont in
      let sink = DownloadSink(handle: handle, maxBytes: maxBytes, allowHop: allowHop, progress: progress,
                              done: { cont.resume(returning: $0) })
      let session = URLSession(configuration: configuration, delegate: sink, delegateQueue: nil)
      let t = session.dataTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60))
      let go: Bool = lock.withLock {
        guard !cancelled else { return false }
        task = t
        return true
      }
      if go { t.resume() } else { sink.finish(.network) }
      session.finishTasksAndInvalidate()
    }
  }
}

/// Delegat pobierania: kontrola przekierowań i adresu odpowiedzi, kod 200, limit rozmiaru, zapis do pliku, procent.
final class DownloadSink: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  let handle: FileHandle
  let maxBytes: Int64
  let allowHop: @Sendable (URL) -> Bool
  let progress: @Sendable (Int) -> Void
  let done: (AppInstallFailure?) -> Void
  private let lock = NSLock()
  private var finished = false
  private var failure: AppInstallFailure?
  private var expected: Int64 = -1
  private var received: Int64 = 0
  private var lastPercent = -1

  init(handle: FileHandle, maxBytes: Int64, allowHop: @escaping @Sendable (URL) -> Bool,
       progress: @escaping @Sendable (Int) -> Void, done: @escaping (AppInstallFailure?) -> Void) {
    self.handle = handle
    self.maxBytes = maxBytes
    self.allowHop = allowHop
    self.progress = progress
    self.done = done
  }

  func finish(_ f: AppInstallFailure?) {
    let first: Bool = lock.withLock {
      guard !finished else { return false }
      finished = true
      return true
    }
    if first { done(f) }
  }

  private func fail(_ f: AppInstallFailure, _ task: URLSessionTask) {
    lock.withLock { if failure == nil { failure = f } }
    task.cancel()
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    if let u = request.url, allowHop(u) {
      completionHandler(request)
    } else {
      fail(.badSource, task)
      completionHandler(nil)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let u = response.url, allowHop(u) else {
      fail(.badSource, dataTask)
      return completionHandler(.cancel)
    }
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= maxBytes else {
      fail(.badResponse, dataTask)
      return completionHandler(.cancel)
    }
    expected = response.expectedContentLength
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    received += Int64(data.count)
    guard received <= maxBytes else { return fail(.badResponse, dataTask) }
    do {
      try handle.write(contentsOf: data)
    } catch {
      return fail(.copyFailed, dataTask)
    }
    guard expected > 0 else { return }
    // 99 do końca: 100 ogłasza dopiero `AppInstallJob` po zamknięciu pliku.
    let p = Int(min(99, received * 100 / expected))
    if p != lastPercent {
      lastPercent = p
      progress(p)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let f: AppInstallFailure? = lock.withLock { failure }
    if let f { return finish(f) }
    if error != nil { return finish(.network) }
    if expected > 0 && received != expected { return finish(.network) }
    finish(nil)
  }
}

/// Jedna instalacja na produkt naraz. Stan publikowany na wątku głównym.
@MainActor
final class AppInstaller: ObservableObject {
  @Published private(set) var state: AppInstallState = .idle
  let product: AppInstallProduct
  private var job: AppInstallJob?
  private var workDir: URL?

  init(product: AppInstallProduct) {
    self.product = product
  }

  static let obsidian = AppInstaller(product: AppInstallAddresses.obsidian)
  static let tailscale = AppInstaller(product: AppInstallAddresses.tailscale)

  /// Zaczyna instalację (gdy nic nie trwa).
  func install() {
    guard !state.isActive else { return }
    discardWorkDir()
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("moduleONE-install", isDirectory: true)
      .appendingPathComponent("\(product.appName)-\(UUID().uuidString)", isDirectory: true)
    workDir = dir
    let job = AppInstallJob(
      product: product, runner: ProcessInstallRunner(), downloader: URLSessionInstallDownloader(), workDir: dir,
      openPackage: { NSWorkspace.shared.open($0) },
      onState: { [weak self] s in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.state = s } }
      })
    self.job = job
    Task.detached(priority: .userInitiated) {
      await job.run()
    }
  }

  /// „Cancel”: przerywa pobieranie, odmontowuje obraz, usuwa pliki robocze.
  func cancel() {
    job?.cancel()
  }

  /// Po wykryciu instalacji (albo przy zamknięciu listy): usuwa katalog roboczy z paczką oddaną Instalatorowi.
  func discardWorkDir() {
    guard !state.isActive, let dir = workDir else { return }
    try? FileManager.default.removeItem(at: dir)
    workDir = nil
    job = nil
    if case .done = state { state = .idle } else if case .failed = state { state = .idle }
  }

  /// Zapasowa droga: strona pobierania producenta w przeglądarce.
  func openDownloadPage() {
    NSWorkspace.shared.open(AppInstallAddresses.downloadPage(product))
  }
}
