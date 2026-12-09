// Set Up › Pick your advisors › „Add folder…” the real key way: `NSEvent` → `HubPanel.key` → `HubWindowHost.key` →
// `HubController`. The Hub asks the service to add and accept only the chosen path (`add-path`) for each advisor that is
// on, never saves the whole advisor or confirms all its paths; after the write it reads the list again, so a second
// folder does not drop the first; a refused write stays visible as a sentence in the step.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// Service stand-in: advisors in memory, `add-path` appends and accepts only that path; a write fails on request.
private final class Service: DaemonPoster, @unchecked Sendable {
  var advisors: [[String: Any]] = [
    advisor("first-principles", "The Builder", state: "ready", paths: []),
    advisor("leverage", "The Strategist", state: "paused-changed", paths: [["path": "/tmp/hub-test/A", "kind": "dir", "confirmed": false]]),
    advisor("offer", "The Closer", state: "ready", paths: []),
  ]
  var ops: [[String: Any]] = []
  var failFor: Set<String> = []
  var failure = (status: 500, code: "write-failed")

  static func advisor(_ id: String, _ name: String, state: String, paths: [[String: Any]]) -> [String: Any] {
    ["id": id, "name": name, "kind": "builtin", "enabled": true, "state": state, "prompt": ["text": "p", "changedOutside": state == "paused-changed"],
     "sources": ["vault": true, "recent": false, "paths": paths]]
  }

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    var status = 200
    var out: [String: Any] = ["ok": true]
    if path == GalleryClient.advisorsPath {
      ops.append(b)
      switch b["op"] as? String {
      case "list": out["advisors"] = [["id": "glauka", "name": "Glauka", "kind": "host", "enabled": true, "state": "ready"]] + advisors
      case "add-path":
        let id = b["id"] as? String ?? ""
        if failFor.contains(id) { status = failure.status; out = ["ok": false, "error": failure.code]; break }
        guard let i = advisors.firstIndex(where: { $0["id"] as? String == id }), let p = b["path"] as? String else { status = 404; break }
        var src = advisors[i]["sources"] as! [String: Any]
        src["paths"] = (src["paths"] as! [[String: Any]]) + [["path": p, "kind": "dir", "confirmed": true]]
        advisors[i]["sources"] = src
        out["advisor"] = advisors[i]
      default: status = 400; out = ["ok": false, "error": "bad-op"]
      }
    } else if path == GalleryClient.contextPath {
      out["report"] = ["files": [], "skipped": [], "chars": 10, "max": 24_000]
    } else {
      status = 404
    }
    let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
    DispatchQueue.main.async { completion(.response(status: status, body: data)) }
  }

  func ops(_ op: String) -> [[String: Any]] { ops.filter { $0["op"] as? String == op } }
}

