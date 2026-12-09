// Stan odpowiedzi Glauki (WP-DESKTOP DT-11; K0-58, K0-62, K0-83, K0-84; makiety `Notch-dyktowanie`,
// `Notch-odpowiedz-glauki`): odpowiedź planu jako jedna linia (czytana na głos przez `SpeechCoordinator`), karta wysyłki
// (Send / Cancel) dla `deliveries`, karta Start dla `spawn` — bez pola tekstowego i bez trybu auto, nic nie wychodzi
// bez kliknięcia — oraz „Closed N · Undo” przez 5 s po zamknięciu wykonanym przez demon (`undo` z planu, `POST
// /api/close/undo`; po czasie albo 410 → „Too late”). Stany błędu po angielsku, z kodu `CommanderFailure` (polskie
// komunikaty demona nie trafiają na ekran). Reduktor: wejście + chwila (ms zegara monotonicznego aplikacji) → stan
// rysowany przez lewą powierzchnię przy postaci (`GlaukaReplySurface`) i efekty wykonywane przez `WidgetVoice`. Bez AppKit.
import Foundation

/// Ton linii dymka (kolor głośnika i tekstu).
public enum BubbleTone: Equatable, Sendable {
  /// Odpowiedź Glauki.
  case reply
  /// Krótka informacja (wysłane, uruchomione, cofnięte).
  case info
  /// Coś się nie udało.
  case error
}

/// Stan karty potwierdzenia.
public enum CardPhase: Equatable, Sendable {
  case ready
  /// Żądanie w drodze (przyciski wygaszone).
  case working
}

/// Karta do potwierdzenia kliknięciem.
public enum ConfirmCard: Equatable, Sendable {
  /// `deliveries` planu: Send / Cancel.
  case send(planId: String, deliveries: [CommanderDelivery], phase: CardPhase)
  /// `spawn` planu: Start / Cancel (K0-62: jawne potwierdzenie, bez trybu auto).
  case start(CommanderSpawn, phase: CardPhase)

  public var phase: CardPhase {
    switch self {
    case let .send(_, _, p), let .start(_, p): return p
    }
  }

  /// Tytuł karty (EN).
  public var title: String {
    switch self {
    case let .send(_, d, _):
      let names = d.map { $0.agentName.isEmpty ? "agent" : $0.agentName }
      if names.count <= 2 { return "Send to " + names.joined(separator: " and ") }
      return "Send to \(names[0]), \(names[1]) +\(names.count - 2)"
    case let .start(s, _):
      let label = s.projectLabel.isEmpty ? "project" : s.projectLabel
      return "Start \(s.provider == "codex" ? "Codex" : "Claude") in \(label)"
    }
  }

  /// Podgląd tekstu, który wyjdzie (pierwszy prompt; puste przy spawn bez promptu).
  public var preview: String {
    switch self {
    case let .send(_, d, _): return d.first?.prompt ?? ""
    case let .start(s, _): return s.prompt
    }
  }

  /// Etykieta głównego przycisku.
  public var confirmLabel: String {
    switch self {
    case .send: return "Send"
    case .start: return "Start"
    }
  }
}

/// „Closed N · Undo” z odliczaniem.
public struct UndoOffer: Equatable, Sendable {
  public let closeId: String
  public let count: Int
  /// Ile zamknięć prosił plan (gdy demon zamknął mniej: „Closed 1 of 2”).
  public let asked: Int
  /// Koniec okna (ms zegara aplikacji).
  public let deadline: Double
  public internal(set) var undoing = false

  public init(closeId: String, count: Int, asked: Int, deadline: Double, undoing: Bool = false) {
    self.closeId = closeId
    self.count = count
    self.asked = asked
    self.deadline = deadline
    self.undoing = undoing
  }

  /// Sekundy do końca okna, zaokrąglone w górę (0 = po czasie).
  public func secondsLeft(at now: Double) -> Int {
    max(0, Int(((deadline - now) / 1000).rounded(.up)))
  }
}

/// Wysłany szkic, który zostaje w rozmowie jako `✓ Landing sent · 14:02`.
public struct SentDraft: Equatable, Sendable {
  public var name: String
  public var at: Double
  public init(name: String, at: Double) {
    self.name = name
    self.at = at
  }
}

