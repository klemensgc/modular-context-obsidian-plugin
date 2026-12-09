// Update request from the Obsidian plugin (contract K-B, K0-113): decision, file handling and the watcher, all in a
// directory from mktemp. Never touches ~/.modular-context.
import Foundation
import Testing
@testable import MOCore

@Suite struct UpdateRequestTests {
  static func tmp() -> String {
    var t = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("mo-update-request-XXXXXX").utf8CString)
    let p = t.withUnsafeMutableBufferPointer { mkdtemp($0.baseAddress!) }
    let d = p.map { String(cString: $0) } ?? NSTemporaryDirectory()
    return (d as NSString).resolvingSymlinksInPath
  }

  static func request(_ version: String) -> Data {
    Data(#"{"version":"\#(version)","from":"obsidian-plugin","at":"2030-01-01T00:00:00Z"}"#.utf8)
  }

  /// Plugin-style write: tmp file + rename.
  static func write(_ data: Data, in dir: String) throws {
    let tmp = DockPaths.join(dir, ".update-request.json.tmp")
    try data.write(to: URL(fileURLWithPath: tmp))
    #expect(rename(tmp, DockPaths.join(dir, UpdateRequest.fileName)) == 0)
  }

  // MARK: versions

  @Test(arguments: [
    ("2.6.0", "1.1.0-beta.7", ComparisonResult.orderedDescending),
    ("2.6.0", "2.6.0", .orderedSame),
    ("2.5.9", "2.6.0", .orderedAscending),
    ("2.6.0", "2.6.0-beta.3", .orderedDescending),
    ("2.6.0-beta.10", "2.6.0-beta.9", .orderedDescending),
    ("2.6.0-beta", "2.6.0-beta.1", .orderedAscending),
    ("2.6.0-alpha.1", "2.6.0-beta.1", .orderedAscending),
    ("2.10.0", "2.9.9", .orderedDescending),
    ("v2.6.0", "2.6.0", .orderedSame),
    ("2.6.0+build.20", "2.6.0", .orderedSame),
  ])
  func porownanieWersji(a: String, b: String, expected: ComparisonResult) {
    #expect(ReleaseVersion.compare(a, b) == expected)
  }

  @Test(arguments: ["", "2.6", "2.6.0.1", "2..0", "x.y.z", "2.6.0-", "2.6.0-be ta", "02.6.0a", "1234567890.0.0"])
  func zlaWersja(_ s: String) {
    #expect(ReleaseVersion(s) == nil)
  }

  // MARK: decision

  @Test func nowszaToSprawdzenie() {
    #expect(UpdateRequest.decide(Self.request("2.6.0"), ownVersion: "1.1.0-beta.7") == .check(version: "2.6.0"))
  }

  @Test func rownaIStarszaToTylkoUsuniecie() {
    #expect(UpdateRequest.decide(Self.request("2.6.0"), ownVersion: "2.6.0") == .stale(version: "2.6.0"))
    #expect(UpdateRequest.decide(Self.request("2.5.0"), ownVersion: "2.6.0") == .stale(version: "2.5.0"))
  }

  @Test func zepsutyPlik() {
    let own = "2.6.0"
    #expect(UpdateRequest.decide(Data("not json".utf8), ownVersion: own) == .corrupt)
    #expect(UpdateRequest.decide(Data("[]".utf8), ownVersion: own) == .corrupt)
    #expect(UpdateRequest.decide(Data(#"{"from":"obsidian-plugin"}"#.utf8), ownVersion: own) == .corrupt)
    #expect(UpdateRequest.decide(Data(#"{"version":7}"#.utf8), ownVersion: own) == .corrupt)
    #expect(UpdateRequest.decide(Self.request("latest"), ownVersion: own) == .corrupt)
    let big = Data((#"{"version":"2.7.0","pad":""# + String(repeating: "x", count: 5000) + #""}"#).utf8)
    #expect(UpdateRequest.decide(big, ownVersion: own) == .corrupt)
  }

  /// Own version unreadable (unusual build): a valid request still asks Sparkle, which compares build numbers itself.
  @Test func wlasnaWersjaNieczytelna() {
    #expect(UpdateRequest.decide(Self.request("2.6.0"), ownVersion: "dev") == .check(version: "2.6.0"))
  }

  @Test func katalogWDomu() {
    #expect(UpdateRequest.directory(home: "/Users/a") == "/Users/a/.modular-context/app")
  }

  // MARK: file

  @Test func nowszaWywolujeSprawdzenieIUsuwaPlik() throws {
    let dir = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let inbox = UpdateRequestInbox(directory: dir)
    try Self.write(Self.request("2.6.0"), in: dir)
    var asked: [String] = []
    #expect(inbox.process(ownVersion: "1.1.0-beta.7") { asked.append($0) } == .checked(version: "2.6.0"))
    #expect(asked == ["2.6.0"])
    #expect(!FileManager.default.fileExists(atPath: inbox.file))
    // Nothing left: the next read does nothing.
    #expect(inbox.process(ownVersion: "1.1.0-beta.7") { asked.append($0) } == .none)
    #expect(asked == ["2.6.0"])
  }

  @Test func starszaUsuwaBezSprawdzenia() throws {
    let dir = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let inbox = UpdateRequestInbox(directory: dir)
    try Self.write(Self.request("2.6.0"), in: dir)
    var asked = 0
    #expect(inbox.process(ownVersion: "2.6.0") { _ in asked += 1 } == .stale(version: "2.6.0"))
    #expect(asked == 0)
    #expect(!FileManager.default.fileExists(atPath: inbox.file))
  }

  @Test func zepsutyUsuwaBezSprawdzenia() throws {
    let dir = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let inbox = UpdateRequestInbox(directory: dir)
    try Self.write(Data("{".utf8), in: dir)
    var asked = 0
    #expect(inbox.process(ownVersion: "2.6.0") { _ in asked += 1 } == .corrupt)
    #expect(asked == 0)
    #expect(!FileManager.default.fileExists(atPath: inbox.file))
  }

  /// A link under the request name is not read; the link itself goes, its target stays.
  @Test func dowiazanieNieJestCzytane() throws {
    let dir = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let target = DockPaths.join(dir, "target.json")
    try Self.request("9.9.9").write(to: URL(fileURLWithPath: target))
    let inbox = UpdateRequestInbox(directory: dir)
    try FileManager.default.createSymbolicLink(atPath: inbox.file, withDestinationPath: target)
    var asked = 0
    #expect(inbox.process(ownVersion: "2.6.0") { _ in asked += 1 } == .corrupt)
    #expect(asked == 0)
    #expect(FileManager.default.fileExists(atPath: target))
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: inbox.file)) == nil)
  }

  @Test func katalogPodNazwaPlikuZostaje() throws {
    let dir = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let inbox = UpdateRequestInbox(directory: dir)
    try FileManager.default.createDirectory(atPath: inbox.file, withIntermediateDirectories: false)
    #expect(inbox.process(ownVersion: "2.6.0") { _ in } == .removeFailed)
    var isDir: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: inbox.file, isDirectory: &isDir) && isDir.boolValue)
  }

  @Test func przygotowanieTworzyKatalog0700() throws {
    let root = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let dir = UpdateRequest.directory(home: root)
    #expect(UpdateRequestInbox(directory: dir).prepare())
    let perms = try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? NSNumber
    #expect(perms?.intValue == 0o700)
    // Existing directory: permissions untouched.
    #expect(chmod(dir, 0o755) == 0)
    #expect(UpdateRequestInbox(directory: dir).prepare())
    let after = try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? NSNumber
    #expect(after?.intValue == 0o755)
  }

  // MARK: watcher

  /// Start reads once; a rename into the directory is picked up by the directory source long before the poll timer.
  @Test func obserwatorWidziStartIZmianeKatalogu() async throws {
    let root = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let dir = UpdateRequest.directory(home: root)
    let inbox = UpdateRequestInbox(directory: dir)
    let queue = DispatchQueue(label: "update-request-test")
    let box = Box()
    let w = UpdateRequestWatcher(inbox: inbox, queue: queue, poll: 3600) {
      box.ticks += 1
      _ = inbox.process(ownVersion: "1.1.0-beta.7") { box.asked.append($0) }
    }
    w.start()
    defer { w.stop() }
    #expect(await Self.waitUntil { queue.sync { box.ticks >= 1 } })
    #expect(FileManager.default.fileExists(atPath: dir))
    try Self.write(Self.request("2.6.0"), in: dir)
    #expect(await Self.waitUntil { queue.sync { box.asked == ["2.6.0"] } })
    #expect(await Self.waitUntil { !FileManager.default.fileExists(atPath: inbox.file) })
  }

  /// The directory removed and created again: the watcher re-arms and still sees the next request.
  @Test func obserwatorPoUsunieciuKatalogu() async throws {
    let root = Self.tmp()
    defer { try? FileManager.default.removeItem(atPath: root) }
    let dir = UpdateRequest.directory(home: root)
    let inbox = UpdateRequestInbox(directory: dir)
    let queue = DispatchQueue(label: "update-request-test-2")
    let box = Box()
    let w = UpdateRequestWatcher(inbox: inbox, queue: queue, poll: 3600) {
      box.ticks += 1
      _ = inbox.process(ownVersion: "2.6.0") { box.asked.append($0) }
    }
    w.start()
    defer { w.stop() }
    #expect(await Self.waitUntil { queue.sync { box.ticks >= 1 } })
    try FileManager.default.removeItem(atPath: dir)
    #expect(await Self.waitUntil { FileManager.default.fileExists(atPath: dir) })
    try Self.write(Self.request("2.7.0"), in: dir)
    #expect(await Self.waitUntil { queue.sync { box.asked == ["2.7.0"] } })
  }

  final class Box: @unchecked Sendable {
    var ticks = 0
    var asked: [String] = []
  }

  static func waitUntil(seconds: Double = 5, _ cond: @escaping @Sendable () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return cond()
  }
}
