// Mac docelowy: ślad i karta sterowania, gdy agent tego Maca wykonuje prompt z innego Twojego Maca. Czysta logika
// i sterownik bez AppKit; widok to `RightSurfaceControlCard` w celu aplikacji.
//
// Skąd (bez nowych tras): `GET /api/agents` → `mpControl {byName, taskId, since}` przy sesji (ślad stoi, dopóki
// zadanie `own-prompt` jest `allowed` albo `working`), `GET inbox/{taskId}` (skrót promptu po maskowaniu, stan, Mac
// nadawcy), `GET status` (`ownControl`), `POST inbox/{taskId}/stop`, `POST settings {ownControl}`.
//
// Co usługa robi (test `target Mac` w `own-live.test.ts`), a karta mówi tylko to:
//   · `inbox/{id}/stop` obejmuje `own-prompt` od przyjęcia: biegnącą turę (Esc) i prompt przyjęty, a jeszcze
//     niewpisany (`allowed`, terminal zajęty), który po stopie nie wpisze się już nigdy; ikona stopu jest czynna w obu.
//     Odpowiedź mówi, czy prompt mógł dotrzeć do sesji (`reached`): od tego zależą zdania po stopie;
//   · wyłącznik zatrzymuje trwającą turę (Esc) i porzuca prompt już przyjęty, a jeszcze niewpisany, tak jak stop:
//     stąd `off stops this turn` i `off drops this prompt` w wierszu wyłącznika;
//   · `stopped` pada wyłącznie po 200 z `interrupted: true`; `on` wraca wyłącznie po 200 (podniesienie zaufania);
//     wyłączenie trzyma się w usłudze od razu, także przy 503 `not-saved` (`off now · not saved`).
// Klawisze: `space` wyłącza, `⌘↵` albo klik włącza, `⌘.` zatrzymuje, `⌘R` powtarza niezapisane, `↑↓` między turami,
// `esc` zamyka (tura trwa). Sam `↵` i powtórzenie przytrzymanego klawisza nic nie robią.
import CoreGraphics
import Foundation

/// Ślad z `/api/agents`: agent tego Maca i prompt z innego Twojego Maca, który wykonuje.
public struct OwnTrail: Equatable, Sendable {
  public var agentId: String
  public var agentName: String
  public var control: WidgetMpControl
  /// Agent czeka tutaj na zgodę albo odpowiedź (pytanie stoi w wierszu agenta).
  public var asks: Bool

  public init(agentId: String, agentName: String, control: WidgetMpControl, asks: Bool = false) {
    self.agentId = agentId
    self.agentName = agentName
    self.control = control
    self.asks = asks
  }

  /// Ślady z wierszy agentów (kolejność demona); agent bez `mpControl` nie niesie śladu.
  public static func from(_ agents: [WidgetAgent]) -> [OwnTrail] {
    agents.compactMap { a in
      guard let c = a.mpControl, a.isLive, MultiplayerClient.safeId(c.taskId) else { return nil }
      return OwnTrail(agentId: a.id, agentName: OwnText.clean(a.name, 60), control: c,
                      asks: a.group == "needs" || a.permission != nil || a.question != nil)
    }
  }
}

/// Kropka przy znaku sterującego Maca w pasie: tamten Mac (`peerId` z karty zadania) steruje agentem tutaj.
public struct OwnControlMark: Equatable, Sendable {
  public var peerId: String
  public var taskId: String
  public var since: Double

  public init(peerId: String, taskId: String, since: Double) {
    self.peerId = peerId
    self.taskId = taskId
    self.since = since
  }
}

public enum OwnControlKey: Equatable, Sendable { case escape, off, on, stop, retry, up, down, terminal }

public enum OwnControlEffect: Equatable, Sendable {
  case readCard(String)
  case readStatus
  case setSwitch(Bool)
  case stop(String)
  /// `open terminal` (stop bez potwierdzenia): terminal agenta tutaj.
  case terminal(String)
}