/// To, co widać pod widgetem.
public struct BubbleState: Equatable, Sendable {
  /// Główna linia (odpowiedź albo informacja).
  public var text: String
  public var tone: BubbleTone
  /// Druga linia (np. co demon pominął); nil = brak.
  public var note: String?
  /// Glauka myśli (plan w drodze): trzy kropki zamiast głośnika.
  public var thinking: Bool
  public var undo: UndoOffer?
  public var card: ConfirmCard?
  /// Twoja prośba, na którą odpowiada Glauka (wiersz `› …` nad odpowiedzią); nil = brak.
  public var asked: String?
  /// Szkice już wysłane z tej odpowiedzi: nazwa adresata i chwila wysłania (ms zegara ściennego).
  public var sent: [SentDraft] = []
  /// Szkic odłożony klawiszem esc: jedna linia z `↵ open` i `discard`.
  public var parked: Bool = false
  /// Brak Claude Code: zdanie o tym, co działa bez niego, pole pytania nieaktywne, jedna akcja „Install Claude Code”.
  public var needsClaude: Bool = false

  public init(text: String, tone: BubbleTone = .reply, note: String? = nil, thinking: Bool = false,
              undo: UndoOffer? = nil, card: ConfirmCard? = nil) {
    self.text = text
    self.tone = tone
    self.note = note
    self.thinking = thinking
    self.undo = undo
    self.card = card
  }
}

/// Efekt do wykonania przez aplikację.
public enum BubbleEffect: Equatable, Sendable {
  /// Przeczytaj odpowiedź (`SpeechCoordinator.say(_, source: .reply)`).
  case speak(String)
  /// `POST /api/commander/send {planId}` — tylko po kliknięciu „Send”.
  case send(planId: String)
  /// `POST /api/commander/send {planId, agentId}` — jeden szkic z kilku; reszta planu czeka na swój `↵`.
  case sendOne(planId: String, agentId: String)
  /// `POST /api/spawn {…, confirm:true}` — tylko po kliknięciu „Start”.
  case spawn(CommanderSpawn)
  /// `POST /api/close/undo {closeId}`.
  case undo(closeId: String)
  /// Linia logu (klasy, bez tekstu).
  case log(String)
}

public struct BubbleModel: Equatable, Sendable {
  /// Okno „Undo” (demon: `CLOSE_GRACE_MS` 5000; strona: `CLOSE_UNDO_MS`).
  public static let undoWindowMs: Double = 5_000
  /// Jak długo zostaje sama odpowiedź bez karty i bez „Undo”.
  public static let replyHoldMs: Double = 12_000
  /// Jak długo zostaje krótka informacja albo błąd.
  public static let noticeHoldMs: Double = 4_000

  public private(set) var state: BubbleState?
  private var hideAt: Double?

  public init() {}

  // MARK: plan

  /// Tekst oddany Glauce: dymek z kropkami (bez treści nagrania — ta zostaje w mikrofonie widgetu).
  public mutating func asking(now: Double, text: String? = nil) {
    state = BubbleState(text: "", tone: .reply, note: nil, thinking: true, undo: nil, card: nil)
    state?.asked = text
    hideAt = nil
  }

  /// Odpowiedź planu.
  public mutating func planned(_ r: CommanderPlanReply, now: Double) -> [BubbleEffect] {
    let p = r.plan
    let outcome = BubbleModel.closeOutcome(r)
    var card: ConfirmCard?
    if let s = p.spawn {
      card = .start(s, phase: .ready)
    } else if !p.deliveries.isEmpty {
      card = .send(planId: p.id, deliveries: p.deliveries, phase: .ready)
    }
    var undo: UndoOffer?
    if let h = r.undo, !h.ids.isEmpty {
      undo = UndoOffer(closeId: h.closeId, count: h.ids.count, asked: max(outcome.asked, h.ids.count),
                       deadline: now + BubbleModel.undoWindowMs)
    }
    let asked = state?.asked
    state = BubbleState(text: p.reply, tone: .reply, note: outcome.note, thinking: false, undo: undo, card: card)
    state?.asked = asked
    hideAt = card == nil && undo == nil ? now + BubbleModel.replyHoldMs : nil
    var out: [BubbleEffect] = [.speak(p.reply)]
    out.append(.log("glauka.plan deliveries=\(p.deliveries.count) actions=\(p.actions.count) spawn=\(p.spawn == nil ? 0 : 1) undo=\(undo == nil ? 0 : 1)"))
    return out
  }

