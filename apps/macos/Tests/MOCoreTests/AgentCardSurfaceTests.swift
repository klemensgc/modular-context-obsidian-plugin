// Karta agenta (`Glauka › <agent>`): dekodowanie odpowiedzi usługi, wiersze karty, wiersz czasu w każdym stanie
// czytania, linia klawiszy i gesty, karta z samych faktów, klient przez atrapę transportu. Dane zmyślone (agent `Landing`,
// projekt `storefront`).
import Foundation
import Testing
@testable import MOCore

private func json(state: String, card: [String: Any]? = nil, behind: Int = 0, resumesAt: Double? = nil, limit: String? = nil) -> [String: Any] {
  var c: [String: Any] = ["id": "w_0a1b2c3d", "state": state, "behind": behind]
  if let resumesAt { c["resumesAt"] = resumesAt }
  if let limit { c["limit"] = limit }
  c["card"] = card ?? NSNull()
  return ["ok": true, "card": c]
}

private let fullCard: [String: Any] = [
  "topic": "Sign-up form in two steps", "goal": "Split the sign-up form so the email comes first",
  "done": ["Step one with email only", "Validation messages", "Tests for both steps"], "now": "Writing the second step",
  "wants": "", "project": "storefront", "branch": "feat/two-step", "provider": "claude", "model": "claude-sonnet-5-5",
  "files": ["src/form.ts", "src/step2.ts"], "commits": ["1a2b3c4"], "turns": 38, "at": 1_900_000_000_000.0,
]

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

@Suite("Karta agenta")
struct AgentCardSurfaceTests {
  @Test func decodeFullCard() throws {
    let c = try #require(AgentCardData.decode(json(state: "fresh", card: fullCard)))
    #expect(c.state == .fresh)
    #expect(c.topic == "Sign-up form in two steps")
    #expect(c.done.count == 3)
    #expect(c.turns == 38)
    #expect(AgentCardSurface.meta(c) == "storefront · feat/two-step · Claude sonnet")
    #expect(AgentCardData.decode(["ok": true]) == nil)
    #expect(AgentCardData.decode(json(state: "weird")) == nil)
  }

  @Test func factsOnlyCardDrawsNoModelFieldEvenWhenSent() throws {
    for st in ["secret", "private"] {
      let c = try #require(AgentCardData.decode(json(state: st, card: fullCard)))
      #expect(c.factsOnly)
      #expect(c.topic.isEmpty && c.goal.isEmpty && c.done.isEmpty && c.now.isEmpty && c.wants.isEmpty)
      #expect(AgentCardSurface.rows(c).isEmpty)
      let facts = AgentCardSurface.facts(c, agent: "Landing")
      #expect(facts.map(\.label) == ["project", "branch", "files", "commits", "turns", "agent"])
      #expect(facts.first?.value == "storefront")
      #expect(AgentCardSurface.factsLine(c) != nil)
    }
  }

  @Test func decodeStripsControlAndDirectionCharacters() throws {
    var card = fullCard
    card["topic"] = "Fix\u{202E}gnp.exe\u{0007} now"
    card["now"] = String(repeating: "x", count: 400)
    let c = try #require(AgentCardData.decode(json(state: "fresh", card: card)))
    #expect(c.topic == "Fix gnp.exe now")
    #expect(c.now.count == 160)
  }

  @Test func rowsAndDimming() throws {
    let fresh = try #require(AgentCardData.decode(json(state: "fresh", card: fullCard)))
    let rows = AgentCardSurface.rows(fresh)
    #expect(rows.map(\.label) == ["goal", "done", "now", "asks"])
    #expect(rows.allSatisfy { $0.label.count <= 4 })
    #expect(rows.last?.text == "nothing" && rows.last?.tone == .muted)
    #expect(rows[2].tone == .text)
    for st in ["stale", "reading", "limit"] {
      let c = try #require(AgentCardData.decode(json(state: st, card: fullCard)))
      #expect(AgentCardSurface.rows(c)[2].tone == .muted, "now szarzeje: \(st)")
    }
    var asks = fullCard
    asks["wants"] = "Keep the old form behind a flag? yes / no"
    let w = try #require(AgentCardData.decode(json(state: "fresh", card: asks)))
    #expect(AgentCardSurface.rows(w).last?.tone == .text)
  }