public enum OwnControlKeyRoute: Equatable, Sendable {
  case pass
  case swallow
  case key(OwnControlKey)
}

/// Ekran karty: tytuł (jak w podglądzie), skrót promptu, zdania stanu tury, wiersz wyłącznika ze zdaniami, klawisze.
public struct OwnControlScreen: Equatable, Sendable {
  public var title: OwnLiveTitle
  public var prompt: OwnLiveRow?
  public var notes: [OwnLiveRow]
  public var switchLabel: String
  public var switchValue: String
  /// `off` stoi w `text`, `on` w `value`.
  public var switchStrong: Bool
  public var switchNotes: [OwnLiveRow]
  public var keys: GlaukaKeyLine
  public var height: CGFloat
  public var accessibility: String
}

public struct OwnControl: Equatable, Sendable {
  /// Karta zadania co 10 s w spoczynku, co 2 s przy otwartej karcie; stan wyłącznika co 2 s przy otwartej karcie.
  public static let cardEveryMs: Double = 10_000
  public static let openEveryMs: Double = 2_000
  public static let switchLabel = "prompts from your Macs"

  /// Stan tury otwartej karty.
  public enum Phase: Equatable, Sendable {
    case waiting, working, asks
    case done(end: Double)
    /// `reached: false`: prompt nie został wpisany i już się nie wpisze.
    case stopped(end: Double, reached: Bool)
    case unconfirmed(at: Double)
    case canceled(at: Double)
    case ended(at: Double)

    public var live: Bool { self == .waiting || self == .working || self == .asks }
  }

  /// Ikona stopu po geście: w drodze, potwierdzone przez terminal, bez potwierdzenia, niezapisane.
  public enum Stop: Equatable, Sendable {
    case requested
    case confirmed(at: Double, reached: Bool)
    case unconfirmed(at: Double)
    case notSaved
  }

  /// Wyłącznik: zapis w drodze albo niezapisany (z wartością, o którą chodziło).
  public enum Switch: Equatable, Sendable {
    case idle
    case saving(Bool)
    case notSaved(Bool)
  }

  public private(set) var trails: [OwnTrail] = []
  public private(set) var cards: [String: MultiplayerInboxCard] = [:]
  /// Wyłącznik z ostatniego odczytu albo odpowiedzi 200; nil = jeszcze nie czytano.
  public private(set) var switchOn: Bool?
  public private(set) var switchState: Switch = .idle
  public private(set) var stops: [String: Stop] = [:]
  /// Otwarta karta i ślad, który ją otworzył (karta stoi po końcu tury do `esc`).
  public private(set) var open: String?
  public private(set) var shown: OwnTrail?
  public private(set) var focused = false
  var readAt: [String: Double] = [:]
  var statusAt: Double = -.infinity
  let zone: TimeZone

  public init(zone: TimeZone = .current) { self.zone = zone }

  // MARK: dane

  /// Nowe ślady z `/api/agents`. Nowy ślad i ślad, który właśnie zniknął przy otwartej karcie, czytają kartę zadania.
  public mutating func trails(_ t: [OwnTrail], now: Double) -> [OwnControlEffect] {
    let before = Set(trails.map(\.control.taskId))
    trails = t
    let ids = Set(t.map(\.control.taskId))
    var fx: [OwnControlEffect] = []
    for id in ids.subtracting(before) {
      readAt[id] = now
      fx.append(.readCard(id))
    }
    if let o = open {
      if let s = t.first(where: { $0.control.taskId == o }) { shown = s }
      else if before.contains(o) { readAt[o] = now; fx.append(.readCard(o)) }
    }
    // Karta, której nie niesie już żaden ślad i która nie stoi, nie jest potrzebna.
    let keep = ids.union(open.map { [$0] } ?? [])
    cards = cards.filter { keep.contains($0.key) }
    readAt = readAt.filter { keep.contains($0.key) }
    stops = stops.filter { keep.contains($0.key) }
    return fx
  }