  /// Klik w postać, Write, Speak albo Look bez Claude Code: nic nie wychodzi do usługi i zrzut nie powstaje.
  public mutating func needsClaude(now: Double) {
    var s = BubbleState(text: NeedsClaude.glaukaBubble, tone: .info)
    s.needsClaude = true
    state = s
    hideAt = now + BubbleModel.replyHoldMs
  }

  /// Plan się nie udał (albo wiadomość odrzucona przed wysłaniem).
  public mutating func planFailed(_ f: CommanderFailure, now: Double) -> [BubbleEffect] {
    if f == .needsClaude {
      // Usługa nie ma Claude Code: ten sam spokojny stan co przy kliknięciu postaci, ze zdaniem „Nothing was sent.”
      needsClaude(now: now)
      state?.text = NeedsClaude.glaukaNothingSent
      return [.log("glauka.plan error=\(BubbleModel.code(f))")]
    }
    show(BubbleModel.planText(f), tone: .error, now: now)
    return [.log("glauka.plan error=\(BubbleModel.code(f))")]
  }

  // MARK: karty

  /// `agentId` = wybrany szkic, gdy w planie jest ich kilka: wychodzi tylko on.
  public mutating func tapConfirm(now: Double, agentId: String? = nil) -> [BubbleEffect] {
    guard var s = state, let card = s.card, card.phase == .ready else { return [] }
    s.parked = false
    switch card {
    case let .send(planId, d, _):
      s.card = .send(planId: planId, deliveries: d, phase: .working)
      state = s
      if d.count > 1, let a = agentId, d.contains(where: { $0.agentId == a }) { return [.sendOne(planId: planId, agentId: a)] }
      return [.send(planId: planId)]
    case let .start(spawn, _):
      s.card = .start(spawn, phase: .working)
      state = s
      return [.spawn(spawn)]
    }
  }

  /// `esc` przy szkicu: szkic zostaje odłożony jako jedna linia (`↵ open`, `discard`), nic nie wychodzi.
  public mutating func tapPark(now: Double) {
    guard var s = state, let card = s.card, card.phase == .ready else { return }
    s.parked = true
    state = s
  }

  /// `↵ open` przy odłożonym szkicu.
  public mutating func tapOpen(now: Double) {
    guard var s = state, s.parked else { return }
    s.parked = false
    state = s
  }

  /// „Cancel” na karcie: karta znika, nic nie wychodzi; „Undo” (jeśli jest) zostaje.
  public mutating func tapCancel(now: Double) {
    guard var s = state, let card = s.card, card.phase == .ready else { return }
    s.card = nil
    state = s
    if s.undo == nil { hideAt = now + BubbleModel.noticeHoldMs / 2 }
  }

  /// `at` = zegar ścienny (ms) do godziny w `✓ Landing sent · 14:02`; domyślnie teraz.
  public mutating func sent(_ r: Result<CommanderSendReply, CommanderFailure>, now: Double,
                            at: Double = Date().timeIntervalSince1970 * 1000) -> [BubbleEffect] {
    guard case let .send(planId, deliveries, _)? = state?.card, var s = state else { return [] }
    switch r {
    case let .success(reply):
      let bad = reply.results.filter { !$0.ok }
      let done = Set(reply.results.filter(\.ok).map(\.agentId))
      let rest = deliveries.filter { !done.contains($0.agentId) }
      if bad.isEmpty, !reply.results.isEmpty, !rest.isEmpty {
        // Wysłany jeden z kilku: zostaje w rozmowie linią z godziną, następny szkic rozwija się i czeka na `↵`.
        s.sent += deliveries.filter { done.contains($0.agentId) }.map { SentDraft(name: $0.agentName, at: at) }
        s.card = .send(planId: planId, deliveries: rest, phase: .ready)
        state = s
        hideAt = nil
        return [.log("glauka.send ok=\(done.count) left=\(rest.count)")]
      }
      if reply.results.isEmpty {
        show("Nothing was sent.", tone: .error, now: now)
      } else if bad.isEmpty {
        let names = reply.results.map(\.agentName)
        show("Sent to " + BubbleModel.list(names) + ".", tone: .info, now: now)
      } else {
        show("Not sent to " + BubbleModel.list(bad.map(\.agentName)) + ". Open the terminal.", tone: .error, now: now)
      }
      return [.log("glauka.send ok=\(reply.results.count - bad.count) fail=\(bad.count)")]
    case let .failure(f):
      show(BubbleModel.sendText(f), tone: .error, now: now)
      return [.log("glauka.send error=\(BubbleModel.code(f))")]
    }
  }

