// Update request from the Obsidian plugin (contract K-B, K0-113). The plugin never replaces a running app; it writes
// `~/.modular-context/app/update-request.json` = {"version":"X.Y.Z","from":"obsidian-plugin","at":"<ISO 8601>"}
// (tmp + rename, directory 0700). The app reads the file at start, every 5 minutes and whenever the directory changes:
//   · version newer than the app's own → background Sparkle check, then the file is removed;
//   · version equal or older → the file is removed;
//   · unreadable file → removed, one log line (class only, never the content).
// Pure logic and file handling only (no Sparkle, no AppKit): `UpdateRequest.decide` and `UpdateRequestInbox` are tested
// in `UpdateRequestTests` against a directory from mktemp. `UpdateRequestWatcher` adds the timer and the directory
// source; the app wires it to `AppUpdater` only when Sparkle runs.
import Foundation

public enum UpdateRequest {
  public static let fileName = "update-request.json"
  /// Seconds between two reads without a directory event.
  public static let pollSeconds: TimeInterval = 300
  /// A larger file is not a request.
  public static let maxBytes = 4096

  /// `<home>/.modular-context/app`.
  public static func directory(home: String) -> String {
    DockPaths.join(home, ".modular-context", "app")
  }

  public enum Decision: Equatable, Sendable {
    /// Newer than this app: check for updates in the background, then remove the file.
    case check(version: String)
    /// Same or older version: remove the file.
    case stale(version: String)
    /// Not a request (bad JSON, missing or malformed version): remove the file and log.
    case corrupt
  }

  public static func decide(_ data: Data, ownVersion: String) -> Decision {
    guard data.count <= maxBytes,
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let raw = obj["version"] as? String else { return .corrupt }
    let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let cmp = ReleaseVersion.compare(v, ownVersion) else {
      // A request we can parse against an own version we cannot parse: let Sparkle decide.
      return ReleaseVersion(v) == nil ? .corrupt : .check(version: v)
    }
    return cmp == .orderedDescending ? .check(version: v) : .stale(version: v)
  }
}

/// `X.Y.Z` with an optional `-pre.release` part (semantic versioning order; build metadata after `+` is ignored).
public struct ReleaseVersion: Equatable, Sendable {
  public let core: [Int]
  public let pre: [String]

  public init?(_ s: String) {
    var body = Substring(s.trimmingCharacters(in: .whitespacesAndNewlines))
    if body.hasPrefix("v") { body = body.dropFirst() }
    if let plus = body.firstIndex(of: "+") { body = body[..<plus] }
    var preText: Substring?
    if let dash = body.firstIndex(of: "-") {
      preText = body[body.index(after: dash)...]
      body = body[..<dash]
    }
    let parts = body.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    var nums: [Int] = []
    for p in parts {
      guard !p.isEmpty, p.utf8.count <= 9, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
      nums.append(n)
    }
    core = nums
    if let t = preText {
      let ids = t.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      guard !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 32
        && $0.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" } })
      else { return nil }
      pre = ids
    } else {
      pre = []
    }
  }

  /// nil when either side is not a version.
  public static func compare(_ a: String, _ b: String) -> ComparisonResult? {
    guard let x = ReleaseVersion(a), let y = ReleaseVersion(b) else { return nil }
    return x.compare(y)
  }

  public func compare(_ o: ReleaseVersion) -> ComparisonResult {
    for (a, b) in zip(core, o.core) where a != b { return a < b ? .orderedAscending : .orderedDescending }
    // A release is newer than any pre-release of the same core.
    switch (pre.isEmpty, o.pre.isEmpty) {
    case (true, true): return .orderedSame
    case (true, false): return .orderedDescending
    case (false, true): return .orderedAscending
    case (false, false): break
    }
    for (a, b) in zip(pre, o.pre) where a != b {
      switch (Int(a), Int(b)) {
      case let (x?, y?): return x < y ? .orderedAscending : .orderedDescending
      case (.some, nil): return .orderedAscending
      case (nil, .some): return .orderedDescending
      case (nil, nil): return a < b ? .orderedAscending : .orderedDescending
      }
    }
    if pre.count == o.pre.count { return .orderedSame }
    return pre.count < o.pre.count ? .orderedAscending : .orderedDescending
  }
}

