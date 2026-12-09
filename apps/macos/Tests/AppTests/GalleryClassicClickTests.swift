// Agent Gallery in the classic window, clicked the real way: the window's host (`GalleryHost.click`, the same call its
// switches and buttons make; `GalleryHost.key`, the same call the window makes for a key) wired to a real
// `GlaukaDeskController` with real `GalleryClient` and `GalleryPromptsClient` on a service stand-in that records every
// call. No window is shown, no port is touched.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Service: DaemonPoster, @unchecked Sendable {
  var advisors: [[String: Any]] = []
  var calls: [(path: String, body: [String: Any])] = []

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
    calls.append((path, b))
    let (status, o) = answer(path, b)
    let data = (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    completion(.response(status: status, body: data))
  }

  private func list() -> [String: Any] { ["ok": true, "advisors": advisors, "limits": ["enabled": 5], "dir": "/tmp/gallery/advisors"] }

  private func answer(_ path: String, _ b: [String: Any]) -> (Int, [String: Any]) {
    let op = b["op"] as? String ?? ""
    switch path {
    case GalleryClient.advisorsPath:
      guard let i = advisors.firstIndex(where: { $0["id"] as? String == b["id"] as? String }) else { return (200, list()) }
      switch op {
      case "enable": advisors[i]["enabled"] = b["on"] as? Bool ?? false; return (200, list())
      case "confirm":
        advisors[i]["state"] = "ready"
        if var src = advisors[i]["sources"] as? [String: Any], let ps = src["paths"] as? [[String: Any]] {
          src["paths"] = ps.map { var p = $0; p["confirmed"] = true; return p }
          advisors[i]["sources"] = src
        }
        return (200, ["ok": true, "advisor": advisors[i]])
      case "save":
        if var src = advisors[i]["sources"] as? [String: Any] {
          src["vault"] = (b["sources"] as? [String: Any])?["vault"] ?? src["vault"]
          advisors[i]["sources"] = src
        }
        return (200, ["ok": true, "advisor": advisors[i]])
      default: return (200, list())
      }
    case GalleryClient.contextPath: return (200, ["ok": true, "files": [], "skipped": [], "chars": 0, "max": 24000])
    case GlaukaDeskController.workPath: return (200, ["ok": true, "entries": [], "total": 0, "bytes": 0, "projects": []])
    default: return (404, ["ok": false, "error": "old-service"])
    }
  }

  func count(_ op: String) -> Int { calls.filter { $0.path == GalleryClient.advisorsPath && $0.body["op"] as? String == op }.count }
}

private func advisor(_ id: String, _ name: String, enabled: Bool, state: String = "ready", paths: [[String: Any]] = []) -> [String: Any] {
  ["id": id, "name": name, "perspective": "Looks for the weak spot.", "color": "moss", "kind": "custom", "enabled": enabled,
   "order": 1, "look": ["kind": "initials"],
   "prompt": ["text": "Find the weakest claim first.", "bytes": 29, "max": 8192, "path": "/tmp/gallery/advisors/\(id)/persona.md"],
   "sources": ["vault": true, "recent": false, "paths": paths], "state": state]
}

private let glauka: [String: Any] = ["id": "glauka", "name": "Glauka", "perspective": "Writes and sends your prompts.", "kind": "host",
                                     "enabled": true, "order": 0, "look": ["kind": "pet"], "prompt": ["text": "", "bytes": 0, "max": 8192],
                                     "sources": ["vault": true, "recent": true, "paths": []], "state": "ready"]

@MainActor
private func settle(_ until: () -> Bool = { false }) {
  let end = Date().addingTimeInterval(1)
  repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } while Date() < end && !until()
}

@MainActor
private func rig() -> (Service, GalleryHost) {
  let s = Service()
  s.advisors = [glauka,
                advisor("skeptic", "Skeptic", enabled: false, state: "paused-paths",
                        paths: [["path": "/tmp/gallery/projects/notes", "kind": "dir", "confirmed": false]]),
                advisor("offer", "Value", enabled: false)]
  let c = GlaukaDeskController(port: 47_963, poster: s)
  c.loadGallery()
  settle { c.gallery.availability == .ready }
  return (s, GalleryHost(controller: c))
}

@MainActor
struct GalleryClassicClickTests {
  @Test func switchInTheListPutsAnAdvisorInTheMenu() {
    let (s, h) = rig()
    h.click(.toggleMenu("offer", on: true))
    settle { h.gallery.list.advisors.first { $0.id == "offer" }?.enabled == true }
    #expect(s.calls.contains { $0.body["op"] as? String == "enable" && $0.body["id"] as? String == "offer" && $0.body["on"] as? Bool == true })
    #expect(h.gallery.list.advisors.first { $0.id == "offer" }?.enabled == true)
  }

  /// Trust line: the waiting paths come in only through the button (or a fresh ⌘↵ on its row), never Enter or space.
  @Test func allowThesePathsOnlyByItsButton() {
    let (s, h) = rig()
    h.click(.openAgent("skeptic"))
    #expect(h.nav.screen == .agent("skeptic"))
    let row = h.rows.first { $0.raisesTrust }
    #expect(row?.help == "/tmp/gallery/projects/notes", "the whole waiting path stands with the button")
    h.nav.focus = row?.id
    h.key(.enter, isRepeat: false, editing: false)
    h.key(.space, isRepeat: false, editing: false)
    h.key(.commandEnter, isRepeat: true, editing: false)
    settle()
    #expect(s.count("confirm") == 0)
    h.click(.confirm(id: "skeptic", what: "paths"))
    settle { s.count("confirm") == 1 }
    #expect(s.count("confirm") == 1)
    #expect(s.calls.last { $0.body["op"] as? String == "confirm" }?.body["what"] as? String == "paths")
  }

  /// A context switch changes the draft only; the service hears about it on Save.
  @Test func contextSwitchSavesOnlyOnSave() {
    let (s, h) = rig()
    h.click(.openAgent("offer"))
    h.click(.setVault(false))
    settle()
    #expect(h.gallery.edit?.vault == false)
    #expect(s.count("save") == 0)
    h.click(.save)
    settle { s.count("save") == 1 }
    #expect(s.count("save") == 1)
    #expect(h.nav.screen == .agent("offer"))
  }

  @Test func sidebarOpensWorkAndComesBack() {
    let (s, h) = rig()
    h.select(.work)
    settle { h.controller.work.loaded }
    #expect(h.nav.screen == .work && h.nav.page == .work)
    #expect(s.calls.contains { $0.path == GlaukaDeskController.workPath })
    h.select(.agents)
    #expect(h.nav.screen == .list)
    // From a new agent the sidebar does not leave the form: Cancel or „‹ Agents” do.
    h.click(.newAgent)
    #expect(!h.canSelect(.work))
    h.select(.work)
    #expect(h.nav.screen == .newAgent)
  }

  @Test func yourPromptsVaultAndSentStayHidden() {
    let (_, h) = rig()
    let ids = Set(h.rows.map(\.id))
    #expect(ids.isDisjoint(with: ["s:prompts", "s:vault", "s:sent"]))
  }
}