  @Test func sixReadStatesGiveSixDifferentTimeLines() throws {
    let now = 1_900_000_120_000.0
    let states: [(String, Int, Double?, String?)] = [("fresh", 0, nil, nil), ("stale", 2, nil, nil), ("reading", 2, nil, nil),
                                                      ("none", 0, nil, nil), ("limit", 0, 1_900_003_600_000, "hour"), ("secret", 0, nil, nil)]
    var lines: [AgentCardSurface.TimeLine] = []
    var signals: [String] = []
    for (st, behind, until, lim) in states {
      let c = try #require(AgentCardData.decode(json(state: st, card: st == "none" ? nil : fullCard, behind: behind, resumesAt: until, limit: lim)))
      let l = AgentCardSurface.timeLine(c, agent: "Scraper", agentDone: false, nowMs: now, calendar: utc)
      lines.append(l)
      // Karta z samych faktów niesie swój stan zdaniem pod tytułem; wiersz czasu zostaje zwykły.
      signals.append(AgentCardSurface.factsLine(c) ?? l.text)
    }
    #expect(Set(signals).count == 6)
    #expect(lines[5].text == lines[0].text, "sekret: na dole zwykły wiersz czasu")
    #expect(lines[0].text == "as of 17:46 · 2 min ago · 38 turns")
    #expect(lines[0].sign == .blank && lines[0].tone == .muted)
    #expect(lines[1].text == "as of 17:46 · 2 turns behind" && lines[1].sign == .middot)
    #expect(lines[2].text == "reading 2 new turns…" && lines[2].sign == .dot)
    #expect(lines[3].text == "Nothing read yet. Glauka reads Scraper when its first turn ends.")
    #expect(lines[4].text == "Glauka used this hour’s calls. Reading resumes at 18:46." && lines[4].sign == .question && lines[4].tone == .text)
    let day = try #require(AgentCardData.decode(json(state: "limit", card: fullCard, resumesAt: 1_900_044_000_000, limit: "day")))
    #expect(AgentCardSurface.timeLine(day, agent: "Scraper", agentDone: false, nowMs: now, calendar: utc).text.hasPrefix("Glauka used today’s calls."))
    let codex = try #require(AgentCardData.decode(json(state: "codex")))
    #expect(AgentCardSurface.timeLine(codex, agent: "Docs", agentDone: false, nowMs: now, calendar: utc).text == "Glauka does not read Codex sessions yet.")
    // Codex bez Claude Code: stan z usługi, bez czytania na żądanie i bez zapowiedzi „Nothing read yet”.
    let noClaude = try #require(AgentCardData.decode(json(state: "needs-claude")))
    #expect(noClaude.state == .needsClaude && !AgentCardSurface.canRead(noClaude.state))
    #expect(AgentCardSurface.timeLine(noClaude, agent: "Docs", agentDone: false, nowMs: now, calendar: utc).text == NeedsClaude.codexCard)
    let fresh = try #require(AgentCardData.decode(json(state: "fresh", card: fullCard)))
    #expect(AgentCardSurface.timeLine(fresh, agent: "Landing", agentDone: true, nowMs: now, calendar: utc).text == "as of 17:46 · end of the last turn · 38 turns")
  }

  @Test func asOfFormats() {
    let at = 1_900_000_000_000.0
    #expect(AgentCardSurface.asOf(at, nowMs: at + 30_000, calendar: utc).ago == "just now")
    #expect(AgentCardSurface.asOf(at, nowMs: at + 59 * 60_000, calendar: utc).ago == "59 min ago")
    #expect(AgentCardSurface.asOf(at, nowMs: at + 3 * 3_600_000, calendar: utc).ago == "3 h ago")
    let older = AgentCardSurface.asOf(at, nowMs: at + 3 * 86_400_000, calendar: utc)
    #expect(older.asOf == "as of Mar 17, 17:46" && older.ago == nil)
  }