  public mutating func card(_ r: Result<MultiplayerInboxCard, MultiplayerCallError>, id: String) {
    guard case let .success(c) = r, c.id == id, trails.contains(where: { $0.control.taskId == id }) || open == id else { return }
    cards[id] = c
  }

  public mutating func status(_ r: Result<MultiplayerStatus, MultiplayerCallError>) {
    guard case let .success(s) = r else { return }
    // Odczyt w trakcie zapisu nie przestawia wartości, którą zaraz rozstrzygnie odpowiedź.
    if case .saving = switchState { return }
    switchOn = s.ownControl
  }

  /// Takt: karty śladów co 10 s, otwarta co 2 s; stan wyłącznika co 2 s przy otwartej karcie.
  public mutating func tick(now: Double) -> [OwnControlEffect] {
    var fx: [OwnControlEffect] = []
    var ids = trails.map(\.control.taskId)
    if let o = open, !ids.contains(o) { ids.append(o) }
    for id in ids {
      let every = id == open ? Self.openEveryMs : Self.cardEveryMs
      if now - (readAt[id] ?? -.infinity) >= every {
        readAt[id] = now
        fx.append(.readCard(id))
      }
    }
    if open != nil, now - statusAt >= Self.openEveryMs {
      statusAt = now
      fx.append(.readStatus)
    }
    return fx
  }

  // MARK: gesty

  /// Klik w znak sterującego Maca albo w wiersz pochodzenia: karta tego zadania, z fokusem. Nic się nie wysyła.
  public mutating func show(_ taskId: String, now: Double) -> [OwnControlEffect] {
    guard let t = trails.first(where: { $0.control.taskId == taskId }) else { return [] }
    open = taskId
    shown = t
    focused = true
    readAt[taskId] = now
    statusAt = now
    return [.readCard(taskId), .readStatus]
  }

  public mutating func focus(_ on: Bool) { if open != nil { focused = on } }

  public mutating func close() {
    if let o = open, !trails.contains(where: { $0.control.taskId == o }) {
      cards[o] = nil
      readAt[o] = nil
      stops[o] = nil
    }
    open = nil
    shown = nil
    focused = false
  }

  public mutating func press(_ k: OwnControlKey, now: Double) -> [OwnControlEffect] {
    guard let o = open else { return [] }
    switch k {
    case .escape:
      close()
      return []
    case .off:
      guard switchOn != false, !saving else { return [] }
      switchState = .saving(false)
      return [.setSwitch(false)]
    case .on:
      guard switchOn == false, !saving else { return [] }
      switchState = .saving(true)
      return [.setSwitch(true)]
    case .stop:
      guard stopActive(now: now) else { return [] }
      stops[o] = .requested
      return [.stop(o)]
    case .retry:
      if stops[o] == .notSaved {
        stops[o] = .requested
        return [.stop(o)]
      }
      if case let .notSaved(target) = switchState {
        switchState = .saving(target)
        return [.setSwitch(target)]
      }
      return []
    case .up, .down:
      guard trails.count > 1, let i = trails.firstIndex(where: { $0.control.taskId == o }) else { return [] }
      let j = (i + (k == .down ? 1 : trails.count - 1)) % trails.count
      return show(trails[j].control.taskId, now: now)
    case .terminal:
      guard let s = shown else { return [] }
      return [.terminal(s.agentId)]
    }
  }

  private var saving: Bool { if case .saving = switchState { return true }; return false }

  /// Odpowiedź na `settings {ownControl}`. `on` dopiero po 200; wyłączenie trzyma się w usłudze także przy 503.
  public mutating func switched(_ r: MultiplayerCallResult, target: Bool) {
    switch r {
    case .ok:
      switchOn = target
      switchState = .idle
    case let .refused(status, code):
      if !target, status == 503 || code == "not-saved" { switchOn = false }
      switchState = .notSaved(target)
    case .failed:
      switchState = .notSaved(target)
    }
  }