/// One read of the request file: decide, run `check` when the version is newer, remove the file in every case.
public struct UpdateRequestInbox: Sendable {
  public enum Outcome: Equatable, Sendable {
    case none
    case checked(version: String)
    case stale(version: String)
    case corrupt
    /// The file is there but could not be removed (it will be read again next time).
    case removeFailed
  }

  public let directory: String
  public var file: String { DockPaths.join(directory, UpdateRequest.fileName) }

  public init(directory: String) { self.directory = directory }

  /// Creates the directory (0700) so it can be watched before the plugin writes to it. Existing directory: untouched.
  @discardableResult public func prepare() -> Bool {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: directory, isDirectory: &isDir) { return isDir.boolValue }
    do {
      try fm.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      return true
    } catch { return false }
  }

  public func process(ownVersion: String, check: (String) -> Void) -> Outcome {
    let path = file
    var st = stat()
    guard lstat(path, &st) == 0 else { return .none }
    // A directory under that name is never removed here.
    if (st.st_mode & S_IFMT) == S_IFDIR { return .removeFailed }
    var outcome: Outcome
    // Only a plain file counts; a link or a directory under that name is not a request.
    if (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= off_t(UpdateRequest.maxBytes),
       let data = FileManager.default.contents(atPath: path) {
      switch UpdateRequest.decide(data, ownVersion: ownVersion) {
      case let .check(v):
        check(v)
        outcome = .checked(version: v)
      case let .stale(v): outcome = .stale(version: v)
      case .corrupt: outcome = .corrupt
      }
    } else {
      outcome = .corrupt
    }
    if unlink(path) != 0, errno != ENOENT { outcome = .removeFailed }
    return outcome
  }
}

/// Reads the request at start, every `poll` seconds and on every change of the directory (a `DispatchSource` on the
/// directory catches the plugin's rename). All callbacks run on `queue`. The directory source is re-armed when the
/// directory was missing, removed or renamed.
public final class UpdateRequestWatcher: @unchecked Sendable {
  public let inbox: UpdateRequestInbox
  private let queue: DispatchQueue
  private let poll: TimeInterval
  private let tick: () -> Void
  private var timer: DispatchSourceTimer?
  private var source: DispatchSourceFileSystemObject?
  private var running = false

  /// `tick` runs on `queue` and should call `inbox.process`.
  public init(inbox: UpdateRequestInbox, queue: DispatchQueue = .main, poll: TimeInterval = UpdateRequest.pollSeconds,
              tick: @escaping () -> Void) {
    self.inbox = inbox; self.queue = queue; self.poll = poll; self.tick = tick
  }

  public func start() {
    queue.async { [self] in
      guard !running else { return }
      running = true
      inbox.prepare()
      arm()
      let t = DispatchSource.makeTimerSource(queue: queue)
      t.schedule(deadline: .now() + poll, repeating: poll, leeway: .seconds(5))
      t.setEventHandler { [weak self] in
        guard let self, self.running else { return }
        if self.source == nil { self.arm() }
        self.tick()
      }
      t.resume()
      timer = t
      tick()
    }
  }

  public func stop() {
    queue.async { [self] in
      running = false
      timer?.cancel()
      timer = nil
      source?.cancel()
      source = nil
    }
  }

  private func arm() {
    guard source == nil else { return }
    let fd = open(inbox.directory, O_EVTONLY)
    guard fd >= 0 else { return }
    let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename],
                                                      queue: queue)
    s.setEventHandler { [weak self, weak s] in
      guard let self, let s, self.running else { return }
      if !s.data.isDisjoint(with: [.delete, .rename]) {
        s.cancel()
        self.source = nil
        self.inbox.prepare()
        self.arm()
      }
      self.tick()
    }
    s.setCancelHandler { close(fd) }
    s.resume()
    source = s
  }
}
