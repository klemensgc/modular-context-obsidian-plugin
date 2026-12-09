import Foundation
import MOCore
import Testing

@Suite struct GlaukaLeftRowsTests {
  /// W8: Look w wierszu pytania; pozycja poboczna (klawisz Look) po prawej.
  @Test func lookKeys() {
    let k = GlaukaLookRow.keys(phase: .listening, lookKey: "⌥V")
    #expect(k.left.map(\.key) == ["↵", "esc"])
    #expect(k.right.map { "\($0.key) \($0.word)" } == ["⌥V again sends"])
    #expect(GlaukaLookRow.keys(phase: .sent, lookKey: "⌥V").text == "esc stop")
    let secret = GlaukaLookRow.keys(phase: .askingSecret(kinds: ["key"]), lookKey: "⌥V")
    #expect(secret.text == "↵ send text only|send anyway|esc cancel")
    #expect(GlaukaLookRow.looking(advisor: nil) == "Looking…")
    #expect(GlaukaLookRow.looking(advisor: "Turtle") == "Looking… · Turtle")
    #expect(GlaukaLookRow.words(phase: .listening, heard: "", livePartials: true, spoke: false).text == GlaukaLookLineText.idleHint)
  }

  /// W9: czekanie to jeden wiersz w rozmowie, po 8 s dopowiedzenie.
  @Test func thinking() {
    #expect(GlaukaThinkingRow.text(since: 0, now: 1_000) == "Thinking…")
    #expect(GlaukaThinkingRow.text(since: 0, now: 9_000).hasPrefix("Thinking… reading"))
    #expect(GlaukaThinkingRow.keys.text == "esc stop")
  }

  private func two(singly: Bool) -> GlaukaDraftList {
    GlaukaDraftList([
      .init(id: "a", name: "Landing", prompt: "Cut the sign-up form"),
      .init(id: "b", name: "Deck", prompt: "Update slide 6", status: "working", busy: true),
    ], sendsSingly: singly)
  }

  /// W10: dwa szkice, wybór strzałkami, kolejność stała, wysyłka pojedyncza i następny dostaje fokus.
  @Test func twoDraftsSingly() {
    var l = two(singly: true)
    #expect(l.counter == "1/2")
    #expect(l.keys().text == "↵ send|↑↓ 1/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
    #expect(l.keys().right.map(\.key) == ["⌘D"])
    l.move(1)
    #expect(l.current?.name == "Deck" && l.counter == "2/2")
    #expect(l.items.map(\.id) == ["a", "b"])
    #expect(l.keys().left.first?.word == "send after its turn")
    l.move(-1)
    l.sent(now: 0)
    #expect(l.items[0].sentAt != nil && l.current?.name == "Deck" && l.counter == nil)
    #expect(l.keys(askFocus: true).text == "↵ tell Glauka|⇥ draft|esc|⌘D speak")
  }

  /// Bez wysyłki pojedynczej po stronie usługi `↵` uczciwie mówi, że idą wszystkie.
  @Test func twoDraftsAllAtOnce() {
    var l = two(singly: false)
    #expect(l.keys().left.first?.word == "send · all 2")
    l.sent(now: 0)
    #expect(l.isEmpty)
  }

  /// Szkice z planu: id = agentId, wysyłka pojedyncza, stan adresata z listy agentów.
  @Test func draftsFromPlan() {
    let card = ConfirmCard.send(planId: "p", deliveries: [
      CommanderDelivery(agentId: "a1", agentName: "Landing", prompt: "x"),
      CommanderDelivery(agentId: "a2", agentName: "Deck", prompt: "y"),
    ], phase: .ready)
    var l = GlaukaDraftList.from(card) { $0 == "a2" ? .init("working", busy: true) : nil }
    #expect(l.sendsSingly && l.items.map(\.id) == ["a1", "a2"])
    l.move(1)
    #expect(l.keys().left.first?.word == "send after its turn")
    let s = BubbleState(text: "", card: card)
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l).text == "↵ send after its turn|↑↓ 2/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
  }

  /// Adresat na własnym Macu: prompt idzie bez pytania. Model składa pełną linię; przy 360 pt ustępują ⌘D i ⌘C,
  /// przy 300 pt także ⇥ (jedna reguła, `SurfaceYield.keyLine`).
  @Test func ownMac() {
    let l = GlaukaDraftList([.init(id: "d", name: "Deploy", mac: "mini-2", prompt: "Pull main", ownMac: true)], sendsSingly: true)
    #expect(l.keys().text == "↵ run on mini-2 · no one is asked|⇥ Glauka|⌘C copy|esc|⌘D speak")
    #expect(SurfaceYield.keyLine(l.keys(), width: 360).text == "↵ run on mini-2 · no one is asked|⇥ Glauka|esc")
    #expect(SurfaceYield.keyLine(l.keys(), width: 300).text == "↵ run on mini-2 · no one is asked|esc")
    #expect(GlaukaDraftList.parkedKeys.text == "↵ open|⌘⌫ discard|esc")
  }

  /// W11: cofnięcie w linii klawiszy z sekundami po prawej; po czasie zwykła linia rozmowy.
  @Test func undoLine() {
    let u = UndoOffer(closeId: "c", count: 2, asked: 2, deadline: 5_000)
    let s = BubbleState(text: "Closed 2.", undo: u)
    #expect(GlaukaReplyRows.keys(state: s, now: 1_000).text == "↵ ask|⌘Z undo|esc|4 s")
    #expect(GlaukaReplyRows.keys(state: s, now: 6_000).text == "↵ ask|esc|⌘D speak")
  }
}