  @Test func keysPerStateFitAndNeverRereadWhileReadingOrLimited() {
    for st in AgentCardData.ReadState.allCases {
      for waiting in [false, true] {
        for back in [false, true] {
          let k = AgentCardSurface.keys(st, waiting: waiting, fromConversation: back)
          // Cała linia (lewa część, odstęp i prawa) mieści się w karcie 360 pt.
          #expect(SurfaceYield.keysWidth(k.left) + (k.right.isEmpty ? 0 : SurfaceTokens.keySpacing + SurfaceYield.keysWidth(k.right))
                  <= SurfaceTokens.width - 2 * SurfaceTokens.padSide)
          #expect(k.left.first?.word == (waiting ? "answer" : "terminal"))
          #expect(k.left.last?.key == "esc")
          #expect(k.left.last?.word == (back ? "back" : ""))
          // `⌘R` stoi w prawej części linii (pozycja poboczna), nigdy po lewej.
          #expect(!k.left.contains { $0.key == "⌘R" })
          let hasRead = k.right.contains { $0.key == "⌘R" }
          #expect(hasRead == ![.reading, .limit, .private, .codex, .needsClaude].contains(st), "⌘R w stanie \(st)")
        }
      }
    }
    #expect(AgentCardSurface.keys(.empty, waiting: false, fromConversation: false).right.first?.word == "read now")
    #expect(AgentCardSurface.keys(.fresh, waiting: false, fromConversation: false).right.first?.word == "read again")
  }

  @Test func gesturesNeverWriteToTheAgentAndIgnoreKeyRepeat() {
    #expect(AgentCardSurface.route("↵", state: .fresh, waiting: false, isRepeat: false) == .terminal)
    #expect(AgentCardSurface.route("↵", state: .fresh, waiting: true, isRepeat: false) == .answer)
    #expect(AgentCardSurface.route("↵", state: .fresh, waiting: true, isRepeat: true) == .none)
    #expect(AgentCardSurface.route("⌘R", state: .fresh, waiting: false, isRepeat: false) == .read)
    #expect(AgentCardSurface.route("⌘R", state: .fresh, waiting: false, isRepeat: true) == .none)
    #expect(AgentCardSurface.route("⌘R", state: .reading, waiting: false, isRepeat: false) == .none)
    #expect(AgentCardSurface.route("⌘R", state: .limit, waiting: false, isRepeat: false) == .none)
    #expect(AgentCardSurface.route("⌘R", state: .needsClaude, waiting: false, isRepeat: false) == .none)
    #expect(AgentCardSurface.route("esc", state: nil, waiting: false, isRepeat: false) == .back)
    #expect(AgentCardSurface.route("⌘↵", state: .fresh, waiting: true, isRepeat: false) == .none)
  }

  /// Karta nie przykrywa rozmowy na stałe: każde zdarzenie, które zaczyna coś na nowo, zamyka kartę; prawdziwy model
  /// rozmowy (otwarcie, pytanie pisane, odpowiedź planu), szkic i schowanie Glauki.
  @Test func cardYieldsToANewConversationQuestionAnswerDraftAndHiding() {
    var c = GlaukaConversation()
    func mark(loop: Bool = false, shown: Bool = true) -> AgentCardMark { AgentCardMark(conversation: c, loop: loop, shown: shown) }
    // Karta z menu wiersza przy zamkniętej rozmowie; skrót albo „Talk to Glauka” otwiera rozmowę.
    var old = mark()
    _ = c.tapOwl(now: 1_000)
    #expect(AgentCardSurface.yields(from: old, to: mark()), "nowa rozmowa")
    // Karta otwarta z rozmowy (`esc back`): pisanie w polu pod kartą nic nie zmienia, wysłane pytanie zamyka kartę.
    _ = c.pencil()
    old = mark()
    c.draft = "What is Docs waiting for?"
    #expect(!AgentCardSurface.yields(from: old, to: mark()), "sam szkic tekstu w polu")
    _ = c.submit(now: 2_000)
    #expect(AgentCardSurface.yields(from: old, to: mark()), "nowe pytanie")
    // Karta otwarta w czasie myślenia Glauki: odpowiedź zamyka kartę.
    old = mark()
    _ = c.planned(GlaukaDemo.q4, name: { _ in nil }, now: 3_000)
    #expect(AgentCardSurface.yields(from: old, to: mark()), "nowa odpowiedź")
    // Szkic albo Look, schowanie albo wyłączenie Glauki; pokazanie Glauki karty nie zamyka.
    old = mark()
    #expect(!AgentCardSurface.yields(from: old, to: mark()))
    #expect(AgentCardSurface.yields(from: old, to: mark(loop: true)), "szkic")
    #expect(AgentCardSurface.yields(from: old, to: mark(shown: false)), "schowana")
    #expect(!AgentCardSurface.yields(from: mark(shown: false), to: mark()), "pokazana przy otwarciu karty")
    // Zamknięcie rozmowy pod kartą nie zamyka karty; ponowne otwarcie już tak.
    _ = c.close()
    old = mark()
    #expect(!AgentCardSurface.yields(from: mark(), to: old))
    _ = c.tapOwl(now: 4_000)
    #expect(AgentCardSurface.yields(from: old, to: mark()))
  }

  /// Projekt prywatny przed pierwszą kartą (usługa: `private`, fakty ze ścieżki, `at = 0`): bez `⌘R`, bez daty 1970.
  @Test func privateProjectBeforeTheFirstCardHasNoReadKey() throws {
    let c = try #require(AgentCardData.decode(json(state: "private", card: ["project": "budget", "topic": "Budget for March", "at": 0])))
    #expect(c.factsOnly)
    #expect(c.topic.isEmpty)
    let k = AgentCardSurface.keys(c.state, waiting: false, fromConversation: false)
    #expect(!(k.left + k.right).contains { $0.key == "⌘R" })
    #expect(AgentCardSurface.route("⌘R", state: c.state, waiting: false, isRepeat: false) == .none)
    #expect(!AgentCardSurface.timeLine(c, agent: "Budget", agentDone: false, nowMs: 1_900_000_000_000, calendar: utc).text.contains("1970"))
  }

  @Test func titleStateKeepsFinishedAgentGreen() {
    #expect(AgentCardSurface.agentState(.done) == ("finished", .done))
    #expect(SurfaceTokens.dot(AgentCardSurface.agentState(.done).dot) == WidgetTokens.green)
    #expect(AgentCardSurface.agentState(.question).word == "needs you")
    #expect(AgentCardSurface.agentState(.failed).word == "stuck")
  }

  @Test func heightStaysUnderTheCap() throws {
    var long = fullCard
    long["goal"] = String(repeating: "g", count: 160)
    long["done"] = Array(repeating: String(repeating: "d", count: 120), count: 5)
    let c = try #require(AgentCardData.decode(json(state: "fresh", card: long)))
    #expect(AgentCardSurface.height(c) == SurfaceTokens.maxHeight)
    let none = try #require(AgentCardData.decode(json(state: "none")))
    #expect(AgentCardSurface.height(none) < 160)
  }

  @Test func clientPostsOpAndIdAndDecodes() throws {
    final class Poster: DaemonPoster, @unchecked Sendable {
      var calls: [(String, [String: Any])] = []
      var reply: LocalHTTPResult = .failed(timeout: false)
      func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
        calls.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
        completion(reply)
      }
    }
    let p = Poster()
    p.reply = .response(status: 200, body: try JSONSerialization.data(withJSONObject: json(state: "reading", card: fullCard, behind: 1)))
    let client = AgentCardClient(poster: p)
    nonisolated(unsafe) var got: Result<AgentCardData, GlaukaDeskFailure>?
    client.refresh(id: "p:0:3") { got = $0 }
    #expect(p.calls.first?.0 == "/api/glauka/card")
    #expect(p.calls.first?.1["op"] as? String == "refresh")
    #expect(p.calls.first?.1["id"] as? String == "p:0:3")
    #expect((try? got?.get())?.state == .reading)
    p.reply = .response(status: 501, body: Data("{\"ok\":false,\"error\":\"cards-unavailable\"}".utf8))
    client.get(id: "p:0:3") { got = $0 }
    #expect(got.map { if case .failure(.oldService) = $0 { return true } else { return false } } == true)
  }
}