  /// Odpowiedź na `inbox/{id}/stop`: `stopped` tylko przy 200 z `interrupted: true`; 409 i 404 = za późno (stan końcowy
  /// z karty), 503 i brak połączenia = niezapisane (`⌘R retry`).
  public mutating func stopped(_ r: MultiplayerCallResult, id: String, now: Double) -> [OwnControlEffect] {
    guard stops[id] == .requested else { return [] }
    switch r {
    case let .ok(d):
      let body = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
      let interrupted = body?["interrupted"] as? Bool
      // Bez pola `reached` nie wiadomo, że nic nie dotarło: zdania jak po przerwanej turze.
      let reached = body?["reached"] as? Bool != false
      stops[id] = interrupted == true ? .confirmed(at: now, reached: reached) : .unconfirmed(at: now)
    case let .refused(status, _) where status == 409 || status == 404:
      stops[id] = nil
    case .refused, .failed:
      stops[id] = .notSaved
    }
    readAt[id] = now
    return [.readCard(id)]
  }

  // MARK: stan

  /// Stan tury otwartej karty: po geście stopu jego wynik, potem ślad (`allowed` z karty = `waiting`), po końcu
  /// śladu stan końcowy z karty.
  public func phase(now: Double) -> Phase? {
    guard let o = open else { return nil }
    switch stops[o] {
    case let .confirmed(at, reached)?: return .stopped(end: at, reached: reached)
    case let .unconfirmed(at)?: return .unconfirmed(at: at)
    default: break
    }
    let card = cards[o]
    if let t = trails.first(where: { $0.control.taskId == o }) {
      if card?.state == "allowed" { return .waiting }
      return t.asks ? .asks : .working
    }
    let at = card?.decidedAt ?? now
    switch card?.state {
    case "answered"?, "answer-ready"?: return .done(end: at)
    case "canceled"?: return .canceled(at: at)
    // Ślad zniknął, a karta jeszcze tego nie wie: do następnego odczytu tura stoi jak była.
    case "working"?, "allowed"?: return .working
    default: return .ended(at: at)
    }
  }

  /// Ikona stopu czynna: tura biegnie tutaj albo prompt czeka na wpisanie (`waiting`), i nie poproszono jeszcze o stop.
  public func stopActive(now: Double) -> Bool {
    guard let o = open, let p = phase(now: now), p.live else { return false }
    return stops[o] == nil
  }

  /// Kropki przy znakach sterujących Maków (Mac nadawcy z karty zadania; bez karty jeszcze nie wiadomo, który to).
  public var marks: [OwnControlMark] {
    trails.compactMap { t in
      guard let p = cards[t.control.taskId]?.peerId, MultiplayerClient.safeId(p) else { return nil }
      return OwnControlMark(peerId: p, taskId: t.control.taskId, since: t.control.since)
    }
  }

  /// Wiersze pochodzenia po id agenta: znak sterującego Maca (etykieta i rodzaj z pasa), `From <Mac>`, zegar tury albo
  /// `waiting`.
  public func origins(cells: [MacSignCell], now: Double) -> [String: WidgetLineOrigin] {
    var out: [String: WidgetLineOrigin] = [:]
    for t in trails where out[t.agentId] == nil {
      let card = cards[t.control.taskId]
      let mac = OwnText.clean(t.control.byName, 60)
      let cell = card?.peerId.flatMap { p in cells.first { $0.peerId == p } }
      let label = cell?.label ?? mac.first.map { String($0).uppercased() } ?? "?"
      let value = card?.state == "allowed" ? "waiting" : OwnLive.clock(now - t.control.since)
      out[t.agentId] = WidgetLineOrigin(taskId: t.control.taskId, mac: mac.isEmpty ? "another Mac" : mac, label: label,
                                        kind: cell?.kind ?? MachineKind.guess(mac), value: value)
    }
    return out
  }

  // MARK: ekran