  public mutating func spawned(_ r: Result<SpawnReply, CommanderFailure>, now: Double) -> [BubbleEffect] {
    guard case let .start(s, _)? = state?.card else { return [] }
    switch r {
    case let .success(reply):
      let label = reply.projectLabel ?? s.projectLabel
      show("Started in \(label.isEmpty ? "the project" : label).", tone: .info, now: now)
      return [.log("glauka.spawn ok target=\(reply.target ?? "?")")]
    case let .failure(f):
      show(BubbleModel.spawnText(f), tone: .error, now: now)
      return [.log("glauka.spawn error=\(BubbleModel.code(f))")]
    }
  }

  // MARK: Undo

  public mutating func tapUndo(now: Double) -> [BubbleEffect] {
    guard var s = state, var u = s.undo, !u.undoing else { return [] }
    guard now < u.deadline else {
      lateUndo(now: now)
      return [.log("glauka.undo late")]
    }
    u.undoing = true
    s.undo = u
    state = s
    return [.undo(closeId: u.closeId)]
  }

  public mutating func undone(_ r: Result<Void, CommanderFailure>, now: Double) -> [BubbleEffect] {
    guard state?.undo?.undoing == true else { return [] }
    switch r {
    case .success:
      show("Close cancelled.", tone: .info, now: now)
      return [.log("glauka.undo ok")]
    case let .failure(f):
      if f == .tooLate { lateUndo(now: now) } else { show(BubbleModel.common(f) ?? "Undo failed.", tone: .error, now: now) }
      return [.log("glauka.undo error=\(BubbleModel.code(f))")]
    }
  }

  // MARK: czas i zamknięcie

  /// Takt (≤ 250 ms, gdy dymek widoczny): koniec okna „Undo”, chowanie po czasie.
  public mutating func tick(now: Double) {
    guard var s = state else { return }
    if let u = s.undo, !u.undoing, now >= u.deadline {
      lateUndo(now: now)
      if state?.card == nil { hideAt = now + BubbleModel.noticeHoldMs / 2 }
    }
    if let h = hideAt, now >= h, state?.card == nil, state?.undo == nil, state?.thinking == false {
      state = nil
      hideAt = nil
    }
  }

  /// Klik w dymek albo zamknięcie widgetu: dymek znika, chyba że żądanie jest w drodze.
  public mutating func dismiss() {
    guard let s = state else { return }
    if s.card?.phase == .working || s.undo?.undoing == true { return }
    state = nil
    hideAt = nil
  }

  /// Dymek wymaga taktu (odliczanie albo chowanie).
  public var needsTick: Bool { state != nil && (hideAt != nil || state?.undo != nil) }

  // MARK: pomocnicze

  private mutating func show(_ text: String, tone: BubbleTone, now: Double) {
    state = BubbleState(text: text, tone: tone, note: nil, thinking: false, undo: nil, card: nil)
    hideAt = now + BubbleModel.noticeHoldMs
  }

  /// Cofnięcie za późno: odpowiedź („Closed 2.”) i Twoja prośba zostają, „Too late…” dochodzi jako druga linia.
  private mutating func lateUndo(now: Double) {
    guard var s = state else { return show(BubbleModel.tooLate, tone: .error, now: now) }
    s.undo = nil
    s.note = [s.note, BubbleModel.tooLate].compactMap { $0 }.joined(separator: "\n")
    state = s
    hideAt = s.card == nil ? now + BubbleModel.noticeHoldMs : nil
  }

  static let tooLate = "Too late. Resume brings it back."

