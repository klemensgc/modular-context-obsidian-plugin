// WidgetDomkniecieTests: dwa przypadki z odczytów PRAWDZIWEJ usługi, przez tę samą drogę co kontroler na migawce
// (dekoder → `WidgetModel` → `WidgetLines.body` / `WidgetAutoOpen.form`):
//   · skończona krótka tura (`/effort`, tura z samym pytaniem) zostaje zielona, ale nie wyprzedza pracującego
//     (`api-r3-c1.json`: wzorzec usługi z kontraktu R3);
//   · dwie sesje z Terminala w tym samym folderze pytają naraz: lista i karta pytania rozróżniają je skróconym tytułem
//     (`api-pytanie-prawdziwe.json`: GET /api/agents po nagranych hookach Claude Code 2.1.329).
import Foundation
import Testing
@testable import MOCore

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

private func json(_ name: String) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(name))) as? [String: Any])
}

private func model(_ body: [String: Any]) throws -> WidgetModel {
  WidgetModel(snapshot: try AgentsSnapshot.decode(try JSONSerialization.data(withJSONObject: body)))
}

private func lines(_ m: WidgetModel, mode: WidgetLinesBody.Mode = .lines) -> WidgetLinesBody {
  var i = WidgetInteraction()
  i.mode = mode
  return WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: WidgetR3Context(focus: m.focusMode),
                          keepOpen: false)
}

@Suite("Widget: krótka tura i dwie sesje w jednym folderze")
struct WidgetDomkniecieTests {
  @Test func krotkaTuraZielonaAleZaPracujacym() throws {
    // Wzorzec bez czekającej sesji z Terminala: trzy wiersze tabów mieszczą się w trzech liniach.
    var body = try json("api-r3-c1.json")
    let keep: Set<String> = ["p:0:3", "p:0:4", "p:0:7"]
    body["agents"] = ((body["agents"] as? [[String: Any]]) ?? []).filter { keep.contains($0["id"] as? String ?? "") }
    var mine = try #require(body["mine"] as? [String: Any])
    mine["others"] = [String]()
    mine["othersWaiting"] = [String]()
    body["mine"] = mine
    let m = try model(body)
    let effort = try #require(m.rows["p:0:4"]), deck = try #require(m.rows["p:0:3"])
    #expect(effort.group == "done" && effort.shortTurn && deck.group == "working")
    let b = lines(m)
    let ids = b.lines.compactMap(\.agentId)
    let le = try #require(ids.firstIndex(of: "p:0:4")), lw = try #require(ids.firstIndex(of: "p:0:3"))
    #expect(lw < le, "pracujący przed skończonym po krótkiej turze")
    let line = try #require(b.lines.first { $0.agentId == "p:0:4" })
    #expect(!line.dimDot, "kropka agenta, który skończył, zostaje zielona")
    // Klik w pas (D3): najpilniejszy z tych dwóch to pracujący, także gdy /effort stoi pierwszy na liście.
    #expect(WidgetUrgency.top(["p:0:4", "p:0:3"], rows: m.rows) == "p:0:3")
    // Lista: czekający, pracujący, śledzeni, reszta — skończony po długiej turze (przebieg 21 min) też stoi za
    // pracującym, ale jego ranga pilności (pas, klik w pas) zostaje wyższa niż skończonego po krótkiej turze.
    let wave = try #require(ids.firstIndex(of: "p:0:7"))
    #expect(lw < wave)
    let rw = try #require(b.lines.first { $0.agentId == "p:0:7" }?.rank)
    #expect(rw < line.rank)
  }

  @Test func dwieSesjeWTymSamymFolderzeRozroznioneTytulem() throws {
    let all = try json("api-pytanie-prawdziwe.json")
    var body = try #require(all["oneWaiting"] as? [String: Any])
    let second = try #require(all["twoWaiting"] as? [String: Any])
    // Druga sesja z Terminala w tym samym folderze co pierwsza (`a`).
    var row2 = try #require((second["agents"] as? [[String: Any]])?.first)
    row2["cwd"] = "/private/tmp/proba/a"
    body["agents"] = ((body["agents"] as? [[String: Any]]) ?? []) + [row2]
    var mine = try #require(body["mine"] as? [String: Any])
    mine["visible"] = ((mine["visible"] as? [String]) ?? []) + [row2["id"] as! String]
    body["mine"] = mine
    body["asks"] = ((body["asks"] as? [[String: Any]]) ?? []) + ((second["asks"] as? [[String: Any]]) ?? [])
    let m = try model(body)
    let ids = try #require(m.mine?.visible)
    #expect(ids.count == 2)
    let names = lines(m).lines.filter { $0.agentId != nil }.map(\.name)
    #expect(names.count == 2 && Set(names).count == 2, "dwie sesje w jednym folderze: różne nazwy w liście")
    #expect(names.allSatisfy { $0.hasPrefix("a") }, "etykieta miejsca zostaje na początku")
    // Karta pytania pod wcięciem (linia samoczynna każdej sesji) niesie tę samą nazwę co lista.
    for id in ids {
      let form = WidgetAutoOpen.form(.alarm(agentId: id), agent: m.rows[id], mine: m.isMine, linkUp: true, sending: false,
                                     memory: WidgetAutoOpenMemory())
      guard case let .open(o) = form else { Issue.record("karta \(id) nie rozłożyła się: \(form)"); continue }
      let card = try #require(lines(m, mode: .open(o)).open)
      #expect(names.contains(card.row.name), "karta pytania rozróżnia sesję tak jak lista")
    }
    // Dwie sesje o identycznym pełnym tytule w tym samym folderze: numer kolejny, ta sama nazwa w karcie pytania.
    var twin = body
    var rows = try #require(twin["agents"] as? [[String: Any]])
    rows[rows.count - 1]["name"] = rows[0]["name"]
    twin["agents"] = rows
    let mt = try model(twin)
    let twinNames = lines(mt).lines.filter { $0.agentId != nil }.map(\.name)
    #expect(Set(twinNames).count == 2 && twinNames.allSatisfy { $0.count <= WidgetList.labeledNameMax }, "\(twinNames)")
    #expect(Set(twinNames.map { $0.last.map(String.init) ?? "" }) == ["1", "2"], "\(twinNames)")
    for id in try #require(mt.mine?.visible) {
      let form = WidgetAutoOpen.form(.alarm(agentId: id), agent: mt.rows[id], mine: mt.isMine, linkUp: true, sending: false,
                                     memory: WidgetAutoOpenMemory())
      guard case let .open(o) = form else { Issue.record("karta \(id) nie rozłożyła się: \(form)"); continue }
      #expect(twinNames.contains(try #require(lines(mt, mode: .open(o)).open).row.name))
    }
    // Jedna sesja w folderze: sama etykieta, bez tytułu.
    let alone = try model(try #require(all["oneWaiting"] as? [String: Any]))
    #expect(lines(alone).lines.compactMap { $0.agentId != nil ? $0.name : nil } == ["a"])
  }
}