  public func screen(width: CGFloat = SurfaceTokens.width, now: Double) -> OwnControlScreen? {
    guard let o = open, let s = shown, let p = phase(now: now) else { return nil }
    typealias K = GlaukaSurface.Key
    let mac = OwnText.clean(s.control.byName, 60)
    let since = s.control.since
    let stop = stops[o]
    var word: String
    var tone: OwnLiveTone = .value
    var rest: String?
    var notes: [String] = []
    var noteTones: [OwnLiveTone] = []
    func say(_ t: String, _ tn: OwnLiveTone) { notes.append(t); noteTones.append(tn) }
    switch p {
    case .working:
      word = OwnLive.clock(now - since)
    case .waiting:
      word = "waiting"
      say("its terminal is busy or has unsent text", .text)
      say("typed in when it is free, within 10 minutes", .value)
    case .asks:
      word = "needs approval"
      tone = .waiting
      say("it waits for your answer", .waiting)
      say("allow or deny in the agent list", .value)
    case let .done(end):
      word = "done"
      rest = " · " + OwnLive.clock(end - since)
    case let .stopped(end, reached):
      word = "stopped"
      rest = " · " + OwnLive.clock(end - since)
      if reached {
        say("the turn was interrupted here", .text)
        say("what it already did stays done", .value)
      } else {
        say("the prompt was not typed in", .text)
        say("it will not be typed in later", .value)
      }
      say("saved · \(mac) sees it stopped here", .muted)
    case let .unconfirmed(at):
      word = "not confirmed"
      tone = .waiting
      rest = " · " + OwnLive.time(at, zone)
      say("its terminal did not confirm the stop", .waiting)
      say("the turn may still run · press esc there", .value)
    case let .canceled(at):
      word = "canceled"
      rest = " · " + OwnLive.time(at, zone)
      say("\(mac) canceled this turn", .text)
      say("what it already did stays done", .value)
    case let .ended(at):
      word = "ended"
      tone = .muted
      rest = " · " + OwnLive.time(at, zone)
    }
    let icon: OwnLiveStop
    if p.live {
      icon = stopActive(now: now) ? .active("Stop turn") : .inactive("Stop turn")
    } else {
      icon = .none
    }

    let n = OwnLive.chars(width: width, col: 1)
    let promptRow: OwnLiveRow? = cards[o].flatMap { c in
      let t = OwnLive.clean(c.quote)
      guard !t.isEmpty else { return nil }
      var lines = OwnLive.wrap(t, n)
      if lines.count > SurfaceTokens.controlPromptLines {
        lines = Array(lines.prefix(SurfaceTokens.controlPromptLines - 1))
          + [SurfaceYield.cut(lines.dropFirst(SurfaceTokens.controlPromptLines - 1).joined(separator: " "), to: n)]
      }
      return OwnLiveRow(id: -1, kind: .prompt, sign: "›", signTone: .working, signBold: true, lines: lines, tone: .value)
    }
    let noteRows = notes.enumerated().map { i, t in
      OwnLiveRow(id: -20 - i, kind: .say, lines: OwnLive.wrap(t, n), tone: noteTones[i])
    }

    // Wyłącznik: `on` tylko z odczytu albo po 200; wyłączony mówi, co to znaczy dla tej tury.
    let off = switchOn == false
    var sw: [(String, OwnLiveTone)] = []
    if off {
      sw.append(("no new prompts get in", .text))
      // Usługa kończy przyjęty prompt i trwającą turę razem z wyłącznikiem; karta mówi to, zanim odczyta koniec.
      if p == .waiting { sw.append(("this prompt is dropped", .value)) }
      else if p.live { sw.append(("this turn is being stopped", .value)) }
    } else if p == .waiting {
      sw.append(("off drops this prompt", .value))
    } else if p.live {
      sw.append(("off stops this turn", .value))
    }
    let swRows = sw.enumerated().map { i, x in OwnLiveRow(id: -30 - i, kind: .say, lines: OwnLive.wrap(x.0, n), tone: x.1) }

    var keys: GlaukaKeyLine
    let base = off ? [K("⌘↵", "take prompts again"), K("esc", "")] : [K("space", "stop taking prompts"), K("esc", "")]
    if stop == .requested {
      keys = GlaukaKeyLine([K("", "stop requested")], [K("", "waiting for its terminal", tone: .muted)])
    } else if stop == .notSaved {
      keys = GlaukaKeyLine([K("", "stop not saved", tone: .failed), K("⌘R", "retry"), K("esc", "")])
    } else if case let .notSaved(target) = switchState {
      keys = GlaukaKeyLine([K("", target ? "not saved · still off" : (off ? "off now · not saved" : "not saved"), tone: .failed),
                            K("⌘R", "retry"), K("esc", "")])
    } else if case .unconfirmed = p {
      keys = GlaukaKeyLine(base, [K("", "open terminal")])
    } else {
      keys = GlaukaKeyLine(base)
    }
    if keys.right.isEmpty, trails.count > 1, let i = trails.firstIndex(where: { $0.control.taskId == o }) {
      keys.right = [K("↑↓", "\(i + 1)/\(trails.count)")]
    }
    keys = SurfaceYield.keyLine(keys, width: width)

    // Nazwy: słowo stanu i ikona zostają; najpierw ustępuje nazwa Maca (do 6 znaków), potem agenta.
    let brake = icon != .none ? SurfaceTokens.stopIcon + SurfaceTokens.dotToName : 0
    let room = Int(((width - 2 * SurfaceTokens.padSide - brake) / SurfaceTokens.charWidth).rounded(.down))
      - word.count - (rest?.count ?? 0) - 1
    let names = SurfaceYield.names(mac: mac, agent: s.agentName, room: room)
    let title = OwnLiveTitle(mac: names.mac, agent: names.agent, word: word, wordTone: tone, rest: rest, stop: icon)

    let L = SurfaceTokens.bodyLeading
    var h = SurfaceTokens.titleTop + SurfaceTokens.rowHeight + SurfaceTokens.titleGap
    if let pr = promptRow { h += CGFloat(pr.lines.count) * L + SurfaceTokens.partGap }
    let noteLines = noteRows.reduce(0) { $0 + $1.lines.count }
    if noteLines > 0 { h += CGFloat(noteLines) * L + SurfaceTokens.partGap }
    h += SurfaceTokens.rowHeight + CGFloat(swRows.reduce(0) { $0 + $1.lines.count }) * L
    h += SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight + SurfaceTokens.padBottom

    let value = switchOn.map { $0 ? "on" : "off" } ?? "…"
    let a11y = "\(mac) › \(s.agentName) \(word)\(rest ?? "")" + (icon.label.map { ", \($0)" } ?? "")
      + ", \(Self.switchLabel) \(value)"
    return OwnControlScreen(title: title, prompt: promptRow, notes: noteRows, switchLabel: Self.switchLabel,
                            switchValue: value, switchStrong: off, switchNotes: swRows, keys: keys, height: h,
                            accessibility: a11y)
  }

