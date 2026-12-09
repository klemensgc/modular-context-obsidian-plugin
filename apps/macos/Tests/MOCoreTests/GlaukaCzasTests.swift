// GlaukaCzasTests: prośba do Glauki, na którą usługa nie odpowiedziała. Jeden scenariusz po drodze aplikacji: pole →
// `↵` (`submit`) → `SuperagentClient.plan` na atrapie transportu → 504 `model-timeout` → zdanie z limitem, prośba w polu
// → jedno `↵` → drugi plan z tą samą prośbą → jedna wymiana w rozmowie. Do tego zgodność limitów: sesja HTTP aplikacji
// nie może kończyć żądania wcześniej niż jego trasa.
import Foundation
import Testing
@testable import MOCore

private final class QueuePoster: DaemonPoster, @unchecked Sendable {
  private let lock = NSLock()
  private var queue: [LocalHTTPResult]
  private(set) var messages: [String] = []
  private(set) var limits: [Int] = []
  init(_ replies: [LocalHTTPResult]) { queue = replies }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lock.lock()
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    messages.append(o?["message"] as? String ?? "")
    limits.append(timeoutMs)
    let r = queue.isEmpty ? LocalHTTPResult.failed(timeout: false) : queue.removeFirst()
    lock.unlock()
    completion(r)
  }
}

private final class Box<T>: @unchecked Sendable { var v: T?; init() {} }

private let modelSilent = LocalHTTPResult.response(status: 504, body: Data(#"""
{"ok":false,"error":"Glauka got no answer from the model in 45 s. Nothing was sent.","reason":"model-timeout","limitS":45}
"""#.utf8))

private let planned = LocalHTTPResult.response(status: 200, body: Data(#"""
{"ok":true,"plan":{"id":"pl_1","source":"model","reply":"Here is a prompt for Docs.","expiresAt":0,
 "deliveries":[{"agentId":"p:0:1","agentName":"Docs","prompt":"Rewrite the install page in short steps so Sam can follow it."}],
 "glauka":{"v":1,"conversationId":"c_0123456789ab","intent":"command","lang":"en","say":"Here is a prompt for Docs.","points":[],
  "suggestions":[{"id":"s1","kind":"send","agentId":"p:0:1","label":"Send to Docs","planId":"pl_1","run":"tap"}],"refs":[],"journal":"ok"}}}
"""#.utf8))

@Suite struct GlaukaCzasTests {
  /// Wynik planu z atrapy (poster woła completion od razu).
  private func ask(_ client: SuperagentClient, _ message: String) -> Result<GlaukaPlanReply, CommanderFailure>? {
    let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    client.plan(message, aboutId: nil, conversationId: "c_0123456789ab", surface: "widget") { box.v = $0 }
    return box.v
  }

  @Test func modelMilczyProsbaZostajeJednoEnterPytaPonownie() throws {
    let poster = QueuePoster([modelSilent, planned])
    let client = SuperagentClient(poster: poster)
    let message = "Draft a prompt for Docs: rewrite the install page so Sam can follow it on a new Mac."
    var c = GlaukaConversation(conversationId: "c_0123456789ab")
    _ = c.tapOwl(now: 1_000)
    #expect(c.pencil() == [.focusText])
    c.draft = message
    // `↵` w polu.
    let fx = c.submit(now: 2_000)
    #expect(fx == [.releaseText, .plan(message: message, aboutId: nil)])
    #expect(c.phase == .thinking)
    // Czekanie widać: po 8 s linia liczy sekundy.
    #expect(c.thinkingLine(now: 5_000) == "Thinking…")
    #expect(c.thinkingLine(now: 49_000) == "Thinking… 47 s")
    guard case let .plan(m1, _) = fx.last, case let .failure(f)? = ask(client, m1) else { Issue.record("brak błędu"); return }
    #expect(f == .modelTimeout(seconds: 45))
    #expect(c.planFailed(GlaukaSentences.askFailure(f)) == [], "spóźniona odpowiedź nie przejmuje klawiatury")
    #expect(c.phase == .typing && c.draft == message, "prośba w polu, bez przepisywania")
    #expect(c.note == "The model didn't answer in 45 s. Your message is still here — click it and press ↵ to ask again.")
    #expect(c.exchanges.isEmpty)
    // Jedno `↵`: ta sama prośba idzie drugi raz i daje dokładnie jedną wymianę ze szkicem.
    let again = c.submit(now: 60_000)
    #expect(again == [.releaseText, .plan(message: message, aboutId: nil)])
    guard case let .plan(m2, _) = again.last, case let .success(reply)? = ask(client, m2) else { Issue.record("brak planu"); return }
    c.planned(reply, name: { _ in "Docs" }, now: 70_000)
    #expect(c.exchanges.count == 1 && c.exchanges[0].you == message)
    #expect(c.outgoingShown.map(\.name) == ["Docs"])
    #expect(c.note == nil && c.draft.isEmpty)
    #expect(poster.messages == [message, message])
    #expect(poster.limits == [CommanderRoute.plan.timeoutMs, CommanderRoute.plan.timeoutMs])
  }

  @Test func uslugaMilczyZdanieZLimitemTrasy() {
    let client = SuperagentClient(poster: QueuePoster([.failed(timeout: true)]))
    var c = GlaukaConversation()
    _ = c.tapOwl()
    _ = c.pencil()
    c.draft = "What is Docs doing?"
    _ = c.submit(now: 1_000)
    guard case let .failure(f)? = ask(client, "What is Docs doing?") else { Issue.record("brak błędu"); return }
    #expect(f == .timeout)
    _ = c.planFailed(GlaukaSentences.askFailure(f))
    #expect(c.note == "The agents service didn't answer in 110 s. Your message is still here — click it and press ↵ to ask again.")
    #expect(c.draft == "What is Docs doing?" && c.phase == .typing)
  }

  @Test func sesjaHTTPNieKonczyZadaniaPrzedJegoTrasa() {
    for limit in [CommanderRoute.plan.timeoutMs, GlaukaDraftRoute.draft.timeoutMs] {
      #expect(LocalHTTP.sessionLimitMs > limit, "limit sesji \(LocalHTTP.sessionLimitMs) ms ≤ limit trasy \(limit) ms")
    }
  }
}