private final class MemoryFlags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Waits off the main thread while the main queue runs the controller's callbacks.
private func until(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

/// A key as the window gets it: key down with the key code (126 up, 125 down, 36 Return).
private func press(_ host: HubWindowHost, _ code: UInt16, _ chars: String) {
  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                           characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
  host.key(HubPanel.key(e), isRepeat: false)
}

/// Focus on „Add folder…” with ↑/↓, then Return.
@MainActor private func pressAddFolder(_ host: HubWindowHost) {
  for _ in 0..<12 where host.focused()?.kind != .action(.addFolder) { press(host, 126, String(UnicodeScalar(NSUpArrowFunctionKey)!)) }
  for _ in 0..<12 where host.focused()?.kind != .action(.addFolder) { press(host, 125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
  #expect(host.focused()?.kind == .action(.addFolder), "focus on „Add folder…”")
  press(host, 36, "\r")
}

/// The „Something to read” row as the step shows it.
@MainActor private func readRow(_ c: HubController) -> String? {
  for b in c.model.screen?.blocks ?? [] {
    if case let .items(_, items) = b, let r = items.first(where: { $0.title == HubCopy.somethingToRead }) { return r.text }
  }
  return nil
}

/// An advisor's paths as the step shows them after the last read of the list.
@MainActor private func advisorPaths(_ c: HubController, _ id: String) -> [String] {
  for b in c.model.screen?.blocks ?? [] {
    if case let .items(_, items) = b, let a = items.first(where: { $0.advisor?.id == id })?.advisor { return a.paths.map(\.path) }
  }
  return []
}

@Suite(.serialized) struct HubAddFolderTests {
  @Test func addFolderAddsOnlyThatPathKeepsEarlierOnesAndShowsAFailedWrite() async throws {
    let service = Service()
    let (controller, host) = await MainActor.run { () -> (HubController, HubWindowHost) in
      var picks = ["/tmp/hub-test/B", "/tmp/hub-test/C", "/tmp/hub-test/D", "/tmp/hub-test/E\"", "/tmp/hub-test/F"]
      HubController.sources = HubController.Sources(
        poster: { _ in service },
        get: { _, _, done in DispatchQueue.main.async { done(.response(status: 200, body: Data("{\"ok\":true}".utf8))) } },
        remoteOn: { false }, secretsOn: { false }, hooks: { nil }, noticeNeeded: { false }, acknowledgeNotice: {},
        chooseItem: { picks.isEmpty ? nil : URL(fileURLWithPath: picks.removeFirst()) })
      let controller = HubController(start: .advisors, storage: MemoryFlags())
      let host = HubWindowHost(controller: controller)
      controller.select(.advisors)
      host.showStep()
      return (controller, host)
    }
    #expect(await until { service.ops("list").count >= 1 && host.lines.contains { $0.kind == .action(.addFolder) } })

    let addFolder = { @MainActor in pressAddFolder(host) }
    let paths: @MainActor (String) -> [String] = { advisorPaths(controller, $0) }

    await MainActor.run { addFolder() }
    #expect(await until { service.ops("add-path").count == 3 && service.ops("list").count >= 2 && paths("offer") == ["/tmp/hub-test/B"] })
    #expect(Set(service.ops("add-path").map { $0["id"] as? String ?? "" }) == ["first-principles", "leverage", "offer"])
    #expect(service.ops("add-path").allSatisfy { $0["path"] as? String == "/tmp/hub-test/B" })
    #expect(service.ops("save").isEmpty && service.ops("confirm").isEmpty, "the Hub never saves the whole advisor or confirms all paths")
    #expect(await MainActor.run { controller.model.problem } == nil)
    #expect(await until { readRow(controller)?.hasPrefix("/tmp/hub-test/B · ") == true })
    #expect(await MainActor.run { readRow(controller)?.contains("added for") } == false, "added for every advisor: no count")

    await MainActor.run { addFolder() }
    #expect(await until { paths("first-principles") == ["/tmp/hub-test/B", "/tmp/hub-test/C"] }, "after the second folder both show")
    #expect(await MainActor.run { paths("leverage") } == ["/tmp/hub-test/A", "/tmp/hub-test/B", "/tmp/hub-test/C"])

    service.failFor = ["offer"]
    await MainActor.run { addFolder() }
    let sentence = HubWindowText.addFolderFailed(["The Closer"], .bad("write-failed"))
    #expect(await until { controller.model.problem == sentence }, "a failed write stays visible")
    #expect(await MainActor.run { paths("offer") } == ["/tmp/hub-test/B", "/tmp/hub-test/C"])
    #expect(await MainActor.run { paths("first-principles").last } == "/tmp/hub-test/D")
    #expect(await until { readRow(controller)?.hasPrefix("/tmp/hub-test/D · added for 2 of 3 · ") == true },
            "a partial add says for how many advisors the path was added")

    // A refusal that trying again cannot fix gets its own sentence, not „Try again”.
    service.failure = (400, "bad-field")
    await MainActor.run { addFolder() }
    let badName = HubWindowText.addFolderFailed(["The Closer"], .bad("bad-field"))
    #expect(await until { controller.model.problem == badName })
    #expect(badName == "Not added for The Closer: this folder name can't be added here. Rename it or use Agent Gallery.")
    service.failure = (409, "layer-unreadable")
    await MainActor.run { addFolder() }
    let unreadable = HubWindowText.addFolderFailed(["The Closer"], .bad("layer-unreadable"))
    #expect(await until { controller.model.problem == unreadable })
    #expect(unreadable == "Not added for The Closer: this advisor's file can't be changed here. Add the folder in Agent Gallery.")
    #expect(!badName.contains("Try again") && !unreadable.contains("Try again"))
    await MainActor.run { HubController.sources = HubController.Sources() }
  }
}