  // MARK: klawisze okna

  /// `space` wyłącza, `⌘↵` włącza, `⌘.` zatrzymuje, `⌘R` powtarza, `↑↓`, `esc`. Sam `↵` jest połykany (nic nie robi),
  /// powtórzenie przytrzymanego klawisza też; z innymi modyfikatorami klawisz nie należy do karty.
  public static func route(keyCode: UInt16, flags: RightKeyFlags, isRepeat: Bool) -> OwnControlKeyRoute {
    let mods = flags.intersection([.command, .option, .control, .shift])
    let k: OwnControlKey
    switch (keyCode, mods) {
    case (53, []): k = .escape
    case (49, []): k = .off
    case (36, [.command]), (76, [.command]): k = .on
    case (36, []), (76, []): return .swallow
    case (47, [.command]): k = .stop
    case (15, [.command]): k = .retry
    case (126, []): k = .up
    case (125, []): k = .down
    default: return .pass
    }
    if isRepeat { return .swallow }
    return .key(k)
  }

  /// Klik w pozycję linii klawiszy (przyciski robią to samo co klawisze obok).
  public static func click(_ k: GlaukaSurface.Key) -> OwnControlKey? {
    switch (k.key, k.word) {
    case ("esc", _): return .escape
    case ("space", _): return .off
    case ("⌘↵", _): return .on
    case ("⌘R", _): return .retry
    case ("", "open terminal"): return .terminal
    default: return nil
    }
  }
}

