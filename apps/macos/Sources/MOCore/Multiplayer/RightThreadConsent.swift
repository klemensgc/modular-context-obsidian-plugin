// Wpisy próśb przychodzących w rozmowie pod wcięciem (etap 3, MULTIPLAYER-OD-NOWA §1 zasada 4, §2.5): karta
// „Allow · Always allow · Decline” w wątku (także dla starego pytania do osoby `ask-person`, gdzie dotąd brakowało
// zgody dla agenta), „Start an agent · Decline” przy propozycji pracy, „Send · Decline” przy odpowiedzi trzymanej do
// przejrzenia, „Reply” przy pytaniu agenta do swojej osoby i „Stop” przy pracy agenta. Lekki sterownik bez drugiego
// `MultiplayerPanel` i bez klawiatury: czyta `GET inbox/{id}`, raz wysyła `seen`, gesty idą tymi samymi trasami co karta
// (`inbox/{id}/allow` z `executor: superagent`, `decline`, `start-agent`, `send`, `stop`; „Decline” przy propozycji pracy
// idzie trasą `stop`, bo prośba jest już po zgodzie). Rysunek: aplikacja.
//
// Zasady, których pilnuje (testy w `Etap3RozmowaTests`):
//   · nic nie wychodzi bez kliknięcia; „Allow” ożywa dopiero `allowDelayMs` po narysowaniu karty z tym skrótem
//     (`contentHash` z `card.superagent`), więc klik, który zaczął się przed zmianą treści, niczego nie zatwierdza;
//   · przy `why` (brak Claude Code, brak projektów, beta) „Allow” nie stoi: jedno zdanie, co nie działa;
//   · jeden gest naraz; po wyniku wątek czyta się od razu (`reread`).
import Foundation

/// Wpis prośby do rysunku.
public struct RightThreadConsentView: Equatable, Sendable {
  public var entry: RightThreadEntry
  /// nil = karta jeszcze się czyta.
  public var loaded: Bool
  /// „Your agent reads clinic-site, notes · read-only”.
  public var scopeLine: String?
  /// Pełne linie zakresu pod „What it can do”.
  public var scope: [String]
  public var scopeOpen: Bool
  /// „Allow” stoi (agent może) i ożył (`canAllow`), albo stoi jeszcze martwy (`allowSoon`).
  public var allow: Bool
  public var canAllow: Bool
  /// „Always allow” jest już włączone dla tej osoby (wtedy drugi przycisk nie stoi).
  public var alwaysOn: Bool
  /// Zdanie, gdy agent tutaj nie może („Your agent can’t answer: Claude Code isn’t on this Mac.”).
  public var bar: String?
  /// Tekst wpisu: propozycja pracy, pytanie agenta, odpowiedź trzymana do przejrzenia.
  public var text: String?
  public var busy: Bool
  /// Zdanie po odmowie usługi.
  public var said: String?

  public static let allowWord = "Allow"
  public static let alwaysWord = "Always allow"
  public static let declineWord = "Decline"
  public static let moreWord = "More…"
  public static let replyMyself = "Reply myself"
  public static let whatItCanDo = "What it can do"
  public static let startWord = "Start an agent"
  public static let sendWord = "Send"
  public static let replyWord = "Reply"
  public static let stopWord = "Stop"
  public static let needsChanges = "Your agent says this needs changes"
  public static let held = "Your agent · held for review"
  public static func asks(_ text: String) -> String { "Your agent asks you: \(text)" }
}

public final class RightThreadConsent {
  /// „Allow” ożywa sekundę po narysowaniu karty z tym skrótem.
  public static let allowDelayMs: Double = 1_000

  struct Card: Equatable {
    var entry: RightThreadEntry
    var card: MultiplayerInboxCard?
    var hash: String?
    var shownAt: Double = 0
    var seen = false
    var scopeOpen = false
    var busy = false
    var said: String?
  }

  private let client: MultiplayerClient
  private let clock: () -> Double
  private(set) var cards: [String: Card] = [:]
  /// Wołane po każdej zmianie wpisów.
  public var changed: () -> Void = {}
  /// Wątek czyta się od razu (po geście).
  public var reread: () -> Void = {}

  public init(client: MultiplayerClient, clock: @escaping () -> Double) {
    self.client = client
    self.clock = clock
  }

  /// Wpisy, które stoją teraz w wątku: nowe (albo ze zmienionym gestem) czytają swoją kartę, reszta przepada.
  public func sync(_ entries: [RightThreadEntry]) {
    let ids = Set(entries.map(\.taskId))
    var dirty = false
    for id in cards.keys where !ids.contains(id) { cards[id] = nil; dirty = true }
    for e in entries {
      if let c = cards[e.taskId], c.entry.need == e.need {
        if c.entry != e { cards[e.taskId]?.entry = e; dirty = true }
        continue
      }
      cards[e.taskId] = Card(entry: e)
      dirty = true
      read(e.taskId)
    }
    if dirty { changed() }
  }

  /// Wszystko zapomniane (wątek zamknięty, Multiplayer wyłączony).
  public func clear() {
    guard !cards.isEmpty else { return }
    cards = [:]
    changed()
  }