  /// Co demon zrobił z zamknięciami planu (uczciwa druga linia, jak `actionSay` strony).
  static func closeOutcome(_ r: CommanderPlanReply) -> (asked: Int, note: String?) {
    var asked: [String] = []
    for case let .close(ids) in r.plan.actions { for id in ids where !asked.contains(id) { asked.append(id) } }
    let closed = Set(r.undo?.ids ?? [])
    var errors: [String: String] = [:]
    for a in r.actionResults where a.kind == "close" && !a.ok { for id in a.ids { errors[id] = a.error ?? "" } }
    let left = asked.filter { !closed.contains($0) }
    let working = left.filter { errors[$0] == "needs-confirm" }.count
    let noProc = left.filter { errors[$0] == "no-process" }.count
    let other = left.count - working - noProc
    var parts: [String] = []
    if working > 0 { parts.append(working == 1 ? "One agent is still working. Close it on the board." : "\(working) agents are still working. Close them on the board.") }
    if noProc > 0 { parts.append(noProc == 1 ? "No process to close for one agent." : "No process to close for \(noProc) agents.") }
    if other > 0 { parts.append("Could not close \(other).") }
    var watchFail = 0
    for a in r.actionResults where a.kind == "watch" && !a.ok { watchFail += 1 }
    if watchFail > 0 { parts.append(r.actionResults.contains { $0.kind == "watch" && $0.error == "limit" } ? "Already watching 5." : "Watch failed.") }
    return (asked.count, parts.isEmpty ? nil : parts.joined(separator: " "))
  }

  static func list(_ names: [String]) -> String {
    let n = names.map { $0.isEmpty ? "agent" : $0 }
    if n.count <= 2 { return n.joined(separator: " and ") }
    return "\(n[0]), \(n[1]) +\(n.count - 2)"
  }

  /// Teksty wspólne dla wszystkich tras; nil = zależny od trasy.
  static func common(_ f: CommanderFailure) -> String? {
    switch f {
    case .noPermission: return "No permission. Start modularOS from Finder, not from an agent's terminal."
    case .forbidden: return "modularOS can't talk to the board. Update the app."
    case .unreachable: return "The board isn't running."
    case .timeout: return "The board didn't answer in time."
    case let .modelTimeout(s): return "The model didn't answer in \(s) s. Nothing was done."
    case .unavailable: return "Glauka isn't available right now."
    case .needsClaude: return NeedsClaude.glaukaNothingSent
    case .badResponse: return "Glauka sent something unreadable. Nothing was done."
    case .tooLong(let max): return "Too long for Glauka (max \(max) characters)."
    case .invalidMessage: return "Say it as a normal sentence."
    default: return nil
    }
  }

  static func planText(_ f: CommanderFailure) -> String {
    if let c = common(f) { return c }
    switch f {
    case .busy: return "Glauka is still answering. Try again in a moment."
    default: return "Glauka couldn't answer. Nothing was done."
    }
  }

  static func sendText(_ f: CommanderFailure) -> String {
    if let c = common(f) { return c }
    switch f {
    case .expired: return "This plan expired. Ask again."
    default: return "Sending failed. Check the terminal before trying again."
    }
  }

  static func spawnText(_ f: CommanderFailure) -> String {
    // Start agenta (z „+” albo z planu) nie idzie przez Glaukę: bez jej imienia, z tym, co zrobić.
    switch f {
    case .badResponse:
      return "The agent didn't start. Try again. If it fails again, allow modularOS to control Terminal in System Settings › Privacy & Security › Automation."
    case .unavailable: return "Starting agents isn't available right now. Nothing was started."
    case .needsClaude: return "Claude Code isn't on this Mac, so the agent didn't start."
    case let .tooLong(max): return "The prompt is too long (max \(max) characters). Nothing was started."
    default: break
    }
    if let c = common(f) { return c }
    switch f {
    case let .rateLimited(ms):
      if let ms = ms { return "Too many new agents. Try again in \(max(1, (ms + 999) / 1000)) s." }
      return "Too many new agents. Try again later."
    case .conflict("provider-unavailable"): return "That agent isn't installed on this Mac."
    case .conflict("no-host"): return "Open Obsidian to start agents there."
    case .conflict("limit"): return "Too many agents are running."
    case .notFound: return "That project is gone."
    default: return "Couldn't start the agent."
    }
  }

  /// Klasa błędu do logu.
  static func code(_ f: CommanderFailure) -> String {
    switch f {
    case let .noPermission(c): return "403-\(c)"
    case .forbidden: return "403"
    case .busy, .expired: return "409"
    case let .conflict(c): return "409-\(c ?? "?")"
    case .tooLate: return "410"
    case .rateLimited: return "429"
    case .unavailable: return "503"
    case .needsClaude: return "503-no-claude"
    case .badRequest: return "400"
    case .notFound: return "404"
    case .badResponse: return "502"
    case .tooLong: return "too-long"
    case .invalidMessage: return "invalid"
    case .unreachable: return "unreachable"
    case .timeout: return "timeout"
    case .modelTimeout: return "504-model-timeout"
    case let .status(n): return "\(n)"
    }
  }
}