// MARK: - klient

extension MultiplayerClient {
  /// Zatrzymanie tury zadania na tym Macu (`inbox/{id}/stop`, puste ciało); ciało odpowiedzi niesie `interrupted`.
  public func stopTurn(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    guard MultiplayerClient.safeId(id) else { done(.refused(status: 400, code: "bad-id")); return }
    call("POST", "inbox/\(id)/stop", [:], done)
  }
}

// MARK: - sterownik

/// Ślady i karta sterowania na prawdziwym kliencie. Bez włączonego Multiplayera (`isOn`) śladów nie ma, nic nie jest
/// czytane i karta się nie otwiera. Wątek główny.
public final class OwnControlDriver {
  public private(set) var model: OwnControl
  private let client: MultiplayerClient
  private let isOn: () -> Bool
  private let clock: () -> Double
  /// Wołane po każdej zmianie (lista, pas, karta).
  public var changed: () -> Void = {}
  /// `open terminal`: terminal agenta (id wiersza).
  public var terminal: (String) -> Void = { _ in }

  public init(client: MultiplayerClient, isOn: @escaping () -> Bool, clock: @escaping () -> Double, zone: TimeZone = .current) {
    self.client = client
    self.isOn = isOn
    self.clock = clock
    model = OwnControl(zone: zone)
  }

  /// Wiersze agentów z nowej migawki.
  public func agents(_ a: [WidgetAgent]) {
    let on = isOn()
    let t = on ? OwnTrail.from(a) : []
    if !on, model.open != nil { model.close(); changed() }
    guard t != model.trails else { return }
    run(model.trails(t, now: clock()))
  }

  public func tick() {
    guard isOn() else {
      if model.open != nil || !model.trails.isEmpty { model.close(); run(model.trails([], now: clock())) }
      return
    }
    let fx = model.tick(now: clock())
    if model.open != nil || !fx.isEmpty { run(fx) }
  }

  public func show(_ taskId: String) {
    guard isOn() else { return }
    run(model.show(taskId, now: clock()))
  }

  public func focus(_ on: Bool) {
    guard model.open != nil, model.focused != on else { return }
    model.focus(on)
    changed()
  }

  public func press(_ k: OwnControlKey) {
    run(model.press(k, now: clock()))
  }

  public func close() {
    guard model.open != nil else { return }
    model.close()
    changed()
  }

  private func run(_ fx: [OwnControlEffect]) {
    changed()
    for e in fx { perform(e) }
  }

  private func perform(_ e: OwnControlEffect) {
    switch e {
    case let .readCard(id):
      client.inboxCard(id: id) { [weak self] r in
        guard let self, self.isOn() else { return }
        let before = self.model
        self.model.card(r, id: id)
        if self.model != before { self.changed() }
      }
    case .readStatus:
      client.status { [weak self] r in
        guard let self, self.isOn() else { return }
        let before = self.model
        self.model.status(r)
        if self.model != before { self.changed() }
      }
    case let .setSwitch(on):
      client.setOwnControl(on) { [weak self] r in
        guard let self else { return }
        self.model.switched(r, target: on)
        self.changed()
      }
    case let .stop(id):
      client.stopTurn(id: id) { [weak self] r in
        guard let self else { return }
        self.run(self.model.stopped(r, id: id, now: self.clock()))
      }
    case let .terminal(agentId):
      terminal(agentId)
    }
  }
}