  private func read(_ id: String) {
    client.inboxCard(id: id) { [weak self] r in
      guard let self, self.cards[id] != nil, case let .success(card) = r, card.id == id else { return }
      let hash = card.superagent?.contentHash
      if self.cards[id]?.hash != hash || self.cards[id]?.card == nil { self.cards[id]?.shownAt = self.clock() }
      self.cards[id]?.card = card
      self.cards[id]?.hash = hash
      // Nadawca widzi „Seen” raz, gdy karta naprawdę stanęła w rozmowie.
      if card.state == "received", self.cards[id]?.seen == false {
        self.cards[id]?.seen = true
        self.client.seen(id: id) { _ in }
      }
      self.changed()
    }
  }

  /// Wpis do rysunku.
  public func view(_ e: RightThreadEntry) -> RightThreadConsentView {
    let c = cards[e.taskId]
    let sa = c?.card?.superagent
    let projects = (sa?.projects ?? []).map { MultiplayerPane.clean($0) }.filter { !$0.isEmpty }
    let scopeLine = projects.isEmpty ? nil
      : MultiplayerPane.fit("Your agent reads \(projects.prefix(3).joined(separator: ", ")) · read-only", "Your agent only reads · read-only", max: 64)
    let bar = RightThread.barLine(sa?.why ?? e.bar)
    let canTake = sa?.available == true && sa?.contentHash != nil && bar == nil
    let alive = c.map { clock() - $0.shownAt >= Self.allowDelayMs } ?? false
    var text: String?
    switch e.need {
    case .start: text = sa?.proposal.map { MultiplayerPane.clean($0.summary) }
    case .reply: text = sa?.ownerAsk.map { RightThreadConsentView.asks(MultiplayerQuestionPane.cleanMultiline($0.text)) }
    case .send: text = c?.card?.answer.map { MultiplayerPersonPane.answerText($0.text) }
    case .decide: text = nil
    }
    return RightThreadConsentView(entry: e, loaded: c?.card != nil, scopeLine: scopeLine, scope: (sa?.scope ?? []).map { MultiplayerPane.clean($0) },
                                  scopeOpen: c?.scopeOpen ?? false, allow: e.need == .decide && canTake,
                                  canAllow: e.need == .decide && canTake && alive && c?.busy == false,
                                  alwaysOn: sa?.alwaysAllow == true, bar: e.need == .decide ? bar : nil, text: text,
                                  busy: c?.busy ?? false, said: c?.said)
  }

  /// „What it can do”: pełne linie zakresu (drugi klik chowa).
  public func toggleScope(_ id: String) {
    guard cards[id] != nil else { return }
    cards[id]?.scopeOpen.toggle()
    changed()
  }

  /// „Allow” albo „Always allow”: zgoda na agenta, który odpowiada, ze skrótem karty, którą człowiek widział.
  public func allow(_ id: String, always: Bool) {
    guard let c = cards[id], !c.busy, c.entry.need == .decide, let card = c.card, let sa = card.superagent, sa.available,
          let hash = sa.contentHash, hash == c.hash, clock() - c.shownAt >= Self.allowDelayMs else { return }
    gesture(id) { done in self.client.allowSuperagent(id: id, contentHash: hash, always: always, done) }
  }

  /// „Decline” bez kroku powodu. Przed zgodą (`received`, `answer-ready`) trasą `decline`; propozycja pracy
  /// (`.start`: prośba już `allowed`, agent w `needs-person`) przyjmuje tylko `stop` — usługa odmawia `decline` po
  /// zgodzie (409 `state-changed`), a samodzielna karta kończy ją tym samym hamulcem.
  public func decline(_ id: String) {
    guard let c = cards[id], !c.busy else { return }
    if Self.endsByStop(c) {
      gesture(id) { done in self.client.stopAgent(id: id, done) }
    } else {
      gesture(id) { done in self.client.declineQuestion(id: id, reason: "", done) }
    }
  }

  /// Po zgodzie (`allowed`, `working`) prośbę kończy wyłącznie `stop`.
  static func endsByStop(_ c: Card) -> Bool {
    if let st = c.card?.state { return st == "allowed" || st == "working" }
    return c.entry.need == .start || c.entry.need == .reply
  }

  /// „Start an agent” przy propozycji pracy (skrót z karty).
  public func start(_ id: String) {
    guard let c = cards[id], !c.busy, c.entry.need == .start, let h = c.card?.startHash ?? c.card?.superagent?.proposal?.contentHash else { return }
    gesture(id) { done in self.client.startAgent(id: id, contentHash: h, done) }
  }

  /// „Send” przy odpowiedzi trzymanej do przejrzenia.
  public func sendHeld(_ id: String) {
    guard let c = cards[id], !c.busy, c.entry.need == .send else { return }
    gesture(id) { done in self.client.sendHeld(id: id, done) }
  }

  /// „Stop” przy pracy agenta tutaj (obniżenie zaufania: bez potwierdzenia).
  public func stop(_ id: String) {
    client.stopAgent(id: id) { [weak self] _ in self?.reread() }
  }

  private func gesture(_ id: String, _ call: (@escaping (MultiplayerCallResult) -> Void) -> Void) {
    cards[id]?.busy = true
    cards[id]?.said = nil
    changed()
    call { [weak self] r in
      guard let self else { return }
      self.cards[id]?.busy = false
      switch r {
      case .ok: break
      case let .refused(_, code):
        if code == "content-changed" || code == "state-changed" || code == "expired" { self.read(id) }
        self.cards[id]?.said = code.flatMap { ["no-claude", "no-projects", "not-in-beta"].contains($0) ? RightThread.barLine($0) : nil }
          ?? "That didn’t go through. Try again."
      case .failed:
        self.cards[id]?.said = "That didn’t go through. Try again."
      }
      self.changed()
      self.reread()
    }
  }
}
